import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// Arguments passed to the lightweight notification-popup process.
///
/// Windows notifications are rendered by Flutter in a separate borderless
/// window that is hidden from the taskbar (WS_EX_TOOLWINDOW). The main process
/// launches this executable with `--notify-popup <roomId> <kind> <b64 title>
/// <b64 body>`.
class NotificationPopupArgs {
  const NotificationPopupArgs({
    required this.roomId,
    required this.kind,
    required this.title,
    required this.body,
    this.siteName = 'BilinChat',
  });

  final int roomId;
  final String kind;
  final String title;
  final String body;
  final String siteName;

  static NotificationPopupArgs? tryParse(List<String> args) {
    final index = args.indexOf('--notify-popup');
    if (index < 0) {
      return null;
    }
    String decode(String value) {
      try {
        return utf8.decode(base64Decode(value));
      } catch (_) {
        return value;
      }
    }

    final roomId = index + 1 < args.length
        ? int.tryParse(args[index + 1]) ?? 0
        : 0;
    final kind = index + 2 < args.length ? args[index + 2] : 'public';
    final title = index + 3 < args.length
        ? decode(args[index + 3])
        : 'BilinChat';
    final body = index + 4 < args.length ? decode(args[index + 4]) : '你有一条新消息';
    final rawSiteName =
        index + 5 < args.length ? decode(args[index + 5]).trim() : '';
    return NotificationPopupArgs(
      roomId: roomId,
      kind: kind,
      title: title,
      body: body,
      siteName: rawSiteName.isEmpty ? 'BilinChat' : rawSiteName,
    );
  }
}

class NotificationPopupApp extends StatefulWidget {
  const NotificationPopupApp({super.key, required this.args});

  final NotificationPopupArgs args;

  @override
  State<NotificationPopupApp> createState() => _NotificationPopupAppState();
}

class _NotificationPopupAppState extends State<NotificationPopupApp>
    with SingleTickerProviderStateMixin {
  static const _channel = MethodChannel('bilinchat/platform');
  late final AnimationController _controller;
  Timer? _closeTimer;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _controller.forward();
    _closeTimer = Timer(const Duration(milliseconds: 4500), _close);
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _closeTimer?.cancel();
    try {
      await _controller.reverse();
    } catch (_) {}
    exit(0);
  }

  Future<void> _activate() async {
    _closeTimer?.cancel();
    try {
      await _channel.invokeMethod('activateMainWindow', {
        'roomId': widget.args.roomId,
        'kind': widget.args.kind,
      });
    } catch (_) {}
    exit(0);
  }

  Color _avatarColor(String title) {
    const palette = <Color>[
      Color(0xFF3366F0),
      Color(0xFF0F8A76),
      Color(0xFF6743D4),
      Color(0xFFAD6808),
      Color(0xFFCC3A59),
      Color(0xFF22864A),
    ];
    var hash = 0;
    for (final unit in title.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return palette[hash % palette.length];
  }

  @override
  Widget build(BuildContext context) {
    final args = widget.args;
    final letter = args.title.trim().isEmpty
        ? 'E'
        : String.fromCharCode(args.title.trim().runes.first).toUpperCase();
    final avatarColor = _avatarColor(args.title);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: ThemeMode.system,
      home: Builder(
        builder: (context) {
          final c = FlatColors.of(context);
          return Scaffold(
            backgroundColor: c.bgSurface,
            body: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) {
                final t = Curves.easeOutCubic.transform(_controller.value);
                return Opacity(
                  opacity: t,
                  child: Transform.translate(
                    offset: Offset(0, (1 - t) * 10),
                    child: child,
                  ),
                );
              },
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: c.bgSurface,
                  border: Border.all(color: c.border),
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: _activate,
                    hoverColor: c.bgHover,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 10, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            height: 22,
                            child: Row(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: Image.asset(
                                    'assets/icon.png',
                                    width: 16,
                                    height: 16,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => Container(
                                      width: 16,
                                      height: 16,
                                      decoration: BoxDecoration(
                                        color: c.accentFill,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  args.siteName,
                                  style: TextStyle(
                                    color: c.textSecondary,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const Spacer(),
                                InkResponse(
                                  radius: 14,
                                  onTap: _close,
                                  child: SizedBox(
                                    width: 24,
                                    height: 22,
                                    child: Icon(
                                      Icons.close,
                                      size: 15,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Expanded(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: avatarColor,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Text(
                                    letter,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 19,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        args.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: c.textPrimary,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          height: 1.2,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        args.body,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: c.textSecondary,
                                          fontSize: 12.5,
                                          height: 1.25,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Picks a deterministic avatar color (kept for parity with the old popup).
Color notificationAvatarColor(String title) {
  const palette = <Color>[
    Color(0xFF3366F0),
    Color(0xFF0F8A76),
    Color(0xFF6743D4),
    Color(0xFFAD6808),
    Color(0xFFCC3A59),
    Color(0xFF22864A),
  ];
  var hash = 0;
  for (final unit in title.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return palette[math.max(0, hash) % palette.length];
}
