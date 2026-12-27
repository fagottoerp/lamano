import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_chat_demo/services/gps_ws_service.dart';

/// Lista en tiempo real de los usuarios que están compartiendo ubicación
/// desde la APK. Solo la abre el admin.
class ActividadUsuariosPage extends StatefulWidget {
  const ActividadUsuariosPage({super.key});

  @override
  State<ActividadUsuariosPage> createState() => _ActividadUsuariosPageState();
}

class _ActividadUsuariosPageState extends State<ActividadUsuariosPage> {
  // Refresca el contador "hace X s / X min" cada segundo.
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String _hace(int ts) {
    final seg = ((DateTime.now().millisecondsSinceEpoch - ts) / 1000).floor();
    if (seg < 0) return 'hace 0 s';
    if (seg < 60) return 'hace $seg s';
    final min = seg ~/ 60;
    final s = seg % 60;
    if (min < 60) return 'hace $min min $s s';
    final h = min ~/ 60;
    return 'hace $h h ${min % 60} min';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Actividad en tiempo real'),
        centerTitle: true,
      ),
      body: ValueListenableBuilder<Map<int, Map<String, dynamic>>>(
        valueListenable: GpsWsService.instance.positions,
        builder: (context, posiciones, _) {
          final lista = posiciones.values.toList()
            ..sort((a, b) => ((b['ts'] as num?) ?? 0).compareTo((a['ts'] as num?) ?? 0));

          if (lista.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Nadie está compartiendo ubicación en este momento.\n'
                  'Cuando un usuario active "Compartir", aparecerá aquí.',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }

          return ListView.separated(
            itemCount: lista.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (_, i) {
              final p = lista[i];
              final ts = (p['ts'] as num?)?.toInt() ?? 0;
              final segundos = (DateTime.now().millisecondsSinceEpoch - ts) ~/ 1000;
              final activo = segundos < 60;
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: activo ? const Color(0xFF22C58B) : Colors.orange,
                  child: const Icon(Icons.person, color: Colors.white),
                ),
                title: Text((p['name'] ?? 'Usuario').toString()),
                subtitle: Text(
                  '${activo ? 'Activo' : 'Inactivo'} · ${_hace(ts)}',
                ),
                trailing: Text(
                  'ID ${p['user_id'] ?? '-'}',
                  style: const TextStyle(color: Colors.black54, fontSize: 12),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
