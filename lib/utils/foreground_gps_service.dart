import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/firestore_constants.dart';
import '../services/gps_ws_service.dart';

// ── Public API ────────────────────────────────────────────────────────────────

/// Configura el servicio de primer plano. El GPS de fondo envía por el
/// WebSocket propio en tiempo real (ver [startForegroundGps]); no usa Firestore.
void initForegroundTaskConfig() {
  FlutterForegroundTask.init(
    androidNotificationOptions: AndroidNotificationOptions(
      // Canal nuevo con importancia mínima: Android no cambia la importancia
      // de un canal ya creado, por eso el id es distinto al anterior.
      channelId: 'lamano_gps_silent_channel',
      channelName: 'Servicio en segundo plano',
      channelDescription: 'Ubicación activa',
      channelImportance: NotificationChannelImportance.MIN,
      priority: NotificationPriority.MIN,
    ),
    iosNotificationOptions: const IOSNotificationOptions(
      showNotification: true,
      playSound: false,
    ),
    foregroundTaskOptions: ForegroundTaskOptions(
      eventAction: ForegroundTaskEventAction.nothing(),
      autoRunOnBoot: false,
      autoRunOnMyPackageReplaced: false,
      allowWakeLock: true,
      allowWifiLock: true,
    ),
  );
}

/// Arranca el GPS de fondo. El id se lee de las preferencias
/// (`lamanoUserId`), igual que en el isolate principal.
Future<void> startForegroundGps() async {
  if (await FlutterForegroundTask.isRunningService) return;

  await FlutterForegroundTask.startService(
    serviceId: 777,
    notificationTitle: 'Servicio en segundo plano',
    notificationText: 'Compartiendo ubicación en tiempo real',
    callback: startForegroundCallback,
  );
}

/// Detiene el GPS de fondo (la app volvió a primer plano o cerró sesión).
Future<void> stopForegroundGps() async {
  if (!await FlutterForegroundTask.isRunningService) return;
  await FlutterForegroundTask.stopService();
}

// ── Task handler (runs in background isolate) ─────────────────────────────────

@pragma('vm:entry-point')
void startForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(_GpsTaskHandler());
}

class _GpsTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    final prefs = await SharedPreferences.getInstance();
    final id = int.tryParse(prefs.getString(FirestoreConstants.lamanoUserId) ?? '');
    if (id != null) {
      await GpsWsService.instance.startSharing(id);
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    // notify:false → no borra la posición del usuario en el mapa: la app
    // principal retoma el envío al volver a primer plano.
    await GpsWsService.instance.stopSharing(notify: false);
  }
}
