import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_chat_demo/constants/constants.dart';
import 'package:flutter_chat_demo/pages/chat_media_page.dart';

/// Info del grupo: foto, nombre, lista de miembros y acceso a fotos y archivos.
class GroupInfoPage extends StatefulWidget {
  const GroupInfoPage({
    super.key,
    required this.groupId,
    required this.groupName,
    required this.groupImage,
    required this.currentUserId,
  });

  final String groupId;
  final String groupName;
  final String groupImage;
  final String currentUserId;

  @override
  State<GroupInfoPage> createState() => _GroupInfoPageState();
}

class _GroupInfoPageState extends State<GroupInfoPage> {
  List<Map<String, String>>? _members;

  @override
  void initState() {
    super.initState();
    _loadMembers();
  }

  Future<void> _loadMembers() async {
    final snap = await FirebaseFirestore.instance.collection('groups').doc(widget.groupId).get();
    final uids = ((snap.data()?['members'] as List?) ?? []).cast<String>();
    final userSnaps = await Future.wait(
      uids.map((uid) => FirebaseFirestore.instance
          .collection(FirestoreConstants.pathUserCollection)
          .doc(uid)
          .get()),
    );
    final members = <Map<String, String>>[];
    for (var i = 0; i < uids.length; i++) {
      final d = userSnaps[i].data();
      if (d != null) {
        members.add({
          'uid': uids[i],
          'name': d[FirestoreConstants.nickname] as String? ?? uids[i],
          'avatar': d[FirestoreConstants.photoUrl] as String? ?? '',
        });
      }
    }
    if (mounted) setState(() => _members = members);
  }

  @override
  Widget build(BuildContext context) {
    final members = _members;
    return Scaffold(
      appBar: AppBar(title: const Text('Info del grupo')),
      body: ListView(
        children: [
          const SizedBox(height: 24),
          Center(
            child: CircleAvatar(
              radius: 56,
              backgroundImage: widget.groupImage.isNotEmpty ? NetworkImage(widget.groupImage) : null,
              child: widget.groupImage.isEmpty
                  ? Text(widget.groupName.isNotEmpty ? widget.groupName[0].toUpperCase() : 'G',
                      style: const TextStyle(fontSize: 40))
                  : null,
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: Text(widget.groupName, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          ),
          const SizedBox(height: 4),
          Center(
            child: Text(
              members == null ? 'Cargando miembros...' : 'Grupo · ${members.length} miembros',
              style: const TextStyle(color: Colors.grey),
            ),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.perm_media_outlined),
            title: const Text('Fotos, videos y archivos'),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => ChatMediaPage(groupChatId: widget.groupId, peerNickname: widget.groupName),
              ),
            ),
          ),
          const Divider(height: 1),
          if (members == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            for (final m in members)
              ListTile(
                leading: CircleAvatar(
                  backgroundImage: m['avatar']!.isNotEmpty ? NetworkImage(m['avatar']!) : null,
                  child: m['avatar']!.isEmpty ? Text(m['name']![0].toUpperCase()) : null,
                ),
                title: Text(m['name']!),
                subtitle: m['uid'] == widget.currentUserId
                    ? const Text('Tú', style: TextStyle(color: ColorConstants.primaryColor))
                    : null,
              ),
        ],
      ),
    );
  }
}
