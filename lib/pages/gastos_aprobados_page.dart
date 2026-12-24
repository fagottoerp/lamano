import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/firestore_constants.dart';

const _apiGastosAprobados = 'http://93.127.135.73/lamano/api_gastos_aprobados.php';
const _green = Color(0xFF22C58B);

/// Gastos y anticipos aprobados de las sucursales del usuario (espejo de Profile/recibo_acuso.php).
class GastosAprobadosPage extends StatefulWidget {
  const GastosAprobadosPage({super.key});

  @override
  State<GastosAprobadosPage> createState() => _GastosAprobadosPageState();
}

class _GastosAprobadosPageState extends State<GastosAprobadosPage> {
  bool _loading = true;
  String? _error;
  bool _sinSucursales = false;
  List<Map<String, dynamic>> _gastos = [];

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final userId = prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
      if (userId.isEmpty) throw Exception('No se encontró tu usuario. Inicia sesión de nuevo.');

      final res = await http.get(Uri.parse('$_apiGastosAprobados?user_id=$userId')).timeout(const Duration(seconds: 15));
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (data['success'] != true) throw Exception(data['message'] ?? 'Error al cargar');

      if (!mounted) return;
      setState(() {
        _gastos = List<Map<String, dynamic>>.from(data['gastos'] ?? []);
        _sinSucursales = data['sin_sucursales'] == true;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Gastos aprobados')),
      body: RefreshIndicator(
        onRefresh: _cargar,
        child: _cuerpo(),
      ),
    );
  }

  Widget _cuerpo() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return ListView(children: [
        Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)),
      ]);
    }
    if (_sinSucursales) {
      return ListView(children: const [
        Padding(
          padding: EdgeInsets.all(24),
          child: Text('No tienes sucursales asignadas.', textAlign: TextAlign.center),
        ),
      ]);
    }
    if (_gastos.isEmpty) {
      return ListView(children: const [
        Padding(
          padding: EdgeInsets.all(24),
          child: Text('No hay gastos aprobados pendientes en tus sucursales.', textAlign: TextAlign.center),
        ),
      ]);
    }
    return ListView.builder(
      padding: const EdgeInsets.all(14),
      itemCount: _gastos.length,
      itemBuilder: (_, i) => _tarjeta(_gastos[i]),
    );
  }

  Widget _tarjeta(Map<String, dynamic> g) {
    final esAnticipo = g['tipo']?.toString() == 'anticipo';
    final motivo = g['motivo_nombre']?.toString() ?? g['motivo']?.toString() ?? '';
    final comentario = g['comentario_admin']?.toString() ?? '';
    final aprobador = g['admin_aprobador_nombre']?.toString() ?? '';
    final fecha = g['fecha_aprobacion']?.toString() ?? g['fecha_creacion']?.toString() ?? '';

    return Card(
      elevation: 0,
      color: const Color(0xFFF4F7F8),
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: _green.withValues(alpha: .14),
                  child: Icon(esAnticipo ? Icons.payments : Icons.receipt_long, color: _green),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(esAnticipo ? 'Anticipo' : 'Gasto', style: const TextStyle(fontWeight: FontWeight.w800)),
                      Text(g['sucursal_nombre']?.toString() ?? '', style: const TextStyle(color: Colors.black54)),
                    ],
                  ),
                ),
                Text(_pesos(g['monto']), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              ],
            ),
            const SizedBox(height: 8),
            if (motivo.isNotEmpty) Text('Motivo: $motivo'),
            if (g['usuario_nombre'] != null) Text('Usuario: ${g['usuario_nombre']}'),
            if (aprobador.isNotEmpty) Text('Aprobado por: $aprobador'),
            if (fecha.isNotEmpty) Text('Fecha: ${_fecha(fecha)}'),
            if (comentario.isNotEmpty) Text('Comentario: $comentario', style: const TextStyle(color: Colors.black54)),
          ],
        ),
      ),
    );
  }
}

String _pesos(Object? v) {
  final n = num.tryParse(v?.toString() ?? '') ?? 0;
  return NumberFormat.currency(locale: 'es_CL', symbol: '\$', decimalDigits: 0).format(n);
}

String _fecha(String raw) {
  final d = DateTime.tryParse(raw);
  if (d == null) return raw;
  return DateFormat('dd/MM/yyyy HH:mm').format(d);
}
