import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _kPinKey = 'app_pin_hash';

const _kPinBg = Color(0xFF000000);
const _kPinAccent = Color(0xFFF5C518);
const _kPinKeyBg = Color(0xFF1C1C1E);

/// Devuelve true si el usuario ya tiene PIN configurado.
Future<bool> hasPinSet() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.containsKey(_kPinKey);
}

String _hashPin(String pin) {
  final bytes = utf8.encode(pin);
  return sha256.convert(bytes).toString();
}

/// Guarda el PIN (hash).
Future<void> savePin(String pin) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_kPinKey, _hashPin(pin));
}

/// Verifica si el PIN ingresado es correcto.
Future<bool> verifyPin(String pin) async {
  final prefs = await SharedPreferences.getInstance();
  final stored = prefs.getString(_kPinKey);
  if (stored == null) return true; // sin PIN configurado, pasa libre
  return stored == _hashPin(pin);
}

enum PinMode { setup, verify }

class PinLockPage extends StatefulWidget {
  final PinMode mode;
  /// Callback cuando el PIN es correcto / configurado.
  final VoidCallback onSuccess;

  const PinLockPage({
    Key? key,
    required this.mode,
    required this.onSuccess,
  }) : super(key: key);

  @override
  State<PinLockPage> createState() => _PinLockPageState();
}

class _PinLockPageState extends State<PinLockPage> {
  String _pin = '';
  String _confirmPin = '';
  bool _isConfirming = false;
  String _errorMsg = '';

  void _onKey(String digit) {
    if (_pin.length >= 6) return;
    setState(() {
      _errorMsg = '';
      _pin += digit;
    });
    if (_pin.length == 6) _handleComplete();
  }

  void _onDelete() {
    if (_pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  Future<void> _handleComplete() async {
    if (widget.mode == PinMode.setup) {
      if (!_isConfirming) {
        // Primera vez: guardar y pedir confirmación
        setState(() {
          _confirmPin = _pin;
          _pin = '';
          _isConfirming = true;
        });
      } else {
        // Confirmación
        if (_pin == _confirmPin) {
          await savePin(_pin);
          widget.onSuccess();
        } else {
          setState(() {
            _pin = '';
            _confirmPin = '';
            _isConfirming = false;
            _errorMsg = 'Los PINs no coinciden. Intenta de nuevo.';
          });
        }
      }
    } else {
      // Modo verificación
      final ok = await verifyPin(_pin);
      if (ok) {
        widget.onSuccess();
      } else {
        setState(() {
          _pin = '';
          _errorMsg = 'PIN incorrecto';
        });
      }
    }
  }

  void _showForgotPin() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('PIN olvidado'),
        content: const Text(
            'Para restablecer el PIN, cierra sesión desde la app o pide ayuda al administrador.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Entendido'),
          ),
        ],
      ),
    );
  }

  Widget _buildDots() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(6, (i) {
        final filled = i < _pin.length;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          margin: const EdgeInsets.symmetric(horizontal: 10),
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: filled ? _kPinAccent : Colors.transparent,
            border: Border.all(color: _kPinAccent, width: 2),
          ),
        );
      }),
    );
  }

  Widget _buildKey(String label, {VoidCallback? onTap, Widget? child}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        width: 80,
        height: 64,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: _kPinKeyBg,
          borderRadius: BorderRadius.circular(20),
        ),
        child: child ??
            Text(
              label,
              style: const TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w500,
                color: Colors.white,
              ),
            ),
      ),
    );
  }

  Widget _buildKeypad() {
    final keys = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
      ['', '0', 'del'],
    ];
    return Column(
      children: keys.map((row) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: row.map((k) {
              if (k == '') return const SizedBox(width: 80, height: 64);
              if (k == 'del') {
                return _buildKey(
                  '',
                  onTap: _onDelete,
                  child: const Icon(Icons.backspace_outlined,
                      color: Colors.white),
                );
              }
              return _buildKey(k, onTap: () => _onKey(k));
            }).toList(),
          ),
        );
      }).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    String title;
    String subtitle;
    if (widget.mode == PinMode.setup) {
      title = _isConfirming ? 'Confirma tu PIN' : 'Crear PIN de acceso';
      subtitle = _isConfirming
          ? 'Ingresa el PIN nuevamente para confirmar'
          : 'Elige un PIN de 6 dígitos para proteger la app';
    } else {
      title = 'Ingresa tu PIN';
      subtitle = 'Ingresa tu PIN para continuar';
    }

    return Scaffold(
      backgroundColor: _kPinBg,
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 40),
            ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: Image.asset('images/app_icon.png',
                  width: 96, height: 96, fit: BoxFit.cover),
            ),
            const SizedBox(height: 24),
            Text(title,
                style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    color: Colors.white)),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 40),
              child: Text(subtitle,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 14, color: Colors.white60)),
            ),
            const SizedBox(height: 36),
            _buildDots(),
            const SizedBox(height: 12),
            AnimatedOpacity(
              opacity: _errorMsg.isEmpty ? 0 : 1,
              duration: const Duration(milliseconds: 200),
              child: Text(_errorMsg,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 13)),
            ),
            const Spacer(),
            _buildKeypad(),
            const SizedBox(height: 16),
            if (widget.mode == PinMode.verify)
              TextButton(
                onPressed: _showForgotPin,
                child: const Text('¿Olvidaste tu PIN?',
                    style: TextStyle(color: _kPinAccent, fontSize: 15)),
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}
