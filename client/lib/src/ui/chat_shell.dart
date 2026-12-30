import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../platform/platform_bridge.dart';
import '../state/app_controller.dart';
import 'admin_page.dart';
import 'chat/app_rail.dart';
import 'chat/call_widgets.dart';
import 'chat/chat_room_view.dart';
import 'chat/conversation_sidebar.dart';
import 'chat/group_editor_modal.dart';
import 'chat/message_list.dart';
import 'chat/room_side_panel.dart';
import 'chat/shell_widgets.dart';
import 'settings_page.dart';
import 'theme.dart';

/// Main chat shell: navigation rail + conversation sidebar + room + side panel.
/// Port of pages/ChatPage.vue.
class ChatShell extends StatefulWidget {
  const ChatShell({super.key, required this.controller});

  final AppController controller;

  @override
  State<ChatShell> createState() => _ChatShellState();
}

class _ChatShellState extends State<ChatShell> with WidgetsBindingObserver {
  AppController get controller => widget.controller;

  bool _autoSelected = false;
  int _lastUnread = -1;
  String? _lastActiveKey;
  bool _sidePanelOpen = false;
  String _sideView = 'overview';
  final Map<String, GlobalKey<RoomSidePanelState>> _panelKeys =
      <String, GlobalKey<RoomSidePanelState>>{};

  GlobalKey<RoomSidePanelState> _panelKeyFor(Room room) =>
      _panelKeys.putIfAbsent(
        room.roomKey,
        () => GlobalKey<RoomSidePanelState>(
          debugLabel: 'side-panel-${room.roomKey}',
        ),
      );

  bool get _selectionActive {
    final room = controller.activeRoom;
    return room != null && MessageSelectionRegistry.hasSelection(room.roomKey);
  }

  void _onSelectionChanged() {
    if (mounted) setState(() {});
  }

  KeyEventResult _handleShellKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _selectionActive) {
      final room = controller.activeRoom;
      if (room != null &&
          MessageSelectionRegistry.exitSelection(room.roomKey)) {
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  String get _siteName => controller.site.siteName.isNotEmpty
      ? controller.site.siteName
      : 'BilinChat';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lastActiveKey = controller.activeRoom?.roomKey;
    _sideView = controller.activeRoom?.kind == 'dm' ? 'settings' : 'overview';
    _lastUnread = controller.totalUnread;
    controller.addListener(_onControllerChanged);
    MessageSelectionRegistry.changes.addListener(_onSelectionChanged);
    shellPostFrame(() {
      _maybeAutoSelect();
      unawaited(
        PlatformBridge.instance.updateTrayUnread(
          controller.totalUnread,
          _siteName,
        ),
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.removeListener(_onControllerChanged);
    MessageSelectionRegistry.changes.removeListener(_onSelectionChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      controller.onAppResumed();
      unawaited(
        PlatformBridge.instance.updateTrayUnread(
          controller.totalUnread,
          _siteName,
        ),
      );
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      controller.setWindowActive(false);
    }
  }

  // ---------------------------------------------------------------------------
  // Controller / shell coordination
  // ---------------------------------------------------------------------------

  void _maybeAutoSelect() {
    if (!mounted || _autoSelected) return;
    final width = MediaQuery.sizeOf(context).width;
    if (width >= 768 &&
        controller.activeRoom == null &&
        controller.rooms.isNotEmpty) {
      Room? target;
      for (final r in controller.rooms) {
        if (r.isMember) {
          target = r;
          break;
        }
      }
      target ??= controller.rooms.first;
      _autoSelected = true;
      controller.selectRoom(target);
    } else if (controller.activeRoom != null) {
      _autoSelected = true;
    }
  }

  Future<void> _ensureMembers(Room room) async {
    try {
      await controller.fetchMembers(room);
    } catch (_) {
      // The side panel renders its own loading / empty states.
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;

    final err = controller.lastError;
    if (err != null && err.isNotEmpty) {
      shellPostFrame(() {
        if (!mounted) return;
        if (controller.lastError == err) {
          controller.clearLastError();
          shellToast(context, err);
        }
      });
    }

    final unread = controller.totalUnread;
    if (unread != _lastUnread) {
      _lastUnread = unread;
      unawaited(PlatformBridge.instance.updateTrayUnread(unread, _siteName));
    }

    final activeKey = controller.activeRoom?.roomKey;
    if (activeKey != _lastActiveKey) {
      _lastActiveKey = activeKey;
      final nextRoom = controller.activeRoom;
      final nextView = nextRoom?.kind == 'dm' ? 'settings' : 'overview';
      if (_sidePanelOpen || _sideView != nextView) {
        setState(() {
          _sidePanelOpen = false;
          _sideView = nextView;
        });
      }
      if (nextRoom != null &&
          nextRoom.kind != 'dm' &&
          controller.roomMembers[nextRoom.roomKey] == null &&
          !controller.membersLoading) {
        unawaited(_ensureMembers(nextRoom));
      }
    }

    _maybeAutoSelect();
  }

  // ---------------------------------------------------------------------------
  // Navigation / actions
  // ---------------------------------------------------------------------------

  void _openSettings() {
    controller.beginOverlayRoute();
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) =>
                SettingsPage(controller: controller, onOpenAdmin: _openAdmin),
          ),
        )
        .whenComplete(controller.endOverlayRoute);
  }

  void _openAdmin() {
    controller.beginOverlayRoute();
    Navigator.of(context)
        .push(
          MaterialPageRoute(builder: (_) => AdminPage(controller: controller)),
        )
        .whenComplete(controller.endOverlayRoute);
  }

  Future<void> _confirmLogout() async {
    final ok = await shellConfirm(
      context,
      title: '退出登录',
      message: '确定要退出当前账号吗？',
      confirmLabel: '退出',
      danger: true,
    );
    if (!ok || !mounted) return;
    try {
      await controller.logout();
    } catch (e) {
      if (mounted) {
        shellToast(context, shellErrText(e, fallback: '退出登录失败，请稍后重试'));
      }
    }
  }

  void _openSidePanel(String view) {
    final room = controller.activeRoom;
    if (room == null) return;
    final normalized = view.trim().isEmpty
        ? (room.kind == 'dm' ? 'settings' : 'overview')
        : view.trim();
    setState(() {
      _sidePanelOpen = true;
      _sideView = normalized;
    });
    if (room.kind != 'dm' &&
        controller.activeMembers.isEmpty &&
        !controller.membersLoading) {
      unawaited(_ensureMembers(room));
    }
  }

  void _closeSidePanel() {
    if (!_sidePanelOpen) return;
    setState(() => _sidePanelOpen = false);
  }

  Future<void> _openGroupEditor(Room room) async {
    final saved = await GroupEditorModal.show(context, controller, room);
    if (!mounted) return;
    if (saved == true) {
      shellToast(context, '群资料已更新');
    }
  }

  void _jumpFromPanel(int messageId) {
    final room = controller.activeRoom;
    if (room == null) return;
    final width = MediaQuery.sizeOf(context).width;
    if (width < 768) return;
    controller.jumpToMessage(room, messageId);
    if (width < 1280) {
      setState(() => _sidePanelOpen = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  Widget _buildPanel(BuildContext context, Room room) {
    return RoomSidePanel(
      key: _panelKeyFor(room),
      controller: controller,
      room: room,
      members: controller.activeMembers,
      membersLoading: controller.membersLoading,
      activeView: _sideView,
      onClose: _closeSidePanel,
      onViewChanged: (view) {
        if (!mounted) return;
        if (_sideView != view) setState(() => _sideView = view);
      },
      onOpenEditor: () => _openGroupEditor(room),
      onJumpToMessage: _jumpFromPanel,
      onToast: (message) {
        if (mounted) shellToast(context, message);
      },
    );
  }

  Widget _buildChatRoom(BuildContext context, Room room, bool compact) {
    return ChatRoomView(
      key: ValueKey<String>('room-${room.roomKey}'),
      controller: controller,
      isCompact: compact,
      onBack: () {
        if (_sidePanelOpen) {
          setState(() => _sidePanelOpen = false);
        }
        controller.closeActiveRoom();
      },
      onOpenInvite: () => _openSidePanel('invite'),
      onOpenSidePanel: (view) => _openSidePanel(view),
    );
  }

  Widget _buildSidebar(BuildContext context, bool showFooter) {
    return ConversationSidebar(
      controller: controller,
      onOpenSettings: _openSettings,
      onOpenAdmin: _openAdmin,
      onLogout: _confirmLogout,
      compact: showFooter,
    );
  }

  Widget _buildMainChatArea(
    BuildContext context,
    FlatColors c,
    Room? room,
    double width,
  ) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final docked = width >= 1280;
    final showDockedPanel = docked && room != null && _sidePanelOpen;

    final Widget chat = AnimatedSwitcher(
      duration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 200),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) {
        if (reduceMotion) return child;
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0.012, 0),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        );
      },
      child: KeyedSubtree(
        key: ValueKey<String>('main-pane-${room?.roomKey ?? 'empty'}'),
        child: room == null
            ? _EmptyChatState(controller: controller)
            : _buildChatRoom(context, room, false),
      ),
    );

    if (!docked) {
      return ColoredBox(color: c.bgApp, child: chat);
    }

    final panelDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return ColoredBox(
      color: c.bgApp,
      child: Row(
        children: [
          Expanded(child: chat),
          ClipRect(
            child: AnimatedContainer(
              duration: panelDuration,
              curve: Curves.easeOutCubic,
              width: showDockedPanel ? 320 : 0,
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: 320,
                maxWidth: 320,
                child: AnimatedSwitcher(
                  duration: panelDuration,
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) {
                    if (reduceMotion) return child;
                    return FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0.08, 0),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    );
                  },
                  child: showDockedPanel
                      ? KeyedSubtree(
                          key: ValueKey<String>('docked-panel-${room.roomKey}'),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border(
                                left: BorderSide(color: c.borderSubtle),
                              ),
                            ),
                            child: _buildPanel(context, room),
                          ),
                        )
                      : const SizedBox.shrink(
                          key: ValueKey<String>('docked-panel-closed'),
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPanelOverlay(BuildContext context, FlatColors c, Room room) {
    final screenW = MediaQuery.sizeOf(context).width;
    final panelW = screenW < 400 ? screenW * 0.9 : 320.0;
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _closeSidePanel,
            child: ColoredBox(color: c.overlay),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          bottom: 0,
          width: panelW,
          child: Material(
            color: c.bgSurface,
            elevation: 16,
            shadowColor: c.shadowFloat,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: c.border)),
              ),
              child: _buildPanel(context, room),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final room = controller.activeRoom;
        final selectionActive =
            room != null && MessageSelectionRegistry.hasSelection(room.roomKey);
        final sidePanelKey = room == null ? null : _panelKeys[room.roomKey];
        final sidePanelCanGoBack =
            _sidePanelOpen && (sidePanelKey?.currentState?.canGoBack ?? false);
        final sidePanelOpen = _sidePanelOpen && room != null;
        final callOverlayOpen =
            room != null &&
            controller.inCallOverlay &&
            controller.currentCall != null;
        final compactRoomOpen = screenWidth < 768 && room != null;
        final canLeavePage =
            selectionActive ||
            sidePanelCanGoBack ||
            sidePanelOpen ||
            callOverlayOpen ||
            compactRoomOpen;
        return PopScope(
          canPop: !canLeavePage,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (selectionActive) {
              MessageSelectionRegistry.exitSelection(room.roomKey);
            } else if (sidePanelOpen) {
              final panelState = sidePanelKey?.currentState;
              if (panelState != null && panelState.goBack()) {
                return;
              }
              _closeSidePanel();
            } else if (callOverlayOpen) {
              controller.minimizeCallOverlay();
            } else if (compactRoomOpen && mounted) {
              controller.closeActiveRoom();
            }
          },
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _handleShellKey,
            child: Scaffold(
              backgroundColor: c.bgApp,
              body: Column(
                children: [
                  Expanded(
                    child: SafeArea(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final width = constraints.maxWidth;
                          final room = controller.activeRoom;
                          final isAdmin = controller.session?.isAdmin == true;
                          final isDesktop =
                              Platform.isWindows || Platform.isLinux;
                          // Desktop drops the left rail entirely; the sidebar becomes the
                          // leftmost column. Android keeps the rail on very wide layouts.
                          final showRail = !isDesktop && width >= 1100;
                          final sidebarWidth = (isDesktop || showRail)
                              ? 268.0
                              : 256.0;
                          final docked = width >= 1280;
                          final overlayOpen =
                              _sidePanelOpen && room != null && !docked;
                          final overlayDuration = reduceMotion
                              ? Duration.zero
                              : const Duration(milliseconds: 220);
                          final overlay = AnimatedSwitcher(
                            duration: overlayDuration,
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            transitionBuilder: (child, animation) {
                              if (reduceMotion) return child;
                              return FadeTransition(
                                opacity: animation,
                                child: SlideTransition(
                                  position: Tween<Offset>(
                                    begin: const Offset(0.06, 0),
                                    end: Offset.zero,
                                  ).animate(animation),
                                  child: child,
                                ),
                              );
                            },
                            child: overlayOpen
                                ? KeyedSubtree(
                                    key: ValueKey<String>(
                                      'panel-overlay-${room.roomKey}',
                                    ),
                                    child: _buildPanelOverlay(context, c, room),
                                  )
                                : const SizedBox.shrink(
                                    key: ValueKey<String>(
                                      'panel-overlay-closed',
                                    ),
                                  ),
                          );

                          if (width < 768) {
                            if (room == null) {
                              return _buildSidebar(context, true);
                            }
                            return Stack(
                              children: [
                                Positioned.fill(
                                  child: ColoredBox(
                                    color: c.bgApp,
                                    child: _buildChatRoom(context, room, true),
                                  ),
                                ),
                                Positioned.fill(
                                  child: IgnorePointer(
                                    ignoring: !overlayOpen,
                                    child: overlay,
                                  ),
                                ),
                              ],
                            );
                          }

                          final Widget sidebar = SizedBox(
                            width: sidebarWidth,
                            // Without the rail, the sidebar header exposes account and
                            // theme controls (desktop shows both; Android keeps overflow).
                            child: _buildSidebar(context, !showRail),
                          );

                          return Stack(
                            children: [
                              Positioned.fill(
                                child: Row(
                                  children: [
                                    if (showRail) ...[
                                      AppRail(
                                        controller: controller,
                                        onOpenSettings: _openSettings,
                                        onOpenAdmin: _openAdmin,
                                        onLogout: _confirmLogout,
                                        siteName: controller.site.siteName,
                                        siteIconUrl:
                                            controller.site.siteIconUrl,
                                        isAdmin: isAdmin,
                                        unreadTotal: controller.totalUnread,
                                      ),
                                      VerticalDivider(
                                        width: 1,
                                        thickness: 1,
                                        color: c.borderSubtle,
                                      ),
                                    ],
                                    sidebar,
                                    VerticalDivider(
                                      width: 1,
                                      thickness: 1,
                                      color: c.borderSubtle,
                                    ),
                                    Expanded(
                                      child: _buildMainChatArea(
                                        context,
                                        c,
                                        room,
                                        width,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (room != null)
                                Positioned.fill(
                                  child: IgnorePointer(
                                    ignoring: !overlayOpen,
                                    child: overlay,
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                  if (controller.currentCall != null &&
                      !controller.inCallOverlay)
                    CallBannerCard(
                      controller: controller,
                      call: controller.currentCall!,
                      compact: true,
                      reduceMotion: reduceMotion,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Watermark empty state ported from components/chat/EmptyChatState.vue.
class _EmptyChatState extends StatelessWidget {
  const _EmptyChatState({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final siteName = controller.site.siteName.isNotEmpty
        ? controller.site.siteName
        : 'BilinChat';
    final iconUrl = shellSiteIconUrl(controller, controller.site.siteIconUrl);
    return ColoredBox(
      color: c.bgApp,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Opacity(
                opacity: 0.3,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ShellBrandMark(
                      iconUrl: iconUrl,
                      fallbackName: siteName,
                      size: 68,
                      radius: 16,
                      background: Colors.transparent,
                      fallbackIconSize: 36,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      siteName,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.84,
                        color: c.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '选择一个会话开始聊天',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: c.textMuted,
                ),
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Text(
                  '从左侧会话列表选择联系人或群组，也可以新建群组或发起私信。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: c.textMuted,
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
