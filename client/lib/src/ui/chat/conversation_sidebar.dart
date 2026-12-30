import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models.dart';
import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';
import 'chat_dialogs.dart';
import 'shell_widgets.dart';

/// Conversation sidebar, ported from components/chat/ConversationSidebar.vue
/// (plus ConversationItem.vue item states).
class ConversationSidebar extends StatefulWidget {
  const ConversationSidebar({
    super.key,
    required this.controller,
    this.onOpenSettings,
    this.onOpenAdmin,
    this.onLogout,
    this.compact = false,
  });

  final AppController controller;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenAdmin;
  final VoidCallback? onLogout;

  /// True when no navigation rail is present (all desktop widths and compact
  /// Android widths). Android shows a bottom footer in this mode; desktop does
  /// not, since its header already exposes the account menu and theme button.
  final bool compact;

  @override
  State<ConversationSidebar> createState() => _ConversationSidebarState();
}

class _ConversationSidebarState extends State<ConversationSidebar> {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final GlobalKey _plusKey = GlobalKey();
  final ShellDebouncer _searchDebounce = ShellDebouncer(const Duration(milliseconds: 260));

  List<String> _recent = <String>[];
  List<MessageSearchHit> _hits = <MessageSearchHit>[];
  bool _searchingMessages = false;
  bool _searchFailed = false;
  bool _showAllRoomMatches = false;
  int _searchSeq = 0;
  int _recentUserId = -1;
  bool _plusMenuOpen = false;

  AppController get controller => widget.controller;

  int get _userId => controller.session?.userId ?? 0;

  String get _recentKey =>
      'bilinchat.recentSearches.${_userId > 0 ? _userId : 'guest'}';

  String get _query => _searchCtrl.text.trim();

  bool get _showSearchPanel => _searchFocus.hasFocus || _query.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _searchFocus.addListener(_onSearchFocusChanged);
    controller.addListener(_onControllerChanged);
    _recentUserId = _userId;
    _loadRecent();
  }

  @override
  void dispose() {
    controller.removeListener(_onControllerChanged);
    _searchFocus.removeListener(_onSearchFocusChanged);
    _searchDebounce.dispose();
    _searchFocus.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchFocusChanged() {
    if (mounted) setState(() {});
  }

  void _onControllerChanged() {
    if (_recentUserId != _userId) {
      _recentUserId = _userId;
      _loadRecent();
    }
  }

  // ---------------------------------------------------------------------------
  // Recent searches (persisted per user, up to 8 entries)
  // ---------------------------------------------------------------------------

  Future<void> _loadRecent() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_recentKey) ?? const <String>[];
      final clean = raw
          .where((e) => e.trim().isNotEmpty)
          .map((e) => e.trim())
          .take(8)
          .toList();
      if (!mounted) return;
      setState(() => _recent = clean);
    } catch (_) {
      if (mounted) setState(() => _recent = <String>[]);
    }
  }

  Future<void> _saveRecent() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_recentKey, _recent);
    } catch (_) {
      // ignore storage failures
    }
  }

  void _pushRecent(String keyword) {
    final clean = keyword.trim();
    if (clean.isEmpty) return;
    setState(() {
      _recent = <String>[
        clean,
        ..._recent.where((e) => e != clean),
      ].take(8).toList();
    });
    _saveRecent();
  }

  void _clearRecent() {
    setState(() => _recent = <String>[]);
    _saveRecent();
  }

  void _removeRecent(String keyword) {
    setState(() => _recent = _recent.where((e) => e != keyword).toList());
    _saveRecent();
  }

  void _runRecent(String keyword) {
    _searchCtrl.value = TextEditingValue(
      text: keyword,
      selection: TextSelection.collapsed(offset: keyword.length),
    );
    setState(() {
      _showAllRoomMatches = false;
      _searchFailed = false;
    });
    _scheduleSearch();
  }

  // ---------------------------------------------------------------------------
  // Search
  // ---------------------------------------------------------------------------

  void _scheduleSearch() {
    final keyword = _query;
    if (keyword.isEmpty) {
      _searchDebounce.cancel();
      _searchSeq++;
      if (_searchingMessages || _hits.isNotEmpty || _searchFailed) {
        setState(() {
          _hits = <MessageSearchHit>[];
          _searchingMessages = false;
          _searchFailed = false;
          _showAllRoomMatches = false;
        });
      }
      return;
    }
    _searchDebounce.run(_runMessageSearch);
  }

  Future<void> _runMessageSearch() async {
    final keyword = _query;
    if (keyword.isEmpty) {
      _searchSeq++;
      if (mounted) {
        setState(() {
          _hits = <MessageSearchHit>[];
          _searchingMessages = false;
          _searchFailed = false;
        });
      }
      return;
    }
    final seq = ++_searchSeq;
    if (mounted) {
      setState(() {
        _searchingMessages = true;
        _searchFailed = false;
      });
    }
    try {
      final results = await controller.searchMessages(keyword);
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _hits = results.hits;
        _searchingMessages = false;
        _searchFailed = false;
      });
    } catch (_) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _hits = <MessageSearchHit>[];
        _searchingMessages = false;
        _searchFailed = true;
      });
    }
  }

  void _handleSearchSubmitted(String _) {
    _pushRecent(_searchCtrl.text);
    _searchDebounce.cancel();
    _runMessageSearch();
  }

  void _clearQuery() {
    _searchCtrl.clear();
    _searchDebounce.cancel();
    _searchSeq++;
    setState(() {
      _hits = <MessageSearchHit>[];
      _searchingMessages = false;
      _searchFailed = false;
      _showAllRoomMatches = false;
    });
    _searchFocus.requestFocus();
  }

  void _closeSearchAndClear() {
    _searchDebounce.cancel();
    _searchSeq++;
    _searchFocus.unfocus();
    _searchCtrl.clear();
    if (mounted) {
      setState(() {
        _hits = <MessageSearchHit>[];
        _searchingMessages = false;
        _searchFailed = false;
        _showAllRoomMatches = false;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Navigation / actions
  // ---------------------------------------------------------------------------

  Future<void> _activateRoom(Room room) async {
    final out = Room(
      id: room.id,
      kind: room.kind,
      name: room.name,
      description: room.description,
      avatarKey: room.avatarKey,
      avatarUrl: room.avatarUrl,
      ownerDisplayName: room.ownerDisplayName,
      isMember: room.isMember,
      myRole: room.myRole,
      canManage: room.canManage,
      memberCount: room.memberCount,
      lastMessageAt: room.lastMessageAt,
      lastMessage: room.lastMessage,
      unreadCount: room.unreadCount,
      otherUser: room.otherUser,
    );
    _closeSearchAndClear();
    var target = out;
    try {
      if (out.kind != 'dm' && !out.isMember) {
        await controller.joinChannel(out.id);
        for (final r in controller.rooms) {
          if (r.roomKey == out.roomKey) {
            target = r;
            break;
          }
        }
      }
      controller.selectRoom(target);
    } catch (e) {
      if (mounted) shellToast(context, shellErrText(e, fallback: '打开会话失败'));
    }
  }

  Future<void> _openHit(MessageSearchHit hit) async {
    _pushRecent(_searchCtrl.text);
    _closeSearchAndClear();
    final roomKey = '${hit.roomKind}:${hit.roomId}';
    Room? target;
    for (final r in controller.rooms) {
      if (r.roomKey == roomKey) {
        target = r;
        break;
      }
    }
    if (target == null) {
      shellToast(context, '无法打开该消息所在会话，可能已被移除。');
      return;
    }
    try {
      await controller.jumpToMessage(target, hit.message.id);
    } catch (e) {
      if (mounted) shellToast(context, shellErrText(e, fallback: '定位消息失败'));
    }
  }

  Future<void> _openCreateGroup() async {
    final room = await CreateGroupDialog.show(context, controller);
    if (room == null || !mounted) return;
    _selectResult(room);
  }

  Future<void> _openStartDm() async {
    final room = await StartDmDialog.show(context, controller);
    if (room == null || !mounted) return;
    _selectResult(room);
  }

  void _selectResult(Room room) {
    var target = room;
    for (final r in controller.rooms) {
      if (r.roomKey == room.roomKey) {
        target = r;
        break;
      }
    }
    _closeSearchAndClear();
    controller.selectRoom(target);
  }

  Future<void> _openPlusMenu() async {
    if (_plusMenuOpen) return;
    final c = FlatColors.of(context);
    final box = _plusKey.currentContext?.findRenderObject() as RenderBox?;
    final overlayBox = Overlay.of(context).context.findRenderObject() as RenderBox?;
    RelativeRect position = const RelativeRect.fromLTRB(300, 120, 60, 300);
    if (box != null && overlayBox != null) {
      final topLeft = box.localToGlobal(Offset.zero, ancestor: overlayBox);
      final overW = overlayBox.size.width;
      const menuWidth = 166.0;
      final left = (topLeft.dx + box.size.width - menuWidth)
          .clamp(8.0, overW - menuWidth - 8)
          .toDouble();
      final top = topLeft.dy + box.size.height + 6;
      position = RelativeRect.fromLTRB(
        left,
        top,
        (overW - left - menuWidth).clamp(0.0, overW).toDouble(),
        8,
      );
    }
    setState(() => _plusMenuOpen = true);
    final action = await showMenu<String>(
      context: context,
      position: position,
      constraints: const BoxConstraints(minWidth: 166, maxWidth: 180),
      items: <PopupMenuEntry<String>>[
        _plusItem('group', Icons.group_add_outlined, '创建群组', c),
        _plusItem('dm', Icons.add_comment_outlined, '发起私信', c),
      ],
    );
    if (mounted) setState(() => _plusMenuOpen = false);
    if (!mounted || action == null) return;
    if (action == 'group') {
      await _openCreateGroup();
    } else if (action == 'dm') {
      await _openStartDm();
    }
  }

  PopupMenuItem<String> _plusItem(
    String value,
    IconData icon,
    String label,
    FlatColors c,
  ) {
    return PopupMenuItem<String>(
      value: value,
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Row(
        children: [
          Icon(icon, size: 17, color: c.accent),
          const SizedBox(width: 9),
          Text(
            label,
            style: TextStyle(fontSize: 13, color: c.textPrimary, height: 1.2),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Data helpers
  // ---------------------------------------------------------------------------

  String _previewFor(Room room, int selfId) {
    final lm = room.lastMessage;
    if (lm == null) return '';
    final text = lm.content.trim();
    final att = lm.attachment;
    final content = text.isNotEmpty
        ? text
        : (att != null ? '[文件] ${att.name}'.trim() : '新消息');
    final senderId = lm.sender.id;
    if (senderId > 0 && senderId == selfId) {
      return '我: $content';
    }
    final senderName = lm.sender.displayName;
    if (room.kind == 'dm' || senderName.isEmpty) {
      return content;
    }
    return '$senderName: $content';
  }

  String _roomTag(Room room) {
    if (room.mentionCount > 0) {
      return room.previewTag.isNotEmpty ? room.previewTag : '[有人@我]';
    }
    return '';
  }

  List<Room> _sortedRooms() {
    final selfId = controller.session?.userId ?? 0;
    final q = _query.toLowerCase();
    final list = controller.rooms.where((r) {
      if (q.isEmpty) return true;
      final haystack = '${r.displayTitle} ${r.title} ${r.name} ${r.subtitle} ${_previewFor(r, selfId)}'
          .toLowerCase();
      return haystack.contains(q);
    }).toList();
    int timeOf(Room r) {
      final dt = DateTime.tryParse(r.lastMessageAt ?? '');
      return dt?.millisecondsSinceEpoch ?? 0;
    }

    list.sort((a, b) {
      final ap = a.mySettings.isPinned;
      final bp = b.mySettings.isPinned;
      if (ap != bp) return ap ? -1 : 1;
      final at = timeOf(a);
      final bt = timeOf(b);
      if (at != bt) return bt.compareTo(at);
      return a.displayTitle.compareTo(b.displayTitle);
    });
    return list;
  }

  String _snippet(Message m) {
    var clean = m.content.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.isEmpty) {
      final attName = m.attachment?.name.trim() ?? '';
      clean = attName.isNotEmpty ? attName : '图片附件';
    }
    if (clean.length > 60) {
      clean = '${clean.substring(0, 60)}…';
    }
    return clean;
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final session = controller.session;
    final roomList = _sortedRooms();
    final query = _query;
    final isDesktop = Platform.isWindows || Platform.isLinux;

    return Material(
      color: c.bgSidebar,
      child: Column(
        children: [
          // Header: account menu + theme toggle (desktop) / overflow (Android)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: _SidebarMeHeader(
                    controller: controller,
                    displayName: (session?.displayName.isNotEmpty == true)
                        ? session!.displayName
                        : (session?.username.isNotEmpty == true
                            ? session!.username
                            : '我'),
                    roleLabel: session?.isAdmin == true ? '管理员' : '成员',
                    onOpenSettings: widget.onOpenSettings,
                    onOpenAdmin: widget.onOpenAdmin,
                    onLogout: widget.onLogout,
                  ),
                ),
                const SizedBox(width: 4),
                if (isDesktop)
                  _buildThemeMenu(context, c)
                else
                  _buildOverflowMenu(context, c, session),
              ],
            ),
          ),
          // Search row + plus button
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: _SidebarSearchField(
                    controller: _searchCtrl,
                    focusNode: _searchFocus,
                    hint: '搜索',
                    showClear: _searchCtrl.text.isNotEmpty,
                    onClear: _clearQuery,
                    onChanged: (_) {
                      setState(() {
                        _showAllRoomMatches = false;
                        _searchFailed = false;
                      });
                      _scheduleSearch();
                    },
                    onSubmitted: _handleSearchSubmitted,
                  ),
                ),
                const SizedBox(width: 4),
                _PlusButton(
                  key: _plusKey,
                  open: _plusMenuOpen,
                  onTap: _openPlusMenu,
                ),
              ],
            ),
          ),
          Expanded(
            child: _showSearchPanel
                ? _buildSearchPanel(context, c, roomList, query)
                : _buildRoomList(context, c, roomList),
          ),
        ],
      ),
    );
  }

  static ThemeMode _themeModeFromValue(String value) {
    return switch (value) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  static String _themeModeLabel(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.light => '浅色',
      ThemeMode.dark => '深色',
      ThemeMode.system => '跟随系统',
    };
  }

  static IconData _themeModeIcon(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.light => Icons.light_mode_outlined,
      ThemeMode.dark => Icons.dark_mode_outlined,
      ThemeMode.system => Icons.brightness_auto_outlined,
    };
  }

  PopupMenuItem<String> _themeModeItem(ThemeMode mode, FlatColors c) {
    final selected = controller.themeMode == mode;
    return PopupMenuItem<String>(
      value: mode.name,
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          Icon(
            _themeModeIcon(mode),
            size: 18,
            color: selected ? c.accent : c.textSecondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _themeModeLabel(mode),
              style: TextStyle(
                fontSize: 13.5,
                height: 1.2,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? c.accent : c.textPrimary,
              ),
            ),
          ),
          if (selected)
            Icon(Icons.check_rounded, size: 17, color: c.accent),
        ],
      ),
    );
  }

  Widget _buildThemeMenu(BuildContext context, FlatColors c) {
    final mode = controller.themeMode;
    return PopupMenuButton<String>(
      tooltip: '主题：${_themeModeLabel(mode)}',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      color: c.bgElevated,
      constraints: const BoxConstraints(minWidth: 172),
      onSelected: (value) =>
          controller.setThemeMode(_themeModeFromValue(value)),
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        _themeModeItem(ThemeMode.system, c),
        _themeModeItem(ThemeMode.light, c),
        _themeModeItem(ThemeMode.dark, c),
      ],
      child: SizedBox(
        width: 44,
        height: 44,
        child: Center(
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: c.bgSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.border),
            ),
            alignment: Alignment.center,
            child: Icon(
              _themeModeIcon(mode),
              size: 18,
              color: c.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOverflowMenu(
    BuildContext context,
    FlatColors c,
    SessionInfo? session,
  ) {
    return PopupMenuButton<String>(
      tooltip: '更多操作',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      color: c.bgElevated,
      constraints: const BoxConstraints(minWidth: 172),
      onSelected: (value) async {
        switch (value) {
          case 'settings':
            widget.onOpenSettings?.call();
            break;
          case 'admin':
            widget.onOpenAdmin?.call();
            break;
          case 'logout':
            widget.onLogout?.call();
            break;
          case 'system':
          case 'light':
          case 'dark':
            await controller.setThemeMode(_themeModeFromValue(value));
            break;
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        _overflowItem('settings', Icons.settings_outlined, '设置', c),
        if (session?.isAdmin == true)
          _overflowItem(
            'admin',
            Icons.verified_user_outlined,
            '管理后台',
            c,
          ),
        const PopupMenuDivider(height: 9),
        _overflowItem(
          'theme_header',
          Icons.palette_outlined,
          '主题',
          c,
          enabled: false,
        ),
        _themeModeItem(ThemeMode.system, c),
        _themeModeItem(ThemeMode.light, c),
        _themeModeItem(ThemeMode.dark, c),
        const PopupMenuDivider(height: 9),
        _overflowItem(
          'logout',
          Icons.logout_rounded,
          '退出登录',
          c,
          color: c.danger,
        ),
      ],
      child: SizedBox(
        width: 44,
        height: 44,
        child: Center(
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: c.bgSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.border),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.more_vert_rounded,
              size: 20,
              color: c.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  PopupMenuItem<String> _overflowItem(
    String value,
    IconData icon,
    String label,
    FlatColors c, {
    Color? color,
    bool enabled = true,
  }) {
    return PopupMenuItem<String>(
      value: value,
      enabled: enabled,
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color ?? c.textSecondary),
          const SizedBox(width: 10),
          Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              height: 1.2,
              fontWeight: enabled ? FontWeight.w400 : FontWeight.w600,
              color: color ?? (enabled ? c.textPrimary : c.textMuted),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------- Room list -------------------------------

  Widget _buildRoomList(BuildContext context, FlatColors c, List<Room> rooms) {
    if (controller.loadingRooms && controller.rooms.isEmpty) {
      return const _SidebarSkeleton();
    }
    if (controller.rooms.isEmpty) {
      return SingleChildScrollView(
        child: _SidebarEmpty(
          icon: Icons.chat_bubble_outline_rounded,
          title: '还没有会话',
          subtitle: '点击搜索框右侧的 + 创建群组或发起私信。',
          actions: [
            UiButton(
              label: '创建群组',
              icon: Icons.group_add_outlined,
              size: UiButtonSize.small,
              height: 40,
              onPressed: _openCreateGroup,
            ),
            UiButton(
              label: '发起私信',
              icon: Icons.add_comment_outlined,
              variant: UiButtonVariant.secondary,
              size: UiButtonSize.small,
              height: 40,
              onPressed: _openStartDm,
            ),
          ],
        ),
      );
    }
    if (rooms.isEmpty) {
      return SingleChildScrollView(
        child: _SidebarEmpty(
          icon: Icons.search_off_rounded,
          title: '没有找到匹配的会话',
          subtitle: '没有找到匹配「${_query}」的会话。',
        ),
      );
    }
    final selfId = controller.session?.userId ?? 0;
    final activeKey = controller.activeRoom?.roomKey ?? '';
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 10),
      itemCount: rooms.length,
      itemBuilder: (context, index) {
        final room = rooms[index];
        final settings = room.mySettings;
        final muted = controller.isRoomMuted(room) || settings.notifyMode == 'mute';
        final greyUnread = settings.notifyMode == 'mute' ||
            (settings.notifyMode == 'mention' && room.mentionCount == 0);
        final tag = _roomTag(room);
        final call = controller.activeCallForRoom(room.kind, room.id);
        final hasLast = room.lastMessage != null;
        final preview = call != null
            ? '正在进行${AppController.callKindLabel(call['kind']?.toString() ?? 'voice')}'
            : (hasLast ? _previewFor(room, selfId) : '');
        return Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: _ConversationTile(
            avatarUrl: shellAbsUrl(controller, room.effectiveAvatarUrl),
            fallback: room.displayTitle.isNotEmpty ? room.displayTitle : '会话',
            title: room.displayTitle,
            timeText: formatListTime(room.lastMessageAt),
            preview: preview,
            previewTag: tag,
            pinned: settings.isPinned,
            muted: muted,
            greyUnread: greyUnread,
            unreadCount: room.unreadCount,
            joining: room.kind != 'dm' && !room.isMember,
            active: activeKey == room.roomKey,
            onTap: () => _activateRoom(room),
          ),
        );
      },
    );
  }

  // ----------------------------- Search panel ------------------------------

  Widget _sectionHead(String title, {String? trailing, Widget? action}) {
    final c = FlatColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 0, 0, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: c.textSecondary,
              ),
            ),
          ),
          if (trailing != null)
            Text(
              trailing,
              style: TextStyle(fontSize: 12, color: c.textMuted),
            ),
          if (action != null) action,
        ],
      ),
    );
  }

  Widget _hint(String text) {
    final c = FlatColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 2, 2, 4),
      child: Text(
        text,
        style: TextStyle(fontSize: 12, height: 1.5, color: c.textMuted),
      ),
    );
  }

  Widget _buildSearchPanel(
    BuildContext context,
    FlatColors c,
    List<Room> filtered,
    String query,
  ) {
    final sections = <Widget>[];
    if (query.isEmpty) {
      if (_recent.isNotEmpty) {
        sections.add(Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sectionHead(
                '最近搜索',
                action: _HitIconButton(
                  icon: Icons.delete_outline_rounded,
                  tooltip: '清空最近搜索',
                  onTap: _clearRecent,
                ),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final keyword in _recent)
                    _RecentChip(
                      keyword: keyword,
                      onTap: () => _runRecent(keyword),
                      onRemove: () => _removeRecent(keyword),
                    ),
                ],
              ),
            ],
          ),
        ));
        sections.add(Divider(height: 1, thickness: 1, color: c.borderSubtle));
      }
      sections.add(Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionHead('会话列表（${controller.rooms.length}）'),
            _hint('输入关键词可搜索会话名称、成员或聊天消息内容。'),
          ],
        ),
      ));
    } else {
      final hasMore = filtered.length > 6;
      final matches = _showAllRoomMatches
          ? filtered
          : filtered.take(6).toList();
      sections.add(Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionHead('匹配会话', trailing: '${filtered.length}'),
            if (matches.isEmpty)
              _hint('没有匹配的会话名称。')
            else
              for (final room in matches)
                _SearchResultRow(
                  avatarUrl: shellAbsUrl(controller, room.effectiveAvatarUrl),
                  fallback: room.displayTitle.isNotEmpty ? room.displayTitle : '会话',
                  title: room.displayTitle,
                  subtitle: room.displayTitle != room.name && room.name.isNotEmpty
                      ? room.name
                      : (room.kind == 'public' && !room.isMember
                          ? '公开群组 · 点击加入'
                          : (room.kind == 'dm'
                              ? room.subtitle
                              : '群主 ${room.ownerDisplayName.isNotEmpty ? room.ownerDisplayName : '未知'}')),
                  onTap: () {
                    _pushRecent(_searchCtrl.text);
                    _activateRoom(room);
                  },
                ),
            if (hasMore)
              _SearchPanelLink(
                label: _showAllRoomMatches
                    ? '收起'
                    : '查看全部（${filtered.length}）',
                onTap: () => setState(
                  () => _showAllRoomMatches = !_showAllRoomMatches,
                ),
              ),
          ],
        ),
      ));
      sections.add(Divider(height: 1, thickness: 1, color: c.borderSubtle));
      sections.add(Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionHead(
              '聊天记录',
              trailing: _searchingMessages
                  ? '搜索中…'
                  : (_searchFailed ? '搜索失败' : '${_hits.length}'),
            ),
            if (_searchFailed)
              _SearchErrorState(
                onRetry: () {
                  _searchDebounce.cancel();
                  _runMessageSearch();
                },
              )
            else if (_hits.isEmpty)
              _hint(_searchingMessages ? '正在搜索聊天消息…' : '未找到包含该关键词的聊天记录。')
            else
              for (final hit in _hits)
                _SearchResultRow(
                  avatarUrl:
                      shellAbsUrl(controller, hit.message.sender.avatarUrl),
                  fallback: hit.message.sender.displayName.isNotEmpty
                      ? hit.message.sender.displayName
                      : hit.message.sender.username,
                  title: _snippet(hit.message),
                  subtitle:
                      '${hit.message.sender.displayName} · ${hit.roomKind == 'dm' ? '私信 ${hit.roomName}' : hit.roomName}',
                  trailing: Text(
                    formatListTime(hit.message.createdAt),
                    style: TextStyle(fontSize: 11, color: c.textMuted),
                  ),
                  onTap: () => _openHit(hit),
                ),
          ],
        ),
      ));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Align(
        alignment: Alignment.topCenter,
        child: Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 520),
          decoration: BoxDecoration(
            color: c.bgElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.14),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: sections,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Local widgets
// ---------------------------------------------------------------------------

class _SidebarMeHeader extends StatefulWidget {
  const _SidebarMeHeader({
    required this.controller,
    required this.displayName,
    required this.roleLabel,
    required this.onOpenSettings,
    required this.onOpenAdmin,
    required this.onLogout,
  });

  final AppController controller;
  final String displayName;
  final String roleLabel;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenAdmin;
  final VoidCallback? onLogout;

  @override
  State<_SidebarMeHeader> createState() => _SidebarMeHeaderState();
}

class _SidebarMeHeaderState extends State<_SidebarMeHeader> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final session = widget.controller.session;
    final isAdmin = session?.isAdmin == true;
    return PopupMenuButton<String>(
      tooltip: '账户菜单',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      color: c.bgElevated,
      constraints: const BoxConstraints(minWidth: 172),
      onSelected: (value) {
        switch (value) {
          case 'settings':
            widget.onOpenSettings?.call();
            break;
          case 'admin':
            widget.onOpenAdmin?.call();
            break;
          case 'logout':
            widget.onLogout?.call();
            break;
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        _sidebarMenuItem(
          'settings',
          Icons.settings_outlined,
          '设置',
          c,
        ),
        if (isAdmin)
          _sidebarMenuItem(
            'admin',
            Icons.verified_user_outlined,
            '管理后台',
            c,
          ),
        _sidebarMenuItem(
          'logout',
          Icons.logout_rounded,
          '退出登录',
          c,
          color: c.danger,
        ),
      ],
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: _hover ? c.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _hover ? c.borderSubtle : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              UiAvatar.size(
                widget.displayName,
                src: shellAbsUrl(widget.controller, session?.avatarUrl ?? ''),
                size: 38,
                radius: 11,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                        height: 1.35,
                      ),
                    ),
                    Text(
                      widget.roleLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: c.textMuted,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 20,
                color: _hover ? c.textPrimary : c.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

PopupMenuItem<String> _sidebarMenuItem(
  String value,
  IconData icon,
  String label,
  FlatColors c, {
  Color? color,
}) {
  return PopupMenuItem<String>(
    value: value,
    height: 44,
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Row(
      children: [
        Icon(icon, size: 18, color: color ?? c.textSecondary),
        const SizedBox(width: 10),
        Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            height: 1.2,
            color: color ?? c.textPrimary,
          ),
        ),
      ],
    ),
  );
}

class _PlusButton extends StatefulWidget {
  const _PlusButton({
    super.key,
    required this.open,
    required this.onTap,
  });

  final bool open;
  final VoidCallback onTap;

  @override
  State<_PlusButton> createState() => _PlusButtonState();
}

class _PlusButtonState extends State<_PlusButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final active = _hover || widget.open;
    return Tooltip(
      message: '新建群组或发起私信',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: active ? c.accentSoft : c.bgSurface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: active ? c.accent : c.border),
                ),
                child: Icon(
                  Icons.add,
                  size: 18,
                  color: active ? c.accent : c.textSecondary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ConversationTile extends StatefulWidget {
  const _ConversationTile({
    required this.avatarUrl,
    required this.fallback,
    required this.title,
    required this.timeText,
    required this.preview,
    required this.previewTag,
    required this.pinned,
    required this.muted,
    required this.greyUnread,
    required this.unreadCount,
    required this.joining,
    required this.active,
    required this.onTap,
  });

  final String avatarUrl;
  final String fallback;
  final String title;
  final String timeText;
  final String preview;
  final String previewTag;
  final bool pinned;
  final bool muted;
  final bool greyUnread;
  final int unreadCount;
  final bool joining;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_ConversationTile> createState() => _ConversationTileState();
}

class _ConversationTileState extends State<_ConversationTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    Color bg = Colors.transparent;
    if (widget.active) {
      bg = c.accentSoft;
    } else if (widget.pinned) {
      bg = _hover ? c.bgHover : c.bgInput;
    } else if (_hover) {
      bg = c.bgHover;
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Stack(
            children: [
              if (widget.active)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: Container(
                      width: 3,
                      height: 24,
                      decoration: BoxDecoration(
                        color: c.accent,
                        borderRadius: const BorderRadius.horizontal(
                          right: Radius.circular(3),
                        ),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    SizedBox(
                      width: 44,
                      height: 44,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          UiAvatar.size(
                            widget.fallback,
                            src: widget.avatarUrl,
                            size: 44,
                            radius: 12,
                          ),
                          if (widget.pinned)
                            Positioned(
                              right: -3,
                              bottom: -3,
                              child: Container(
                                width: 18,
                                height: 18,
                                decoration: BoxDecoration(
                                  color: c.bgSurface,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: c.border),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.push_pin_outlined,
                                  size: 11,
                                  color: c.accent,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  widget.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    height: 1.35,
                                    color: widget.active
                                        ? c.accent
                                        : c.textPrimary,
                                  ),
                                ),
                              ),
                              if (widget.timeText.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Text(
                                  widget.timeText,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    height: 1.35,
                                    color: c.textMuted,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              Expanded(
                                child: widget.joining
                                    ? Text(
                                        '公开群组 · 点击加入',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          height: 1.4,
                                          color: c.textMuted,
                                        ),
                                      )
                                    : Row(
                                        children: [
                                          if (widget.previewTag.isNotEmpty)
                                            Padding(
                                              padding:
                                                  const EdgeInsets.only(right: 4),
                                              child: Text(
                                                widget.previewTag,
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  height: 1.4,
                                                  fontWeight: FontWeight.w600,
                                                  color: c.danger,
                                                ),
                                              ),
                                            ),
                                          Expanded(
                                            child: Text(
                                              widget.preview,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                height: 1.4,
                                                color: c.textSecondary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                              ),
                              if (widget.muted) ...[
                                const SizedBox(width: 6),
                                Icon(
                                  Icons.notifications_off_outlined,
                                  size: 14,
                                  color: c.textMuted,
                                ),
                              ],
                              if (widget.unreadCount > 0) ...[
                                const SizedBox(width: 6),
                                Container(
                                  constraints: const BoxConstraints(minWidth: 20),
                                  height: 20,
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 6),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: widget.greyUnread
                                        ? c.textMuted
                                        : c.dangerFill,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    widget.unreadCount > 99
                                        ? '99+'
                                        : '${widget.unreadCount}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      height: 1,
                                      color: widget.greyUnread
                                          ? c.bgSurface
                                          : Colors.white,
                                    ),
                                  ),
                                ),
                              ],
                            ],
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
    );
  }
}

class _SidebarSkeleton extends StatelessWidget {
  const _SidebarSkeleton();

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    Widget bar(double height, double widthFactor) => FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: widthFactor,
          child: Container(
            height: height,
            decoration: BoxDecoration(
              color: c.bgActive,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
        );
    return ListView(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
      children: [
        for (var i = 0; i < 5; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: c.bgActive,
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      bar(11, 0.46),
                      const SizedBox(height: 8),
                      bar(10, 0.78),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SidebarEmpty extends StatelessWidget {
  const _SidebarEmpty({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actions,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 30),
      child: Column(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: c.bgSurface2,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.borderSubtle),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 22, color: c.textMuted),
          ),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: c.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, height: 1.6, color: c.textMuted),
          ),
          if (actions != null && actions!.isNotEmpty) ...[
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: actions!,
            ),
          ],
        ],
      ),
    );
  }
}

class _RecentChip extends StatelessWidget {
  const _RecentChip({
    required this.keyword,
    required this.onTap,
    required this.onRemove,
  });

  final String keyword;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 240),
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180),
                  child: Text(
                    keyword,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: c.textSecondary),
                  ),
                ),
              ),
            ),
          ),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onRemove,
            child: SizedBox(
              width: 24,
              height: 24,
              child: Icon(Icons.close, size: 12, color: c.textMuted),
            ),
          ),
          const SizedBox(width: 2),
        ],
      ),
    );
  }
}

class _SearchResultRow extends StatefulWidget {
  const _SearchResultRow({
    required this.avatarUrl,
    required this.fallback,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.trailing,
  });

  final String avatarUrl;
  final String fallback;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  State<_SearchResultRow> createState() => _SearchResultRowState();
}

class _SearchResultRowState extends State<_SearchResultRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: _hover ? c.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            children: [
              UiAvatar.size(
                widget.fallback.isNotEmpty ? widget.fallback : '会话',
                src: widget.avatarUrl,
                size: 32,
                radius: 9,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      widget.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.textMuted,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.trailing != null) ...[
                const SizedBox(width: 6),
                widget.trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Sidebar search input with a 44dp clear hit target while keeping the compact look.
class _SidebarSearchField extends StatelessWidget {
  const _SidebarSearchField({
    required this.controller,
    required this.focusNode,
    required this.hint,
    required this.showClear,
    required this.onClear,
    required this.onChanged,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final bool showClear;
  final VoidCallback onClear;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: c.border),
    );
    return SizedBox(
      height: 44,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        textInputAction: TextInputAction.search,
        textAlignVertical: TextAlignVertical.center,
        style: TextStyle(fontSize: 13.5, color: c.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: c.bgInput,
          hintText: hint,
          hintStyle: TextStyle(fontSize: 13.5, color: c.textMuted),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 6,
            vertical: 11,
          ),
          constraints: const BoxConstraints(minHeight: 44, maxHeight: 44),
          prefixIcon: Icon(Icons.search, size: 17, color: c.textMuted),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 34,
            minHeight: 44,
          ),
          suffixIcon: showClear
              ? Tooltip(
                  message: '清除搜索',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onClear,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: c.bgHover,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.close,
                            size: 14,
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              : null,
          suffixIconConstraints: const BoxConstraints(
            minWidth: 44,
            maxWidth: 44,
            minHeight: 44,
            maxHeight: 44,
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

/// Small icon action with a 44dp hit area and compact visual.
class _HitIconButton extends StatefulWidget {
  const _HitIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_HitIconButton> createState() => _HitIconButtonState();
}

class _HitIconButtonState extends State<_HitIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: _hover ? c.bgHover : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                ),
                alignment: Alignment.center,
                child: Icon(widget.icon, size: 15, color: c.textSecondary),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Inline 44dp-high text action used by the search panel.
class _SearchPanelLink extends StatelessWidget {
  const _SearchPanelLink({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: c.accent,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Independent error state for failed chat-history search.
class _SearchErrorState extends StatelessWidget {
  const _SearchErrorState({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
      decoration: BoxDecoration(
        color: c.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.danger.withValues(alpha: 0.24)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 17, color: c.danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '聊天记录搜索失败，请检查网络后重试。',
              style: TextStyle(fontSize: 12, height: 1.4, color: c.textSecondary),
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(
              foregroundColor: c.danger,
              minimumSize: const Size(44, 44),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              tapTargetSize: MaterialTapTargetSize.padded,
              textStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}
