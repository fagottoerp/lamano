import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// Escucha ofertas libres (api_ofertas_libres.php) y muestra un aviso
/// a pantalla completa con vibración y sonido cuando llega una nueva.
class OfertasLibresListener extends StatefulWidget {
  const OfertasLibresListener({
    super.key,
    required this.userId,
    required this.rolId,
    required this.child,
    this.onTomada,
  });

  final String userId;
  final String rolId;
  final Widget child;
  final VoidCallback? onTomada;

  @override
  State<OfertasLibresListener> createState() => _OfertasLibresListenerState();
}

class _OfertasLibresListenerState extends State<OfertasLibresListener> {
  static const _rolesPermitidos = {'8', '7117'}; // motoboy, operador_delivery
  static const _intervalo = Duration(seconds: 15);

  Timer? _timer;
  final Set<int> _vistas = {};
  bool _avisoAbierto = false;

  bool get _habilitado =>
      widget.userId.isNotEmpty && _rolesPermitidos.contains(widget.rolId);

  @override
  void initState() {
    super.initState();
    _sincronizarTimer();
  }

  // El rol llega desde preferencias después del primer build,
  // por eso el temporizador se revisa también al cambiar el widget.
  @override
  void didUpdateWidget(covariant OfertasLibresListener oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sincronizarTimer();
  }

  void _sincronizarTimer() {
    if (_habilitado) {
      if (_timer == null) {
        _consultar();
        _timer = Timer.periodic(_intervalo, (_) => _consultar());
      }
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _consultar() async {
    if (_avisoAbierto || !mounted) return;
    try {
      final uri = Uri.parse(
          'http://93.127.135.73/lamano/api_ofertas_libres.php?user_id=${widget.userId}');
      final resp = await http.get(uri).timeout(const Duration(seconds: 15));
      if (!mounted || resp.statusCode != 200) return;
      final data = json.decode(resp.body);
      final ofertas = (data['ofertas'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      final nuevas = ofertas
          .where((o) => !_vistas.contains(o['order_id'] as int))
          .toList();
      if (nuevas.isEmpty) return;

      final oferta = nuevas.first;
      _vistas.add(oferta['order_id'] as int);
      _avisoAbierto = true;
      _alertar();
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _OfertaDialog(
          oferta: oferta,
          userId: widget.userId,
          onTomada: widget.onTomada,
        ),
      );
      _avisoAbierto = false;
    } catch (_) {
      // Sin conexión: se reintenta en el siguiente ciclo.
    }
  }

  Future<void> _alertar() async {
    for (var i = 0; i < 3; i++) {
      HapticFeedback.heavyImpact();
      SystemSound.play(SystemSoundType.alert);
      await Future.delayed(const Duration(milliseconds: 700));
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _OfertaDialog extends StatefulWidget {
  const _OfertaDialog({
    required this.oferta,
    required this.userId,
    this.onTomada,
  });

  final Map<String, dynamic> oferta;
  final String userId;
  final VoidCallback? onTomada;

  @override
  State<_OfertaDialog> createState() => _OfertaDialogState();
}

class _OfertaDialogState extends State<_OfertaDialog> {
  bool _enviando = false;
  String? _resultado;
  bool _tomada = false;

  Future<void> _tomar() async {
    setState(() => _enviando = true);
    final id = widget.oferta['order_id'] as int;
    try {
      final uri = Uri.parse(
          'http://93.127.135.73/lamano/api_ofertas_libres.php?user_id=${widget.userId}');
      final resp = await http
          .post(uri,
              headers: {'Content-Type': 'application/json'},
              body: json.encode({'order_id': id}))
          .timeout(const Duration(seconds: 15));
      final data = json.decode(resp.body) as Map<String, dynamic>;
      final ok = data['success'] == true;
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
        widget.onTomada?.call();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(data['message']?.toString() ?? 'Orden tomada')),
        );
        return;
      }
      setState(() {
        _enviando = false;
        _tomada = data['taken'] == true;
        _resultado = data['message']?.toString() ?? 'No se pudo tomar la orden';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _resultado = 'Sin conexión. Intenta de nuevo.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.oferta;
    final id = o['order_id'];
    final total = (o['total'] as num?)?.toDouble() ?? 0;
    final delivery = (o['delivery_price'] as num?)?.toDouble() ?? 0;
    final direccion = (o['address'] ?? '').toString();

    return AlertDialog(
      backgroundColor: Colors.white,
      title: Text(
        '🚨 ¡NUEVA ORDEN #$id!',
        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 20),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('📍 $direccion'),
          const SizedBox(height: 8),
          Text('💰 Total: \$${total.toStringAsFixed(0)}'),
          Text('🛵 Delivery: \$${delivery.toStringAsFixed(0)}'),
          if (_resultado != null) ...[
            const SizedBox(height: 12),
            Text(
              _resultado!,
              style: TextStyle(
                color: _tomada ? Colors.red : Colors.black87,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
      actions: _tomada || _resultado != null && !_enviando
          ? [
              if (_tomada)
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Aceptar'),
                )
              else
                TextButton(
                  onPressed: _tomar,
                  child: const Text('Reintentar'),
                ),
            ]
          : [
              TextButton(
                onPressed: _enviando ? null : () => Navigator.of(context).pop(),
                child: const Text('Ahora no'),
              ),
              ElevatedButton(
                onPressed: _enviando ? null : _tomar,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF16A34A),
                  foregroundColor: Colors.white,
                ),
                child: _enviando
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('TOMAR', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
    );
  }
}
