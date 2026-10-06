import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:http/http.dart' as http;
import '../constants/app_constants.dart';

/// Firestore collection: calls/{callId}
/// Fields:
///   channelName  – Agora channel (= callId)
///   callerId     – Firebase UID of caller
///   callerName   – Display name of caller
///   calleeId     – Firebase UID of callee
///   isVideo      – bool
///   status       – 'ringing' | 'accepted' | 'declined' | 'ended'
///   createdAt    – Timestamp
class CallService {
  static final _db = FirebaseFirestore.instance;
  static const _col = 'calls';

  /// Initiate a 1-on-1 call and notify the callee via FCM push.
  /// Returns the callId (= Agora channel name).
  static Future<String> startCall({
    required String callerId,
    required String callerName,
    required String calleeId,
    required bool isVideo,
  }) async {
    final doc = _db.collection(_col).doc();
    final callId = doc.id;

    await doc.set({
      'channelName': callId,
      'callerId': callerId,
      'callerName': callerName,
      'calleeId': calleeId,
      'isVideo': isVideo,
      'isGroup': false,
      'status': 'ringing',
      'createdAt': FieldValue.serverTimestamp(),
    });

    // Fetch callee push token
    final userDoc = await _db.collection('users').doc(calleeId).get();
    final pushToken = userDoc.data()?['pushToken'] as String?;

    if (pushToken != null && pushToken.isNotEmpty) {
      await _sendCallPush(
        pushToken: pushToken,
        callId: callId,
        callerName: callerName,
        callerId: callerId,
        isVideo: isVideo,
      );
    }

    return callId;
  }

  /// Initiate a group call: creates a Firestore doc and sends push to all members.
  /// Returns the callId (= Agora channel name).
  ///
  /// El fan-out de notificaciones se delega al servidor en UNA sola llamada
  /// HTTP (api_send_group_call_push.php), que lee los pushToken en batch y
  /// envía los FCM en paralelo. Antes esto se hacía aquí mismo con N lecturas
  /// Firestore + N llamadas HTTP secuenciales (una por miembro), bloqueando
  /// la pantalla de "llamando..." del que origina la llamada durante minutos
  /// en grupos grandes.
  static Future<String> startGroupCall({
    required String callerId,
    required String callerName,
    required String groupId,
    required String groupName,
    required List<String> memberIds,
    required bool isVideo,
  }) async {
    final doc = _db.collection(_col).doc();
    final callId = doc.id;

    await doc.set({
      'channelName': callId,
      'callerId': callerId,
      'callerName': callerName,
      'groupId': groupId,
      'groupName': groupName,
      'isVideo': isVideo,
      'isGroup': true,
      'status': 'ringing',
      'createdAt': FieldValue.serverTimestamp(),
    });

    if (memberIds.where((uid) => uid != callerId).isEmpty) return callId;

    // Fire-and-forget con timeout corto: la llamada ya quedó registrada en
    // Firestore (arriba), así que el caller puede unirse de inmediato sin
    // esperar a que termine el fan-out de notificaciones.
    //
    // IMPORTANTE: se envía solo `group_id`, NO la lista de miembros. El
    // servidor resuelve los miembros reales leyendo groups/{groupId} y
    // verifica que `caller_uid` sea efectivamente miembro antes de enviar
    // ningún push. Nunca confiar en una lista de UIDs provista por el
    // cliente para decidir a quién notificar.
    unawaited(http
        .post(
          Uri.parse(AppConstants.groupCallPushApiUrl),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'caller_name': callerName,
            'caller_uid': callerId,
            'room_name': callId,
            'is_video': isVideo,
            'group_name': groupName,
            'group_id': groupId,
          }),
        )
        .timeout(const Duration(seconds: 8))
        .catchError((_) {
      // Best-effort: la llamada sigue funcionando vía Firestore signaling
      // aunque el push grupal falle o tarde.
      return http.Response('', 0);
    }));

    return callId;
  }

  /// Accept an incoming call.
  static Future<void> acceptCall(String callId) async {
    await _db.collection(_col).doc(callId).update({'status': 'accepted'});
  }

  /// Decline an incoming call.
  static Future<void> declineCall(String callId) async {
    await _db.collection(_col).doc(callId).update({'status': 'declined'});
  }

  /// End an ongoing call (both sides).
  static Future<void> endCall(String callId) async {
    await _db.collection(_col).doc(callId).update({'status': 'ended'});
  }

  /// Listen to a call document status changes.
  static Stream<DocumentSnapshot<Map<String, dynamic>>> watchCall(String callId) {
    return _db.collection(_col).doc(callId).snapshots();
  }

  // ── Private ────────────────────────────────────────────────────────────────

  static Future<void> _sendCallPush({
    required String pushToken,
    required String callId,
    required String callerName,
    required String callerId,
    required bool isVideo,
    String? groupName,
  }) async {
    try {
      final resp = await http.post(
        Uri.parse(AppConstants.callPushApiUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'push_token': pushToken,
          'caller_name': callerName,
          'caller_uid': callerId,
          'room_name': callId,
          'is_video': isVideo,
          if (groupName != null) 'group_name': groupName,
        }),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        print('[CALL_PUSH] HTTP ${resp.statusCode} body=${resp.body}');
      } else {
        print('[CALL_PUSH] OK ${resp.statusCode}');
      }
    } catch (_) {
      // Push is best-effort; call proceeds via Firestore signaling anyway
      print('[CALL_PUSH] Exception sending push');
    }
  }
}
