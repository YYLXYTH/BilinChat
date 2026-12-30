import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'src/core/deep_link_service.dart';
import 'src/core/models.dart';
import 'src/platform/platform_bridge.dart';
import 'src/state/app_controller.dart';
import 'src/ui/admin_page.dart';
import 'src/ui/auth_pages.dart';
import 'src/ui/chat_shell.dart';
import 'src/ui/notification_popup.dart';
import 'src/ui/server_setup_page.dart';
import 'src/ui/settings_page.dart';
import 'src/ui/theme.dart';

final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  if (Platform.isAndroid) {
    // Draw behind transparent status/navigation bars (edge-to-edge).
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
      ),
    );
  }

  // Windows notification popup: a lightweight, separate Flutter window that is
  // hidden from the taskbar (WS_EX_TOOLWINDOW). It renders one notification
  // card, auto-closes, and asks the main process to open the room on click.
  final popupArgs = NotificationPopupArgs.tryParse(args);
  if (popupArgs != null) {
    runApp(NotificationPopupApp(args: popupArgs));
    return;
  }

  final startHidden =
      args.contains('--autostart') || args.contains('--minimized');

  // Windows/Linux protocol launches (and forwarded links) pass the URL as a
  // command-line argument.
  String? initialLinkArg;
  for (final arg in args) {
    if (looksLikeDeepLink(arg)) {
      initialLinkArg = arg;
      break;
    }
  }

  // Start rendering immediately so the first frame is never blocked by
  // platform channel or storage initialization. The controller starts in its
  // uninitialized state and the app shows a splash until [init] completes.
  final controller = AppController();
  runApp(BilinChatApp(controller: controller, startHidden: startHidden));

  try {
    await _initializeApp(
      controller,
      startHidden: startHidden,
      initialLink: initialLinkArg,
    );
  } catch (e, st) {
    debugPrint('BilinChat initialization failed: $e\n$st');
  }
}

Future<void> _initializeApp(
  AppController controller, {
  required bool startHidden,
  String? initialLink,
}) async {
  final isDesktop = Platform.isWindows || Platform.isLinux;

  AppController? appController = controller;
  var trayMuted = false;
  DeepLinkTarget? pendingDeepLink;
  var handlingDeepLink = false;
  var deepLinkLoginPushed = false;

  Future<void> applyDeepLink(DeepLinkTarget target) async {
    final c = appController;
    if (c == null || target.isUnknown) return;
    if (target.kind == DeepLinkKind.register) {
      final token = target.token?.trim() ?? '';
      if (token.isEmpty) return;
      if (c.session != null) return;
      final server = c.serverUrl?.trim() ?? '';
      if (server.isEmpty) {
        pendingDeepLink = target;
        return;
      }
      pendingDeepLink = null;
      final existing = c.inviteInfo;
      if (existing == null || '${existing['token'] ?? ''}' != token) {
        // Populate synchronously so a freshly built LoginPage opens the invite
        // tab with the token prefilled, then validate against the server.
        c.inviteInfo = <String, dynamic>{'token': token};
      }
      unawaited(PlatformBridge.instance.showMainWindow());
      try {
        await c.checkInvite(token);
      } catch (_) {}
      if (c.session != null) return;
      final nav = appNavigatorKey.currentState;
      if (nav != null) {
        nav.popUntil((route) => route.isFirst);
        deepLinkLoginPushed = true;
        try {
          nav.push(MaterialPageRoute(
            builder: (_) => LoginPage(controller: c),
          ));
        } catch (_) {
          deepLinkLoginPushed = false;
        }
      }
      return;
    }
    if (target.kind == DeepLinkKind.room) {
      final roomId = target.roomId;
      if (roomId == null || roomId <= 0) return;
      if (c.session == null) {
        pendingDeepLink = target;
        return;
      }
      pendingDeepLink = null;
      unawaited(PlatformBridge.instance.showMainWindow());
      appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
      try {
        // Empty kind lets consumeNotificationTarget match any room kind.
        await c.consumeNotificationTarget(roomId, '');
        final msgId = target.messageId;
        if (msgId != null && msgId > 0) {
          Room? room;
          for (final r in c.rooms) {
            if (r.id == roomId) {
              room = r;
              break;
            }
          }
          if (room != null) {
            await c.jumpToMessage(room, msgId);
          }
        }
      } catch (_) {}
    }
  }

  Future<void> handleDeepLinkRaw(String? raw) async {
    final target = parseDeepLink(raw);
    if (target.isUnknown) return;
    if (handlingDeepLink) {
      pendingDeepLink = target;
      return;
    }
    handlingDeepLink = true;
    try {
      await applyDeepLink(target);
    } catch (_) {
    } finally {
      handlingDeepLink = false;
    }
  }

  void resumePendingDeepLink() {
    final pending = pendingDeepLink;
    if (pending == null || handlingDeepLink) return;
    final c = appController;
    if (c == null) return;
    if (pending.isRoom && c.session != null) {
      if (deepLinkLoginPushed) {
        deepLinkLoginPushed = false;
        appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
      }
      unawaited(handleDeepLinkRaw(pending.raw ?? ''));
    } else if (pending.isRegister &&
        c.session == null &&
        (c.serverUrl?.trim().isNotEmpty ?? false)) {
      unawaited(handleDeepLinkRaw(pending.raw ?? ''));
    }
  }

  Future<void> consumePendingPopupTarget() async {
    final target = await PlatformBridge.instance.consumePopupTarget();
    if (target == null) return;
    final roomId = target['roomId'] is int
        ? target['roomId'] as int
        : int.tryParse('${target['roomId'] ?? ''}') ?? 0;
    if (roomId <= 0) return;
    final kind = '${target['kind'] ?? 'public'}';
    unawaited(PlatformBridge.instance.showMainWindow());
    appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
    appController?.consumeNotificationTarget(roomId, kind);
  }

  Future<void> openSettingsPage() async {
    final c = appController;
    if (c == null || c.session == null) {
      await PlatformBridge.instance.showMainWindow();
      return;
    }
    await PlatformBridge.instance.showMainWindow();
    c.beginOverlayRoute();
    appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
    appNavigatorKey.currentState
        ?.push(MaterialPageRoute(
      builder: (ctx) => SettingsPage(
        controller: c,
        onOpenAdmin: () {
          c.beginOverlayRoute();
          Navigator.of(ctx)
              .push(MaterialPageRoute(
            builder: (_) => AdminPage(controller: c),
          ))
              .whenComplete(c.endOverlayRoute);
        },
      ),
    ))
        .whenComplete(c.endOverlayRoute);
  }

  try {
    await PlatformBridge.instance.init(onEvent: (action, data) {
      switch (action) {
        case 'trayOpen':
          appController?.setWindowActive(true);
          unawaited(PlatformBridge.instance.showMainWindow());
          break;
        case 'trayToggle':
          unawaited(PlatformBridge.instance.toggleMainWindow());
          break;
        case 'windowCloseToTray':
        case 'windowHidden':
          appController?.setWindowActive(false);
          break;
        case 'windowMinimized':
          appController?.setWindowActive(false);
          break;
        case 'windowShown':
          appController?.setWindowActive(true);
          unawaited(consumePendingPopupTarget());
          break;
        case 'windowFocus':
          appController?.setWindowActive(true);
          unawaited(consumePendingPopupTarget());
          break;
        case 'windowBlur':
          appController?.setWindowActive(false);
          break;
        case 'traySettings':
          unawaited(openSettingsPage());
          break;
        case 'trayQuit':
          final c = appController;
          appController = null;
          c?.dispose();
          unawaited(PlatformBridge.instance.quitApp());
          break;
        case 'trayToggleMute':
          trayMuted = !trayMuted;
          unawaited(PlatformBridge.instance.setTrayMuted(trayMuted));
          break;
        case 'notificationTap':
        case 'popupTap':
          final roomId = data?['roomId'] is int
              ? data!['roomId'] as int
              : int.tryParse('${data?['roomId'] ?? ''}') ?? 0;
          final kind = '${data?['kind'] ?? 'public'}';
          unawaited(PlatformBridge.instance.showMainWindow());
          appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
          appController?.consumeNotificationTarget(roomId, kind);
          break;
        case 'deepLink':
          final raw = data?['uri'] ?? data?['url'] ?? data?['link'];
          if (raw is String) {
            unawaited(handleDeepLinkRaw(raw));
          }
          break;
      }
    });

    // Initialize the window only after the platform event handler is
    // registered, so early native events (close/tray/focus) are not lost.
    if (isDesktop) {
      try {
        await _initDesktopWindow(startHidden: startHidden);
      } catch (e, st) {
        debugPrint('BilinChat window initialization failed: $e\n$st');
      }
      if (startHidden) {
        try {
          await PlatformBridge.instance.hideMainWindow();
        } catch (_) {}
      }
    }

    // Ensure system tray exists immediately, even before login or when
    // minimized.
    await PlatformBridge.instance.setupDesktop();
  } catch (e, st) {
    debugPrint('BilinChat platform bridge initialization failed: $e\n$st');
  }

  try {
    await controller.init();
  } catch (e, st) {
    debugPrint('BilinChat controller initialization failed: $e\n$st');
  }
  unawaited(consumePendingPopupTarget());
  bool? appliedCloseToTray;
  void applyCloseToTray() {
    final value = controller.minimizeOnClose;
    if (appliedCloseToTray == value) return;
    appliedCloseToTray = value;
    unawaited(PlatformBridge.instance.setCloseToTray(value));
  }

  applyCloseToTray();
  controller.addListener(() {
    applyCloseToTray();
    final c = appController;
    if (c == null) return;
    if (c.session != null && deepLinkLoginPushed) {
      deepLinkLoginPushed = false;
      appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
    }
    resumePendingDeepLink();
  });

  String? bootLink = initialLink;
  try {
    final nativeLink = await PlatformBridge.instance.getInitialLink();
    if ((bootLink == null || bootLink.isEmpty) &&
        nativeLink != null &&
        nativeLink.isNotEmpty) {
      bootLink = nativeLink;
    }
  } catch (_) {}
  if (bootLink != null && bootLink.isNotEmpty) {
    unawaited(handleDeepLinkRaw(bootLink));
  }
}

const double _kWinMinWidth = 960;
const double _kWinMinHeight = 640;

Future<void> _initDesktopWindow({required bool startHidden}) async {
  await windowManager.ensureInitialized();

  SharedPreferences? prefs;
  try {
    prefs = await SharedPreferences.getInstance();
  } catch (_) {
    prefs = null;
  }

  Rect? savedBounds;
  var savedMaximized = false;
  if (prefs != null) {
    try {
      savedMaximized = prefs.getBool('bilinchat.win.maximized') ?? false;
      double? readNum(String key) {
        final v = prefs!.get(key);
        return v is num ? v.toDouble() : null;
      }

      final x = readNum('bilinchat.win.x');
      final y = readNum('bilinchat.win.y');
      final w = readNum('bilinchat.win.w');
      final h = readNum('bilinchat.win.h');
      if (x != null &&
          y != null &&
          w != null &&
          h != null &&
          x.isFinite &&
          y.isFinite &&
          w.isFinite &&
          h.isFinite &&
          w >= _kWinMinWidth &&
          h >= _kWinMinHeight) {
        savedBounds = Rect.fromLTWH(x, y, w, h);
      }
    } catch (_) {
      savedBounds = null;
    }
  }

  // When the saved state was maximized, restore at the default size and
  // maximize after showing so the window never opens as a giant "normal"
  // window (and stays hidden when started hidden).
  final restoreBounds = savedMaximized ? null : savedBounds;
  final windowOptions = WindowOptions(
    size: restoreBounds?.size ?? const Size(1280, 800),
    minimumSize: const Size(_kWinMinWidth, _kWinMinHeight),
    center: restoreBounds == null,
    title: 'BilinChat',
    titleBarStyle: TitleBarStyle.normal,
  );
  await windowManager.waitUntilReadyToShow(windowOptions, () async {
    if (restoreBounds != null) {
      try {
        await windowManager.setBounds(restoreBounds);
      } catch (_) {}
    }
    if (!startHidden) {
      await windowManager.show();
      if (savedMaximized) {
        try {
          await windowManager.maximize();
        } catch (_) {}
      }
      await windowManager.focus();
    }
  });

  final keeper = _WindowGeometryKeeper(prefs);
  windowManager.addListener(keeper);
}

class _WindowGeometryKeeper with WindowListener {
  _WindowGeometryKeeper(this.prefs);

  final SharedPreferences? prefs;
  Timer? _saveTimer;

  void _scheduleSave() {
    if (prefs == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), _save);
  }

  Future<void> _save() async {
    final p = prefs;
    if (p == null) return;
    try {
      if (await windowManager.isMinimized()) return;
      final maximized = await windowManager.isMaximized();
      await p.setBool('bilinchat.win.maximized', maximized);
      if (!maximized) {
        final b = await windowManager.getBounds();
        if (b.left.isFinite &&
            b.top.isFinite &&
            b.width.isFinite &&
            b.height.isFinite &&
            b.width >= _kWinMinWidth &&
            b.height >= _kWinMinHeight) {
          await p.setDouble('bilinchat.win.x', b.left);
          await p.setDouble('bilinchat.win.y', b.top);
          await p.setDouble('bilinchat.win.w', b.width);
          await p.setDouble('bilinchat.win.h', b.height);
        }
      }
    } catch (_) {}
  }

  void dispose() {
    _saveTimer?.cancel();
    windowManager.removeListener(this);
  }

  @override
  void onWindowResize() => _scheduleSave();

  @override
  void onWindowMove() => _scheduleSave();

  @override
  void onWindowMaximize() => _scheduleSave();

  @override
  void onWindowUnmaximize() => _scheduleSave();

  @override
  void onWindowRestore() => _scheduleSave();

  @override
  void onWindowMinimize() => _scheduleSave();
}

class BilinChatApp extends StatefulWidget {
  const BilinChatApp({
    super.key,
    required this.controller,
    this.startHidden = false,
  });

  final AppController controller;
  final bool startHidden;

  @override
  State<BilinChatApp> createState() => _BilinChatAppState();
}

class _BilinChatAppState extends State<BilinChatApp> {
  @override
  void dispose() {
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return MaterialApp(
          key: ValueKey(controller.runtimeType),
          navigatorKey: appNavigatorKey,
          debugShowCheckedModeBanner: false,
          title: 'BilinChat',
          theme: buildLightTheme(),
          darkTheme: buildDarkTheme(),
          themeMode: controller.themeMode,
          home: Material(
            color: FlatColors.of(context).bgApp,
            child: Builder(builder: (context) {
              final disableAnim = MediaQuery.disableAnimationsOf(context);
              Widget page;
              if (!controller.initialized) {
                page = ColoredBox(
                  key: const ValueKey('initializing'),
                  color: FlatColors.of(context).bgApp,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'BilinChat',
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w700,
                            color: FlatColors.of(context).accent,
                          ),
                        ),
                        const SizedBox(height: 22),
                        const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2.4),
                        ),
                      ],
                    ),
                  ),
                );
              } else if (controller.serverUrl == null) {
                page = ServerSetupPage(
                  key: const ValueKey('server-setup'),
                  controller: controller,
                  isFirstSetup: true,
                );
              } else if (controller.session == null) {
                page = LoginPage(
                  key: const ValueKey('login'),
                  controller: controller,
                );
              } else {
                page = ChatShell(
                  key: const ValueKey('chat-shell'),
                  controller: controller,
                );
              }
              return AnimatedSwitcher(
                duration: disableAnim
                    ? Duration.zero
                    : const Duration(milliseconds: 240),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) {
                  if (disableAnim) return child;
                  return FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.015),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  );
                },
                child: page,
              );
            }),
          ),
        );
      },
    );
  }
}
