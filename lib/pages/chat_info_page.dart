import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_chat_demo/constants/constants.dart';
import 'package:flutter_chat_demo/pages/chat_media_page.dart';
import 'package:intl/intl.dart';

/// Información del contacto en un chat 1:1: foto, nombre y última conexión.
class ChatInfoPage extends StatelessWidget {
  const ChatInfoPage({super.key, required this.peerId, required this.groupChatId});

  final String peerId;
  final String groupChatId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Info del contacto')),
      body: FutureBuilder<DocumentSnapshot>(
        future: FirebaseFirestore.instance
            .collection(FirestoreConstants.pathUserCollection)
            .doc(peerId)
            .get(),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final data = snapshot.data!.data() as Map<String, dynamic>? ?? {};
          final nickname = data[FirestoreConstants.nickname] as String? ?? 'Usuario';
          final photoUrl = data[FirestoreConstants.photoUrl] as String? ?? '';
          final lastSeen = data[FirestoreConstants.lastSeen] as int? ?? 0;
          final lastSeenText = lastSeen > 0
              ? 'Última vez: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.fromMillisecondsSinceEpoch(lastSeen))}'
              : '';

          return ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Center(
                child: CircleAvatar(
                  radius: 56,
                  backgroundImage: photoUrl.isNotEmpty ? NetworkImage(photoUrl) : null,
                  child: photoUrl.isEmpty ? const Icon(Icons.person, size: 56) : null,
                ),
              ),
              const SizedBox(height: 16),
              Center(
                child: Text(nickname, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              ),
              if (lastSeenText.isNotEmpty) ...[
                const SizedBox(height: 6),
                Center(child: Text(lastSeenText, style: const TextStyle(color: Colors.grey))),
              ],
              const SizedBox(height: 24),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.perm_media_outlined),
                title: const Text('Fotos, videos y archivos'),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ChatMediaPage(groupChatId: groupChatId, peerNickname: nickname),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
