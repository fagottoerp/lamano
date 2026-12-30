import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_chat_demo/constants/constants.dart';
import 'package:flutter_chat_demo/pages/pages.dart';
import 'package:flutter_chat_demo/providers/providers.dart';
import 'package:provider/provider.dart';

enum _ChatFilter { todos, chats, grupos, traspasos }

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

  bool get isTraspaso {
    if (!isGroup) return false;
    return id.toLowerCase().startsWith('traspaso-') ||
        name.toLowerCase().contains('traspaso');
  }

  // Chat temporal de una orden (no aparece en la lista general).
  bool get isOrden => groupChatId.startsWith('order-');
}

/// Franja de estados estilo WhatsApp: círculos horizontales con el último estado
/// de cada usuario (vigente 24 h). Al tocar abre StoriesPage.
class StoriesStrip extends StatelessWidget {
  const StoriesStrip(
      {super.key, required this.currentUserId, required this.currentNickname});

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
          .where('expiresAt',
              isGreaterThan: DateTime.now().millisecondsSinceEpoch)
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
                initial: currentNickname.isNotEmpty
                    ? currentNickname[0].toUpperCase()
                    : '+',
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
      {required String label,
      required String initial,
      required bool hasStory}) {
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
                  color:
                      hasStory ? ColorConstants.themeColor : Colors.transparent,
                  width: 2.5,
                ),
              ),
              child: CircleAvatar(
                radius: 26,
                backgroundColor: ColorConstants.policeBlue,
                child: Text(initial,
                    style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 18)),
              ),
            ),
            const SizedBox(height: 4),
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12)),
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
        unread: ((data['unreadCounts'] as Map?)?[_currentUserId] as num?)
                ?.toInt() ??
            0,
      ));
    }

    final q = _query.trim().toLowerCase();
    final filtered = entries.where((e) {
      // Los chats de orden no van en ninguna lista: solo se abren desde el botón Chat Temporal.
      if (e.isOrden) return false;
      if (q.isNotEmpty && !e.name.toLowerCase().contains(q)) return false;
      switch (_filter) {
        case _ChatFilter.todos:
          return !e.isTraspaso;
        case _ChatFilter.chats:
          return !e.isGroup && !e.isTraspaso;
        case _ChatFilter.grupos:
          return e.isGroup && !e.isTraspaso;
        case _ChatFilter.traspasos:
          return e.isTraspaso;
      }
    }).toList()
      ..sort((a, b) => b.lastTs.compareTo(a.lastTs));
    return filtered;
  }

  String _formatTime(int ts) {
    if (ts <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ts);
    final now = DateTime.now();
    final isToday =
        dt.year == now.year && dt.month == now.month && dt.day == now.day;
    final hm =
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    if (isToday) return hm;
    final yesterday = now.subtract(const Duration(days: 1));
    if (dt.year == yesterday.year &&
        dt.month == yesterday.month &&
        dt.day == yesterday.day) {
      return 'Ayer';
    }
    return '${dt.day}/${dt.month}';
  }

  void _openContacts() {
    Navigator.push(
        context, MaterialPageRoute(builder: (_) => const ContactsPage()));
  }

  void _open(_Entry e) {
    if (e.isGroup) {
      FirebaseFirestore.instance.collection('groups').doc(e.id).set({
        'unreadCounts': {_currentUserId: 0}
      }, SetOptions(merge: true)).catchError((_) => null);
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
              customGroupChatId:
                  e.groupChatId.contains('-') ? e.groupChatId : null,
            ),
          ),
        ),
      );
    }
  }

  static const _avatarBg = Color(0xFFDFE5E7);

  Widget _chip(String label, IconData icon, _ChatFilter value) {
    final selected = _filter == value;
    final fg = selected ? Colors.white : const Color(0xFF1FA45B);
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: selected ? const Color(0xFF1FA45B) : Colors.white,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? Colors.transparent : const Color(0xFFD1D7DB),
          ),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => setState(() => _filter = value),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: fg),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : ColorConstants.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _avatar(_Entry e) {
    final url = e.isGroup ? e.groupImage : e.avatar;
    final initial = e.name.isNotEmpty ? e.name[0].toUpperCase() : '?';
    final fallback = e.isGroup
        ? const Icon(Icons.group, color: Colors.white, size: 28)
        : Text(initial,
            style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 20));
    if (url.isNotEmpty) {
      return CircleAvatar(
        radius: 26,
        backgroundColor: _avatarBg,
        backgroundImage: NetworkImage(url),
        onBackgroundImageError: (_, __) {},
      );
    }
    return CircleAvatar(
      radius: 26,
      backgroundColor: e.isGroup ? const Color(0xFF1FA45B) : const Color(0xFF8696A0),
      child: fallback,
    );
  }

  Widget _row(_Entry e) {
    final hasUnread = e.unread > 0;
    final subtitle = e.lastMessage.isNotEmpty
        ? e.lastMessage
        : (e.isGroup && e.description.isNotEmpty ? e.description : '');
    return InkWell(
      onTap: () => _open(e),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          children: [
            _avatar(e),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          e.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: ColorConstants.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _formatTime(e.lastTs),
                        style: TextStyle(
                          fontSize: 12,
                          color: hasUnread
                              ? const Color(0xFF1FA45B)
                              : ColorConstants.textSecondary,
                          fontWeight:
                              hasUnread ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: hasUnread
                                ? ColorConstants.textPrimary
                                : ColorConstants.textSecondary,
                            fontWeight:
                                hasUnread ? FontWeight.w500 : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (hasUnread) ...[
                        const SizedBox(width: 8),
                        Container(
                          constraints: const BoxConstraints(minWidth: 22),
                          height: 22,
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          alignment: Alignment.center,
                          decoration: const BoxDecoration(
                            color: Color(0xFF1FA45B),
                            borderRadius: BorderRadius.all(Radius.circular(11)),
                          ),
                          child: Text(
                            e.unread > 99 ? '99+' : '${e.unread}',
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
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

    return Container(
      color: Colors.white,
      child: Stack(
        children: [
          CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F3),
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: TextField(
                          onChanged: (v) => setState(() => _query = v),
                          style: const TextStyle(fontSize: 15),
                          decoration: const InputDecoration(
                            hintText: 'Buscar chats, grupos o personas...',
                            hintStyle:
                                TextStyle(color: ColorConstants.textSecondary),
                            prefixIcon: Icon(Icons.search,
                                color: ColorConstants.textSecondary),
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(vertical: 11),
                          ),
                        ),
                      ),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                      child: Row(
                        children: [
                          _chip('Todos', Icons.apps_rounded, _ChatFilter.todos),
                          _chip('Chats', Icons.chat_bubble_outline_rounded, _ChatFilter.chats),
                          _chip('Grupos', Icons.groups_rounded, _ChatFilter.grupos),
                          _chip('Traspasos', Icons.swap_horiz_rounded, _ChatFilter.traspasos),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (loading)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: CircularProgressIndicator(
                        color: ColorConstants.themeColor),
                  ),
                )
              else if (entries.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Text('Sin conversaciones.',
                        style: TextStyle(color: ColorConstants.textSecondary)),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.only(bottom: 90),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (_, i) => Column(
                        children: [
                          _row(entries[i]),
                          if (i < entries.length - 1)
                            const Divider(
                              height: 1,
                              thickness: 0.5,
                              indent: 84,
                              color: Color(0xFFE9EDEF),
                            ),
                        ],
                      ),
                      childCount: entries.length,
                    ),
                  ),
                ),
            ],
          ),
          Positioned(
            right: 16,
            bottom: 16,
            child: SizedBox(
              width: 56,
              height: 56,
              child: FloatingActionButton(
                elevation: 3,
                backgroundColor: const Color(0xFF1FA45B),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18)),
                onPressed: _openContacts,
                child: const Icon(Icons.chat_bubble_rounded,
                    color: Colors.white, size: 24),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
