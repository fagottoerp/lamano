import 'package:flutter_chat_demo/services/gps_ws_service.dart';
import 'package:flutter_chat_demo/services/live_location_service.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_demo/constants/constants.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter_chat_demo/models/models.dart';
import 'package:flutter_chat_demo/pages/pages.dart';
import 'package:flutter_chat_demo/pages/order_chat_page.dart';
import 'package:flutter_chat_demo/providers/providers.dart';
import 'package:flutter_chat_demo/utils/utilities.dart';
import 'package:flutter_chat_demo/widgets/widgets.dart';
import 'package:flutter_chat_demo/widgets/rainbow_text.dart';
import 'package:flutter_chat_demo/widgets/location_map_bubble.dart';
import 'package:flutter_chat_demo/widgets/chat_media_panel.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:fluttertoast/fluttertoast.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:gal/gal.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import '../services/call_service.dart';
import '../widgets/group_radio_widget.dart';
import '../services/live_location_service.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.arguments});

  final ChatPageArguments arguments;

  @override
  State<ChatPage> createState() {
    final sala = arguments.customGroupChatId ?? '';
    return sala.startsWith('order-') ? OrderChatPageState() : ChatPageState();
  }
}

class ChatPageState extends State<ChatPage> {
  late final String _currentUserId;

  List<QueryDocumentSnapshot> _listMessage = [];
  int _limit = 20;
  final _limitIncrement = 20;
  String _groupChatId = "";
  bool _autoGreetingSent = false; // prevent duplicate greeting
  bool _viewerIsAgente = false;   // true if current user is the order creator or an admin (can see GPS)
  bool _gpsBannerExpanded = true;   // toggle hide/show GPS map banner
  Map<String, dynamic>? _motoGps; // live GPS data (WebSocket)
  String _motoPeerId = '';

  File? _imageFile;
  bool _isLoading = false;
  bool _showAttachPanel = false;
  bool _showStickerPanel = false;
  bool _showEmojiPicker = false;
  String _imageUrl = "";

  // Live location
  String? _activeLiveLocationDocId;
  bool _isSharingLiveLocation = false;

  // Audio recording
  final _audioRecorder = AudioRecorder();
  bool _isRecording = false;
  String? _recordingPath;
  int _recordSeconds = 0;
  Timer? _recordTimer;

  // Audio playback
  final _audioPlayer = AudioPlayer();
  StreamSubscription<PlayerState>? _audioStateSub;
  String? _playingUrl;
  double _audioSpeed = 1.0;

  // Incoming call detection
  String? _lastShownCallId;
  bool _callDialogVisible = false;

  // Reply to message
  Map<String, dynamic>? _replyTo; // {content, senderName, msgId, type}

  // Peer is admin (rainbow name)
  bool _peerIsAdmin = false;

  // Typing indicator
  bool _peerTyping = false;
  StreamSubscription<DocumentSnapshot>? _typingSub;
  StreamSubscription<DocumentSnapshot>? _peerPresenceSub;
  StreamSubscription<DocumentSnapshot>? _peerUserSub;
  bool _isCurrentlyMarkedTyping = false;
  DateTime _lastTypingWrite = DateTime.fromMillisecondsSinceEpoch(0);
  String _peerAvatarUrl = '';

  // Mute
  int _mutedUntil = 0; // epoch ms, 0 = not muted

  // Block
  bool _isBlocked = false; // current user blocked peer
  bool _blockedByPeer = false; // peer blocked current user

  // Pinned message
  Map<String, dynamic>? _pinnedMessage;

  // Custom text color (own bubbles)
  Color _myBubbleColor = const Color(0xFFE8E8E8); // default grey

  // Video playback state
  final Map<String, VideoPlayerController> _videoControllers = {};
  final Map<String, GlobalKey> _messageKeys = {};

  final _chatInputController = TextEditingController();
  final _listScrollController = ScrollController();
  final _focusNode = FocusNode();
  final Set<String> _selectedMessageIds = {};
  bool _selectionMode = false;

  late final _chatProvider = context.read<ChatProvider>();
  late final _authProvider = context.read<AuthProvider>();

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
    _listScrollController.addListener(_scrollListener);
    _audioStateSub = _audioPlayer.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed && mounted) {
        setState(() => _playingUrl = null);
      }
    });
    _readLocal();
    _loadMyBubbleColor();
  }

  Future<void> _loadMyBubbleColor() async {
    final prefs = await SharedPreferences.getInstance();
    final colorValue = prefs.getInt('myBubbleColor');
    if (colorValue != null && mounted) {
      setState(() => _myBubbleColor = Color(colorValue));
    }
  }

  Future<void> _markMessagesRead() async {
    if (_groupChatId.isEmpty) return;
    // Mark peer's messages as 'read' so they can show blue ticks on their side
    final snap = await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(_groupChatId)
        .collection(_groupChatId)
        .where(FirestoreConstants.idFrom, isEqualTo: widget.arguments.peerId)
        .where('status', isLessThan: 'read')
        .limit(50)
        .get();
    final batch = FirebaseFirestore.instance.batch();
    for (final doc in snap.docs) {
      batch.update(doc.reference, {'status': 'read'});
    }
    if (snap.docs.isNotEmpty) batch.commit().catchError((_) {});
  }

  Future<void> _markMyMessagesDelivered() async {
    if (_groupChatId.isEmpty) return;
    final snap = await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(_groupChatId)
        .collection(_groupChatId)
        .where(FirestoreConstants.idFrom, isEqualTo: _currentUserId)
        .where('status', isEqualTo: 'sent')
        .limit(50)
        .get();
    final batch = FirebaseFirestore.instance.batch();
    for (final doc in snap.docs) {
      batch.update(doc.reference, {'status': 'delivered'});
    }
    if (snap.docs.isNotEmpty) batch.commit().catchError((_) {});
  }

  Widget _buildTicks(String? status) {
    if (status == null || status == 'sent') {
      return const Icon(Icons.check, size: 13, color: Colors.grey);
    } else if (status == 'delivered') {
      return const Icon(Icons.done_all, size: 13, color: Colors.grey);
    } else {
      // read
      return const Icon(Icons.done_all, size: 13, color: Color(0xFF0A7F6F));
    }
  }

  Future<void> _togglePin(String messageId, String content) async {
    final ref = FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(_groupChatId);
    if (_pinnedMessage != null && _pinnedMessage!['msgId'] == messageId) {
      await ref.set({'pinnedMessage': null}, SetOptions(merge: true));
      setState(() => _pinnedMessage = null);
    } else {
      final pin = {'msgId': messageId, 'content': content};
      await ref.set({'pinnedMessage': pin}, SetOptions(merge: true));
      setState(() => _pinnedMessage = pin);
    }
  }

  void _loadPinnedMessage() {
    FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(_groupChatId)
        .snapshots()
        .listen((snap) {
      if (!mounted) return;
      final pin = snap.data()?['pinnedMessage'];
      setState(() => _pinnedMessage = pin != null ? Map<String, dynamic>.from(pin) : null);
    });
  }

  void _startTypingStream() {
    _typingSub?.cancel();
    _typingSub = _chatProvider.getTypingStream(_groupChatId, widget.arguments.peerId).listen((snap) {
      if (!mounted) return;
      final data = snap.data() as Map<String, dynamic>?;
      final isTyping = data?['isTyping'] as bool? ?? false;
      final ts = data?['ts'] as int? ?? 0;
      final fresh = DateTime.now().millisecondsSinceEpoch - ts < 10000;
      setState(() => _peerTyping = isTyping && fresh);
    });
  }

  // Antes: escribía a Firestore en CADA tecla presionada (sin debounce de
  // entrada, solo el apagado tenía debounce de 5s). Con un mensaje de 20
  // caracteres eso eran 20 escrituras. Ahora solo escribimos `isTyping:true`
  // UNA VEZ al empezar a escribir (transición false->true); mientras el
  // usuario sigue tecleando solo reiniciamos el timer local de apagado, sin
  // volver a tocar Firestore hasta que realmente deja de escribir 5s.
  // El receptor considera el "escribiendo" vencido a los 10 s, así que mientras
  // se sigue tecleando se refresca `ts` cada 4 s (máximo una escritura por 4 s).
  // Escribe `isTyping:true` como máximo cada 8 s mientras se teclea (el
  // receptor descarta lo que tenga más de 10 s). Ya no se escribe `false` al
  // dejar de teclear: expira solo. Sí se escribe `false` al borrar el texto.
  void _onTypingChanged(String val) {
    if (val.isEmpty) {
      if (_isCurrentlyMarkedTyping) {
        _isCurrentlyMarkedTyping = false;
        _chatProvider.setTyping(_groupChatId, _currentUserId, false);
      }
      return;
    }
    final now = DateTime.now();
    if (!_isCurrentlyMarkedTyping || now.difference(_lastTypingWrite) > const Duration(seconds: 8)) {
      _isCurrentlyMarkedTyping = true;
      _lastTypingWrite = now;
      _chatProvider.setTyping(_groupChatId, _currentUserId, true);
    }
  }

  @override
  void dispose() {
    _recordTimer?.cancel();
    GpsWsService.instance.positions.removeListener(_onMotoPos);
    _typingSub?.cancel();
    _peerPresenceSub?.cancel();
    _peerUserSub?.cancel();
    _audioStateSub?.cancel();
    _chatProvider.setTyping(_groupChatId, _currentUserId, false);
    for (final c in _videoControllers.values) { c.dispose(); }
    _audioRecorder.dispose();
    _audioPlayer.dispose();
    _chatInputController.dispose();
    _listScrollController
      ..removeListener(_scrollListener)
      ..dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _scrollListener() {
    if (!_listScrollController.hasClients) return;
    if (_listScrollController.offset >= _listScrollController.position.maxScrollExtent &&
        !_listScrollController.position.outOfRange &&
        _limit <= _listMessage.length) {
      setState(() {
        _limit += _limitIncrement;
      });
    }
  }

  void _onFocusChange() {
    if (_focusNode.hasFocus) {}
  }

  void _readLocal() {
    if (_authProvider.userFirebaseId?.isNotEmpty == true) {
      _currentUserId = _authProvider.userFirebaseId!;
    } else {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => LoginPage()),
        (_) => false,
      );
    }
    String peerId = widget.arguments.peerId;
    _peerAvatarUrl = widget.arguments.peerAvatar;
    _peerUserSub?.cancel();
    _peerUserSub = FirebaseFirestore.instance
        .collection(FirestoreConstants.pathUserCollection)
        .doc(peerId)
        .snapshots()
        .listen((snap) {
      final data = snap.data();
      if (!mounted || data == null) return;
      final avatar = data[FirestoreConstants.photoUrl] as String? ?? '';
      if (avatar != _peerAvatarUrl) {
        setState(() => _peerAvatarUrl = avatar);
      }
    });
    if (widget.arguments.customGroupChatId?.isNotEmpty == true) {
      _groupChatId = widget.arguments.customGroupChatId!;
    } else if (_currentUserId.compareTo(peerId) > 0) {
      _groupChatId = '$_currentUserId-$peerId';
    } else {
      _groupChatId = '$peerId-$_currentUserId';
    }

    if (LiveLocationService.instance.isSharing &&
        LiveLocationService.instance.activeGroupId == _groupChatId) {
      _isSharingLiveLocation = true;
      _activeLiveLocationDocId = LiveLocationService.instance.activeDocId;
    } else {
      _isSharingLiveLocation = false;
      _activeLiveLocationDocId = null;
    }

    _chatProvider.updateDataFirestore(
      FirestoreConstants.pathUserCollection,
      _currentUserId,
      {FirestoreConstants.chattingWith: peerId},
    );
    // Mark all incoming messages as read
    _markMessagesRead();
    // Load pinned message
    _loadPinnedMessage();
    // Watch peer presence to auto-mark our messages as delivered
    _peerPresenceSub = FirebaseFirestore.instance
        .collection(FirestoreConstants.pathUserCollection)
        .doc(peerId)
        .snapshots()
        .listen((snap) {
      final online = snap.data()?[FirestoreConstants.isOnline] as bool? ?? false;
      if (online) _markMyMessagesDelivered();
    });

    // GPS del motoboy en órdenes: solo quien creó la orden (se confirma en el servidor).
    if (_groupChatId.startsWith('order-') && peerId.isNotEmpty) {
      _verificarPermisoGps(peerId);
      _registrarChatOrden();
    }

    // Auto-greeting para chats de orden: se envía una sola vez por chat (se verifica en Firestore,
    // no solo en memoria, para que al reabrir el chat no se repita).
    if (_groupChatId.startsWith('order-') && !_autoGreetingSent) {
      Future.delayed(const Duration(milliseconds: 1800), () async {
        if (!mounted || _autoGreetingSent) return;
        _autoGreetingSent = true;
        if (_listMessage.isEmpty) {
          const greeting =
              '👋 Hola, soy quien creó tu orden. Te guiaré en el proceso de ruta '
              'y podré ver tu ubicación para ayudarte. Siempre estaré atento. 🗺️';
          final yaExiste = await FirebaseFirestore.instance
              .collection(FirestoreConstants.pathMessageCollection)
              .doc(_groupChatId)
              .collection(_groupChatId)
              .where(FirestoreConstants.content, isEqualTo: greeting)
              .limit(1)
              .get();
          if (!mounted || yaExiste.docs.isNotEmpty) return;
          _chatProvider.sendMessage(
            greeting,
            0,
            _groupChatId,
            _currentUserId,
            widget.arguments.peerId,
          );
        }
      });
    }
    // Start typing indicator stream
    WidgetsBinding.instance.addPostFrameCallback((_) => _startTypingStream());
    // Load mute setting
    _mutedUntil = _authProvider.prefs.getInt('muted_until_$_groupChatId') ?? 0;
    // Load block state
    _loadBlockState();
  }

  Future<void> _loadBlockState() async {
    final myDoc = await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathUserCollection)
        .doc(_currentUserId)
        .get();
    final blockedList = List<String>.from(myDoc.data()?['blockedUsers'] as List? ?? []);
    final peerId = widget.arguments.peerId;

    // Check if peer blocked me
    final peerDoc = await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathUserCollection)
        .doc(peerId)
        .get();
    final peerBlockedList = List<String>.from(peerDoc.data()?['blockedUsers'] as List? ?? []);

    if (mounted) {
      setState(() {
        _isBlocked = blockedList.contains(peerId);
        _blockedByPeer = peerBlockedList.contains(_currentUserId);
      });
    }
  }

  Future<void> _toggleBlock() async {
    final peerId = widget.arguments.peerId;
    final ref = FirebaseFirestore.instance
        .collection(FirestoreConstants.pathUserCollection)
        .doc(_currentUserId);
    if (_isBlocked) {
      await ref.update({'blockedUsers': FieldValue.arrayRemove([peerId])});
      setState(() => _isBlocked = false);
      Fluttertoast.showToast(msg: 'Usuario desbloqueado');
    } else {
      await ref.update({'blockedUsers': FieldValue.arrayUnion([peerId])});
      setState(() => _isBlocked = true);
      Fluttertoast.showToast(msg: 'Usuario bloqueado');
    }
  }

  Future<bool> _pickImage({ImageSource source = ImageSource.gallery}) async {
    final imagePicker = ImagePicker();
    XFile? pickedXFile;
    try {
      pickedXFile = await imagePicker.pickImage(source: source, imageQuality: 70);
    } catch (err) {
      _handleMediaPickerError(err, camera: source == ImageSource.camera);
      return false;
    }
    if (pickedXFile != null) {
      final imageFile = File(pickedXFile.path);
      setState(() {
        _imageFile = imageFile;
        _isLoading = true;
      });
      return true;
    } else {
      return false;
    }
  }

  Future<void> _pickAndSendMultipleImages() async {
    final imagePicker = ImagePicker();
    List<XFile> pickedFiles = [];
    try {
      pickedFiles = await imagePicker.pickMultiImage(imageQuality: 70);
    } catch (e) {
      Fluttertoast.showToast(msg: e.toString());
      return;
    }
    if (pickedFiles.isEmpty) return;
    setState(() => _isLoading = true);
    for (final xfile in pickedFiles) {
      try {
        final url = await _chatProvider.uploadFile(File(xfile.path), 'image');
        _onSendMessage(url, TypeMessage.image);
      } catch (e) {
        Fluttertoast.showToast(msg: 'Error al subir imagen');
      }
    }
    setState(() => _isLoading = false);
  }

  Future<bool> _pickVideo({ImageSource source = ImageSource.camera}) async {
    final imagePicker = ImagePicker();
    XFile? pickedXFile;
    try {
      pickedXFile = await imagePicker.pickVideo(source: source);
    } catch (err) {
      _handleMediaPickerError(err, camera: source == ImageSource.camera);
      return false;
    }
    if (pickedXFile != null) {
      setState(() => _isLoading = true);
      try {
        final file = File(pickedXFile.path);
        final url = await _chatProvider.uploadFile(file, 'video');
        _onSendMessage(url, TypeMessage.video);
      } catch (e) {
        Fluttertoast.showToast(msg: 'Error al subir video');
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
      return true;
    }
    return false;
  }

  Future<void> _handleMediaPickerError(Object err, {required bool camera}) async {
    if (!mounted) return;
    if (err is PlatformException) {
      final code = err.code.toLowerCase();
      final denied = code.contains('access_denied') ||
          code.contains('camera_access_denied') ||
          code.contains('photo_access_denied');
      if (denied) {
        final title = camera ? 'Permiso de camara denegado' : 'Permiso de fotos denegado';
        final msg = camera
            ? 'Para tomar foto o video, habilita la camara en Ajustes.'
            : 'Para adjuntar desde galeria, habilita Fotos en Ajustes.';
        await showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text(title),
            content: Text(msg),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cerrar'),
              ),
              FilledButton(
                onPressed: () async {
                  Navigator.of(context).pop();
                  await Geolocator.openAppSettings();
                },
                child: const Text('Abrir ajustes'),
              ),
            ],
          ),
        );
        return;
      }
    }
    Fluttertoast.showToast(msg: 'No se pudo abrir la camara. Revisa permisos.');
  }

  Future<void> _pickAndSendVideo() async {
    await _pickVideo(source: ImageSource.camera);
  }

  Future<void> _pickAndSendDocument() async {
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(type: FileType.any, allowMultiple: false);
    } catch (_) {
      Fluttertoast.showToast(msg: 'Error al abrir documentos');
      return;
    }
    if (result == null || result.files.isEmpty) return;

    final picked = result.files.first;
    final path = picked.path;
    if (path == null || path.isEmpty) {
      Fluttertoast.showToast(msg: 'No se pudo leer el archivo');
      return;
    }

    setState(() => _isLoading = true);
    try {
      final file = File(path);
      final url = await _chatProvider.uploadFile(file, 'file');
      _onSendMessage('Documento: ${picked.name}\n$url', TypeMessage.text);
    } catch (_) {
      Fluttertoast.showToast(msg: 'Error al subir documento');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── Live Location ──────────────────────────────────────────────────────────
  Future<void> _toggleLiveLocation() async {
    try {
      if (_isSharingLiveLocation) {
        await _stopLiveLocation();
        return;
      }
      if (LiveLocationService.instance.isSharing &&
          LiveLocationService.instance.activeGroupId != _groupChatId) {
        Fluttertoast.showToast(msg: 'Ya compartes ubicación en otro chat');
        return;
      }
      Fluttertoast.showToast(msg: 'Verificando GPS...');
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        Fluttertoast.showToast(msg: 'Activa el GPS del teléfono');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        Fluttertoast.showToast(msg: 'Permiso de ubicación denegado permanentemente. Ve a Ajustes de la app.');
        return;
      }
      if (permission == LocationPermission.denied) {
        Fluttertoast.showToast(msg: 'Permiso de ubicación denegado');
        return;
      }
    } catch (e) {
      Fluttertoast.showToast(msg: 'Error GPS: $e');
      return;
    }
    try {
      final docId = await LiveLocationService.instance.start(
        userId: _currentUserId,
        nickname: _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Usuario',
        groupId: _groupChatId,
      );
      if (docId == null) {
        Fluttertoast.showToast(msg: 'Error al iniciar ubicación en vivo');
        return;
      }

      _onSendMessage(docId, TypeMessage.liveLocation);

      setState(() {
        _isSharingLiveLocation = true;
        _activeLiveLocationDocId = docId;
      });

      Fluttertoast.showToast(msg: 'Compartiendo ubicación en vivo...');
    } catch (e) {
      Fluttertoast.showToast(msg: 'Error al iniciar ubicación en vivo: $e');
    }
  }

  Future<void> _stopLiveLocation() async {
    await LiveLocationService.instance.stop();
    if (mounted) {
      setState(() {
        _isSharingLiveLocation = false;
        _activeLiveLocationDocId = null;
      });
    }
  }

  // ── Audio recording ──────────────────────────────────
  Future<void> _startRecording() async {
    if (!await _audioRecorder.hasPermission()) {
      Fluttertoast.showToast(msg: 'Sin permiso de micrófono');
      return;
    }
    final dir = await getTemporaryDirectory();
    _recordingPath = '${dir.path}/audio_${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _audioRecorder.start(
      const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 22050),
      path: _recordingPath!,
    );
    _recordSeconds = 0;
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _recordSeconds++);
    });
    setState(() => _isRecording = true);
  }

  Future<void> _stopAndSendRecording() async {
    _recordTimer?.cancel();
    final path = await _audioRecorder.stop();
    setState(() => _isRecording = false);
    if (path == null) return;
    final file = File(path);
    if (!file.existsSync()) return;
    setState(() => _isLoading = true);
    try {
      final url = await _chatProvider.uploadFile(file, 'audio');
      setState(() => _isLoading = false);
      _onSendMessage(url, TypeMessage.audio);
    } catch (e) {
      setState(() => _isLoading = false);
      Fluttertoast.showToast(msg: 'Error al subir audio: $e');
    }
  }

  void _cancelRecording() async {
    _recordTimer?.cancel();
    await _audioRecorder.stop();
    setState(() {
      _isRecording = false;
      _recordSeconds = 0;
    });
    Fluttertoast.showToast(msg: 'Grabación cancelada');
  }

  Future<void> _makeAgoraCall({required bool isVideo}) async {
    try {
      final callId = await CallService.startCall(
        callerId: _currentUserId,
        callerName: _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Usuario',
        calleeId: widget.arguments.peerId,
        isVideo: isVideo,
      );
      if (!mounted) return;
      // Caller joins the Agora channel immediately
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AgoraCallPage(
            callId: callId,
            peerName: widget.arguments.peerNickname,
            peerAvatar: widget.arguments.peerAvatar,
            isVideo: isVideo,
            isCaller: true,
          ),
        ),
      );
      // After call ends, save message in chat
      _onSendMessage(callId, isVideo ? TypeMessage.videoCall : TypeMessage.audioCall);
    } catch (e) {
      Fluttertoast.showToast(msg: 'Error al iniciar llamada: $e');
    }
  }

  /// Crea groups/{sala} con los dos participantes si aún no existe; la radio lo necesita.
  Future<void> _openOrderRadioPanel() async {
    final ref = FirebaseFirestore.instance.collection('groups').doc(_groupChatId);
    try {
      final snap = await ref.get();
      if (!snap.exists) {
        await ref.set({
          'createdBy': _currentUserId,
          'members': [_currentUserId, widget.arguments.peerId],
          'name': widget.arguments.peerNickname,
          'type': 'order',
        });
        // Señal visible en el chat para que el otro participante se una a la radio.
        final now = DateTime.now().millisecondsSinceEpoch;
        await FirebaseFirestore.instance
            .collection(FirestoreConstants.pathMessageCollection)
            .doc(_groupChatId)
            .collection(_groupChatId)
            .doc()
            .set({
          FirestoreConstants.idFrom: 'system',
          FirestoreConstants.idTo: '',
          FirestoreConstants.content: '📻 Radio activada por ${_authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'un participante'}. Toca 📻 para unirte y hablar.',
          FirestoreConstants.timestamp: now.toString(),
          FirestoreConstants.type: 0,
          'isSystemMessage': true,
        });
      }
    } catch (e) {
      Fluttertoast.showToast(msg: 'No se pudo activar la radio: $e');
      return;
    }
    if (!mounted) return;
    final nickname = _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Usuario';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        height: MediaQuery.of(context).size.height * 0.75,
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: GroupRadioWidget(
          groupChatId: _groupChatId,
          groupName: widget.arguments.peerNickname,
          currentUserId: _currentUserId,
          currentUserName: nickname,
        ),
      ),
    );
  }

  Widget _buildCallBubble(String roomName, {required bool isVideo, required bool isMe}) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 220),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: isMe ? ColorConstants.bgSent : ColorConstants.bgReceived,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(isVideo ? Icons.videocam : Icons.call, color: isMe ? Colors.green : Colors.grey, size: 18),
          const SizedBox(width: 8),
          Text(isVideo ? 'Videollamada' : 'Llamada de voz',
              style: const TextStyle(fontSize: 13)),
        ],
      ),
    );
  }

  List<double> _generateWaveform(String seed, int count) {
    final hash = seed.hashCode.abs();
    return List.generate(count, (i) {
      final val = ((hash * (i + 1) * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff;
      return 0.15 + val * 0.85;
    });
  }

  Future<void> _downloadMedia(String url, {bool isVideo = false}) async {
    try {
      Fluttertoast.showToast(msg: 'Descargando...');
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }
      final ext = isVideo ? 'mp4' : 'jpg';
      final fileName = 'lamano_${DateTime.now().millisecondsSinceEpoch}.$ext';
      final tmp = await getTemporaryDirectory();
      final file = File('${tmp.path}/$fileName');
      await file.writeAsBytes(response.bodyBytes);
      if (!await Gal.hasAccess()) {
        await Gal.requestAccess();
      }
      if (isVideo) {
        await Gal.putVideo(file.path, album: 'La Mano');
      } else {
        await Gal.putImage(file.path, album: 'La Mano');
      }
      Fluttertoast.showToast(msg: 'Guardado en la galería');
    } catch (e) {
      Fluttertoast.showToast(msg: 'Error al descargar');
    }
  }

  Widget _buildAudioBubble(String url, {required bool isMe}) {
    final isPlaying = _playingUrl == url;
    const barCount = 28;
    final waveHeights = _generateWaveform(url, barCount);
    final bgColor = isMe ? const Color(0xFFDCF8C6) : Colors.white;
    final playedColor = const Color(0xFF25D366);
    final unplayedColor = isMe ? const Color(0xFFA8D5A2) : const Color(0xFFB0BEC5);

    return StreamBuilder<Duration>(
      stream: isPlaying ? _audioPlayer.positionStream : Stream.value(Duration.zero),
      builder: (context, posSnap) {
        final position = posSnap.data ?? Duration.zero;
        return StreamBuilder<Duration?>(
          stream: isPlaying ? _audioPlayer.durationStream : Stream.value(null),
          builder: (context, durSnap) {
            final duration = durSnap.data;
            final totalMs = duration?.inMilliseconds ?? 0;
            final posMs = position.inMilliseconds;
            final progress = totalMs > 0 ? (posMs / totalMs).clamp(0.0, 1.0) : 0.0;
            String fmt(Duration d) {
              final m = d.inMinutes.remainder(60).toString();
              final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
              return '$m:$s';
            }
            final timeStr = duration != null
                ? (isPlaying ? fmt(position) : fmt(duration))
                : '0:00';

            return Container(
              constraints: const BoxConstraints(maxWidth: 270),
              padding: const EdgeInsets.fromLTRB(10, 10, 12, 8),
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 2, offset: Offset(0, 1))],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      GestureDetector(
                        onTap: () async {
                          if (isPlaying) {
                            await _audioPlayer.pause();
                            setState(() => _playingUrl = null);
                          } else {
                            if (_playingUrl != null) await _audioPlayer.stop();
                            setState(() => _playingUrl = url);
                            _audioPlayer.setUrl(url);
                            _audioPlayer.setSpeed(_audioSpeed);
                            _audioPlayer.play();
                          }
                        },
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: const BoxDecoration(
                            color: Color(0xFF25D366),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            isPlaying ? Icons.pause : Icons.play_arrow,
                            color: Colors.white,
                            size: 22,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 150,
                        height: 36,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: List.generate(barCount, (i) {
                            final played = (i / barCount) <= progress;
                            return Expanded(
                              child: Container(
                                margin: const EdgeInsets.symmetric(horizontal: 1),
                                height: (4 + waveHeights[i] * 26).toDouble(),
                                decoration: BoxDecoration(
                                  color: played ? playedColor : unplayedColor,
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                            );
                          }),
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.mic, color: Color(0xFF25D366), size: 16),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      GestureDetector(
                        onTap: () {
                          setState(() => _audioSpeed = _audioSpeed == 1.0 ? 2.0 : 1.0);
                          if (isPlaying) _audioPlayer.setSpeed(_audioSpeed);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFF25D366).withOpacity(0.15),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            _audioSpeed == 1.0 ? '1x' : '2x',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF25D366),
                            ),
                          ),
                        ),
                      ),
                      const Spacer(),
                      Text(
                        timeStr,
                        style: TextStyle(
                          fontSize: 11,
                          color: isMe ? const Color(0xFF666666) : ColorConstants.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  // Registra el chat de orden como temporal: el servidor lo borra al completar la orden.
  Future<void> _registrarChatOrden() async {
    final partes = _groupChatId.split('-');
    final orderId = partes.length > 1 ? int.tryParse(partes[1]) : null;
    if (orderId == null) return;
    try {
      await http.post(
        Uri.parse('http://93.127.135.73/lamano/api_chat_orden_registrar.php'),
        body: {'order_id': '$orderId', 'group_chat_id': _groupChatId},
      );
    } catch (_) {
      // Sin conexión: el chat no se marca como temporal en esta apertura.
    }
  }

  // Solo el creador de la orden o un admin ve el GPS del motoboy. Se confirma en el servidor.
  Future<void> _verificarPermisoGps(String peerId) async {
    final parts = _groupChatId.split('-');
    if (parts.length < 2) return;
    final orderId = int.tryParse(parts[1]);
    final lamanoId = _authProvider.prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
    if (orderId == null || lamanoId.isEmpty) return;
    try {
      final res = await http.get(Uri.parse('http://93.127.135.73/lamano/api_gps_orden_app.php?user_id=$lamanoId&order_id=$orderId'));
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (data['puede_ver'] != true || !mounted) return;
      setState(() => _viewerIsAgente = true);
      _motoPeerId = peerId;
      GpsWsService.instance.positions.addListener(_onMotoPos);
      _onMotoPos();
    } catch (_) {
      // Sin conexión: no se muestra el GPS.
    }
  }

  void _onMotoPos() {
    if (!mounted || _motoPeerId.isEmpty) return;
    final p = GpsWsService.instance.positionForFbUid(_motoPeerId);
    if (p == null) return;
    setState(() => _motoGps = {'lat': p['lat'], 'lng': p['lng'], 'updatedAt': p['ts'], 'online': true});
  }

  Widget _buildLiveLocationBubble(String docId, {required bool isMe}) {
    return ValueListenableBuilder<Map<int, Map<String, dynamic>>>(
        valueListenable: GpsWsService.instance.positions,
        builder: (_, __, ___) {
        final data = liveLocationData(docId);
        final active = data?['active'] as bool? ?? false;
        final lat = (data?['lat'] as num?)?.toDouble();
        final lng = (data?['lng'] as num?)?.toDouble();
        final hasPos = lat != null && lng != null && (lat != 0.0 || lng != 0.0);

        return GestureDetector(
          onTap: hasPos ? () {
            final uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');
            launchUrl(uri, mode: LaunchMode.externalApplication);
          } : null,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 220),
            padding: const EdgeInsets.fromLTRB(15, 12, 15, 12),
            decoration: BoxDecoration(
              color: isMe ? ColorConstants.greyColor2 : ColorConstants.primaryColor,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(active ? Icons.location_on : Icons.location_off,
                        color: active
                            ? Colors.green
                            : (isMe ? Colors.grey : Colors.white70),
                        size: 18),
                    const SizedBox(width: 6),
                    Text(
                      active ? 'Ubicación en vivo' : 'Ubicación finalizada',
                      style: TextStyle(
                        color: isMe ? ColorConstants.primaryColor : ColorConstants.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
                if (active && hasPos) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Lat: ${lat!.toStringAsFixed(5)}\nLng: ${lng!.toStringAsFixed(5)}',
                    style: TextStyle(
                      color: isMe ? ColorConstants.primaryColor : ColorConstants.textPrimary,
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Toca para abrir en Maps',
                    style: TextStyle(
                      color: isMe ? Colors.blue : const Color(0xFF0B7A75),
                      decoration: TextDecoration.underline,
                      fontSize: 12,
                    ),
                  ),
                ],
                if (!active)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'El usuario dejó de compartir',
                      style: TextStyle(
                        color: isMe ? Colors.grey : ColorConstants.textSecondary,
                        fontSize: 11,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
  // ────────────────────────────────────────────────────────────

  Future<void> _shareLocation() async {
    final result = await Navigator.push<LocationShareResult>(
      context,
      MaterialPageRoute(
        builder: (_) => const LocationSharePickerPage(title: 'Enviar ubicación'),
      ),
    );
    if (result == null) return;

    if (result.shareLive) {
      await _toggleLiveLocation();
      return;
    }

    final payload = jsonEncode({
      'lat': result.lat,
      'lng': result.lng,
    });
    _onSendMessage(payload, TypeMessage.location);
  }

  Map<String, double>? _parseLocationContent(String content) {
    try {
      final data = jsonDecode(content);
      if (data is Map<String, dynamic>) {
        final lat = (data['lat'] as num?)?.toDouble();
        final lng = (data['lng'] as num?)?.toDouble();
        if (lat != null && lng != null) {
          return {'lat': lat, 'lng': lng};
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _openLocation(double lat, double lng) async {
    final uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Widget _buildLocationBubble(String content, {required bool isMe}) {
    final location = _parseLocationContent(content);
    if (location == null) {
      return Container(
        padding: const EdgeInsets.fromLTRB(15, 10, 15, 10),
        width: 220,
        decoration: BoxDecoration(
          color: isMe ? ColorConstants.greyColor2 : ColorConstants.primaryColor,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          'Ubicación no disponible',
          style: TextStyle(color: isMe ? ColorConstants.primaryColor : ColorConstants.textPrimary),
        ),
      );
    }

    final lat = location['lat']!;
    final lng = location['lng']!;

    return Container(
      width: 220,
      padding: const EdgeInsets.fromLTRB(15, 12, 15, 12),
      decoration: BoxDecoration(
        color: isMe ? ColorConstants.greyColor2 : ColorConstants.primaryColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.location_on,
                  color: isMe ? Colors.redAccent : Colors.white, size: 18),
              const SizedBox(width: 6),
              Text(
                'Ubicación compartida',
                style: TextStyle(
                  color: isMe ? ColorConstants.primaryColor : ColorConstants.textPrimary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Lat: ${lat.toStringAsFixed(5)}\nLng: ${lng.toStringAsFixed(5)}',
            style: TextStyle(
              color: isMe ? ColorConstants.primaryColor : ColorConstants.textPrimary,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 10),
          InkWell(
            onTap: () => _openLocation(lat, lng),
            child: Text(
              'Abrir en Maps',
              style: TextStyle(
                color: isMe ? Colors.blue : const Color(0xFF0B7A75),
                decoration: TextDecoration.underline,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _uploadFile() async {
    if (_imageFile == null) {
      Fluttertoast.showToast(msg: 'No hay imagen seleccionada');
      return;
    }
    setState(() => _isLoading = true);
    try {
      _imageUrl = await _chatProvider.uploadFile(_imageFile!, 'image');
      setState(() {
        _isLoading = false;
        _onSendMessage(_imageUrl, TypeMessage.image);
      });
    } catch (e) {
      setState(() => _isLoading = false);
      Fluttertoast.showToast(msg: 'Error: $e');
    }
  }

  Future<void> _onSendMessage(String content, int type) async {
    if (content.trim().isNotEmpty) {
      _chatInputController.clear();
      final extras = <String, dynamic>{};
      final myRolId = _authProvider.prefs.getString(FirestoreConstants.rolId) ?? '';
      extras['senderRolId'] = myRolId;
      if (_replyTo != null) {
        extras['replyTo'] = _replyTo;
        setState(() => _replyTo = null);
      }
      _chatProvider.setTyping(_groupChatId, _currentUserId, false);
      _isCurrentlyMarkedTyping = false;
      try {
        await _chatProvider.sendMessage(
          content,
          type,
          _groupChatId,
          _currentUserId,
          widget.arguments.peerId,
          extras: extras.isNotEmpty ? extras : null,
        );
      } catch (_) {
        Fluttertoast.showToast(
          msg: 'No se pudo enviar el mensaje. Revisa conexión/permisos.',
          backgroundColor: Colors.red,
        );
        return;
      }
      if (_listScrollController.hasClients) {
        _listScrollController.animateTo(0, duration: Duration(milliseconds: 300), curve: Curves.easeOut);
      }
    } else {
      Fluttertoast.showToast(msg: 'Nothing to send', backgroundColor: ColorConstants.greyColor);
    }
  }

  Widget _buildRichText(String text, Color textColor, {bool selectable = true}) {
    final urlRegex = RegExp(r'https?://[^\s]+');
    final spans = <TextSpan>[];
    int last = 0;
    for (final match in urlRegex.allMatches(text)) {
      if (match.start > last) {
        spans.add(TextSpan(text: text.substring(last, match.start), style: TextStyle(color: textColor)));
      }
      final url = text.substring(match.start, match.end);
      spans.add(TextSpan(
        text: url,
        style: TextStyle(color: Colors.blue, decoration: TextDecoration.underline),
        recognizer: TapGestureRecognizer()
          ..onTap = () async {
            final uri = Uri.parse(url);
            if (await canLaunchUrl(uri)) {
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            }
          },
      ));
      last = match.end;
    }
    if (last < text.length) {
      spans.add(TextSpan(text: text.substring(last), style: TextStyle(color: textColor)));
    }
    if (spans.isEmpty) {
      return selectable
          ? SelectableText(text, style: TextStyle(color: textColor))
          : Text(text, style: TextStyle(color: textColor));
    }
    return selectable
        ? SelectableText.rich(
            TextSpan(children: spans),
            style: TextStyle(color: textColor),
          )
        : RichText(text: TextSpan(children: spans));
  }

  void _toggleSelectionMode([String? messageId]) {
    setState(() {
      _selectionMode = true;
      if (messageId != null) {
        if (_selectedMessageIds.contains(messageId)) {
          _selectedMessageIds.remove(messageId);
        } else {
          _selectedMessageIds.add(messageId);
        }
      }
      if (_selectedMessageIds.isEmpty && messageId == null) {
        _selectionMode = false;
      }
    });
  }

  void _clearSelection() {
    setState(() {
      _selectionMode = false;
      _selectedMessageIds.clear();
    });
  }

  // Antes: por cada mensaje seleccionado se hacía 1 .get() + 1 delete
  // SECUENCIAL (await dentro de un for), bloqueando la UI de forma visible
  // al borrar varios mensajes. Ahora todos los borrados se disparan EN
  // PARALELO con Future.wait, manteniendo el mismo conteo de éxitos/fallos.
  Future<void> _deleteSelectedMessages() async {
    if (_selectedMessageIds.isEmpty) return;
    final ids = List<String>.from(_selectedMessageIds);

    final results = await Future.wait(ids.map((messageId) async {
      try {
        final doc = await FirebaseFirestore.instance
            .collection(FirestoreConstants.pathMessageCollection)
            .doc(_groupChatId)
            .collection(_groupChatId)
            .doc(messageId)
            .get();
        final data = doc.data() as Map<String, dynamic>? ?? {};
        final senderId = data[FirestoreConstants.idFrom] as String? ?? '';
        if (senderId == _currentUserId) {
          await _softDeleteMessage(messageId);
        } else {
          await _hardDeleteMessage(messageId);
        }
        return true;
      } catch (e) {
        debugPrint('Batch delete failed for $messageId: $e');
        return false;
      }
    }));

    final deleted = results.where((ok) => ok).length;
    final failed = results.length - deleted;
    _clearSelection();
    Fluttertoast.showToast(
      msg: failed == 0
          ? 'Se eliminaron $deleted mensajes'
          : 'Se eliminaron $deleted mensajes, $failed fallaron',
      backgroundColor: deleted > 0 ? Colors.green : Colors.red,
    );
  }

  Widget _buildItemMessage(int index, DocumentSnapshot? document) {
    if (document == null) return SizedBox.shrink();
    final messageChat = MessageChat.fromDocument(document);
    final docData = document.data() as Map<String, dynamic>;
    final reactions = Map<String, dynamic>.from(docData['reactions'] as Map? ?? {});
    final replyTo = docData['replyTo'] as Map<String, dynamic>?;
    final deletedByName = docData['deletedByName'] as String? ?? '';
    final isDeleted = (docData['deletedBy'] as String? ?? '').isNotEmpty;
    final msgStatus = docData['status'] as String?;
    final isMe = messageChat.idFrom == _currentUserId;
    // Detect if peer is admin from their messages
    if (!isMe && (docData['senderRolId'] as String? ?? '') == '1' && !_peerIsAdmin) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _peerIsAdmin = true);
      });
    }
    final senderName = _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Yo';
    final msgKey = _messageKeys.putIfAbsent(document.id, () => GlobalKey());
    final isSelected = _selectedMessageIds.contains(document.id);

    Widget _bubbleContent() {
      if (isDeleted) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          constraints: const BoxConstraints(maxWidth: 240),
          decoration: BoxDecoration(
            color: isMe ? const Color(0xFFE0E0E0) : const Color(0xFFF5F5F5),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.grey.shade300),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.delete_outline, size: 14, color: Colors.grey),
              const SizedBox(width: 6),
              Flexible(child: Text('Eliminado por $deletedByName', style: const TextStyle(fontSize: 12, color: Colors.grey, fontStyle: FontStyle.italic))),
            ],
          ),
        );
      }
      if (messageChat.type == TypeMessage.text) {
        return Container(
          padding: const EdgeInsets.fromLTRB(15, 10, 15, 10),
          constraints: const BoxConstraints(maxWidth: 220),
          decoration: BoxDecoration(
            color: isMe ? _myBubbleColor : ColorConstants.bgReceived,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (replyTo != null) _buildReplyBubble(replyTo, onTap: () => _scrollToMessage(replyTo['msgId'] ?? '')),
              _buildRichText(messageChat.content, ColorConstants.textPrimary, selectable: !_selectionMode),
            ],
          ),
        );
      } else if (messageChat.type == TypeMessage.image) {
        return Stack(
          children: [
            Container(
              clipBehavior: Clip.hardEdge,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(8)),
              child: GestureDetector(
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => FullPhotoPage(url: messageChat.content))),
                child: Image.network(messageChat.content,
                  loadingBuilder: (_, child, prog) {
                    if (prog == null) return child;
                    return Container(width: 200, height: 200, color: ColorConstants.greyColor2,
                      child: Center(child: CircularProgressIndicator(color: ColorConstants.themeColor,
                        value: prog.expectedTotalBytes != null ? prog.cumulativeBytesLoaded / prog.expectedTotalBytes! : null)));
                  },
                  errorBuilder: (_, __, ___) => Image.asset('images/img_not_available.jpeg', width: 200, height: 200, fit: BoxFit.cover),
                  width: 200, height: 200, fit: BoxFit.cover),
              ),
            ),
            Positioned(
              bottom: 6,
              right: 6,
              child: GestureDetector(
                onTap: () => _downloadMedia(messageChat.content),
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: const BoxDecoration(color: Colors.black45, shape: BoxShape.circle),
                  child: const Icon(Icons.download, color: Colors.white, size: 16),
                ),
              ),
            ),
          ],
        );
      } else if (messageChat.type == TypeMessage.video) {
        return _buildVideoBubble(messageChat.content);
      } else if (messageChat.type == TypeMessage.location) {
        return LocationMapBubble(payload: messageChat.content, isMe: isMe, live: false);
      } else if (messageChat.type == TypeMessage.liveLocation) {
        return LocationMapBubble(payload: messageChat.content, isMe: isMe, live: true);
      } else if (messageChat.type == TypeMessage.audio) {
        return _buildAudioBubble(messageChat.content, isMe: isMe);
      } else if (messageChat.type == TypeMessage.videoCall || messageChat.type == TypeMessage.audioCall) {
        return _buildCallBubble(messageChat.content, isVideo: messageChat.type == TypeMessage.videoCall, isMe: isMe);
      } else {
        return _buildStickerImage(messageChat.content);
      }
    }

    Widget bubble = GestureDetector(
      onTap: _selectionMode ? () => _toggleSelectionMode(document.id) : null,
      onLongPress: _selectionMode ? () => _toggleSelectionMode(document.id) : () => _showReactionPicker(document.id),
      onHorizontalDragEnd: (details) {
        if (details.primaryVelocity != null && details.primaryVelocity! > 200) {
          setState(() => _replyTo = {
            'content': messageChat.content,
            'senderName': isMe ? senderName : widget.arguments.peerNickname,
            'msgId': document.id,
            'type': messageChat.type,
          });
        }
      },
      child: Column(
        crossAxisAlignment: isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _bubbleContent(),
          if (reactions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _buildReactions(reactions),
            ),
        ],
      ),
    );

    bubble = Stack(
      clipBehavior: Clip.none,
      children: [
        bubble,
        if (!_selectionMode && !isDeleted)
          Positioned(
            top: 0,
            right: 0,
            child: GestureDetector(
              onTap: () => _showReactionPicker(document.id),
              child: Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 3)],
                ),
                child: const Icon(Icons.keyboard_arrow_down, size: 16, color: Colors.black54),
              ),
            ),
          ),
        if (isSelected)
          Positioned(
            top: -6,
            right: -6,
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: const BoxDecoration(color: ColorConstants.primaryColor, shape: BoxShape.circle),
              child: const Icon(Icons.check, size: 14, color: Colors.white),
            ),
          ),
      ],
    );

    if (isMe) {
      return Container(
        key: msgKey,
        margin: EdgeInsets.only(bottom: _isLastMessageRight(index) ? 20 : 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                bubble,
                const SizedBox(width: 10),
              ],
            ),
            if (_isLastMessageRight(index))
              Padding(
                padding: const EdgeInsets.only(right: 10, top: 3),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      DateFormat('HH:mm').format(DateTime.fromMillisecondsSinceEpoch(int.tryParse(messageChat.timestamp) ?? 0)),
                      style: const TextStyle(color: ColorConstants.greyColor, fontSize: 11),
                    ),
                    const SizedBox(width: 3),
                    _buildTicks(msgStatus),
                  ],
                ),
              ),
          ],
        ),
      );
    } else {
      return Container(
        key: msgKey,
        margin: EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _isLastMessageLeft(index)
                    ? CircleAvatar(
                        radius: 17.5,
                        backgroundImage: _peerAvatarUrl.isNotEmpty ? NetworkImage(_peerAvatarUrl) : null,
                        backgroundColor: ColorConstants.greyColor2,
                        child: _peerAvatarUrl.isEmpty
                            ? Text(
                                widget.arguments.peerNickname.isNotEmpty
                                    ? widget.arguments.peerNickname[0].toUpperCase()
                                    : '?',
                                style: const TextStyle(
                                  color: ColorConstants.primaryColor,
                                  fontWeight: FontWeight.bold,
                                ),
                              )
                            : null,
                      )
                    : Container(width: 35),
                const SizedBox(width: 6),
                bubble,
              ],
            ),
            if (_isLastMessageLeft(index))
              Padding(
                padding: const EdgeInsets.only(left: 47, top: 4),
                child: Text(
                  DateFormat('dd MMM kk:mm').format(DateTime.fromMillisecondsSinceEpoch(int.tryParse(messageChat.timestamp) ?? 0)),
                  style: const TextStyle(color: ColorConstants.greyColor, fontSize: 12, fontStyle: FontStyle.italic),
                ),
              ),
          ],
        ),
      );
    }
  }

  bool _isLastMessageLeft(int index) {
    if ((index > 0 && _listMessage[index - 1].get(FirestoreConstants.idFrom) == _currentUserId) || index == 0) {
      return true;
    } else {
      return false;
    }
  }

  bool _isLastMessageRight(int index) {
    if ((index > 0 && _listMessage[index - 1].get(FirestoreConstants.idFrom) != _currentUserId) || index == 0) {
      return true;
    } else {
      return false;
    }
  }

  void _onBackPress() {
    _chatProvider.updateDataFirestore(
      FirestoreConstants.pathUserCollection,
      _currentUserId,
      {FirestoreConstants.chattingWith: null},
    );
    Navigator.pop(context);
  }

  bool get _isMuted => _mutedUntil > DateTime.now().millisecondsSinceEpoch;

  void _handleAppBarMenu(String val) async {
    if (val == 'search') {
      _openChatSearch();
      return;
    }
    if (val == 'info') {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ChatInfoPage(peerId: widget.arguments.peerId, groupChatId: _groupChatId),
        ),
      );
      return;
    }
    if (val == 'media') {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ChatMediaPage(groupChatId: _groupChatId, peerNickname: widget.arguments.peerNickname),
        ),
      );
      return;
    }
    if (val == 'mute') {
      if (_isMuted) {
        setState(() => _mutedUntil = 0);
        await _authProvider.prefs.remove('muted_until_$_groupChatId');
        _chatProvider.setChatMuted(_currentUserId, widget.arguments.peerId, 0);
        Fluttertoast.showToast(msg: 'Notificaciones activadas');

      } else {
        _showMuteDialog();
      }
    } else if (val == 'block') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(_isBlocked ? 'Desbloquear usuario' : 'Bloquear usuario'),
          content: Text(_isBlocked
              ? '¿Deseas desbloquear a ${widget.arguments.peerNickname}?'
              : '¿Bloquear a ${widget.arguments.peerNickname}? No podrás enviar ni recibir mensajes.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirmar')),
          ],
        ),
      );
      if (confirm == true) _toggleBlock();
    }
  }

  void _showMuteDialog() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Silenciar notificaciones'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final opt in [
              {'label': '1 hora', 'ms': 3600000},
              {'label': '8 horas', 'ms': 28800000},
              {'label': '24 horas', 'ms': 86400000},
              {'label': 'Siempre', 'ms': 9999999999999},
            ])
              ListTile(
                title: Text(opt['label'] as String),
                onTap: () async {
                  final until = DateTime.now().millisecondsSinceEpoch + (opt['ms'] as int);
                  setState(() => _mutedUntil = until);
                  await _authProvider.prefs.setInt('muted_until_$_groupChatId', until);
                  _chatProvider.setChatMuted(_currentUserId, widget.arguments.peerId, until);
                  Navigator.pop(context);
                  Fluttertoast.showToast(msg: 'Silenciado por ${opt['label']}');
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showReactionPicker(String messageId) {
    const emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
    String _deletedBy = '';
    String _msgContent = '';
    int _msgType = TypeMessage.text;
    try {
      final doc = _listMessage.firstWhere((d) => d.id == messageId);
      final data = doc.data() as Map<String, dynamic>;
      _deletedBy = data['deletedBy'] as String? ?? '';
      _msgContent = data[FirestoreConstants.content] as String? ?? '';
      _msgType = data[FirestoreConstants.type] as int? ?? TypeMessage.text;
    } catch (_) {}
    final isPinned = _pinnedMessage != null && _pinnedMessage!['msgId'] == messageId;
    final canForward = _deletedBy.isEmpty &&
        (_msgType == TypeMessage.text || _msgType == TypeMessage.image || _msgType == TypeMessage.video);

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: emojis.map((e) => GestureDetector(
                  onTap: () {
                    Navigator.pop(context);
                    _chatProvider.toggleReaction(_groupChatId, messageId, e, _currentUserId);
                  },
                  child: Text(e, style: const TextStyle(fontSize: 32)),
                )).toList(),
              ),
            ),
            const Divider(height: 1),
            if (_deletedBy.isEmpty)
              ListTile(
                leading: const Icon(Icons.reply, color: ColorConstants.primaryColor),
                title: const Text('Responder', style: TextStyle(fontSize: 14)),
                onTap: () {
                  Navigator.pop(context);
                  final isMeMsg = _listMessage.any((d) => d.id == messageId &&
                      (d.data() as Map<String, dynamic>)[FirestoreConstants.idFrom] == _currentUserId);
                  setState(() => _replyTo = {
                    'content': _msgContent,
                    'senderName': isMeMsg ? _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Yo' : widget.arguments.peerNickname,
                    'msgId': messageId,
                    'type': _msgType,
                  });
                },
              ),
            if (_deletedBy.isEmpty && _msgType == TypeMessage.text)
              ListTile(
                leading: const Icon(Icons.copy_outlined, color: ColorConstants.primaryColor),
                title: const Text('Copiar', style: TextStyle(fontSize: 14)),
                onTap: () {
                  Navigator.pop(context);
                  Clipboard.setData(ClipboardData(text: _msgContent));
                  Fluttertoast.showToast(msg: 'Mensaje copiado');
                },
              ),
            if (canForward)
              ListTile(
                leading: const Icon(Icons.forward_outlined, color: ColorConstants.primaryColor),
                title: const Text('Reenviar', style: TextStyle(fontSize: 14)),
                onTap: () {
                  Navigator.pop(context);
                  _forwardMessage(_msgType, _msgContent);
                },
              ),
            if (canForward)
              ListTile(
                leading: const Icon(Icons.share_outlined, color: ColorConstants.primaryColor),
                title: const Text('Compartir fuera de la app', style: TextStyle(fontSize: 14)),
                onTap: () {
                  Navigator.pop(context);
                  SharePlus.instance.share(ShareParams(text: _msgContent));
                },
              ),
            ListTile(
              leading: Icon(isPinned ? Icons.push_pin : Icons.push_pin_outlined,
                  color: ColorConstants.primaryColor),
              title: Text(isPinned ? 'Desfijar mensaje' : 'Fijar mensaje', style: const TextStyle(fontSize: 14)),
              onTap: () {
                Navigator.pop(context);
                _togglePin(messageId, _msgContent);
              },
            ),
            if (_deletedBy.isEmpty)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.orange),
                title: const Text('Eliminar mensaje', style: TextStyle(fontSize: 14)),
                subtitle: const Text('Queda visible como eliminado', style: TextStyle(fontSize: 11, color: Colors.grey)),
                onTap: () {
                  Navigator.pop(context);
                  _softDeleteMessage(messageId);
                },
              ),
            ListTile(
              leading: const Icon(Icons.delete_forever, color: Colors.red),
              title: const Text('Eliminar permanente', style: TextStyle(fontSize: 14, color: Colors.red)),
              subtitle: const Text('Se borra para siempre sin dejar rastro', style: TextStyle(fontSize: 11, color: Colors.grey)),
              onTap: () {
                Navigator.pop(context);
                _hardDeleteMessage(messageId);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _softDeleteMessage(String messageId) async {
    final myNickname = _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Usuario';
    await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(_groupChatId)
        .collection(_groupChatId)
        .doc(messageId)
        .update({
      'deletedBy': _currentUserId,
      'deletedByName': myNickname,
      'deletedAt': DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<void> _hardDeleteMessage(String messageId) async {
    await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(_groupChatId)
        .collection(_groupChatId)
        .doc(messageId)
        .delete();
  }

  Widget _buildReactions(Map<String, dynamic> reactions) {
    if (reactions.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 4,
      children: reactions.entries.map((entry) {
        final users = (entry.value as List?)?.length ?? 0;
        if (users == 0) return const SizedBox.shrink();
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: Colors.grey.shade300),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text('${entry.key} $users', style: const TextStyle(fontSize: 13)),
        );
      }).toList(),
    );
  }

  void _scrollToMessage(String msgId) {
    // Los mensajes fuera de pantalla no tienen contexto; primero saltamos de
    // forma aproximada (lista invertida: índice 0 = mensaje más nuevo) y luego
    // ajustamos al widget real cuando ya está construido.
    final index = _listMessage.indexWhere((d) => d.id == msgId);
    if (index < 0 || !_listScrollController.hasClients) return;
    final target = (index * 90.0).clamp(0.0, _listScrollController.position.maxScrollExtent);
    _listScrollController.jumpTo(target);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _messageKeys[msgId]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeInOut,
          alignment: 0.5,
        );
      }
    });
  }

  void _openChatSearch() {
    final controller = TextEditingController();
    // Historial completo: solo se carga bajo demanda (cada lectura cuesta cuota).
    List<QueryDocumentSnapshot>? fullHistory;
    bool loadingFull = false;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final q = controller.text.trim().toLowerCase();
          final source = fullHistory ?? _listMessage;
          final results = q.isEmpty
              ? <QueryDocumentSnapshot>[]
              : source.where((d) {
                  final data = d.data() as Map<String, dynamic>;
                  final type = data[FirestoreConstants.type] as int? ?? 0;
                  if (type != TypeMessage.text) return false;
                  if ((data['deletedBy'] as String? ?? '').isNotEmpty) return false;
                  return (data[FirestoreConstants.content] as String? ?? '').toLowerCase().contains(q);
                }).toList();
          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
            child: SizedBox(
              height: MediaQuery.of(context).size.height * 0.6,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: TextField(
                      controller: controller,
                      autofocus: true,
                      decoration: const InputDecoration(
                        hintText: 'Buscar en este chat',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) => setSheetState(() {}),
                    ),
                  ),
                  if (q.isNotEmpty && fullHistory == null)
                    TextButton.icon(
                      icon: loadingFull
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.history, size: 18),
                      label: Text(loadingFull ? 'Buscando...' : 'Buscar en todo el historial'),
                      onPressed: loadingFull
                          ? null
                          : () async {
                              setSheetState(() => loadingFull = true);
                              final snap = await FirebaseFirestore.instance
                                  .collection(FirestoreConstants.pathMessageCollection)
                                  .doc(_groupChatId)
                                  .collection(_groupChatId)
                                  .orderBy(FirestoreConstants.timestamp, descending: true)
                                  .limit(1000)
                                  .get();
                              fullHistory = snap.docs;
                              setSheetState(() => loadingFull = false);
                            },
                    ),
                  Expanded(
                    child: q.isEmpty
                        ? const SizedBox()
                        : results.isEmpty
                            ? const Center(child: Text('Sin resultados', style: TextStyle(color: Colors.grey)))
                            : ListView.separated(
                                itemCount: results.length,
                                separatorBuilder: (_, __) => const Divider(height: 1),
                                itemBuilder: (_, i) {
                                  final doc = results[i];
                                  final data = doc.data() as Map<String, dynamic>;
                                  final dt = DateTime.fromMillisecondsSinceEpoch(
                                      int.tryParse(data[FirestoreConstants.timestamp]?.toString() ?? '') ?? 0);
                                  return ListTile(
                                    title: Text(data[FirestoreConstants.content] as String? ?? '',
                                        maxLines: 2, overflow: TextOverflow.ellipsis),
                                    subtitle: Text(DateFormat('dd/MM/yyyy HH:mm').format(dt),
                                        style: const TextStyle(fontSize: 11)),
                                    onTap: () {
                                      Navigator.pop(sheetContext);
                                      if (_listMessage.any((m) => m.id == doc.id)) {
                                        _scrollToMessage(doc.id);
                                      } else {
                                        showDialog(
                                          context: context,
                                          builder: (_) => AlertDialog(
                                            content: Text(data[FirestoreConstants.content] as String? ?? ''),
                                            actions: [
                                              TextButton(
                                                onPressed: () => Navigator.pop(context),
                                                child: const Text('Cerrar'),
                                              ),
                                            ],
                                          ),
                                        );
                                      }
                                    },
                                  );
                                },
                              ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(controller.dispose);
  }

  Future<void> _forwardMessage(int type, String content) async {
    final snap = await FirebaseFirestore.instance
        .collection('user_conversations')
        .doc(_currentUserId)
        .collection('chats')
        .orderBy('lastTimestamp', descending: true)
        .limit(30)
        .get();
    if (!mounted) return;
    final chats = snap.docs.map((d) => d.data()).where((c) => c['groupChatId'] != null && c['peerId'] != null).toList();
    if (chats.isEmpty) {
      Fluttertoast.showToast(msg: 'No tienes chats para reenviar');
      return;
    }

    // Nombres de los contactos (una sola consulta por lotes de 30).
    final peerIds = chats.map((c) => c['peerId'] as String).toList();
    final names = <String, String>{};
    final usersSnap = await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathUserCollection)
        .where(FieldPath.documentId, whereIn: peerIds.take(30).toList())
        .get();
    for (final u in usersSnap.docs) {
      names[u.id] = u.data()[FirestoreConstants.nickname] as String? ?? u.id;
    }
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Reenviar a…', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            for (final c in chats)
              ListTile(
                leading: const CircleAvatar(child: Icon(Icons.person)),
                title: Text(names[c['peerId']] ?? 'Contacto'),
                onTap: () async {
                  Navigator.pop(sheetContext);
                  await _chatProvider.sendMessage(
                    content,
                    type,
                    c['groupChatId'] as String,
                    _currentUserId,
                    c['peerId'] as String,
                  );
                  Fluttertoast.showToast(msg: 'Reenviado');
                },
              ),
          ],
        ),
      ),
    );
  }


  Widget _buildReplyBubble(Map<String, dynamic> replyTo, {VoidCallback? onTap}) {
    final content = replyTo['content'] as String? ?? '';
    final sender = replyTo['senderName'] as String? ?? 'Mensaje';
    final type = replyTo['type'] as int? ?? 0;
    final preview = type == TypeMessage.image ? '📷 Foto' : type == TypeMessage.video ? '🎥 Video' : type == TypeMessage.audio ? '🎤 Audio' : content.length > 60 ? '${content.substring(0, 60)}...' : content;
    return GestureDetector(
      onTap: onTap,
      child: Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: BoxDecoration(
        color: const Color(0xFFDCF8C6),
        border: const Border(left: BorderSide(color: Color(0xFF25D366), width: 3)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(sender, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: Color(0xFF075E54))),
          const SizedBox(height: 1),
          Text(preview, style: const TextStyle(fontSize: 11, color: Colors.black54), maxLines: 2, overflow: TextOverflow.ellipsis),
        ],
      ),
    ));
  }

  Widget _buildReplyPreviewBar() {
    if (_replyTo == null) return const SizedBox.shrink();
    final content = _replyTo!['content'] as String? ?? '';
    final sender = _replyTo!['senderName'] as String? ?? 'Mensaje';
    final type = _replyTo!['type'] as int? ?? 0;
    final preview = type == TypeMessage.image ? '📷 Foto' : type == TypeMessage.video ? '🎥 Video' : type == TypeMessage.audio ? '🎤 Audio' : content.length > 60 ? '${content.substring(0, 60)}...' : content;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      color: const Color(0xFFE8F5E9),
      child: Row(
        children: [
          Container(width: 3, height: 36, color: const Color(0xFF25D366)),
          const SizedBox(width: 8),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(sender, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Color(0xFF075E54))),
              Text(preview, style: const TextStyle(fontSize: 12, color: Colors.black54), maxLines: 1, overflow: TextOverflow.ellipsis),
            ],
          )),
          GestureDetector(
            onTap: () => setState(() => _replyTo = null),
            child: const Icon(Icons.close, size: 18, color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Widget _buildVideoBubble(String url) {
    if (!_videoControllers.containsKey(url)) {
      final ctrl = VideoPlayerController.networkUrl(Uri.parse(url));
      _videoControllers[url] = ctrl;
      ctrl.initialize().then((_) { if (mounted) setState(() {}); });
    }
    final ctrl = _videoControllers[url]!;
    return GestureDetector(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => FullVideoPage(url: url))),
      child: Container(
        width: 220,
        height: 160,
        decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(8)),
        clipBehavior: Clip.hardEdge,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (ctrl.value.isInitialized)
              AspectRatio(aspectRatio: ctrl.value.aspectRatio, child: VideoPlayer(ctrl))
            else
              const Center(child: CircularProgressIndicator(color: Colors.white)),
            Center(
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: const BoxDecoration(color: Colors.black45, shape: BoxShape.circle),
                child: const Icon(Icons.play_arrow, color: Colors.white, size: 36),
              ),
            ),
            // Download button
            Positioned(
              bottom: 6,
              left: 6,
              child: GestureDetector(
                onTap: () => _downloadMedia(url, isVideo: true),
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: const BoxDecoration(color: Colors.black45, shape: BoxShape.circle),
                  child: const Icon(Icons.download, color: Colors.white, size: 16),
                ),
              ),
            ),
            // Fullscreen hint
            Positioned(
              top: 6,
              right: 6,
              child: Icon(Icons.fullscreen, color: Colors.white70, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        foregroundColor: ColorConstants.textPrimary,
        iconTheme: const IconThemeData(color: ColorConstants.textPrimary),
        title: StreamBuilder<DocumentSnapshot>(
          stream: FirebaseFirestore.instance
              .collection(FirestoreConstants.pathUserCollection)
              .doc(widget.arguments.peerId)
              .snapshots(),
          builder: (_, snap) {
            final data = snap.data?.data() as Map<String, dynamic>?;
            final isOnline = data?[FirestoreConstants.isOnline] as bool? ?? false;
            final lastSeen = data?[FirestoreConstants.lastSeen] as int? ?? 0;
            String subtitle = '';
            if (isOnline) {
              subtitle = 'en línea';
            } else if (lastSeen > 0) {
              final dt = DateTime.fromMillisecondsSinceEpoch(lastSeen);
              final diff = DateTime.now().difference(dt);
              if (diff.inMinutes < 1) subtitle = 'visto hace un momento';
              else if (diff.inMinutes < 60) subtitle = 'visto hace ${diff.inMinutes}m';
              else if (diff.inHours < 24) subtitle = 'visto hoy a las ${dt.hour.toString().padLeft(2,'0')}:${dt.minute.toString().padLeft(2,'0')}';
              else if (diff.inDays == 1) subtitle = 'visto ayer';
              else subtitle = 'visto el ${dt.day}/${dt.month}';
            }
            return Row(
              children: [
                CircleAvatar(
                  radius: 17,
                  backgroundColor: const Color(0xFFD9EFE7),
                  backgroundImage: widget.arguments.peerAvatar.isNotEmpty ? NetworkImage(widget.arguments.peerAvatar) : null,
                  child: widget.arguments.peerAvatar.isEmpty
                      ? Text(
                          widget.arguments.peerNickname.isNotEmpty
                              ? widget.arguments.peerNickname[0].toUpperCase()
                              : '?',
                          style: const TextStyle(color: ColorConstants.primaryColor, fontWeight: FontWeight.bold),
                        )
                      : null,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!_peerIsAdmin)
                        Text(widget.arguments.peerNickname,
                            style: const TextStyle(color: ColorConstants.textPrimary, fontWeight: FontWeight.w700))
                      else
                        RainbowText(widget.arguments.peerNickname, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                      if (_peerTyping)
                        const Text('escribiendo...', style: TextStyle(fontSize: 11, color: ColorConstants.textSecondary, fontStyle: FontStyle.italic))
                      else if (subtitle.isNotEmpty)
                        Text(subtitle, style: const TextStyle(fontSize: 11, color: ColorConstants.textSecondary)),
                      if (_isMuted)
                        const Text('silenciado', style: TextStyle(fontSize: 10, color: ColorConstants.textSecondary)),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
        centerTitle: false,
        actions: _selectionMode
            ? [
                IconButton(
                  tooltip: 'Cancelar selección',
                  icon: const Icon(Icons.close, color: Colors.black),
                  onPressed: _clearSelection,
                ),
                IconButton(
                  tooltip: 'Eliminar seleccionados',
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  onPressed: _deleteSelectedMessages,
                ),
              ]
            : [
                _buildTopAction(
                  icon: Icons.call,
                  tooltip: 'Llamada de voz',
                  onTap: () => _makeAgoraCall(isVideo: false),
                ),
                _buildTopAction(
                  icon: Icons.videocam,
                  tooltip: 'Videollamada',
                  onTap: () => _makeAgoraCall(isVideo: true),
                ),
                if (_groupChatId.startsWith('order-'))
                  _buildTopAction(
                    icon: Icons.radio,
                    tooltip: 'Radio de la orden',
                    onTap: _openOrderRadioPanel,
                  ),
                _buildTopAction(
                  icon: Icons.checklist,
                  tooltip: 'Seleccionar mensajes',
                  onTap: () => _toggleSelectionMode(),
                ),
                _buildTopAction(
                  icon: Icons.more_vert,
                  tooltip: 'Más opciones',
                  iconColor: Colors.black,
                  onTap: () {
                    showMenu<String>(
                      context: context,
                      position: const RelativeRect.fromLTRB(1000, 80, 12, 0),
                      items: [
                        const PopupMenuItem(
                          value: 'search',
                          child: Row(children: [
                            Icon(Icons.search, size: 18, color: Colors.grey),
                            SizedBox(width: 8),
                            Text('Buscar en el chat'),
                          ]),
                        ),
                        PopupMenuItem(
                          value: 'info',
                          child: Row(children: [
                            Icon(Icons.info_outline, size: 18, color: Colors.grey),
                            SizedBox(width: 8),
                            Text('Info del contacto'),
                          ]),
                        ),
                        PopupMenuItem(
                          value: 'media',
                          child: Row(children: [
                            Icon(Icons.perm_media_outlined, size: 18, color: Colors.grey),
                            SizedBox(width: 8),
                            Text('Fotos, videos y archivos'),
                          ]),
                        ),
                        PopupMenuItem(

                          child: Row(children: [
                            Icon(_isMuted ? Icons.notifications_active : Icons.notifications_off, size: 18, color: Colors.grey),
                            const SizedBox(width: 8),
                            Text(_isMuted ? 'Activar notificaciones' : 'Silenciar'),
                          ]),
                        ),
                        PopupMenuItem(
                          value: 'block',
                          child: Row(children: [
                            Icon(_isBlocked ? Icons.lock_open : Icons.block, size: 18, color: _isBlocked ? Colors.green : Colors.red),
                            const SizedBox(width: 8),
                            Text(_isBlocked ? 'Desbloquear usuario' : 'Bloquear usuario'),
                          ]),
                        ),
                      ],
                    ).then((val) {
                      if (val == null) return;
                      _handleAppBarMenu(val);
                    });
                  },
                ),
              ],
      ),
      body: SafeArea(
        child: PopScope(
          child: Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(painter: _ChatBackdropPainter()),
                ),
              ),
              Column(
                children: [
                  if (_groupChatId.startsWith('order-') && _viewerIsAgente) _buildGpsBanner(),
                  if (_pinnedMessage != null)
                    GestureDetector(
                      onTap: () => _scrollToMessage(_pinnedMessage!['msgId'] ?? ''),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          border: Border(bottom: BorderSide(color: Colors.amber.shade200)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.push_pin, size: 14, color: Colors.amber),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _pinnedMessage!['content'] as String? ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13, color: Colors.black87),
                              ),
                            ),
                            GestureDetector(
                              onTap: () => _togglePin(_pinnedMessage!['msgId'] ?? '', ''),
                              child: const Icon(Icons.close, size: 16, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                    ),
                  _buildEncryptionBanner(),
                  _buildListMessage(),
                  if (_isBlocked || _blockedByPeer)
                    Container(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                      color: Colors.grey.shade200,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.block, color: Colors.grey, size: 18),
                          const SizedBox(width: 8),
                          Text(
                            _isBlocked ? 'Has bloqueado a este usuario' : 'No puedes enviar mensajes',
                            style: const TextStyle(color: Colors.grey, fontSize: 13),
                          ),
                          if (_isBlocked) ...[
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: _toggleBlock,
                              child: const Text('Desbloquear',
                                  style: TextStyle(color: ColorConstants.primaryColor, fontSize: 13, fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ],
                      ),
                    )
                  else
                    _buildInput(),
                ],
              ),
              Positioned(
                child: _isLoading ? LoadingView() : SizedBox.shrink(),
              ),
            ],
          ),
          canPop: false,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) return;
            _onBackPress();
          },
        ),
      ),
    );
  }

  Widget _buildGpsBanner() {
    if (_motoGps == null) {
      // No GPS data yet — show waiting state
      return Container(
        color: const Color(0xFFf0fdf4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.location_searching, size: 18, color: Colors.grey),
            const SizedBox(width: 8),
            const Text('Esperando ubicación del motoboy...', style: TextStyle(color: Colors.grey, fontSize: 12)),
          ],
        ),
      );
    }
    final gps = _motoGps!;
    final lat = (gps['lat'] as num?)?.toDouble();
    final lng = (gps['lng'] as num?)?.toDouble();
    final updatedAt = gps['updatedAt'] as int?;
    final online = gps['online'] as bool? ?? false;

    if (lat == null || lng == null) return const SizedBox.shrink();

    String agoText = '';
    if (updatedAt != null) {
      final mins = ((DateTime.now().millisecondsSinceEpoch - updatedAt) / 60000).round();
      agoText = mins < 1 ? 'ahora mismo' : 'hace ${mins} min';
    }

    return GestureDetector(
      onTap: () async {
        final url = Uri.parse('https://maps.google.com/?q=$lat,$lng');
        if (await canLaunchUrl(url)) launchUrl(url, mode: LaunchMode.externalApplication);
      },
      child: Container(
        color: const Color(0xFFf0fdf4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header con toggle ocultar
            GestureDetector(
              onTap: () => setState(() => _gpsBannerExpanded = !_gpsBannerExpanded),
              child: Container(
                color: const Color(0xFF128C7E),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                child: Row(
                  children: [
                    Container(
                      width: 8, height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: online ? Colors.greenAccent : Colors.grey,
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Icon(Icons.directions_bike, size: 13, color: Colors.white),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        'Ubicación del motoboy${agoText.isNotEmpty ? '  ·  $agoText' : ''}',
                        style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w600),
                      ),
                    ),
                    Icon(
                      _gpsBannerExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                      size: 16, color: Colors.white,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _gpsBannerExpanded ? 'Ocultar' : 'Ver mapa',
                      style: const TextStyle(color: Colors.white, fontSize: 10),
                    ),
                  ],
                ),
              ),
            ),
            // Mapa colapsable
            AnimatedCrossFade(
              firstChild: SizedBox(
                height: 220,
                child: Stack(
                  children: [
                    _LiveMiniMap(lat: lat, lng: lng, nickname: widget.arguments.peerNickname),
                    Positioned(
                      top: 6, right: 6,
                      child: GestureDetector(
                        onTap: () async {
                          final url = Uri.parse('https://maps.google.com/?q=$lat,$lng');
                          if (await canLaunchUrl(url)) launchUrl(url, mode: LaunchMode.externalApplication);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.open_in_new, size: 11, color: Colors.white),
                              SizedBox(width: 4),
                              Text('Google Maps', style: TextStyle(color: Colors.white, fontSize: 10)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              secondChild: const SizedBox(height: 0),
              crossFadeState: _gpsBannerExpanded ? CrossFadeState.showFirst : CrossFadeState.showSecond,
              duration: const Duration(milliseconds: 220),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStickerImage(String content) {
    if (content.startsWith('http')) {
      return Image.network(
        content,
        width: 120,
        height: 120,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => const Icon(Icons.broken_image),
      );
    }
    return Image.asset(
      'images/$content.gif',
      width: 120,
      height: 120,
      fit: BoxFit.cover,
    );
  }

  Widget _buildInput() {
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: ColorConstants.divider, width: 1)),
        color: Color(0xFFF6F7F9),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Reply preview bar
          if (_replyTo != null) _buildReplyPreviewBar(),
          if (_isSharingLiveLocation)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: const Color(0xFFEFFAF5),
              child: Row(
                children: [
                  const Icon(Icons.near_me, size: 16, color: Color(0xFF128C7E)),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Compartiendo ubicación en vivo',
                      style: TextStyle(
                        fontSize: 12,
                        color: Color(0xFF0F5132),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _stopLiveLocation,
                    style: TextButton.styleFrom(
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      'Dejar de compartir',
                      style: TextStyle(
                        fontSize: 12,
                        color: Color(0xFFC62828),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_showEmojiPicker)
            ChatMediaPanel(
              onEmojiSelected: (emoji) {
                final currentText = _chatInputController.text;
                final selection = _chatInputController.selection;
                final newText = currentText.replaceRange(
                  selection.start,
                  selection.end,
                  emoji,
                );
                _chatInputController.value = TextEditingValue(
                  text: newText,
                  selection: TextSelection.collapsed(
                    offset: selection.start + emoji.length,
                  ),
                );
              },
              onStickerSelected: (stickerUrl) {
                setState(() => _showEmojiPicker = false);
                _onSendMessage(stickerUrl, TypeMessage.image);
              },
            ),
          if (_showAttachPanel)
            Container(
              margin: const EdgeInsets.fromLTRB(12, 10, 12, 6),
              padding: const EdgeInsets.fromLTRB(10, 14, 10, 10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: const Color(0xFFE6ECEA)),
              ),
              child: GridView.count(
                shrinkWrap: true,
                crossAxisCount: 3,
                childAspectRatio: 1.12,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  _buildAttachOption(Icons.insert_drive_file, 'Documento', const Color(0xFF5B5BD6), () {
                    setState(() => _showAttachPanel = false);
                    _pickAndSendDocument();
                  }),
                  _buildAttachOption(Icons.camera_alt, 'Cámara', const Color(0xFFE94B6B), () {
                    setState(() => _showAttachPanel = false);
                    _pickImage(source: ImageSource.camera).then((isSuccess) {
                      if (isSuccess) _uploadFile();
                    });
                  }),
                  _buildAttachOption(Icons.photo, 'Fotos y videos', const Color(0xFF8E4FD6), () {
                    setState(() => _showAttachPanel = false);
                    _pickAndSendMultipleImages();
                  }),
                  _buildAttachOption(Icons.headphones, 'Audio', const Color(0xFFF0852B), () {
                    setState(() => _showAttachPanel = false);
                    _startRecording();
                  }),
                  _buildAttachOption(Icons.location_on, 'Ubicación', const Color(0xFF1FAD5B), () {
                    setState(() => _showAttachPanel = false);
                    _shareLocation();
                  }),
                  _buildAttachOption(Icons.person, 'Contacto', const Color(0xFF2196F3), () {
                    setState(() => _showAttachPanel = false);
                    Fluttertoast.showToast(msg: 'Contactos próximamente');
                  }),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: const Color(0xFFE1E5E9), width: 1),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            onTapOutside: (_) => Utilities.closeKeyboard(),
                            onTap: () => setState(() {
                              _showAttachPanel = false;
                              _showStickerPanel = false;
                              _showEmojiPicker = false;
                            }),
                            onChanged: _onTypingChanged,
                            keyboardType: TextInputType.multiline,
                            textInputAction: TextInputAction.newline,
                            minLines: 1,
                            maxLines: 6,
                            onSubmitted: (_) {
                              _onSendMessage(_chatInputController.text, TypeMessage.text);
                              _focusNode.requestFocus();
                            },
                            style: const TextStyle(color: ColorConstants.textPrimary, fontSize: 15),
                            controller: _chatInputController,
                            decoration: InputDecoration.collapsed(
                              hintText: _isRecording ? 'Grabando... $_recordSeconds s' : 'Type message ...',
                              hintStyle: TextStyle(color: _isRecording ? Colors.red : ColorConstants.greyColor),
                            ),
                            focusNode: _focusNode,
                            enabled: !_isRecording,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.emoji_emotions_outlined, color: ColorConstants.textSecondary, size: 20),
                          onPressed: () {
                            _focusNode.unfocus();
                            setState(() {
                              _showAttachPanel = false;
                              _showStickerPanel = false;
                              _showEmojiPicker = !_showEmojiPicker;
                            });
                          },
                        ),
                        IconButton(
                          icon: const Icon(Icons.attach_file_rounded, color: ColorConstants.textSecondary, size: 20),
                          onPressed: () {
                            _focusNode.unfocus();
                            setState(() {
                              _showStickerPanel = false;
                              _showEmojiPicker = false;
                              _showAttachPanel = !_showAttachPanel;
                            });
                          },
                        ),
                        IconButton(
                          icon: const Icon(Icons.camera_alt_outlined, color: ColorConstants.textSecondary, size: 20),
                          onPressed: () {
                            _pickImage(source: ImageSource.camera).then((isSuccess) {
                              if (isSuccess) _uploadFile();
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _chatInputController,
                  builder: (_, value, __) {
                    final hasText = value.text.trim().isNotEmpty;
                    if (_isRecording) {
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.cancel, color: Colors.grey),
                            onPressed: _cancelRecording,
                          ),
                          IconButton(
                            icon: const Icon(Icons.send, color: Colors.green),
                            onPressed: _stopAndSendRecording,
                          ),
                        ],
                      );
                    }
                    return Container(
                      decoration: const BoxDecoration(color: Color(0xFF25D366), shape: BoxShape.circle),
                      child: IconButton(
                        icon: Icon(hasText ? Icons.send : Icons.mic, color: Colors.white, size: 20),
                        color: ColorConstants.primaryColor,
                        onPressed: hasText
                            ? () => _onSendMessage(_chatInputController.text, TypeMessage.text)
                            : _startRecording,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopAction({required IconData icon, required VoidCallback onTap, required String tooltip, Color? iconColor}) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFE7F7F1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: IconButton(
        icon: Icon(icon, color: iconColor ?? const Color(0xFF22C58B), size: 20),
        tooltip: tooltip,
        splashRadius: 18,
        onPressed: onTap,
      ),
    );
  }

  Widget _buildAttachOption(IconData icon, String label, Color color, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: Colors.white, size: 26),
          ),
          const SizedBox(height: 7),
          Text(label, style: const TextStyle(fontSize: 12, color: ColorConstants.textPrimary)),
        ],
      ),
    );
  }

  Future<void> _checkIncomingCall() async {
    if (!mounted || _listMessage.isEmpty || _callDialogVisible) return;
    // Most recent message is first in the reversed list
    final doc = _listMessage.first;
    final type = doc.get(FirestoreConstants.type) as int? ?? -1;
    if (type != TypeMessage.videoCall && type != TypeMessage.audioCall) return;
    final idFrom = doc.get(FirestoreConstants.idFrom) as String? ?? '';
    if (idFrom == _currentUserId) return; // I sent it, no dialog needed
    final docId = doc.id;
    if (docId == _lastShownCallId) return; // Already shown
    // Only show for recent calls (< 2 min)
    final ts = int.tryParse(doc.get(FirestoreConstants.timestamp)?.toString() ?? '0') ?? 0;
    final age = DateTime.now().millisecondsSinceEpoch - ts;
    if (age > 120000) return;

    final isVideo = type == TypeMessage.videoCall;
    final roomName = doc.get(FirestoreConstants.content) as String? ?? '';

    // La llamada solo debe sonar si sigue "ringing" en el doc calls/{roomName}.
    // Si el que llama ya colgó/canceló (ended/declined/accepted), NO mostramos
    // el popup fantasma al volver al chat.
    if (roomName.isNotEmpty) {
      try {
        final callSnap = await FirebaseFirestore.instance
            .collection('calls')
            .doc(roomName)
            .get();
        final callStatus = (callSnap.data()?['status'] as String?) ?? '';
        if (callSnap.exists && callStatus != 'ringing') {
          _lastShownCallId = docId; // no volver a evaluar esta llamada
          return;
        }
      } catch (_) {
        // Si no se puede leer el estado, seguimos con el comportamiento previo.
      }
    }

    if (!mounted || _callDialogVisible) return;
    _lastShownCallId = docId;

    // Mientras el popup está abierto, escuchamos el doc de la llamada para
    // cerrarlo automáticamente si el que llama cuelga o cancela.
    StreamSubscription? callWatch;
    if (roomName.isNotEmpty) {
      callWatch = FirebaseFirestore.instance
          .collection('calls')
          .doc(roomName)
          .snapshots()
          .listen((snap) {
        final st = (snap.data()?['status'] as String?) ?? '';
        if ((st == 'ended' || st == 'declined') && _callDialogVisible && mounted) {
          _callDialogVisible = false;
          Navigator.of(context, rootNavigator: true).pop();
        }
      });
    }

    _callDialogVisible = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(isVideo ? Icons.videocam : Icons.call, color: Colors.green, size: 28),
            const SizedBox(width: 10),
            Text(isVideo ? 'Videollamada entrante' : 'Llamada entrante'),
          ],
        ),
        content: Text('${widget.arguments.peerNickname} te está llamando'),
        actions: [
          TextButton(
            onPressed: () {
              _callDialogVisible = false;
              if (roomName.isNotEmpty) {
                CallService.declineCall(roomName).catchError((_) {});
              }
              Navigator.of(context, rootNavigator: true).pop();
            },
            child: const Text('Rechazar', style: TextStyle(color: Colors.red)),
          ),
          ElevatedButton.icon(
            onPressed: () {
              _callDialogVisible = false;
              Navigator.of(context, rootNavigator: true).pop();
              Navigator.push(
                context,
                MaterialPageRoute(
                  fullscreenDialog: true,
                  builder: (_) => AgoraCallPage(
                    callId: roomName,
                    peerName: widget.arguments.peerNickname,
                    peerAvatar: widget.arguments.peerAvatar,
                    isVideo: isVideo,
                    isCaller: false,
                  ),
                ),
              );
            },
            icon: Icon(isVideo ? Icons.videocam : Icons.call, size: 16),
            label: const Text('Contestar'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    ).then((_) {
      _callDialogVisible = false;
      callWatch?.cancel();
    });
  }

  Widget _buildEncryptionBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      alignment: Alignment.center,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF3C4),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: const [
            Icon(Icons.lock, size: 13, color: Color(0xFF8A6D00)),
            SizedBox(width: 6),
            Flexible(
              child: Text(
                'Los mensajes están cifrados de extremo a extremo. Nadie fuera de este chat puede leerlos.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFF8A6D00), fontSize: 11, height: 1.3),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildListMessage() {
    return Flexible(
      child: _groupChatId.isNotEmpty
          ? StreamBuilder<QuerySnapshot>(
              key: ValueKey('chat_stream_$_groupChatId'),
              stream: _chatProvider.getChatStream(_groupChatId, _limit),
              builder: (_, snapshot) {
                // DEBUG: Show error if Firebase fails
                if (snapshot.hasError) {
                  final errorMsg = snapshot.error.toString();
                  debugPrint('🔴 FIRESTORE ERROR: $errorMsg');
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.error_outline, color: Colors.red, size: 48),
                          const SizedBox(height: 12),
                          const Text('Error de conexión', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.red.shade50,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.red.shade200),
                            ),
                            child: SelectableText(
                              errorMsg,
                              style: const TextStyle(fontSize: 12, color: Colors.red),
                            ),
                          ),
                          const SizedBox(height: 16),
                          ElevatedButton.icon(
                            onPressed: () => setState(() {}),
                            icon: const Icon(Icons.refresh),
                            label: const Text('Reintentar'),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                if (snapshot.hasData) {
                  _listMessage = snapshot.data!.docs;
                  // Check for incoming call
                  WidgetsBinding.instance.addPostFrameCallback((_) => _checkIncomingCall());
                  if (_listMessage.length > 0) {
                    return ListView.builder(
                      padding: EdgeInsets.all(10),
                      itemBuilder: (_, index) => _buildItemMessage(index, snapshot.data?.docs[index]),
                      itemCount: snapshot.data?.docs.length,
                      reverse: true,
                      controller: _listScrollController,
                    );
                  } else {
                    return const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.chat_bubble_outline, size: 48, color: ColorConstants.greyColor),
                          SizedBox(height: 12),
                          Text('Aún no hay mensajes',
                              style: TextStyle(color: ColorConstants.textSecondary, fontSize: 15)),
                          SizedBox(height: 4),
                          Text('Envía el primero para empezar la conversación',
                              style: TextStyle(color: ColorConstants.greyColor, fontSize: 12)),
                        ],
                      ),
                    );
                  }
                } else {
                  return Center(
                    child: CircularProgressIndicator(
                      color: ColorConstants.themeColor,
                    ),
                  );
                }
              },
            )
          : Center(
              child: CircularProgressIndicator(
                color: ColorConstants.themeColor,
              ),
            ),
    );
  }
}

/// Mini mapa Leaflet/OSM que sigue la posici\u00f3n en vivo del motoboy.
class _LiveMiniMap extends StatefulWidget {
  const _LiveMiniMap({required this.lat, required this.lng, required this.nickname});
  final double lat;
  final double lng;
  final String nickname;

  @override
  State<_LiveMiniMap> createState() => _LiveMiniMapState();
}

class _LiveMiniMapState extends State<_LiveMiniMap> {
  late final MapController _ctrl = MapController();

  @override
  void didUpdateWidget(covariant _LiveMiniMap old) {
    super.didUpdateWidget(old);
    if (old.lat != widget.lat || old.lng != widget.lng) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try { _ctrl.move(LatLng(widget.lat, widget.lng), _ctrl.camera.zoom); } catch (_) {}
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final point = LatLng(widget.lat, widget.lng);
    final initial = (widget.nickname.isNotEmpty ? widget.nickname[0] : '?').toUpperCase();
    return FlutterMap(
      mapController: _ctrl,
      options: MapOptions(
        initialCenter: point,
        initialZoom: 15,
      ),
      children: [
        TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.lamano.clonewhatsapp',
        ),
        MarkerLayer(markers: [
          Marker(
            point: point,
            width: 40,
            height: 40,
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFF128C7E), width: 2.5),
                boxShadow: const [
                  BoxShadow(color: Color(0x44128C7E), blurRadius: 8, spreadRadius: 2),
                ],
              ),
              alignment: Alignment.center,
              child: Text(
                initial,
                style: const TextStyle(
                  color: Color(0xFF128C7E),
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
          ),
        ]),
      ],
    );
  }
}

class _ChatBackdropPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final base = Paint()..color = const Color(0xFFE9E4DA);
    canvas.drawRect(Offset.zero & size, base);

    final dot = Paint()..color = const Color(0x14FFFFFF);
    const gap = 34.0;
    for (double y = 0; y < size.height + gap; y += gap) {
      for (double x = ((y ~/ gap) % 2 == 0 ? 10 : 24); x < size.width + gap; x += gap) {
        canvas.drawCircle(Offset(x, y), 2.2, dot);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class ChatPageArguments {
  final String peerId;
  final String peerAvatar;
  final String peerNickname;
  final String? customGroupChatId;
  final String? peerLamanoId;

  ChatPageArguments({
    required this.peerId,
    required this.peerAvatar,
    required this.peerNickname,
    this.customGroupChatId,
    this.peerLamanoId,
  });
}
