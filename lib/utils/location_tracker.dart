import 'dart:async';

import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/firestore_constants.dart';
import '../services/gps_ws_service.dart';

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

  bool get isRunning => _running;

  Future<void> start(String userId, String nickname) async {
    if (_running) return;
    final id = await _lamanoId();
    if (id == null) return;
    _running = true;
    await GpsWsService.instance.startSharing(id);
  }

  /// Geolocator ya mantiene este stream mediante su propia notificación
  /// foreground. No se inicia un segundo servicio al minimizar.
  void pause() {
    if (!_running) return;
  }

  /// Si Android eliminó el stream mientras estaba en segundo plano, lo repone.
  void resume() {
    if (!_running || GpsWsService.instance.isSharing) return;
    _lamanoId().then((id) {
      if (id != null && _running) {
        GpsWsService.instance.startSharing(id);
      }
    });
  }

  Future<void> stop(String userId) async {
    _running = false;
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
