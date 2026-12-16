import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:flutter_chat_demo/constants/firestore_constants.dart';

/// Cliente del servidor GPS propio (WebSocket). Es la ÚNICA vía de ubicación
/// de la app: envía la posición propia y recibe la de todos los usuarios
/// conectados. No usa Firestore.
class GpsWsService {
  GpsWsService._();
  static final instance = GpsWsService._();

  static const String _url = 'ws://93.127.135.73/gps-ws';

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _reconnectTimer;
  int? _userId;
  bool _wantConnected = false;
  StreamSubscription<Position>? _posSub;

  final _messages = StreamController<Map<String, dynamic>>.broadcast();

  /// Mensajes crudos del servidor: {type: 'pos'|'stop', user_id, name?, lat?, lng?, ts?, traspaso_id?}
  Stream<Map<String, dynamic>> get messages => _messages.stream;

  /// Última posición conocida de cada usuario conectado (clave: user_id).
  /// Cada entrada: {user_id, name, lat, lng, ts}. Se actualiza en vivo.
  final ValueNotifier<Map<int, Map<String, dynamic>>> positions =
      ValueNotifier<Map<int, Map<String, dynamic>>>({});

  bool get isConnected => _channel != null;
  bool get isSharing => _posSub != null;

  void connect(int userId) {
    _userId = userId;
    _wantConnected = true;
    _open();
  }

  void disconnect() {
    _wantConnected = false;
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;
  }

  /// Conecta y envía la posición en tiempo real (cada fix del GPS) mientras
  /// [startSharing] esté activo. Usa el id numérico de la app (`lamanoUserId`).
  Future<void> startSharing(int userId) async {
    final perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      return;
    }
    connect(userId);
    await _posSub?.cancel();
    _posSub = Geolocator.getPositionStream(locationSettings: _buildSettings()).listen(
      (pos) => sendPosition(pos.latitude, pos.longitude),
      onError: (_) {},
      cancelOnError: false,
    );
  }

  /// Deja de enviar posición. Con [notify] avisa al servidor que el usuario
  /// se apagó (logout). Sin [notify] solo cierra este canal (pausa en segundo
  /// plano: el servicio de fondo mantiene la posición).
  Future<void> stopSharing({bool notify = true}) async {
    await _posSub?.cancel();
    _posSub = null;
    if (notify) sendStop();
    disconnect();
  }

  LocationSettings _buildSettings() {
    if (Platform.isAndroid) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        forceLocationManager: false,
        intervalDuration: const Duration(seconds: 10),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Servicio en segundo plano',
          notificationText: 'Compartiendo ubicación en tiempo real',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    if (Platform.isIOS) {
      return AppleSettings(
        accuracy: LocationAccuracy.high,
        activityType: ActivityType.automotiveNavigation,
        distanceFilter: 0,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: true,
        allowBackgroundLocationUpdates: true,
      );
    }
    return const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 0);
  }

  /// Envía el hello con el id de Lamano y el uid de Firebase (para grupos/misiones).
  Future<void> _sendHello(WebSocketChannel ch) async {
    final prefs = await SharedPreferences.getInstance();
    final fbUid = prefs.getString(FirestoreConstants.lamanoFirebaseUid) ?? '';
    ch.sink.add(jsonEncode({'type': 'hello', 'user_id': _userId, 'fb_uid': fbUid}));
  }

  void _open() {
    if (!_wantConnected || _userId == null) return;
    try {
      final ch = WebSocketChannel.connect(Uri.parse(_url));
      _channel = ch;
      _sendHello(ch);
      _sub = ch.stream.listen(
        (raw) {
          try {
            final data = jsonDecode(raw as String) as Map<String, dynamic>;
            _applyToPositions(data);
            _messages.add(data);
          } catch (_) {}
        },
        onDone: _scheduleReconnect,
        onError: (_) => _scheduleReconnect(),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  /// Posición en vivo de un usuario identificado por su uid de Firebase (o null).
  Map<String, dynamic>? positionForFbUid(String fbUid) {
    if (fbUid.isEmpty) return null;
    for (final p in positions.value.values) {
      if (p['fb_uid'] == fbUid) return p;
    }
    return null;
  }

  void _applyToPositions(Map<String, dynamic> data) {
    final uid = (data['user_id'] as num?)?.toInt();
    if (uid == null) return;
    if (data['type'] == 'stop') {
      if (!positions.value.containsKey(uid)) return;
      final next = Map<int, Map<String, dynamic>>.from(positions.value)..remove(uid);
      positions.value = next;
      return;
    }
    if (data['type'] != 'pos' || data['lat'] == null || data['lng'] == null) return;
    final next = Map<int, Map<String, dynamic>>.from(positions.value);
    next[uid] = {
      'user_id': uid,
      'name': data['name'] ?? 'Usuario',
      'lat': (data['lat'] as num).toDouble(),
      'lng': (data['lng'] as num).toDouble(),
      'ts': data['ts'] ?? DateTime.now().millisecondsSinceEpoch,
    };
    positions.value = next;
  }

  void _scheduleReconnect() {
    _channel = null;
    _sub?.cancel();
    if (!_wantConnected) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), _open);
  }

  void sendPosition(double lat, double lng) {
    _send({'type': 'pos', 'lat': lat, 'lng': lng});
  }

  void sendStop() {
    _send({'type': 'stop'});
  }

  void _send(Map<String, dynamic> data) {
    final ch = _channel;
    if (ch == null) return;
    try {
      ch.sink.add(jsonEncode(data));
    } catch (_) {
      _scheduleReconnect();
    }
  }
}
