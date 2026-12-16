import 'package:flutter/material.dart';
import 'package:flutter_chat_demo/constants/color_constants.dart';
import 'package:flutter_chat_demo/providers/auth_provider.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'home_page.dart';

class LoginPage extends StatefulWidget {
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  String _appVersion = '';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => _appVersion = '${info.version} (build ${info.buildNumber})');
    });
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final authProvider = Provider.of<AuthProvider>(context);
    switch (authProvider.status) {
      case Status.authenticateError:
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final msg = authProvider.lastErrorMessage.isNotEmpty
              ? authProvider.lastErrorMessage
              : 'Usuario o contraseña incorrectos';
          Fluttertoast.showToast(msg: msg, backgroundColor: Colors.red);
        });
        break;
      case Status.authenticated:
        WidgetsBinding.instance.addPostFrameCallback((_) {
          Fluttertoast.showToast(
            msg: '¡Bienvenido, aventurero!',
            backgroundColor: const Color(0xFFFFD700),
            textColor: Colors.black,
          );
        });
        break;
      default:
        break;
    }

    return Scaffold(
      backgroundColor: ColorConstants.bgApp,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: MediaQuery.of(context).size.height -
                  MediaQuery.of(context).padding.top -
                  MediaQuery.of(context).padding.bottom,
            ),
            child: IntrinsicHeight(
              child: Column(
                children: [
                  const SizedBox(height: 48),
                  _buildLogo(),
                  const SizedBox(height: 40),
                  _buildForm(authProvider),
                  const SizedBox(height: 16),
                  _buildRegisterButton(),
                  const Spacer(),
                  const SizedBox(height: 16),
                  Text(
                    _appVersion.isNotEmpty ? 'v$_appVersion' : '',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: ColorConstants.textSecondary, fontSize: 11),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLogo() {
    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: Image.asset('images/app_icon.png', width: 88, height: 88),
        ),
        const SizedBox(height: 16),
        const Text(
          'LA MANO',
          style: TextStyle(
            color: ColorConstants.textPrimary,
            fontSize: 26,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.5,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Inicia sesión para continuar',
          style: TextStyle(color: ColorConstants.textSecondary, fontSize: 14),
        ),
      ],
    );
  }

  Widget _buildForm(AuthProvider authProvider) {
    final loading = authProvider.status == Status.authenticating;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _muTextField(
          controller: _usernameController,
          hint: 'Usuario',
          icon: Icons.person_outline,
          action: TextInputAction.next,
        ),
        const SizedBox(height: 12),
        _muTextField(
          controller: _passwordController,
          hint: 'Contraseña',
          icon: Icons.lock_outline,
          obscure: _obscurePassword,
          action: TextInputAction.done,
          onSubmitted: (_) => _signIn(authProvider),
          suffixIcon: IconButton(
            icon: Icon(
              _obscurePassword
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              color: ColorConstants.textSecondary,
              size: 20,
            ),
            onPressed: () =>
                setState(() => _obscurePassword = !_obscurePassword),
          ),
        ),
        const SizedBox(height: 24),
        SizedBox(
          height: 52,
          child: ElevatedButton(
            onPressed: loading ? null : () => _signIn(authProvider),
            style: ElevatedButton.styleFrom(
              backgroundColor: ColorConstants.primaryColor,
              foregroundColor: Colors.white,
              disabledBackgroundColor:
                  ColorConstants.primaryColor.withValues(alpha: 0.6),
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(26)),
            ),
            child: loading
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2.5),
                  )
                : const Text(
                    'Entrar',
                    style: TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _muTextField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool obscure = false,
    TextInputAction action = TextInputAction.next,
    ValueChanged<String>? onSubmitted,
    Widget? suffixIcon,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      textInputAction: action,
      onSubmitted: onSubmitted,
      style: const TextStyle(color: ColorConstants.textPrimary, fontSize: 15),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: ColorConstants.textSecondary),
        prefixIcon: Icon(icon, color: ColorConstants.textSecondary, size: 20),
        suffixIcon: suffixIcon,
        filled: true,
        fillColor: ColorConstants.cardWhite,
        isDense: false,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(26),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(26),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(26),
          borderSide: const BorderSide(color: ColorConstants.primaryColor, width: 1.5),
        ),
        contentPadding:
            const EdgeInsets.symmetric(vertical: 16, horizontal: 18),
      ),
    );
  }

  Widget _buildRegisterButton() {
    return TextButton(
      onPressed: () async {
        final uri = Uri.parse('https://www.mu-online.cl/regnewuser.asp');
        if (await canLaunchUrl(uri)) {
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        }
      },
      child: const Text(
        '¿No tienes cuenta? Crear cuenta nueva',
        style: TextStyle(
          color: ColorConstants.primaryColor,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Future<void> _signIn(AuthProvider authProvider) async {
    final username = _usernameController.text.trim();
    final password = _passwordController.text;

    if (username.isEmpty || password.isEmpty) {
      Fluttertoast.showToast(msg: 'Usuario y contraseña son obligatorios');
      return;
    }

    final isSuccess =
        await authProvider.handlePageSignIn(username, password);
    if (!mounted) return;
    if (isSuccess) {
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => HomePage()),
      );
    } else {
      final message = authProvider.lastErrorMessage.isNotEmpty
          ? authProvider.lastErrorMessage
          : 'No se pudo iniciar sesión';
      Fluttertoast.showToast(msg: message, backgroundColor: Colors.red);
    }
  }
}
