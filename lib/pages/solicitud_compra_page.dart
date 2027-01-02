import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/firestore_constants.dart';

const _apiSolicitud = 'http://93.127.135.73/lamano/api_solicitud_compra.php';
const _verde = Color(0xFF1FA45B);

class SolicitudCompraPage extends StatefulWidget {
  const SolicitudCompraPage({super.key});

  @override
  State<SolicitudCompraPage> createState() => _SolicitudCompraPageState();
}

class _SolicitudCompraPageState extends State<SolicitudCompraPage> {
  String _userId = '';
  bool _cargando = true;
  bool _enviando = false;
  String? _errorCarga;
  int _tab = 0; // 0 = nueva solicitud, 1 = mis solicitudes
  String _tipo = 'articulo'; // 'articulo' | 'vehiculo'

  Map<String, dynamic> _catalogo = {};
  List<dynamic> _misVehiculos = [];
  List<dynamic> _misArticulos = [];
  final List<XFile> _fotos = [];

  // Artículo
  final _titulo = TextEditingController();
  final _precio = TextEditingController();
  final _descripcion = TextEditingController();
  final _ubicacion = TextEditingController();
  final _etiquetas = TextEditingController();
  final _sku = TextEditingController();
  String? _categoria;
  String? _estadoArt;
  String? _disponibilidad;

  // Vehículo
  final _vUbicacion = TextEditingController();
  final _vPrecio = TextEditingController();
  final _vDescripcion = TextEditingController();
  final _anio = TextEditingController();
  final _marca = TextEditingController();
  final _modelo = TextEditingController();
  final _millaje = TextEditingController();
  final _colorExt = TextEditingController();
  final _colorInt = TextEditingController();
  String? _tipoVeh;
  String? _carroceria;
  String? _estadoVeh;
  String? _combustible;
  String? _transmision;
  bool _tituloLimpio = false;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  @override
  void dispose() {
    for (final c in [
      _titulo, _precio, _descripcion, _ubicacion, _etiquetas, _sku,
      _vUbicacion, _vPrecio, _vDescripcion, _anio, _marca, _modelo, _millaje, _colorExt, _colorInt,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> _lista(dynamic v) => (v as List? ?? []).map((e) => e.toString()).toList();

  Map<String, dynamic> get _art => (_catalogo['articulos'] as Map<String, dynamic>?) ?? {};
  Map<String, dynamic> get _veh => (_catalogo['vehiculos'] as Map<String, dynamic>?) ?? {};

  List<String> get _subcategorias {
    final cats = (_art['categorias'] as Map<String, dynamic>?) ?? {};
    return [for (final v in cats.values) ..._lista(v)];
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _errorCarga = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      _userId = prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
      if (_userId.isEmpty) throw 'No se encontró tu usuario.';
      final respuestas = await Future.wait([
        http.get(Uri.parse('$_apiSolicitud?user_id=$_userId&action=catalogo')),
        http.get(Uri.parse('$_apiSolicitud?user_id=$_userId&action=mis')),
      ]);
      final cat = jsonDecode(respuestas[0].body) as Map<String, dynamic>;
      final mis = jsonDecode(respuestas[1].body) as Map<String, dynamic>;
      if (cat['success'] != true || mis['success'] != true) {
        throw (cat['message'] ?? mis['message'] ?? 'No se pudo cargar.').toString();
      }
      _catalogo = cat;
      _misVehiculos = (mis['vehiculos'] as List?) ?? [];
      _misArticulos = (mis['articulos'] as List?) ?? [];
    } catch (e) {
      _errorCarga = e.toString();
    }
    if (mounted) setState(() => _cargando = false);
  }

  void _mensaje(String texto) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texto)));
  }

  Future<void> _elegirFotos() async {
    final max = _tipo == 'articulo' ? 10 : 20;
    final elegidas = await ImagePicker().pickMultiImage(imageQuality: 85);
    if (elegidas.isEmpty) return;
    setState(() {
      _fotos.addAll(elegidas);
      if (_fotos.length > max) _fotos.removeRange(max, _fotos.length);
    });
  }

  void _limpiarFormulario() {
    for (final c in [
      _titulo, _precio, _descripcion, _ubicacion, _etiquetas, _sku,
      _vUbicacion, _vPrecio, _vDescripcion, _anio, _marca, _modelo, _millaje, _colorExt, _colorInt,
    ]) {
      c.clear();
    }
    _categoria = _estadoArt = _disponibilidad = null;
    _tipoVeh = _carroceria = _estadoVeh = _combustible = _transmision = null;
    _tituloLimpio = false;
    _fotos.clear();
  }

  Map<String, String> _camposArticulo() => {
        'titulo': _titulo.text.trim(),
        'precio': _precio.text.trim(),
        'descripcion': _descripcion.text.trim(),
        'categoria': _categoria ?? '',
        'estado_articulo': _estadoArt ?? '',
        'ubicacion': _ubicacion.text.trim(),
        'disponibilidad': _disponibilidad ?? '',
        'etiquetas': _etiquetas.text.trim(),
        'sku': _sku.text.trim(),
      };

  Map<String, String> _camposVehiculo() {
    final auto = _tipoVeh == 'Auto/camioneta';
    return {
      'tipo_vehiculo': _tipoVeh ?? '',
      'ubicacion': _vUbicacion.text.trim(),
      'precio': _vPrecio.text.trim(),
      'descripcion': _vDescripcion.text.trim(),
      'anio': _anio.text.trim(),
      'marca': _marca.text.trim(),
      'modelo': _modelo.text.trim(),
      'millaje': _millaje.text.trim(),
      'color_exterior': _colorExt.text.trim(),
      'combustible': _combustible ?? '',
      'transmision': _transmision ?? '',
      if (auto) ...{
        'carroceria': _carroceria ?? '',
        'color_interior': _colorInt.text.trim(),
        'estado_vehiculo': _estadoVeh ?? '',
        if (_tituloLimpio) 'titulo_limpio': '1',
      },
    };
  }

  Future<void> _enviar() async {
    if (_fotos.isEmpty) {
      _mensaje('Agrega al menos una foto.');
      return;
    }
    final esArt = _tipo == 'articulo';
    setState(() => _enviando = true);
    try {
      final req = http.MultipartRequest('POST', Uri.parse(_apiSolicitud))
        ..fields.addAll({
          'user_id': _userId,
          'action': esArt ? 'crear_articulo' : 'crear_vehiculo',
          ...(esArt ? _camposArticulo() : _camposVehiculo()),
        });
      final max = esArt ? 10 : 20;
      for (final f in _fotos.take(max)) {
        req.files.add(await http.MultipartFile.fromPath('fotos[]', f.path));
      }
      final res = await http.Response.fromStream(await req.send());
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (body['success'] == true) {
        _mensaje((body['message'] ?? 'Solicitud enviada.').toString());
        setState(() {
          _limpiarFormulario();
          _tab = 1;
        });
        await _cargar();
      } else {
        _mensaje((body['message'] ?? 'No se pudo enviar.').toString());
      }
    } catch (e) {
      _mensaje('Error de conexión. Intenta de nuevo.');
    }
    if (mounted) setState(() => _enviando = false);
  }

  String _estadoTexto(String? estado) {
    switch (estado) {
      case 'pendiente':
        return 'Pendiente';
      case 'aceptada':
      case 'aprobada':
        return 'Aprobada';
      case 'rechazada':
      case 'rechazado':
        return 'Rechazada';
      default:
        return estado ?? '';
    }
  }

  Color _estadoColor(String? estado) {
    switch (estado) {
      case 'aceptada':
      case 'aprobada':
        return _verde;
      case 'rechazada':
      case 'rechazado':
        return Colors.redAccent;
      default:
        return Colors.orange;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F7F6),
      appBar: AppBar(
        title: const Text('Solicitud de compra'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        elevation: 0,
      ),
      body: _cargando
          ? const Center(child: CircularProgressIndicator())
          : _errorCarga != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_errorCarga!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        ElevatedButton(onPressed: _cargar, child: const Text('Reintentar')),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: SegmentedButton<int>(
                        segments: const [
                          ButtonSegment(value: 0, label: Text('Nueva solicitud')),
                          ButtonSegment(value: 1, label: Text('Mis solicitudes')),
                        ],
                        selected: {_tab},
                        onSelectionChanged: (s) => setState(() => _tab = s.first),
                      ),
                    ),
                    Expanded(child: _tab == 0 ? _formulario() : _misSolicitudes()),
                  ],
                ),
    );
  }

  Widget _formulario() {
    final esArt = _tipo == 'articulo';
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'articulo', label: Text('Artículo'), icon: Icon(Icons.inventory_2_outlined)),
            ButtonSegment(value: 'vehiculo', label: Text('Vehículo'), icon: Icon(Icons.directions_car_outlined)),
          ],
          selected: {_tipo},
          onSelectionChanged: (s) => setState(() => _tipo = s.first),
        ),
        const SizedBox(height: 16),
        if (esArt) ..._camposArticuloUI() else ..._camposVehiculoUI(),
        const SizedBox(height: 16),
        Text(
          'Fotos (${_fotos.length}/${esArt ? 10 : 20})',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _enviando ? null : _elegirFotos,
          icon: const Icon(Icons.photo_library_outlined),
          label: const Text('Agregar fotos'),
        ),
        if (_fotos.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < _fotos.length; i++)
                Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.file(
                        File(_fotos[i].path),
                        width: 70,
                        height: 70,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(width: 70, height: 70, color: Colors.grey[300]),
                      ),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      child: GestureDetector(
                        onTap: () => setState(() => _fotos.removeAt(i)),
                        child: const CircleAvatar(radius: 10, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 12, color: Colors.white)),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ],
        const SizedBox(height: 24),
        SizedBox(
          height: 48,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: _verde, foregroundColor: Colors.white),
            onPressed: _enviando ? null : _enviar,
            child: _enviando
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Text('Enviar solicitud'),
          ),
        ),
      ],
    );
  }

  List<Widget> _camposArticuloUI() {
    return [
      _campo(_titulo, 'Título'),
      _campo(_precio, 'Precio', tipo: const TextInputType.numberWithOptions(decimal: true)),
      _dropdown('Categoría', _categoria, _subcategorias, (v) => _categoria = v),
      _dropdown('Estado', _estadoArt, _lista(_art['estados']), (v) => _estadoArt = v),
      _dropdown('Disponibilidad', _disponibilidad, _lista(_art['disponibilidades']), (v) => _disponibilidad = v),
      _campo(_ubicacion, 'Ubicación'),
      _campo(_descripcion, 'Descripción', lineas: 4),
      _campo(_etiquetas, 'Etiquetas (separadas por coma, opcional)'),
      _campo(_sku, 'SKU (opcional)'),
    ];
  }

  List<Widget> _camposVehiculoUI() {
    final auto = _tipoVeh == 'Auto/camioneta';
    return [
      _dropdown('Tipo de vehículo', _tipoVeh, _lista(_veh['tipos']), (v) => setState(() => _tipoVeh = v)),
      _campo(_vUbicacion, 'Ubicación'),
      _campo(_vPrecio, 'Precio', tipo: const TextInputType.numberWithOptions(decimal: true)),
      _campo(_marca, 'Marca (opcional)'),
      _campo(_modelo, 'Modelo (opcional)'),
      _campo(_anio, 'Año (opcional)', tipo: TextInputType.number),
      _campo(_millaje, 'Kilometraje (opcional)', tipo: TextInputType.number),
      _campo(_colorExt, 'Color exterior (opcional)'),
      _dropdown('Combustible (opcional)', _combustible, _lista(_veh['combustibles']), (v) => _combustible = v),
      _dropdown('Transmisión (opcional)', _transmision, _lista(_veh['transmisiones']), (v) => _transmision = v),
      if (auto) ...[
        _dropdown('Carrocería (opcional)', _carroceria, _lista(_veh['carrocerias']), (v) => _carroceria = v),
        _campo(_colorInt, 'Color interior (opcional)'),
        _dropdown('Estado del vehículo (opcional)', _estadoVeh, _lista(_veh['estados']), (v) => _estadoVeh = v),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Título limpio'),
          value: _tituloLimpio,
          onChanged: (v) => setState(() => _tituloLimpio = v),
        ),
      ],
      _campo(_vDescripcion, 'Descripción (opcional)', lineas: 4),
    ];
  }

  Widget _campo(TextEditingController c, String label, {int lineas = 1, TextInputType? tipo}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: c,
        maxLines: lineas,
        keyboardType: tipo,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), isDense: true),
      ),
    );
  }

  Widget _dropdown(String label, String? valor, List<String> opciones, ValueChanged<String?> alCambiar) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        initialValue: opciones.contains(valor) ? valor : null,
        isExpanded: true,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), isDense: true),
        items: [for (final o in opciones) DropdownMenuItem(value: o, child: Text(o, overflow: TextOverflow.ellipsis))],
        onChanged: (v) => setState(() => alCambiar(v)),
      ),
    );
  }

  Widget _misSolicitudes() {
    final items = <Widget>[
      for (final a in _misArticulos)
        _tarjeta(
          titulo: 'Artículo · ${a['titulo'] ?? ''}',
          precio: a['precio'],
          estado: a['estado']?.toString(),
          fecha: a['created_at']?.toString(),
        ),
      for (final v in _misVehiculos)
        _tarjeta(
          titulo: 'Vehículo · ${v['tipo'] ?? ''} ${v['marca'] ?? ''} ${v['modelo'] ?? ''}'.trim(),
          precio: v['precio'],
          estado: v['estado']?.toString(),
          fecha: v['created_at']?.toString(),
        ),
    ];
    return RefreshIndicator(
      onRefresh: _cargar,
      child: items.isEmpty
          ? ListView(children: const [SizedBox(height: 120), Center(child: Text('Aún no tienes solicitudes.'))])
          : ListView(padding: const EdgeInsets.all(16), children: items),
    );
  }

  Widget _tarjeta({required String titulo, required dynamic precio, required String? estado, String? fecha}) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        title: Text(titulo, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text('\$${precio ?? 0}${fecha != null ? ' · $fecha' : ''}'),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: _estadoColor(estado).withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            _estadoTexto(estado),
            style: TextStyle(color: _estadoColor(estado), fontWeight: FontWeight.w700, fontSize: 12),
          ),
        ),
      ),
    );
  }
}
