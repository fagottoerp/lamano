import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../constants/firestore_constants.dart';

/// Mapa en vivo de los integrantes de una misión (traspaso).
/// El relay sólo entrega posiciones si el usuario es admin o participante.
class TraspasoMapaPage extends StatefulWidget {
  final int traspasoId;
  const TraspasoMapaPage({super.key, required this.traspasoId});

  @override
  State<TraspasoMapaPage> createState() => _TraspasoMapaPageState();
}

class _TraspasoMapaPageState extends State<TraspasoMapaPage> {
  static const _url = 'ws://93.127.135.73/gps-ws';

  final Map<int, _Pos> _posiciones = {};
  final MapController _mapController = MapController();
  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  bool _conectado = false;

  @override
  void initState() {
    super.initState();
    _conectar();
  }

  Future<void> _conectar() async {
    final prefs = await SharedPreferences.getInstance();
    final userId = int.tryParse(prefs.getString(FirestoreConstants.lamanoUserId) ?? '') ?? 0;
    final fbUid = prefs.getString(FirestoreConstants.lamanoFirebaseUid) ?? '';
    if (userId == 0 || !mounted) return;

    final ch = WebSocketChannel.connect(Uri.parse(_url));
    _channel = ch;
    _sub = ch.stream.listen(
      _onMessage,
      onDone: () => mounted ? setState(() => _conectado = false) : null,
      onError: (_) => mounted ? setState(() => _conectado = false) : null,
    );
    ch.sink.add(jsonEncode({'type': 'hello', 'user_id': userId, 'fb_uid': fbUid}));
    ch.sink.add(jsonEncode({'type': 'watch', 'traspaso_id': widget.traspasoId}));
    if (mounted) setState(() => _conectado = true);
  }

  void _onMessage(dynamic raw) {
    if (!mounted) return;
    final Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (msg['traspaso_id'] != null && int.tryParse('${msg['traspaso_id']}') != widget.traspasoId) return;
    final uid = int.tryParse('${msg['user_id']}');
    if (uid == null) return;

    if (msg['type'] == 'pos') {
      final lat = (msg['lat'] as num?)?.toDouble();
      final lng = (msg['lng'] as num?)?.toDouble();
      if (lat == null || lng == null) return;
      setState(() {
        _posiciones[uid] = _Pos(name: '${msg['name'] ?? ''}', point: LatLng(lat, lng));
      });
    } else if (msg['type'] == 'stop') {
      setState(() => _posiciones.remove(uid));
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _channel?.sink.close();
    _mapController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final puntos = _posiciones.values.map((p) => p.point).toList();
    final centro = puntos.isNotEmpty ? puntos.first : const LatLng(-33.45, -70.65);

    return Scaffold(
      appBar: AppBar(
        title: Text('Ubicación misión #${widget.traspasoId}'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Icon(Icons.circle, size: 12, color: _conectado ? Colors.green : Colors.grey),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: FlutterMap(
              mapController: _mapController,
              options: MapOptions(initialCenter: centro, initialZoom: 13),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'cl.lamano.app',
                ),
                MarkerLayer(
                  markers: _posiciones.entries
                      .map((e) => Marker(
                            point: e.value.point,
                            width: 110,
                            height: 60,
                            child: Column(
                              children: [
                                const Icon(Icons.location_on, color: Colors.red, size: 30),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 4),
                                  color: Colors.white70,
                                  child: Text(
                                    e.value.name.isEmpty ? 'Usuario ${e.key}' : e.value.name,
                                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ))
                      .toList(),
                ),
              ],
            ),
          ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            child: Text(
              _posiciones.isEmpty
                  ? 'Sin integrantes conectados con ubicación activa.'
                  : '${_posiciones.length} integrante(s) con ubicación en vivo.',
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}

class _Pos {
  final String name;
  final LatLng point;
  _Pos({required this.name, required this.point});
}
