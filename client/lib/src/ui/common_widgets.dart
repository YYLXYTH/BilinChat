import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// Whether the current platform uses compact desktop pointer metrics.
/// Mobile platforms use larger minimum touch targets (>= 44dp).
bool uiIsDesktopPlatform() {
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
      return true;
    case TargetPlatform.android:
    case TargetPlatform.iOS:
    case TargetPlatform.fuchsia:
      return false;
  }
}

/// Keyboard shortcuts shared by custom interactive widgets: Enter and Space
/// activate the focused control, matching native button behavior.
const Map<ShortcutActivator, Intent> uiActivateShortcuts = {
  SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
};

/// Builds the [Actions] map consumed by [FocusableActionDetector].
Map<Type, Action<Intent>> uiActivateActions(VoidCallback? onActivate) {
  if (onActivate == null) return const <Type, Action<Intent>>{};
  return <Type, Action<Intent>>{
    ActivateIntent: CallbackAction<ActivateIntent>(
      onInvoke: (_) {
        onActivate();
        return null;
      },
    ),
    ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
      onInvoke: (_) {
        onActivate();
        return null;
      },
    ),
  };
}

/// Draws a high-contrast keyboard focus ring above [child] when [focused].
class UiFocusRing extends StatelessWidget {
  const UiFocusRing({
    super.key,
    required this.focused,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(8)),
    this.width = 2,
  });

  final bool focused;
  final Widget child;
  final BorderRadiusGeometry borderRadius;
  final double width;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      foregroundDecoration: focused
          ? BoxDecoration(
              borderRadius: borderRadius,
              border: Border.all(color: c.accent, width: width),
            )
          : const BoxDecoration(),
      child: child,
    );
  }
}

/// Reusable accessible pressable surface.
///
/// * Keyboard focusable, activated with Enter / Space.
/// * Exposes button / toggled state to screen readers.
/// * Draws a focus ring and hover / focus background.
/// * Enforces a 48dp minimum hit target on mobile (>= 44dp requirement).
class UiPressable extends StatefulWidget {
  const UiPressable({
    super.key,
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.semanticLabel,
    this.tooltip = '',
    this.borderRadius = 8,
    this.mobileMinExtent = 48,
    this.desktopMinExtent = 0,
    this.padding = EdgeInsets.zero,
    this.backgroundColor,
    this.hoverColor,
    this.focusColor,
    this.selected = false,
    this.toggled,
    this.focusNode,
    this.autofocus = false,
    this.enabled = true,
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget child;
  final String? semanticLabel;
  final String tooltip;
  final double borderRadius;
  final double mobileMinExtent;
  final double desktopMinExtent;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;
  final Color? hoverColor;
  final Color? focusColor;
  final bool selected;
  final bool? toggled;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool enabled;

  @override
  State<UiPressable> createState() => _UiPressableState();
}

class _UiPressableState extends State<UiPressable> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final active = widget.enabled &&
        (widget.onTap != null || widget.onLongPress != null);
    final isDesktop = uiIsDesktopPlatform();
    final extent = math.max(
      isDesktop ? widget.desktopMinExtent : widget.mobileMinExtent,
      0.0,
    );
    final radius = BorderRadius.circular(widget.borderRadius);
    final Color bg = !active
        ? Colors.transparent
        : _focused
            ? (widget.focusColor ?? c.accent.withValues(alpha: 0.12))
            : _hovered
                ? (widget.hoverColor ?? c.bgHover)
                : (widget.backgroundColor ?? Colors.transparent);

    Widget result = FocusableActionDetector(
      enabled: active,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      mouseCursor:
          active ? SystemMouseCursors.click : SystemMouseCursors.basic,
      shortcuts: uiActivateShortcuts,
      actions: uiActivateActions(active ? widget.onTap : null),
      onShowFocusHighlight: (value) => setState(() => _focused = value),
      onShowHoverHighlight: (value) => setState(() => _hovered = value),
      child: Semantics(
        button: true,
        enabled: active,
        selected: widget.selected ? true : null,
        toggled: widget.toggled,
        label: widget.semanticLabel,
        onTap: active ? widget.onTap : null,
        excludeSemantics: widget.semanticLabel != null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: active ? widget.onTap : null,
          onLongPress: active ? widget.onLongPress : null,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: extent, minHeight: extent),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: widget.padding,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: bg, borderRadius: radius),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
    result = UiFocusRing(
      focused: _focused,
      borderRadius: radius,
      child: result,
    );
    if (widget.tooltip.isNotEmpty) {
      result = Tooltip(message: widget.tooltip, child: result);
    }
    return result;
  }
}

/// Accessible square icon button built on [UiPressable]: keyboard focus ring,
/// screen-reader label from [tooltip], and a >= 44dp mobile touch target.
class UiIconButton extends StatelessWidget {
  const UiIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip = '',
    this.size = 36,
    this.iconSize = 18,
    this.color,
    this.active = false,
    this.badge = false,
    this.focusNode,
    this.autofocus = false,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String tooltip;
  final double size;
  final double iconSize;
  final Color? color;
  final bool active;
  final bool badge;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final enabled = onPressed != null;
    final fg = active ? (color ?? c.accent) : (color ?? c.textSecondary);
    return UiPressable(
      onTap: onPressed,
      semanticLabel: tooltip.isNotEmpty ? tooltip : null,
      tooltip: tooltip,
      borderRadius: 9,
      mobileMinExtent: 44,
      desktopMinExtent: 0,
      backgroundColor: active ? c.accentSoft : null,
      hoverColor: active ? c.accentSoft : c.bgHover,
      focusColor: c.accent.withValues(alpha: 0.14),
      focusNode: focusNode,
      autofocus: autofocus,
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              Icon(icon, size: iconSize, color: enabled ? fg : c.textSecondary),
              if (badge)
                Positioned(
                  right: -2,
                  top: -1,
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: c.dangerFill,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Rounded-square avatar with 2-char initials and a deterministic tone.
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
    final s = String.fromCharCodes(take).toUpperCase();
    return s.isEmpty ? '?' : s;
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
    final url = src.trim();
    // Load the full-resolution image without a tiny memCacheWidth: on desktop
    // DPR scaling this keeps avatars crisp and avoids the disk-cache failures
    // seen with cached_network_image on Windows/Linux.
    final inner = url.isNotEmpty
        ? Image.network(
            url,
            width: width,
            height: height,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            loadingBuilder: (context, child, progress) =>
                progress == null ? child : fallback,
            errorBuilder: (context, error, stack) => fallback,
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

/// Material 3 button mapped from the app's button variants.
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
    this.semanticLabel = '',
    this.focusNode,
    this.autofocus = false,
  });

  final VoidCallback? onPressed;
  final String label;
  final IconData? icon;
  final UiButtonVariant variant;
  final UiButtonSize size;
  final bool expanded;
  final String tooltip;
  final bool loading;

  /// Optional height / radius / font-size overrides.
  final double? height;
  final double? borderRadius;
  final double? fontSize;

  /// Optional screen-reader label (falls back to [tooltip] / [label]).
  final String semanticLabel;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  State<UiButton> createState() => _UiButtonState();
}

class _UiButtonState extends State<UiButton> {
  FocusNode? _ownedFocusNode;
  bool _focused = false;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void dispose() {
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = FlatColors.of(context);
    final isDesktop = uiIsDesktopPlatform();
    final minTouch = isDesktop ? 36.0 : 48.0;
    final isSmall =
        widget.size == UiButtonSize.small ||
        widget.size == UiButtonSize.iconSmall;
    final isIcon =
        widget.size == UiButtonSize.icon ||
        widget.size == UiButtonSize.iconSmall;
    final baseHeight = isDesktop ? (isSmall ? 32.0 : 36.0) : 48.0;
    final height = widget.height == null
        ? baseHeight
        : (isDesktop
              ? widget.height!
              : math.max(widget.height!, minTouch));
    final side = isIcon ? height : null;
    final radius = widget.borderRadius ?? (isDesktop ? 8.0 : 20.0);
    final textSize = widget.fontSize ?? (isSmall ? 13.0 : 14.0);
    final enabled = widget.onPressed != null && !widget.loading;

    final labelStyle = theme.textTheme.labelLarge?.copyWith(
      fontSize: textSize,
      fontWeight: FontWeight.w600,
      height: 1.1,
    );

    final overrides = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(0, height)),
      fixedSize: side == null ? null : WidgetStatePropertyAll(Size.square(side)),
      padding: WidgetStatePropertyAll(
        isIcon
            ? EdgeInsets.zero
            : EdgeInsets.symmetric(
                horizontal: isDesktop ? (isSmall ? 12.0 : 14.0) : 20.0,
              ),
      ),
      textStyle: WidgetStatePropertyAll(labelStyle),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      ),
    );

    final Widget spinner = SizedBox(
      width: isSmall ? 14 : 16,
      height: isSmall ? 14 : 16,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: widget.variant == UiButtonVariant.primary
            ? Colors.white
            : (widget.variant == UiButtonVariant.destructive
                  ? c.danger
                  : c.accent),
      ),
    );

    final Widget content = widget.loading
        ? spinner
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: isSmall ? 16 : 18),
                if (widget.label.isNotEmpty) const SizedBox(width: 6),
              ],
              if (widget.label.isNotEmpty)
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: textSize,
                      fontWeight: FontWeight.w600,
                      height: 1.1,
                    ),
                  ),
                ),
            ],
          );

    final VoidCallback? onPressed = enabled ? widget.onPressed : null;
    void handleFocus(bool value) {
      if (mounted) setState(() => _focused = value);
    }

    final Widget button;
    switch (widget.variant) {
      case UiButtonVariant.primary:
        button = FilledButton(
          onPressed: onPressed,
          focusNode: _focusNode,
          autofocus: widget.autofocus,
          onFocusChange: handleFocus,
          style: theme.filledButtonTheme.style?.merge(overrides) ?? overrides,
          child: content,
        );
        break;
      case UiButtonVariant.secondary:
        button = OutlinedButton(
          onPressed: onPressed,
          focusNode: _focusNode,
          autofocus: widget.autofocus,
          onFocusChange: handleFocus,
          style: theme.outlinedButtonTheme.style?.merge(overrides) ?? overrides,
          child: content,
        );
        break;
      case UiButtonVariant.ghost:
        button = TextButton(
          onPressed: onPressed,
          focusNode: _focusNode,
          autofocus: widget.autofocus,
          onFocusChange: handleFocus,
          style: theme.textButtonTheme.style?.merge(overrides) ?? overrides,
          child: content,
        );
        break;
      case UiButtonVariant.destructive:
        final destructiveStyle = ButtonStyle(
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return c.danger.withValues(alpha: 0.38);
            }
            return c.danger;
          }),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return Colors.transparent;
            }
            if (states.contains(WidgetState.pressed)) return c.dangerSoft;
            if (states.contains(WidgetState.hovered)) {
              return c.dangerSoft.withValues(alpha: 0.6);
            }
            return Colors.transparent;
          }),
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return BorderSide(color: c.danger.withValues(alpha: 0.3));
            }
            return BorderSide(color: c.danger.withValues(alpha: 0.7));
          }),
          elevation: const WidgetStatePropertyAll(0),
        ).merge(overrides);
        button = OutlinedButton(
          onPressed: onPressed,
          focusNode: _focusNode,
          autofocus: widget.autofocus,
          onFocusChange: handleFocus,
          style: destructiveStyle,
          child: content,
        );
        break;
    }

    Widget result = UiFocusRing(
      focused: _focused,
      borderRadius: BorderRadius.circular(radius),
      child: button,
    );
    final semantic = widget.semanticLabel.trim().isNotEmpty
        ? widget.semanticLabel.trim()
        : (widget.label.trim().isEmpty ? widget.tooltip.trim() : '');
    if (semantic.isNotEmpty) {
      result = Semantics(
        label: semantic,
        button: true,
        enabled: enabled,
        onTap: onPressed,
        excludeSemantics: true,
        child: result,
      );
    }
    if (widget.tooltip.isNotEmpty) {
      result = Tooltip(message: widget.tooltip, child: result);
    }
    if (widget.expanded) {
      return SizedBox(width: double.infinity, child: result);
    }
    return result;
  }
}

/// Small tonal status badge.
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
        borderRadius: BorderRadius.circular(8),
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

/// Labeled field: label above its control.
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

/// Error banner.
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

/// Success / status banner.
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

/// Material 3 switch wrapper.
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
    return MergeSemantics(
      child: Semantics(
        label: semanticLabel,
        child: Switch(
          value: value,
          onChanged: onChanged,
          activeThumbColor: activeColor,
          activeTrackColor: activeColor,
        ),
      ),
    );
  }
}

/// Unread count pill.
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

/// Date / byte-size formatters.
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

/// Accessible confirmation dialog. Resolves to true only when the confirm
/// action is chosen. When [danger] is true the confirm button uses the
/// destructive style and a warning icon is shown.
Future<bool> showUiConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool danger = false,
  bool barrierDismissible = true,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (ctx) {
      final c = FlatColors.of(ctx);
      return AlertDialog(
        backgroundColor: c.bgElevated,
        surfaceTintColor: Colors.transparent,
        titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 8),
        contentPadding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
        actionsPadding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
        title: Row(
          children: [
            if (danger) ...[
              Icon(Icons.warning_amber_rounded, color: c.danger, size: 20),
              const SizedBox(width: 8),
            ],
            Expanded(child: Text(title)),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Text(
            message,
            style: TextStyle(
              color: c.textSecondary,
              fontSize: 14,
              height: 1.55,
            ),
          ),
        ),
        actions: [
          UiButton(
            label: cancelLabel,
            variant: UiButtonVariant.secondary,
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          const SizedBox(width: 8),
          UiButton(
            label: confirmLabel,
            variant:
                danger ? UiButtonVariant.destructive : UiButtonVariant.primary,
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      );
    },
  );
  return result == true;
}

/// Convenience wrapper for destructive confirmations (delete / revoke / etc.).
Future<bool> showUiDangerConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '删除',
  String cancelLabel = '取消',
}) =>
    showUiConfirmDialog(
      context,
      title: title,
      message: message,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
      danger: true,
    );
