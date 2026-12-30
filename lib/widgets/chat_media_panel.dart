import 'package:flutter/material.dart';
import 'sticker_picker.dart';
import 'whatsapp_emoji_picker.dart';

/// Panel inferior del chat con pestañas tipo WhatsApp: emojis y stickers.
class ChatMediaPanel extends StatefulWidget {
  final int initialTab;
  final ValueChanged<String> onEmojiSelected;
  final ValueChanged<String> onStickerSelected;

  const ChatMediaPanel({
    super.key,
    this.initialTab = 0,
    required this.onEmojiSelected,
    required this.onStickerSelected,
  });

  @override
  State<ChatMediaPanel> createState() => _ChatMediaPanelState();
}

class _ChatMediaPanelState extends State<ChatMediaPanel> {
  static const double _contentHeight = 312;
  static const double _tabBarHeight = 48;

  late int _tab = widget.initialTab;

  static const _tabs = <(IconData, String)>[
    (Icons.emoji_emotions_outlined, 'Emojis'),
    (Icons.sticky_note_2_outlined, 'Stickers'),
  ];

  @override
  Widget build(BuildContext context) {
    final Widget content = switch (_tab) {
      0 => WhatsAppEmojiPicker(
          height: _contentHeight,
          onEmojiSelected: widget.onEmojiSelected,
        ),
      _ => StickerPicker(
          height: _contentHeight,
          onStickerSelected: widget.onStickerSelected,
        ),
    };

    return Container(
      height: _contentHeight + _tabBarHeight,
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Colors.grey.shade300)),
      ),
      child: Column(
        children: [
          SizedBox(
            height: _contentHeight,
            child: ClipRect(child: content),
          ),
          Container(
            height: _tabBarHeight,
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              border: Border(top: BorderSide(color: Colors.grey.shade300)),
            ),
            child: Row(
              children: List.generate(_tabs.length, (i) {
                final selected = i == _tab;
                final (icon, label) = _tabs[i];
                return Expanded(
                  child: InkWell(
                    onTap: () => setState(() => _tab = i),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(icon, size: 22,
                            color: selected ? const Color(0xFF128C7E) : Colors.grey.shade600),
                        Container(
                          margin: const EdgeInsets.only(top: 2),
                          height: 2,
                          width: 28,
                          color: selected ? const Color(0xFF128C7E) : Colors.transparent,
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ),
          ),
        ],
      ),
    );
  }
}
