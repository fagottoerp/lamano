import 'gps_ws_service.dart';

/// Ubicación en vivo de un mensaje de chat. Ya no escribe en Firestore: la
/// posición de cada usuario viaja por el WebSocket (GpsWsService) para todos
/// los conectados. Este servicio solo lleva el identificador del mensaje.
class LiveLocationService {
  LiveLocationService._();
  static final instance = LiveLocationService._();

  String? _activeDocId;
  String? _activeGroupId;
  String? _activeUserId;
  bool _isSharing = false;

  bool get isSharing => _isSharing;
  String? get activeDocId => _activeDocId;
  String? get activeGroupId => _activeGroupId;

  /// Marca la ubicación en vivo de [groupId] / [userId] como activa.
  /// Devuelve el id del mensaje: `${groupId}_$userId`.
  Future<String?> start({
    required String userId,
    required String nickname,
    required String groupId,
  }) async {
    final docId = '${groupId}_$userId';
    _activeDocId = docId;
    _activeGroupId = groupId;
    _activeUserId = userId;
    _isSharing = true;
    return docId;
  }

  /// Deja de marcar la ubicación en vivo. La posición la controla LocationTracker.
  Future<void> stop() async {
    _activeDocId = null;
    _activeGroupId = null;
    _activeUserId = null;
    _isSharing = false;
  }

  /// uid de Firebase del emisor a partir del id de un mensaje de ubicación en vivo.
  static String fbUidFromDocId(String docId) => docId.substring(docId.lastIndexOf('_') + 1);
}

/// Datos `{active, lat, lng}` de un mensaje de ubicación en vivo, desde el WebSocket.
Map<String, dynamic>? liveLocationData(String docId) {
  final p = GpsWsService.instance.positionForFbUid(LiveLocationService.fbUidFromDocId(docId));
  if (p == null) return null;
  return {'active': true, 'lat': p['lat'], 'lng': p['lng']};
}
