import 'dart:async';
import 'dart:io' show Platform;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geolocator_android/geolocator_android.dart';
import 'package:geolocator_apple/geolocator_apple.dart';

/// Tracks the user's GPS location while the app is in the FOREGROUND
/// (screen on, app visible) and writes it to Firestore.
///
/// Writes to: users_locations/{userId} with
///   { lat, lng, accuracy, nickname, online, updatedAt, platform }
///
/// IMPORTANT — Firestore write-quota design:
/// This tracker is the "live" / frequent one and must be paused whenever the
/// app goes to background (see `pause()`/`resume()`, wired from
/// `home_page.dart`'s `didChangeAppLifecycleState`). The separate
/// `foreground_gps_service.dart` takes over as the ONLY active tracker while
/// the screen is off / app is backgrounded, at a much slower interval. Having
/// both write at the same time duplicates Firestore writes for no benefit and
/// was the main cause of exceeding the Firestore Spark plan's free daily
/// write quota (20,000 writes/day) — see incident notes 2026-10-06.
///
/// Robustness features:
///  - Heartbeat every [_heartbeatInterval] that re-writes `updatedAt` and
///    `online: true` even if the user has not moved, so the web panel can tell
///    the difference between "alive but quiet" and "dead/no signal".
///  - On stop() we mark offline. If the app crashes the heartbeat simply
///    stops and the web side falls back to offline by staleness.
class LocationTracker {
  LocationTracker._();
  static final LocationTracker instance = LocationTracker._();

  // Foreground (app open, screen on) heartbeat interval. Tuned so that GPS
  // (foreground + background combined) uses ~15-20% of the Firestore Spark
  // plan's free daily write quota (20,000 writes/day), leaving ~80% headroom
  // for messaging/typing/presence. With the real active-user count (~38
  // users with a push token) this lands at ~16.5% — see incident notes
  // 2026-10-06. Re-check this math if the active user base grows
  // significantly (recompute: users * 0.30 * (60/7) + users * 0.70 *
  // (60/40), writes/hour, * 24 for a day).
  static const Duration _heartbeatInterval = Duration(minutes: 15);
  static const int _distanceFilterMeters = 25;

  StreamSubscription<Position>? _sub;
  Timer? _heartbeat;
  Position? _lastPos;
  DateTime? _lastWriteAt;
  // GPS automático: como mucho 1 escritura por hora por usuario. El botón
  // "Presente" usa markPresent() para escribir al instante saltando este tope.
  static const Duration _minWriteGap = Duration(minutes: 15);
  String? _userId;
  String? _nickname;
  bool _running = false;
  bool _paused = false;

  bool get isRunning => _running;

  Future<void> start(String userId, String nickname) async {
    if (_running) return;

    // Foreground permission (must be granted before background can be requested).
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      return;
    }

    _userId = userId;
    _nickname = nickname;
    _running = true;

    // Try to grab an initial position so we report online immediately, even
    // before the user moves enough to trigger the stream.
    try {
      final initial = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      ).timeout(const Duration(seconds: 8));
      _lastPos = initial;
      await _write(userId, nickname, initial);
    } catch (_) {
      // No initial fix — heartbeat will still report online without coords.
      await _writePresenceOnly(userId, nickname);
    }

    _sub = Geolocator.getPositionStream(
      locationSettings: _buildSettings(nickname),
    ).listen(
      (pos) {
        _lastPos = pos;
        _write(userId, nickname, pos);
      },
      onError: (_) {},
      cancelOnError: false,
    );

    // Heartbeat keeps `updatedAt` fresh for the web panel even when standing
    // still. Reuses the last known position if we have one.
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(_heartbeatInterval, (_) async {
      if (!_running || _paused) return;
      final pos = _lastPos;
      if (pos != null) {
        await _write(userId, nickname, pos);
      } else {
        await _writePresenceOnly(userId, nickname);
      }
    });
  }

  /// Pauses the foreground stream + heartbeat WITHOUT marking the user
  /// offline, because `foreground_gps_service.dart` takes over presence
  /// reporting (at a slower interval) while the app is backgrounded. Call
  /// this from `didChangeAppLifecycleState` on inactive/paused/hidden.
  ///
  /// Only one of the two GPS writers should be active at a time — this is
  /// what prevents duplicate Firestore writes for the same user.
  void pause() {
    if (!_running || _paused) return;
    _paused = true;
    _sub?.cancel();
    _sub = null;
    _heartbeat?.cancel();
    _heartbeat = null;
  }

  /// Resumes the foreground stream + heartbeat after a `pause()`. Call this
  /// from `didChangeAppLifecycleState` on resumed.
  void resume() {
    if (!_running || !_paused) return;
    _paused = false;
    final userId = _userId;
    final nickname = _nickname;
    if (userId == null || nickname == null) return;

    _sub = Geolocator.getPositionStream(
      locationSettings: _buildSettings(nickname),
    ).listen(
      (pos) {
        _lastPos = pos;
        _write(userId, nickname, pos);
      },
      onError: (_) {},
      cancelOnError: false,
    );

    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(_heartbeatInterval, (_) async {
      if (!_running || _paused) return;
      final pos = _lastPos;
      if (pos != null) {
        await _write(userId, nickname, pos);
      } else {
        await _writePresenceOnly(userId, nickname);
      }
    });
  }

  Future<void> stop(String userId) async {
    _running = false;
    _paused = false;
    await _sub?.cancel();
    _sub = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _userId = null;
    _nickname = null;
    _lastPos = null;
    // Mark offline cleanly.
    try {
      await FirebaseFirestore.instance
          .collection('users_locations')
          .doc(userId)
          .set({
        'online': false,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  /// Platform-specific settings to keep the stream alive in background.
  LocationSettings _buildSettings(String nickname) {
    if (Platform.isAndroid) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: _distanceFilterMeters,
        forceLocationManager: false,
        intervalDuration: const Duration(seconds: 20),
        foregroundNotificationConfig: ForegroundNotificationConfig(
          notificationTitle: 'Servicio en segundo plano',
          notificationText: 'Actualizando estado de la app',
          notificationIcon: const AndroidResource(name: 'ic_launcher', defType: 'mipmap'),
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    if (Platform.isIOS) {
      return AppleSettings(
        accuracy: LocationAccuracy.high,
        activityType: ActivityType.automotiveNavigation,
        distanceFilter: _distanceFilterMeters,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: true,
        allowBackgroundLocationUpdates: true,
      );
    }
    return const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: _distanceFilterMeters,
    );
  }

  Future<void> _write(String userId, String nickname, Position pos) async {
    final now = DateTime.now();
    if (_lastWriteAt != null && now.difference(_lastWriteAt!) < _minWriteGap) return;
    _lastWriteAt = now;
    await _writeNow(userId, nickname, pos);
  }

  /// Escritura inmediata saltando el tope de 1 hora. La usa el botón
  /// "Presente" para marcar el punto del usuario en el momento.
  Future<void> _writeNow(String userId, String nickname, Position pos) async {
    try {
      await FirebaseFirestore.instance.collection('users_locations').doc(userId).set({
        'lat': pos.latitude,
        'lng': pos.longitude,
        'accuracy': pos.accuracy,
        'nickname': nickname,
        'online': true,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
        'platform': Platform.operatingSystem,
      }, SetOptions(merge: true));
    } catch (_) {
      // Network blip — next heartbeat will retry.
    }
  }

  /// Botón "Presente": toma la posición actual y la escribe de inmediato,
  /// sin esperar el ciclo automático de 1 hora. Devuelve true si marcó punto.
  Future<bool> markPresent() async {
    final userId = _userId ?? FirebaseAuth.instance.currentUser?.uid;
    if (userId == null) return false;
    final nickname = _nickname ?? 'Usuario';
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      ).timeout(const Duration(seconds: 10));
      _lastPos = pos;
      _lastWriteAt = DateTime.now();
      await _writeNow(userId, nickname, pos);
      return true;
    } catch (_) {
      final pos = _lastPos;
      if (pos != null) {
        _lastWriteAt = DateTime.now();
        await _writeNow(userId, nickname, pos);
        return true;
      }
      await _writePresenceOnly(userId, nickname);
      return false;
    }
  }

  Future<void> _writePresenceOnly(String userId, String nickname) async {
    try {
      await FirebaseFirestore.instance.collection('users_locations').doc(userId).set({
        'nickname': nickname,
        'online': true,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
        'platform': Platform.operatingSystem,
      }, SetOptions(merge: true));
    } catch (_) {}
  }
}
