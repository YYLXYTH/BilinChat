import 'package:flutter/material.dart';

import '../theme.dart';

/// Builds the individual badge chips (title, role, level) so callers can place
/// them as direct children of an existing [Wrap] instead of nesting a
/// full-width [Wrap] inside it.
List<Widget> buildMemberBadgeChips(
  BuildContext context, {
  String role = '',
  int level = 0,
  String title = '',
}) {
  final c = FlatColors.of(context);
  final chips = <Widget>[];
  final t = title.trim();
  if (t.isNotEmpty) {
    chips.add(_BadgeChip(
      text: t,
      fg: c.accent,
      bg: c.accentSoft,
      border: Colors.transparent,
    ));
  }
  if (role == 'owner') {
    chips.add(_BadgeChip(
      text: '群主',
      fg: c.accent,
      bg: c.accentSoft2,
      border: Colors.transparent,
    ));
  } else if (role == 'admin') {
    chips.add(_BadgeChip(
      text: '管理员',
      fg: c.accent,
      bg: c.accentSoft,
      border: Colors.transparent,
    ));
  }
  if (level > 0) {
    chips.add(_BadgeChip(
      text: 'LV$level',
      fg: c.textSecondary,
      bg: c.bgInput,
      border: c.borderSubtle,
    ));
  }
  return chips;
}

/// Port of components/chat/MemberBadges.vue (title, role, level chips).
class MemberBadges extends StatelessWidget {
  const MemberBadges({
    super.key,
    this.role = '',
    this.level = 0,
    this.title = '',
  });

  final String role;
  final int level;
  final String title;

  @override
  Widget build(BuildContext context) {
    final chips = buildMemberBadgeChips(
      context,
      role: role,
      level: level,
      title: title,
    );
    if (chips.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      child: IntrinsicWidth(
        child: Wrap(
          spacing: 4,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: chips,
        ),
      ),
    );
  }
}

class _BadgeChip extends StatelessWidget {
  const _BadgeChip({
    required this.text,
    required this.fg,
    required this.bg,
    required this.border,
  });

  final String text;
  final Color fg;
  final Color bg;
  final Color border;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: border == Colors.transparent ? null : Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: fg,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}
