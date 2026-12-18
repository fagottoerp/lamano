import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import '../constants/color_constants.dart';

/// Ruta de reparto: el motoboy elige órdenes asignadas y el sistema las ordena por cercanía.
/// Mientras la ruta esté en camino, las demás órdenes quedan bloqueadas (solo preview).
class RutaMotoboyPage extends StatefulWidget {
  final String userId;
  const RutaMotoboyPage({super.key, required this.userId});

  @override
  State<RutaMotoboyPage> createState() => _RutaMotoboyPageState();
}

class _RutaMotoboyPageState extends State<RutaMotoboyPage> {
  static const _base = 'http://93.127.135.73/lamano/api_motoboy_ruta.php';

  bool _cargando = true;
  bool _enviando = false;
  String? _error;
  Map<String, dynamic>? _ruta;
  List<Map<String, dynamic>> _sueltas = [];
  final Set<int> _seleccion = {};

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      final res = await http.get(Uri.parse('$_base?user_id=${widget.userId}')).timeout(const Duration(seconds: 15));
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (data['success'] != true) throw Exception(data['message'] ?? 'Error');
      if (!mounted) return;
      setState(() {
        _ruta = data['ruta'] as Map<String, dynamic>?;
        _sueltas = (data['ordenes_sueltas'] as List? ?? []).cast<Map<String, dynamic>>();
        _seleccion.removeWhere((id) => !_sueltas.any((o) => o['order_id'] == id));
        _cargando = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo cargar la ruta';
        _cargando = false;
      });
    }
  }

  Future<void> _accion(Map<String, String> campos, {String? okMsg}) async {
    setState(() => _enviando = true);
    try {
      final res = await http.post(Uri.parse(_base), body: {'user_id': widget.userId, ...campos}).timeout(const Duration(seconds: 60));
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (!mounted) return;
      if (data['success'] != true) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(data['message']?.toString() ?? 'Error')));
      } else if (okMsg != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(okMsg)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Sin conexión, intenta de nuevo')));
      }
    } finally {
      if (mounted) setState(() => _enviando = false);
      _cargar();
    }
  }

  Future<void> _armarRuta() async {
    final campos = <String, String>{
      'accion': 'crear',
      'order_ids': _seleccion.join(','),
    };
    try {
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high)
          .timeout(const Duration(seconds: 8));
      campos['origin_lat'] = '${pos.latitude}';
      campos['origin_lng'] = '${pos.longitude}';
    } catch (_) {
      // Sin GPS: la ruta se arma igual, pero sin punto de partida para ordenar.
    }
    await _accion(campos, okMsg: 'Ruta armada: ${_seleccion.length} órdenes ordenadas por cercanía');
    if (mounted) setState(() => _seleccion.clear());
  }

  void _preview(Map<String, dynamic> o) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Orden #${o['order_id']}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if ((o['client_name'] ?? '').toString().isNotEmpty) Text('Cliente: ${o['client_name']}'),
            if ((o['address'] ?? '').toString().isNotEmpty) Text('Dirección: ${o['address']}'),
            Text('Monto: \$${o['total']}'),
            const SizedBox(height: 12),
            const Text(
              'Vista previa. Termina tu ruta en camino para atender esta orden.',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final estado = _ruta?['estado'] as String?;
    final paradas = (_ruta?['paradas'] as List? ?? []).cast<Map<String, dynamic>>();
    final enCamino = estado == 'en_camino';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Mi ruta'),
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _cargar)],
      ),
      body: _cargando
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      const SizedBox(height: 8),
                      ElevatedButton(onPressed: _cargar, child: const Text('Reintentar')),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _cargar,
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      if (_ruta != null) ...[
                        Card(
                          color: enCamino ? Colors.green.shade50 : Colors.blue.shade50,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  enCamino ? 'Ruta en camino' : 'Ruta armada (sin iniciar)',
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                                ),
                                const SizedBox(height: 4),
                                Text(enCamino
                                    ? 'Las órdenes nuevas quedan bloqueadas hasta terminar esta ruta.'
                                    : 'Cuando inicies la ruta se bloquean las demás órdenes.'),
                                const SizedBox(height: 8),
                                ...paradas.map((p) => ListTile(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      leading: CircleAvatar(
                                        radius: 14,
                                        child: Text('${p['parada']}', style: const TextStyle(fontSize: 12)),
                                      ),
                                      title: Text('Orden #${p['order_id']} · ${p['client_name']}'),
                                      subtitle: Text(p['address'].toString()),
                                      trailing: p['terminada'] == true
                                          ? const Icon(Icons.check_circle, color: Colors.green)
                                          : null,
                                    )),
                                const SizedBox(height: 8),
                                if (!enCamino)
                                  Row(
                                    children: [
                                      Expanded(
                                        child: ElevatedButton.icon(
                                          icon: const Icon(Icons.play_arrow),
                                          label: const Text('Iniciar ruta'),
                                          onPressed: _enviando
                                              ? null
                                              : () => _accion({'accion': 'iniciar', 'ruta_id': '${_ruta!['id']}'}, okMsg: 'Ruta iniciada'),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      TextButton(
                                        onPressed: _enviando
                                            ? null
                                            : () => _accion({'accion': 'cancelar', 'ruta_id': '${_ruta!['id']}'}, okMsg: 'Ruta cancelada'),
                                        child: const Text('Cancelar'),
                                      ),
                                    ],
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (_sueltas.isNotEmpty) ...[
                        Text(
                          _ruta == null ? 'Selecciona las órdenes para tu ruta' : 'Otras órdenes asignadas',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                      ],
                      ..._sueltas.map((o) {
                        final bloqueada = o['bloqueada'] == true;
                        final id = o['order_id'] as int;
                        return Card(
                          child: ListTile(
                            leading: _ruta == null
                                ? Checkbox(
                                    value: _seleccion.contains(id),
                                    onChanged: (v) => setState(() {
                                      if (v == true) {
                                        _seleccion.add(id);
                                      } else {
                                        _seleccion.remove(id);
                                      }
                                    }),
                                  )
                                : Icon(bloqueada ? Icons.lock : Icons.inbox, color: bloqueada ? Colors.orange : null),
                            title: Text('Orden #$id · ${o['client_name']}'),
                            subtitle: Text(
                              bloqueada ? 'Bloqueada hasta terminar la ruta · ${o['address']}' : '${o['address']}',
                            ),
                            trailing: Text('\$${o['total']}'),
                            onTap: () => _preview(o),
                          ),
                        );
                      }),
                      if (_ruta == null && _sueltas.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: Text('No tienes órdenes asignadas.')),
                        ),
                    ],
                  ),
                ),
      bottomNavigationBar: (_ruta == null && _sueltas.isNotEmpty)
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: ColorConstants.primaryColor,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: (_enviando || _seleccion.isEmpty) ? null : _armarRuta,
                  child: Text(_enviando ? 'Armando...' : 'Armar ruta (${_seleccion.length})'),
                ),
              ),
            )
          : null,
    );
  }
}
