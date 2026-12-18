import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_chat_demo/constants/constants.dart';
import 'package:flutter_chat_demo/pages/pages.dart';
import 'package:flutter_chat_demo/providers/providers.dart';
import 'package:provider/provider.dart';

enum _ChatFilter { todos, noLeidos, grupos }

/// Entrada unificada (chat directo o grupo) ordenada por última actividad.
class _Entry {
  _Entry({
    required this.isGroup,
    required this.id,
    required this.name,
    required this.lastMessage,
    required this.lastTs,
    required this.unread,
    this.description = '',
    this.groupImage = '',
    this.groupChatId = '',
    this.avatar = '',
  });

  final bool isGroup;
  final String id; // peerId o groupId
  String name;
  String lastMessage;
  final int lastTs;
  final int unread;
  final String description;
  final String groupImage;
  final String groupChatId;
  String avatar;
}

/// Franja de estados estilo WhatsApp: círculos horizontales con el último estado
/// de cada usuario (vigente 24 h). Al tocar abre StoriesPage.
class StoriesStrip extends StatelessWidget {
  const StoriesStrip({super.key, required this.currentUserId, required this.currentNickname});

  final String currentUserId;
  final String currentNickname;

  void _openStories(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StoriesPage(
          currentUserId: currentUserId,
          currentNickname: currentNickname,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('stories')
          .where('expiresAt', isGreaterThan: DateTime.now().millisecondsSinceEpoch)
          .orderBy('expiresAt', descending: true)
          .snapshots(),
      builder: (context, snap) {
        // Un círculo por usuario (el más reciente).
        final byUser = <String, Map<String, dynamic>>{};
        for (final d in snap.data?.docs ?? []) {
          final data = d.data() as Map<String, dynamic>;
          final uid = data['userId'] as String? ?? '';
          if (uid.isEmpty || byUser.containsKey(uid)) continue;
          byUser[uid] = data;
        }
        final mine = byUser.remove(currentUserId);
        final others = byUser.values.toList();

        return SizedBox(
          height: 92,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            children: [
              _bubble(
                context,
                label: 'Tu estado',
                initial: currentNickname.isNotEmpty ? currentNickname[0].toUpperCase() : '+',
                hasStory: mine != null,
              ),
              ...others.map((s) {
                final nick = s['nickname'] as String? ?? 'Usuario';
                return _bubble(
                  context,
                  label: nick,
                  initial: nick.isNotEmpty ? nick[0].toUpperCase() : '?',
                  hasStory: true,
                );
              }),
            ],
          ),
        );
      },
    );
  }

  Widget _bubble(BuildContext context,
      {required String label, required String initial, required bool hasStory}) {
    return GestureDetector(
      onTap: () => _openStories(context),
      child: SizedBox(
        width: 72,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: hasStory ? ColorConstants.themeColor : Colors.transparent,
                  width: 2.5,
                ),
              ),
              child: CircleAvatar(
                radius: 26,
                backgroundColor: ColorConstants.policeBlue,
                child: Text(initial,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)),
              ),
            ),
            const SizedBox(height: 4),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

/// Lista de chats y grupos estilo WhatsApp: buscador, filtros Todos / No leídos / Grupos
/// y un solo listado cronológico.
class UnifiedChatsList extends StatefulWidget {
  const UnifiedChatsList({super.key});

  @override
  State<UnifiedChatsList> createState() => _UnifiedChatsListState();
}

class _UnifiedChatsListState extends State<UnifiedChatsList> {
  late final String _currentUserId;
  late final _chatProvider = context.read<ChatProvider>();

  StreamSubscription<QuerySnapshot>? _chatsSub;
  StreamSubscription<QuerySnapshot>? _groupsSub;
  List<QueryDocumentSnapshot> _chatDocs = [];
  List<QueryDocumentSnapshot> _groupDocs = [];
  bool _chatsLoaded = false;
  bool _groupsLoaded = false;
  _ChatFilter _filter = _ChatFilter.todos;
  String _query = '';

  /// Cache de datos de usuario (nombre y avatar) por peerId.
  final Map<String, Map<String, String>> _peerCache = {};

  @override
  void initState() {
    super.initState();
    _currentUserId = context.read<AuthProvider>().userFirebaseId ?? '';
    if (_currentUserId.isEmpty) return;
    _chatsSub = _chatProvider.getRecentChats(_currentUserId).listen((snap) {
      if (!mounted) return;
      setState(() {
        _chatDocs = snap.docs;
        _chatsLoaded = true;
      });
      _loadPeers(snap.docs);
    }, onError: (_) => setState(() => _chatsLoaded = true));
    _groupsSub = FirebaseFirestore.instance
        .collection('groups')
        .where('members', arrayContains: _currentUserId)
        .snapshots()
        .listen((snap) {
      if (!mounted) return;
      setState(() {
        _groupDocs = snap.docs;
        _groupsLoaded = true;
      });
    }, onError: (_) => setState(() => _groupsLoaded = true));
  }

  @override
  void dispose() {
    _chatsSub?.cancel();
    _groupsSub?.cancel();
    super.dispose();
  }

  Future<void> _loadPeers(List<QueryDocumentSnapshot> docs) async {
    for (final d in docs) {
      final data = d.data() as Map<String, dynamic>;
      final peerId = data['peerId'] as String? ?? '';
      if (peerId.isEmpty || _peerCache.containsKey(peerId)) continue;
      _peerCache[peerId] = {'name': peerId, 'avatar': ''};
      try {
        final u = await FirebaseFirestore.instance
            .collection(FirestoreConstants.pathUserCollection)
            .doc(peerId)
            .get();
        if (u.exists && mounted) {
          final m = u.data() as Map<String, dynamic>;
          _peerCache[peerId] = {
            'name': m[FirestoreConstants.nickname] as String? ?? peerId,
            'avatar': m[FirestoreConstants.photoUrl] as String? ?? '',
          };
          setState(() {});
        }
      } catch (_) {}
    }
  }

  List<_Entry> _buildEntries() {
    final entries = <_Entry>[];

    for (final d in _chatDocs) {
      final data = d.data() as Map<String, dynamic>;
      if (data['archived'] as bool? ?? false) continue;
      final peerId = data['peerId'] as String? ?? '';
      final peer = _peerCache[peerId];
      entries.add(_Entry(
        isGroup: false,
        id: peerId,
        name: peer?['name'] ?? peerId,
        avatar: peer?['avatar'] ?? '',
        lastMessage: data['lastMessage'] as String? ?? '',
        lastTs: (data['lastTimestamp'] as num?)?.toInt() ?? 0,
        unread: (data['unreadCount'] as num?)?.toInt() ?? 0,
        groupChatId: data['groupChatId'] as String? ?? '',
      ));
    }

    for (final d in _groupDocs) {
      final data = d.data() as Map<String, dynamic>;
      final lastSender = data['lastSenderName'] as String? ?? '';
      final lastMessage = data['lastMessage'] as String? ?? '';
      entries.add(_Entry(
        isGroup: true,
        id: d.id,
        name: data['name'] as String? ?? 'Grupo',
        description: data['description'] as String? ?? '',
        groupImage: data['groupImage'] as String? ?? '',
        lastMessage: lastMessage.isNotEmpty && lastSender.isNotEmpty
            ? '$lastSender: $lastMessage'
            : lastMessage,
        lastTs: (data['lastTimestamp'] as num?)?.toInt() ??
            (data['createdAt'] as num?)?.toInt() ??
            0,
        unread: ((data['unreadCounts'] as Map?)?[_currentUserId] as num?)?.toInt() ?? 0,
      ));
    }

    final q = _query.trim().toLowerCase();
    final filtered = entries.where((e) {
      if (q.isNotEmpty && !e.name.toLowerCase().contains(q)) return false;
      switch (_filter) {
        case _ChatFilter.todos:
          return true;
        case _ChatFilter.noLeidos:
          return e.unread > 0;
        case _ChatFilter.grupos:
          return e.isGroup;
      }
    }).toList()
      ..sort((a, b) => b.lastTs.compareTo(a.lastTs));
    return filtered;
  }

  String _formatTime(int ts) {
    if (ts <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ts);
    final now = DateTime.now();
    final isToday = dt.year == now.year && dt.month == now.month && dt.day == now.day;
    final hm = '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    if (isToday) return hm;
    final yesterday = now.subtract(const Duration(days: 1));
    if (dt.year == yesterday.year && dt.month == yesterday.month && dt.day == yesterday.day) {
      return 'Ayer';
    }
    return '${dt.day}/${dt.month}';
  }

  void _open(_Entry e) {
    if (e.isGroup) {
      FirebaseFirestore.instance
          .collection('groups')
          .doc(e.id)
          .set({'unreadCounts': {_currentUserId: 0}}, SetOptions(merge: true))
          .catchError((_) => null);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => GroupChatPage(
            arguments: GroupChatArguments(
              groupId: e.id,
              groupName: e.name,
              groupDescription: e.description,
              groupImage: e.groupImage,
            ),
          ),
        ),
      );
    } else {
      FirebaseFirestore.instance
          .collection('user_conversations')
          .doc(_currentUserId)
          .collection('chats')
          .doc(e.id)
          .update({'unreadCount': 0}).catchError((_) => null);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ChatPage(
            arguments: ChatPageArguments(
              peerId: e.id,
              peerAvatar: e.avatar,
              peerNickname: e.name,
              customGroupChatId: e.groupChatId.contains('-') ? e.groupChatId : null,
            ),
          ),
        ),
      );
    }
  }

  void _openContacts() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const ContactsPage()));
  }

  Widget _quickAction(IconData icon, String label, VoidCallback onTap) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: ColorConstants.themeColor.withValues(alpha: 0.12),
                child: Icon(icon, color: ColorConstants.themeColor, size: 20),
              ),
              const SizedBox(height: 4),
              Text(label, style: const TextStyle(fontSize: 11, color: ColorConstants.textSecondary)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, _ChatFilter value) {
    final selected = _filter == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => setState(() => _filter = value),
        selectedColor: ColorConstants.themeColor,
        labelStyle: TextStyle(
          color: selected ? Colors.white : ColorConstants.textSecondary,
          fontWeight: FontWeight.w600,
        ),
        backgroundColor: ColorConstants.cardWhite,
        showCheckmark: false,
      ),
    );
  }

  Widget _row(_Entry e) {
    final hasUnread = e.unread > 0;
    final initial = e.name.isNotEmpty ? e.name[0].toUpperCase() : '?';
    final color = e.isGroup ? ColorConstants.policeBlue : ColorConstants.themeColor;
    return InkWell(
      onTap: () => _open(e),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            CircleAvatar(
              radius: 24,
              backgroundColor: color,
              child: e.isGroup
                  ? const Icon(Icons.group, color: Colors.white)
                  : Text(initial, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    e.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: hasUnread ? FontWeight.w700 : FontWeight.w600,
                      color: ColorConstants.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    e.lastMessage.isNotEmpty
                        ? e.lastMessage
                        : (e.isGroup && e.description.isNotEmpty ? e.description : ' '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: hasUnread ? ColorConstants.textPrimary : ColorConstants.textSecondary,
                      fontWeight: hasUnread ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  _formatTime(e.lastTs),
                  style: TextStyle(
                    fontSize: 12,
                    color: hasUnread ? ColorConstants.themeColor : ColorConstants.greyColor,
                    fontWeight: hasUnread ? FontWeight.w700 : FontWeight.w400,
                  ),
                ),
                const SizedBox(height: 4),
                if (hasUnread)
                  Container(
                    constraints: const BoxConstraints(minWidth: 20),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: const BoxDecoration(
                      color: ColorConstants.themeColor,
                      borderRadius: BorderRadius.all(Radius.circular(12)),
                    ),
                    child: Text(
                      e.unread > 99 ? '99+' : '${e.unread}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                  )
                else
                  const SizedBox(height: 20),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_currentUserId.isEmpty) {
      return const Center(child: Text('Sin sesión'));
    }
    final loading = !_chatsLoaded || !_groupsLoaded;
    final entries = _buildEntries();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: TextField(
            onChanged: (v) => setState(() => _query = v),
            decoration: InputDecoration(
              hintText: 'Buscar chats o grupos',
              prefixIcon: const Icon(Icons.search, color: ColorConstants.greyColor),
              isDense: true,
              filled: true,
              fillColor: ColorConstants.cardWhite,
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(24),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 0),
          child: Row(
            children: [
              _quickAction(Icons.call, 'Audio', () => _openContacts()),
              _quickAction(Icons.videocam, 'Video', () => _openContacts()),
              _quickAction(Icons.camera_alt_outlined, 'Cámara', () => _openContacts()),
              _quickAction(Icons.attach_file, 'Archivos', () => _openContacts()),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Row(
            children: [
              _chip('Todos', _ChatFilter.todos),
              _chip('No leídos', _ChatFilter.noLeidos),
              _chip('Grupos', _ChatFilter.grupos),
            ],
          ),
        ),
        Expanded(
          child: loading
              ? const Center(child: CircularProgressIndicator(color: ColorConstants.themeColor))
              : entries.isEmpty
                  ? const Center(
                      child: Text('Sin conversaciones.',
                          style: TextStyle(color: ColorConstants.greyColor)),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 18),
                      itemCount: entries.length,
                      separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
                      itemBuilder: (_, i) => _row(entries[i]),
                    ),
        ),
      ],
    );
  }
}
