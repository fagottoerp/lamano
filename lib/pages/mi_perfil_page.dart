import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/firestore_constants.dart';
import 'gastos_aprobados_page.dart';

const _apiBase = 'http://93.127.135.73/lamano/api_mi_perfil.php';
const _green = Color(0xFF22C58B);

/// Espejo móvil de Profile/gestionar_gastos.php (misma API de datos y mismas tablas).
class MiPerfilPage extends StatefulWidget {
  const MiPerfilPage({super.key});

  @override
  State<MiPerfilPage> createState() => _MiPerfilPageState();
}

class _MiPerfilPageState extends State<MiPerfilPage> {
  String _userId = '';
  String _nickname = '';
  String _photoUrl = '';
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _datos = {};

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    _userId = prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
    _nickname = prefs.getString(FirestoreConstants.nickname) ?? '';
    _photoUrl = prefs.getString(FirestoreConstants.photoUrl) ?? '';
    await _cargar();
  }

  Future<void> _cargar() async {
    if (_userId.isEmpty) {
      setState(() {
        _loading = false;
        _error = 'No se encontró tu usuario. Inicia sesión de nuevo.';
      });
      return;
    }
    setState(() => _loading = true);
    try {
      final res = await http.get(Uri.parse('$_apiBase?user_id=$_userId&action=datos'));
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (data['success'] != true) throw Exception(data['message'] ?? 'Error');
      setState(() {
        _datos = data;
        _error = null;
      });
    } catch (e) {
      setState(() => _error = 'No se pudo cargar: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Envía una acción POST (con archivo opcional). Devuelve null si todo bien, o el mensaje de error.
  Future<String?> _enviar(String action, Map<String, String> campos, {String? archivoPath}) async {
    try {
      final Map<String, dynamic> data;
      if (archivoPath == null) {
        final res = await http.post(
          Uri.parse(_apiBase),
          body: {'user_id': _userId, 'action': action, ...campos},
        );
        data = jsonDecode(res.body) as Map<String, dynamic>;
      } else {
        final req = http.MultipartRequest('POST', Uri.parse(_apiBase))
          ..fields.addAll({'user_id': _userId, 'action': action, ...campos})
          ..files.add(await http.MultipartFile.fromPath('foto_gasto', archivoPath));
        final streamed = await req.send();
        final res = await http.Response.fromStream(streamed);
        data = jsonDecode(res.body) as Map<String, dynamic>;
      }
      if (data['success'] == true) {
        await _cargar();
        return null;
      }
      final errors = data['errors'];
      if (errors is Map && errors.isNotEmpty) {
        return errors.values.first.toString();
      }
      return data['message']?.toString() ?? 'Error al enviar';
    } catch (e) {
      return 'Error de conexión: $e';
    }
  }

  List<Map<String, dynamic>> _lista(String key) =>
      (_datos[key] as List? ?? []).cast<Map<String, dynamic>>();

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 6,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Mi Perfil'),
          actions: [
            IconButton(icon: const Icon(Icons.refresh), onPressed: _cargar),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(56),
            child: _MenuPestanas(),
          ),
        ),
        body: _loading && _datos.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : _error != null && _datos.isEmpty
                ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
                : TabBarView(
                    children: [
                      _PortadaPerfil(datos: _datos, nickname: _nickname, photoUrl: _photoUrl),
                      _FormGasto(lista: _lista, enviar: _enviar),
                      _FormAnticipo(lista: _lista, enviar: _enviar),
                      _FormRetiro(
                        enviar: _enviar,
                        bancos: (_datos['bancos'] as List? ?? []).cast<String>(),
                        tiposCuenta: (_datos['tipos_cuenta'] as List? ?? []).cast<String>(),
                      ),
                      _Historial(datos: _datos),
                      _Resumen(datos: _datos),
                    ],
                  ),
      ),
    );
  }
}

typedef _Lista = List<Map<String, dynamic>> Function(String key);
typedef _Enviar = Future<String?> Function(String action, Map<String, String> campos, {String? archivoPath});

class _PortadaPerfil extends StatelessWidget {
  final Map<String, dynamic> datos;
  final String nickname;
  final String photoUrl;

  const _PortadaPerfil({required this.datos, required this.nickname, required this.photoUrl});

  @override
  Widget build(BuildContext context) {
    final perfil = (datos['perfil'] as Map?) ?? {};
    final resumen = (datos['resumen'] as Map?) ?? {};
    final nombre = (perfil['nombre']?.toString().trim().isNotEmpty ?? false)
        ? perfil['nombre'].toString()
        : (nickname.isNotEmpty ? nickname : 'Usuario');
    final movimientos = <Map<String, dynamic>>[
      for (final key in ['anticipos', 'retiros', 'gastos'])
        ...((datos[key] as List? ?? []).cast<Map<String, dynamic>>()),
    ]..sort((a, b) => (b['fecha_creacion'] ?? '').toString().compareTo((a['fecha_creacion'] ?? '').toString()));

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [Color(0xFF073B55), Color(0xFF0B6477)]),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 34,
                backgroundColor: _green,
                backgroundImage: photoUrl.isNotEmpty ? NetworkImage(photoUrl) : null,
                child: photoUrl.isEmpty
                    ? Text(nombre.substring(0, 1).toUpperCase(), style: const TextStyle(fontSize: 28, color: Colors.white))
                    : null,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(nombre, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 4),
                    Text(perfil['rol']?.toString() ?? 'Usuario', style: const TextStyle(color: Colors.white70)),
                    const SizedBox(height: 8),
                    const Text('● EN LÍNEA', style: TextStyle(color: Color(0xFF58F29D), fontSize: 12, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(child: _DatoPerfil('Anticipos', _pesos(resumen['anticipos_aprobados']), Icons.payments, const Color(0xFF00A884))),
            const SizedBox(width: 8),
            Expanded(child: _DatoPerfil('Gastos', _pesos(resumen['gastos_aprobados']), Icons.receipt_long, const Color(0xFFFF5A67))),
            const SizedBox(width: 8),
            Expanded(child: _DatoPerfil('Traspasos', _pesos(resumen['retiros_aprobados']), Icons.account_balance, const Color(0xFF5C7CFA))),
          ],
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(2, 20, 2, 10),
          child: Text('Accesos rápidos', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        ),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: 2.75,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          children: [
            _AccesoPerfil('Subir gasto', Icons.add_a_photo, const Color(0xFFE53935), () => DefaultTabController.of(context).animateTo(1)),
            _AccesoPerfil('Anticipo efectivo', Icons.attach_money, const Color(0xFF00A884), () => DefaultTabController.of(context).animateTo(2)),
            _AccesoPerfil('Anticipo transferencia', Icons.account_balance, const Color(0xFF4C6EF5), () => DefaultTabController.of(context).animateTo(3)),
            _AccesoPerfil('Ver historial', Icons.history, const Color(0xFFF59F00), () => DefaultTabController.of(context).animateTo(4)),
            _AccesoPerfil('Resumen financiero', Icons.insights, const Color(0xFF9C36B5), () => DefaultTabController.of(context).animateTo(5)),
            _AccesoPerfil('Gastos aprobados', Icons.fact_check, const Color(0xFF2B8A3E), () => Navigator.push(context, MaterialPageRoute(builder: (_) => const GastosAprobadosPage()))),
          ],
        ),
        if (movimientos.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.fromLTRB(2, 20, 2, 8),
            child: Text('Últimos movimientos', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          ),
          for (final m in movimientos.take(4))
            Card(
              elevation: 0,
              color: const Color(0xFFF4F7F8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: _green.withValues(alpha: .14),
                  child: const Icon(Icons.swap_vert, color: _green),
                ),
                title: Text(_etiquetaTipo((m['tipo'] ?? '').toString()), style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text((m['fecha_creacion'] ?? '').toString()),
                trailing: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(_montoMoneda(m['monto'], m['moneda']), style: const TextStyle(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: _colorEstado((m['estado'] ?? '').toString()).withValues(alpha: .13),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _etiquetaEstado((m['estado'] ?? '').toString()),
                        style: TextStyle(
                          color: _colorEstado((m['estado'] ?? '').toString()),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _DatoPerfil extends StatelessWidget {
  final String titulo;
  final String valor;
  final IconData icono;
  final Color color;

  const _DatoPerfil(this.titulo, this.valor, this.icono, this.color);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        decoration: BoxDecoration(color: color.withValues(alpha: .1), borderRadius: BorderRadius.circular(14)),
        child: Column(
          children: [
            Icon(icono, color: color),
            const SizedBox(height: 5),
            Text(titulo, maxLines: 1, style: const TextStyle(fontSize: 11)),
            Text(valor, maxLines: 1, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w800)),
          ],
        ),
      );
}

class _AccesoPerfil extends StatelessWidget {
  final String titulo;
  final IconData icono;
  final Color color;
  final VoidCallback onTap;

  const _AccesoPerfil(this.titulo, this.icono, this.color, this.onTap);

  @override
  Widget build(BuildContext context) => Material(
        color: const Color(0xFFF4F7F8),
        borderRadius: BorderRadius.circular(15),
        child: InkWell(
          borderRadius: BorderRadius.circular(15),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(color: color.withValues(alpha: .13), borderRadius: BorderRadius.circular(12)),
                  child: Icon(icono, color: color),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(titulo, style: const TextStyle(fontWeight: FontWeight.w700))),
              ],
            ),
          ),
        ),
      );
}

class _Formulario extends StatelessWidget {
  final String titulo;
  final String boton;
  final List<Widget> children;
  final Future<void> Function() onSubmit;
  final GlobalKey<FormState> formKey;
  final bool enviando;

  const _Formulario({
    required this.titulo,
    required this.boton,
    required this.children,
    required this.onSubmit,
    required this.formKey,
    required this.enviando,
  });

  @override
  Widget build(BuildContext context) {
    return Form(
      key: formKey,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(titulo, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 16),
          ...children,
          const SizedBox(height: 20),
          SizedBox(
            height: 50,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _green,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: enviando ? null : onSubmit,
              child: enviando
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : Text(boton, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ),
        ],
      ),
    );
  }
}

InputDecoration _deco(String label, {String? prefijo, String? ayuda}) => InputDecoration(
      labelText: label,
      prefixText: prefijo,
      helperText: ayuda,
      helperMaxLines: 2,
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFD1D7DB))),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFD1D7DB))),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: _green, width: 1.5)),
    );

String? _requerido(String? v) => (v == null || v.trim().isEmpty) ? 'Campo obligatorio' : null;

class _FormGasto extends StatefulWidget {
  final _Lista lista;
  final _Enviar enviar;
  const _FormGasto({required this.lista, required this.enviar});

  @override
  State<_FormGasto> createState() => _FormGastoState();
}

class _FormGastoState extends State<_FormGasto> {
  final _key = GlobalKey<FormState>();
  final _monto = TextEditingController();
  final _desc = TextEditingController();
  final _notas = TextEditingController();
  String? _motivo;
  String? _sucursal;
  String? _comprobante;
  bool _enviando = false;

  @override
  void dispose() {
    _monto.dispose();
    _desc.dispose();
    _notas.dispose();
    super.dispose();
  }

  Future<void> _elegirComprobante() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'webp', 'pdf'],
    );
    final path = res?.files.single.path;
    if (path != null) setState(() => _comprobante = path);
  }

  Future<void> _submit() async {
    if (!_key.currentState!.validate()) return;
    setState(() => _enviando = true);
    final err = await widget.enviar(
      'subir_gasto',
      {
        'monto': _monto.text,
        'descripcion': _desc.text,
        'motivo_gasto_id': _motivo ?? '',
        'sucursal_id': _sucursal ?? '',
        'motivo_adicional': _notas.text,
      },
      archivoPath: _comprobante,
    );
    if (!mounted) return;
    setState(() => _enviando = false);
    if (err == null) {
      _monto.clear();
      _desc.clear();
      _notas.clear();
      setState(() {
        _motivo = null;
        _sucursal = null;
        _comprobante = null;
      });
    }
    _mostrar(context, err ?? 'Gasto enviado al administrador para su aprobación');
  }

  @override
  Widget build(BuildContext context) {
    return _Formulario(
      titulo: 'Subir Nuevo Gasto',
      boton: 'Enviar para aprobación',
      formKey: _key,
      enviando: _enviando,
      onSubmit: _submit,
      children: [
        _dropdown('Motivo del Gasto', widget.lista('motivos_gastos'), _motivo, (v) => setState(() => _motivo = v), requerido: true),
        const SizedBox(height: 14),
        _dropdown('Sucursal', widget.lista('sucursales'), _sucursal, (v) => setState(() => _sucursal = v), nameKey: 'name', requerido: true),
        const SizedBox(height: 14),
        TextFormField(
          controller: _monto,
          keyboardType: TextInputType.number,
          decoration: _deco('Monto *', prefijo: '\$', ayuda: 'Mínimo \$100 · Sin límite máximo'),
          validator: _requerido,
        ),
        const SizedBox(height: 14),
        TextFormField(
          controller: _desc,
          maxLines: 3,
          decoration: _deco('Descripción *'),
          validator: _requerido,
        ),
        const SizedBox(height: 14),
        _campoArchivo(),
        const SizedBox(height: 14),
        TextFormField(
          controller: _notas,
          maxLines: 2,
          decoration: _deco('Notas adicionales (opcional)'),
        ),
      ],
    );
  }

  Widget _campoArchivo() {
    final nombre = _comprobante?.split(RegExp(r'[/\\]')).last;
    return InputDecorator(
      decoration: _deco('Comprobante del gasto (opcional)', ayuda: 'Adjunta foto o PDF del comprobante (max 10MB).'),
      child: Row(
        children: [
          Expanded(
            child: Text(
              nombre ?? 'Ningún archivo seleccionado',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: nombre == null ? Colors.grey : Colors.black87),
            ),
          ),
          if (_comprobante != null)
            IconButton(
              icon: const Icon(Icons.close, size: 18),
              onPressed: () => setState(() => _comprobante = null),
            ),
          TextButton.icon(
            onPressed: _elegirComprobante,
            icon: const Icon(Icons.attach_file, size: 18),
            label: const Text('Elegir'),
          ),
        ],
      ),
    );
  }
}

class _FormAnticipo extends StatefulWidget {
  final _Lista lista;
  final _Enviar enviar;
  const _FormAnticipo({required this.lista, required this.enviar});

  @override
  State<_FormAnticipo> createState() => _FormAnticipoState();
}

class _FormAnticipoState extends State<_FormAnticipo> {
  final _key = GlobalKey<FormState>();
  final _monto = TextEditingController();
  final _razon = TextEditingController();
  final _otro = TextEditingController();
  String? _motivo;
  String? _sucursal;
  String _moneda = 'CLP';
  bool _enviando = false;

  @override
  void dispose() {
    _monto.dispose();
    _razon.dispose();
    _otro.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_key.currentState!.validate()) return;
    setState(() => _enviando = true);
    final err = await widget.enviar('solicitar_anticipo', {
      'monto_anticipo': _monto.text,
      'moneda_anticipo': _moneda,
      'motivo_anticipo_id': _motivo ?? '',
      'sucursal_anticipo_id': _sucursal ?? '',
      'razon_anticipo': _razon.text,
      'motivo_adicional': _otro.text,
    });
    if (!mounted) return;
    setState(() => _enviando = false);
    if (err == null) {
      _monto.clear();
      _razon.clear();
      _otro.clear();
    }
    _mostrar(context, err ?? 'Anticipo solicitado');
  }

  @override
  Widget build(BuildContext context) {
    return _Formulario(
      titulo: 'Solicitar Anticipo de Sueldo',
      boton: 'Solicitar Anticipo',
      formKey: _key,
      enviando: _enviando,
      onSubmit: _submit,
      children: [
        _dropdown('Motivo', widget.lista('motivos_anticipos'), _motivo, (v) => setState(() => _motivo = v), requerido: true),
        const SizedBox(height: 12),
        _dropdown('Sucursal', widget.lista('sucursales'), _sucursal, (v) => setState(() => _sucursal = v), nameKey: 'name', requerido: true),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          value: _moneda,
          decoration: _deco('¿En qué moneda necesitas el dinero?'),
          items: const [
            DropdownMenuItem(value: 'CLP', child: Text('Pesos chilenos (CLP)')),
            DropdownMenuItem(value: 'BOB', child: Text('Bolivianos (BOB)')),
            DropdownMenuItem(value: 'BRL', child: Text('Reales (BRL)')),
            DropdownMenuItem(value: 'ARS', child: Text('Pesos argentinos (ARS)')),
          ],
          onChanged: (v) => setState(() => _moneda = v ?? 'CLP'),
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: _monto,
          keyboardType: TextInputType.number,
          decoration: _deco('Monto solicitado').copyWith(
            hintText: '500.000',
            helperText: 'Mínimo \$100 · Máximo \$1.000.000',
          ),
          validator: _requerido,
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: _razon,
          maxLines: 3,
          decoration: _deco('Razón detallada').copyWith(
            hintText: 'Explica brevemente por qué necesitas el anticipo (mínimo 15 caracteres)...',
          ),
          validator: (v) {
            if (v == null || v.trim().isEmpty) return 'Campo obligatorio';
            if (v.trim().length < 15) return 'Mínimo 15 caracteres';
            return null;
          },
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: _otro,
          maxLines: 2,
          decoration: _deco('Motivo adicional (opcional)'),
        ),
      ],
    );
  }
}

class _FormRetiro extends StatefulWidget {
  final _Enviar enviar;
  final List<String> bancos;
  final List<String> tiposCuenta;
  const _FormRetiro({required this.enviar, required this.bancos, required this.tiposCuenta});

  @override
  State<_FormRetiro> createState() => _FormRetiroState();
}

class _FormRetiroState extends State<_FormRetiro> {
  final _key = GlobalKey<FormState>();
  final _monto = TextEditingController();
  final _desc = TextEditingController();
  final _titular = TextEditingController();
  final _rut = TextEditingController();
  final _cuenta = TextEditingController();
  String _depositos = '1';
  String? _banco;
  String? _tipoCuenta;
  bool _enviando = false;

  @override
  void dispose() {
    for (final c in [_monto, _desc, _titular, _rut, _cuenta]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_key.currentState!.validate()) return;
    setState(() => _enviando = true);
    final err = await widget.enviar('solicitar_retiro', {
      'monto_retiro': _monto.text,
      'descripcion_retiro': _desc.text,
      'cantidad_depositos': _depositos,
      'retiro_titular_nombre': _titular.text,
      'retiro_titular_rut': _rut.text,
      'retiro_banco_nombre': _banco ?? '',
      'retiro_tipo_cuenta': _tipoCuenta ?? '',
      'retiro_numero_cuenta': _cuenta.text,
    });
    if (!mounted) return;
    setState(() => _enviando = false);
    if (err == null) {
      _monto.clear();
      _desc.clear();
    }
    _mostrar(context, err ?? 'Traspaso solicitado');
  }

  @override
  Widget build(BuildContext context) {
    return _Formulario(
      titulo: 'Solicitar Traspaso / Retiro',
      boton: 'Solicitar retiro',
      formKey: _key,
      enviando: _enviando,
      onSubmit: _submit,
      children: [
        TextFormField(
          controller: _monto,
          keyboardType: TextInputType.number,
          decoration: _deco('Cantidad a retirar').copyWith(hintText: '150.000'),
          validator: _requerido,
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          value: _depositos,
          isExpanded: true,
          decoration: _deco('Múltiples depósitos o solo 1'),
          items: const [
            DropdownMenuItem(value: '1', child: Text('1 depósito')),
            DropdownMenuItem(value: '2', child: Text('2 depósitos')),
            DropdownMenuItem(value: '3', child: Text('3 depósitos')),
            DropdownMenuItem(value: '4', child: Text('4 depósitos')),
            DropdownMenuItem(value: '5', child: Text('5 depósitos')),
          ],
          onChanged: (v) => setState(() => _depositos = v ?? '1'),
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: _desc,
          maxLines: 3,
          decoration: _deco('Notas del retiro'),
          validator: (v) {
            if (v == null || v.trim().isEmpty) return 'Campo obligatorio';
            if (v.trim().length < 10) return 'Mínimo 10 caracteres';
            return null;
          },
        ),
        const SizedBox(height: 12),
        TextFormField(controller: _titular, decoration: _deco('Nombre del titular'), validator: _requerido),
        const SizedBox(height: 12),
        TextFormField(controller: _rut, decoration: _deco('RUT del titular'), validator: _requerido),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          value: _banco,
          isExpanded: true,
          decoration: _deco('Banco'),
          items: [for (final b in widget.bancos) DropdownMenuItem(value: b, child: Text(b))],
          onChanged: (v) => setState(() => _banco = v),
          validator: (v) => v == null ? 'Selecciona un banco' : null,
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          value: _tipoCuenta,
          isExpanded: true,
          decoration: _deco('Tipo de cuenta'),
          items: [for (final t in widget.tiposCuenta) DropdownMenuItem(value: t, child: Text(t))],
          onChanged: (v) => setState(() => _tipoCuenta = v),
          validator: (v) => v == null ? 'Selecciona un tipo de cuenta' : null,
        ),
        const SizedBox(height: 12),
        TextFormField(controller: _cuenta, keyboardType: TextInputType.number, decoration: _deco('Número de cuenta'), validator: _requerido),
      ],
    );
  }
}

class _Historial extends StatelessWidget {
  final Map<String, dynamic> datos;
  const _Historial({required this.datos});

  @override
  Widget build(BuildContext context) {
    final items = <Map<String, dynamic>>[
      for (final key in ['anticipos', 'retiros', 'gastos'])
        ...((datos[key] as List? ?? []).cast<Map<String, dynamic>>()),
    ];
    if (items.isEmpty) {
      return const Center(child: Text('Aún no tienes solicitudes'));
    }
    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final r = items[i];
        final tipo = (r['tipo'] ?? '').toString();
        return ListTile(
          title: Text('${_etiquetaTipo(tipo)} · ${_montoMoneda(r['monto'], r['moneda'])}'),
          subtitle: Text('${r['motivo'] ?? ''}\n${r['fecha_creacion'] ?? ''}'),
          isThreeLine: true,
          trailing: Text(_etiquetaEstado((r['estado'] ?? '').toString())),
        );
      },
    );
  }
}

class _Resumen extends StatelessWidget {
  final Map<String, dynamic> datos;
  const _Resumen({required this.datos});

  @override
  Widget build(BuildContext context) {
    final r = (datos['financiero'] as Map?) ?? {};
    final creditos = (datos['creditos'] as List? ?? []).cast<Map<String, dynamic>>();
    final filas = <(String, num?, String, Color)>[
      ('Sueldo', r['sueldo'] as num?, 'Sueldo acumulado', const Color(0xFF1971C2)),
      ('Comisiones', r['comisiones'] as num?, 'Comisiones generadas', const Color(0xFF00A884)),
      ('Anticipos', r['anticipos'] as num?, 'Anticipos aprobados/entregados', const Color(0xFFE03131)),
      ('Bonos / Descuentos', r['ajustes'] as num?, 'Ajustes aplicados', const Color(0xFFF08C00)),
      ('Créditos', r['creditos'] as num?, 'Créditos que impactan el saldo', const Color(0xFF9C36B5)),
      ('Gastos de traslados', r['gastos_traslados'] as num?, 'Impacto de gastos de traslados', const Color(0xFF495057)),
      ('Aportes a traspasos', r['aportes_traspasos'] as num?, 'Aportes completados', const Color(0xFF5F3DC4)),
    ];
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 4, 4, 12),
          child: Text('Mi Resumen Financiero', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
        ),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [Color(0xFF073B55), Color(0xFF0B6477)]),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Saldo final', style: TextStyle(color: Colors.white70)),
              const SizedBox(height: 4),
              Text(
                _pesos(r['saldo_final']),
                style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              const Text(
                'Sueldo + Comisiones - Anticipos + Bonos/Descuentos - Créditos',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        for (final f in filas)
          Card(
            elevation: 0,
            color: f.$4.withValues(alpha: .08),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: f.$4.withValues(alpha: .15),
                child: Icon(Icons.monetization_on_outlined, color: f.$4),
              ),
              title: Text(f.$1, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(f.$3),
              trailing: Text(_pesos(f.$2), style: TextStyle(color: f.$4, fontWeight: FontWeight.bold, fontSize: 16)),
            ),
          ),
        if (creditos.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 16, 4, 8),
            child: Text('Mis créditos', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          ),
          for (final c in creditos)
            Card(
              child: ListTile(
                title: Text(c['descripcion']?.toString() ?? 'Crédito'),
                subtitle: Text(
                  'Total ${_pesos(c['monto_total'])} · Pagado ${_pesos(c['monto_pagado'])}\n'
                  'Estado: ${_etiquetaEstado((c['estado'] ?? '').toString())}',
                ),
                isThreeLine: true,
              ),
            ),
        ],
      ],
    );
  }
}

Widget _dropdown(
  String label,
  List<Map<String, dynamic>> items,
  String? value,
  ValueChanged<String?> onChanged, {
  String nameKey = 'nombre',
  bool requerido = false,
}) {
  return DropdownButtonFormField<String>(
    value: value,
    isExpanded: true,
    hint: const Text('Seleccione…'),
    decoration: _deco(requerido ? '$label *' : label),
    items: [
      for (final i in items)
        DropdownMenuItem(value: i['id'].toString(), child: Text(i[nameKey].toString())),
    ],
    onChanged: onChanged,
    validator: (v) => v == null ? 'Selecciona una opción' : null,
  );
}

void _mostrar(BuildContext context, String mensaje) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(mensaje)));
}

String _pesos(Object? v) {
  final n = num.tryParse(v?.toString() ?? '') ?? 0;
  return NumberFormat.currency(locale: 'es_CL', symbol: '\$', decimalDigits: 0).format(n);
}

// Anticipos pueden venir en otra moneda (BOB, BRL, ARS): mostrar el código para no confundirlos con CLP.
String _montoMoneda(Object? v, Object? moneda) {
  final codigo = (moneda ?? 'CLP').toString().trim().toUpperCase();
  if (codigo.isEmpty || codigo == 'CLP') return _pesos(v);
  final n = num.tryParse(v?.toString() ?? '') ?? 0;
  return '${NumberFormat('#,##0', 'es_CL').format(n)} $codigo';
}

String _etiquetaTipo(String t) {
  switch (t) {
    case 'anticipo':
      return 'Anticipo';
    case 'retiro':
      return 'Traspaso';
    case 'gasto':
      return 'Gasto';
    default:
      return t;
  }
}

String _etiquetaEstado(String e) {
  switch (e) {
    case 'pendiente':
      return 'Pendiente';
    case 'aprobado':
      return 'Aprobado';
    case 'entregado':
      return 'Entregado';
    case 'rechazado':
      return 'Rechazado';
    case 'cancelado':
    case 'cancelada':
      return 'Cancelado';
    case 'activo':
      return 'Activo';
    case 'pagado':
      return 'Pagado';
    default:
      return e;
  }
}

Color _colorEstado(String estado) {
  switch (estado.toLowerCase()) {
    case 'aprobado':
    case 'entregado':
    case 'pagado':
      return const Color(0xFF00875A);
    case 'rechazado':
    case 'cancelado':
    case 'cancelada':
      return const Color(0xFFD92D20);
    case 'pendiente':
      return const Color(0xFFF08C00);
    default:
      return const Color(0xFF667085);
  }
}

const _tabsMi = ['Inicio', 'Gasto', 'Anticipo Efectivo', 'Anticipo en transferencia', 'Historial', 'Resumen'];

class _MenuPestanas extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final controller = DefaultTabController.of(context);
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) => SizedBox(
        height: 56,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          itemCount: _tabsMi.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (_, i) {
            final on = controller.index == i;
            return GestureDetector(
              onTap: () => controller.animateTo(i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: on ? Colors.white : Colors.white.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _tabsMi[i],
                  style: TextStyle(
                    color: on ? _green : Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
