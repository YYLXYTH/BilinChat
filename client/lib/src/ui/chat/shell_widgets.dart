import 'dart:async';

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

enum ShellToastKind { info, success, error }

const Duration _kShellToastInfoDuration = Duration(milliseconds: 2600);
const Duration _kShellToastErrorMinDuration = Duration(seconds: 6);

Duration _shellErrorToastDuration(Duration? requested) {
  if (requested == null || requested < _kShellToastErrorMinDuration) {
    return _kShellToastErrorMinDuration;
  }
  return requested;
}

/// Backwards-compatible flat toast (ordinary / informational feedback).
/// Replaces any currently visible ordinary toast.
void shellToast(BuildContext context, String message) {
  shellShowToast(context, message);
}

/// Success-flavoured flat toast with a subtle check icon.
void shellSuccessToast(BuildContext context, String message) {
  shellShowToast(context, message, kind: ShellToastKind.success);
}

/// Error toast: visually distinct (danger surface, icon, bold text), stays
/// visible for at least 6 seconds, and can offer a retry action.
///
/// Errors deliberately do NOT call `hideCurrentSnackBar()`; they queue behind
/// any visible toast so an earlier message/error is not silently overwritten.
void shellErrorToast(
  BuildContext context,
  String message, {
  VoidCallback? onRetry,
  String retryLabel = '重试',
  Duration? duration,
}) {
  shellShowToast(
    context,
    message,
    kind: ShellToastKind.error,
    onRetry: onRetry,
    retryLabel: retryLabel,
    duration: _shellErrorToastDuration(duration),
  );
}

/// Unified toast entry point. Ordinary toasts keep the old replace behavior;
/// error toasts always queue and enforce the 6 second minimum duration.
void shellShowToast(
  BuildContext context,
  String message, {
  ShellToastKind kind = ShellToastKind.info,
  VoidCallback? onRetry,
  String retryLabel = '重试',
  Duration? duration,
}) {
  final clean = message.trim();
  if (clean.isEmpty || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final c = FlatColors.of(context);
  final isError = kind == ShellToastKind.error;
  final effectiveDuration = isError
      ? _shellErrorToastDuration(duration)
      : (duration ?? _kShellToastInfoDuration);

  final text = Text(
    clean,
    maxLines: 3,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      color: isError ? c.danger : c.textPrimary,
      fontSize: 14,
      fontWeight: isError ? FontWeight.w600 : FontWeight.w400,
    ),
  );

  final Widget content;
  if (isError) {
    content = Row(
      children: [
        Icon(Icons.error_outline_rounded, size: 18, color: c.danger),
        const SizedBox(width: 8),
        Expanded(child: text),
      ],
    );
  } else if (kind == ShellToastKind.success) {
    content = Row(
      children: [
        Icon(Icons.check_circle_outline_rounded, size: 18, color: c.success),
        const SizedBox(width: 8),
        Expanded(child: text),
      ],
    );
  } else {
    content = text;
  }

  final snack = SnackBar(
    content: content,
    duration: effectiveDuration,
    backgroundColor: isError ? c.dangerSoft : c.bgElevated,
    elevation: isError ? 6 : 3,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: isError
          ? BorderSide(color: c.danger.withValues(alpha: 0.55), width: 1.2)
          : BorderSide.none,
    ),
    action: isError && onRetry != null
        ? SnackBarAction(
            label: retryLabel,
            textColor: c.accent,
            onPressed: onRetry,
          )
        : null,
  );

  if (isError) {
    // Queue errors instead of hiding the toast that is currently visible.
    messenger.showSnackBar(snack);
  } else {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(snack);
  }
}

/// Runs [action] and reports thrown errors as an error toast with retry.
/// Never rethrows. Retry re-runs [action] unless [onRetry] is provided.
Future<bool> shellGuard(
  BuildContext context,
  Future<void> Function() action, {
  String fallback = '操作失败，请稍后重试',
  VoidCallback? onRetry,
}) async {
  try {
    await action();
    return true;
  } catch (e) {
    if (context.mounted) {
      void retry() {
        if (!context.mounted) return;
        unawaited(
          shellGuard(
            context,
            action,
            fallback: fallback,
            onRetry: onRetry,
          ),
        );
      }

      shellErrorToast(
        context,
        shellErrText(e, fallback: fallback),
        onRetry: onRetry ?? retry,
      );
    }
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

/// Small 30-32px square icon button with hover/pressed/focus feedback.
/// Keyboard focusable, screen-reader labelled via [tooltip], and expands its
/// hit target to at least 44dp on mobile without changing its visual size.
class ShellIconAction extends StatelessWidget {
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
    this.focusNode,
    this.autofocus = false,
  });

  final IconData icon;
  final VoidCallback? onTap;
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
    final enabled = onTap != null;
    final fg = active
        ? (color ?? c.accent)
        : (color ?? c.textSecondary);
    return UiPressable(
      onTap: onTap,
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
              Icon(icon, size: iconSize, color: fg),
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
    final isDesktop = uiIsDesktopPlatform();
    final effectiveHeight = isDesktop ? height : (height < 44 ? 44.0 : height);
    final suffixExtent = isDesktop ? 30.0 : 44.0;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: c.border),
    );
    return SizedBox(
      height: effectiveHeight,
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
          constraints: BoxConstraints(
            minHeight: effectiveHeight,
            maxHeight: effectiveHeight,
          ),
          prefixIcon: Icon(prefixIcon, size: 17, color: c.textMuted),
          prefixIconConstraints: BoxConstraints(
            minWidth: isDesktop ? 34 : 40,
            minHeight: isDesktop ? 30 : 44,
          ),
          suffixIcon: showClear && onClear != null
              ? Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: ShellIconAction(
                    icon: Icons.close,
                    tooltip: '清除搜索',
                    onTap: onClear,
                    size: isDesktop ? 26 : 32,
                    iconSize: 14,
                  ),
                )
              : null,
          suffixIconConstraints: BoxConstraints(
            minWidth: suffixExtent,
            minHeight: isDesktop ? 28 : 44,
            maxHeight: suffixExtent,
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

/// Flat 38x22 switch matching `.flat-switch`. Keyboard focusable (Enter/Space
/// toggles) and exposed to screen readers as a toggle control.
class ShellFlatSwitch extends StatelessWidget {
  const ShellFlatSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.semanticLabel,
    this.focusNode,
    this.autofocus = false,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;
  final String? semanticLabel;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final canTap = enabled && onChanged != null;
    final track = value ? c.accentFill : c.bgActive;
    final thumbBorder = value ? Colors.transparent : c.borderStrong;
    return Opacity(
      opacity: enabled ? 1 : 0.6,
      child: UiPressable(
        onTap: canTap ? () => onChanged!(!value) : null,
        semanticLabel: semanticLabel,
        toggled: value,
        borderRadius: 11,
        mobileMinExtent: 44,
        desktopMinExtent: 0,
        backgroundColor: Colors.transparent,
        hoverColor: c.accent.withValues(alpha: 0.08),
        focusColor: c.accent.withValues(alpha: 0.12),
        focusNode: focusNode,
        autofocus: autofocus,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 38,
          height: 22,
          padding: const EdgeInsets.all(2),
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          decoration: BoxDecoration(
            color: track,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              border: Border.all(color: thumbBorder, width: 1),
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
    );
  }
}

/// Flat text link button (.rsp-text-btn / .rsp-text-btn--danger).
/// Keyboard focusable with a visible focus ring and >= 44dp mobile hit target.
class ShellTextButton extends StatelessWidget {
  const ShellTextButton({
    super.key,
    required this.label,
    required this.onTap,
    this.danger = false,
    this.fontSize = 12,
    this.fontWeight = FontWeight.w500,
    this.color,
    this.padding = const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
    this.semanticLabel,
    this.focusNode,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool danger;
  final double fontSize;
  final FontWeight fontWeight;
  final Color? color;
  final EdgeInsetsGeometry padding;
  final String? semanticLabel;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final fg = color ?? (danger ? c.danger : c.accent);
    final tint = danger ? c.dangerSoft : c.accentSoft;
    return UiPressable(
      onTap: onTap,
      semanticLabel: semanticLabel,
      borderRadius: 6,
      mobileMinExtent: 44,
      desktopMinExtent: 0,
      backgroundColor: Colors.transparent,
      hoverColor: tint,
      focusColor: tint,
      padding: padding,
      focusNode: focusNode,
      autofocus: autofocus,
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: fontWeight,
          color: fg,
          height: 1.25,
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
              autofocus: true,
              onPressed: () => Navigator.of(ctx).pop(false),
            ),
            const SizedBox(width: 8),
            UiButton(
              label: confirmLabel,
              variant: danger
                  ? UiButtonVariant.destructive
                  : UiButtonVariant.primary,
              semanticLabel: danger ? '$confirmLabel（危险操作）' : '',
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
      child: Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => fallback,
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
