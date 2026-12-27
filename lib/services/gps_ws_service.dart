import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';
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
            _handleMapaMessage(data);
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
      'fb_uid': data['fb_uid'] ?? '',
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

  // ---------------- Mapa (datos vía WebSocket, sin Firestore) ----------------

  /// Cambios en vivo de cualquier documento del mapa: {coleccion, id, data|null (borrado)}.
  final _mapaCambios = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get mapaCambios => _mapaCambios.stream;

  final Map<String, List<Completer<List<MapaDoc>>>> _listaPendiente = {};
  final List<Completer<String>> _fotoPendiente = [];

  void _handleMapaMessage(Map<String, dynamic> data) {
    switch (data['type']) {
      case 'mapa_lista':
        final col = data['coleccion'] as String? ?? '';
        final docs = ((data['docs'] as List?) ?? const [])
            .map((d) => MapaDoc.fromJson(col, d as Map<String, dynamic>))
            .toList();
        final cola = _listaPendiente[col];
        if (cola != null && cola.isNotEmpty) cola.removeAt(0).complete(docs);
        break;
      case 'mapa_cambio':
        _mapaCambios.add(data);
        break;
      case 'mapa_foto_ok':
        if (_fotoPendiente.isEmpty) break;
        final c = _fotoPendiente.removeAt(0);
        if (data['ok'] == true) {
          c.complete(data['url'] as String);
        } else {
          c.completeError(StateError(data['error'] as String? ?? 'error al subir foto'));
        }
        break;
    }
  }

  void _requireConnected() {
    if (_channel == null) throw StateError('Sin conexión al servidor de mapa');
  }

  /// Lee todos los documentos de una colección del mapa.
  Future<List<MapaDoc>> mapaLista(String coleccion) {
    _requireConnected();
    final c = Completer<List<MapaDoc>>();
    _listaPendiente.putIfAbsent(coleccion, () => []).add(c);
    _send({'type': 'mapa_lista', 'coleccion': coleccion});
    return c.future.timeout(const Duration(seconds: 10));
  }

  /// Crea o reemplaza un documento. Con [merge] combina solo los campos enviados.
  void mapaSet(String coleccion, String id, Map<String, dynamic> data, {bool merge = false}) {
    _requireConnected();
    _send({'type': 'mapa_set', 'coleccion': coleccion, 'id': id, 'data': data, 'merge': merge});
  }

  void mapaDelete(String coleccion, String id) {
    _requireConnected();
    _send({'type': 'mapa_delete', 'coleccion': coleccion, 'id': id});
  }

  /// Sube una foto (base64) a la carpeta del servidor. Devuelve la URL pública.
  Future<String> mapaSubirFoto(Uint8List bytes, String ext) {
    _requireConnected();
    final c = Completer<String>();
    _fotoPendiente.add(c);
    _send({'type': 'mapa_foto', 'ext': ext, 'base64': base64Encode(bytes)});
    return c.future.timeout(const Duration(seconds: 30));
  }
}

/// Documento del mapa recibido por WebSocket. Misma forma que un DocumentSnapshot
/// (id + data()), para que los parsers del mapa no cambien.
class MapaDoc {
  final String coleccion;
  final String id;
  final Map<String, dynamic> _data;

  const MapaDoc(this.coleccion, this.id, this._data);

  factory MapaDoc.fromJson(String coleccion, Map<String, dynamic> json) =>
      MapaDoc(coleccion, json['id'] as String, Map<String, dynamic>.from(json['data'] as Map));

  Map<String, dynamic> data() => _data;
  bool get exists => true;
}
