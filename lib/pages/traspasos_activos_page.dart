import 'dart:convert';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/firestore_constants.dart';
import 'group_chat_page.dart';
import 'traspaso_mapa_page.dart';

class TraspasosActivosPage extends StatefulWidget {
  const TraspasosActivosPage({super.key});

  @override
  State<TraspasosActivosPage> createState() => _TraspasosActivosPageState();
}

class _TraspasosActivosPageState extends State<TraspasosActivosPage> {
  List<Map<String, dynamic>> _traspasos = [];
  List<Map<String, dynamic>> _sucursales = [];
  bool _loading = true;
  bool _errorCarga = false;
  String _userId = '';
  bool _isAdmin = false;
  String _busqueda = '';
  String _filtro = 'pendientes'; // 'pendientes' | 'completadas'
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _loadUserId();
    // Refrescar cada 30 segundos
    _refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) => _fetchTraspasos());
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadUserId() async {
    final prefs = await SharedPreferences.getInstance();
    final id = prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
    final rol = prefs.getString(FirestoreConstants.rolId) ?? '';
    if (mounted) {
      setState(() {
        _userId = id;
        _isAdmin = rol == '1' || rol == '2';
      });
      if (id.isNotEmpty) _fetchTraspasos();
    }
  }

  Future<void> _fetchTraspasos() async {
    if (_userId.isEmpty) return;

    try {
      final url = Uri.parse(
          'http://93.127.135.73/lamano/api_traspasos_activos.php?user_id=$_userId${_isAdmin ? '&admin=1' : ''}');
      final resp = await http.get(url).timeout(const Duration(seconds: 15));
      final data = jsonDecode(resp.body) as Map<String, dynamic>;

      if (data['success'] == true) {
        final traspasos = List<Map<String, dynamic>>.from(data['traspasos'] ?? []);
        final sucursales = List<Map<String, dynamic>>.from(data['sucursales'] ?? []);
        if (mounted) {
          setState(() {
            _traspasos = traspasos;
            _sucursales = sucursales;
            _loading = false;
            _errorCarga = false;
          });
        }
      } else {
        if (mounted) setState(() {
          _loading = false;
          _errorCarga = true;
        });
      }
    } catch (e) {
      debugPrint('Error fetching traspasos: $e');
      if (mounted) setState(() {
        _loading = false;
        _errorCarga = true;
      });
    }
  }

  /// Formulario de gasto de misión: tipo, monto, comentario y comprobante.
  /// Envía a api_add_expense_traspaso.php (queda pendiente de aprobación admin).
  // Fila de personal del usuario actual dentro del traspaso (null si no participa).
  Map<String, dynamic>? _miPersonal(Map<String, dynamic> traspaso) {
    final lista = traspaso['personal'];
    if (lista is! List) return null;
    for (final p in lista) {
      if (p is Map && p['usuario_id'].toString() == _userId) {
        return Map<String, dynamic>.from(p);
      }
    }
    return null;
  }

  Future<void> _subirDatosCuenta(Map<String, dynamic> traspaso, Map<String, dynamic> personal) async {
    // Prellenar con los últimos datos bancarios registrados por esta persona (de cualquier traspaso)
    final previa = traspaso['cuenta_previa'] is Map ? Map<String, dynamic>.from(traspaso['cuenta_previa']) : <String, dynamic>{};
    final titularCtrl = TextEditingController(text: previa['titular']?.toString() ?? '');
    final rutCtrl = TextEditingController(text: previa['rut']?.toString() ?? '');
    final bancoCtrl = TextEditingController(text: previa['banco']?.toString() ?? '');
    final tipoCtrl = TextEditingController(text: previa['tipo_cuenta']?.toString() ?? '');
    final numeroCtrl = TextEditingController(text: previa['numero_cuenta']?.toString() ?? '');
    final emailCtrl = TextEditingController(text: previa['email']?.toString() ?? '');

    final guardar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Datos bancarios - Traspaso #${traspaso['id']}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: titularCtrl, decoration: const InputDecoration(labelText: 'Titular *')),
              TextField(controller: rutCtrl, decoration: const InputDecoration(labelText: 'RUT')),
              TextField(controller: bancoCtrl, decoration: const InputDecoration(labelText: 'Banco *')),
              TextField(controller: tipoCtrl, decoration: const InputDecoration(labelText: 'Tipo de cuenta (corriente, vista...)')),
              TextField(controller: numeroCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Número de cuenta *')),
              TextField(controller: emailCtrl, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Email')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );

    if (guardar != true) return;
    if (titularCtrl.text.trim().isEmpty || bancoCtrl.text.trim().isEmpty || numeroCtrl.text.trim().isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Titular, banco y número de cuenta son obligatorios')),
      );
      return;
    }

    final metodo = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Cómo quieres recibir tu aporte?'),
        content: const Text('Depósito a tu cuenta, o efectivo (irás a buscarlo a una sucursal).'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'efectivo'), child: const Text('Efectivo')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, 'deposito'), child: const Text('Depósito')),
        ],
      ),
    );
    if (metodo == null) return;

    String? branchId;
    if (metodo == 'efectivo') {
      final sucursales = _sucursales;
      if (sucursales.isEmpty) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No hay sucursales disponibles')),
        );
        return;
      }
      branchId = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('¿En qué sucursal buscarás el efectivo?'),
          children: sucursales.map((s) => SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, s['id'].toString()),
            child: Text(s['name']?.toString() ?? 'Sucursal'),
          )).toList(),
        ),
      );
      if (branchId == null) return;
    }

    try {
      final resp = await http.post(
        Uri.parse('http://93.127.135.73/lamano/api_traspaso_datos_cuenta.php'),
        body: {
          'user_id': _userId,
          'traspaso_id': traspaso['id'].toString(),
          'personal_id': personal['personal_id'].toString(),
          'titular': titularCtrl.text.trim(),
          'rut': rutCtrl.text.trim(),
          'banco': bancoCtrl.text.trim(),
          'tipo_cuenta': tipoCtrl.text.trim(),
          'numero_cuenta': numeroCtrl.text.trim(),
          'email': emailCtrl.text.trim(),
          'metodo_aporte': metodo,
          if (branchId != null) 'branch_id': branchId,
        },
      ).timeout(const Duration(seconds: 15));
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(data['message']?.toString() ?? 'Listo')));
      if (data['success'] == true) _fetchTraspasos();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sin conexión. Intenta de nuevo.')),
      );
    }
  }

  bool _esVerdadero(dynamic v) => v == true || v == 1 || v == '1';

  String _clp(dynamic v) {
    final n = v is num ? v.round() : (int.tryParse('$v') ?? 0);
    final s = n.abs().toString().replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]}.');
    return '${n < 0 ? '-' : ''}\$$s';
  }

  Future<void> _pedirPresupuesto(Map<String, dynamic> traspaso, Map<String, dynamic> personal) async {
    final montoCtrl = TextEditingController();
    final motivoCtrl = TextEditingController();
    String moneda = 'CLP';
    final guardar = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
        title: Text('Pedir más presupuesto - Traspaso #${traspaso['id']}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'El cajero o el operador revisará tu solicitud.',
                style: TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: moneda,
                decoration: const InputDecoration(labelText: 'Moneda'),
                items: const [
                  DropdownMenuItem(value: 'CLP', child: Text('CLP (\$)')),
                  DropdownMenuItem(value: 'BOB', child: Text('BOB (Bs)')),
                ],
                onChanged: (v) => setDlg(() => moneda = v ?? 'CLP'),
              ),
              TextField(
                controller: montoCtrl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: 'Monto que necesitas ($moneda) *'),
              ),
              TextField(
                controller: motivoCtrl,
                decoration: const InputDecoration(labelText: 'Motivo'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Enviar')),
        ],
      ),
      ),
    );
    if (guardar != true) return;
    final monto = double.tryParse(montoCtrl.text.replaceAll('.', '').replaceAll(',', '').trim()) ?? 0;
    if (monto <= 0) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Indica un monto válido'), backgroundColor: Colors.red),
      );
      return;
    }
    try {
      final resp = await http.post(
        Uri.parse('http://93.127.135.73/lamano/api_traspaso_solicitar_extra.php'),
        body: {
          'user_id': _userId,
          'traspaso_id': traspaso['id'].toString(),
          'personal_id': personal['personal_id'].toString(),
          'monto': monto.toStringAsFixed(0),
          'moneda': moneda,
          'motivo': motivoCtrl.text.trim(),
        },
      ).timeout(const Duration(seconds: 15));
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(data['message']?.toString() ?? 'Listo'),
        backgroundColor: data['success'] == true ? Colors.green : Colors.red,
      ));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sin conexión. Intenta de nuevo.')),
      );
    }
  }

  /// Toma o elige el comprobante de un gasto (cámara o galería).
  Future<void> _elegirComprobante(ImageSource origen, void Function(XFile) onElegida, BuildContext ctx) async {
    try {
      final f = await ImagePicker().pickImage(source: origen, imageQuality: 70);
      if (f != null) onElegida(f);
    } catch (_) {
      if (ctx.mounted) {
        ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
          content: Text('No se pudo abrir la cámara o la galería'),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  Future<void> _registrarGasto(Map<String, dynamic> traspaso) async {
    final traspasoId = traspaso['id'].toString();
    final montoCtrl = TextEditingController();
    final comentarioCtrl = TextEditingController();
    String tipo = 'bencina';
    String categoria = 'gasto';
    String moneda = 'CLP';
    XFile? foto;
    bool enviando = false;
    final enviado = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          return AlertDialog(
            title: const Text('Registrar gasto'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    value: categoria,
                    decoration: const InputDecoration(labelText: 'Categoría'),
                    items: const [
                      DropdownMenuItem(value: 'gasto', child: Text('Gasto')),
                      DropdownMenuItem(value: 'anticipo', child: Text('Anticipo')),
                    ],
                    onChanged: (v) => setDlg(() => categoria = v ?? 'gasto'),
                  ),
                  DropdownButtonFormField<String>(
                    value: tipo,
                    decoration: const InputDecoration(labelText: 'Tipo'),
                    items: const [
                      DropdownMenuItem(value: 'bencina', child: Text('Bencina')),
                      DropdownMenuItem(value: 'peaje', child: Text('Peaje')),
                      DropdownMenuItem(value: 'otros', child: Text('Otros')),
                    ],
                    onChanged: (v) => setDlg(() => tipo = v ?? 'bencina'),
                  ),
                  DropdownButtonFormField<String>(
                    value: moneda,
                    decoration: const InputDecoration(labelText: 'Moneda'),
                    items: const [
                      DropdownMenuItem(value: 'CLP', child: Text('CLP (\$)')),
                      DropdownMenuItem(value: 'BOB', child: Text('BOB (Bs)')),
                    ],
                    onChanged: (v) => setDlg(() => moneda = v ?? 'CLP'),
                  ),
                  TextField(
                    controller: montoCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: 'Monto ($moneda)'),
                  ),
                  TextField(
                    controller: comentarioCtrl,
                    decoration: const InputDecoration(labelText: 'Comentario (opcional)'),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    foto == null ? 'Comprobante: sin seleccionar' : 'Comprobante listo',
                    style: TextStyle(color: foto == null ? Colors.black54 : Colors.green, fontSize: 12),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.photo_camera, size: 16),
                          label: const Text('Cámara'),
                          onPressed: () => _elegirComprobante(ImageSource.camera, (f) => setDlg(() => foto = f), ctx),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.photo_library, size: 16),
                          label: const Text('Galería'),
                          onPressed: () => _elegirComprobante(ImageSource.gallery, (f) => setDlg(() => foto = f), ctx),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
              ElevatedButton(
                onPressed: () async {
                  final monto = double.tryParse(montoCtrl.text.trim()) ?? 0;
                  if (monto <= 0 || foto == null) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text('Ingresa un monto y el comprobante'),
                      backgroundColor: Colors.red,
                    ));
                    return;
                  }
                  if (enviando) return;
                  enviando = true;
                  try {
                    final req = http.MultipartRequest(
                      'POST',
                      Uri.parse('http://93.127.135.73/lamano/api_add_expense_traspaso.php'),
                    )
                      ..fields['traspaso_id'] = traspasoId
                      ..fields['usuario_id'] = _userId
                      ..fields['tipo'] = tipo
                      ..fields['categoria'] = categoria
                      ..fields['monto'] = monto.toStringAsFixed(0)
                      ..fields['moneda'] = moneda
                      ..fields['comentario'] = comentarioCtrl.text.trim();
                    req.files.add(await http.MultipartFile.fromPath('foto_boucher', foto!.path));
                    final resp = await req.send().timeout(const Duration(seconds: 60));
                    final body = jsonDecode(await resp.stream.bytesToString()) as Map<String, dynamic>;
                    if (body['success'] == true) {
                      if (ctx.mounted) Navigator.pop(ctx, true);
                    } else {
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: Text(body['error']?.toString() ?? 'Error al registrar'),
                          backgroundColor: Colors.red,
                        ));
                      }
                    }
                  } catch (e) {
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text('Sin conexión o error de servidor'),
                        backgroundColor: Colors.red,
                      ));
                    }
                  } finally {
                    enviando = false;
                  }
                },
                child: const Text('Enviar'),
              ),
            ],
          );
        },
      ),
    );

    // No se hace dispose aquí: el diálogo aún se está cerrando y usa estos controladores.
    if (enviado == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Gasto registrado, pendiente de aprobación'),
        backgroundColor: Colors.green,
      ));
    }
  }

  /// Historial de gastos de todos los integrantes de la misión.
  Future<void> _verGastosMision(Map<String, dynamic> traspaso) async {
    final traspasoId = traspaso['id'].toString();
    final ctx = context;
    showDialog(
      context: ctx,
      barrierDismissible: true,
      builder: (_) => const AlertDialog(
        content: SizedBox(height: 60, child: Center(child: CircularProgressIndicator())),
      ),
    );
    try {
      final url = Uri.parse(
          'http://93.127.135.73/lamano/api_traspaso_gastos_mision.php?traspaso_id=$traspasoId&user_id=$_userId');
      final resp = await http.get(url).timeout(const Duration(seconds: 15));
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      Navigator.of(ctx, rootNavigator: true).pop();
      if (data['success'] != true) {
        ScaffoldMessenger.of(ctx).showSnackBar(
          SnackBar(content: Text(data['message']?.toString() ?? 'No se pudo cargar')),
        );
        return;
      }
      final integrantes = (data['integrantes'] as List?) ?? const [];
      await showDialog(
        context: ctx,
        builder: (_) => AlertDialog(
          title: Text('Gastos · Traspaso #$traspasoId'),
          content: SizedBox(
            width: double.maxFinite,
            child: integrantes.isEmpty
                ? const Text('Esta misión no tiene integrantes.')
                : ListView(
                    shrinkWrap: true,
                    children: [
                      if (data['vista_admin'] == true)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.amber.withOpacity(0.15),
                            border: Border.all(color: Colors.amber.shade800),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            '⚠️ Vista solo para administradores. Incluye datos bancarios; no compartir.',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ...integrantes.map((i) {
                      final m = Map<String, dynamic>.from(i as Map);
                      final gastos = (m['gastos'] as List?) ?? const [];
                      final cuenta = m['cuenta'] is Map ? Map<String, dynamic>.from(m['cuenta']) : null;
                      return ExpansionTile(
                        initiallyExpanded: m['es_yo'] == true,
                        title: Text('${m['nombre']}${m['es_yo'] == true ? ' (tú)' : ''}'),
                        subtitle: Text('${m['rol']} · ${gastos.length} gasto(s)'),
                        children: [
                          if (data['vista_admin'] == true)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  cuenta == null
                                      ? 'Sin datos bancarios registrados'
                                      : 'Banco: ${cuenta['banco']} · ${cuenta['tipo_cuenta']} ${cuenta['numero_cuenta']}\n'
                                          'Titular: ${cuenta['titular']} · RUT: ${cuenta['rut']}'
                                          '${(cuenta['email']?.toString() ?? '').isNotEmpty ? '\nEmail: ${cuenta['email']}' : ''}',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          ...(gastos.isEmpty
                            ? [const Padding(padding: EdgeInsets.all(8), child: Text('Sin gastos subidos'))]
                            : gastos.map((g) {
                                final gas = Map<String, dynamic>.from(g as Map);
                                final estado = gas['estado']?.toString() ?? 'pendiente';
                                final color = estado == 'aprobado'
                                    ? Colors.green
                                    : estado == 'rechazado'
                                        ? Colors.red
                                        : Colors.orange;
                                final simbolo = gas['moneda'] == 'BOB' ? 'Bs' : '\$';
                                final nota = (gas['nota_admin']?.toString() ?? '').trim();
                                return ListTile(
                                  dense: true,
                                  title: Text('${gas['categoria'] == 'anticipo' ? 'Anticipo' : 'Gasto'} · ${gas['tipo']} · $simbolo ${gas['monto']}'),
                                  subtitle: Text(
                                    '${gas['fecha']}${nota.isNotEmpty ? '\n$nota' : ''}',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  trailing: Text(
                                    estado[0].toUpperCase() + estado.substring(1),
                                    style: TextStyle(color: color, fontWeight: FontWeight.w600),
                                  ),
                                );
                              }).toList()),
                        ],
                      );
                    }),
                    ],
                  ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar')),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        Navigator.of(ctx, rootNavigator: true).maybePop();
        ScaffoldMessenger.of(ctx).showSnackBar(
          const SnackBar(content: Text('Error de conexión al cargar los gastos')),
        );
      }
    }
  }

  Future<void> _terminarMision(Map<String, dynamic> traspaso) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Terminar misión?'),
        content: const Text(
            'Confirma que terminaste la misión. El traspaso se cerrará cuando todos los participantes confirmen. Después de confirmar ya no podrás registrar gastos nuevos.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Terminar misión')),
        ],
      ),
    );
    if (ok != true) return;

    try {
      final resp = await http.post(
        Uri.parse('http://93.127.135.73/lamano/api_traspaso_terminar_mision.php'),
        body: {
          'user_id': _userId,
          'traspaso_id': traspaso['id'].toString(),
        },
      ).timeout(const Duration(seconds: 15));
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(data['message']?.toString() ?? 'Listo')),
      );
      if (data['success'] == true) _fetchTraspasos();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Error de conexión al confirmar la misión')),
        );
      }
    }
  }

  Future<void> _openTraspasoGroup(Map<String, dynamic> traspaso) async {
    final traspasoId = traspaso['id'];
    final groupId = 'traspaso-$traspasoId';

    // Admin: se une al grupo para ver la conversación de la misión
    if (_isAdmin) {
      try {
        await http.post(
          Uri.parse('http://93.127.135.73/lamano/api_traspaso_grupo_admin.php'),
          body: {'user_id': _userId, 'traspaso_id': traspasoId.toString()},
        ).timeout(const Duration(seconds: 15));
      } catch (_) {}
    }

    // Verificar si el grupo existe en Firestore
    final groupDoc = await FirebaseFirestore.instance.collection('groups').doc(groupId).get();

    if (!groupDoc.exists) {
      // Crear grupo automáticamente
      if (mounted) {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (_) => const AlertDialog(
            content: Row(
              children: [
                CircularProgressIndicator(),
                SizedBox(width: 16),
                Text('Creando grupo...'),
              ],
            ),
          ),
        );
      }

      try {
        final createUrl = Uri.parse('http://93.127.135.73/lamano/api_traspaso_create_group_v2.php');
        final createResp = await http.post(
          createUrl,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'traspaso_id': traspasoId}),
        ).timeout(const Duration(seconds: 20));

        if (mounted) Navigator.pop(context); // Cerrar loading

        final createData = jsonDecode(createResp.body) as Map<String, dynamic>;
        if (createData['success'] != true) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(createData['message'] ?? 'Error al crear grupo'),
                backgroundColor: Colors.red,
              ),
            );
          }
          return;
        }
      } catch (e) {
        if (mounted) {
          Navigator.pop(context); // Cerrar loading
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
          );
        }
        return;
      }
    }

    // Abrir el grupo
    if (!mounted) return;

    final estadoEmoji = _getEstadoEmoji(traspaso['estado']);
    final groupName = '$estadoEmoji Traspaso #$traspasoId: ${traspaso['origen_nombre']} → ${traspaso['destino_nombre']}';

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GroupChatPage(
          arguments: GroupChatArguments(
            groupId: groupId,
            groupName: groupName,
          ),
        ),
      ),
    );
  }

  String _getEstadoEmoji(String? estado) {
    switch (estado) {
      case 'pendiente':
        return '⏳';
      case 'aceptado':
        return '✅';
      case 'en_transito':
        return '🚛';
      case 'recibido':
        return '📦';
      default:
        return '📋';
    }
  }

  Color _getEstadoColor(String? estado) {
    switch (estado) {
      case 'pendiente':
        return Colors.orange;
      case 'aceptado':
        return Colors.green;
      case 'en_transito':
        return Colors.blue;
      case 'recibido':
        return Colors.teal;
      default:
        return Colors.grey;
    }
  }

  String _getEstadoLabel(String? estado) {
    switch (estado) {
      case 'pendiente':
        return 'Pendiente';
      case 'aceptado':
        return 'Aceptado';
      case 'en_transito':
        return 'En Ruta';
      case 'recibido':
        return 'Completada';
      default:
        return estado ?? 'N/A';
    }
  }

  String _formatDate(String? dateStr) {
    if (dateStr == null || dateStr.isEmpty) return '-';
    try {
      final date = DateTime.parse(dateStr);
      return DateFormat('dd/MM/yyyy HH:mm').format(date);
    } catch (_) {
      return dateStr;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Traspaso'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _fetchTraspasos,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_isAdmin)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                    child: TextField(
                      decoration: const InputDecoration(
                        hintText: 'Buscar traspaso (ID, origen, destino, persona)',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) => setState(() => _busqueda = v.trim().toLowerCase()),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                  child: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'pendientes', label: Text('Pendientes'), icon: Icon(Icons.hourglass_top)),
                      ButtonSegment(value: 'completadas', label: Text('Completadas'), icon: Icon(Icons.check_circle_outline)),
                    ],
                    selected: {_filtro},
                    onSelectionChanged: (s) => setState(() => _filtro = s.first),
                  ),
                ),
                Expanded(child: _buildLista()),
              ],
            ),
    );
  }

  bool _coincideBusqueda(Map<String, dynamic> t) {
    if (_busqueda.isEmpty) return true;
    final personal = (t['personal'] is List ? t['personal'] as List : const [])
        .map((p) => p is Map ? (p['nombre'] ?? p['usuario_nombre'] ?? '').toString() : '')
        .join(' ');
    final texto = [
      t['id']?.toString() ?? '',
      t['origen_nombre']?.toString() ?? '',
      t['destino_nombre']?.toString() ?? '',
      t['tipo']?.toString() ?? '',
      personal,
    ].join(' ').toLowerCase();
    return texto.contains(_busqueda);
  }

  bool _esCompletada(Map<String, dynamic> t) {
    final v = t['completada'];
    return v == true || v == 1 || v == '1';
  }

  Widget _buildLista() {
    final visibles = _traspasos
        .where((t) => _esCompletada(t) == (_filtro == 'completadas'))
        .where(_coincideBusqueda)
        .toList();
    if (_traspasos.isEmpty && _errorCarga) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.cloud_off, size: 64, color: Colors.grey.shade400),
            const SizedBox(height: 16),
            Text(
              'No se pudo cargar los traspasos',
              style: TextStyle(fontSize: 16, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () {
                setState(() => _loading = true);
                _fetchTraspasos();
              },
              icon: const Icon(Icons.refresh),
              label: const Text('Reintentar'),
            ),
          ],
        ),
      );
    }
    if (_traspasos.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.inventory_2_outlined, size: 64, color: Colors.grey.shade400),
            const SizedBox(height: 16),
            Text(
              'No tienes traspasos activos',
              style: TextStyle(fontSize: 16, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 6),
            Text(
              'Aquí aparecen los traspasos donde estás asignado.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade500),
            ),
          ],
        ),
      );
    }
    if (visibles.isEmpty) {
      return Center(
        child: Text(_busqueda.isNotEmpty
            ? 'Sin resultados para la búsqueda'
            : _filtro == 'completadas'
                ? 'No tienes misiones completadas'
                : 'No tienes misiones pendientes'),
      );
    }
    return RefreshIndicator(
      onRefresh: _fetchTraspasos,
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: visibles.length,
        itemBuilder: (ctx, i) {
          final t = visibles[i];
                      final estado = t['estado'] as String?;
                      final estadoLabel = _getEstadoLabel(estado);
                      final estadoColor = _getEstadoColor(estado);
                      final estadoEmoji = _getEstadoEmoji(estado);
                      final traspasoId = t['id'];
                      final origenNombre = t['origen_nombre'] ?? '-';
                      final destinoNombre = t['destino_nombre'] ?? '-';
                      final totalProductos = t['total_productos'] ?? 0;
                      final totalPersonal = t['total_personal'] ?? 0;
                      final fechaViaje = t['fecha_viaje'] as String?;
                      final horaViaje = t['hora_viaje'] as String?;
                      final observaciones = t['observaciones'] as String?;
                      final mi = _miPersonal(t);
                      final cuentaOk = mi != null && _esVerdadero(mi['cuenta_registrada']);
                      final fin = t['mi_finanzas'] is Map ? Map<String, dynamic>.from(t['mi_finanzas']) : null;
                      final items = t['items'] is List ? t['items'] as List : const [];

                      return Card(
                        margin: const EdgeInsets.only(bottom: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        elevation: 2,
                        child: InkWell(
                          onTap: () => _openTraspasoGroup(t),
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Header: Estado + ID
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: estadoColor.withOpacity(0.15),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: estadoColor),
                                      ),
                                      child: Text(
                                        '$estadoEmoji $estadoLabel',
                                        style: TextStyle(
                                          color: estadoColor,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      'Traspaso #$traspasoId',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                        color: Color(0xFF203152),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),

                                // Ruta: Origen → Destino
                                Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'Origen',
                                            style: TextStyle(fontSize: 11, color: Colors.grey),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            origenNombre,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                              fontSize: 13,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                    const Padding(
                                      padding: EdgeInsets.symmetric(horizontal: 8),
                                      child: Icon(Icons.arrow_forward, size: 20, color: Colors.blue),
                                    ),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.end,
                                        children: [
                                          const Text(
                                            'Destino',
                                            style: TextStyle(fontSize: 11, color: Colors.grey),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            destinoNombre,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                              fontSize: 13,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.right,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),

                                // Información adicional
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    _infoChip(Icons.inventory_2, '$totalProductos producto(s)'),
                                    _infoChip(Icons.people, '$totalPersonal persona(s)'),
                                  ],
                                ),

                                if (items.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  const Text(
                                    'Productos',
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF203152)),
                                  ),
                                  const SizedBox(height: 4),
                                  ...items.whereType<Map>().map((it) => Padding(
                                        padding: const EdgeInsets.only(bottom: 2),
                                        child: Text(
                                          '• ${it['producto_nombre'] ?? 'Producto #${it['producto_id']}'}  ×${it['cantidad']}',
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                      )),
                                ],

                                if (fechaViaje != null && fechaViaje.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      const Icon(Icons.calendar_today, size: 14, color: Colors.grey),
                                      const SizedBox(width: 6),
                                      Text(
                                        '$fechaViaje ${horaViaje ?? ''}',
                                        style: const TextStyle(fontSize: 12, color: Colors.grey),
                                      ),
                                    ],
                                  ),
                                ],

                                if (observaciones != null && observaciones.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Text(
                                    observaciones,
                                    style: const TextStyle(fontSize: 12, color: Colors.black54),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],

                                const SizedBox(height: 12),

                                if (mi != null) ...[
                                  if (!cuentaOk) ...[
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: Colors.orange.shade50,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: Colors.orange),
                                      ),
                                      child: const Text(
                                        'Paso 1: sube tus datos bancarios. Hasta entonces no puedes registrar gastos ni pedir presupuesto.',
                                        style: TextStyle(fontSize: 12, color: Colors.deepOrange),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    SizedBox(
                                      width: double.infinity,
                                      child: OutlinedButton.icon(
                                        icon: const Icon(Icons.account_balance_outlined, size: 16),
                                        label: const Text('Subir mis datos bancarios'),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: Colors.orange,
                                          side: const BorderSide(color: Colors.orange),
                                          padding: const EdgeInsets.symmetric(vertical: 10),
                                        ),
                                        onPressed: () => _subirDatosCuenta(t, mi),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                  ],
                                  if (cuentaOk && fin != null && (double.tryParse('${fin['faltante']}') ?? 0) > 0) ...[
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: Colors.red.shade50,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: Colors.red.shade300),
                                      ),
                                      child: Text(
                                        'Paso 2: la misión no puede continuar sin el dinero.\n'
                                        'Presupuesto: ${_clp(fin['presupuesto'])} · Aportado: ${_clp(fin['aportado'])} · Falta: ${_clp(fin['faltante'])}\n'
                                        'Se desbloquea cuando el depósito esté recibido o el cajero confirme que fuiste a buscar el efectivo.',
                                        style: const TextStyle(fontSize: 12, color: Colors.red),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                  ],
                                  if (fin != null)
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: Colors.green.shade50,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: Colors.green.shade300),
                                      ),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Tu presupuesto: ${_clp(fin['presupuesto'])}',
                                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'Gastado: ${_clp(fin['gastado'])}  ·  Disponible: ${_clp(fin['disponible'])}',
                                            style: const TextStyle(fontSize: 12, color: Colors.black87),
                                          ),
                                          if ((double.tryParse('${fin['disponible']}') ?? 0) > 0) ...[
                                            const SizedBox(height: 6),
                                            Container(
                                              width: double.infinity,
                                              padding: const EdgeInsets.all(8),
                                              decoration: BoxDecoration(
                                                color: Colors.orange.shade50,
                                                borderRadius: BorderRadius.circular(6),
                                                border: Border.all(color: Colors.orange.shade300),
                                              ),
                                              child: Text(
                                                '⚠️ Si te sobra dinero al terminar la misión, ese sobrante se descontará de tu saldo.',
                                                style: TextStyle(fontSize: 12, color: Colors.orange.shade900, fontWeight: FontWeight.w600),
                                              ),
                                            ),
                                          ],

                                          ...((fin['gastos'] as List?) ?? const []).map((g) {
                                            final gas = Map<String, dynamic>.from(g as Map);
                                            final estado = gas['estado']?.toString() ?? 'pendiente';
                                            final color = estado == 'aprobado'
                                                ? Colors.green
                                                : estado == 'rechazado'
                                                    ? Colors.red
                                                    : Colors.orange;
                                            final texto = estado == 'aprobado'
                                                ? 'Aprobado'
                                                : estado == 'rechazado'
                                                    ? 'Rechazado'
                                                    : 'Pendiente';
                                            final simbolo = gas['moneda'] == 'BOB' ? 'Bs' : '\$';
                                            final nota = (gas['nota_admin']?.toString() ?? '').trim();
                                            return Padding(
                                              padding: const EdgeInsets.only(top: 4),
                                              child: Text(
                                                'Gasto ${gas['tipo']} $simbolo ${gas['monto']}: $texto${nota.isNotEmpty ? ' ($nota)' : ''}',
                                                style: TextStyle(fontSize: 12, color: color),
                                              ),
                                            );
                                          }),
                                          ...((fin['solicitudes_extra'] as List?) ?? const []).map((s) {
                                            final sol = Map<String, dynamic>.from(s as Map);
                                            final estado = sol['estado']?.toString() ?? 'pendiente';
                                            final color = estado == 'aprobada'
                                                ? Colors.green
                                                : estado == 'rechazada'
                                                    ? Colors.red
                                                    : Colors.orange;
                                            final texto = estado == 'aprobada'
                                                ? 'Aprobada'
                                                : estado == 'rechazada'
                                                    ? 'Rechazada'
                                                    : 'Pendiente';
                                            return Padding(
                                              padding: const EdgeInsets.only(top: 4),
                                              child: Text(
                                                'Pedido extra ${sol['moneda'] == 'BOB' ? 'Bs ${sol['monto']}' : _clp(sol['monto'])} ${sol['moneda'] ?? 'CLP'}: $texto',
                                                style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600),
                                              ),
                                            );
                                          }),
                                        ],
                                      ),
                                    ),
                                  const SizedBox(height: 12),
                                ],

                                // Botón para abrir grupo
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    icon: const Icon(Icons.chat_bubble_outline, size: 16),
                                    label: const Text('Abrir Grupo de Seguimiento'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.blue,
                                      side: const BorderSide(color: Colors.blue),
                                      padding: const EdgeInsets.symmetric(vertical: 10),
                                    ),
                                    onPressed: () => _openTraspasoGroup(t),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    icon: const Icon(Icons.map, size: 16),
                                    label: const Text('Ver ubicación'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.blue,
                                      side: const BorderSide(color: Colors.blue),
                                      padding: const EdgeInsets.symmetric(vertical: 10),
                                    ),
                                    onPressed: () => Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => TraspasoMapaPage(
                                          traspasoId: int.tryParse('${t['id']}') ?? 0,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    icon: const Icon(Icons.receipt_long, size: 16),
                                    label: const Text('Registrar gasto'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.green,
                                      side: const BorderSide(color: Colors.green),
                                      padding: const EdgeInsets.symmetric(vertical: 10),
                                    ),
                                    onPressed: (mi != null && !cuentaOk) ? null : () => _registrarGasto(t),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    icon: const Icon(Icons.groups, size: 16),
                                    label: const Text('Gastos de la misión'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.teal,
                                      side: const BorderSide(color: Colors.teal),
                                      padding: const EdgeInsets.symmetric(vertical: 10),
                                    ),
                                    onPressed: () => _verGastosMision(t),
                                  ),
                                ),
                                if (mi != null && estado == 'recibido') ...[
                                  const SizedBox(height: 8),
                                  Builder(builder: (_) {
                                    final cierre = t['cierre'] is Map ? Map<String, dynamic>.from(t['cierre']) : null;
                                    final total = (cierre?['total'] ?? 0) as int;
                                    final conf = (cierre?['confirmados'] ?? 0) as int;
                                    final faltan = total - conf;
                                    if (total == 0) return const SizedBox.shrink();
                                    return Text(
                                      faltan > 0
                                          ? '$conf/$total terminado · faltan $faltan por completar gastos y cerrar'
                                          : 'Todos terminaron la misión',
                                      style: TextStyle(fontSize: 12, color: faltan > 0 ? Colors.orange.shade800 : Colors.green.shade700, fontWeight: FontWeight.w600),
                                    );
                                  }),
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton.icon(
                                      icon: const Icon(Icons.flag_circle_outlined, size: 16),
                                      label: const Text('Terminar misión'),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.indigo,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(vertical: 10),
                                      ),
                                      onPressed: () => _terminarMision(t),
                                    ),
                                  ),
                                ],
                                if (mi != null) ...[
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      icon: const Icon(Icons.add_card, size: 16),
                                      label: const Text('Pedir más presupuesto'),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: Colors.purple,
                                        side: const BorderSide(color: Colors.purple),
                                        padding: const EdgeInsets.symmetric(vertical: 10),
                                      ),
                                      onPressed: cuentaOk ? () => _pedirPresupuesto(t, mi) : null,
                                    ),
                                  ),
                                ],
                                if (mi != null && cuentaOk) ...[
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      icon: const Icon(Icons.check_circle_outline, size: 16),
                                      label: const Text('Datos bancarios guardados (editar)'),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: Colors.orange,
                                        side: const BorderSide(color: Colors.orange),
                                        padding: const EdgeInsets.symmetric(vertical: 10),
                                      ),
                                      onPressed: () => _subirDatosCuenta(t, mi),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
    );
  }

  Widget _infoChip(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: Colors.grey.shade700),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
          ),
        ],
      ),
    );
  }
}
