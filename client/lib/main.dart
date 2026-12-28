import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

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

  // Start rendering immediately so the first frame is never blocked by
  // platform channel or storage initialization. The controller starts in its
  // uninitialized state and the app shows a splash until [init] completes.
  final controller = AppController();
  runApp(EdgechatApp(controller: controller, startHidden: startHidden));

  try {
    await _initializeApp(controller, startHidden: startHidden);
  } catch (e, st) {
    debugPrint('Edgechat initialization failed: $e\n$st');
  }
}

Future<void> _initializeApp(
  AppController controller, {
  required bool startHidden,
}) async {
  final isDesktop = Platform.isWindows || Platform.isLinux;

  if (isDesktop) {
    try {
      await windowManager.ensureInitialized();
      const windowOptions = WindowOptions(
        size: Size(1280, 800),
        minimumSize: Size(960, 640),
        center: true,
        title: 'Edgechat',
        titleBarStyle: TitleBarStyle.normal,
      );
      await windowManager.waitUntilReadyToShow(windowOptions, () async {
        if (!startHidden) {
          await windowManager.show();
          await windowManager.focus();
        }
      });
    } catch (e, st) {
      debugPrint('Edgechat window initialization failed: $e\n$st');
    }
  }

  AppController? appController = controller;
  var trayMuted = false;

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
      }
    });

    // Ensure system tray exists immediately, even before login or when
    // minimized.
    await PlatformBridge.instance.setupDesktop();
  } catch (e, st) {
    debugPrint('Edgechat platform bridge initialization failed: $e\n$st');
  }

  try {
    await controller.init();
  } catch (e, st) {
    debugPrint('Edgechat controller initialization failed: $e\n$st');
  }
  unawaited(consumePendingPopupTarget());
  unawaited(PlatformBridge.instance.setCloseToTray(controller.minimizeOnClose));
  controller.addListener(() {
    unawaited(
        PlatformBridge.instance.setCloseToTray(controller.minimizeOnClose));
  });
}

class EdgechatApp extends StatefulWidget {
  const EdgechatApp({
    super.key,
    required this.controller,
    this.startHidden = false,
  });

  final AppController controller;
  final bool startHidden;

  @override
  State<EdgechatApp> createState() => _EdgechatAppState();
}

class _EdgechatAppState extends State<EdgechatApp> {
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
          title: 'Edgechat',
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
                          'Edgechat',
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
