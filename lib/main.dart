import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' hide AuthProvider;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_chat_demo/constants/app_constants.dart';
import 'package:flutter_chat_demo/constants/firestore_constants.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'constants/color_constants.dart';
import 'package:google_fonts/google_fonts.dart';
import 'pages/pages.dart';
import 'pages/pin_lock_page.dart';
import 'providers/providers.dart';
import 'utils/foreground_gps_service.dart';
import 'services/shared_sticker_share_service.dart';
import 'services/group_radio_service.dart';


// ── Global navigator key so background handler can push routes ────────────────
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

// ── Background / terminated FCM handler ──────────────────────────────────────
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();

  // ── Cierre remoto desde el panel "La Mano" (funciona en background) ──
  if (message.data['type'] == 'force_logout') {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('force_logout_pending', true);
    } catch (_) {}
    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {}
    try {
      await FirebaseAuth.instance.signOut();
    } catch (_) {}
    return;
  }

  if (message.data['type'] != 'incoming_call') return;

  final roomName    = message.data['room_name']    ?? '';
  final callerName  = message.data['caller_name']  ?? 'Alguien';
  final isVideo     = message.data['is_video']     == 'true';
  final isGroupCall = message.data['is_group_call'] == 'true';
  final groupName   = message.data['group_name']   ?? '';
  // Use server-generated title/body when available
  final title = message.data['title'] as String? ??
      (isGroupCall
          ? (isVideo ? '📹 Videollamada grupal' : '📞 Llamada grupal')
          : (isVideo ? '📹 Videollamada entrante' : '📞 Llamada entrante'));
  final bodyText = message.data['body'] as String? ??
      (isGroupCall
          ? '$callerName inició una llamada'
          : '$callerName te está llamando');

  if (roomName.isEmpty) return;

  const channel = AndroidNotificationChannel(
    'incoming_call_v1',
    'Llamadas entrantes',
    description: 'Notificaciones de llamadas entrantes',
    importance: Importance.max,
    playSound: true,
    enableVibration: true,
  );

  final plugin = FlutterLocalNotificationsPlugin();
  await plugin.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('app_icon'),
    ),
  );
  await plugin
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(channel);

  // payload: call|roomName|callerName|isVideo|isGroupCall|groupName
  await plugin.show(
    id: 9999,
    title: title,
    body: bodyText,
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        'incoming_call_v1',
        'Llamadas entrantes',
        importance: Importance.max,
        priority: Priority.max,
        fullScreenIntent: true,
        category: AndroidNotificationCategory.call,
        visibility: NotificationVisibility.public,
        playSound: true,
        enableVibration: true,
        ongoing: false,
        autoCancel: true,
        onlyAlertOnce: true,
        timeoutAfter: 30000,
        actions: [
          const AndroidNotificationAction('decline', 'Rechazar',
              cancelNotification: true),
          const AndroidNotificationAction('accept', 'Aceptar',
              cancelNotification: true),
        ],
        additionalFlags: Int32List.fromList([4]),
      ),
    ),
    payload: 'call|$roomName|$callerName|${isVideo ? '1' : '0'}|${isGroupCall ? '1' : '0'}|$groupName',
  );
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    Zone.current.handleUncaughtError(
      details.exception,
      details.stack ?? StackTrace.current,
    );
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    debugPrint('Uncaught platform error: $error');
    debugPrintStack(stackTrace: stack);
    return true;
  };

  try {
    if (kIsWeb) {
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: 'AIzaSyAueOUp_lUGkIRKsSo7u09_SH3lfPSQ4ws',
          appId: '1:415868449671:android:fa3739dfc955fd5c2e1922',
          messagingSenderId: '415868449671',
          projectId: 'chat-70137',
          storageBucket: 'chat-70137.firebasestorage.app',
        ),
      );
    } else {
      await Firebase.initializeApp();
    }
  } catch (e) {
    final msg = e.toString();
    final isDuplicateDefaultApp =
        msg.contains('duplicate-app') ||
        msg.contains('already exists') ||
        msg.contains('[DEFAULT]');
    if (!isDuplicateDefaultApp && Firebase.apps.isEmpty) {
      rethrow;
    }
  }

  // Register background FCM handler BEFORE runApp
  try {
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
  } catch (e) {
    debugPrint('FCM background handler registration failed: $e');
  }

  // ── MIGRATION FIX: Clear old project data ──
  try {
    final currentProject = Firebase.app().options.projectId;
    if (currentProject != 'chat-70137') {
      debugPrint('⚠️ Wrong Firebase project detected: $currentProject');
      debugPrint('🔄 Clearing old data and forcing re-login...');
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
      await FirebaseAuth.instance.signOut();
    }
  } catch (e) {
    debugPrint('Migration check failed: $e');
  }

  // Init foreground GPS task config (no-op if already configured)
  try {
    initForegroundTaskConfig();
  } catch (e) {
    debugPrint('Foreground task init failed: $e');
  }

  try {
    await SharedStickerShareService.instance.init();
  } catch (e) {
    debugPrint('Shared sticker service init failed: $e');
  }

  SharedPreferences prefs = await SharedPreferences.getInstance();
  runApp(MyApp(prefs: prefs));
}

class MyApp extends StatelessWidget {
  final SharedPreferences prefs;

  MyApp({required this.prefs});

  final _firebaseFirestore = FirebaseFirestore.instance;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(
          create: (_) => AuthProvider(
            firebaseAuth: FirebaseAuth.instance,
            googleSignIn: GoogleSignIn(),
            prefs: this.prefs,
            firebaseFirestore: this._firebaseFirestore,
          ),
        ),
        Provider<SettingProvider>(
          create: (_) => SettingProvider(
            prefs: this.prefs,
            firebaseFirestore: this._firebaseFirestore,
          ),
        ),
        Provider<HomeProvider>(
          create: (_) => HomeProvider(
            firebaseFirestore: this._firebaseFirestore,
          ),
        ),
        Provider<ChatProvider>(
          create: (_) => ChatProvider(
            prefs: this.prefs,
            firebaseFirestore: this._firebaseFirestore,
          ),
        ),
      ],
      child: MaterialApp(
        title: AppConstants.appTitle,
        navigatorKey: navigatorKey,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.light,
          scaffoldBackgroundColor: ColorConstants.bgApp,
          colorScheme: const ColorScheme.light(
            primary: ColorConstants.primaryColor,
            secondary: ColorConstants.accentGreen,
            surface: ColorConstants.cardWhite,
            onPrimary: Colors.white,
            onSurface: ColorConstants.textPrimary,
          ),
          appBarTheme: const AppBarTheme(
            backgroundColor: Colors.white,
            foregroundColor: ColorConstants.textPrimary,
            elevation: 0,
            scrolledUnderElevation: 2,
            surfaceTintColor: Colors.transparent,
            centerTitle: true,
            titleTextStyle: TextStyle(
              color: ColorConstants.textPrimary,
              fontSize: 19,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
            ),
          ),
          cardTheme: CardThemeData(
            color: ColorConstants.cardWhite,
            elevation: 0,
            shadowColor: Color(0x18000000),
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(16)),
              side: BorderSide(color: ColorConstants.divider, width: 1),
            ),
          ),
          bottomNavigationBarTheme: const BottomNavigationBarThemeData(
            backgroundColor: ColorConstants.cardWhite,
            selectedItemColor: ColorConstants.primaryColor,
            unselectedItemColor: ColorConstants.greyColor,
            type: BottomNavigationBarType.fixed,
            elevation: 8,
            selectedLabelStyle: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
            unselectedLabelStyle: TextStyle(fontSize: 12),
          ),
          floatingActionButtonTheme: const FloatingActionButtonThemeData(
            backgroundColor: ColorConstants.themeColor,
            foregroundColor: Colors.white,
            elevation: 3,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(18)),
            ),
          ),
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: ColorConstants.surfaceLight,
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            hintStyle: const TextStyle(color: ColorConstants.textSecondary),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(24),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(24),
              borderSide: const BorderSide(color: ColorConstants.divider, width: 1),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(24),
              borderSide: const BorderSide(color: ColorConstants.primaryColor, width: 1.5),
            ),
          ),
          elevatedButtonTheme: ElevatedButtonThemeData(
            style: ElevatedButton.styleFrom(
              backgroundColor: ColorConstants.primaryColor,
              foregroundColor: Colors.white,
              elevation: 1,
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
              textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
          textButtonTheme: TextButtonThemeData(
            style: TextButton.styleFrom(
              foregroundColor: ColorConstants.primaryColor,
              textStyle: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          chipTheme: ChipThemeData(
            backgroundColor: ColorConstants.surfaceLight,
            side: const BorderSide(color: ColorConstants.divider),
            labelStyle: const TextStyle(color: ColorConstants.textPrimary, fontSize: 13),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          ),
          dialogTheme: DialogThemeData(
            backgroundColor: ColorConstants.cardWhite,
            elevation: 4,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            titleTextStyle: const TextStyle(
              color: ColorConstants.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          snackBarTheme: SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
            backgroundColor: ColorConstants.textPrimary,
            contentTextStyle: const TextStyle(color: Colors.white),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          pageTransitionsTheme: const PageTransitionsTheme(
            builders: {
              TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
              TargetPlatform.iOS: ZoomPageTransitionsBuilder(),
            },
          ),
          dividerColor: ColorConstants.divider,
          textTheme: GoogleFonts.poppinsTextTheme(
            ThemeData.light().textTheme.copyWith(
              bodyMedium: const TextStyle(color: ColorConstants.textPrimary),
              bodySmall: const TextStyle(color: ColorConstants.textSecondary),
            ),
          ),
        ),
        home: AppShell(),
        debugShowCheckedModeBanner: false,
      ),
    );
  }
}

/// Wrapper que gestiona el PIN lock sobre toda la app.
class AppShell extends StatefulWidget {
  const AppShell({Key? key}) : super(key: key);
  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  bool _locked = false;
  PinMode _pinMode = PinMode.verify;
  bool _mustRelockOnResume = false;

  // Only write when presence actually changes; `inactive` fires on
  // notification pulls, dialogs and keyboard, which used to write each time.
  bool? _lastOnline;

  // ── Remote session control ("La Mano" admin panel) ──
  StreamSubscription<User?>? _authSub;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _sessionSub;
  StreamSubscription<RemoteMessage>? _fcmSub;
  String? _watchedUid;
  bool _loggingOutRemotely = false;

  void _setOnline(bool online) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    if (_lastOnline == online) return;
    _lastOnline = online;
    FirebaseFirestore.instance.collection(FirestoreConstants.pathUserCollection).doc(uid).update({
      FirestoreConstants.isOnline: online,
      FirestoreConstants.lastSeen: DateTime.now().millisecondsSinceEpoch,
    }).catchError((_) {});
  }

  /// Escribe versión/plataforma del dispositivo en el doc del usuario para
  /// que el panel "La Mano" sepa qué versión tiene cada quien.
  Future<void> _writeDeviceInfo(String uid) async {
    try {
      final info = await PackageInfo.fromPlatform();
      await FirebaseFirestore.instance
          .collection(FirestoreConstants.pathUserCollection)
          .doc(uid)
          .set({
        'appVersion': info.version,
        'appBuild': int.tryParse(info.buildNumber) ?? 0,
        'platform': Platform.isAndroid ? 'android' : (Platform.isIOS ? 'ios' : 'other'),
        // Al iniciar sesión limpiamos cualquier orden de cierre previa.
        'force_logout': false,
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  /// Observa el doc del usuario; si el admin pone force_logout=true, cerramos
  /// sesión y desconectamos todo (radio, presencia, push).
  void _watchSession(String uid) {
    if (_watchedUid == uid && _sessionSub != null) return;
    _sessionSub?.cancel();
    _watchedUid = uid;
    _sessionSub = FirebaseFirestore.instance
        .collection(FirestoreConstants.pathUserCollection)
        .doc(uid)
        .snapshots()
        .listen((snap) {
      final data = snap.data();
      if (data == null) return;
      if (data['force_logout'] == true) {
        _forceRemoteLogout();
      }
    });
  }

  Future<void> _forceRemoteLogout() async {
    if (_loggingOutRemotely) return;
    _loggingOutRemotely = true;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    try {
      // 1) Desconectar radio (Agora) si estaba activa.
      try {
        await GroupRadioService().disconnect();
      } catch (_) {}
      // 2) Quitar token de push para dejar de recibir llamadas/mensajes.
      try {
        await FirebaseMessaging.instance.deleteToken();
      } catch (_) {}
      // 3) Marcar offline y confirmar el cierre al servidor (y limpiar la bandera).
      if (uid != null) {
        await FirebaseFirestore.instance
            .collection(FirestoreConstants.pathUserCollection)
            .doc(uid)
            .set({
          FirestoreConstants.isOnline: false,
          FirestoreConstants.lastSeen: DateTime.now().millisecondsSinceEpoch,
          'force_logout': false,
          'session_closed_at': DateTime.now().millisecondsSinceEpoch,
        }, SetOptions(merge: true)).catchError((_) {});
      }
      // 4) Cerrar sesión de Firebase/Google.
      try {
        await FirebaseAuth.instance.signOut();
      } catch (_) {}
    } finally {
      _sessionSub?.cancel();
      _sessionSub = null;
      _watchedUid = null;
      // 5) Mandar a la pantalla de login quitando todo el stack.
      final nav = navigatorKey.currentState;
      if (nav != null) {
        nav.pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => LoginPage()),
          (_) => false,
        );
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkInitialPin();
    _setOnline(true);
    // Vigila login/logout: al haber usuario, registra versión y escucha
    // órdenes de cierre remoto del panel "La Mano".
    _authSub = FirebaseAuth.instance.authStateChanges().listen((user) async {
      if (user != null) {
        _loggingOutRemotely = false;
        await _writeDeviceInfo(user.uid); // limpia force_logout antes de escuchar
        _watchSession(user.uid);
      } else {
        _sessionSub?.cancel();
        _sessionSub = null;
        _watchedUid = null;
      }
    });
    // Cierre remoto por push mientras la app está en primer plano.
    _fcmSub = FirebaseMessaging.onMessage.listen((msg) {
      if (msg.data['type'] == 'force_logout') {
        _forceRemoteLogout();
      }
    });
  }

  @override
  void dispose() {
    _setOnline(false);
    _authSub?.cancel();
    _sessionSub?.cancel();
    _fcmSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _checkInitialPin() async {
    final has = await hasPinSet();
    setState(() {
      _pinMode = has ? PinMode.verify : PinMode.setup;
      _locked = true; // always require PIN flow on startup; enforce setup when missing
    });
  }

  /// Al volver a primer plano revisa si el panel "La Mano" ordenó cerrar la
  /// sesión mientras estábamos en segundo plano (bandera local del push o el
  /// doc del usuario). Una sola lectura: impacto de cuota mínimo.
  Future<void> _checkRemoteLogoutOnResume() async {
    if (_loggingOutRemotely) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('force_logout_pending') == true) {
        await prefs.setBool('force_logout_pending', false);
        _forceRemoteLogout();
        return;
      }
    } catch (_) {}
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      final snap = await FirebaseFirestore.instance
          .collection(FirestoreConstants.pathUserCollection)
          .doc(uid)
          .get();
      if (snap.data()?['force_logout'] == true) {
        _forceRemoteLogout();
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _setOnline(true);
        _checkRemoteLogoutOnResume();
        if (_mustRelockOnResume) {
          _mustRelockOnResume = false;
          _checkResumePin();
        }
        break;
      case AppLifecycleState.inactive:
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _setOnline(false);
        _mustRelockOnResume = true;
        if (mounted) {
          setState(() => _locked = true);
        }
        break;
      case AppLifecycleState.detached:
        _setOnline(false);
        _mustRelockOnResume = true;
        if (mounted) {
          setState(() => _locked = true);
        }
        // Desconectar radio al cerrar la app
        GroupRadioService().disconnect();
        break;
    }
  }

  Future<void> _checkResumePin() async {
    final has = await hasPinSet();
    if (!mounted) return;
    if (has) {
      setState(() {
        _pinMode = PinMode.verify;
        _locked = true;
      });
      return;
    }
    // If no PIN exists yet, force setup gate instead of leaving app unlocked.
    setState(() {
      _pinMode = PinMode.setup;
      _locked = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_locked) {
      return PinLockPage(
        mode: _pinMode,
        onSuccess: () => setState(() => _locked = false),
      );
    }
    return SplashPage();
  }
}
