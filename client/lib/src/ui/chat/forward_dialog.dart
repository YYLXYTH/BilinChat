import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';
import 'shell_widgets.dart';

/// Modal target picker used by single / merged forwarding.
class ForwardTargetDialog extends StatefulWidget {
  const ForwardTargetDialog({
    super.key,
    required this.controller,
    this.title = '转发到',
  });

  final AppController controller;
  final String title;

  static Future<Room?> show(
    BuildContext context,
    AppController controller, {
    String title = '转发到',
  }) {
    return showDialog<Room>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (_) => ForwardTargetDialog(controller: controller, title: title),
    );
  }

  @override
  State<ForwardTargetDialog> createState() => _ForwardTargetDialogState();
}

class _ForwardTargetDialogState extends State<ForwardTargetDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _sendable(Room r) => r.kind == 'dm' || r.isMember;

  bool _matches(Room r, String q) {
    if (q.isEmpty) return true;
    final hay = <String>[
      r.displayTitle,
      r.name,
      r.description,
      r.otherUser?.displayName ?? '',
      r.otherUser?.username ?? '',
    ].join(' ').toLowerCase();
    return hay.contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final controller = widget.controller;
    final query = _query.trim().toLowerCase();
    return ShellModalFrame(
      title: widget.title,
      width: 440,
      onClose: () => Navigator.of(context).maybePop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          UiButton(
            label: '取消',
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final rooms = controller.rooms
              .where((r) => _matches(r, query))
              .toList(growable: false);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ShellSearchField(
                controller: _searchCtrl,
                hint: '搜索群组或联系人',
                onChanged: (value) => setState(() => _query = value),
                showClear: _query.isNotEmpty,
                onClear: () {
                  _searchCtrl.clear();
                  setState(() => _query = '');
                },
              ),
              const SizedBox(height: 12),
              if (rooms.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.search_off_rounded,
                        size: 30,
                        color: c.textMuted,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        query.isEmpty ? '暂无可转发的会话' : '没有找到匹配的会话',
                        style: TextStyle(
                          fontSize: 13,
                          color: c.textMuted,
                        ),
                      ),
                    ],
                  ),
                )
              else
                ...rooms.map((room) => _TargetTile(
                      room: room,
                      controller: controller,
                      enabled: _sendable(room),
                      onTap: () => Navigator.of(context).pop(room),
                    )),
            ],
          );
        },
      ),
    );
  }
}

class _TargetTile extends StatefulWidget {
  const _TargetTile({
    required this.room,
    required this.controller,
    required this.enabled,
    required this.onTap,
  });

  final Room room;
  final AppController controller;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_TargetTile> createState() => _TargetTileState();
}

class _TargetTileState extends State<_TargetTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final room = widget.room;
    final isDm = room.kind == 'dm';
    final enabled = widget.enabled;
    final avatarSrc = isDm && room.otherUser != null
        ? shellAbsUrl(widget.controller, room.otherUser!.avatarUrl)
        : shellAbsUrl(widget.controller, room.avatarUrl);
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          margin: const EdgeInsets.only(bottom: 4),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: _hover && enabled ? c.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: _hover && enabled ? c.border : Colors.transparent,
            ),
          ),
          child: Opacity(
            opacity: enabled ? 1 : 0.45,
            child: Row(
              children: [
                UiAvatar(
                  fallback: room.displayTitle,
                  src: avatarSrc,
                  width: 38,
                  height: 38,
                  borderRadius: 11,
                  fontSize: 13,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        room.displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                          color: c.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        enabled
                            ? (isDm
                                ? '私信'
                                : '群组 · ${room.memberCount} 人')
                            : '尚未加入该群组',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.3,
                          color: c.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                UiBadge(
                  text: isDm ? '私信' : '群组',
                  variant: isDm
                      ? UiBadgeVariant.secondary
                      : UiBadgeVariant.defaultVariant,
                ),
                if (enabled) ...[
                  const SizedBox(width: 6),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: _hover ? c.accent : c.textMuted,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
