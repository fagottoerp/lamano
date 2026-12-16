import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_chat_demo/constants/color_constants.dart';
import 'package:flutter_chat_demo/constants/constants.dart';
import 'package:flutter_chat_demo/constants/type_message.dart';
import 'package:flutter_chat_demo/pages/full_photo_page.dart';
import 'package:flutter_chat_demo/pages/full_video_page.dart';
import 'package:url_launcher/url_launcher.dart';

/// Galería de fotos, videos y documentos de un chat 1:1.
class ChatMediaPage extends StatefulWidget {
  const ChatMediaPage({super.key, required this.groupChatId, required this.peerNickname});

  final String groupChatId;
  final String peerNickname;

  @override
  State<ChatMediaPage> createState() => _ChatMediaPageState();
}

class _ChatMediaPageState extends State<ChatMediaPage> {
  List<QueryDocumentSnapshot> _docs = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final snap = await FirebaseFirestore.instance
        .collection(FirestoreConstants.pathMessageCollection)
        .doc(widget.groupChatId)
        .collection(widget.groupChatId)
        .orderBy(FirestoreConstants.timestamp, descending: true)
        .limit(300)
        .get();
    if (!mounted) return;
    setState(() {
      _docs = snap.docs.where((d) {
        final data = d.data();
        if ((data['deletedBy'] as String? ?? '').isNotEmpty) return false;
        final type = data[FirestoreConstants.type];
        return type == TypeMessage.image ||
            type == TypeMessage.video ||
            (type == TypeMessage.text && _isDocument(data[FirestoreConstants.content] as String? ?? ''));
      }).toList();
      _loading = false;
    });
  }

  bool _isDocument(String content) => content.startsWith('Documento: ');

  String _documentUrl(String content) => content.split('\n').last.trim();

  String _documentName(String content) {
    final firstLine = content.split('\n').first;
    return firstLine.replaceFirst('Documento: ', '');
  }

  List<QueryDocumentSnapshot> _ofType(bool Function(Map<String, dynamic>) test) =>
      _docs.where((d) => test(d.data() as Map<String, dynamic>)).toList();

  @override
  Widget build(BuildContext context) {
    final photos = _ofType((d) => d[FirestoreConstants.type] == TypeMessage.image);
    final videos = _ofType((d) => d[FirestoreConstants.type] == TypeMessage.video);
    final docs = _ofType((d) =>
        d[FirestoreConstants.type] == TypeMessage.text &&
        _isDocument(d[FirestoreConstants.content] as String? ?? ''));

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text('Fotos y archivos · ${widget.peerNickname}', style: const TextStyle(fontSize: 16)),
          bottom: const TabBar(tabs: [
            Tab(text: 'Fotos'),
            Tab(text: 'Videos'),
            Tab(text: 'Documentos'),
          ]),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(children: [
                _buildGrid(photos, 'No hay fotos en este chat', (data) {
                  final url = data[FirestoreConstants.content] as String;
                  Navigator.push(context, MaterialPageRoute(builder: (_) => FullPhotoPage(url: url)));
                }),
                _buildGrid(videos, 'No hay videos en este chat', (data) {
                  final url = data[FirestoreConstants.content] as String;
                  Navigator.push(context, MaterialPageRoute(builder: (_) => FullVideoPage(url: url)));
                }),
                _buildDocs(docs),
              ]),
      ),
    );
  }

  Widget _buildGrid(
    List<QueryDocumentSnapshot> items,
    String emptyText,
    void Function(Map<String, dynamic> data) onTap,
  ) {
    if (items.isEmpty) return Center(child: Text(emptyText, style: const TextStyle(color: Colors.grey)));
    return GridView.builder(
      padding: const EdgeInsets.all(4),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 4, crossAxisSpacing: 4),
      itemCount: items.length,
      itemBuilder: (_, i) {
        final data = items[i].data() as Map<String, dynamic>;
        final isVideo = data[FirestoreConstants.type] == TypeMessage.video;
        final url = data[FirestoreConstants.content] as String;
        return GestureDetector(
          onTap: () => onTap(data),
          child: Stack(
            fit: StackFit.expand,
            children: [
              isVideo
                  ? Container(color: Colors.black87, child: const Icon(Icons.play_circle_outline, color: Colors.white, size: 36))
                  : Image.network(url, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image)),
              if (isVideo)
                const Positioned(right: 4, bottom: 4, child: Icon(Icons.videocam, color: Colors.white, size: 16)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDocs(List<QueryDocumentSnapshot> items) {
    if (items.isEmpty) return const Center(child: Text('No hay documentos en este chat', style: TextStyle(color: Colors.grey)));
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (_, i) {
        final content = (items[i].data() as Map<String, dynamic>)[FirestoreConstants.content] as String;
        return ListTile(
          leading: const Icon(Icons.insert_drive_file_outlined, color: ColorConstants.primaryColor),
          title: Text(_documentName(content), maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: () => launchUrl(Uri.parse(_documentUrl(content)), mode: LaunchMode.externalApplication),
        );
      },
    );
  }
}
