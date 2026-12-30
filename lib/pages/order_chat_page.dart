import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';
import '../constants/firestore_constants.dart';
import 'chat_page.dart';

/// Chat temporal de una orden. Los mensajes viven en MySQL (no en Firestore) para no consumir
/// cuota; el servidor manda la notificación push. Se consulta cada 5 segundos.
/// [ChatPage] devuelve este estado cuando la sala es de una orden (`order-{id}-...`).
class OrderChatPageState extends State<ChatPage> {
  static const Duration _intervaloConsulta = Duration(seconds: 5);
  static const String _saludo =
      '👋 Hola, soy quien creó tu orden. Te guiaré en el proceso de ruta '
      'y podré ver tu ubicación para ayudarte. Siempre estaré atento. 🗺️';

  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<Map<String, dynamic>> _mensajes = [];

  Timer? _timer;
  String _lamanoUserId = '';
  int? _orderId;
  int _ultimoId = 0;
  bool _cargando = true;
  bool _enviando = false;
  bool _saludoEnviado = false;
  String? _error;
  Map<String, dynamic>? _respondiendoA;
  bool _subiendoImagen = false;
  // mensaje_id -> reacciones; se reemplaza completa en cada consulta.
  Map<int, List<Map<String, dynamic>>> _reacciones = {};

  String get _groupChatId => widget.arguments.customGroupChatId ?? '';

  @override
  void initState() {
    super.initState();
    final partes = _groupChatId.split('-');
    _orderId = partes.length > 1 ? int.tryParse(partes[1]) : null;
    _iniciar();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _iniciar() async {
    final prefs = await SharedPreferences.getInstance();
    _lamanoUserId = prefs.getString(FirestoreConstants.lamanoUserId) ?? '';
    if (!mounted) return;
    if (_lamanoUserId.isEmpty || _orderId == null) {
      setState(() {
        _cargando = false;
        _error = 'No se pudo abrir el chat de esta orden.';
      });
      return;
    }
    await _registrarChat();
    await _cargarMensajes();
    _timer = Timer.periodic(_intervaloConsulta, (_) => _cargarMensajes());
  }

  /// Marca la sala como temporal en el servidor (se limpia al completar la orden).
  Future<void> _registrarChat() async {
    try {
      await http.post(
        Uri.parse(AppConstants.ordenChatRegistrarApiUrl),
        body: {'order_id': '$_orderId', 'group_chat_id': _groupChatId},
      ).timeout(const Duration(seconds: 10));
    } catch (_) {
      // Sin conexión: se reintenta en la próxima apertura.
    }
  }

  Future<void> _cargarMensajes() async {
    if (_lamanoUserId.isEmpty || _orderId == null) return;
    try {
      final uri = Uri.parse(AppConstants.ordenChatMensajesApiUrl).replace(queryParameters: {
        'user_id': _lamanoUserId,
        'order_id': '$_orderId',
        'group_chat_id': _groupChatId,
        'desde': '$_ultimoId',
      });
      final res = await http.get(uri).timeout(const Duration(seconds: 10));
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (!mounted) return;

      if (data['success'] != true) {
        setState(() {
          _cargando = false;
          _error = (data['message'] ?? 'No se pudo cargar el chat').toString();
        });
        return;
      }

      final nuevos = List<Map<String, dynamic>>.from(data['mensajes'] ?? []);
      final reacciones = <int, List<Map<String, dynamic>>>{};
      for (final r in List<Map<String, dynamic>>.from(data['reacciones'] ?? [])) {
        reacciones.putIfAbsent(r['mensaje_id'] as int, () => []).add(r);
      }
      setState(() {
        _cargando = false;
        _error = null;
        _reacciones = reacciones;
        if (nuevos.isNotEmpty) {
          _mensajes.addAll(nuevos);
          _ultimoId = nuevos.last['id'] as int;
        }
      });
      if (nuevos.isNotEmpty) _irAlFinal();

      if (_mensajes.isEmpty && !_saludoEnviado) {
        _saludoEnviado = true;
        await _enviar(_saludo, saludo: true);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = 'Sin conexión. Reintentando…';
      });
    }
  }

  Future<void> _enviar(String texto, {bool saludo = false, String? adjuntoUrl}) async {
    final contenido = texto.trim();
    if ((contenido.isEmpty && adjuntoUrl == null) || _enviando || _orderId == null) return;
    setState(() => _enviando = true);
    try {
      final res = await http.post(
        Uri.parse(AppConstants.ordenChatEnviarApiUrl),
        body: {
          'user_id': _lamanoUserId,
          'order_id': '$_orderId',
          'group_chat_id': _groupChatId,
          'content': contenido,
          'saludo': saludo ? '1' : '0',
          if (_respondiendoA != null) 'reply_to_id': '${_respondiendoA!['id']}',
          if (adjuntoUrl != null) 'adjunto_url': adjuntoUrl,
        },
      ).timeout(const Duration(seconds: 10));
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (data['success'] != true) {
        throw Exception(data['message'] ?? 'Error al enviar');
      }
      if (!saludo && mounted) {
        _inputController.clear();
        setState(() => _respondiendoA = null);
      }
      await _cargarMensajes();
    } catch (_) {
      if (mounted && !saludo) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('No se pudo enviar el mensaje. Intenta de nuevo.'),
          backgroundColor: Colors.red,
        ));
      }
    } finally {
      if (mounted) setState(() => _enviando = false);
    }
  }

  void _irAlFinal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final nombre = widget.arguments.peerNickname;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(nombre, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            Text(
              'Chat temporal · Orden #${_orderId ?? ''}',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_error != null)
            Container(
              width: double.infinity,
              color: Colors.orange.shade100,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(_error!, style: const TextStyle(color: Colors.brown)),
            ),
          Expanded(
            child: _cargando
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    itemCount: _mensajes.length,
                    itemBuilder: (_, i) => _burbuja(_mensajes[i]),
                  ),
          ),
          _barraRespuesta(),
          _barraEnvio(),
        ],
      ),
    );
  }

  Widget _burbuja(Map<String, dynamic> m) {
    final mio = m['mio'] == true;
    final hora = DateFormat('HH:mm').format(
      DateTime.fromMillisecondsSinceEpoch((m['created_ms'] ?? 0) as int),
    );
    return Align(
      alignment: mio ? Alignment.centerRight : Alignment.centerLeft,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
      GestureDetector(
        onLongPress: () => _mostrarMenu(m),
        child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 4),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
        decoration: BoxDecoration(
          color: mio ? const Color(0xFFDCF8C6) : Colors.white,
          borderRadius: BorderRadius.circular(10),
          boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 2, offset: Offset(0, 1))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (m['reply_to_id'] != null) _citaMensaje(m['reply_to_id'] as int),
            if (m['adjunto_url'] != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(
                    m['adjunto_url'] as String,
                    width: 220,
                    fit: BoxFit.cover,
                    loadingBuilder: (_, child, progreso) => progreso == null
                        ? child
                        : const SizedBox(width: 220, height: 160, child: Center(child: CircularProgressIndicator())),
                    errorBuilder: (_, __, ___) => const SizedBox(
                      width: 220,
                      child: Text('No se pudo cargar la imagen', style: TextStyle(color: Colors.grey)),
                    ),
                  ),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(m['content'] as String? ?? '', style: const TextStyle(fontSize: 15)),
            ),
            if (_reacciones[m['id'] as int]?.isNotEmpty ?? false) _resumenReacciones(m['id'] as int),
            const SizedBox(height: 2),
            Text(hora, style: const TextStyle(fontSize: 10, color: Colors.grey)),
          ],
        ),
      ),
      ),
        Positioned(
          top: 0,
          right: 0,
          child: GestureDetector(
            onTap: () => _mostrarMenu(m),
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 3)],
              ),
              child: const Icon(Icons.keyboard_arrow_down, size: 16, color: Colors.black54),
            ),
          ),
        ),
      ],
    ),
    );
  }

  void _mostrarMenu(Map<String, dynamic> m) {
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (final emoji in _emojisReaccion)
                    InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        _reaccionar(m['id'] as int, emoji);
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Text(emoji, style: const TextStyle(fontSize: 26)),
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.reply_rounded),
              title: const Text('Responder'),
              onTap: () {
                Navigator.pop(sheetContext);
                setState(() => _respondiendoA = m);
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy_outlined),
              title: const Text('Copiar'),
              onTap: () {
                Navigator.pop(sheetContext);
                Clipboard.setData(ClipboardData(text: m['content'] as String? ?? ''));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Mensaje copiado')));
              },
            ),
          ],
        ),
      ),
    );
  }

  static const List<String> _emojisReaccion = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

  Future<void> _reaccionar(int mensajeId, String emoji) async {
    if (_orderId == null) return;
    try {
      await http.post(
        Uri.parse(AppConstants.ordenChatReaccionarApiUrl),
        body: {
          'user_id': _lamanoUserId,
          'order_id': '$_orderId',
          'group_chat_id': _groupChatId,
          'mensaje_id': '$mensajeId',
          'emoji': emoji,
        },
      ).timeout(const Duration(seconds: 10));
      await _cargarMensajes();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('No se pudo reaccionar. Intenta de nuevo.'),
        backgroundColor: Colors.red,
      ));
    }
  }

  Future<void> _adjuntarImagen() async {
    if (_subiendoImagen || _orderId == null) return;
    final foto = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 80, maxWidth: 1600);
    if (foto == null || !mounted) return;
    setState(() => _subiendoImagen = true);
    try {
      final req = http.MultipartRequest('POST', Uri.parse(AppConstants.ordenChatAdjuntarApiUrl))
        ..fields.addAll({
          'user_id': _lamanoUserId,
          'order_id': '$_orderId',
          'group_chat_id': _groupChatId,
        })
        ..files.add(await http.MultipartFile.fromPath('imagen', foto.path));
      final respuesta = await req.send().timeout(const Duration(seconds: 30));
      final data = jsonDecode(await respuesta.stream.bytesToString()) as Map<String, dynamic>;
      if (data['success'] != true) throw Exception(data['message'] ?? 'Error al subir');
      await _enviar('', adjuntoUrl: data['url'] as String);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('No se pudo enviar la imagen. Intenta de nuevo.'),
        backgroundColor: Colors.red,
      ));
    } finally {
      if (mounted) setState(() => _subiendoImagen = false);
    }
  }

  /// Cita del mensaje al que se responde. Si no está en la ventana cargada, muestra un texto genérico.
  Widget _citaMensaje(int idOriginal) {
    final original = _mensajes.where((x) => x['id'] == idOriginal).firstOrNull;
    final texto = original == null
        ? 'Mensaje respondido'
        : (original['adjunto_url'] != null ? '📷 Foto' : (original['content'] as String? ?? ''));
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(6),
        border: const Border(left: BorderSide(color: Color(0xFF128C7E), width: 3)),
      ),
      child: Text(
        texto,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12, color: Colors.black54),
      ),
    );
  }

  /// Resumen de reacciones bajo el mensaje: emoji y cantidad por cada emoji.
  Widget _resumenReacciones(int mensajeId) {
    final conteo = <String, int>{};
    for (final r in _reacciones[mensajeId] ?? const <Map<String, dynamic>>[]) {
      final emoji = r['emoji'] as String;
      conteo[emoji] = (conteo[emoji] ?? 0) + 1;
    }
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Wrap(
        spacing: 4,
        children: conteo.entries
            .map((e) => Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: Text(e.value > 1 ? '${e.key} ${e.value}' : e.key, style: const TextStyle(fontSize: 12)),
                ))
            .toList(),
      ),
    );
  }

  /// Barra sobre el input que muestra a qué mensaje se está respondiendo.
  Widget _barraRespuesta() {
    if (_respondiendoA == null) return const SizedBox.shrink();
    final content = _respondiendoA!['content'] as String? ?? '';
    return Container(
      color: Colors.grey.shade100,
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Row(
        children: [
          const Icon(Icons.reply_rounded, size: 18, color: Color(0xFF128C7E)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _respondiendoA!['adjunto_url'] != null ? '📷 Foto' : content,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: Colors.black54),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            onPressed: () => setState(() => _respondiendoA = null),
          ),
        ],
      ),
    );
  }

  Widget _barraEnvio() {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Row(
          children: [
            IconButton(
              onPressed: _subiendoImagen ? null : _adjuntarImagen,
              icon: _subiendoImagen
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.attach_file_rounded),
            ),
            Expanded(
              child: TextField(
                controller: _inputController,
                minLines: 1,
                maxLines: 4,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: 'Escribe un mensaje temporal',
                  filled: true,
                  fillColor: Colors.white,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            IconButton.filled(
              onPressed: _enviando ? null : () => _enviar(_inputController.text),
              icon: _enviando
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send_rounded),
            ),
          ],
        ),
      ),
    );
  }
}
