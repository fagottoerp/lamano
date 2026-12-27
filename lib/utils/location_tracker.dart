import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/firestore_constants.dart';
import '../services/gps_ws_service.dart';
import 'foreground_gps_service.dart';

/// Comparte la ubicación en tiempo real por el WebSocket propio.
///
/// - App en primer plano: este tracker envía cada posición por [GpsWsService].
/// - App en segundo plano: [pause] pasa la posta al servicio de fondo
///   (foreground_gps_service.dart), que sigue enviando por el mismo WebSocket.
/// - Así nunca hay dos GPS activos para el mismo usuario.
///
/// No escribe en Firestore: toda la ubicación va por el servidor propio.
class LocationTracker {
  LocationTracker._();
  static final LocationTracker instance = LocationTracker._();

  bool _running = false;
  bool _paused = false;

  bool get isRunning => _running;

  /// Estado visible en la app (botón "Compartir ubicación").
  final ValueNotifier<bool> sharing = ValueNotifier<bool>(false);

  Future<void> start(String userId, String nickname) async {
    if (_running) return;
    final id = await _lamanoId();
    if (id == null) return;
    _running = true;
    _paused = false;
    sharing.value = true;
    await GpsWsService.instance.startSharing(id);
  }

  /// Botón "Compartir ubicación": activa o apaga el envío de posición.
  Future<void> toggle(String userId, String nickname) async {
    if (_running) {
      await stop(userId);
    } else {
      await start(userId, nickname);
    }
  }

  /// La app pasa a segundo plano: el servicio de fondo toma el envío.
  void pause() {
    if (!_running || _paused) return;
    _paused = true;
    GpsWsService.instance.stopSharing(notify: false);
    startForegroundGps();
  }

  /// La app vuelve a primer plano: el servicio de fondo se detiene y este
  /// tracker vuelve a enviar.
  void resume() {
    if (!_running || !_paused) return;
    _paused = false;
    stopForegroundGps();
    _lamanoId().then((id) {
      if (id != null && _running && !_paused) {
        GpsWsService.instance.startSharing(id);
      }
    });
  }

  Future<void> stop(String userId) async {
    _running = false;
    _paused = false;
    sharing.value = false;
    await stopForegroundGps();
    await GpsWsService.instance.stopSharing();
  }

  /// Botón "Presente": envía la posición actual al instante.
  Future<bool> markPresent() async {
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      ).timeout(const Duration(seconds: 10));
      GpsWsService.instance.sendPosition(pos.latitude, pos.longitude);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<int?> _lamanoId() async {
    final prefs = await SharedPreferences.getInstance();
    return int.tryParse(prefs.getString(FirestoreConstants.lamanoUserId) ?? '');
  }
}
