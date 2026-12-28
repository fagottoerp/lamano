import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/firestore_constants.dart';
import 'mi_perfil_page.dart';
import 'motoboy_orders_page.dart';
import 'lista_ordenes_app_page.dart';
import 'traspasos_activos_page.dart';

const _panelApi = 'http://93.127.135.73/lamano/api_panel_usuario.php';
const _mermaDetalleApi = 'http://93.127.135.73/lamano/api_mermas_detalle.php';
const _panelGreen = Color(0xFF00A884);
const _seenMissionsKey = 'perfil_misiones_vistas';
const _notifiedMissionsKey = 'perfil_misiones_notificadas';

class PerfilDashboardPage extends StatefulWidget {
  const PerfilDashboardPage({super.key});

  @override
  State<PerfilDashboardPage> createState() => _PerfilDashboardPageState();
}

class _PerfilDashboardPageState extends State<PerfilDashboardPage> {
  String _userId = '';
  String _nickname = '';
  String _photoUrl = '';
  Map<String, dynamic> _data = {};
  bool _loading = true;
  String? _error;
  int _newMissions = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    _userId = prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
    _nickname = prefs.getString(FirestoreConstants.nickname) ?? '';
    _photoUrl = prefs.getString(FirestoreConstants.photoUrl) ?? '';
    await _load();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _load(silent: true));
  }

  Future<void> _load({bool silent = false}) async {
    if (_userId.isEmpty) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'No se encontró tu usuario. Inicia sesión nuevamente.';
        });
      }
      return;
    }
    if (!silent && mounted) setState(() => _loading = true);
    try {
      final response = await http
          .get(Uri.parse('$_panelApi?user_id=$_userId'))
          .timeout(const Duration(seconds: 20));
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (data['success'] != true) {
        throw Exception(data['message'] ?? 'No se pudo cargar el panel');
      }
      await _updateMissionBadge((data['misiones'] as List? ?? const []));
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (_data.isEmpty) _error = 'No se pudo cargar: $e';
      });
    }
  }

  Future<void> _updateMissionBadge(List<dynamic> missions) async {
    final current = missions
        .map((m) => (m as Map)['id'].toString())
        .where((id) => id.isNotEmpty)
        .toSet();
    final prefs = await SharedPreferences.getInstance();
    final seenRaw = prefs.getStringList(_seenMissionsKey);
    if (seenRaw == null) {
      await prefs.setStringList(_seenMissionsKey, current.toList());
      await prefs.setStringList(_notifiedMissionsKey, current.toList());
      return;
    }
    final seen = seenRaw.toSet();
    final notified = (prefs.getStringList(_notifiedMissionsKey) ?? seenRaw).toSet();
    final unseen = current.difference(seen);
    final notify = current.difference(notified);
    if (notify.isNotEmpty) {
      await _notifyMissions(notify.length);
      await prefs.setStringList(_notifiedMissionsKey, {...notified, ...notify}.toList());
    }
    if (mounted) setState(() => _newMissions = unseen.length);
  }

  Future<void> _notifyMissions(int count) async {
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('app_icon'),
      ),
    );
    final android = plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await android?.requestNotificationsPermission();
    await android?.createNotificationChannel(const AndroidNotificationChannel(
      'perfil_misiones_v1',
      'Misiones asignadas',
      importance: Importance.max,
    ));
    await plugin.show(
      id: 8100001,
      title: count == 1 ? 'Nueva misión asignada' : '$count nuevas misiones',
      body: 'Abre Mi Perfil → Misiones para revisar los traspasos.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'perfil_misiones_v1',
          'Misiones asignadas',
          importance: Importance.max,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(),
      ),
    );
  }

  Future<void> _openMissions() async {
    final missions = (_data['misiones'] as List? ?? const []);
    final ids = missions.map((m) => (m as Map)['id'].toString()).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_seenMissionsKey, ids);
    await prefs.setStringList(_notifiedMissionsKey, ids);
    if (mounted) setState(() => _newMissions = 0);
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const TraspasosActivosPage()),
    );
    _load(silent: true);
  }

  void _open(Widget page) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }

  List<Map<String, dynamic>> _list(String key) =>
      List<Map<String, dynamic>>.from(_data[key] as List? ?? const []);

  int _count(String key) {
    final counts = _data['conteos'] as Map? ?? {};
    return (counts[key] as num?)?.toInt() ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    final profile = _data['perfil'] as Map? ?? {};
    final name = (profile['name'] ?? profile['nombre'] ?? _nickname).toString();
    final role = (profile['rol'] ?? 'usuario').toString();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Mi Perfil'),
        actions: [
          IconButton(onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: _loading && _data.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _data.isEmpty
              ? _ErrorPanel(message: _error!, retry: _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(14),
                    children: [
                      _ProfileHeader(name: name, role: role, photoUrl: _photoUrl),
                      const SizedBox(height: 14),
                      const Text(
                        'Tu espacio de trabajo',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 10),
                      GridView.count(
                        crossAxisCount: 2,
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        childAspectRatio: 1.18,
                        mainAxisSpacing: 10,
                        crossAxisSpacing: 10,
                        children: [
                          _ModuleCard(
                            title: 'Misiones',
                            subtitle: '${_count('misiones')} asignadas',
                            icon: Icons.flag_rounded,
                            colors: const [Color(0xFF7C3AED), Color(0xFF4F46E5)],
                            badge: _newMissions,
                            onTap: _openMissions,
                          ),
                          _ModuleCard(
                            title: 'Entregas',
                            subtitle: '${_count('entregas')} activas',
                            icon: Icons.local_shipping_rounded,
                            colors: const [Color(0xFFF97316), Color(0xFFEA580C)],
                            onTap: () => _open(const _DeliveriesPage()),
                          ),
                          if (_count('bienes') > 0)
                            _ModuleCard(
                              title: 'Vehículos',
                              subtitle: '${_count('bienes')} asignados',
                              icon: Icons.directions_car_filled_rounded,
                              colors: const [Color(0xFF0284C7), Color(0xFF0369A1)],
                              onTap: () => _open(_AssetsPage(items: _list('bienes'), userId: _userId)),
                            ),
                          _ModuleCard(
                            title: 'Negocios',
                            subtitle: _count('negocios') == 0
                                ? 'No tienes sucursales asignadas'
                                : '${_count('negocios')} asignados',
                            icon: Icons.storefront_rounded,
                            colors: const [Color(0xFFDB2777), Color(0xFFBE185D)],
                            onTap: () => _open(_BusinessesPage(items: _list('negocios'))),
                          ),
                          _ModuleCard(
                            title: 'Inventario',
                            subtitle: '${_count('inventario')} productos',
                            icon: Icons.inventory_2_rounded,
                            colors: const [Color(0xFFD97706), Color(0xFFB45309)],
                            onTap: () => _open(_InventoryPage(items: _list('inventario'))),
                          ),
                          conContadorOrdenes(_ModuleCard(
                            title: 'Lista de Órdenes',
                            subtitle: 'Activas, libres y terminadas',
                            icon: Icons.receipt_long_rounded,
                            colors: const [Color(0xFF2563EB), Color(0xFF1D4ED8)],
                            onTap: () => _open(const ListaOrdenesAppPage()),
                          )),
                          _ModuleCard(
                            title: 'Finanzas',
                            subtitle: 'Movimientos y solicitudes',
                            icon: Icons.account_balance_wallet_rounded,
                            colors: const [Color(0xFF059669), Color(0xFF047857)],
                            onTap: () => _open(const MiPerfilPage()),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
    );
  }
}

class _ProfileHeader extends StatelessWidget {
  final String name;
  final String role;
  final String photoUrl;

  const _ProfileHeader({required this.name, required this.role, required this.photoUrl});

  @override
  Widget build(BuildContext context) {
    final safeName = name.trim().isEmpty ? 'Usuario' : name.trim();
    return Container(
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF062C43), Color(0xFF075985)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(color: Color(0x33075985), blurRadius: 16, offset: Offset(0, 7)),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(3),
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(colors: [Color(0xFFB517FF), Color(0xFF22D3EE)]),
            ),
            child: CircleAvatar(
              radius: 36,
              backgroundColor: const Color(0xFF10243A),
              backgroundImage: photoUrl.isNotEmpty ? NetworkImage(photoUrl) : null,
              child: photoUrl.isEmpty
                  ? Text(
                      safeName.substring(0, 1).toUpperCase(),
                      style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800),
                    )
                  : null,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  safeName,
                  style: const TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 3),
                Text(
                  role.toUpperCase(),
                  style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFF22C55E).withValues(alpha: .18),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    '● EN LÍNEA',
                    style: TextStyle(color: Color(0xFF4ADE80), fontSize: 11, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ModuleCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final List<Color> colors;
  final VoidCallback onTap;
  final int badge;

  const _ModuleCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.colors,
    required this.onTap,
    this.badge = 0,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(color: colors.last.withValues(alpha: .22), blurRadius: 10, offset: const Offset(0, 5)),
            ],
          ),
          child: Stack(
            children: [
              Positioned(
                right: -14,
                top: -12,
                child: Icon(icon, size: 92, color: Colors.white.withValues(alpha: .11)),
              ),
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(color: Colors.white.withValues(alpha: .18), borderRadius: BorderRadius.circular(12)),
                      child: Icon(icon, color: Colors.white, size: 27),
                    ),
                    const Spacer(),
                    Text(title, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: const TextStyle(color: Colors.white70, fontSize: 11)),
                  ],
                ),
              ),
              if (badge > 0)
                Positioned(
                  right: 9,
                  top: 9,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(color: const Color(0xFFFF3347), borderRadius: BorderRadius.circular(20)),
                    child: Text(
                      '+$badge',
                      style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DeliveriesPage extends StatelessWidget {
  const _DeliveriesPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mis Entregas')),
      body: const MotoboOrdersPage(),
    );
  }
}

class _AssetsPage extends StatelessWidget {
  final List<Map<String, dynamic>> items;
  final String userId;
  const _AssetsPage({required this.items, required this.userId});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Vehículos')),
      body: items.isEmpty
          ? const _EmptyModule(icon: Icons.directions_car_outlined, text: 'No tienes vehículos asignados')
          : ListView.separated(
              padding: const EdgeInsets.all(14),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (_, i) {
                final item = items[i];
                final photo = (item['foto'] ?? '').toString();
                final photoUrl = photo.startsWith('http') ? photo : 'http://93.127.135.73/lamano/$photo';
                return Card(
                  child: ListTile(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => _MermaDetailPage(
                          mermaId: item['id'].toString(),
                          userId: userId,
                          title: (item['product_name'] ?? 'Vehículo').toString(),
                        ),
                      ),
                    ),
                    contentPadding: const EdgeInsets.all(10),
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: photo.isEmpty
                          ? Container(
                              width: 58,
                              height: 58,
                              color: const Color(0xFFE0F2FE),
                              child: const Icon(Icons.directions_car_filled, color: Color(0xFF0284C7)),
                            )
                          : Image.network(photoUrl, width: 58, height: 58, fit: BoxFit.cover),
                    ),
                    title: Text((item['product_name'] ?? 'Bien').toString(), style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text('${item['categoria'] ?? 'Sin categoría'} · ${item['branch_name'] ?? 'Sin sucursal'}'),
                    trailing: _StatusPill((item['estado'] ?? 'nuevo').toString()),
                  ),
                );
              },
            ),
    );
  }
}

class _MermaDetailPage extends StatefulWidget {
  final String mermaId;
  final String userId;
  final String title;
  const _MermaDetailPage({required this.mermaId, required this.userId, required this.title});

  @override
  State<_MermaDetailPage> createState() => _MermaDetailPageState();
}

class _MermaDetailPageState extends State<_MermaDetailPage> {
  final _comment = TextEditingController();
  Map<String, dynamic>? _data;
  String? _error;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final response = await http
          .get(Uri.parse('$_mermaDetalleApi?user_id=${widget.userId}&merma_id=${widget.mermaId}'))
          .timeout(const Duration(seconds: 20));
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (data['success'] != true) throw Exception(data['message'] ?? 'No se pudo cargar');
      if (mounted) setState(() => _data = data);
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo cargar: $e');
    }
  }

  Future<void> _sendComment() async {
    final text = _comment.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final response = await http
          .post(
            Uri.parse(_mermaDetalleApi),
            body: {'user_id': widget.userId, 'merma_id': widget.mermaId, 'mensaje': text},
          )
          .timeout(const Duration(seconds: 20));
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (data['success'] != true) throw Exception(data['message'] ?? 'No se pudo enviar');
      _comment.clear();
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: _error != null
          ? _ErrorPanel(message: _error!, retry: ({bool silent = false}) => _load())
          : data == null
              ? const Center(child: CircularProgressIndicator())
              : Column(
                  children: [
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.all(14),
                        children: [
                          _detailSection('Datos', [
                            _detailRow('Precio', '\$${data['merma']['precio'] ?? 0}'),
                            _detailRow('Estado', (data['merma']['estado'] ?? '—').toString()),
                            _detailRow('Categoría', (data['merma']['categoria'] ?? 'Sin categoría').toString()),
                            _detailRow('Sucursal', (data['merma']['branch_name'] ?? 'Sin sucursal').toString()),
                            _detailRow('Asignado por', (data['merma']['asignado_por'] ?? '—').toString()),
                            _detailRow('Fecha', (data['merma']['created_at'] ?? '—').toString()),
                          ]),
                          _detailSection(
                            'Historial de traspasos',
                            [
                              for (final t in (data['traspasos'] as List))
                                _detailRow(
                                  '${t['created_at'] ?? ''}',
                                  '${t['de'] ?? '—'} → ${t['para'] ?? '—'}'
                                  '${t['sucursal'] != null ? ' (${t['sucursal']})' : ''} · ${t['estado']}'
                                  '${t['motivo'] != null && t['motivo'].toString().isNotEmpty ? '\nMotivo: ${t['motivo']}' : ''}',
                                ),
                            ],
                            emptyText: 'Sin traspasos registrados',
                          ),
                          _detailSection(
                            'Campos',
                            [
                              for (final c in (data['campos'] as List))
                                _detailRow('${c['nombre']}', '${c['valor']}\n${c['autor'] ?? ''} · ${c['created_at'] ?? ''}'),
                            ],
                            emptyText: 'Sin campos',
                          ),
                          _detailSection(
                            'Fotos',
                            [
                              if ((data['fotos'] as List).isNotEmpty)
                                SizedBox(
                                  height: 110,
                                  child: ListView(
                                    scrollDirection: Axis.horizontal,
                                    children: [
                                      for (final f in (data['fotos'] as List))
                                        Padding(
                                          padding: const EdgeInsets.only(right: 8),
                                          child: ClipRRect(
                                            borderRadius: BorderRadius.circular(10),
                                            child: Image.network(
                                              'http://93.127.135.73/lamano/${f['foto']}',
                                              width: 110,
                                              height: 110,
                                              fit: BoxFit.cover,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                            ],
                            emptyText: 'Sin fotos',
                          ),
                          _detailSection(
                            'Comentarios',
                            [
                              for (final c in (data['comentarios'] as List))
                                _detailRow(
                                  '${c['autor'] ?? 'Usuario'}${c['es_admin'] == 1 ? ' (admin)' : ''}',
                                  '${c['mensaje']}\n${c['created_at'] ?? ''}',
                                ),
                            ],
                            emptyText: 'Sin comentarios aún',
                          ),
                        ],
                      ),
                    ),
                    SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _comment,
                                minLines: 1,
                                maxLines: 4,
                                decoration: const InputDecoration(
                                  hintText: 'Escribe un comentario o reseña',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton.filled(
                              onPressed: _sending ? null : _sendComment,
                              icon: _sending
                                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                                  : const Icon(Icons.send),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _detailSection(String title, List<Widget> children, {String emptyText = ''}) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            if (children.isEmpty)
              Text(emptyText, style: const TextStyle(color: Colors.grey))
            else
              ...children,
          ],
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600)),
          Text(value, style: const TextStyle(fontSize: 14)),
        ],
      ),
    );
  }
}

class _BusinessesPage extends StatelessWidget {
  final List<Map<String, dynamic>> items;
  const _BusinessesPage({required this.items});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mis Negocios')),
      body: items.isEmpty
          ? const _EmptyModule(icon: Icons.storefront_outlined, text: 'No tienes sucursales asignadas')
          : ListView.separated(
              padding: const EdgeInsets.all(14),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 9),
              itemBuilder: (_, i) {
                final item = items[i];
                final isStore = item['tipo'] == 'bodega';
                return Card(
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: isStore ? const Color(0xFFFFF3CD) : const Color(0xFFFCE7F3),
                      child: Icon(isStore ? Icons.warehouse_rounded : Icons.storefront_rounded,
                          color: isStore ? const Color(0xFFD97706) : const Color(0xFFDB2777)),
                    ),
                    title: Text(item['name'].toString(), style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(isStore ? 'Bodega asignada' : 'Sucursal asignada'),
                  ),
                );
              },
            ),
    );
  }
}

class _InventoryPage extends StatelessWidget {
  final List<Map<String, dynamic>> items;
  const _InventoryPage({required this.items});

  @override
  Widget build(BuildContext context) {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final item in items) {
      grouped.putIfAbsent((item['ubicacion'] ?? 'Sin ubicación').toString(), () => []).add(item);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Mi Inventario')),
      body: items.isEmpty
          ? const _EmptyModule(icon: Icons.inventory_2_outlined, text: 'No tienes inventario asignado')
          : ListView(
              padding: const EdgeInsets.all(14),
              children: [
                for (final group in grouped.entries) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 10, 4, 7),
                    child: Text(group.key, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                  ),
                  for (final item in group.value)
                    Card(
                      child: ListTile(
                        leading: const CircleAvatar(
                          backgroundColor: Color(0xFFFFF3CD),
                          child: Icon(Icons.inventory_2_rounded, color: Color(0xFFD97706)),
                        ),
                        title: Text(item['producto'].toString(), style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text('Reservado: ${item['reservado'] ?? 0}'),
                        trailing: Text(
                          '${item['stock'] ?? 0}',
                          style: const TextStyle(fontSize: 18, color: _panelGreen, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                ],
              ],
            ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String value;
  const _StatusPill(this.value);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: const Color(0xFFE0F2FE), borderRadius: BorderRadius.circular(12)),
      child: Text(value, style: const TextStyle(color: Color(0xFF0369A1), fontSize: 11, fontWeight: FontWeight.w700)),
    );
  }
}

class _EmptyModule extends StatelessWidget {
  final IconData icon;
  final String text;
  const _EmptyModule({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 64, color: Colors.grey.shade400),
            const SizedBox(height: 14),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

class _ErrorPanel extends StatelessWidget {
  final String message;
  final Future<void> Function({bool silent}) retry;
  const _ErrorPanel({required this.message, required this.retry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 52, color: Colors.grey),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: retry, child: const Text('Reintentar')),
          ],
        ),
      ),
    );
  }
}
