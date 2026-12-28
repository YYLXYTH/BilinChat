import 'package:flutter/material.dart';

import 'theme.dart';

/// Port of components/ui/Avatar.vue: rounded square, 2-char initials, hash*31 tone.
class UiAvatar extends StatelessWidget {
  const UiAvatar({
    super.key,
    required this.fallback,
    this.src = '',
    this.width = 40,
    this.height = 40,
    this.borderRadius = 11,
    this.fontSize = 14,
  });

  factory UiAvatar.size(
    String fallback, {
    String src = '',
    Key? key,
    double size = 40,
    double radius = 11,
  }) =>
      UiAvatar(
        key: key,
        fallback: fallback,
        src: src,
        width: size,
        height: size,
        borderRadius: radius,
        fontSize: size <= 32
            ? 12
            : size >= 76
                ? 25
                : size >= 58
                    ? 18
                    : size >= 44
                        ? 15
                        : 14,
      );

  final String fallback;
  final String src;
  final double width;
  final double height;
  final double borderRadius;
  final double fontSize;

  int _toneIndex() {
    final text = fallback.trim().isEmpty ? '?' : fallback.trim();
    var hash = 0;
    for (final unit in text.codeUnits) {
      hash = (hash * 31 + unit) & 0xffffffff;
    }
    return hash % 6;
  }

  String get _initials {
    final t = fallback.trim().isEmpty ? '?' : fallback.trim();
    final runes = t.runes.toList();
    final take = runes.take(2).toList();
    final s = String.fromCharCodes(take);
    // Web uses toUpperCase() on the first 2 code units.
    return s.toUpperCase().isEmpty ? '?' : s.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final tone = avatarTone(_toneIndex(), c.isDark);
    final radius = BorderRadius.circular(borderRadius);
    final fallback = Container(
      color: tone[0],
      alignment: Alignment.center,
      child: Text(
        _initials,
        style: TextStyle(
          color: tone[1],
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          height: 1,
          letterSpacing: 0.2,
        ),
      ),
    );
    final inner = src.isNotEmpty
        ? Image.network(
            src,
            width: width,
            height: height,
            cacheWidth: (width * MediaQuery.devicePixelRatioOf(context))
                .round(),
            fit: BoxFit.cover,
            errorBuilder: (context, error, stack) => fallback,
            loadingBuilder: (context, child, progress) =>
                progress == null ? child : fallback,
          )
        : fallback;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(color: tone[0], borderRadius: radius),
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: c.avatarRing, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: inner,
    );
  }
}

enum UiButtonVariant { primary, secondary, ghost, destructive }

enum UiButtonSize { normal, small, icon, iconSmall }

/// Port of components/ui/Button.vue (flat, 10px radius, 38/32px heights).
class UiButton extends StatefulWidget {
  const UiButton({
    super.key,
    required this.onPressed,
    required this.label,
    this.icon,
    this.variant = UiButtonVariant.primary,
    this.size = UiButtonSize.normal,
    this.expanded = false,
    this.tooltip = '',
    this.loading = false,
    this.height,
    this.borderRadius,
    this.fontSize,
  });

  final VoidCallback? onPressed;
  final String label;
  final IconData? icon;
  final UiButtonVariant variant;
  final UiButtonSize size;
  final bool expanded;
  final String tooltip;
  final bool loading;

  /// Optional overrides (auth-form buttons use 42px / 11px / 14.5px on Web).
  final double? height;
  final double? borderRadius;
  final double? fontSize;

  @override
  State<UiButton> createState() => _UiButtonState();
}

class _UiButtonState extends State<UiButton> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final isSmall = widget.size == UiButtonSize.small ||
        widget.size == UiButtonSize.iconSmall;
    final isIcon =
        widget.size == UiButtonSize.icon || widget.size == UiButtonSize.iconSmall;
    final height = widget.height ?? (isSmall ? 32.0 : 38.0);
    final radius = widget.borderRadius ?? (isSmall ? 8.0 : 10.0);
    final textSize = widget.fontSize ?? (isSmall ? 13.0 : 14.0);
    final enabled = widget.onPressed != null && !widget.loading;

    Color bg = Colors.transparent;
    Color fg = c.textSecondary;
    Color borderColor = Colors.transparent;

    switch (widget.variant) {
      case UiButtonVariant.primary:
        bg = c.accentFill;
        fg = Colors.white;
        borderColor = c.accentFill;
        if (_hover && enabled) {
          bg = c.accentFillHover;
          borderColor = c.accentFillHover;
        }
        if (_down && enabled) {
          bg = c.accentFillActive;
          borderColor = c.accentFillActive;
        }
        break;
      case UiButtonVariant.secondary:
        bg = _hover && enabled ? c.bgHover : c.bgSurface;
        if (_down && enabled) bg = c.bgActive;
        fg = c.textPrimary;
        borderColor = _hover && enabled ? c.borderStrong : c.border;
        break;
      case UiButtonVariant.ghost:
        bg = _hover && enabled ? c.bgHover : Colors.transparent;
        if (_down && enabled) bg = c.bgActive;
        fg = _hover && enabled ? c.textPrimary : c.textSecondary;
        break;
      case UiButtonVariant.destructive:
        bg = _hover && enabled ? c.dangerSoft : Colors.transparent;
        fg = c.danger;
        borderColor = c.danger;
        break;
    }

    Widget child = widget.loading
        ? SizedBox(
            width: isSmall ? 14 : 16,
            height: isSmall ? 14 : 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: fg),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: isSmall ? 15 : 18, color: fg),
                if (widget.label.isNotEmpty) const SizedBox(width: 6),
              ],
              if (widget.label.isNotEmpty)
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: textSize,
                      fontWeight: FontWeight.w600,
                      height: 1,
                    ),
                  ),
                ),
            ],
          );

    final button = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _down = false;
      }),
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapUp: enabled ? (_) => setState(() => _down = false) : null,
        onTapCancel: enabled ? () => setState(() => _down = false) : null,
        onTap: enabled ? widget.onPressed : null,
        child: Opacity(
          opacity: enabled ? 1 : 0.55,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            height: height,
            width: isIcon ? (isSmall ? 32.0 : 38.0) : null,
            constraints: isIcon ? null : BoxConstraints(minWidth: height),
            padding: isIcon
                ? EdgeInsets.zero
                : EdgeInsets.symmetric(horizontal: isSmall ? 12 : 16),
            decoration: BoxDecoration(
              color: bg,
              border: Border.all(color: borderColor),
              borderRadius: BorderRadius.circular(radius),
            ),
            alignment: Alignment.center,
            transform: _down ? Matrix4.translationValues(0, 1, 0) : null,
            child: child,
          ),
        ),
      ),
    );

    if (widget.tooltip.isNotEmpty) {
      child = Tooltip(message: widget.tooltip, child: button);
    } else {
      child = button;
    }
    if (widget.expanded) {
      return SizedBox(width: double.infinity, child: child);
    }
    return child;
  }
}

/// Port of components/ui/Badge.vue.
class UiBadge extends StatelessWidget {
  const UiBadge({
    super.key,
    required this.text,
    this.variant = UiBadgeVariant.defaultVariant,
  });

  final String text;
  final UiBadgeVariant variant;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    Color bg, fg;
    switch (variant) {
      case UiBadgeVariant.defaultVariant:
        bg = c.accentSoft;
        fg = c.accent;
        break;
      case UiBadgeVariant.secondary:
        bg = c.bgHover;
        fg = c.textSecondary;
        break;
      case UiBadgeVariant.success:
        bg = c.successSoft;
        fg = c.success;
        break;
      case UiBadgeVariant.warning:
        bg = c.warningSoft;
        fg = c.warning;
        break;
      case UiBadgeVariant.danger:
        bg = c.dangerSoft;
        fg = c.danger;
        break;
    }
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      alignment: Alignment.center,
      child: Text(
        text,
        maxLines: 1,
        style: TextStyle(
          color: fg,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          height: 1,
        ),
      ),
    );
  }
}

enum UiBadgeVariant { defaultVariant, secondary, success, warning, danger }

/// Labeled field (.field: label span + control stacked with 5px gap).
class UiField extends StatelessWidget {
  const UiField({
    super.key,
    required this.label,
    required this.child,
    this.labelSize = 13,
  });

  final String label;
  final Widget child;
  final double labelSize;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            color: c.textSecondary,
            fontSize: labelSize,
            fontWeight: FontWeight.w600,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 6),
        child,
      ],
    );
  }
}

/// Error banner matching .error-text.
class UiErrorText extends StatelessWidget {
  const UiErrorText(this.text, {super.key, this.centered = false});

  final String text;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: c.dangerSoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment:
            centered ? MainAxisAlignment.center : MainAxisAlignment.start,
        children: [
          if (!centered) ...[
            Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.only(top: 6),
              decoration: BoxDecoration(
                color: c.danger,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(
              text,
              textAlign: centered ? TextAlign.center : TextAlign.start,
              style: TextStyle(
                color: c.danger,
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Success / status banner matching `.admin-info` / `.settings-info`.
class UiInfoBanner extends StatelessWidget {
  const UiInfoBanner(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: c.successSoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.check, size: 15, color: c.success),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: c.success,
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Flat pill switch matching Web `.setting-switch` (46x28, 20px thumb).
class UiSwitch extends StatelessWidget {
  const UiSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeColor,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? activeColor;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final enabled = onChanged != null;
    final onColor = activeColor ?? c.accentFill;
    final track = value ? onColor : c.bgInput;
    final outline = value ? onColor : c.border;
    final control = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => onChanged!(!value) : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          width: 46,
          height: 28,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: track,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: outline),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutBack,
            alignment:
                value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: value ? Colors.white : c.bgSurface,
                shape: BoxShape.circle,
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x40000000),
                    blurRadius: 2,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      toggled: value,
      enabled: enabled,
      label: semanticLabel,
      child: Opacity(opacity: enabled ? 1 : 0.5, child: control),
    );
  }
}

/// Unread pill from ConversationItem.vue.
class UiUnreadPill extends StatelessWidget {
  const UiUnreadPill(this.count, {super.key});

  final int count;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 20),
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: c.dangerFill,
        borderRadius: BorderRadius.circular(10),
      ),
      alignment: Alignment.center,
      child: Text(
        count > 99 ? '99+' : '$count',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          height: 1,
        ),
      ),
    );
  }
}

/// Formatters ported from MessageList.vue / useChatSidebar.js.
DateTime? validDate(String? value) {
  if (value == null || value.isEmpty) return null;
  final parsed = DateTime.tryParse(value);
  return parsed?.toLocal();
}

String _pad(int n) => n.toString().padLeft(2, '0');

String formatFullTime(String? iso) {
  final date = validDate(iso);
  if (date == null) return '';
  return '${_pad(date.hour)}:${_pad(date.minute)}';
}

String formatListTime(String? iso) {
  final date = validDate(iso);
  if (date == null) return '';
  final now = DateTime.now();
  final startToday = DateTime(now.year, now.month, now.day);
  final startDate = DateTime(date.year, date.month, date.day);
  final diff = startToday.difference(startDate).inDays;
  if (diff == 0) return '${_pad(date.hour)}:${_pad(date.minute)}';
  if (diff == 1) return '昨天';
  if (date.year == now.year) return '${date.month}/${date.day}';
  return '${date.year}/${date.month}/${date.day}';
}

String formatDateLabel(String? iso) {
  final date = validDate(iso);
  if (date == null) return '';
  final now = DateTime.now();
  final startToday = DateTime(now.year, now.month, now.day);
  final startDate = DateTime(date.year, date.month, date.day);
  final diff = startToday.difference(startDate).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (date.year == now.year) return '${date.month}月${date.day}日';
  return '${date.year}年${date.month}月${date.day}日';
}

String formatBytes(int? size) {
  final bytes = size ?? 0;
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(kb < 10 ? 1 : 0)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  return '${(mb / 1024).toStringAsFixed(2)} GB';
}

String formatAttachmentMeta(
  String? type,
  String? name,
  dynamic size,
) {
  final t = (type ?? '').toString();
  final n = (name ?? '').toString();
  String typeLabel = '';
  if (t.contains('/')) {
    typeLabel = t.split('/')[1].split('+')[0].toUpperCase();
    if (typeLabel.length > 10) typeLabel = typeLabel.substring(0, 10);
  } else {
    final dot = n.lastIndexOf('.');
    if (dot > 0) {
      typeLabel = n.substring(dot + 1).toUpperCase();
      if (typeLabel.length > 8) typeLabel = typeLabel.substring(0, 8);
    }
  }
  final sz = formatBytes(size is int ? size : int.tryParse('$size') ?? 0);
  return [typeLabel, sz].where((e) => e.isNotEmpty).join(' · ');
}

/// Kept for backwards compatibility with any external references.
class UserAvatar extends StatelessWidget {
  const UserAvatar({
    super.key,
    required this.name,
    this.avatarUrl = '',
    this.seed = 0,
    this.size = 40,
    this.isSquare = true,
  });

  final String name;
  final String avatarUrl;
  final int seed;
  final double size;
  final bool isSquare;

  @override
  Widget build(BuildContext context) => UiAvatar(
        fallback: name,
        src: avatarUrl,
        width: size,
        height: size,
        borderRadius: size * 0.27,
      );
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.title,
    this.subtitle = '',
    this.icon = Icons.chat_bubble_outline,
    this.action,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: c.accentSoft,
                borderRadius: BorderRadius.circular(26),
              ),
              child: Icon(icon, size: 38, color: c.accent),
            ),
            const SizedBox(height: 12),
            Text(title,
                style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w700)),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: Text(subtitle,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: c.textMuted, fontSize: 13.5, height: 1.65)),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 14), action!],
          ],
        ),
      ),
    );
  }
}

class SimpleSkeleton extends StatelessWidget {
  const SimpleSkeleton({super.key, this.itemCount = 5});

  final int itemCount;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Column(
      children: [
        for (var i = 0; i < itemCount; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              mainAxisAlignment: i % 3 == 0
                  ? MainAxisAlignment.end
                  : MainAxisAlignment.start,
              children: [
                if (i % 3 != 0)
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: c.bgSurface2,
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                const SizedBox(width: 10),
                Container(
                  width: 180 + (i * 23) % 90,
                  height: 38,
                  decoration: BoxDecoration(
                    color: c.bgSurface2,
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
