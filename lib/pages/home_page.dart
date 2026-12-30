import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_chat_demo/constants/constants.dart';
import 'package:flutter_chat_demo/models/models.dart';
import 'package:flutter_chat_demo/providers/providers.dart';
import 'package:flutter_chat_demo/utils/app_updater.dart';
import 'package:flutter_chat_demo/utils/polling_stream.dart';
import 'package:flutter_chat_demo/utils/location_tracker.dart';

import 'package:flutter_chat_demo/utils/panic_alert_service.dart';
import 'package:flutter_chat_demo/pages/caminador_page.dart';
import 'package:flutter_chat_demo/pages/chat_page.dart' show ChatPage, ChatPageArguments;
import 'package:flutter_chat_demo/pages/group_chat_page.dart';
import 'package:flutter_chat_demo/pages/login_page.dart';
import 'package:flutter_chat_demo/pages/settings_page.dart';
import 'package:flutter_chat_demo/pages/admin_group_manage_page.dart';
import 'package:flutter_chat_demo/pages/contacts_page.dart';
import 'package:flutter_chat_demo/pages/traspasos_activos_page.dart';
import 'package:flutter_chat_demo/pages/perfil_dashboard_page.dart';
import 'package:flutter_chat_demo/pages/unified_chats_list.dart';
import 'package:flutter_chat_demo/pages/mapa_mundis_page.dart';
import 'package:flutter_chat_demo/pages/actividad_usuarios_page.dart';
import 'motoboy_orders_page.dart';
import 'temp_chats_page.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'shift_open_close_page.dart';
import 'incoming_call_screen.dart';
import 'lista_ordenes_app_page.dart';
import 'agora_call_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State createState() => HomePageState();
}

class HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final _firebaseMessaging = FirebaseMessaging.instance;
  final _flutterLocalNotificationsPlugin = FlutterLocalNotificationsPlugin();
  final _androidChannel = AndroidNotificationChannel(
    'flutter_chat_urgent_v2',
    'Flutter chat urgent notifications',
    description: 'Used for urgent chat message alerts with sound.',
    importance: Importance.max,
    playSound: true,
    enableVibration: true,
    showBadge: true,
  );

  // Acumulador de mensajes por remitente para agrupar notificaciones
  // clave: senderId, valor: {name, messages: List<String>, notifId: int}
  final Map<String, Map<String, dynamic>> _pendingNotifs = {};
  static const String _notifGroupKey = 'com.lamano.chat.MSG_GROUP';
  // Pestaña "Red" (mapa): solo visible para administradores.
  bool get _mostrarRed => _isAdmin;
  int get _homeTabIndex => _mostrarRed ? 1 : 0;
  int _selectedTab = 0;
  int _orderBadge = 0;
  bool _isMotoboy = false;
  bool _isCaminador = false;
  bool _isAdmin = false;
  bool _canSeeTempChats = false;
  bool _canSeeCaminadorMenu = false;
  bool _isShiftUser = false;
  bool _shiftLocked = false;
  bool _mustStartShift = false;
  bool _showingShiftDialog = false;

  late final _authProvider = context.read<AuthProvider>();
  late final _homeProvider = context.read<HomeProvider>();
  late final String _currentUserId;
  Stream<QuerySnapshot>? _badgeStream;

  final _btnClearController = StreamController<bool>();
  StreamSubscription<String>? _tokenRefreshSubscription;
  PanicAlertService? _panicAlertService;
  DateTime? _lastGpsOffAlertSentAt;

  List<MenuSetting> get _dynamicMenus => [
    if (_isShiftUser) MenuSetting(title: 'Apertura y cierre', icon: Icons.manage_history),
    MenuSetting(title: 'Actualizar aplicación', icon: Icons.system_update),
    MenuSetting(title: 'Configuración', icon: Icons.settings),
    MenuSetting(title: 'Cambiar contraseña', icon: Icons.lock_reset),
    MenuSetting(title: 'Cerrar sesión', icon: Icons.exit_to_app),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_authProvider.userFirebaseId?.isNotEmpty == true) {
      _currentUserId = _authProvider.userFirebaseId!;
      _setUserPresence(true);
    } else {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => LoginPage()),
        (_) => false,
      );
    }
    _registerNotification();
    _configLocalNotification();
    final role = _authProvider.prefs.getString(FirestoreConstants.aboutMe) ?? '';
    final rolId = _authProvider.prefs.getString(FirestoreConstants.rolId) ?? '';
    final lamanoUserId = _authProvider.prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
    final roleLower = role.toLowerCase();
    _isCaminador = roleLower == 'caminador';
    _isMotoboy = roleLower.contains('motoboy') ||
        roleLower.contains('caminador') ||
        roleLower == 'operador_delivery';
    _isAdmin = rolId == '1' || rolId == '2' ||
      roleLower.contains('admin') ||
      _currentUserId == AppConstants.adminFirebaseUid;
    _canSeeTempChats = rolId == '1' || rolId == '2' || rolId == '5' || rolId == '6' || rolId == '9';
    _canSeeCaminadorMenu = _isCaminador;
    _isShiftUser = lamanoUserId == '106';
    _selectedTab = _mostrarRed ? 1 : 0;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      AppUpdater.checkAndUpdate(context);
      // Start continuous GPS tracking for admin panel
      final nickname = _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Usuario';
      LocationTracker.instance.start(_currentUserId, nickname);
      _checkGpsGate();
      if (_isShiftUser) {
        _checkShiftLock();
      }
      // Start panic alert listener (volume buttons)
      final panicNickname = _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Usuario';
      _panicAlertService = PanicAlertService(
        userId: _currentUserId,
        userName: panicNickname,
        localNotif: _flutterLocalNotificationsPlugin,
      );
      _panicAlertService!.start();
    });
  }

  void _registerNotification() {
    _firebaseMessaging.requestPermission(
      alert: true,
      announcement: false,
      badge: true,
      carPlay: false,
      criticalAlert: false,
      provisional: false,
      sound: true,
    ).then((settings) {
      print('notification permission status: ${settings.authorizationStatus}');
    });

    _firebaseMessaging.setForegroundNotificationPresentationOptions(
      alert: false, // flutter_local_notifications maneja el display; evita duplicado en iOS
      badge: true,
      sound: false,
    );

    _syncPushToken();
    _tokenRefreshSubscription?.cancel();
    _tokenRefreshSubscription = _firebaseMessaging.onTokenRefresh.listen((token) {
      _updatePushToken(token);
    });

    FirebaseMessaging.onMessage.listen((message) {
      print('onMessage: $message');
      // ── Incoming call (Agora) ──────────────────────────────────────────────
      if (message.data['type'] == 'incoming_call') {
        final callId      = message.data['room_name']    ?? '';
        final callerName  = message.data['caller_name']  ?? 'Desconocido';
        final isVideo     = message.data['is_video']     == 'true';
        final isGroupCall = message.data['is_group_call'] == 'true';
        final groupName   = message.data['group_name']   ?? '';
        final displayName = isGroupCall && groupName.isNotEmpty ? groupName : callerName;
        if (callId.isNotEmpty && mounted) {
          Navigator.of(context).push(MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => IncomingCallScreen(
              callId: callId,
              callerName: displayName,
              callerAvatar: '',
              isVideo: isVideo,
              isGroup: isGroupCall,
            ),
          ));
        }
        return;
      }
      // Orden nueva: suma +1 si es del usuario y muestra aviso
      if (message.data['type'] == 'new_order') {
        final myId = _authProvider.prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
        if (myId.isEmpty || message.data['assign_id'] != myId) return;
        ordenesNuevasCount.value++;
        final orderId = message.data['order_id'] ?? '';
        _flutterLocalNotificationsPlugin.show(
          id: orderId.hashCode.abs() % 100000 + 800000,
          title: message.notification?.title ?? '🆕 Nueva orden',
          body: message.notification?.body ?? 'La orden #$orderId fue creada',
          notificationDetails: NotificationDetails(
            android: AndroidNotificationDetails(
              _androidChannel.id,
              _androidChannel.name,
              channelDescription: _androidChannel.description,
              importance: Importance.max,
              priority: Priority.high,
              playSound: true,
              enableVibration: true,
            ),
            iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
          ),
          payload: 'new_order',
        );
        return;
      }
      // Aviso de orden Libre: se muestra con payload para que el toque abra la lista
      if (message.data['type'] == 'libre_order') {
        // Solo el primer aviso de una orden Libre suma +1 (los recordatorios no)
        if (message.data['aviso'] == '0') ordenesNuevasCount.value++;
        final title = message.notification?.title ?? '🟢 Orden Libre';
        final body = message.notification?.body ?? message.data['body'] ?? '';
        final orderId = message.data['order_id'] ?? '';
        _flutterLocalNotificationsPlugin.show(
          id: orderId.hashCode.abs() % 100000 + 900000,
          title: title,
          body: body,
          notificationDetails: NotificationDetails(
            android: AndroidNotificationDetails(
              _androidChannel.id,
              _androidChannel.name,
              channelDescription: _androidChannel.description,
              importance: Importance.max,
              priority: Priority.high,
              playSound: true,
              enableVibration: true,
            ),
            iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
          ),
          payload: 'libre_order',
        );
        return;
      }
      final sentAtRaw = message.data['sentAtMs'];
      final dispatchedAtRaw = message.data['dispatchedAtMs'];
      final sentAtMs = int.tryParse(sentAtRaw?.toString() ?? '');
      final dispatchedAtMs = int.tryParse(dispatchedAtRaw?.toString() ?? '');
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (sentAtMs != null) {
        print('push_latency_total_ms: ${nowMs - sentAtMs}');
      }
      if (dispatchedAtMs != null) {
        print('push_latency_fcm_ms: ${nowMs - dispatchedAtMs}');
      }

      if (message.notification != null) {
        final idFrom = message.data['idFrom'] ?? '';
        final groupChatId = message.data['groupChatId'] ?? '';
        final senderName = message.data['senderName'] as String? ?? '';
        // If from admin → it's an order notification → increment badge on Mis Órdenes tab
        final orderTabIndex = _homeTabIndex + 1 + (_canSeeTempChats ? 1 : 0) + (_canSeeCaminadorMenu ? 1 : 0);
        if (_isMotoboy && idFrom == AppConstants.adminFirebaseUid && _selectedTab != orderTabIndex) {
          setState(() => _orderBadge++);
        }
        final isGroup = message.data['isGroup'] == '1';
        _showNotificationWithPayload(
          message.notification!,
          '$idFrom|$groupChatId|$senderName',
          senderName: senderName,
          // En grupos: agrupar por groupChatId. En 1:1: por idFrom.
          senderId: groupChatId.isNotEmpty ? groupChatId : idFrom,
          isGroup: isGroup,
        );
      }
      return;
    });

  }

  Future<void> _syncPushToken() async {
    try {
      if (Platform.isIOS) {
        final apns = await _firebaseMessaging.getAPNSToken();
        if (apns == null || apns.isEmpty) {
          print('[PUSH][iOS] APNs token vacío o no disponible');
        } else {
          print('[PUSH][iOS] APNs token OK len=${apns.length}');
        }
      }
      final token = await _firebaseMessaging.getToken();
      if (token == null || token.isEmpty) {
        print('[PUSH] FCM token vacío');
        return;
      }
      print('[PUSH] FCM token OK len=${token.length}');
      await _updatePushToken(token);
      // Alertas generales (ej. órdenes Libres): una sola publicación para todos los suscritos.
      await _firebaseMessaging.subscribeToTopic('libre_orders');
      await _firebaseMessaging.subscribeToTopic('ordenes_nuevas');
    } catch (_) {}
  }

  Future<void> _updatePushToken(String token) async {
    if (_authProvider.userFirebaseId?.isNotEmpty != true) return;
    try {
      await _homeProvider.updateDataFirestore(
        FirestoreConstants.pathUserCollection,
        _currentUserId,
        {
          'pushToken': token,
          'pushTokenUpdatedAt': DateTime.now().millisecondsSinceEpoch,
        },
      );
    } catch (_) {}
  }

  Future<void> _removePushTokenFromProfile() async {
    try {
      await _homeProvider.updateDataFirestore(
        FirestoreConstants.pathUserCollection,
        _currentUserId,
        {'pushToken': FieldValue.delete()},
      );
    } catch (_) {}
  }

  void _configLocalNotification() {
    final initializationSettingsAndroid = AndroidInitializationSettings('app_icon');
    final initializationSettingsIOS = DarwinInitializationSettings();
    final initializationSettings = InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: initializationSettingsIOS,
    );
    _flutterLocalNotificationsPlugin.initialize(
      settings: initializationSettings,
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        final payload = response.payload ?? '';
        if (payload.startsWith('call|')) {
          // payload format: "call|roomName|callerName|isVideo|isGroupCall|groupName"
          final parts = payload.split('|');
          if (parts.length >= 3) {
            final roomName    = parts[1];
            final callerName  = parts[2];
            final isVideo     = parts.length > 3 && parts[3] == '1';
            final isGroupCall = parts.length > 4 && parts[4] == '1';
            final groupName   = parts.length > 5 ? parts[5] : '';
            final displayName = isGroupCall && groupName.isNotEmpty ? groupName : callerName;
            if (roomName.isNotEmpty && mounted) {
              Navigator.of(context).push(MaterialPageRoute(
                fullscreenDialog: true,
                builder: (_) => IncomingCallScreen(
                  callId: roomName,
                  callerName: displayName,
                  callerAvatar: '',
                  isVideo: isVideo,
                  isGroup: isGroupCall,
                ),
              ));
            }
          }
        } else if (payload == 'libre_order') {
          _openListaOrdenesLibres();
        } else if (payload == 'new_order') {
          _openListaOrdenes();
        } else if (payload.isNotEmpty) {
          _navigateToChatFromPayload(payload);
        }
      },
    );

      _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
        ?.requestPermissions(alert: true, badge: true, sound: true);

      _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()
        ?.requestPermissions(alert: true, badge: true, sound: true);
    _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(_androidChannel);

    // Create incoming-call notification channel
    const callChannel = AndroidNotificationChannel(
      'incoming_call_v1',
      'Llamadas entrantes',
      description: 'Notificaciones de llamadas entrantes',
      importance: Importance.max,
      playSound: true,
      enableVibration: true,
    );
    _flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(callChannel);

    // Handle notification tap when app was in background (notification tray)
    FirebaseMessaging.onMessageOpenedApp.listen((message) {
      if (message.data['type'] == 'new_order') {
        _openListaOrdenes();
        return;
      }
      if (message.data['type'] == 'libre_order') {
        _openListaOrdenesLibres();
        return;
      }
      if (message.data['type'] == 'incoming_call') {
        final roomName    = message.data['room_name']    ?? '';
        final callerName  = message.data['caller_name']  ?? 'Alguien';
        final isVideo     = message.data['is_video']     == 'true';
        final isGroupCall = message.data['is_group_call'] == 'true';
        final groupName   = message.data['group_name']   ?? '';
        final displayName = isGroupCall && groupName.isNotEmpty ? groupName : callerName;
        if (roomName.isNotEmpty && mounted) {
          Navigator.of(context).push(MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => IncomingCallScreen(
              callId: roomName,
              callerName: displayName,
              callerAvatar: '',
              isVideo: isVideo,
              isGroup: isGroupCall,
            ),
          ));
        }
        return;
      }
      final idFrom = message.data['idFrom'] ?? '';
      final groupChatId = message.data['groupChatId'] ?? '';
      final senderName = message.data['senderName'] as String? ?? '';
      if (idFrom.isNotEmpty && groupChatId.isNotEmpty) {
        _navigateToChatFromPayload('$idFrom|$groupChatId|$senderName');
      }
    });

    // Handle notification tap when app was TERMINATED
    // Use addPostFrameCallback so Navigator is ready when we push.
    FirebaseMessaging.instance.getInitialMessage().then((message) {
      if (message == null) return;
      if (message.data['type'] == 'new_order') {
        WidgetsBinding.instance.addPostFrameCallback((_) => _openListaOrdenes());
        return;
      }
      if (message.data['type'] == 'libre_order') {
        WidgetsBinding.instance.addPostFrameCallback((_) => _openListaOrdenesLibres());
        return;
      }
      if (message.data['type'] == 'incoming_call') {
        final roomName    = message.data['room_name']    ?? '';
        final callerName  = message.data['caller_name']  ?? 'Alguien';
        final isVideo     = message.data['is_video']     == 'true';
        final isGroupCall = message.data['is_group_call'] == 'true';
        final groupName   = message.data['group_name']   ?? '';
        final displayName = isGroupCall && groupName.isNotEmpty ? groupName : callerName;
        if (roomName.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            Navigator.of(context).push(MaterialPageRoute(
              fullscreenDialog: true,
              builder: (_) => IncomingCallScreen(
                callId: roomName,
                callerName: displayName,
                callerAvatar: '',
                isVideo: isVideo,
                isGroup: isGroupCall,
              ),
            ));
          });
        }
      }
    });

  }

  void _openListaOrdenesLibres() => _openListaOrdenes(tab: 'libres');

  void _openListaOrdenes({String tab = 'activas'}) {
    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ListaOrdenesAppPage(initialTab: tab),
    ));
  }

  void _navigateToChatFromPayload(String payload) {
    // payload format: "idFrom|groupChatId|senderName"
    final parts = payload.split('|');
    if (parts.length < 2) return;
    final peerId = parts[0];
    final groupChatId = parts[1];
    final senderName = parts.length > 2 ? parts[2] : '';
    if (peerId.isEmpty || peerId == _currentUserId) return;

    // Detect group notification: group IDs are Firestore auto-IDs (no '-').
    // 1-on-1 IDs are always "uid-uid" (contain '-').
    // Order chats start with "order-" — also open as 1-on-1 (ChatPage).
    final isGroup = groupChatId.isNotEmpty &&
        !groupChatId.contains('-') &&
        !groupChatId.startsWith('order-');

    if (isGroup) {
      // Look up group name then open GroupChatPage
      FirebaseFirestore.instance.collection('groups').doc(groupChatId).get().then((snap) {
        if (!mounted) return;
        final groupName = snap.exists
            ? (snap.data()?['name'] as String? ?? 'Grupo')
            : 'Grupo';
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => GroupChatPage(
              arguments: GroupChatArguments(
                groupId: groupChatId,
                groupName: groupName,
              ),
            ),
          ),
        );
      }).catchError((_) {});
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatPage(
          arguments: ChatPageArguments(
            peerId: peerId,
            peerAvatar: '',
            peerNickname: senderName.isNotEmpty ? senderName : 'Chat',
            customGroupChatId: groupChatId.isNotEmpty ? groupChatId : null,
          ),
        ),
      ),
    );
  }

  void _onItemMenuPress(MenuSetting choice) {
    if (choice.title == 'Apertura y cierre') {
      final lamanoUserId = _authProvider.prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ShiftOpenClosePage(
            lamanoUserId: lamanoUserId,
            onStatusChanged: _checkShiftLock,
          ),
        ),
      );
    } else if (choice.title == 'Actualizar aplicación') {
      AppUpdater.checkAndUpdate(context);
    } else if (choice.title == 'Cambiar contraseña') {
      _cambiarContrasena();
    } else if (choice.title == 'Cerrar sesión') {
      _handleSignOut();
    } else {
      Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsPage()));
    }
  }

  Future<void> _checkShiftLock() async {
    if (!_isShiftUser || !mounted) return;
    try {
      final lamanoUserId = _authProvider.prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
      if (lamanoUserId.isEmpty) return;
      final uri = Uri.parse('http://93.127.135.73/lamano/api_shift_status.php?user_id=$lamanoUserId');
      final resp = await http.get(uri).timeout(const Duration(seconds: 12));
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      final locked = data['lock_required'] == true;
      final todayStarted = data['today_started'] == true;
      final mustStart = !todayStarted;
      setState(() {
        _shiftLocked = locked;
        _mustStartShift = mustStart;
      });
      if (mustStart || locked) {
        _showShiftLockDialog(lamanoUserId, mustStart: mustStart);
      }
    } catch (_) {}
  }

  void _showShiftLockDialog(String lamanoUserId, {bool mustStart = false}) {
    if (!mounted) return;
    if (_showingShiftDialog) return;
    _showingShiftDialog = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: Text(mustStart ? 'Inicio de turno requerido' : 'Cierre pendiente'),
        content: Text(mustStart
            ? 'Debes iniciar turno para poder navegar en la aplicación.'
            : 'Debes cerrar el turno anterior para seguir usando el sistema.'),
        actions: [
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ShiftOpenClosePage(
                    lamanoUserId: lamanoUserId,
                    onStatusChanged: _checkShiftLock,
                  ),
                ),
              );
            },
            child: const Text('Ir a Apertura/Cierre'),
          ),
        ],
      ),
    ).whenComplete(() {
      _showingShiftDialog = false;
    });
  }

  void _showNotificationWithPayload(RemoteNotification remoteNotification, String payload, {String senderName = '', String senderId = '', bool isGroup = false}) async {
    final displayTitle = remoteNotification.title ?? (senderName.isNotEmpty ? senderName : 'La Mano');
    final displayBody = remoteNotification.body ?? '';
    final key = senderId.isNotEmpty ? senderId : displayTitle;
    final notifId = key.hashCode.abs() % 100000 + 1;

    if (!isGroup) {
      // ── Chat 1:1: siempre reemplaza con el último mensaje (igual que WhatsApp) ──
      // No acumula. El mismo notifId sobreescribe la notificación anterior.
      _pendingNotifs.remove(key); // limpiar por si quedó algo acumulado

      final androidDetails = AndroidNotificationDetails(
        _androidChannel.id,
        _androidChannel.name,
        channelDescription: _androidChannel.description,
        playSound: true,
        enableVibration: true,
        importance: Importance.max,
        priority: Priority.high,
        category: AndroidNotificationCategory.message,
        ticker: 'Nuevo mensaje',
        groupKey: _notifGroupKey,
        setAsGroupSummary: false,
      );

      await _flutterLocalNotificationsPlugin.show(
        id: notifId,
        title: displayTitle,
        body: displayBody,
        notificationDetails: NotificationDetails(
          android: androidDetails,
          iOS: const DarwinNotificationDetails(
            presentAlert: true,
            presentBadge: true,
            presentSound: true,
            sound: 'default',
          ),
        ),
        payload: payload,
      );
    } else {
      // ── Grupo: acumular mensajes con InboxStyle ──
      final bodyLine = senderName.isNotEmpty ? '$senderName: $displayBody' : displayBody;

      if (!_pendingNotifs.containsKey(key)) {
        _pendingNotifs[key] = {
          'name': displayTitle,
          'messages': <String>[],
          'notifId': notifId,
        };
      }
      (_pendingNotifs[key]!['messages'] as List<String>).add(bodyLine);

      final msgs = _pendingNotifs[key]!['messages'] as List<String>;
      final count = msgs.length;

      final inboxStyle = InboxStyleInformation(
        msgs,
        contentTitle: displayTitle,
        summaryText: count > 1 ? '$count mensajes' : null,
      );

      final androidDetails = AndroidNotificationDetails(
        _androidChannel.id,
        _androidChannel.name,
        channelDescription: _androidChannel.description,
        playSound: true,
        enableVibration: true,
        importance: Importance.max,
        priority: Priority.high,
        category: AndroidNotificationCategory.message,
        ticker: 'Nuevo mensaje',
        styleInformation: inboxStyle,
        groupKey: _notifGroupKey,
        setAsGroupSummary: false,
      );

      await _flutterLocalNotificationsPlugin.show(
        id: notifId,
        title: displayTitle,
        body: count > 1 ? '$count mensajes nuevos' : bodyLine,
        notificationDetails: NotificationDetails(
          android: androidDetails,
          iOS: const DarwinNotificationDetails(
            presentAlert: true,
            presentBadge: true,
            presentSound: true,
            sound: 'default',
          ),
        ),
        payload: payload,
      );
    }

    // ── Notificación resumen (Android bundling) ──
    final totalMsgs = isGroup
        ? _pendingNotifs.values.fold<int>(0, (sum, v) => sum + (v['messages'] as List<String>).length)
        : 0;
    final totalConvs = _pendingNotifs.length;

    if (isGroup && totalConvs > 0) {
      final summaryDetails = AndroidNotificationDetails(
        _androidChannel.id,
        _androidChannel.name,
        channelDescription: _androidChannel.description,
        importance: Importance.min,
        priority: Priority.low,
        groupKey: _notifGroupKey,
        setAsGroupSummary: true,
        styleInformation: InboxStyleInformation(
          _pendingNotifs.entries
              .map((e) => '${e.value['name']}: ${(e.value['messages'] as List<String>).last}')
              .toList(),
          contentTitle: 'La Mano',
          summaryText: '$totalMsgs mensajes de $totalConvs grupo${totalConvs > 1 ? 's' : ''}',
        ),
      );

      await _flutterLocalNotificationsPlugin.show(
        id: 0,
        title: 'La Mano',
        body: '$totalMsgs mensajes nuevos',
        notificationDetails: NotificationDetails(android: summaryDetails),
      );
    }
  }

  /// Llamar cuando el usuario abre un chat para limpiar el acumulador de ese grupo.
  void clearNotificationForChat(String chatKey) {
    _pendingNotifs.remove(chatKey);
  }

  /// Cambia la contraseña del usuario logueado (sin pedir la actual).
  Future<void> _cambiarContrasena() async {
    final lamanoUserId = _authProvider.prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
    final nuevaCtrl = TextEditingController();
    final confirmarCtrl = TextEditingController();
    String? error;
    bool guardando = false;

    await showDialog(
      context: context,
      barrierDismissible: !guardando,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => AlertDialog(
          title: const Text('Cambiar contraseña'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nuevaCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Nueva contraseña (mín. 4)'),
              ),
              TextField(
                controller: confirmarCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Repite la nueva contraseña'),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: guardando ? null : () => Navigator.pop(dialogCtx),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: guardando
                  ? null
                  : () async {
                      final nueva = nuevaCtrl.text.trim();
                      final confirmar = confirmarCtrl.text.trim();
                      if (nueva.length < 4) {
                        setDialogState(() => error = 'Mínimo 4 caracteres');
                        return;
                      }
                      if (nueva != confirmar) {
                        setDialogState(() => error = 'Las contraseñas no coinciden');
                        return;
                      }
                      setDialogState(() {
                        guardando = true;
                        error = null;
                      });
                      try {
                        final resp = await http
                            .post(
                              Uri.parse('http://93.127.135.73/lamano/api_cambiar_contrasena.php'),
                              body: {'user_id': lamanoUserId, 'nueva_password': nueva},
                            )
                            .timeout(const Duration(seconds: 15));
                        final data = jsonDecode(resp.body) as Map<String, dynamic>;
                        if (data['success'] == true) {
                          if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                          Fluttertoast.showToast(msg: 'Contraseña actualizada');
                        } else {
                          setDialogState(() {
                            guardando = false;
                            error = data['message']?.toString() ?? 'No se pudo cambiar';
                          });
                        }
                      } catch (_) {
                        setDialogState(() {
                          guardando = false;
                          error = 'Error de conexión';
                        });
                      }
                    },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
    nuevaCtrl.dispose();
    confirmarCtrl.dispose();
  }

  Future<void> _handleSignOut() async {

    await _setUserPresence(false);
    await _removePushTokenFromProfile();
    await _authProvider.handleSignOut();
    await Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => LoginPage()),
      (_) => false,
    );
  }

  bool? _lastPresence;
  Future<void> _setUserPresence(bool isOnline) async {
    if (_authProvider.userFirebaseId?.isNotEmpty != true) return;
    // Solo escribir cuando la presencia cambia de verdad. Antes cada
    // resume/pause escribía en /users y, junto con el de main.dart,
    // duplicaba las escrituras y agotaba la cuota gratuita.
    if (_lastPresence == isOnline) return;
    _lastPresence = isOnline;
    try {
      await _homeProvider.updateDataFirestore(
        FirestoreConstants.pathUserCollection,
        _currentUserId,
        {
          FirestoreConstants.isOnline: isOnline,
          FirestoreConstants.lastSeen: DateTime.now().millisecondsSinceEpoch,
        },
      );
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_authProvider.userFirebaseId?.isNotEmpty != true) return;
    switch (state) {
      case AppLifecycleState.resumed:
        _setUserPresence(true);
        _checkGpsGate();
        // App volvió a primer plano: reanudar el GPS "en vivo" (frecuente).
        // El servicio de background (foreground_gps_service, cada 100 min)
        // sigue corriendo igual, pero mientras la app está abierta
        // LocationTracker es la fuente de verdad más fresca.
        LocationTracker.instance.resume();
        break;
      case AppLifecycleState.inactive:
        // Transición momentánea (diálogo del sistema, picker, llamada breve).
        // No pausamos el GPS aquí para evitar pausas/reanudaciones
        // innecesarias; solo lo hacemos en paused/hidden/detached, que
        // indican que la app realmente dejó de estar visible.
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        _setUserPresence(false);
        // App pasó a segundo plano: pausar el GPS "en vivo" para que NO
        // quede escribiendo en paralelo con foreground_gps_service.dart
        // (que ya reporta presencia/ubicación cada 100 min en background).
        // Tener ambos activos a la vez duplicaba las escrituras de
        // Firestore y fue la causa principal de agotar la cuota gratuita
        // de 20,000 escrituras/día. Ver notas de incidente 2026-10-06.
        LocationTracker.instance.pause();
        break;
    }
  }

  Future<void> _checkGpsGate() async {
    if (!mounted) return;
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (serviceEnabled) {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.always ||
          perm == LocationPermission.whileInUse) {
        return; // GPS OK
      }
    }
    await _notifyGpsDisabled();
    if (!mounted) return;
    // Show non-dismissible dialog
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => WillPopScope(
        onWillPop: () async => false,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1A1A2E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Text('📍 ', style: TextStyle(fontSize: 24)),
              Text('GPS Requerido',
                  style: TextStyle(
                      color: Colors.greenAccent,
                      fontWeight: FontWeight.bold)),
            ],
          ),
          content: const Text(
            'La Mano requiere acceso a tu ubicación GPS para funcionar.\n\nActiva el GPS y concede el permiso para continuar.',
            style: TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final perm = await Geolocator.checkPermission();
                if (perm == LocationPermission.denied) {
                  await Geolocator.requestPermission();
                } else {
                  await Geolocator.openLocationSettings();
                }
                if (context.mounted) Navigator.of(context).pop();
              },
              child: const Text('Activar GPS',
                  style: TextStyle(
                      color: Colors.greenAccent,
                      fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _notifyGpsDisabled() async {
    final now = DateTime.now();
    if (_lastGpsOffAlertSentAt != null && now.difference(_lastGpsOffAlertSentAt!).inMinutes < 5) {
      return;
    }

    final lamanoUserId = _authProvider.prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
    if (lamanoUserId.isEmpty) return;

    final nickname = _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Usuario';

    try {
      await http.post(
        Uri.parse('http://93.127.135.73/lamano/api_gps_off_alert.php'),
        body: {
          'user_id': lamanoUserId,
          'user_name': nickname,
        },
      ).timeout(const Duration(seconds: 10));
      _lastGpsOffAlertSentAt = now;
    } catch (_) {
      // best-effort only
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isShiftUser && _mustStartShift) {
      final lamanoUserId = _authProvider.prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
      return Scaffold(
        appBar: AppBar(
          title: const Text('Inicio de turno requerido', style: TextStyle(color: ColorConstants.primaryColor)),
          centerTitle: true,
        ),
        body: ShiftOpenClosePage(
          lamanoUserId: lamanoUserId,
          onStatusChanged: _checkShiftLock,
        ),
      );
    }

    final appBarTitles = <String>[if (_mostrarRed) 'Red de Información Operativa', 'Inicio'];
    if (_canSeeTempChats) appBarTitles.add('Chat Temporales');
    if (_canSeeCaminadorMenu) appBarTitles.add('Caminador');
    if (_isMotoboy) appBarTitles.add('Mis Órdenes');
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        flexibleSpace: appBarTitles[_selectedTab] == 'Inicio'
            ? Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFFD3F0E1), Color(0xFFEEF9F3)],
                  ),
                ),
              )
            : null,
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              appBarTitles[_selectedTab],
              style: const TextStyle(color: ColorConstants.textPrimary, fontWeight: FontWeight.w800, fontSize: 22),
            ),
            if (appBarTitles[_selectedTab] == 'Inicio')
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(color: Color(0xFF25D366), shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 5),
                  const Text(
                    'Conectados siempre',
                    style: TextStyle(color: ColorConstants.primaryColor, fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
          ],
        ),
        centerTitle: false,
        actions: [
          if (_isShiftUser && _shiftLocked)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: Center(
                child: Icon(Icons.lock_clock, color: Colors.redAccent),
              ),
            ),
          if (_mostrarRed && _selectedTab == 0)
            ValueListenableBuilder<bool>(
              valueListenable: LocationTracker.instance.sharing,
              builder: (_, activo, __) => _buildTopAction(
                icon: activo ? Icons.location_on : Icons.location_off_outlined,
                tooltip: activo ? 'Dejar de compartir ubicación' : 'Compartir mi ubicación',
                label: activo ? 'Compartiendo' : 'Compartir',
                onTap: () => LocationTracker.instance.toggle(
                  _currentUserId,
                  _authProvider.prefs.getString(FirestoreConstants.nickname) ?? 'Usuario',
                ),
              ),
            ),
          if (_mostrarRed && _selectedTab == 0 && _isAdmin)
            _buildTopAction(
              icon: Icons.people_alt_outlined,
              tooltip: 'Ver actividad de usuarios en tiempo real',
              label: 'Actividad',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ActividadUsuariosPage()),
              ),
            ),
          if (appBarTitles[_selectedTab] == 'Inicio')
            IconButton(
              tooltip: 'Actualizaciones',
              onPressed: () => AppUpdater.showVersionSheet(context),
              icon: Stack(
                clipBehavior: Clip.none,
                children: [
                  const Icon(Icons.notifications_none_rounded, color: ColorConstants.textPrimary, size: 26),
                  Positioned(
                    top: 1,
                    right: 1,
                    child: Container(
                      width: 9,
                      height: 9,
                      decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                    ),
                  ),
                ],
              ),
            ),
          _buildPopupMenu(),
        ],
      ),
      body: IndexedStack(
        index: _selectedTab,
        children: [
          if (_mostrarRed) const MapaMundisPage(),
          _buildHomeBody(),
          if (_canSeeTempChats) const TempChatsPage(),
          if (_canSeeCaminadorMenu) _buildCaminadorTab(),
          if (_isMotoboy) const MotoboOrdersPage(),
        ],
      ),
      bottomNavigationBar: _buildBottomNav(),
    );
  }

  Widget _buildBottomNav() {
    final rawItems = [
      if (_mostrarRed) {'key': 'mapa_mundis', 'icon': Icons.public_outlined, 'active': Icons.public, 'label': 'Red'},
      {'key': 'home', 'icon': Icons.home_outlined, 'active': Icons.home, 'label': 'Inicio'},
      if (_canSeeTempChats) {'key': 'temp', 'icon': Icons.forum_outlined, 'active': Icons.forum, 'label': 'Chat Temp.'},
      if (_canSeeCaminadorMenu) {'key': 'caminador', 'icon': Icons.directions_walk_outlined, 'active': Icons.directions_walk, 'label': 'Caminador'},
      if (_isMotoboy) {'key': 'orders', 'icon': Icons.delivery_dining_outlined, 'active': Icons.delivery_dining, 'label': 'Mis Órdenes'},
    ];
    // Inicio se muestra primero en la barra; cada pestaña conserva su índice real en el IndexedStack.
    final order = [
      rawItems.indexWhere((m) => m['key'] == 'home'),
      for (var i = 0; i < rawItems.length; i++)
        if (rawItems[i]['key'] != 'home') i,
    ];

    // Badges por consulta periódica (no listener). Solo se piden los chats con
    // mensajes sin leer: el resto no aporta al conteo. Se cachea el stream para
    // que un rebuild no reinicie el polling.
    _badgeStream ??= pollQuery(
      FirebaseFirestore.instance
          .collection('user_conversations')
          .doc(_currentUserId)
          .collection('chats')
          .where('unreadCount', isGreaterThan: 0),
      const Duration(seconds: 20),
    );
    return StreamBuilder<QuerySnapshot>(
      stream: _badgeStream,
      builder: (_, snap) {
        int chatsUnread = 0;
        int tempUnread = 0;
        if (snap.hasData) {
          for (final doc in snap.data!.docs) {
            final data = doc.data() as Map<String, dynamic>? ?? const {};
            final unread = (data['unreadCount'] as num?)?.toInt() ?? 0;
            if (unread <= 0) continue;
            final groupChatId = (data['groupChatId'] as String? ?? '');
            // Chats de orden: no cuentan en badges porque solo se abren desde el botón Chat Temporal.
            if (groupChatId.startsWith('order-')) continue;
            chatsUnread += unread;
          }
        }

        return ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: Container(
              decoration: const BoxDecoration(
                color: ColorConstants.cardWhite,
                border: Border(top: BorderSide(color: ColorConstants.divider, width: 1)),
              ),
              child: SafeArea(
                top: false,
                child: SizedBox(
                  height: 60,
                  child: Row(
                    children: List.generate(order.length, (pos) {
                      final i = order[pos];
                      final item = rawItems[i];
                      final isActive = _selectedTab == i;
                      int badgeCount = 0;
                      if (item['key'] == 'orders') badgeCount = _orderBadge;
                      if (item['key'] == 'home') badgeCount = chatsUnread;
                      if (item['key'] == 'temp') badgeCount = tempUnread;
                      return Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            if (_isShiftUser && _mustStartShift) {
                              final lamanoUserId = _authProvider.prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
                              _showShiftLockDialog(lamanoUserId, mustStart: true);
                              return;
                            }
                            setState(() {
                              _selectedTab = i;
                              if (item['key'] == 'orders') _orderBadge = 0;
                            });
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Active indicator dot
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 200),
                                  width: isActive ? 24 : 0,
                                  height: 3,
                                  margin: const EdgeInsets.only(bottom: 4),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1FA45B),
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                                Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    Icon(
                                      isActive
                                          ? item['active'] as IconData
                                          : item['icon'] as IconData,
                                      color: isActive
                                          ? const Color(0xFF1FA45B)
                                          : ColorConstants.greyColor,
                                      size: 22,
                                    ),
                                    if (badgeCount > 0)
                                      Positioned(
                                        top: -4,
                                        right: -8,
                                        child: Container(
                                          padding: const EdgeInsets.all(3),
                                          decoration: const BoxDecoration(
                                            color: Colors.red,
                                            shape: BoxShape.circle,
                                          ),
                                          constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                                          child: Text(
                                            badgeCount > 99 ? '99+' : '$badgeCount',
                                            style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                                            textAlign: TextAlign.center,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  item['label'] as String,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
                                    color: isActive ? const Color(0xFF1FA45B) : ColorConstants.greyColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTopAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    String? label,
  }) {
    final iconColor = const Color(0xFF22C58B);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFE7F7F1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: label == null
          ? IconButton(
              icon: Icon(icon, color: iconColor, size: 20),
              tooltip: tooltip,
              splashRadius: 18,
              onPressed: onTap,
            )
          : InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, color: iconColor, size: 20),
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF22C58B),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  /// -------------------------------------------------------
  ///  CHANGELOG MODAL
  /// -------------------------------------------------------
  void _showChangelogModal() {
    final changelog = [
      _ChangelogEntry(
        version: 'v3.10.75',
        date: 'Mayo 2026',
        items: [
          '🚶 Nuevo tab Caminador visible solo para caminador y admin',
          '🔒 Chat Temporales más restringido por rol real del login',
          '🛠️ Ajustes internos de navegación y permisos',
        ],
      ),
      _ChangelogEntry(
        version: 'v3.10.10',
        date: 'Mayo 2026',
        items: [
          '🔔 Notificaciones push en grupos (igual que chats 1 a 1)',
          '🟢 Badges de no leídos estilo WhatsApp en lista de grupos',
          '💰 Dashboard: panel "Facturado" reemplaza "Otros pagos" (suma total + delivery de entregadas)',
          '📸 Finalizar orden ahora exige motoboy asignado + foto/comprobante subido',
          '💳 Crédito se descuenta al crear la orden (con re-chequeo anti-carrera) y se restaura al cancelar/anular',
          '🛠️ Estabilidad y correcciones varias',
        ],
      ),
      _ChangelogEntry(
        version: 'v3.9.0',
        date: 'Mayo 2026',
        items: [
          '🗺️ GPS Vivo en grupos — todos los miembros visibles en el mapa',
          '📞 Videollamadas y llamadas grupales Jitsi',
          '🛡️ Panel admin: mapa GPS en tiempo real de todos los usuarios',
          '📍 Localización de fondo siempre activa',
          '📋 Registro de cambios (esto que estás leyendo)',
        ],
      ),
      _ChangelogEntry(
        version: 'v3.8.0',
        date: 'Mayo 2026',
        items: [
          '📞 Llamadas anónimas Twilio para TODOS los usuarios',
          '🎨 Rediseño oscuro / deep-web (La Mano)',
          '💬 Notificación de llamada entrante en el chat',
          '🟢 Icono y splash screen de La Mano',
        ],
      ),
      _ChangelogEntry(
        version: 'v3.7.0',
        date: 'Abril 2026',
        items: [
          '📹 Videollamadas Jitsi auto-alojadas',
          '🔇 Llamadas de audio Jitsi',
          '🗺️ GPS en tiempo real en grupos',
          '📦 Motoboys: llamadas anónimas Twilio',
        ],
      ),
    ];

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
        decoration: const BoxDecoration(
          color: ColorConstants.cardWhite,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          border: Border(top: BorderSide(color: ColorConstants.primaryColor, width: 2)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: ColorConstants.primaryColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.terminal, color: Color(0xFF00E65A), size: 20),
                SizedBox(width: 8),
                Text(
                  'LA MANO — Registro de cambios',
                  style: TextStyle(
                    color: Color(0xFF00E65A),
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Divider(color: Color(0xFF1A4A2A)),
            Flexible(
              child: ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: changelog.length,
                itemBuilder: (_, i) {
                  final entry = changelog[i];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFF00E65A),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              entry.version,
                              style: const TextStyle(
                                  color: Colors.black,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            entry.date,
                            style: const TextStyle(color: Color(0xFF5A8A6A), fontSize: 12),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ...entry.items.map((item) => Padding(
                            padding: const EdgeInsets.only(bottom: 5, left: 4),
                            child: Text(
                              item,
                              style: const TextStyle(color: Color(0xFFCCFFDD), fontSize: 13),
                            ),
                          )),
                      const SizedBox(height: 16),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// -------------------------------------------------------
  ///  HOME BODY — Noticias + Grupos
  /// -------------------------------------------------------
  Widget _buildHomeBody() {
    // Accesos rápidos en tarjetas + chats y grupos unificados (orden de última actividad).
    return Container(
      color: Colors.white,
      child: SafeArea(
        child: Column(
          children: [
            // Degradado verde suave que se desvanece a blanco antes de las conversaciones.
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFEEF9F3), Colors.white],
                ),
              ),
              child: _buildQuickActions(),
            ),
            const Expanded(child: UnifiedChatsList()),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickActions() {
    Widget tile({
      required IconData icon,
      required String label,
      required VoidCallback onTap,
      bool badge = false,
    }) {
      final card = Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE3EEE8)),
              boxShadow: const [BoxShadow(color: Color(0x0F000000), blurRadius: 10, offset: Offset(0, 3))],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: const Color(0xFF1FA45B), size: 26),
                const SizedBox(height: 8),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: ColorConstants.textPrimary),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: badge ? conContadorOrdenes(card) : card,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Row(
        children: [
          if (_isAdmin)
            tile(
              icon: Icons.groups_rounded,
              label: 'Crear grupo',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AdminGroupManagePage()),
              ),
            ),
          tile(
            icon: Icons.swap_horiz_rounded,
            label: 'Traspaso',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const TraspasosActivosPage()),
            ),
          ),
          tile(
            icon: Icons.receipt_long_rounded,
            label: 'Lista de Órdenes',
            badge: true,
            onTap: _openListaOrdenes,
          ),
          tile(
            icon: Icons.person_rounded,
            label: 'Mi Perfil',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PerfilDashboardPage()),
            ),
          ),
          tile(
            icon: Icons.task_alt_rounded,
            label: 'Actualizaciones',
            onTap: () => AppUpdater.showVersionSheet(context),
          ),
        ],
      ),
    );
  }

  Widget _buildCaminadorTab() {
    return CaminadorPage(isAdmin: _isAdmin, isCaminador: _isCaminador);
  }

  String _formatChatTime(int ts) {
    if (ts <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ts);
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'ahora';
    if (diff.inHours < 1) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays < 7) return '${diff.inDays}d';
    return '${dt.day}/${dt.month}';
  }

  Widget _buildGroupsSection() {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('groups')
          .where('members', arrayContains: _currentUserId)
          .snapshots(),
      builder: (_, snapshot) {
        if (snapshot.hasError) {
          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
                color: ColorConstants.cardWhite,
                borderRadius: BorderRadius.circular(16)),
            child: Text(
              'No se pudo cargar grupos: ${snapshot.error}',
              style: const TextStyle(color: Colors.redAccent, fontSize: 12),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Center(
              child: CircularProgressIndicator(color: ColorConstants.themeColor));
        }
        final docs = [...snapshot.data!.docs]
          ..sort((a, b) {
            final da = a.data() as Map<String, dynamic>;
            final db = b.data() as Map<String, dynamic>;
            final ta = (da['lastTimestamp'] as num?)?.toInt() ??
                (da['createdAt'] as num?)?.toInt() ?? 0;
            final tb = (db['lastTimestamp'] as num?)?.toInt() ??
                (db['createdAt'] as num?)?.toInt() ?? 0;
            return tb.compareTo(ta);
          });
        if (docs.isEmpty) {
          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
                color: ColorConstants.cardWhite,
                borderRadius: BorderRadius.circular(16)),
            child: const Text(
              'No perteneces a ningún grupo aún.\nUn administrador puede agregarte.',
              style: TextStyle(color: ColorConstants.greyColor, fontSize: 13),
              textAlign: TextAlign.center,
            ),
          );
        }
        return Column(
          children: docs.map((doc) {
            final data = doc.data() as Map<String, dynamic>;
            final name = data['name'] as String? ?? 'Grupo';
            final description = data['description'] as String? ?? '';
            final memberCount = (data['members'] as List?)?.length ?? 0;
            final lastMessage = data['lastMessage'] as String? ?? '';
            final lastSenderName = data['lastSenderName'] as String? ?? '';
            final lastTs = (data['lastTimestamp'] as num?)?.toInt() ?? 0;
            final unread = ((data['unreadCounts'] as Map?)?[_currentUserId] as num?)?.toInt() ?? 0;
            final groupImage = (data['groupImage'] as String?) ?? '';

            final subtitleText = lastMessage.isNotEmpty
                ? (lastSenderName.isNotEmpty ? '$lastSenderName: $lastMessage' : lastMessage)
                : (description.isNotEmpty ? description : '$memberCount miembros');

            // Color avatar basado en nombre del grupo
            final avatarColors = [
              ColorConstants.policeBlue, ColorConstants.motoboyGreen,
              ColorConstants.trafficOrange, ColorConstants.accidentYellow,
              ColorConstants.dangerRed,
            ];
            final avatarColor = avatarColors[name.length % avatarColors.length];

            return GestureDetector(
              onTap: () {
                // Mark as read in background - don't await
                FirebaseFirestore.instance
                    .collection('groups')
                    .doc(doc.id)
                    .set({
                  'unreadCounts': {_currentUserId: 0},
                }, SetOptions(merge: true)).catchError((_) => null);
                
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => GroupChatPage(
                      arguments: GroupChatArguments(
                        groupId: doc.id,
                        groupName: name,
                        groupDescription: description,
                        groupImage: groupImage,
                      ),
                    ),
                  ),
                );
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: ColorConstants.cardWhite,
                  borderRadius: BorderRadius.circular(16),
                  border: unread > 0
                      ? Border.all(color: ColorConstants.primaryColor.withValues(alpha: 0.4), width: 1)
                      : Border.all(color: ColorConstants.divider, width: 1),
                ),
                child: Row(
                  children: [
                    // Avatar
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        CircleAvatar(
                          radius: 26,
                          backgroundColor: avatarColor.withOpacity(0.15),
                          backgroundImage: groupImage.isNotEmpty ? NetworkImage(groupImage) : null,
                          child: groupImage.isEmpty
                              ? Text(
                                  name.isNotEmpty ? name[0].toUpperCase() : 'G',
                                  style: TextStyle(
                                      color: avatarColor,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 18),
                                )
                              : null,
                        ),
                        // Online dot
                        Positioned(
                          bottom: 0,
                          right: 0,
                          child: Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              color: ColorConstants.motoboyGreen,
                              shape: BoxShape.circle,
                              border: Border.all(color: ColorConstants.cardWhite, width: 2),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 12),
                    // Content
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  name,
                                  style: TextStyle(
                                    fontWeight: unread > 0 ? FontWeight.bold : FontWeight.w600,
                                    color: ColorConstants.textPrimary,
                                    fontSize: 14,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (lastTs > 0)
                                Text(
                                  _formatChatTime(lastTs),
                                  style: TextStyle(
                                    color: unread > 0
                                        ? ColorConstants.themeColor
                                        : ColorConstants.greyColor,
                                    fontSize: 11,
                                    fontWeight: unread > 0 ? FontWeight.bold : FontWeight.normal,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  subtitleText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: unread > 0
                                        ? ColorConstants.textSecondary
                                        : ColorConstants.greyColor,
                                    fontSize: 12,
                                    fontWeight: unread > 0 ? FontWeight.w500 : FontWeight.normal,
                                  ),
                                ),
                              ),
                              if (unread > 0) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: ColorConstants.themeColor,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    unread > 99 ? '99+' : '$unread',
                                    style: const TextStyle(
                                        color: Colors.black,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 5),
                          // Members badge
                          Row(
                            children: [
                              Icon(Icons.people_outline,
                                  size: 11, color: ColorConstants.greyColor),
                              const SizedBox(width: 3),
                              Text(
                                '$memberCount miembros',
                                style: const TextStyle(
                                    fontSize: 10, color: ColorConstants.greyColor),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        );
      },
    );
  }

  // -------------------------------------------------------

  Widget _buildPopupMenu() {
    return PopupMenuButton<MenuSetting>(
      icon: const Icon(Icons.more_vert, color: Colors.black),
      onSelected: _onItemMenuPress,
      itemBuilder: (_) {
        return _dynamicMenus.map(
          (choice) {
            return PopupMenuItem<MenuSetting>(
                value: choice,
                child: Row(
                  children: [
                    Icon(
                      choice.icon,
                      color: ColorConstants.primaryColor,
                    ),
                    SizedBox(
                      width: 10,
                    ),
                    Text(
                      choice.title,
                      style: TextStyle(color: ColorConstants.primaryColor),
                    ),
                  ],
                ));
          },
        ).toList();
      },
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _panicAlertService?.stop();
    _setUserPresence(false);
    LocationTracker.instance.stop(_currentUserId);
    _btnClearController.close();
    _tokenRefreshSubscription?.cancel();
    super.dispose();
  }
}

class _ChangelogEntry {
  final String version;
  final String date;
  final List<String> items;
  const _ChangelogEntry({required this.version, required this.date, required this.items});
}
