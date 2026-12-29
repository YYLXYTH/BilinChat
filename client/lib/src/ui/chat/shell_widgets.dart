import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';

/// Absolute URL helper shared by the chat shell widgets.
String shellAbsUrl(AppController controller, String url) {
  final raw = url.trim();
  if (raw.isEmpty) return '';
  if (raw.startsWith('http://') ||
      raw.startsWith('https://') ||
      raw.startsWith('data:') ||
      raw.startsWith('blob:')) {
    return raw;
  }
  final base = (controller.serverUrl ?? '').trim();
  if (base.isEmpty) return raw;
  try {
    return controller.api.absoluteUrl(raw);
  } catch (_) {
    return raw;
  }
}

/// Whether [url] points at an SVG resource, which Flutter's [Image] widget
/// cannot decode. Such site icons must fall back to the bundled brand mark.
bool shellIsSvgUrl(String url) {
  final lower = url.trim().toLowerCase();
  if (lower.isEmpty) return false;
  if (lower.startsWith('data:image/svg')) return true;
  final path = Uri.tryParse(lower)?.path ?? lower;
  return path.endsWith('.svg');
}

/// Resolves the configured site icon URL for raster rendering. Returns an
/// empty string when the bundled brand logo should be shown instead: the site
/// has no custom icon yet, or the configured icon is an SVG that native
/// [Image] widgets cannot paint.
String shellSiteIconUrl(AppController controller, String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || shellIsSvgUrl(trimmed)) return '';
  return shellAbsUrl(controller, trimmed);
}

/// Human readable error text for API / generic exceptions.
String shellErrText(Object error, {String fallback = '操作失败，请稍后重试'}) {
  if (error is ApiException) {
    final m = error.message.trim();
    return m.isEmpty ? fallback : m;
  }
  final raw = error.toString().replaceFirst('Exception: ', '').trim();
  return raw.isEmpty ? fallback : raw;
}

/// Flat toast via the app ScaffoldMessenger (no emoji, single line friendly).
void shellToast(BuildContext context, String message) {
  final clean = message.trim();
  if (clean.isEmpty || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(clean, maxLines: 3, overflow: TextOverflow.ellipsis),
        duration: const Duration(milliseconds: 2600),
      ),
    );
}

/// Runs [action] and reports thrown errors as a toast. Never rethrows.
Future<bool> shellGuard(
  BuildContext context,
  Future<void> Function() action, {
  String fallback = '操作失败，请稍后重试',
}) async {
  try {
    await action();
    return true;
  } catch (e) {
    if (context.mounted)
      shellToast(context, shellErrText(e, fallback: fallback));
    return false;
  }
}

/// Shared flat modal panel matching `.modal-panel` from chat.css.
class ShellModalFrame extends StatelessWidget {
  const ShellModalFrame({
    super.key,
    required this.title,
    required this.body,
    this.footer,
    this.width = 420,
    this.onClose,
    this.maxHeightFactor = 0.9,
    this.scrollable = true,
  });

  final String title;
  final Widget body;
  final Widget? footer;
  final double width;
  final VoidCallback? onClose;
  final double maxHeightFactor;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final maxH = MediaQuery.sizeOf(context).height * maxHeightFactor;
    final Widget content = scrollable
        ? SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: body,
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: body,
          );
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width, maxHeight: maxH),
        child: Material(
          color: c.bgElevated,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: c.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 10, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                    if (onClose != null)
                      ShellIconAction(
                        icon: Icons.close,
                        tooltip: '关闭',
                        onTap: onClose,
                        size: 30,
                        iconSize: 18,
                      ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 1, color: c.borderSubtle),
              Flexible(child: content),
              if (footer != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 18),
                  child: footer!,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Small 30-32px square icon button with hover/pressed feedback.
class ShellIconAction extends StatefulWidget {
  const ShellIconAction({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip = '',
    this.size = 32,
    this.iconSize = 18,
    this.color,
    this.active = false,
    this.badge = false,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final String tooltip;
  final double size;
  final double iconSize;
  final Color? color;
  final bool active;
  final bool badge;

  @override
  State<ShellIconAction> createState() => _ShellIconActionState();
}

class _ShellIconActionState extends State<ShellIconAction> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final enabled = widget.onTap != null;
    final fg = widget.active
        ? (widget.color ?? c.accent)
        : (widget.color ?? (_hover ? c.textPrimary : c.textSecondary));
    Widget child = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: widget.active
                ? c.accentSoft
                : (_hover && enabled ? c.bgHover : Colors.transparent),
            borderRadius: BorderRadius.circular(9),
          ),
          alignment: Alignment.center,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(widget.icon, size: widget.iconSize, color: fg),
              if (widget.badge)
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
    child = Opacity(opacity: enabled ? 1 : 0.45, child: child);
    if (widget.tooltip.isNotEmpty) {
      child = Tooltip(message: widget.tooltip, child: child);
    }
    return child;
  }
}

/// Flat search input (.rsp-search / .chat-sidebar__search).
class ShellSearchField extends StatelessWidget {
  const ShellSearchField({
    super.key,
    required this.controller,
    this.hint = '',
    this.onChanged,
    this.onSubmitted,
    this.onClear,
    this.showClear = false,
    this.focusNode,
    this.autofocus = false,
    this.height = 36,
    this.fontSize = 13,
    this.prefixIcon = Icons.search,
    this.textInputAction,
    this.onTap,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onClear;
  final bool showClear;
  final FocusNode? focusNode;
  final bool autofocus;
  final double height;
  final double fontSize;
  final IconData prefixIcon;
  final TextInputAction? textInputAction;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: c.border),
    );
    return SizedBox(
      height: height,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        onTap: onTap,
        textInputAction: textInputAction ?? TextInputAction.search,
        textAlignVertical: TextAlignVertical.center,
        style: TextStyle(fontSize: fontSize, color: c.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: c.bgInput,
          hintText: hint,
          hintStyle: TextStyle(fontSize: fontSize, color: c.textMuted),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 8,
          ),
          constraints: BoxConstraints(minHeight: height, maxHeight: height),
          prefixIcon: prefixIcon == Icons.search
              ? Icon(prefixIcon, size: 17, color: c.textMuted)
              : Icon(prefixIcon, size: 17, color: c.textMuted),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 34,
            minHeight: 30,
          ),
          suffixIcon: showClear && onClear != null
              ? Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: ShellIconAction(
                    icon: Icons.close,
                    tooltip: '清除搜索',
                    onTap: onClear,
                    size: 26,
                    iconSize: 14,
                  ),
                )
              : null,
          suffixIconConstraints: const BoxConstraints(
            minWidth: 30,
            minHeight: 28,
            maxHeight: 30,
          ),
          border: border,
          enabledBorder: border,
          disabledBorder: border,
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: c.accent, width: 1.4),
          ),
        ),
      ),
    );
  }
}

/// Flat 38x22 switch matching `.flat-switch`.
class ShellFlatSwitch extends StatelessWidget {
  const ShellFlatSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final canTap = enabled && onChanged != null;
    return Opacity(
      opacity: enabled ? 1 : 0.6,
      child: MouseRegion(
        cursor: canTap ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: canTap ? () => onChanged!(!value) : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: 38,
            height: 22,
            padding: const EdgeInsets.all(2),
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            decoration: BoxDecoration(
              color: value ? c.accentFill : c.bgActive,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.2),
                    blurRadius: 3,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Flat text link button (.rsp-text-btn / .rsp-text-btn--danger).
class ShellTextButton extends StatefulWidget {
  const ShellTextButton({
    super.key,
    required this.label,
    required this.onTap,
    this.danger = false,
    this.fontSize = 12,
    this.fontWeight = FontWeight.w500,
    this.color,
    this.padding = const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
  });

  final String label;
  final VoidCallback? onTap;
  final bool danger;
  final double fontSize;
  final FontWeight fontWeight;
  final Color? color;
  final EdgeInsetsGeometry padding;

  @override
  State<ShellTextButton> createState() => _ShellTextButtonState();
}

class _ShellTextButtonState extends State<ShellTextButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final enabled = widget.onTap != null;
    final fg = widget.color ?? (widget.danger ? c.danger : c.accent);
    Color? bg;
    if (enabled && _hover) {
      bg = widget.danger ? c.dangerSoft : c.accentSoft;
    }
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: widget.padding,
          decoration: BoxDecoration(
            color: bg ?? Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            widget.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: widget.fontSize,
              fontWeight: widget.fontWeight,
              color: fg,
              height: 1.25,
            ),
          ),
        ),
      ),
    );
  }
}

/// Flat confirm dialog. Resolves to true only when the primary action is pressed.
Future<bool> shellConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool danger = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final c = FlatColors.of(ctx);
      return ShellModalFrame(
        title: title,
        width: 380,
        onClose: () => Navigator.of(ctx).pop(false),
        scrollable: false,
        body: Text(
          message,
          style: TextStyle(fontSize: 13.5, height: 1.6, color: c.textSecondary),
        ),
        footer: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            UiButton(
              label: cancelLabel,
              variant: UiButtonVariant.secondary,
              onPressed: () => Navigator.of(ctx).pop(false),
            ),
            const SizedBox(width: 8),
            UiButton(
              label: confirmLabel,
              variant: danger
                  ? UiButtonVariant.destructive
                  : UiButtonVariant.primary,
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
          ],
        ),
      );
    },
  );
  return result == true;
}

/// Brand mark used by the rail and the empty chat watermark.
class ShellBrandMark extends StatelessWidget {
  const ShellBrandMark({
    super.key,
    required this.iconUrl,
    required this.fallbackName,
    this.size = 42,
    this.radius = 13,
    this.background,
    this.fallbackIconSize,
  });

  final String iconUrl;
  final String fallbackName;
  final double size;
  final double radius;
  final Color? background;
  final double? fallbackIconSize;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: background ?? c.accentSoft,
        borderRadius: BorderRadius.circular(radius),
      ),
      alignment: Alignment.center,
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        'assets/icon.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        semanticLabel: fallbackName,
        errorBuilder: (_, __, ___) => Icon(
          Icons.forum_rounded,
          size: fallbackIconSize ?? size * 0.52,
          color: c.accent,
        ),
      ),
    );
    final url = iconUrl.trim();
    // Unset icons and SVG resources use the bundled brand logo directly; the
    // native Image widget cannot decode SVG and should not issue a dead request.
    if (url.isEmpty || shellIsSvgUrl(url)) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: CachedNetworkImage(
        imageUrl: url,
        width: size,
        height: size,
        memCacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).round(),
        fadeInDuration: Duration.zero,
        fit: BoxFit.cover,
        errorWidget: (_, __, ___) => fallback,
      ),
    );
  }
}

/// Runs [callback] once after the current frame unless the state is gone.
void shellPostFrame(VoidCallback callback) {
  WidgetsBinding.instance.addPostFrameCallback((_) => callback());
}

/// Simple debouncer for search inputs.
class ShellDebouncer {
  ShellDebouncer(this.duration);

  final Duration duration;
  Timer? _timer;

  void run(VoidCallback callback) {
    _timer?.cancel();
    _timer = Timer(duration, callback);
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() => cancel();
}
