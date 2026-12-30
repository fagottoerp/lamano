import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/firestore_constants.dart';
import 'temp_chats_page.dart' show abrirChatDeOrden;

const _ordenesAppApi = 'http://93.127.135.73/lamano/api_ordenes_app.php';
const _tomarOrdenApi = 'http://93.127.135.73/lamano/api_tomar_orden_libre.php';
const _liberarOrdenApi = 'http://93.127.135.73/lamano/api_liberar_orden_app.php';
const _asignarOrdenApi = 'http://93.127.135.73/lamano/api_asignar_orden_app.php';
const _detalleOrdenApi = 'http://93.127.135.73/lamano/api_detalle_orden_app.php';
const _gpsOrdenApi = 'http://93.127.135.73/lamano/api_gps_orden_app.php';

/// Órdenes nuevas recibidas por push desde la última vez que se abrió la lista.
final ValueNotifier<int> ordenesNuevasCount = ValueNotifier<int>(0);

/// Pone un +N rojo sobre [child] cuando hay órdenes nuevas sin ver.
Widget conContadorOrdenes(Widget child) {
  return ValueListenableBuilder<int>(
    valueListenable: ordenesNuevasCount,
    builder: (_, n, __) {
      if (n <= 0) return child;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          child,
          Positioned(
            top: 0,
            right: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(10)),
              child: Text(
                '+$n',
                style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// Lista de órdenes dentro de Mi perfil. Misma lógica que la web (lista_ordenes).
class ListaOrdenesAppPage extends StatefulWidget {
  const ListaOrdenesAppPage({super.key, this.initialTab = 'activas'});

  /// 'activas', 'libres' o 'terminadas'.
  final String initialTab;

  @override
  State<ListaOrdenesAppPage> createState() => _ListaOrdenesAppPageState();
}

class _ListaOrdenesAppPageState extends State<ListaOrdenesAppPage> with SingleTickerProviderStateMixin {
  static const _tabs = ['activas', 'libres', 'terminadas'];
  static const _tabLabels = ['Activas', 'Libres', 'Terminadas'];

  late final TabController _controller;
  String _userId = '';
  bool _loading = true;
  String? _error;
  bool _canTake = true;
  bool _canAssign = false;
  String _emptyMessage = '';
  int _estado = 0; // 0 = todas
  static const _estadosPorTab = {
    'activas': [(1, 'Nuevas'), (4, 'Asignadas'), (5, 'En camino')],
    'terminadas': [(3, 'Completadas'), (6, 'Entregadas')],
  };
  List<Map<String, dynamic>> _orders = [];
  final Set<int> _taking = {};

  @override
  void initState() {
    super.initState();
    ordenesNuevasCount.value = 0;
    _controller = TabController(
      length: _tabs.length,
      vsync: this,
      initialIndex: _tabs.indexOf(widget.initialTab).clamp(0, _tabs.length - 1),
    );
    _controller.addListener(() {
      if (!_controller.indexIsChanging) {
        setState(() => _estado = 0);
        _load();
      }
    });
    _init();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    _userId = prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
    await _load();
  }

  Future<void> _load() async {
    if (_userId.isEmpty) {
      setState(() {
        _loading = false;
        _error = 'No se encontró tu usuario. Cierra sesión y vuelve a entrar.';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tab = _tabs[_controller.index];
      final uri = Uri.parse('$_ordenesAppApi?user_id=$_userId&tab=$tab&estado=$_estado');
      final resp = await http.get(uri).timeout(const Duration(seconds: 20));
      final data = json.decode(resp.body) as Map<String, dynamic>;
      if (data['success'] != true) throw Exception(data['message'] ?? 'Error');
      if (!mounted) return;
      setState(() {
        _orders = (data['orders'] as List? ?? []).cast<Map<String, dynamic>>();
        _canTake = data['can_take'] == true;
        _canAssign = data['can_assign'] == true;
        _emptyMessage = (data['message'] ?? '').toString();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'No se pudieron cargar las órdenes. Intenta de nuevo.';
      });
    }
  }

  Future<void> _tomar(Map<String, dynamic> order) async {
    final id = order['id'] as int;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('¿Tomar la orden #$id?'),
        content: const Text('Se asignará a una de tus sucursales que tenga el stock completo.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Tomar')),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _taking.add(id));
    String msg;
    try {
      final resp = await http
          .post(Uri.parse(_tomarOrdenApi), body: {'user_id': _userId, 'order_id': '$id'})
          .timeout(const Duration(seconds: 20));
      final data = json.decode(resp.body) as Map<String, dynamic>;
      msg = (data['message'] ?? 'Listo').toString();
    } catch (_) {
      msg = 'Sin conexión. Intenta de nuevo.';
    }
    if (!mounted) return;
    setState(() => _taking.remove(id));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    _load();
  }

  Future<void> _liberar(Map<String, dynamic> order) async {
    final id = order['id'] as int;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('¿Dejar libre la orden #$id?'),
        content: const Text('Volverá a Libres y otro usuario podrá tomarla.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Dejar libre')),
        ],
      ),
    );
    if (ok != true) return;

    String msg;
    try {
      final resp = await http
          .post(Uri.parse(_liberarOrdenApi), body: {'user_id': _userId, 'order_id': '$id'})
          .timeout(const Duration(seconds: 20));
      final data = json.decode(resp.body) as Map<String, dynamic>;
      msg = (data['message'] ?? 'Listo').toString();
    } catch (_) {
      msg = 'Sin conexión. Intenta de nuevo.';
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    _load();
  }

  Future<void> _asignar(Map<String, dynamic> order) async {
    final id = order['id'] as int;
    final msg = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _AsignarSheet(userId: _userId, orderId: id),
    );
    if (msg == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    _load();
  }

  Widget _chip(String texto, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: .5)),
      ),
      child: Text(texto, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }

  Future<void> _verOrden(int id) async {
    final money = NumberFormat('#,##0', 'es_CL');
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => FutureBuilder<Map<String, dynamic>?>(
        future: _cargarDetalle(id),
        builder: (ctx, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const SizedBox(height: 200, child: Center(child: CircularProgressIndicator()));
          }
          final d = snap.data;
          if (d == null) {
            return const SizedBox(height: 200, child: Center(child: Text('No se pudo cargar la orden.')));
          }
          final cliente = (d['cliente'] as Map?) ?? {};
          final productos = (d['productos'] as List? ?? []).cast<Map<String, dynamic>>();
          String m(dynamic v) => '\$${money.format((v as num?) ?? 0)}';
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: .85,
            maxChildSize: .95,
            builder: (_, scroll) => ListView(
              controller: scroll,
              padding: const EdgeInsets.all(16),
              children: [
                Text('Orden #$id', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('Estado: ${d['estado'] ?? ''} · Pago: ${d['metodo_pago'] ?? ''}'),
                const Divider(height: 24),
                const Text('Cliente', style: TextStyle(fontWeight: FontWeight.w700)),
                Text(cliente['nombre']?.toString() ?? ''),
                if ((cliente['direccion'] ?? '').toString().isNotEmpty) Text(cliente['direccion'].toString()),
                Text('Teléfono: ${cliente['telefono'] ?? '🔒 Restringido'}'),
                if ((d['direccion'] ?? '').toString().isNotEmpty) Text('Dirección de entrega: ${d['direccion']}'),
                const Divider(height: 24),
                const Text('Productos', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                ...productos.map((p) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(children: [
                        Expanded(child: Text(p['nombre']?.toString() ?? '')),
                        Text('x${(p['cantidad'] as num?)?.toInt() ?? 0}  '),
                        Text(m(p['subtotal']), style: const TextStyle(fontWeight: FontWeight.w600)),
                      ]),
                    )),
                if ((d['ajuste'] as num? ?? 0) > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(children: [
                      const Expanded(child: Text('Ajuste de precio', style: TextStyle(fontStyle: FontStyle.italic))),
                      Text(m(d['ajuste'])),
                    ]),
                  ),
                const Divider(height: 24),
                Row(children: [const Expanded(child: Text('Productos')), Text(m(d['suma_productos']))]),
                Row(children: [const Expanded(child: Text('Envío')), Text(m(d['delivery']))]),
                Row(children: [const Expanded(child: Text('Cobro extra')), Text(m(d['extra']))]),
                Row(children: [
                  const Expanded(child: Text('Total', style: TextStyle(fontWeight: FontWeight.w800))),
                  Text(m(d['total']), style: const TextStyle(fontWeight: FontWeight.w800)),
                ]),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<Map<String, dynamic>?> _cargarDetalle(int id) async {
    try {
      final uri = Uri.parse('$_detalleOrdenApi?user_id=$_userId&order_id=$id');
      final resp = await http.get(uri).timeout(const Duration(seconds: 20));
      final data = json.decode(resp.body) as Map<String, dynamic>;
      if (data['success'] != true) return null;
      return (data['orden'] as Map).cast<String, dynamic>();
    } catch (_) {
      return null;
    }
  }

  String _fecha(int ts) {
    if (ts <= 0) return '';
    return DateFormat('dd/MM HH:mm').format(DateTime.fromMillisecondsSinceEpoch(ts * 1000));
  }

  Widget _card(Map<String, dynamic> o) {
    final id = o['id'] as int;
    final libre = o['libre'] == true;
    final puedeTomar = o['puede_tomar'] == true;
    final color = libre ? const Color(0xFFDC2626) : const Color(0xFF4F46E5);
    final total = (o['total'] as num?)?.toDouble() ?? 0;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: color.withValues(alpha: .35)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Orden #$id', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(20)),
                  child: Text(
                    (o['estado'] ?? '').toString(),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text('Cliente: ${o['cliente'] ?? ''}'),
            if ((o['direccion'] ?? '').toString().isNotEmpty)
              Text('${o['direccion']}', maxLines: 2, overflow: TextOverflow.ellipsis),
            if ((o['sucursal'] ?? '').toString().isNotEmpty) Text('Sucursal: ${o['sucursal']}'),
            if ((o['motoboy'] ?? '').toString().isNotEmpty) Text('Asignada a: ${o['motoboy']}'),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (o['cliente_nuevo'] == true)
                  _chip('⚠ Cliente nuevo', const Color(0xFFB45309))
                else
                  _chip('✅ Comprador reciente', const Color(0xFF15803D)),
                _chip(
                  '📦 ${(o['categoria_cliente'] ?? '').toString().isEmpty ? 'Sin categoría' : o['categoria_cliente']}'
                  ' · ${NumberFormat('#,##0', 'es_CL').format((o['unidades_cliente'] as num?) ?? 0)} unidades',
                  const Color(0xFF1E3A8A),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text('${o['productos'] ?? 0} productos · \$${NumberFormat('#,##0', 'es_CL').format(total)}',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                const Spacer(),
                Text(_fecha((o['creada_ts'] as num?)?.toInt() ?? 0),
                    style: const TextStyle(color: Colors.grey, fontSize: 12)),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _verOrden(id),
                    icon: const Icon(Icons.visibility_outlined),
                    label: const Text('Ver orden'),
                  ),
                ),
                if (puedeTomar) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _taking.contains(id) ? null : () => _tomar(o),
                      icon: _taking.contains(id)
                          ? const SizedBox(
                              width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.flash_on_rounded),
                      label: const Text('Tomar orden'),
                    ),
                  ),
                ],
                if (o['puede_liberar'] == true) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _liberar(o),
                      icon: const Icon(Icons.undo_rounded),
                      label: const Text('Dejar libre'),
                    ),
                  ),
                ],
                if (o['puede_ver_gps'] == true) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () => _verGps(o),
                      icon: const Icon(Icons.chat_rounded),
                      label: const Text('Chat Temporal'),
                    ),
                  ),
                ],
                if (_canAssign && const [1, 4, 5, 11].contains(o['estado_codigo'])) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () => _asignar(o),
                      icon: const Icon(Icons.person_add_alt_1_rounded),
                      label: Text(o['motoboy'] != null && o['motoboy'] != '—' ? 'Reasignar' : 'Asignar'),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  // Abre el chat de la orden con el motoboy; ahí está el mapa GPS. Solo lo llama quien tiene permiso.
  Future<void> _verGps(Map<String, dynamic> o) async {
    final orderId = o['id'] as int;
    try {
      final res = await http.get(Uri.parse('$_gpsOrdenApi?user_id=$_userId&order_id=$orderId'));
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (!mounted) return;
      final chat = data['chat'] as Map<String, dynamic>?;
      if (data['puede_ver'] != true || chat == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No hay chat temporal disponible para esta orden.')),
        );
        return;
      }
      await abrirChatDeOrden(context, chat);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sin conexión. Reintenta.')),
      );
    }
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: const Text('Reintentar')),
          ]),
        ),
      );
    }
    if (_controller.index == 1 && !_canTake) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _emptyMessage.isEmpty ? 'No tienes sucursales asignadas.' : _emptyMessage,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    if (_orders.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _emptyMessage.isEmpty ? 'No hay órdenes en esta lista.' : _emptyMessage,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.only(top: 8, bottom: 24),
        itemCount: _orders.length,
        itemBuilder: (_, i) => _card(_orders[i]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tab = _tabs[_controller.index];
    final estados = _estadosPorTab[tab] ?? const <(int, String)>[];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Lista de Órdenes'),
        bottom: TabBar(
          controller: _controller,
          tabs: _tabLabels.map((t) => Tab(text: t)).toList(),
        ),
      ),
      body: Column(
        children: [
          if (estados.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(
                children: [
                  for (final e in [(0, 'Todas'), ...estados])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(e.$2),
                        selected: _estado == e.$1,
                        onSelected: (_) {
                          setState(() => _estado = e.$1);
                          _load();
                        },
                      ),
                    ),
                ],
              ),
            ),
          Expanded(child: _body()),
        ],
      ),
    );
  }
}

/// Hoja para asignar o reasignar una orden. Cierra con el mensaje del servidor o null.
class _AsignarSheet extends StatefulWidget {
  final String userId;
  final int orderId;
  const _AsignarSheet({required this.userId, required this.orderId});

  @override
  State<_AsignarSheet> createState() => _AsignarSheetState();
}

class _AsignarSheetState extends State<_AsignarSheet> {
  bool _loading = true;
  bool _saving = false;
  String? _error;
  List<Map<String, dynamic>> _personas = [];
  bool _requiereDoble = false;
  int? _p1;
  int? _p2;
  DateTime _fecha = DateTime.now();
  TimeOfDay _desde = const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay _hasta = const TimeOfDay(hour: 18, minute: 0);

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    try {
      final uri = Uri.parse('$_asignarOrdenApi?user_id=${widget.userId}&order_id=${widget.orderId}');
      final resp = await http.get(uri).timeout(const Duration(seconds: 20));
      final data = json.decode(resp.body) as Map<String, dynamic>;
      if (data['success'] != true) throw Exception(data['message'] ?? 'Error');
      if (!mounted) return;
      setState(() {
        _personas = (data['personas'] as List? ?? []).cast<Map<String, dynamic>>();
        _requiereDoble = data['requiere_doble'] == true;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  String _fmtHora(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _guardar() async {
    if (_p1 == null) {
      setState(() => _error = 'Selecciona una persona.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    String msg;
    bool ok = false;
    try {
      final fecha = DateFormat('yyyy-MM-dd').format(_fecha);
      final resp = await http
          .post(Uri.parse(_asignarOrdenApi), body: {
            'user_id': widget.userId,
            'order_id': '${widget.orderId}',
            'assign_id': '$_p1',
            if (_requiereDoble && _p2 != null) 'assign_id_2': '$_p2',
            'order_date': fecha,
            'hour_min': _fmtHora(_desde),
            'hour_max': _fmtHora(_hasta),
          })
          .timeout(const Duration(seconds: 20));
      final data = json.decode(resp.body) as Map<String, dynamic>;
      ok = data['success'] == true;
      msg = (data['message'] ?? 'Listo').toString();
    } catch (_) {
      msg = 'Sin conexión. Intenta de nuevo.';
    }
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, msg);
    } else {
      setState(() {
        _saving = false;
        _error = msg;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottom),
      child: SingleChildScrollView(
        child: _loading
            ? const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Asignar orden #${widget.orderId}',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    initialValue: _p1,
                    decoration: InputDecoration(
                      labelText: _requiereDoble ? 'Persona 1' : 'Persona',
                      border: const OutlineInputBorder(),
                    ),
                    items: [
                      for (final p in _personas)
                        DropdownMenuItem<int>(
                          value: p['id'] as int,
                          child: Text('${p['name']} · ${p['rol']}', overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) => setState(() => _p1 = v),
                  ),
                  if (_requiereDoble) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int>(
                      initialValue: _p2,
                      decoration: const InputDecoration(labelText: 'Persona 2', border: OutlineInputBorder()),
                      items: [
                        for (final p in _personas)
                          if (p['id'] != _p1)
                            DropdownMenuItem<int>(
                              value: p['id'] as int,
                              child: Text('${p['name']} · ${p['rol']}', overflow: TextOverflow.ellipsis),
                            ),
                      ],
                      onChanged: (v) => setState(() => _p2 = v),
                    ),
                  ],
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.calendar_today_outlined),
                    label: Text('Fecha: ${DateFormat('dd/MM/yyyy').format(_fecha)}'),
                    onPressed: () async {
                      final d = await showDatePicker(
                        context: context,
                        initialDate: _fecha,
                        firstDate: DateTime.now().subtract(const Duration(days: 1)),
                        lastDate: DateTime.now().add(const Duration(days: 60)),
                      );
                      if (d != null) setState(() => _fecha = d);
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () async {
                            final t = await showTimePicker(context: context, initialTime: _desde);
                            if (t != null) setState(() => _desde = t);
                          },
                          child: Text('Desde ${_fmtHora(_desde)}'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () async {
                            final t = await showTimePicker(context: context, initialTime: _hasta);
                            if (t != null) setState(() => _hasta = t);
                          },
                          child: Text('Hasta ${_fmtHora(_hasta)}'),
                        ),
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(_error!, style: const TextStyle(color: Colors.red)),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _saving || _personas.isEmpty ? null : _guardar,
                    icon: _saving
                        ? const SizedBox(
                            width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.check_rounded),
                    label: const Text('Asignar'),
                  ),
                  if (_personas.isEmpty && _error == null)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('No hay personas asignables.', textAlign: TextAlign.center),
                    ),
                ],
              ),
      ),
    );
  }
}
