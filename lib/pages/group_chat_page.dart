import 'package:flutter_chat_demo/services/gps_ws_service.dart';
import 'package:flutter_chat_demo/services/live_location_service.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_demo/constants/constants.dart';
import 'package:flutter_chat_demo/constants/alert_types.dart';
import 'package:flutter_chat_demo/pages/pages.dart';
import 'package:flutter_chat_demo/providers/providers.dart';
import 'package:flutter_chat_demo/utils/utilities.dart';
import 'package:flutter_chat_demo/widgets/widgets.dart';
import 'package:flutter_chat_demo/widgets/rainbow_text.dart';
import 'package:flutter_chat_demo/widgets/location_map_bubble.dart';
import 'package:flutter_chat_demo/widgets/chat_media_panel.dart';
import 'package:flutter_chat_demo/widgets/group_radio_widget.dart';

import 'package:fluttertoast/fluttertoast.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:gal/gal.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import '../services/call_service.dart';
import '../services/live_location_service.dart';

class GroupChatPage extends StatefulWidget {
  const GroupChatPage({super.key, required this.arguments});
  final GroupChatArguments arguments;

  @override
  State<GroupChatPage> createState() => _GroupChatPageState();
}

class _GroupChatPageState extends State<GroupChatPage> {
  late final String _currentUserId;
  late final String _currentNickname;
  late final String _currentRolId;

  List<QueryDocumentSnapshot> _listMessage = [];
  int _limit = 20;
  final _limitIncrement = 20;

  File? _imageFile;
  bool _isLoading = false;
  bool _showAttachPanel = false;
  bool _showStickerPanel = false;
  bool _showEmojiPicker = false;
  String _imageUrl = '';

  // Reply to message
  Map<String, dynamic>? _replyTo;

  // Typing indicators
  Map<String, bool> _typingUsers = {};
  StreamSubscription? _groupTypingSub;
  bool _isCurrentlyMarkedTyping = false;
  DateTime _lastTypingWrite = DateTime.fromMillisecondsSinceEpoch(0);

  // Mute
  int _mutedUntil = 0;

  // Disappearing messages
  int _disappearingSeconds = 0; // 0 = off
  Timer? _disappearTimer;
  final Map<String, double> _fadingMessages = {}; // msgId -> opacity (1.0→0.0)

  // Pinned message
  Map<String, dynamic>? _pinnedMessage;

  // Custom text color
  Color _myBubbleColor = ColorConstants.bgSent;

  // Video playback
  final Map<String, VideoPlayerController> _videoControllers = {};

  // Audio recording & playback
  final _audioRecorder = AudioRecorder();
  final _audioPlayer = AudioPlayer();
  StreamSubscription<PlayerState>? _audioStateSub;
  bool _isRecording = false;
  String? _recordingPath;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  String? _playingUrl;
  double _audioSpeed = 1.0;

  // Live location
  bool _isSharingLiveLocation = false;
  String? _activeLiveLocationDocId;

  // Quick alerts
  bool _showAlertPanel = false;

  // KLK party overlay
  OverlayEntry? _partyOverlay;
  String? _lastKnownFirstMsgId;

  final _chatInputController = TextEditingController();
  final _listScrollController = ScrollController();
  final Map<String, GlobalKey> _messageKeys = {};
  final _focusNode = FocusNode();
  final Set<String> _selectedMessageIds = {};
  bool _selectionMode = false;

  // @menciones
  List<Map<String, String>> _groupMembers = []; // [{uid, name, avatar}]
  List<Map<String, String>> _mentionSuggestions = [];
  bool _showMentionSuggestions = false;

  // Búsqueda en chat
  bool _searchMode = false;
  final _searchController = TextEditingController();
  String _searchQuery = '';

  // Editar mensaje
  String? _editingMessageId;
  String? _editingOriginalContent;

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
    _currentUserId = _authProvider.userFirebaseId ?? '';
    _currentNickname = _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Usuario';
    _currentRolId = _authProvider.prefs.getString(FirestoreConstants.rolId) ?? '';
    _resetMyUnread();
    _loadMyBubbleColor();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startGroupTypingStream();
      // Si rolId no está en prefs, cargarlo desde Firestore
      if (_currentRolId.isEmpty && _currentUserId.isNotEmpty) {
        FirebaseFirestore.instance
            .collection(FirestoreConstants.pathUserCollection)
            .doc(_currentUserId)
            .get()
            .then((doc) {
          final rolId = (doc.data()?['rol_id'] ?? '').toString();
          if (rolId.isNotEmpty && mounted) {
            _authProvider.prefs.setString(FirestoreConstants.rolId, rolId);
            setState(() => _currentRolId = rolId);
          }
        }).catchError((_) {});
      }
    });
    _mutedUntil = _authProvider.prefs.getInt('muted_until_${widget.arguments.groupId}') ?? 0;
    _loadDisappearingSetting();
    _loadGroupPinnedMessage();
    // Restore live location state if already sharing for this group
    if (LiveLocationService.instance.isSharing &&
        LiveLocationService.instance.activeGroupId == widget.arguments.groupId) {
      _isSharingLiveLocation = true;
      _activeLiveLocationDocId = LiveLocationService.instance.activeDocId;
    }
  }

  void _loadGroupPinnedMessage() {
    FirebaseFirestore.instance
        .collection('groups')
        .doc(widget.arguments.groupId)
        .snapshots()
        .listen((snap) {
      if (!mounted) return;
      final pin = snap.data()?['pinnedMessage'];
      setState(() => _pinnedMessage = pin != null ? Map<String, dynamic>.from(pin) : null);
    });
  }

  Future<void> _toggleGroupPin(String messageId, String content) async {
    final ref = FirebaseFirestore.instance.collection('groups').doc(widget.arguments.groupId);
    if (_pinnedMessage != null && _pinnedMessage!['msgId'] == messageId) {
      await ref.update({'pinnedMessage': FieldValue.delete()});
    } else {
      await ref.set({'pinnedMessage': {'msgId': messageId, 'content': content}}, SetOptions(merge: true));
    }
  }

  Future<void> _loadDisappearingSetting() async {
    final doc = await FirebaseFirestore.instance
        .collection('groups')
        .doc(widget.arguments.groupId)
        .get();
    final secs = doc.data()?['disappearingSeconds'] as int? ?? 0;
    if (mounted) setState(() => _disappearingSeconds = secs);
    if (secs > 0) _startDisappearTimer();
  }

  void _startDisappearTimer() {
    _disappearTimer?.cancel();
    _disappearTimer = Timer.periodic(const Duration(seconds: 30), (_) => _processExpiredMessages());
  }

  Future<void> _processExpiredMessages() async {
    if (!mounted) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final toFade = <String>[];
    for (final doc in _listMessage) {
      final data = doc.data() as Map<String, dynamic>;
      final expiresAt = data['expiresAt'] as int? ?? 0;
      if (expiresAt > 0 && expiresAt <= now) {
        toFade.add(doc.id);
      }
    }
    if (toFade.isEmpty) return;

    // Start fade animation
    setState(() {
      for (final id in toFade) _fadingMessages[id] = 0.0;
    });

    // Wait for fade then delete from Firestore
    await Future.delayed(const Duration(milliseconds: 800));
    final groupId = widget.arguments.groupId;
    for (final id in toFade) {
      FirebaseFirestore.instance
          .collection(FirestoreConstants.pathMessageCollection)
          .doc(groupId)
          .collection(groupId)
          .doc(id)
          .delete()
          .catchError((_) {});
    }
    if (mounted) setState(() {
      for (final id in toFade) _fadingMessages.remove(id);
    });
  }

  void _showDisappearingDialog(bool isCreator) {
    if (!isCreator) {
      Fluttertoast.showToast(msg: 'Solo el administrador puede cambiar esto');
      return;
    }
    // 5 opciones de 10 min en 10 min hasta 1 hora, cada una con color distinto
    final options = [
      {'label': 'Desactivar',  'secs': 0,    'color': const Color(0xFF9E9E9E), 'icon': '🚫'},
      {'label': '10 minutos',  'secs': 600,  'color': const Color(0xFF4CAF50), 'icon': '🟢'},
      {'label': '20 minutos',  'secs': 1200, 'color': const Color(0xFF8BC34A), 'icon': '🟡'},
      {'label': '30 minutos',  'secs': 1800, 'color': const Color(0xFFFF9800), 'icon': '🟠'},
      {'label': '40 minutos',  'secs': 2400, 'color': const Color(0xFFFF5722), 'icon': '🔴'},
      {'label': '1 hora',      'secs': 3600, 'color': const Color(0xFFF44336), 'icon': '🔥'},
    ];
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Text('⏳', style: TextStyle(fontSize: 22)),
            SizedBox(width: 8),
            Text('Mensajes temporales', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Los mensajes se eliminarán automáticamente.\n⚠️ ¡Una vez activado no hay vuelta atrás!',
              style: TextStyle(fontSize: 12, color: Colors.grey),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            ...options.map((o) {
              final color = o['color'] as Color;
              final isSelected = (_disappearingSeconds == (o['secs'] as int));
              return Container(
                margin: const EdgeInsets.symmetric(vertical: 3),
                decoration: BoxDecoration(
                  color: isSelected ? color.withOpacity(0.15) : Colors.transparent,
                  border: Border.all(color: isSelected ? color : Colors.grey.shade300, width: isSelected ? 2 : 1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: RadioListTile<int>(
                  dense: true,
                  title: Row(
                    children: [
                      Text(o['icon'] as String, style: const TextStyle(fontSize: 18)),
                      const SizedBox(width: 8),
                      Text(
                        o['label'] as String,
                        style: TextStyle(
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                          color: isSelected ? color : null,
                        ),
                      ),
                    ],
                  ),
                  value: o['secs'] as int,
                  groupValue: _disappearingSeconds,
                  activeColor: color,
                  onChanged: (val) async {
                    Navigator.pop(context);
                    final secs = val ?? 0;
                    await FirebaseFirestore.instance
                        .collection('groups')
                        .doc(widget.arguments.groupId)
                        .update({'disappearingSeconds': secs});
                    setState(() => _disappearingSeconds = secs);
                    if (secs > 0) {
                      _startDisappearTimer();
                      Fluttertoast.showToast(msg: '⏳ Mensajes se eliminarán en: ${o['label']}');
                    } else {
                      _disappearTimer?.cancel();
                      Fluttertoast.showToast(msg: '✅ Mensajes temporales desactivados');
                    }
                  },
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Future<void> _loadMyBubbleColor() async {
    final prefs = await SharedPreferences.getInstance();
    final colorValue = prefs.getInt('myBubbleColor');
    if (colorValue != null && mounted) setState(() => _myBubbleColor = Color(colorValue));
  }

  void _startGroupTypingStream() {
    _groupTypingSub?.cancel();
    _groupTypingSub = _chatProvider.getGroupTypingStream(widget.arguments.groupId).listen((snap) {
      if (!mounted) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      final map = <String, bool>{};
      for (final doc in snap.docs) {
        if (doc.id == _currentUserId) continue;
        final data = doc.data() as Map<String, dynamic>;
        final isTyping = data['isTyping'] as bool? ?? false;
        final ts = data['ts'] as int? ?? 0;
        if (isTyping && now - ts < 10000) map[doc.id] = true;
      }
      setState(() => _typingUsers = map);
    });
  }

  // Antes: escribía a Firestore en CADA tecla presionada (sin debounce de
  // entrada). En un grupo de 73 miembros, cada persona escribiendo un
  // mensaje normal generaba decenas de escrituras solo para el indicador
  // "escribiendo...". Ahora solo escribimos `isTyping:true` UNA VEZ al
  // empezar a escribir; mientras sigue tecleando solo se reinicia el timer
  // local de apagado, sin volver a tocar Firestore hasta los 5s de inactividad.
  // Escribe `isTyping:true` como máximo cada 8 s mientras se teclea (el
  // receptor descarta lo que tenga más de 10 s). No se escribe `false` al
  // dejar de teclear: expira solo. Sí al borrar el texto, enviar o salir.
  void _onTypingChanged(String val) {
    _handleMentionInput(val);
    if (val.isEmpty) {
      if (_isCurrentlyMarkedTyping) {
        _isCurrentlyMarkedTyping = false;
        _chatProvider.setTyping(widget.arguments.groupId, _currentUserId, false);
      }
      return;
    }
    final now = DateTime.now();
    if (!_isCurrentlyMarkedTyping || now.difference(_lastTypingWrite) > const Duration(seconds: 8)) {
      _isCurrentlyMarkedTyping = true;
      _lastTypingWrite = now;
      _chatProvider.setTyping(widget.arguments.groupId, _currentUserId, true);
    }
  }

  Future<void> _resetMyUnread() async {
    if (_currentUserId.isEmpty) return;
    try {
      await FirebaseFirestore.instance
          .collection('groups')
          .doc(widget.arguments.groupId)
          .set({
        'unreadCounts': {_currentUserId: 0},
      }, SetOptions(merge: true));
    } catch (_) {}
    _markGroupMessagesRead();
  }

  Future<void> _markGroupMessagesRead() async {
    final groupId = widget.arguments.groupId;
    final snap = await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(groupId)
        .collection(groupId)
        .orderBy(FirestoreConstants.timestamp, descending: true)
        .limit(30)
        .get();
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = FirebaseFirestore.instance.batch();
    for (final doc in snap.docs) {
      final data = doc.data();
      final idFrom = data[FirestoreConstants.idFrom] as String? ?? '';
      if (idFrom == _currentUserId) continue; // no marcar los propios
      final readBy = Map<String, dynamic>.from(data['readBy'] as Map? ?? {});
      if (!readBy.containsKey(_currentUserId)) {
        batch.update(doc.reference, {'readBy.$_currentUserId': now});
      }
    }
    batch.commit().catchError((_) {});
  }

  void _showReadBySheet(String messageId) async {
    final groupId = widget.arguments.groupId;
    final doc = await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(groupId)
        .collection(groupId)
        .doc(messageId)
        .get();
    final readBy = Map<String, dynamic>.from(doc.data()?['readBy'] as Map? ?? {});
    if (!mounted) return;
    // Load member names
    if (_groupMembers.isEmpty) await _loadGroupMembers();
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Visto por', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            const Divider(height: 1),
            if (readBy.isEmpty)
              const Padding(padding: EdgeInsets.all(16), child: Text('Nadie ha leído este mensaje aún'))
            else
              ...readBy.entries.map((e) {
                final member = _groupMembers.firstWhere((m) => m['uid'] == e.key, orElse: () => {'uid': e.key, 'name': e.key, 'avatar': ''});
                final dt = DateTime.fromMillisecondsSinceEpoch(e.value as int? ?? 0);
                return ListTile(
                  leading: CircleAvatar(
                    backgroundImage: (member['avatar'] ?? '').isNotEmpty ? NetworkImage(member['avatar']!) : null,
                    backgroundColor: ColorConstants.greyColor2,
                    child: (member['avatar'] ?? '').isEmpty ? Text((member['name'] ?? '?')[0].toUpperCase()) : null,
                  ),
                  title: Text(member['name'] ?? e.key),
                  trailing: Text('${dt.hour.toString().padLeft(2,'0')}:${dt.minute.toString().padLeft(2,'0')}',
                      style: const TextStyle(color: Colors.grey, fontSize: 12)),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupTicks(Map<String, dynamic> readBy, List<String> memberUids) {
    // Remove own UID and sender
    final others = memberUids.where((uid) => uid != _currentUserId).toList();
    if (others.isEmpty) return const SizedBox.shrink();
    final allRead = others.every((uid) => readBy.containsKey(uid));
    final anyRead = readBy.isNotEmpty;
    if (allRead) return const Icon(Icons.done_all, size: 13, color: Colors.blue);
    if (anyRead) return const Icon(Icons.done_all, size: 13, color: Colors.grey);
    return const Icon(Icons.check, size: 13, color: Colors.grey);
  }

  Future<void> _changeGroupImage() async {
    try {
      final picker = ImagePicker();
      final xfile = await picker.pickImage(source: ImageSource.gallery, imageQuality: 75);
      if (xfile == null) return;
      Fluttertoast.showToast(msg: 'Subiendo imagen...');
      final url = await _chatProvider.uploadFile(File(xfile.path), 'image');
      await FirebaseFirestore.instance
          .collection('groups')
          .doc(widget.arguments.groupId)
          .update({'groupImage': url});
      Fluttertoast.showToast(msg: '✅ Imagen actualizada', backgroundColor: Colors.green);
    } catch (e) {
      Fluttertoast.showToast(msg: 'Error: $e', backgroundColor: Colors.red);
    }
  }

  @override
  void dispose() {
    // NOTE: live location stream is NOT stopped here intentionally —
    // LiveLocationService is a singleton and survives widget disposal.
    // The user must explicitly stop sharing via the UI button.
    _groupTypingSub?.cancel();
    _disappearTimer?.cancel();
    _recordTimer?.cancel();
    _chatProvider.setTyping(widget.arguments.groupId, _currentUserId, false);
    for (final c in _videoControllers.values) { c.dispose(); }
    _audioStateSub?.cancel();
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
      setState(() => _limit += _limitIncrement);
    }
  }

  void _scrollToMessage(String msgId) {
    final key = _messageKeys[msgId];
    if (key?.currentContext != null) {
      Scrollable.ensureVisible(
        key!.currentContext!,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
        alignment: 0.5,
      );
    }
  }

  void _onFocusChange() {
    if (_focusNode.hasFocus) {}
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
    }
    return false;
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

  Future<void> _uploadFile() async {
    setState(() => _isLoading = true);
    try {
      _imageUrl = await _chatProvider.uploadFile(_imageFile!, 'image');
      setState(() {
        _isLoading = false;
        _onSendMessage(_imageUrl, TypeMessage.image);
      });
    } catch (e) {
      setState(() => _isLoading = false);
      Fluttertoast.showToast(msg: e.toString());
    }
  }

  void _openRadioPanel() {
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
          groupChatId: widget.arguments.groupId,
          groupName: widget.arguments.groupName,
          currentUserId: _currentUserId,
          currentUserName: _currentNickname,
        ),
      ),
    );
  }

  void _onSendMessage(String content, int type) {
    if (content.trim().isEmpty) {
      Fluttertoast.showToast(msg: 'Nada que enviar', backgroundColor: ColorConstants.greyColor);
      return;
    }
    // Si estamos en modo edición, guardar edición en lugar de enviar nuevo
    if (_editingMessageId != null && type == TypeMessage.text) {
      _saveEdit();
      return;
    }
    _chatInputController.clear();
    final extras = <String, dynamic>{};
    if (_replyTo != null) {
      extras['replyTo'] = _replyTo;
      setState(() => _replyTo = null);
    }
    _chatProvider.setTyping(widget.arguments.groupId, _currentUserId, false);
    _isCurrentlyMarkedTyping = false;
    _sendGroupMessage(content, type, extras: extras.isNotEmpty ? extras : null);
    if (_listScrollController.hasClients) {
      _listScrollController.animateTo(0,
          duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    }
  }

  Future<void> _sendGroupMessage(String content, int type,
      {Map<String, dynamic>? extras}) async {
    final groupId = widget.arguments.groupId;
    final ts = DateTime.now().millisecondsSinceEpoch;
    // ID único: milisegundo + sufijo aleatorio para que dos mensajes del mismo
    // milisegundo nunca se sobrescriban. El orden usa el campo timestamp.
    final docId = '${ts}_${Random().nextInt(1000000)}';
    final docRef = FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(groupId)
        .collection(groupId)
        .doc(docId);

    final data = <String, dynamic>{
      FirestoreConstants.idFrom: _currentUserId,
      FirestoreConstants.idTo: '',
      FirestoreConstants.timestamp: ts.toString(),
      FirestoreConstants.content: content,
      FirestoreConstants.type: type,
      'senderName': _currentNickname,
      'senderRolId': _currentRolId,
    };
    if (_disappearingSeconds > 0) {
      data['expiresAt'] = ts + (_disappearingSeconds * 1000);
    }
    // Initialize readBy — sender has already "read" their own message
    data['readBy'] = {_currentUserId: ts};
    if (extras != null) data.addAll(extras);

    try {
      await docRef.set(data);
      _sendGroupPushNotification(content, type);
    } on FirebaseException catch (e) {
      Fluttertoast.showToast(
        msg: 'No se pudo enviar al grupo (${e.code}).',
        backgroundColor: Colors.red,
      );
      debugPrint('Group send failed: code=${e.code} message=${e.message}');
      return;
    } catch (e) {
      Fluttertoast.showToast(
        msg: 'No se pudo enviar al grupo. Revisa conexion/permisos.',
        backgroundColor: Colors.red,
      );
      debugPrint('Group send failed (generic): $e');
      return;
    }

    // Metadata para lista de grupos: último mensaje + contadores de no-leídos.
    final preview = type == TypeMessage.text
        ? (content.length > 40 ? '${content.substring(0, 40)}...' : content)
        : type == TypeMessage.image
            ? '📷 Foto'
            : type == TypeMessage.location
                ? '📍 Ubicación'
                : type == TypeMessage.liveLocation
                    ? '📍 Ubicación en vivo'
                    : type == TypeMessage.audioCall
                        ? '📞 Llamada'
                        : type == TypeMessage.videoCall
                            ? '📹 Videollamada'
                            : type == TypeMessage.video
                                ? '🎥 Video'
                            : type == TypeMessage.alert
                                    ? () {
                                        try {
                                          final d = jsonDecode(content) as Map;
                                          final k = AlertKind.fromId((d['alertKind'] as num).toInt());
                                          return '${k.emoji} ${k.label}';
                                        } catch (_) { return '🚨 Alerta'; }
                                      }()
                            : '💬 Mensaje';

    _updateGroupLastMessageMetadata(groupId: groupId, preview: preview, ts: ts);
  }

  Future<void> _updateGroupLastMessageMetadata({
    required String groupId,
    required String preview,
    required int ts,
  }) async {
    try {
      final groupRef = FirebaseFirestore.instance.collection('groups').doc(groupId);
      final snap = await groupRef.get();
      final rawMembers = snap.data()?['members'];
      final members = <String>{};
      if (rawMembers is List) {
        for (final m in rawMembers) {
          if (m is String && m.isNotEmpty) {
            members.add(m);
            continue;
          }
          if (m is Map) {
            final uid = (m['uid'] ?? m['id'] ?? m['userId'] ?? '').toString();
            if (uid.isNotEmpty) members.add(uid);
          }
        }
      }

      final updates = <String, dynamic>{
        'lastMessage': preview,
        'lastSenderName': _currentNickname,
        'lastSenderId': _currentUserId,
        'lastTimestamp': ts,
      };

      for (final uid in members) {
        if (uid == _currentUserId) continue;
        updates['unreadCounts.$uid'] = FieldValue.increment(1);
      }

      await groupRef.set(updates, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Group metadata update failed for $groupId: $e');
    }
  }

  void _sendGroupPushNotification(String content, int type) {
    http
        .post(
          Uri.parse('http://93.127.135.73/lamano/api_send_message_push.php'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'groupChatId': widget.arguments.groupId,
            'idFrom': _currentUserId,
            'idTo': '',
            'type': type,
            'content': content,
            'senderName': _currentNickname,
          }),
        )
        .timeout(const Duration(seconds: 5))
        .catchError((e) {
      debugPrint('Group push dispatch failed: $e');
    });
  }

  Future<void> _startRecording() async {
    if (!await _audioRecorder.hasPermission()) {
      Fluttertoast.showToast(msg: 'Sin permiso de microfono');
      return;
    }
    final dir = await getTemporaryDirectory();
    _recordingPath = '${dir.path}/group_audio_${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _audioRecorder.start(
      const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 22050),
      path: _recordingPath!,
    );
    _recordSeconds = 0;
    _recordTimer?.cancel();
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _recordSeconds++);
    });
    setState(() => _isRecording = true);
  }

  Future<void> _stopAndSendRecording() async {
    _recordTimer?.cancel();
    final path = await _audioRecorder.stop();
    if (!mounted) return;
    setState(() => _isRecording = false);
    if (path == null) return;
    final file = File(path);
    if (!file.existsSync()) return;
    setState(() => _isLoading = true);
    try {
      final url = await _chatProvider.uploadFile(file, 'audio');
      if (mounted) {
        setState(() => _isLoading = false);
      }
      _onSendMessage(url, TypeMessage.audio);
      _focusNode.requestFocus();
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
      Fluttertoast.showToast(msg: 'Error al subir audio: $e');
    }
  }

  Future<void> _cancelRecording() async {
    _recordTimer?.cancel();
    await _audioRecorder.stop();
    if (!mounted) return;
    setState(() {
      _isRecording = false;
      _recordSeconds = 0;
    });
    Fluttertoast.showToast(msg: 'Grabacion cancelada');
  }

  /// Efecto fiesta: emojis flotando + vibración al recibir KLK MANE ACTIVO
  void _triggerPartyEffect(String senderName) {
    // Vibración
    try { HapticFeedback.heavyImpact(); } catch (_) {}
    Future.delayed(const Duration(milliseconds: 150), () {
      try { HapticFeedback.heavyImpact(); } catch (_) {}
    });
    Future.delayed(const Duration(milliseconds: 300), () {
      try { HapticFeedback.heavyImpact(); } catch (_) {}
    });

    _partyOverlay?.remove();
    _partyOverlay = null;

    final overlay = Overlay.of(context);
    final size = MediaQuery.of(context).size;
    late OverlayEntry entry;
    entry = OverlayEntry(builder: (_) => _PartyOverlay(
      senderName: senderName,
      screenSize: size,
      onDone: () {
        entry.remove();
        if (_partyOverlay == entry) _partyOverlay = null;
      },
    ));
    overlay.insert(entry);
    _partyOverlay = entry;
  }

  /// Envía una alerta rápida con la ubicación actual del usuario al grupo
  /// y la registra en la colección global `alerts` para el mapa en tiempo real.
  Future<void> _sendQuickAlert(AlertKind kind) async {
    setState(() => _showAlertPanel = false);
    Fluttertoast.showToast(msg: 'Obteniendo ubicación...');

    Position? pos;
    try {
      final ok = await Geolocator.isLocationServiceEnabled();
      if (!ok) { Fluttertoast.showToast(msg: 'Activa el GPS'); return; }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        Fluttertoast.showToast(msg: 'Permiso de ubicación denegado'); return;
      }
      pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
    } catch (e) {
      Fluttertoast.showToast(msg: 'Error GPS: $e'); return;
    }

    final ts = DateTime.now().millisecondsSinceEpoch;
    final groupId = widget.arguments.groupId;
    final alertDocId = '${groupId}_${_currentUserId}_$ts';

    // Payload del mensaje de chat
    final payload = jsonEncode({
      'alertKind': kind.id,
      'lat': pos.latitude,
      'lng': pos.longitude,
      'senderName': _currentNickname,
      'ts': ts,
      'alertDocId': alertDocId,
    });

    // 1 – Enviar como mensaje al grupo
    _sendGroupMessage(payload, TypeMessage.alert);

    // 2 – Registrar en colección global `alerts` para el mapa
    await FirebaseFirestore.instance.collection('alerts').doc(alertDocId).set({
      'alertKind': kind.id,
      'lat': pos.latitude,
      'lng': pos.longitude,
      'groupId': groupId,
      'groupName': widget.arguments.groupName,
      'senderId': _currentUserId,
      'senderName': _currentNickname,
      'ts': ts,
      'expireAt': ts + 30 * 60 * 1000, // expira en 30 min
    });

    Fluttertoast.showToast(msg: '${kind.emoji} Alerta enviada');
  }

  Future<void> _startGroupLiveLocation() async {
    if (_isSharingLiveLocation) {
      await _stopGroupLiveLocation();
      return;
    }
    try {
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
      if (permission == LocationPermission.deniedForever ||
          permission == LocationPermission.denied) {
        Fluttertoast.showToast(msg: 'Permiso de ubicación denegado');
        return;
      }
    } catch (e) {
      Fluttertoast.showToast(msg: 'Error GPS: $e');
      return;
    }

    final docId = await LiveLocationService.instance.start(
      userId: _currentUserId,
      nickname: _currentNickname,
      groupId: widget.arguments.groupId,
    );
    if (docId == null) {
      Fluttertoast.showToast(msg: 'Error al iniciar ubicación en vivo');
      return;
    }
    _sendGroupMessage(docId, TypeMessage.liveLocation);
    if (mounted) setState(() {
      _isSharingLiveLocation = true;
      _activeLiveLocationDocId = docId;
    });
    Fluttertoast.showToast(msg: 'Compartiendo ubicación en vivo...');
  }

  Future<void> _stopGroupLiveLocation() async {
    await LiveLocationService.instance.stop();
    if (mounted) {
      setState(() {
        _isSharingLiveLocation = false;
        _activeLiveLocationDocId = null;
      });
    }
  }

  Future<void> _startGroupAgoraCall({required bool isVideo}) async {
    try {
      // Fetch current member list from Firestore
      final groupDoc = await FirebaseFirestore.instance
          .collection('groups')
          .doc(widget.arguments.groupId)
          .get();
      final members = List<String>.from(groupDoc.data()?['members'] ?? []);
      if (members.isEmpty) {
        Fluttertoast.showToast(msg: 'No se encontraron miembros del grupo');
        return;
      }

      final callId = await CallService.startGroupCall(
        callerId: _currentUserId,
        callerName: _currentNickname,
        groupId: widget.arguments.groupId,
        groupName: widget.arguments.groupName,
        memberIds: members,
        isVideo: isVideo,
      );

      if (!mounted) return;

      // Post a call bubble in the group chat
      _onSendMessage(callId, isVideo ? TypeMessage.videoCall : TypeMessage.audioCall);

      // Caller joins immediately
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AgoraCallPage(
            callId: callId,
            peerName: widget.arguments.groupName,
            peerAvatar: '',
            isVideo: isVideo,
            isCaller: true,
            isGroup: true,
          ),
        ),
      );
    } catch (e) {
      Fluttertoast.showToast(msg: 'Error al iniciar llamada grupal: $e');
    }
  }

  Widget _buildGroupCallBubble(String callId, {required bool isVideo}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      constraints: const BoxConstraints(maxWidth: 240),
      decoration: BoxDecoration(
        color: const Color(0xFF1A2A1A),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(isVideo ? Icons.videocam : Icons.phone, color: Colors.greenAccent, size: 18),
          const SizedBox(width: 8),
          Text(
            isVideo ? 'Videollamada grupal' : 'Llamada grupal',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(width: 10),
          GestureDetector(
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => AgoraCallPage(
                    callId: callId,
                    peerName: widget.arguments.groupName,
                    peerAvatar: '',
                    isVideo: isVideo,
                    isCaller: false,
                    isGroup: true,
                  ),
                ),
              );
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.greenAccent.withOpacity(0.15),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.greenAccent, width: 1),
              ),
              child: const Text('Unirse', style: TextStyle(color: Colors.greenAccent, fontSize: 12, fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _shareLocation() async {
    final result = await Navigator.push<LocationShareResult>(
      context,
      MaterialPageRoute(
        builder: (_) => const LocationSharePickerPage(title: 'Enviar ubicación'),
      ),
    );
    if (result == null) return;

    if (result.shareLive) {
      await _startGroupLiveLocation();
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
                      color: active ? Colors.green : (isMe ? Colors.grey : ColorConstants.textSecondary),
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
                    style: TextStyle(color: isMe ? ColorConstants.primaryColor : ColorConstants.textPrimary, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Toca para abrir en Maps',
                    style: TextStyle(color: isMe ? Colors.blue : const Color(0xFF0B7A75), decoration: TextDecoration.underline, fontSize: 12),
                  ),
                ],
                if (!active)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'El usuario dejó de compartir',
                      style: TextStyle(color: isMe ? Colors.grey : ColorConstants.textSecondary, fontSize: 11, fontStyle: FontStyle.italic),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildLocationBubble(String content, {required bool isMe}) {
    final location = _parseLocationContent(content);
    if (location == null) {
      return Container(
        padding: const EdgeInsets.fromLTRB(15, 10, 15, 10),
        constraints: const BoxConstraints(maxWidth: 220),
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
        style: const TextStyle(color: Colors.blue, decoration: TextDecoration.underline),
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
      return selectable ? SelectableText(text, style: TextStyle(color: textColor)) : Text(text, style: TextStyle(color: textColor));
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
            .doc(widget.arguments.groupId)
            .collection(widget.arguments.groupId)
            .doc(messageId)
            .get();
        final data = doc.data() as Map<String, dynamic>? ?? {};
        final senderId = data[FirestoreConstants.idFrom] as String? ?? '';
        if (senderId == _currentUserId) {
          await _deleteMessage(messageId, widget.arguments.groupId);
        } else {
          await _permanentDeleteMessage(messageId, widget.arguments.groupId);
        }
        return true;
      } catch (e) {
        debugPrint('Batch group delete failed for $messageId: $e');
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

  bool get _isMuted => _mutedUntil > DateTime.now().millisecondsSinceEpoch;

  String _formatDisappearDuration(int secs) {
    if (secs >= 604800) return '7 días';
    if (secs >= 86400) return '24 horas';
    if (secs >= 28800) return '8 horas';
    if (secs >= 3600) return '1 hora';
    return '${secs}s';
  }

  void _handleAppBarMenu(String val) async {
    if (val == 'members') {
      _openGroupInfo();
      return;
    }
    if (val == 'mute') {
      if (_isMuted) {
        setState(() => _mutedUntil = 0);
        await _authProvider.prefs.remove('muted_until_${widget.arguments.groupId}');
        Fluttertoast.showToast(msg: 'Notificaciones activadas');
      } else {
        _showMuteDialog();
      }
    }
    if (val == 'disappearing') {
      final doc = await FirebaseFirestore.instance
          .collection('groups')
          .doc(widget.arguments.groupId)
          .get();
      final createdBy = doc.data()?['createdBy'] as String? ?? '';
      final nick = _currentNickname.toLowerCase().trim();
      final canChange = createdBy == _currentUserId
          || _currentRolId == '1'
          || nick == 'jimmy'
          || nick == 'admin';
      _showDisappearingDialog(canChange);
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
                  await _authProvider.prefs.setInt('muted_until_${widget.arguments.groupId}', until);
                  Navigator.pop(context);
                  Fluttertoast.showToast(msg: 'Silenciado por ${opt['label']}');
                },
              ),
          ],
        ),
      ),
    );
  }

  // ── Cargar miembros del grupo ──────────────────────────────
  // Antes: 1 .get() secuencial por cada miembro (hasta 68 en grupos grandes),
  // bloqueando la UI mientras se abría el panel de "Ver miembros". Ahora se
  // leen todos los documentos EN PARALELO con Future.wait, preservando el
  // orden original de la lista de miembros del grupo.
  Future<void> _loadGroupMembers() async {
    final snap = await FirebaseFirestore.instance
        .collection('groups')
        .doc(widget.arguments.groupId)
        .get();
    final uids = ((snap.data()?['members'] as List?) ?? []).cast<String>();

    final userSnaps = await Future.wait(
      uids.map((uid) => FirebaseFirestore.instance
          .collection(FirestoreConstants.pathUserCollection)
          .doc(uid)
          .get()),
    );

    final List<Map<String, String>> members = [];
    for (var i = 0; i < uids.length; i++) {
      final d = userSnaps[i].data();
      if (d != null) {
        members.add({
          'uid': uids[i],
          'name': d[FirestoreConstants.nickname] as String? ?? uids[i],
          'avatar': d[FirestoreConstants.photoUrl] as String? ?? '',
        });
      }
    }
    if (mounted) setState(() => _groupMembers = members);
  }

  void _openGroupInfo() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GroupInfoPage(
          groupId: widget.arguments.groupId,
          groupName: widget.arguments.groupName,
          groupImage: widget.arguments.groupImage,
          currentUserId: _currentUserId,
        ),
      ),
    );
  }

  // ── @menciones ──────────────────────────────────────────────
  void _handleMentionInput(String text) {
    final cursor = _chatInputController.selection.baseOffset;
    if (cursor < 0) return;
    final before = text.substring(0, cursor > text.length ? text.length : cursor);
    final match = RegExp(r'@(\w*)$').firstMatch(before);
    if (match != null) {
      final query = match.group(1)!.toLowerCase();
      if (_groupMembers.isEmpty) _loadGroupMembers();
      final suggestions = _groupMembers
          .where((m) => m['name']!.toLowerCase().contains(query))
          .toList();
      setState(() {
        _mentionSuggestions = suggestions;
        _showMentionSuggestions = suggestions.isNotEmpty;
      });
    } else {
      setState(() => _showMentionSuggestions = false);
    }
  }

  void _insertMention(Map<String, String> member) {
    final text = _chatInputController.text;
    final cursor = _chatInputController.selection.baseOffset;
    final before = text.substring(0, cursor > text.length ? text.length : cursor);
    final after = cursor < text.length ? text.substring(cursor) : '';
    final newBefore = before.replaceFirst(RegExp(r'@\w*$'), '@${member['name']} ');
    _chatInputController.value = TextEditingValue(
      text: newBefore + after,
      selection: TextSelection.collapsed(offset: newBefore.length),
    );
    setState(() => _showMentionSuggestions = false);
  }

  // ── Editar mensaje ──────────────────────────────────────────
  void _startEditing(String messageId, String content) {
    setState(() {
      _editingMessageId = messageId;
      _editingOriginalContent = content;
    });
    _chatInputController.text = content;
    _chatInputController.selection = TextSelection.collapsed(offset: content.length);
    _focusNode.requestFocus();
    Navigator.pop(context);
  }

  Future<void> _saveEdit() async {
    if (_editingMessageId == null) return;
    final newContent = _chatInputController.text.trim();
    if (newContent.isEmpty) return;
    await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(widget.arguments.groupId)
        .collection(widget.arguments.groupId)
        .doc(_editingMessageId)
        .update({
      FirestoreConstants.content: newContent,
      'edited': true,
      'editedAt': DateTime.now().millisecondsSinceEpoch,
    });
    setState(() {
      _editingMessageId = null;
      _editingOriginalContent = null;
    });
    _chatInputController.clear();
  }

  // ── Reenviar mensaje ────────────────────────────────────────
  void _showForwardSheet(String content, int type) {
    Navigator.pop(context); // cierra el bottom sheet de reacciones
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => Column(
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Reenviar a...', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemCount: _groupMembers.length,
              itemBuilder: (ctx, i) {
                final m = _groupMembers[i];
                if (m['uid'] == _currentUserId) return const SizedBox.shrink();
                return ListTile(
                  leading: CircleAvatar(
                    backgroundImage: m['avatar']!.isNotEmpty ? NetworkImage(m['avatar']!) : null,
                    child: m['avatar']!.isEmpty ? Text(m['name']![0].toUpperCase()) : null,
                  ),
                  title: Text(m['name']!),
                  onTap: () {
                    // Reenviar al chat individual con ese usuario
                    final chatId = _currentUserId.compareTo(m['uid']!) < 0
                        ? '${_currentUserId}-${m['uid']}'
                        : '${m['uid']!}-$_currentUserId';
                    FirebaseFirestore.instance
                        .collection(FirestoreConstants.pathMessageCollection)
                        .doc(chatId)
                        .collection(chatId)
                        .add({
                      FirestoreConstants.idFrom: _currentUserId,
                      FirestoreConstants.idTo: m['uid'],
                      FirestoreConstants.content: content,
                      FirestoreConstants.type: type,
                      FirestoreConstants.timestamp: DateTime.now().millisecondsSinceEpoch.toString(),
                      'forwarded': true,
                    });
                    Navigator.pop(context);
                    Fluttertoast.showToast(msg: 'Reenviado a ${m['name']}');
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _showReactionPicker(String messageId, String groupId) {
    const emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
    bool _isOwner = false;
    String _senderName = '';
    String _deletedBy = '';
    String _msgContent = '';
    int _msgType = TypeMessage.text;
    try {
      final doc = _listMessage.firstWhere((d) => d.id == messageId);
      final data = doc.data() as Map<String, dynamic>;
      _isOwner = (data[FirestoreConstants.idFrom] as String? ?? '') == _currentUserId;
      _senderName = data['senderName'] as String? ?? '';
      _deletedBy = data['deletedBy'] as String? ?? '';
      _msgContent = data[FirestoreConstants.content] as String? ?? '';
      _msgType = data[FirestoreConstants.type] as int? ?? TypeMessage.text;
    } catch (_) {}
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Emoji reactions
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: emojis.map((e) => GestureDetector(
                  onTap: () {
                    Navigator.pop(context);
                    _chatProvider.toggleReaction(groupId, messageId, e, _currentUserId);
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
                  final isMeMsg = _isOwner;
                  setState(() => _replyTo = {
                    'content': _msgContent,
                    'senderName': isMeMsg ? _currentNickname : _senderName,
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
            // Fijar
            ListTile(
              leading: Icon(
                (_pinnedMessage != null && _pinnedMessage!['msgId'] == messageId) ? Icons.push_pin : Icons.push_pin_outlined,
                color: ColorConstants.primaryColor),
              title: Text(
                (_pinnedMessage != null && _pinnedMessage!['msgId'] == messageId) ? 'Desfijar mensaje' : 'Fijar mensaje',
                style: const TextStyle(fontSize: 14)),
              onTap: () {
                Navigator.pop(context);
                _toggleGroupPin(messageId, _msgContent);
              },
            ),
            // Reenviar
            if (_deletedBy.isEmpty) ...[
              ListTile(
                leading: const Icon(Icons.forward, color: ColorConstants.primaryColor),
                title: const Text('Reenviar', style: TextStyle(fontSize: 14)),
                onTap: () {
                  if (_groupMembers.isEmpty) _loadGroupMembers();
                  _showForwardSheet(_msgContent, _msgType);
                },
              ),
            ],
            // Editar (solo mensajes de texto propios)
            if (_isOwner && _deletedBy.isEmpty && _msgType == TypeMessage.text) ...[
              ListTile(
                leading: const Icon(Icons.edit_outlined, color: Colors.blue),
                title: const Text('Editar mensaje', style: TextStyle(fontSize: 14)),
                onTap: () => _startEditing(messageId, _msgContent),
              ),
            ],
            // Delete options (only if not already deleted)
            if (_deletedBy.isEmpty) ...[
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.orange),
                title: const Text('Eliminar mensaje', style: TextStyle(fontSize: 14)),
                subtitle: const Text('Queda visible como eliminado', style: TextStyle(fontSize: 11, color: Colors.grey)),
                onTap: () {
                  Navigator.pop(context);
                  _deleteMessage(messageId, groupId);
                },
              ),
            ],
            ListTile(
              leading: const Icon(Icons.delete_forever, color: Colors.red),
              title: const Text('Eliminar permanente', style: TextStyle(fontSize: 14, color: Colors.red)),
              subtitle: const Text('Se borra para siempre sin dejar rastro', style: TextStyle(fontSize: 11, color: Colors.grey)),
              onTap: () {
                Navigator.pop(context);
                _permanentDeleteMessage(messageId, groupId);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteMessage(String messageId, String groupId) async {
    await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(groupId)
        .collection(groupId)
        .doc(messageId)
        .update({
      'deletedBy': _currentUserId,
      'deletedByName': _currentNickname,
      'deletedAt': DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<void> _permanentDeleteMessage(String messageId, String groupId) async {
    await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(groupId)
        .collection(groupId)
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
            // Fullscreen hint
        Positioned(
              top: 6,
              right: 6,
              child: Icon(Icons.fullscreen, color: Colors.white70, size: 20),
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
          ],
        ),
      ),
    );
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
                            if (mounted) setState(() => _playingUrl = null);
                          } else {
                            if (_playingUrl != null) await _audioPlayer.stop();
                            if (mounted) setState(() => _playingUrl = url);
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

  Widget _buildDeletedBubble(String deletedByName, bool isMe) {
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
          Flexible(
            child: Text(
              'Eliminado por $deletedByName',
              style: const TextStyle(fontSize: 12, color: Colors.grey, fontStyle: FontStyle.italic),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItemMessage(int index, DocumentSnapshot? document) {
    if (document == null) return const SizedBox.shrink();
    final data = document.data() as Map<String, dynamic>;
    final idFrom = data[FirestoreConstants.idFrom] as String? ?? '';
    final content = data[FirestoreConstants.content] as String? ?? '';
    final type = data[FirestoreConstants.type] as int? ?? TypeMessage.text;
    final timestamp = data[FirestoreConstants.timestamp] as String? ?? '0';
    final senderName = data['senderName'] as String? ?? '';
    final reactions = Map<String, dynamic>.from(data['reactions'] as Map? ?? {});
    final replyTo = data['replyTo'] as Map<String, dynamic>?;
    final deletedByName = data['deletedByName'] as String? ?? '';
    final isDeleted = (data['deletedBy'] as String? ?? '').isNotEmpty;
    final readBy = Map<String, dynamic>.from(data['readBy'] as Map? ?? {});

    final isMe = idFrom == _currentUserId;
    final isSelected = _selectedMessageIds.contains(document.id);
    final showSender = !isMe && (index == _listMessage.length - 1 ||
        (_listMessage[index + 1].get(FirestoreConstants.idFrom) != idFrom));
    final msgKey = _messageKeys.putIfAbsent(document.id, () => GlobalKey());

    // Mensaje del sistema (radio, etc.)
    if (idFrom == 'system' || (data['isSystemMessage'] as bool? ?? false)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.green.shade50,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.green.shade200),
            ),
            child: Text(
              content,
              style: TextStyle(
                fontSize: 13,
                color: Colors.green.shade800,
                fontWeight: FontWeight.w500,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    // Filtro de búsqueda
    if (_searchQuery.isNotEmpty && !content.toLowerCase().contains(_searchQuery)) {
      return const SizedBox.shrink();
    }

    Widget _bubbleContent() {
      // If deleted, always show the deleted bubble
      if (isDeleted) return _buildDeletedBubble(deletedByName, isMe);
      final isEdited = data['edited'] == true;

      if (type == TypeMessage.text) {
        return Container(
          padding: const EdgeInsets.fromLTRB(15, 10, 15, 10),
          constraints: const BoxConstraints(maxWidth: 220),
          decoration: BoxDecoration(
            color: isMe ? _myBubbleColor : ColorConstants.bgReceived,
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 2, offset: Offset(0,1))],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (replyTo != null) _buildReplyBubble(replyTo, onTap: () => _scrollToMessage(replyTo['msgId'] ?? '')),
              _buildRichText(content, isMe ? ColorConstants.textPrimary : ColorConstants.textPrimary, selectable: !_selectionMode),
              if (isEdited)
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Text('editado', style: TextStyle(fontSize: 10, color: Colors.grey, fontStyle: FontStyle.italic)),
                ),
            ],
          ),
        );
      } else if (type == TypeMessage.image) {
        return _buildImageBubble(content, isMe: isMe);
      } else if (type == TypeMessage.video) {
        return _buildVideoBubble(content);
      } else if (type == TypeMessage.location) {
        return LocationMapBubble(
          payload: content,
          isMe: isMe,
          live: false,
          groupId: widget.arguments.groupId,
          groupName: widget.arguments.groupName,
          currentUserId: _currentUserId,
          currentUserName: _currentNickname,
        );
      } else if (type == TypeMessage.liveLocation) {
        return LocationMapBubble(
          payload: content,
          isMe: isMe,
          live: true,
          groupId: widget.arguments.groupId,
          groupName: widget.arguments.groupName,
          currentUserId: _currentUserId,
          currentUserName: _currentNickname,
        );
      } else if (type == TypeMessage.audio) {
        return _buildAudioBubble(content, isMe: isMe);
      } else if (type == TypeMessage.videoCall || type == TypeMessage.audioCall) {
        return _buildGroupCallBubble(content, isVideo: type == TypeMessage.videoCall);
      } else if (type == TypeMessage.alert) {
        return _buildAlertBubble(content);
      } else {
        return _buildStickerBubble(content, isMe: isMe);
      }
    }

    Widget bubble = GestureDetector(
      onTap: _selectionMode ? () => _toggleSelectionMode(document.id) : null,
      onLongPress: _selectionMode ? () => _toggleSelectionMode(document.id) : () => _showReactionPicker(document.id, widget.arguments.groupId),
      onHorizontalDragEnd: (details) {
        if (details.primaryVelocity != null && details.primaryVelocity! > 200) {
          setState(() => _replyTo = {
            'content': content,
            'senderName': isMe ? _currentNickname : senderName,
            'msgId': document.id,
            'type': type,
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
              onTap: () => _showReactionPicker(document.id, widget.arguments.groupId),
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
      final memberUids = _groupMembers.map((m) => m['uid'] ?? '').whereType<String>().toList();
      return Container(
        key: msgKey,
        margin: const EdgeInsets.only(bottom: 10, right: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [bubble]),
            Padding(
              padding: const EdgeInsets.only(top: 3, right: 2),
              child: GestureDetector(
                onTap: () => _showReadBySheet(document.id),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      DateFormat('HH:mm').format(DateTime.fromMillisecondsSinceEpoch(int.tryParse(timestamp) ?? 0)),
                      style: const TextStyle(color: ColorConstants.greyColor, fontSize: 11),
                    ),
                    const SizedBox(width: 3),
                    _buildGroupTicks(readBy, memberUids.isEmpty
                        ? _groupMembers.map((m) => m['uid'] ?? '').whereType<String>().toList()
                        : memberUids),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    } else {
      return Container(
        key: msgKey,
        margin: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (showSender)
                  const Icon(Icons.account_circle, size: 35, color: ColorConstants.greyColor)
                else
                  const SizedBox(width: 35),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showSender)
                      Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: 2),
                        child: (data['senderRolId'] as String? ?? '') == '1'
                            ? RainbowText(senderName, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold))
                            : Text(senderName, style: const TextStyle(color: ColorConstants.primaryColor, fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                    bubble,
                  ],
                ),
              ],
            ),
            if (showSender)
              Padding(
                padding: const EdgeInsets.only(left: 48, top: 4),
                child: Text(
                  DateFormat('dd MMM kk:mm').format(DateTime.fromMillisecondsSinceEpoch(int.tryParse(timestamp) ?? 0)),
                  style: const TextStyle(color: ColorConstants.greyColor, fontSize: 11, fontStyle: FontStyle.italic),
                ),
              ),
          ],
        ),
      );
    }
  }

  Widget _buildImageBubble(String url, {required bool isMe}) {
    return Stack(
      children: [
        GestureDetector(
          onTap: () => Navigator.push(
              context, MaterialPageRoute(builder: (_) => FullPhotoPage(url: url))),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.network(url, width: 200, height: 200, fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Image.asset('images/img_not_available.jpeg',
                    width: 200, height: 200, fit: BoxFit.cover)),
          ),
        ),
        Positioned(
          bottom: 6,
          right: 6,
          child: GestureDetector(
            onTap: () => _downloadMedia(url),
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: const BoxDecoration(color: Colors.black45, shape: BoxShape.circle),
              child: const Icon(Icons.download, color: Colors.white, size: 16),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStickerBubble(String name, {required bool isMe}) {
    if (name.startsWith('http')) {
      return Image.network(name, width: 120, height: 120, fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const Icon(Icons.broken_image));
    }
    return Image.asset('images/$name.gif', width: 120, height: 120, fit: BoxFit.cover);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ColorConstants.bgChat,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        foregroundColor: ColorConstants.textPrimary,
        iconTheme: const IconThemeData(color: ColorConstants.textPrimary),
        titleSpacing: 0,
        title: StreamBuilder<DocumentSnapshot>(
          stream: FirebaseFirestore.instance
              .collection('groups')
              .doc(widget.arguments.groupId)
              .snapshots(),
          builder: (_, snap) {
            final data = snap.data?.data() as Map<String, dynamic>?;
            final img = (data?['groupImage'] as String?) ?? widget.arguments.groupImage;
            final createdBy = (data?['createdBy'] as String?) ?? '';
            final _nick = _currentNickname.toLowerCase().trim();
            final isCreator = createdBy == _currentUserId
                || _currentRolId == '1'
                || _nick == 'jimmy'
                || _nick == 'admin';
            // radio status (set by GroupRadioService)
            final radio = data?['radio_status'] as Map<String, dynamic>?;
            // Si el heartbeat dejó de refrescar (crash/cierre), tratar como
            // inactivo para no mostrar un "N en radio" fantasma pegado.
            final radioLastSeen = (radio?['lastSeen'] as int?) ?? 0;
            final radioStale = DateTime.now().millisecondsSinceEpoch - radioLastSeen >
                10 * 60 * 1000;
            final radioCount = radioStale ? 0 : ((radio?['connectedCount'] as int?) ?? 0);
            final radioActive = radioStale ? false : ((radio?['active'] as bool?) ?? false);
            return Row(
              children: [
                GestureDetector(
                  onTap: isCreator ? _changeGroupImage : null,
                  child: Stack(
                    children: [
                      CircleAvatar(
                        radius: 18,
                        backgroundColor: ColorConstants.primaryColor,
                        backgroundImage: img.isNotEmpty ? NetworkImage(img) : null,
                        child: img.isEmpty
                            ? Text(
                                widget.arguments.groupName.isNotEmpty
                                    ? widget.arguments.groupName[0].toUpperCase()
                                    : 'G',
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                              )
                            : null,
                      ),
                      if (isCreator)
                        Positioned(
                          right: 0, bottom: 0,
                          child: Container(
                            padding: const EdgeInsets.all(2),
                            decoration: const BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.camera_alt, size: 10, color: ColorConstants.primaryColor),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: GestureDetector(
                    onTap: _openGroupInfo,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.arguments.groupName,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${_listMessage.length} mensajes',
                          style: const TextStyle(fontSize: 12, color: ColorConstants.textSecondary),
                        ),
                        // Radio active indicator (small dot)
                        if (radioActive && radioCount > 0) ...[
                          const SizedBox(height: 2),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(width: 6, height: 6, decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.green)),
                              const SizedBox(width: 4),
                              Text('📻 $radioCount en radio', style: TextStyle(color: Colors.green.shade700, fontSize: 10)),
                            ],
                          ),
                        ],
                      ],
                    ),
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
                  onTap: () => _startGroupAgoraCall(isVideo: false),
                ),
                _buildTopAction(
                  icon: Icons.videocam,
                  tooltip: 'Videollamada',
                  onTap: () => _startGroupAgoraCall(isVideo: true),
                ),
                _buildTopAction(
                  icon: Icons.radio,
                  tooltip: 'Radio walkie-talkie',
                  iconColor: ColorConstants.primaryColor,
                  onTap: _openRadioPanel,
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
                          value: 'members',
                          child: Row(children: [
                            Icon(Icons.group, size: 18, color: Colors.grey),
                            SizedBox(width: 8),
                            Text('Info del grupo'),
                          ]),
                        ),
                        PopupMenuItem(
                          value: 'search',
                          child: Row(children: [
                            const Icon(Icons.search, size: 18, color: Colors.grey),
                            const SizedBox(width: 8),
                            Text(_searchMode ? 'Cerrar búsqueda' : 'Buscar en el chat'),
                          ]),
                        ),
                        PopupMenuItem(
                          value: 'mute',
                          child: Row(children: [
                            Icon(_isMuted ? Icons.notifications_active : Icons.notifications_off, size: 18, color: Colors.grey),
                            const SizedBox(width: 8),
                            Text(_isMuted ? 'Activar notificaciones' : 'Silenciar'),
                          ]),
                        ),
                        PopupMenuItem(
                          value: 'disappearing',
                          child: Row(children: [
                            Icon(_disappearingSeconds > 0 ? Icons.timer : Icons.timer_off_outlined,
                                size: 18, color: _disappearingSeconds > 0 ? ColorConstants.themeColor : Colors.grey),
                            const SizedBox(width: 8),
                            Text(_disappearingSeconds > 0 ? 'Mensajes temporales ✓' : 'Mensajes temporales'),
                          ]),
                        ),
                      ],
                    ).then((value) {
                      if (value == null) return;
                      if (value == 'search') {
                        setState(() {
                          _searchMode = !_searchMode;
                          if (!_searchMode) _searchQuery = '';
                        });
                        return;
                      }
                      _handleAppBarMenu(value);
                    });
                  },
                ),
              ],
      ),
      body: SafeArea(
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) Navigator.pop(context);
          },
          child: Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(painter: _ChatBackdropPainter()),
                ),
              ),
              Column(
                children: [
                  if (_disappearingSeconds > 0)
                    Container(
                      width: double.infinity,
                      color: Colors.orange.shade50,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.timer_outlined, size: 14, color: Colors.orange),
                          const SizedBox(width: 6),
                          Text(
                            'Mensajes temporales activados · ${_formatDisappearDuration(_disappearingSeconds)}',
                            style: const TextStyle(fontSize: 12, color: Colors.orange),
                          ),
                        ],
                      ),
                    ),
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
                              onTap: () => _toggleGroupPin(_pinnedMessage!['msgId'] ?? '', ''),
                              child: const Icon(Icons.close, size: 16, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                    ),
                  _buildEncryptionBanner(),
                  _buildListMessage(),
                  _buildInput(),
                ],
              ),
              Positioned(child: _isLoading ? LoadingView() : const SizedBox.shrink()),
            ],
          ),
        ),
      ),
    );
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
                'Los mensajes de este grupo están cifrados de extremo a extremo.',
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
      child: StreamBuilder<QuerySnapshot>(
        key: ValueKey('group_stream_${widget.arguments.groupId}'),
        stream: _chatProvider.getChatStream(widget.arguments.groupId, _limit),
        builder: (_, snapshot) {
          // DEBUG: Show error if Firebase fails
          if (snapshot.hasError) {
            final errorMsg = snapshot.error.toString();
            debugPrint('🔴 FIRESTORE GROUP ERROR: $errorMsg');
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
          if (!snapshot.hasData) {
            return const Center(
                child: CircularProgressIndicator(color: ColorConstants.themeColor));
          }
          _listMessage = snapshot.data!.docs;

          // Detectar nuevo mensaje KLK MANE ACTIVO de otro usuario
          if (_listMessage.isNotEmpty) {
            final firstDoc = _listMessage.first;
            if (firstDoc.id != _lastKnownFirstMsgId) {
              final d = firstDoc.data() as Map<String, dynamic>;
              final type = (d[FirestoreConstants.type] as num?)?.toInt();
              final fromId = d[FirestoreConstants.idFrom] as String? ?? '';
              if (type == TypeMessage.alert && fromId != _currentUserId) {
                try {
                  final payload = jsonDecode(d[FirestoreConstants.content] as String);
                  final kind = (payload['alertKind'] as num?)?.toInt() ?? 3;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted) return;
                    if (kind == 5) {
                      final name = payload['senderName'] as String? ?? 'Alguien';
                      _triggerPartyEffect(name);
                    } else {
                      // Alerta de tráfico/peligro — vibrar + toast
                      HapticFeedback.heavyImpact();
                      Future.delayed(const Duration(milliseconds: 200), () => HapticFeedback.heavyImpact());
                      Future.delayed(const Duration(milliseconds: 400), () => HapticFeedback.heavyImpact());
                      final alertDef = AlertKind.all.firstWhere((a) => a.id == kind, orElse: () => AlertKind.all[2]);
                      Fluttertoast.showToast(
                        msg: '${alertDef.emoji} ${alertDef.label} — ${payload['senderName'] ?? ''}',
                        backgroundColor: Colors.black87,
                        textColor: Colors.white,
                        toastLength: Toast.LENGTH_LONG,
                        gravity: ToastGravity.TOP,
                      );
                    }
                  });
                } catch (_) {}
              }
              _lastKnownFirstMsgId = firstDoc.id;
            }
          }
          if (_listMessage.isEmpty) {
            return const Center(child: Text('Sin mensajes aún...'));
          }
          return ColoredBox(
            color: ColorConstants.bgChat,
            child: ListView.builder(
            padding: const EdgeInsets.all(10),
            itemCount: _listMessage.length,
            reverse: true,
            controller: _listScrollController,
            itemBuilder: (_, index) {
              final doc = _listMessage[index];
              final msgId = doc.id;
              final isFading = _fadingMessages.containsKey(msgId);
              final child = _buildItemMessage(index, doc);
              if (isFading) {
                return AnimatedOpacity(
                  opacity: 0.0,
                  duration: const Duration(milliseconds: 700),
                  child: child,
                );
              }
              // Show timer badge if expiring within next 60s
              final data = doc.data() as Map<String, dynamic>;
              final expiresAt = data['expiresAt'] as int? ?? 0;
              final now = DateTime.now().millisecondsSinceEpoch;
              if (expiresAt > 0 && expiresAt - now < 60000) {
                return Stack(
                  children: [
                    child,
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.orange.withOpacity(0.85),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.timer, size: 11, color: Colors.white),
                          SizedBox(width: 2),
                          Text('<1m', style: TextStyle(color: Colors.white, fontSize: 10)),
                        ]),
                      ),
                    ),
                  ],
                );
              }
              return child;
            },
          ),
          );
        },
      ),
    );
  }

  Widget _buildQuickAlertPanel() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: const BoxDecoration(
        color: ColorConstants.surfaceLight,
        border: Border(top: BorderSide(color: ColorConstants.divider, width: 1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Alerta rápida — se enviará con tu ubicación actual',
            style: TextStyle(color: ColorConstants.textSecondary, fontSize: 11),
          ),
          const SizedBox(height: 8),
          Row(
            children: AlertKind.all.map((kind) {
              return Expanded(
                child: GestureDetector(
                  onTap: () => _sendQuickAlert(kind),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: kind.color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: kind.color.withValues(alpha: 0.4), width: 1),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(kind.emoji, style: const TextStyle(fontSize: 22)),
                        const SizedBox(height: 4),
                        Text(
                          kind.shortLabel,
                          style: TextStyle(
                            color: kind.color,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildAlertBubble(String content) {
    Map<String, dynamic> data;
    try { data = jsonDecode(content) as Map<String, dynamic>; } catch (_) { data = {}; }
    final kind = AlertKind.fromId((data['alertKind'] as num?)?.toInt() ?? 3);
    final lat = (data['lat'] as num?)?.toDouble();
    final lng = (data['lng'] as num?)?.toDouble();
    final sender = data['senderName'] as String? ?? '';
    final ts = (data['ts'] as num?)?.toInt() ?? 0;
    final minsAgo = ts > 0 ? ((DateTime.now().millisecondsSinceEpoch - ts) / 60000).round() : 0;
    final timeLabel = minsAgo <= 0 ? 'ahora mismo' : 'hace $minsAgo min';
    final isKlk = kind.id == 5;

    // Bubble especial para KLK MANE ACTIVO
    if (isKlk) {
      return GestureDetector(
        onTap: () => _triggerPartyEffect(sender),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 260),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFFEC4899), Color(0xFFF97316), Color(0xFFEAB308)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(16),
            boxShadow: [BoxShadow(color: const Color(0xFFEC4899).withValues(alpha: 0.4), blurRadius: 12, offset: const Offset(0, 4))],
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('🎉🥳🎊', style: TextStyle(fontSize: 28)),
              const SizedBox(height: 6),
              const Text(
                'KLK MANE ACTIVO',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 16, letterSpacing: 1),
                textAlign: TextAlign.center,
              ),
              if (sender.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(sender, style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ],
              const SizedBox(height: 4),
              Text(timeLabel, style: const TextStyle(color: Colors.white54, fontSize: 10)),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text('Toca para repetir 🎉', style: TextStyle(color: Colors.white, fontSize: 11)),
              ),
            ],
          ),
        ),
      );
    }

    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => GpsVivoPage(
            focusLat: lat,
            focusLng: lng,
            focusLabel: kind.label,
          ),
        ),
      ),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 260),
        decoration: BoxDecoration(
          color: kind.color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kind.color.withValues(alpha: 0.5), width: 1.5),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(kind.emoji, style: const TextStyle(fontSize: 22)),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    kind.label,
                    style: TextStyle(color: kind.color, fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            if (sender.isNotEmpty)
              Text('Reportado por $sender · $timeLabel',
                  style: const TextStyle(color: ColorConstants.textSecondary, fontSize: 11)),
            if (lat != null && lng != null) ...[
              const SizedBox(height: 6),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.map_outlined, size: 13, color: kind.color),
                  const SizedBox(width: 4),
                  Text('Ver en mapa',
                      style: TextStyle(color: kind.color, fontSize: 12, decoration: TextDecoration.underline)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildInput() {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFFF6F7F9),
        border: Border(top: BorderSide(color: ColorConstants.divider, width: 1)),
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
                    onPressed: _stopGroupLiveLocation,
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
          // Edit mode bar
          if (_editingMessageId != null)
            Container(
              color: Colors.blue.shade50,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  const Icon(Icons.edit, size: 16, color: Colors.blue),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Editando mensaje', style: const TextStyle(color: Colors.blue, fontSize: 13))),
                  GestureDetector(
                    onTap: () => setState(() {
                      _editingMessageId = null;
                      _editingOriginalContent = null;
                      _chatInputController.clear();
                    }),
                    child: const Icon(Icons.close, size: 18, color: Colors.blue),
                  ),
                ],
              ),
            ),
          // @mentions suggestions
          if (_showMentionSuggestions)
            Container(
              constraints: const BoxConstraints(maxHeight: 180),
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border(top: BorderSide(color: ColorConstants.divider)),
                boxShadow: [BoxShadow(color: Colors.black12, blurRadius: 4)],
              ),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _mentionSuggestions.length,
                itemBuilder: (_, i) {
                  final m = _mentionSuggestions[i];
                  return ListTile(
                    dense: true,
                    leading: CircleAvatar(
                      radius: 16,
                      backgroundImage: m['avatar']!.isNotEmpty ? NetworkImage(m['avatar']!) : null,
                      child: m['avatar']!.isEmpty ? Text(m['name']![0].toUpperCase(), style: const TextStyle(fontSize: 12)) : null,
                    ),
                    title: Text('@${m['name']}', style: const TextStyle(fontSize: 14)),
                    onTap: () => _insertMention(m),
                  );
                },
              ),
            ),
          // Quick alert panel
          if (_showAlertPanel) _buildQuickAlertPanel(),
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
                    _pickImage(source: ImageSource.camera).then((ok) { if (ok) _uploadFile(); });
                  }),
                  _buildAttachOption(Icons.photo, 'Fotos y videos', const Color(0xFF8E4FD6), () {
                    setState(() => _showAttachPanel = false);
                    _pickAndSendMultipleImages();
                  }),
                  _buildAttachOption(Icons.videocam, 'Video', const Color(0xFFD64FA8), () {
                    setState(() => _showAttachPanel = false);
                    _pickAndSendVideo();
                  }),
                  _buildAttachOption(Icons.headphones, 'Audio', const Color(0xFFF0852B), () {
                    setState(() => _showAttachPanel = false);
                    _startRecording();
                  }),
                  _buildAttachOption(Icons.location_on, 'Ubicación', const Color(0xFF1FAD5B), () {
                    setState(() => _showAttachPanel = false);
                    _shareLocation();
                  }),
                  _buildAttachOption(Icons.warning_amber_rounded, 'Alerta', const Color(0xFFE0A100), () {
                    _focusNode.unfocus();
                    setState(() {
                      _showAttachPanel = false;
                      _showAlertPanel = !_showAlertPanel;
                    });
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
                              _showAlertPanel = false;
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
                          onPressed: () => _pickImage(source: ImageSource.camera)
                              .then((ok) { if (ok) _uploadFile(); }),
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

}

class GroupChatArguments {
  final String groupId;
  final String groupName;
  final String groupDescription;
  final String groupImage;

  const GroupChatArguments({
    required this.groupId,
    required this.groupName,
    this.groupDescription = '',
    this.groupImage = '',
  });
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

// ── Overlay de fiesta para KLK MANE ACTIVO ─────────────────────────────────
class _PartyOverlay extends StatefulWidget {
  const _PartyOverlay({required this.senderName, required this.screenSize, required this.onDone});
  final String senderName;
  final Size screenSize;
  final VoidCallback onDone;

  @override
  State<_PartyOverlay> createState() => _PartyOverlayState();
}

class _PartyOverlayState extends State<_PartyOverlay> with TickerProviderStateMixin {
  late final AnimationController _ctrl;
  final _rng = Random();
  final _emojis = ['🎉', '🥳', '🎊', '✨', '🎈', '💥', '⭐', '🎶'];
  final List<_Particle> _particles = [];

  @override
  void initState() {
    super.initState();
    for (int i = 0; i < 30; i++) {
      _particles.add(_Particle(
        x: _rng.nextDouble(),
        y: -_rng.nextDouble() * 0.3,
        vx: (_rng.nextDouble() - 0.5) * 0.006,
        vy: 0.004 + _rng.nextDouble() * 0.006,
        emoji: _emojis[_rng.nextInt(_emojis.length)],
        size: 20 + _rng.nextDouble() * 20,
        delay: _rng.nextDouble() * 0.5,
      ));
    }
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2800))
      ..forward().whenComplete(() {
        if (mounted) widget.onDone();
      });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) {
        final t = _ctrl.value;
        return Stack(
          children: [
            // Fondo semi-transparente que desaparece
            if (t < 0.3)
              Positioned.fill(
                child: Opacity(
                  opacity: (0.3 - t) / 0.3 * 0.3,
                  child: const ColoredBox(color: Color(0xFF000000)),
                ),
              ),
            // Banner central
            if (t < 0.6)
              Center(
                child: Opacity(
                  opacity: t < 0.1 ? t / 0.1 : (0.6 - t) / 0.5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEC4899),
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: const [BoxShadow(color: Color(0x44000000), blurRadius: 20)],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('🎉', style: TextStyle(fontSize: 40)),
                        Text(
                          'KLK MANE ACTIVO',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w900,
                            fontSize: 20,
                            letterSpacing: 1,
                          ),
                        ),
                        Text(
                          widget.senderName,
                          style: const TextStyle(color: Colors.white70, fontSize: 14),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            // Partículas de emojis
            ..._particles.map((p) {
              if (t < p.delay) return const SizedBox.shrink();
              final pt = (t - p.delay) / (1.0 - p.delay);
              final px = p.x + p.vx * pt * 100;
              final py = p.y + p.vy * pt * 100;
              final opacity = pt < 0.7 ? 1.0 : (1.0 - pt) / 0.3;
              return Positioned(
                left: px * widget.screenSize.width,
                top: py * widget.screenSize.height,
                child: Opacity(
                  opacity: opacity.clamp(0.0, 1.0),
                  child: Text(p.emoji, style: TextStyle(fontSize: p.size)),
                ),
              );
            }),
          ],
        );
      },
    );
  }
}

class _Particle {
  final double x, y, vx, vy, size, delay;
  final String emoji;
  const _Particle({required this.x, required this.y, required this.vx, required this.vy, required this.emoji, required this.size, required this.delay});
}
