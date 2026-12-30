import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:tray_manager/legacy.dart';
import 'package:window_manager/window_manager.dart';

/// Unified native bridge for desktop tray/window/autostart/sound/QQ popup and
/// Android foreground service / battery optimization settings.
///
/// Cross-module contract: public method signatures below are stable and shared
/// with UI and AppController. Native callbacks surface through [onEvent].
class PlatformBridge {
  PlatformBridge._();
  static final PlatformBridge instance = PlatformBridge._();

  static const MethodChannel _channel = MethodChannel('bilinchat/platform');

  /// Event types emitted to app:
  /// - 'trayOpen', 'trayToggle', 'traySettings', 'trayQuit', 'trayToggleMute'
  /// - 'notificationTap' (data: {roomId: int, kind: String})
  /// - 'popupTap' (data: {roomId: int, kind: String})
  /// - 'deepLink' (data: {uri: String})
  /// - 'windowCloseToTray'
  void Function(String action, Map<String, dynamic>? data)? onEvent;

  final FlutterLocalNotificationsPlugin _fln =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  bool _isLinux = false;
  bool _isWindows = false;
  bool _desktopTrayReady = false;
  bool _linuxCloseToTray = true;
  bool _linuxQuitting = false;

  Future<void> init({
    required void Function(String action, Map<String, dynamic>? data) onEvent,
  }) async {
    this.onEvent = onEvent;
    if (_initialized) return;
    _initialized = true;
    _isWindows = Platform.isWindows;
    _isLinux = Platform.isLinux;
    _channel.setMethodCallHandler((call) async {
      final raw = call.arguments;
      final Map<String, dynamic> args;
      if (raw is Map) {
        args = Map<String, dynamic>.from(raw);
      } else if (raw is String) {
        args = <String, dynamic>{'uri': raw};
      } else {
        args = <String, dynamic>{};
      }
      this.onEvent?.call(call.method, args);
    });

    // Local notifications (Android + Linux fallback; Windows uses native tray/QQ popup).
    if (Platform.isAndroid || Platform.isLinux) {
      try {
        const android = AndroidInitializationSettings('@mipmap/ic_launcher');
        const settings = InitializationSettings(android: android);
        await _fln.initialize(
          settings,
          onDidReceiveNotificationResponse: (response) {
            _handlePayload(response.payload);
          },
        );
        if (Platform.isAndroid) {
          await _fln
              .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin
              >()
              ?.requestNotificationsPermission();
        }
      } catch (_) {}
    }
  }

  void _handlePayload(String? payload) {
    if (payload == null || payload.isEmpty) return;
    final parts = payload.split(':');
    if (parts.length >= 2) {
      final kind = parts[0];
      final id = int.tryParse(parts[1]) ?? 0;
      onEvent?.call('notificationTap', {'roomId': id, 'kind': kind});
    }
  }

  Future<void> setupDesktop() async {
    if (!_isWindows && !_isLinux) return;
    if (_desktopTrayReady) return;
    _desktopTrayReady = true;
    if (_isLinux) {
      await windowManager.ensureInitialized();
      try {
        // Brand the native window/task switcher with the synced Web logo PNG.
        await windowManager.setIcon('assets/icon.png');
      } catch (_) {}
      try {
        await windowManager.setPreventClose(true);
      } catch (_) {}
      windowManager.addListener(_LinuxCloseListener(this));
      await setupTray('assets/tray_icon.png');
      try {
        await windowManager.setMinimumSize(const Size(960, 640));
      } catch (_) {}
    } else {
      // Windows native tray & window lifecycle live in windows/runner/main.cpp.
      try {
        await _channel.invokeMethod('setupTray', {'iconPath': ''});
      } catch (_) {}
    }
  }

  /// On Linux uses tray_manager StatusNotifier; on Windows delegates to native C++.
  Future<void> setupTray(String iconPath) async {
    if (_isLinux) {
      try {
        await trayManager.setIcon(iconPath);
        await trayManager.setToolTip('BilinChat');
        trayManager.addListener(_LinuxTrayListener(this));
        await _refreshLinuxMenu(false);
      } catch (_) {}
    } else if (_isWindows) {
      try {
        await _channel.invokeMethod('setupTray', {'iconPath': iconPath});
      } catch (_) {}
    }
  }

  Future<void> _refreshLinuxMenu(bool muted) async {
    if (!_isLinux) return;
    try {
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(key: 'open', label: '打开主窗口'),
            MenuItem(key: 'mute', label: muted ? '✓ 静音通知' : '静音通知'),
            MenuItem(key: 'settings', label: '设置'),
            MenuItem.separator(),
            MenuItem(key: 'quit', label: '退出'),
          ],
        ),
      );
    } catch (_) {}
  }

  Future<void> setTrayMuted(bool muted) async {
    if (_isLinux) await _refreshLinuxMenu(muted);
    if (_isWindows) {
      try {
        await _channel.invokeMethod('setTrayMenu', {'muted': muted});
      } catch (_) {}
    }
  }

  Future<void> updateTrayUnread(int count, String siteName) async {
    final title = count > 0 ? '($count) $siteName' : siteName;
    if (_isLinux) {
      try {
        await trayManager.setToolTip(title);
      } catch (_) {}
    } else if (_isWindows) {
      try {
        await _channel.invokeMethod('updateTrayUnread', {
          'count': count,
          'tooltip': title,
          'title': title,
        });
      } catch (_) {}
    }
  }

  Future<void> setTrayTooltip(String tooltip) => updateTrayUnread(0, tooltip);

  Future<void> showMainWindow() async {
    if (_isWindows) {
      try {
        await _channel.invokeMethod('showMainWindow');
      } catch (_) {}
    } else if (_isLinux) {
      try {
        if (await windowManager.isMinimized()) {
          await windowManager.restore();
        }
        await windowManager.show();
        await windowManager.focus();
      } catch (_) {}
    }
  }

  Future<void> hideMainWindow() async {
    if (_isWindows) {
      try {
        await _channel.invokeMethod('hideMainWindow');
      } catch (_) {}
    } else if (_isLinux) {
      try {
        await windowManager.hide();
      } catch (_) {}
    }
  }

  Future<void> toggleMainWindow() async {
    if (_isWindows) {
      try {
        await _channel.invokeMethod('toggleMainWindow');
      } catch (_) {}
    } else if (_isLinux) {
      try {
        if (await windowManager.isMinimized()) {
          await windowManager.restore();
          await windowManager.show();
          await windowManager.focus();
        } else if (await windowManager.isVisible()) {
          await windowManager.hide();
        } else {
          await windowManager.show();
          await windowManager.focus();
        }
      } catch (_) {}
    }
  }

  Future<void> quitApp() async {
    if (_isLinux) {
      _linuxQuitting = true;
    }
    try {
      await _channel.invokeMethod('quitApp');
    } catch (_) {}
    if (_isLinux) {
      try {
        // Allow the GTK delete-event to go through, then tear down and exit.
        await windowManager.setPreventClose(false);
      } catch (_) {}
      try {
        await trayManager.destroy();
      } catch (_) {}
      try {
        await windowManager.destroy();
      } catch (_) {}
      exit(0);
    }
  }

  Future<void> setCloseToTray(bool enabled) async {
    if (_isWindows) {
      try {
        await _channel.invokeMethod('setCloseToTray', {'enabled': enabled});
      } catch (_) {}
    } else if (_isLinux) {
      _linuxCloseToTray = enabled;
      try {
        await windowManager.setPreventClose(enabled);
      } catch (_) {}
    }
  }

  /// Called from window_manager's close event on Linux (the GTK delete-event
  /// is intercepted by `setPreventClose` while close-to-tray is enabled).
  Future<void> _handleLinuxWindowClose() async {
    if (!_isLinux || _linuxQuitting || !_linuxCloseToTray) return;
    await hideMainWindow();
    onEvent?.call('windowCloseToTray', null);
  }

  /// Minimize button with close-to-tray enabled: hide from the taskbar and
  /// keep the process/tray alive instead of leaving a minimized task entry.
  Future<void> _handleLinuxWindowMinimize() async {
    if (!_isLinux || _linuxQuitting || !_linuxCloseToTray) return;
    await hideMainWindow();
    onEvent?.call('windowCloseToTray', null);
  }

  Future<bool> getAutoStart() async {
    if (Platform.isLinux) {
      try {
        final home = Platform.environment['HOME'] ?? '';
        final f = File('$home/.config/autostart/bilinchat.desktop');
        if (!await f.exists()) return false;
        final t = await f.readAsString();
        return !t.contains('X-GNOME-Autostart-enabled=false');
      } catch (_) {
        return false;
      }
    }
    try {
      return (await _channel.invokeMethod<bool>('getAutoStart')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setAutoStart(bool enabled) async {
    if (Platform.isLinux) {
      try {
        final home = Platform.environment['HOME'] ?? '';
        final dir = Directory('$home/.config/autostart');
        if (!await dir.exists()) await dir.create(recursive: true);
        final f = File('${dir.path}/bilinchat.desktop');
        if (!enabled) {
          if (await f.exists()) await f.delete();
        } else {
          final exe = Platform.resolvedExecutable;
          await f.writeAsString(
            '[Desktop Entry]\nType=Application\nName=BilinChat\n'
            'Exec="$exe" --autostart --minimized\n'
            'X-GNOME-Autostart-enabled=true\n'
            'Terminal=false\n',
          );
        }
      } catch (_) {}
      return;
    }
    try {
      await _channel.invokeMethod('setAutoStart', {'enabled': enabled});
    } catch (_) {}
  }

  Future<void> openPath(String path) async {
    if (_isWindows) {
      await _channel.invokeMethod('openPath', {'path': path});
    } else if (Platform.isMacOS) {
      await Process.run('open', <String>[path]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', <String>[path]);
    }
  }

  Future<void> playSound() async {
    try {
      await _channel.invokeMethod('playSound');
    } catch (_) {}
  }

  /// Reads (and clears) a deep link that launched the app (Android cold start,
  /// or desktop protocol launch when forwarded natively). Returns null when
  /// there is no pending link or the platform has no handler.
  Future<String?> getInitialLink() async {
    try {
      final result = await _channel.invokeMethod<dynamic>('getInitialLink');
      if (result is String && result.trim().isNotEmpty) return result;
    } catch (_) {}
    return null;
  }

  /// Reads (and clears) the room target written by a clicked notification
  /// popup process. Returns null when there is no pending target.
  Future<Map<String, dynamic>?> consumePopupTarget() async {
    if (!_isWindows) return null;
    try {
      final result = await _channel.invokeMethod<dynamic>('consumePopupTarget');
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
    } catch (_) {}
    return null;
  }

  Future<void> showMessageNotification({
    required int roomId,
    required String kind,
    required String title,
    required String body,
    required bool sound,
    required bool qqPopup,
  }) async {
    final trimmed = body.length > 120 ? '${body.substring(0, 120)}…' : body;
    if (_isWindows) {
      try {
        await _channel.invokeMethod('showNotification', {
          'roomId': roomId,
          'kind': kind,
          'title': title,
          'body': trimmed,
          'sound': sound,
          'qqPopup': qqPopup,
        });
        return;
      } catch (_) {}
    }
    try {
      const androidDetails = AndroidNotificationDetails(
        'messages',
        '消息通知',
        channelDescription: '新聊天消息通知',
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.message,
      );
      const details = NotificationDetails(android: androidDetails);
      await _fln.show(
        roomId.hashCode & 0x7fffffff,
        title,
        trimmed,
        details,
        payload: '$kind:$roomId',
      );
    } catch (_) {
      if (_isLinux) {
        try {
          final p = await Process.run('notify-send', [
            '-a',
            'BilinChat',
            title,
            trimmed,
          ]);
          if (p.exitCode != 0) return;
        } catch (_) {}
      }
    }
    if (sound) await playSound();
  }

  Future<void> showTestNotification() => showMessageNotification(
    roomId: -1,
    kind: 'public',
    title: 'BilinChat 测试通知',
    body: '这是一条测试通知，点击可返回应用。',
    sound: true,
    qqPopup: true,
  );

  Future<void> openLinuxNotifyHint() async {}

  Future<bool> isIgnoringBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;
    try {
      return (await _channel.invokeMethod<bool>(
            'isIgnoringBatteryOptimizations',
          )) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (_) {}
  }

  Future<void> openNotificationSettings() async {
    try {
      await _channel.invokeMethod('openNotificationSettings');
    } catch (_) {}
  }

  Future<void> openOemAutostartSettings() async {
    try {
      await _channel.invokeMethod('openOemAutostartSettings');
    } catch (_) {}
  }

  Future<String> deviceManufacturer() async {
    if (!Platform.isAndroid) return '';
    try {
      return (await _channel.invokeMethod<String>('deviceManufacturer')) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<bool> startBackgroundService({
    required String serverUrl,
    required String token,
    required String deviceId,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      await _channel.invokeMethod('startBilinChatService', {
        'serverUrl': serverUrl,
        'token': token,
        'deviceId': deviceId,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> stopBackgroundService() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('stopBilinChatService');
    } catch (_) {}
  }

  Future<void> syncNotificationFilters({
    required int selfUserId,
    required bool notifyEnabled,
    required List<String> mutedRooms,
    required List<String> mentionOnlyRooms,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('syncNotificationFilters', {
        'selfUserId': selfUserId,
        'notifyEnabled': notifyEnabled,
        'mutedRooms': mutedRooms,
        'mentionOnlyRooms': mentionOnlyRooms,
      });
    } catch (_) {}
  }

  Future<bool> isBackgroundServiceRunning() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('isBilinChatServiceRunning')) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setTrayMenu({required bool muted}) => setTrayMuted(muted);
}

class _LinuxTrayListener extends TrayListener {
  _LinuxTrayListener(this.bridge);
  final PlatformBridge bridge;

  @override
  void onTrayIconMouseDown() {
    bridge.onEvent?.call('trayToggle', null);
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'open':
        bridge.onEvent?.call('trayOpen', null);
        break;
      case 'mute':
        bridge.onEvent?.call('trayToggleMute', null);
        break;
      case 'settings':
        bridge.onEvent?.call('traySettings', null);
        break;
      case 'quit':
        bridge.onEvent?.call('trayQuit', null);
        break;
    }
  }
}

class _LinuxCloseListener with WindowListener {
  _LinuxCloseListener(this.bridge);
  final PlatformBridge bridge;
  @override
  void onWindowClose() {
    bridge._handleLinuxWindowClose();
  }

  @override
  void onWindowMinimize() {
    bridge._handleLinuxWindowMinimize();
  }
}
