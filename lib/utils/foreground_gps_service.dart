import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geolocator_android/geolocator_android.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _prefKeyUserId   = 'fg_gps_user_id';
const String _prefKeyNickname = 'fg_gps_nickname';

// Background (screen off / app minimized) heartbeat interval. This is the
// ONLY GPS writer that should be active while the app is backgrounded —
// `LocationTracker` (lib/utils/location_tracker.dart) is paused for the
// same user during this time. Tuned together with LocationTracker's
// foreground interval so GPS (fg+bg combined) uses ~15-20% of the Firestore
// Spark plan's free daily write quota (20,000 writes/day), leaving ~80%
// headroom for messaging/typing/presence — see incident notes 2026-10-06.
const int _backgroundIntervalMs = 40 * 60 * 1000; // 40 minutes

// ── Public API ────────────────────────────────────────────────────────────────

void initForegroundTaskConfig() {
  FlutterForegroundTask.init(
    androidNotificationOptions: AndroidNotificationOptions(
      channelId: 'lamano_gps_channel',
      channelName: 'Servicio en segundo plano',
      channelDescription: 'Actualizaciones necesarias del servicio',
      channelImportance: NotificationChannelImportance.LOW,
      priority: NotificationPriority.LOW,
    ),
    iosNotificationOptions: const IOSNotificationOptions(
      showNotification: true,
      playSound: false,
    ),
    foregroundTaskOptions: ForegroundTaskOptions(
      eventAction: ForegroundTaskEventAction.repeat(_backgroundIntervalMs),
      autoRunOnBoot: true,
      autoRunOnMyPackageReplaced: true,
      allowWakeLock: true,
      allowWifiLock: true,
    ),
  );
}

Future<void> startForegroundGps(String userId, String nickname) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_prefKeyUserId, userId);
  await prefs.setString(_prefKeyNickname, nickname);

  if (await FlutterForegroundTask.isRunningService) {
    FlutterForegroundTask.updateService(
      notificationTitle: 'Servicio en segundo plano',
      notificationText: 'Actualizando estado de la app',
    );
    return;
  }

  await FlutterForegroundTask.startService(
    serviceId: 777,
    notificationTitle: 'Servicio en segundo plano',
    notificationText: 'Actualizando estado de la app',
    callback: startForegroundCallback,
  );
}

Future<void> stopForegroundGps(String userId) async {
  await FlutterForegroundTask.stopService();
  try {
    if (Firebase.apps.isNotEmpty) {
      await FirebaseFirestore.instance
          .collection('users_locations')
          .doc(userId)
          .set({
        'online': false,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }, SetOptions(merge: true));
    }
  } catch (_) {}
}

// ── Task handler (runs in background isolate) ─────────────────────────────────

@pragma('vm:entry-point')
void startForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(_GpsTaskHandler());
}

class _GpsTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    try {
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    } catch (_) {}
  }

  @override
  void onRepeatEvent(DateTime timestamp) async {
    await _sendLocation();
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    // Mark offline when service is destroyed
    final prefs = await SharedPreferences.getInstance();
    final userId = prefs.getString(_prefKeyUserId);
    if (userId != null && userId.isNotEmpty) {
      try {
        await FirebaseFirestore.instance
            .collection('users_locations')
            .doc(userId)
            .set({'online': false, 'updatedAt': DateTime.now().millisecondsSinceEpoch},
                SetOptions(merge: true));
      } catch (_) {}
    }
  }

  Future<void> _sendLocation() async {
    final prefs = await SharedPreferences.getInstance();
    final userId   = prefs.getString(_prefKeyUserId);
    final nickname = prefs.getString(_prefKeyNickname) ?? '';
    if (userId == null || userId.isEmpty) return;

    try {
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();

      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) return;

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.high,
          forceLocationManager: false,
        ),
      ).timeout(const Duration(seconds: 15));

      await FirebaseFirestore.instance
          .collection('users_locations')
          .doc(userId)
          .set({
        'lat': pos.latitude,
        'lng': pos.longitude,
        'accuracy': pos.accuracy,
        'nickname': nickname,
        'online': true,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
        'platform': 'android',
      }, SetOptions(merge: true));

      FlutterForegroundTask.updateService(
        notificationText: 'Servicio activo',
      );
    } catch (_) {
      // No fix — just keep presence alive
      try {
        await FirebaseFirestore.instance
            .collection('users_locations')
            .doc(userId)
            .set({
          'nickname': nickname,
          'online': true,
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
        }, SetOptions(merge: true));
      } catch (_) {}
    }
  }
}
