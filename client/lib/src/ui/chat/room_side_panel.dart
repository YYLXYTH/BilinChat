import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models.dart';
import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';
import 'shell_widgets.dart';

/// Right side panel, ported from components/chat/RoomSidePanel.vue.
///
/// Views: overview / home / members / invite / transfer / settings / files /
/// album / essences / announcement. The panel owns its view state and keeps it
/// in sync with [activeView].
class RoomSidePanel extends StatefulWidget {
  const RoomSidePanel({
    super.key,
    required this.controller,
    required this.room,
    required this.members,
    required this.membersLoading,
    this.activeView = 'overview',
    required this.onClose,
    this.onViewChanged,
    this.onOpenEditor,
    this.onJumpToMessage,
    this.onToast,
  });

  final AppController controller;
  final Room room;
  final List<UserInfo> members;
  final bool membersLoading;
  final String activeView;
  final VoidCallback onClose;
  final ValueChanged<String>? onViewChanged;
  final VoidCallback? onOpenEditor;
  final ValueChanged<int>? onJumpToMessage;
  final ValueChanged<String>? onToast;

  @override
  State<RoomSidePanel> createState() => _RoomSidePanelState();
}

class _RoomSidePanelState extends State<RoomSidePanel> {
  String _viewRaw = 'overview';
  String _lastParentView = 'overview';

  // Members / invite / transfer.
  final TextEditingController _memberSearchCtrl = TextEditingController();
  final Set<int> _inviteSelected = <int>{};
  int? _transferTargetId;
  int _editingTitleUserId = 0;
  final TextEditingController _titleDraftCtrl = TextEditingController();
  bool _membershipHydrated = false;

  // Settings.
  late final TextEditingController _nicknameCtrl;
  late final TextEditingController _myTitleCtrl;
  late final TextEditingController _remarkCtrl;
  late final TextEditingController _announcementCtrl;

  // Files.
  final TextEditingController _fileSearchCtrl = TextEditingController();
  final ShellDebouncer _fileDebounce = ShellDebouncer(const Duration(milliseconds: 260));
  String _fileKind = 'all';
  List<RoomFile> _files = <RoomFile>[];
  bool _filesLoading = false;
  bool _filesLoaded = false;
  bool _filesHasMore = false;
  String? _filesError;
  int _filesSeq = 0;

  // Album.
  List<RoomFile> _album = <RoomFile>[];
  bool _albumLoading = false;
  bool _albumLoaded = false;
  bool _albumHasMore = false;
  String? _albumError;
  int _albumSeq = 0;

  // Essences.
  List<Message> _essences = <Message>[];
  bool _essenceLoading = false;
  bool _essenceLoaded = false;
  bool _essenceHasMore = false;
  String? _essenceError;
  int _essenceSeq = 0;

  // Announcement composer / operation state.
  String _busyKey = '';

  AppController get controller => widget.controller;
  Room get room => widget.room;
  int get _selfId => controller.session?.userId ?? 0;
  bool get _isDm => room.kind == 'dm';

  bool get _canManageRoom =>
      room.canManage || room.myRole == 'owner' || controller.activeCanManage;

  bool get _canModerateRoom =>
      controller.activeCanModerate ||
      room.canManage ||
      room.myRole == 'owner' ||
      room.myRole == 'admin';

  String get _view {
    var v = _viewRaw;
    if (_isDm) {
      if (v == 'files' || v == 'album') return v;
      return 'settings';
    }
    const valid = <String>{
      'overview',
      'home',
      'members',
      'invite',
      'transfer',
      'settings',
      'files',
      'album',
      'essences',
      'announcement',
    };
    if (!valid.contains(v)) return 'overview';
    if (v == 'settings' || v == 'home') return v;
    return v;
  }

  String get _title {
    switch (_view) {
      case 'overview':
        return '会话详情';
      case 'home':
        return '群主页';
      case 'members':
        return '群聊成员${widget.members.isEmpty ? '' : ' ${widget.members.length}'}';
      case 'invite':
        return '邀请成员';
      case 'transfer':
        return '转让群主';
      case 'settings':
        return _isDm ? '私聊设置' : '群聊设置';
      case 'files':
        return _isDm ? '聊天文件' : '群文件';
      case 'album':
        return _isDm ? '聊天图片' : '群相册';
      case 'essences':
        return '群精华';
      case 'announcement':
        return '群公告';
    }
    return '会话详情';
  }

  bool get _showBack {
    if (_view == 'settings') return !_isDm;
    if (_view == 'overview') return _isDm ? false : false;
    if (_view == 'files' || _view == 'album') return true;
    if (_view == 'home' ||
        _view == 'members' ||
        _view == 'invite' ||
        _view == 'transfer' ||
        _view == 'essences' ||
        _view == 'announcement') {
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _lastParentView = widget.activeView;
    _viewRaw = _initialView();
    _nicknameCtrl = TextEditingController();
    _myTitleCtrl = TextEditingController(text: room.myTitle);
    _remarkCtrl = TextEditingController(text: room.mySettings.remark);
    _announcementCtrl = TextEditingController();
    _hydrateMembership();
    shellPostFrame(() {
      if (!mounted) return;
      _onEnterView(_view);
      _ensureMembers();
    });
  }

  String _initialView() {
    if (_isDm) {
      return widget.activeView == 'files' || widget.activeView == 'album'
          ? widget.activeView
          : 'settings';
    }
    return widget.activeView.isEmpty ? 'overview' : widget.activeView;
  }

  @override
  void didUpdateWidget(covariant RoomSidePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final roomChanged = oldWidget.room.roomKey != widget.room.roomKey;
    if (roomChanged) {
      _resetForRoom();
    } else {
      if (widget.activeView != _lastParentView) {
        _lastParentView = widget.activeView;
        final next = _initialView();
        if (next != _viewRaw) {
          _viewRaw = next;
          shellPostFrame(() {
            if (mounted) _onEnterView(_view);
          });
        }
      }
    }
    if (widget.members.isNotEmpty && !_membershipHydrated) {
      _hydrateMembership();
    }
  }

  void _resetForRoom() {
    _lastParentView = widget.activeView;
    _viewRaw = _initialView();
    _membershipHydrated = false;
    _inviteSelected.clear();
    _transferTargetId = null;
    _editingTitleUserId = 0;
    _titleDraftCtrl.clear();
    _memberSearchCtrl.clear();
    _fileSearchCtrl.clear();
    _fileKind = 'all';
    _fileDebounce.cancel();
    _files = <RoomFile>[];
    _filesLoading = false;
    _filesLoaded = false;
    _filesHasMore = false;
    _filesError = null;
    _filesSeq++;
    _album = <RoomFile>[];
    _albumLoading = false;
    _albumLoaded = false;
    _albumHasMore = false;
    _albumError = null;
    _albumSeq++;
    _essences = <Message>[];
    _essenceLoading = false;
    _essenceLoaded = false;
    _essenceHasMore = false;
    _essenceError = null;
    _essenceSeq++;
    _busyKey = '';
    _nicknameCtrl.clear();
    _myTitleCtrl.text = room.myTitle;
    _remarkCtrl.text = room.mySettings.remark;
    _announcementCtrl.clear();
    _hydrateMembership();
    shellPostFrame(() {
      if (!mounted) return;
      _onEnterView(_view);
      _ensureMembers();
    });
  }

  @override
  void dispose() {
    _fileDebounce.dispose();
    _memberSearchCtrl.dispose();
    _titleDraftCtrl.dispose();
    _nicknameCtrl.dispose();
    _myTitleCtrl.dispose();
    _remarkCtrl.dispose();
    _announcementCtrl.dispose();
    _fileSearchCtrl.dispose();
    super.dispose();
  }

  void _hydrateMembership() {
    if (_membershipHydrated || _isDm) return;
    UserInfo? self;
    for (final m in widget.members) {
      if (m.id == _selfId) {
        self = m;
        break;
      }
    }
    if (self != null) {
      _nicknameCtrl.text = self.nickname;
      _myTitleCtrl.text = self.title.isNotEmpty ? self.title : room.myTitle;
      _membershipHydrated = true;
    } else {
      _nicknameCtrl.text = _nicknameCtrl.text;
      if (_myTitleCtrl.text.isEmpty) _myTitleCtrl.text = room.myTitle;
    }
  }

  Future<void> _ensureMembers({bool force = false}) async {
    if (_isDm) return;
    if (!force && (widget.members.isNotEmpty || widget.membersLoading)) {
      _hydrateMembership();
      return;
    }
    try {
      await controller.fetchMembers(room);
    } catch (_) {
      // Members errors are non-fatal here; the inline loading state clears.
    }
    if (!mounted) return;
    _hydrateMembership();
    setState(() {});
  }

  // ---------------------------------------------------------------------------
  // View navigation
  // ---------------------------------------------------------------------------

  void _go(String view) {
    if (view == _view && _viewRaw == view) return;
    if (view != _view) {
      if (view == 'invite' || view == 'members' || view == 'transfer') {
        _memberSearchCtrl.clear();
      }
      if (view == 'files') {
        _fileSearchCtrl.clear();
        _fileKind = 'all';
        _filesLoaded = false;
      }
      if (view == 'album') _albumLoaded = false;
      if (view == 'essences') _essenceLoaded = false;
    }
    setState(() {
      _viewRaw = view;
    });
    widget.onViewChanged?.call(view);
    _onEnterView(view);
  }

  void _back() {
    if (_view == 'settings') {
      if (_isDm) {
        widget.onClose();
      } else {
        _go('overview');
      }
      return;
    }
    _go('overview');
  }

  void _onEnterView(String view) {
    if (view == 'members' || view == 'invite' || view == 'transfer') {
      _ensureMembers();
    }
    if (view == 'files' && !_filesLoaded && !_filesLoading) {
      _loadFiles(reset: true);
    }
    if (view == 'album' && !_albumLoaded && !_albumLoading) {
      _loadAlbum(reset: true);
    }
    if (view == 'essences' && !_essenceLoaded && !_essenceLoading) {
      _loadEssences(reset: true);
    }
    if (view == 'announcement') {
      controller.loadAnnouncements(room.id);
    }
  }

  void _toast(String message) {
    final clean = message.trim();
    if (clean.isEmpty) return;
    if (widget.onToast != null) {
      widget.onToast!(clean);
    } else if (mounted) {
      shellToast(context, clean);
    }
  }

  Future<bool> _run(
    String key,
    Future<void> Function() action, {
    String? success,
    String fallback = '操作失败，请稍后重试',
  }) async {
    if (_busyKey.isNotEmpty) return false;
    setState(() => _busyKey = key);
    var ok = false;
    try {
      await action();
      ok = true;
      if (success != null && mounted) _toast(success);
    } catch (e) {
      if (mounted) _toast(shellErrText(e, fallback: fallback));
    } finally {
      if (mounted) setState(() => _busyKey = '');
    }
    return ok;
  }

  // ---------------------------------------------------------------------------
  // Data loading
  // ---------------------------------------------------------------------------

  bool _appendUniqueFiles(List<RoomFile> target, List<RoomFile> incoming) {
    final existing = target.map((f) => '${f.messageId}:${f.key}').toSet();
    var added = false;
    for (final f in incoming) {
      final id = '${f.messageId}:${f.key}';
      if (existing.add(id)) {
        target.add(f);
        added = true;
      }
    }
    return added;
  }

  Future<void> _loadFiles({required bool reset}) async {
    if (_filesLoading && !reset) return;
    final seq = ++_filesSeq;
    setState(() {
      if (reset) {
        _files = <RoomFile>[];
        _filesLoaded = true;
        _filesHasMore = false;
      }
      _filesLoading = true;
      _filesError = null;
    });
    try {
      final res = await controller.api.getChannelFiles(
        room.id,
        kind: _fileKind,
        keyword: _fileSearchCtrl.text.trim(),
        before: reset || _files.isEmpty ? null : _files.last.messageId,
        limit: 30,
      );
      if (!mounted || seq != _filesSeq) return;
      setState(() {
        if (reset) {
          _files = <RoomFile>[];
        }
        final added = _appendUniqueFiles(_files, res.files);
        _filesHasMore = res.hasMore && (res.files.isNotEmpty || added);
        _filesLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _filesSeq) return;
      setState(() {
        _filesLoading = false;
        _filesError = shellErrText(e, fallback: '加载文件失败');
      });
    }
  }

  Future<void> _loadAlbum({required bool reset}) async {
    if (_albumLoading && !reset) return;
    final seq = ++_albumSeq;
    setState(() {
      if (reset) {
        _album = <RoomFile>[];
        _albumLoaded = true;
        _albumHasMore = false;
      }
      _albumLoading = true;
      _albumError = null;
    });
    try {
      final res = await controller.api.getChannelFiles(
        room.id,
        kind: 'image',
        before: reset || _album.isEmpty ? null : _album.last.messageId,
        limit: 30,
      );
      if (!mounted || seq != _albumSeq) return;
      setState(() {
        if (reset) _album = <RoomFile>[];
        final added = _appendUniqueFiles(_album, res.files);
        _albumHasMore = res.hasMore && (res.files.isNotEmpty || added);
        _albumLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _albumSeq) return;
      setState(() {
        _albumLoading = false;
        _albumError = shellErrText(e, fallback: '加载群相册失败');
      });
    }
  }

  Future<void> _loadEssences({required bool reset}) async {
    if (_essenceLoading && !reset) return;
    final seq = ++_essenceSeq;
    setState(() {
      if (reset) {
        _essences = <Message>[];
        _essenceLoaded = true;
        _essenceHasMore = false;
      }
      _essenceLoading = true;
      _essenceError = null;
    });
    try {
      final res = await controller.api.getChannelEssences(
        room.id,
        before: reset || _essences.isEmpty ? null : _essences.last.id,
        limit: 30,
      );
      if (!mounted || seq != _essenceSeq) return;
      setState(() {
        if (reset) _essences = <Message>[];
        final ids = _essences.map((m) => m.id).toSet();
        for (final m in res.essences) {
          if (ids.add(m.id)) _essences.add(m);
        }
        _essenceHasMore = res.hasMore;
        _essenceLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _essenceSeq) return;
      setState(() {
        _essenceLoading = false;
        _essenceError = shellErrText(e, fallback: '加载群精华失败');
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  void _jump(int messageId) {
    if (messageId <= 0) return;
    if (widget.onJumpToMessage != null) {
      widget.onJumpToMessage!(messageId);
    } else {
      controller.jumpToMessage(room, messageId);
    }
  }

  Future<void> _copyRoomLink() async {
    final base = (controller.serverUrl ?? '').trim();
    final link = base.isEmpty
        ? room.roomKey
        : (room.kind == 'dm'
            ? base
            : '$base/#/chat?room=${Uri.encodeComponent(room.roomKey)}');
    try {
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) _toast('群聊链接已复制');
    } catch (_) {
      if (mounted) _toast('复制群聊链接失败');
    }
  }

  Future<void> _togglePinned(bool value) async {
    await _run(
      'pin',
      () => controller.updateRoomPreferences(room, isPinned: value),
      success: value ? '已置顶会话' : '已取消置顶',
      fallback: '更新置顶状态失败',
    );
  }

  Future<void> _toggleMute(bool muted) async {
    final next = muted ? 'all' : 'mute';
    await _run(
      'mute',
      () => controller.updateRoomPreferences(room, notifyMode: next),
      success: muted ? '已开启消息免打扰' : '已关闭消息免打扰',
      fallback: '更新免打扰设置失败',
    );
  }

  Future<void> _setNotifyMode(String mode) async {
    if (room.mySettings.notifyMode == mode) return;
    await _run(
      'notify',
      () => controller.updateRoomPreferences(room, notifyMode: mode),
      success: '消息提醒方式已更新',
      fallback: '更新提醒方式失败',
    );
  }

  Future<void> _saveRemark() async {
    final value = _remarkCtrl.text.trim();
    if (value == room.mySettings.remark.trim()) return;
    await _run(
      'remark',
      () => controller.updateRoomPreferences(room, remark: value),
      success: '备注已保存',
      fallback: '保存备注失败',
    );
  }

  Future<void> _saveMembership() async {
    if (_isDm) return;
    UserInfo? self;
    for (final m in widget.members) {
      if (m.id == _selfId) {
        self = m;
        break;
      }
    }
    final nickname = _nicknameCtrl.text.trim();
    final title = _myTitleCtrl.text.trim();
    final oldNickname = self?.nickname ?? '';
    final oldTitle = self?.title ?? room.myTitle;
    if (nickname == oldNickname && title == oldTitle) return;
    await _run(
      'membership',
      () => controller.saveMyMembership(
        room,
        nickname: nickname,
        title: title,
      ),
      success: '本群信息已更新',
      fallback: '保存本群信息失败',
    );
  }

  Future<void> _clearHistory() async {
    final ok = await shellConfirm(
      context,
      title: '清空聊天记录',
      message: '确定要清空与「${room.displayTitle}」的聊天记录吗？此操作不可恢复。',
      confirmLabel: '清空',
      danger: true,
    );
    if (!ok || !mounted) return;
    await _run(
      'clearHistory',
      () => controller.clearRoomHistory(room),
      success: '聊天记录已清空',
      fallback: '清空聊天记录失败',
    );
  }

  Future<void> _removeMember(UserInfo member) async {
    final name = member.displayName.isNotEmpty
        ? member.displayName
        : member.username;
    final ok = await shellConfirm(
      context,
      title: '移出成员',
      message: '确定将「$name」移出群聊吗？',
      confirmLabel: '移出',
      danger: true,
    );
    if (!ok || !mounted) return;
    await _run(
      'remove-${member.id}',
      () => controller.removeFromChannel(room, member.id),
      success: '已移出成员',
      fallback: '移出成员失败',
    );
  }

  Future<void> _saveMemberTitle(UserInfo member) async {
    if (_busyKey.isNotEmpty) return;
    final title = _titleDraftCtrl.text.trim();
    final ok = await _run(
      'title-${member.id}',
      () => controller.setRoomMemberTitle(room, member.id, title),
      success: '群头衔已更新',
      fallback: '设置群头衔失败',
    );
    if (ok && mounted) {
      setState(() {
        _editingTitleUserId = 0;
        _titleDraftCtrl.clear();
      });
    }
  }

  Future<void> _submitInvite() async {
    if (_inviteSelected.isEmpty || _busyKey.isNotEmpty) return;
    final ids = _inviteSelected.toList();
    final ok = await _run(
      'invite',
      () => controller.inviteToChannel(room, ids),
      success: '已邀请成员加入群聊',
      fallback: '邀请成员失败',
    );
    if (ok && mounted) {
      setState(() => _inviteSelected.clear());
      await _ensureMembers(force: true);
      if (mounted) _go('members');
    }
  }

  Future<void> _transferOwner() async {
    final targetId = _transferTargetId;
    if (targetId == null || _busyKey.isNotEmpty) return;
    UserInfo? target;
    for (final m in widget.members) {
      if (m.id == targetId) {
        target = m;
        break;
      }
    }
    final name = target == null
        ? '该成员'
        : (target.displayName.isNotEmpty ? target.displayName : target.username);
    final ok = await shellConfirm(
      context,
      title: '转让群主',
      message: '确定将群主转让给「$name」吗？转让后你将成为普通成员。',
      confirmLabel: '确认转让',
      danger: true,
    );
    if (!ok || !mounted) return;
    final done = await _run(
      'transfer',
      () => controller.transferRoomOwner(room, targetId),
      success: '群主已转让',
      fallback: '转让群主失败',
    );
    if (done && mounted) {
      setState(() {
        _transferTargetId = null;
        _viewRaw = 'overview';
      });
      widget.onViewChanged?.call('overview');
    }
  }

  Future<void> _dissolveGroup() async {
    final ok = await shellConfirm(
      context,
      title: '解散群聊',
      message: '确定要解散群聊「${room.displayTitle}」吗？此操作不可恢复。',
      confirmLabel: '解散群聊',
      danger: true,
    );
    if (!ok || !mounted) return;
    final done = await _run(
      'dissolve',
      () => controller.deleteChannel(room.id),
      success: '群聊已解散',
      fallback: '解散群聊失败',
    );
    if (done && mounted) widget.onClose();
  }

  Future<void> _leaveGroup() async {
    final ok = await shellConfirm(
      context,
      title: '退出群聊',
      message: '确定要退出群聊「${room.displayTitle}」吗？',
      confirmLabel: '退出群聊',
      danger: true,
    );
    if (!ok || !mounted) return;
    final done = await _run(
      'leave',
      () => controller.leaveRoom(room),
      success: '已退出群聊',
      fallback: '退出群聊失败',
    );
    if (done && mounted) widget.onClose();
  }

  Future<void> _publishAnnouncement() async {
    if (_busyKey.isNotEmpty) return;
    final text = _announcementCtrl.text.trim();
    if (text.isEmpty) {
      _toast('公告内容不能为空');
      return;
    }
    final ok = await _run(
      'announcement',
      () => controller.createAnnouncement(room, text),
      success: '群公告已发布',
      fallback: '发布群公告失败',
    );
    if (ok && mounted) {
      _announcementCtrl.clear();
      setState(() {});
    }
  }

  Future<void> _deleteAnnouncement(ChannelAnnouncement item) async {
    final ok = await shellConfirm(
      context,
      title: '删除公告',
      message: '确定删除这条群公告吗？删除后无法恢复。',
      confirmLabel: '删除',
      danger: true,
    );
    if (!ok || !mounted) return;
    await _run(
      'delete-announcement-${item.id}',
      () => controller.deleteAnnouncement(room, item.id),
      success: '群公告已删除',
      fallback: '删除群公告失败',
    );
  }

  Future<void> _removeEssence(Message item) async {
    final ok = await shellConfirm(
      context,
      title: '取消群精华',
      message: '确定将该条消息移出群精华吗？',
      confirmLabel: '移出群精华',
      danger: true,
    );
    if (!ok || !mounted) return;
    final done = await _run(
      'remove-essence-${item.id}',
      () => controller.removeEssence(room, item.id),
      success: '已取消群精华',
      fallback: '取消群精华失败',
    );
    if (done && mounted) {
      setState(() => _essences.removeWhere((m) => m.id == item.id));
    }
  }

  Future<void> _openEditor() async {
    if (widget.onOpenEditor != null) {
      widget.onOpenEditor!();
    }
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Material(
      color: c.bgSidebar,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context, c),
          Expanded(child: _buildBody(context, c)),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, FlatColors c) {
    return Container(
      height: 56,
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: Row(
        children: [
          if (_showBack)
            ShellIconAction(
              icon: Icons.arrow_back_ios_new_rounded,
              iconSize: 15,
              size: 30,
              tooltip: '返回',
              onTap: _back,
            )
          else
            const SizedBox(width: 4),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              _title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
              ),
            ),
          ),
          ShellIconAction(
            icon: Icons.close,
            iconSize: 18,
            size: 30,
            tooltip: '关闭',
            onTap: widget.onClose,
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, FlatColors c) {
    switch (_view) {
      case 'home':
        return _buildHome(context, c);
      case 'members':
        return _buildMembers(context, c);
      case 'invite':
        return _buildInvite(context, c);
      case 'transfer':
        return _buildTransfer(context, c);
      case 'settings':
        return _buildSettings(context, c);
      case 'files':
        return _buildFiles(context, c);
      case 'album':
        return _buildAlbum(context, c);
      case 'essences':
        return _buildEssences(context, c);
      case 'announcement':
        return _buildAnnouncement(context, c);
      case 'overview':
      default:
        return _buildOverview(context, c);
    }
  }

  // ------------------------------- Overview --------------------------------

  Widget _buildOverview(BuildContext context, FlatColors c) {
    final members = widget.members;
    final preview = members.take(9).toList();
    final ownerName = room.ownerDisplayName.isNotEmpty
        ? room.ownerDisplayName
        : _ownerName();
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 20),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: c.bgSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.border),
          ),
          child: Column(
            children: [
              UiAvatar.size(
                room.displayTitle.isNotEmpty ? room.displayTitle : '会话',
                src: shellAbsUrl(controller, room.effectiveAvatarUrl),
                size: 58,
                radius: 15,
              ),
              const SizedBox(height: 10),
              Text(
                room.displayTitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                room.kind == 'private'
                    ? '私有群组'
                    : (room.kind == 'public' ? '公开群组' : '私聊'),
                style: TextStyle(fontSize: 12, color: c.textMuted),
              ),
              const SizedBox(height: 6),
              Text(
                '${members.isEmpty ? room.memberCount : members.length} 位成员',
                style: TextStyle(fontSize: 12, color: c.textSecondary),
              ),
              if (room.description.trim().isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  room.description.trim(),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    color: c.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _CopyLinkRow(onTap: _copyRoomLink),
        const SizedBox(height: 12),
        _ToolGrid(
          items: [
            _ToolItem(
              icon: Icons.folder_outlined,
              label: '群文件',
              onTap: () => _go('files'),
            ),
            _ToolItem(
              icon: Icons.photo_library_outlined,
              label: '群相册',
              onTap: () => _go('album'),
            ),
            _ToolItem(
              icon: Icons.star_border_rounded,
              label: '群精华',
              onTap: () => _go('essences'),
            ),
            _ToolItem(
              icon: Icons.campaign_outlined,
              label: '群公告',
              onTap: () => _go('announcement'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SectionTitle(
          title: '群聊成员',
          trailing: '${members.length}',
        ),
        if (widget.membersLoading && members.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else
          _AvatarGrid(
            members: preview,
            controller: controller,
            showInviteTile: true,
            onInvite: () => _go('invite'),
            onMemberTap: (_) => _go('members'),
          ),
        const SizedBox(height: 16),
        _SectionTitle(
          title: '群公告',
          trailing: _announcementTrailing(),
          onTrailingTap: () => _go('announcement'),
        ),
        _AnnouncementPreview(
          room: room,
          onTap: () => _go('announcement'),
        ),
        const SizedBox(height: 16),
        _MenuRow(
          icon: Icons.home_outlined,
          label: '群主页',
          onTap: () => _go('home'),
        ),
        const SizedBox(height: 6),
        _MenuRow(
          icon: Icons.settings_outlined,
          label: '群聊设置',
          onTap: () => _go('settings'),
        ),
        if (ownerName.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            '群主：$ownerName',
            style: TextStyle(fontSize: 11.5, color: c.textMuted),
          ),
        ],
      ],
    );
  }

  String _ownerName() {
    for (final m in widget.members) {
      if (m.role == 'owner') {
        return m.displayName.isNotEmpty ? m.displayName : m.username;
      }
    }
    return '';
  }

  // ---------------------------------- Home ----------------------------------

  Widget _buildHome(BuildContext context, FlatColors c) {
    final members = widget.members;
    final ownerName = room.ownerDisplayName.isNotEmpty
        ? room.ownerDisplayName
        : _ownerName();
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 18, 14, 20),
      children: [
        Center(
          child: UiAvatar.size(
            room.displayTitle.isNotEmpty ? room.displayTitle : '群',
            src: shellAbsUrl(controller, room.effectiveAvatarUrl),
            size: 76,
            radius: 19,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          room.displayTitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: c.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '群主：${ownerName.isEmpty ? '未知' : ownerName}',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: c.textMuted),
        ),
        if (room.description.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            room.description.trim(),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.6,
              color: c.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            UiButton(
              label: '邀请成员',
              icon: Icons.person_add_alt_1_outlined,
              size: UiButtonSize.small,
              onPressed: () => _go('invite'),
            ),
            const SizedBox(width: 8),
            UiButton(
              label: '复制群链接',
              icon: Icons.link_rounded,
              variant: UiButtonVariant.secondary,
              size: UiButtonSize.small,
              onPressed: _copyRoomLink,
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SectionTitle(
          title: '群公告',
          trailing: '编辑 / 查看',
          onTrailingTap: () => _go('announcement'),
        ),
        _AnnouncementPreview(room: room, onTap: () => _go('announcement')),
        const SizedBox(height: 18),
        _SectionTitle(title: '群聊成员', trailing: '${members.length}'),
        if (widget.membersLoading && members.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else
          _AvatarGrid(
            members: members.take(11).toList(),
            controller: controller,
            threeColumns: true,
            showInviteTile: true,
            onInvite: () => _go('invite'),
            onMemberTap: (_) => _go('members'),
          ),
      ],
    );
  }

  // --------------------------------- Members --------------------------------

  Widget _memberBadges(UserInfo m, FlatColors c) {
    final items = <Widget>[];
    Widget chip(String text, Color fg, Color bg) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: fg,
              height: 1.3,
            ),
          ),
        );
    if (m.role == 'owner') {
      items.add(chip('群主', c.accent, c.accentSoft));
      items.add(const SizedBox(width: 4));
    } else if (m.role == 'admin') {
      items.add(chip('管理员', c.violet, c.violetSoft));
      items.add(const SizedBox(width: 4));
    }
    if (m.level > 0) {
      items.add(chip('LV${m.level}', c.textSecondary, c.bgSurface2));
      items.add(const SizedBox(width: 4));
    }
    if (m.title.trim().isNotEmpty) {
      items.add(chip(m.title.trim(), c.accent, c.accentSoft));
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: items);
  }

  Widget _buildMembers(BuildContext context, FlatColors c) {
    final members = widget.members;
    final q = _memberSearchCtrl.text.trim().toLowerCase();
    final filtered = members.where((m) {
      if (q.isEmpty) return true;
      return '${m.displayName} ${m.username} ${m.nickname} ${m.title}'
          .toLowerCase()
          .contains(q);
    }).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: ShellSearchField(
                  controller: _memberSearchCtrl,
                  hint: '搜索成员',
                  height: 34,
                  fontSize: 12.5,
                  showClear: _memberSearchCtrl.text.isNotEmpty,
                  onChanged: (_) => setState(() {}),
                  onClear: () {
                    _memberSearchCtrl.clear();
                    setState(() {});
                  },
                ),
              ),
              const SizedBox(width: 6),
              UiButton(
                label: '邀请成员',
                variant: UiButtonVariant.secondary,
                size: UiButtonSize.small,
                onPressed: () => _go('invite'),
              ),
            ],
          ),
        ),
        Expanded(
          child: widget.membersLoading && members.isEmpty
              ? const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : members.isEmpty
                  ? _EmptyBlock(
                      icon: Icons.group_outlined,
                      title: '暂无群成员信息',
                      subtitle: '下拉或重试以刷新成员列表。',
                      actionLabel: '刷新',
                      onAction: () => _ensureMembers(force: true),
                    )
                  : filtered.isEmpty
                      ? const _EmptyBlock(
                          icon: Icons.search_off_rounded,
                          title: '没有找到成员',
                          subtitle: '换一个关键词试试。',
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(8, 2, 8, 16),
                          itemCount: filtered.length,
                          itemBuilder: (context, index) =>
                              _buildMemberRow(filtered[index], c),
                        ),
        ),
      ],
    );
  }

  Widget _buildMemberRow(UserInfo m, FlatColors c) {
    final name = m.displayName.isNotEmpty ? m.displayName : m.username;
    final isSelf = m.id == _selfId;
    final canEditTitle =
        isSelf || _canModerateRoom || room.canManage;
    final canRemove = m.role != 'owner' &&
        !isSelf &&
        (_canModerateRoom || room.canManage);
    final editing = _editingTitleUserId == m.id;
    return Container(
      margin: const EdgeInsets.only(bottom: 2),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(9)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              UiAvatar.size(
                name.isNotEmpty ? name : '成员',
                src: shellAbsUrl(controller, m.avatarUrl),
                size: 32,
                radius: 9,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                              height: 1.3,
                            ),
                          ),
                        ),
                        if (m.nickname.trim().isNotEmpty) ...[
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              '（${m.globalDisplayName.isNotEmpty ? m.globalDisplayName : name}）',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: c.textMuted,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ],
                        if (isSelf) ...[
                          const SizedBox(width: 4),
                          Text(
                            '我',
                            style: TextStyle(
                              fontSize: 11,
                              color: c.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    _memberBadges(m, c),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              if (canEditTitle && !editing)
                ShellIconAction(
                  icon: Icons.local_offer_outlined,
                  tooltip: '设置群头衔',
                  size: 28,
                  iconSize: 15,
                  onTap: _busyKey.isNotEmpty
                      ? null
                      : () => setState(() {
                            _editingTitleUserId = m.id;
                            _titleDraftCtrl.text = m.title;
                          }),
                ),
              if (canRemove)
                ShellIconAction(
                  icon: Icons.remove_circle_outline,
                  tooltip: '移出群聊',
                  size: 28,
                  iconSize: 16,
                  color: c.danger,
                  onTap: _busyKey.isNotEmpty ? null : () => _removeMember(m),
                ),
            ],
          ),
          if (editing)
            Padding(
              padding: const EdgeInsets.only(left: 40, top: 6),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 30,
                      child: TextField(
                        controller: _titleDraftCtrl,
                        maxLength: 24,
                        autofocus: true,
                        style: TextStyle(fontSize: 12.5, color: c.textPrimary),
                        decoration: _compactInput(c, '输入群头衔（24字以内）'),
                        onSubmitted: (_) => _saveMemberTitle(m),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  ShellTextButton(
                    label: _busyKey == 'title-${m.id}' ? '保存中…' : '保存',
                    onTap: _busyKey.isNotEmpty ? null : () => _saveMemberTitle(m),
                    fontSize: 12,
                  ),
                  ShellTextButton(
                    label: '取消',
                    color: c.textMuted,
                    onTap: () => setState(() {
                      _editingTitleUserId = 0;
                      _titleDraftCtrl.clear();
                    }),
                    fontSize: 12,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // --------------------------------- Invite ---------------------------------

  Widget _buildInvite(BuildContext context, FlatColors c) {
    final memberIds = widget.members.map((m) => m.id).toSet();
    final q = _memberSearchCtrl.text.trim().toLowerCase();
    final candidates = controller.users.where((u) {
      if (u.id == _selfId || memberIds.contains(u.id)) return false;
      if (q.isEmpty) return true;
      return '${u.displayName} ${u.username}'.toLowerCase().contains(q);
    }).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: ShellSearchField(
            controller: _memberSearchCtrl,
            hint: '搜索要邀请的成员',
            height: 34,
            fontSize: 12.5,
            showClear: _memberSearchCtrl.text.isNotEmpty,
            onChanged: (_) => setState(() {}),
            onClear: () {
              _memberSearchCtrl.clear();
              setState(() {});
            },
          ),
        ),
        Expanded(
          child: widget.membersLoading && widget.members.isEmpty
              ? const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : candidates.isEmpty
                  ? _EmptyBlock(
                      icon: Icons.group_add_outlined,
                      title: widget.members.isEmpty && !widget.membersLoading
                          ? '暂无可邀请成员'
                          : (q.isEmpty ? '所有成员都已加入群聊' : '没有匹配的成员'),
                      subtitle: q.isEmpty ? '暂时没有其他可邀请的用户。' : '换一个关键词试试。',
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
                      itemCount: candidates.length,
                      itemBuilder: (context, index) {
                        final u = candidates[index];
                        final checked = _inviteSelected.contains(u.id);
                        final name = u.displayName.isNotEmpty
                            ? u.displayName
                            : u.username;
                        return InkWell(
                          onTap: _busyKey.isNotEmpty
                              ? null
                              : () => setState(() {
                                    if (!_inviteSelected.add(u.id)) {
                                      _inviteSelected.remove(u.id);
                                    }
                                  }),
                          borderRadius: BorderRadius.circular(9),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: checked ? c.accentSoft : Colors.transparent,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 26,
                                  height: 26,
                                  child: Checkbox(
                                    value: checked,
                                    onChanged: _busyKey.isNotEmpty
                                        ? null
                                        : (_) => setState(() {
                                              if (!_inviteSelected.add(u.id)) {
                                                _inviteSelected.remove(u.id);
                                              }
                                            }),
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                UiAvatar.size(
                                  name.isNotEmpty ? name : '成员',
                                  src: shellAbsUrl(controller, u.avatarUrl),
                                  size: 32,
                                  radius: 9,
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        '@${u.username}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: c.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.borderSubtle)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '已选 ${_inviteSelected.length} 人',
                  style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                ),
              ),
              UiButton(
                label: '邀请所选 (${_inviteSelected.length})',
                size: UiButtonSize.small,
                loading: _busyKey == 'invite',
                onPressed: _inviteSelected.isEmpty || _busyKey.isNotEmpty
                    ? null
                    : _submitInvite,
              ),
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------- Transfer --------------------------------

  Widget _buildTransfer(BuildContext context, FlatColors c) {
    final ownerId = () {
      for (final m in widget.members) {
        if (m.role == 'owner') return m.id;
      }
      return -1;
    }();
    final candidates = widget.members
        .where((m) => m.id != _selfId && m.role != 'owner' && m.id != ownerId)
        .toList();
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
            children: [
              Text(
                '选择一位群成员成为新群主。转让后，你将成为普通成员，此操作不可撤销。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.6,
                  color: c.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              if (widget.membersLoading && widget.members.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (candidates.isEmpty)
                _EmptyBlock(
                  icon: Icons.group_outlined,
                  title: '暂无可转让的成员',
                  subtitle: '群里还没有其他可以成为群主的成员。',
                )
              else
                for (final m in candidates)
                  _RadioMemberRow(
                    member: m,
                    controller: controller,
                    selected: _transferTargetId == m.id,
                    onTap: _busyKey.isNotEmpty
                        ? null
                        : () => setState(() => _transferTargetId = m.id),
                  ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.borderSubtle)),
          ),
          child: SizedBox(
            width: double.infinity,
            child: UiButton(
              label: _busyKey == 'transfer' ? '转让中…' : '确认转让',
              variant: UiButtonVariant.destructive,
              loading: _busyKey == 'transfer',
              onPressed: _transferTargetId == null || _busyKey.isNotEmpty
                  ? null
                  : _transferOwner,
            ),
          ),
        ),
      ],
    );
  }

  // -------------------------------- Settings --------------------------------

  Widget _buildSettings(BuildContext context, FlatColors c) {
    final settings = room.mySettings;
    final muted = controller.isRoomMuted(room) || settings.notifyMode == 'mute';
    final notifyMode = settings.notifyMode.isEmpty ? 'all' : settings.notifyMode;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 22),
      children: [
        if (_isDm)
          _DmProfileCard(controller: controller, room: room)
        else
          _buildMyMembership(c),
        const SizedBox(height: 16),
        _SettingsSection(
          title: '会话偏好',
          subtitle: '以下设置仅自己可见',
          children: [
            _InlineSettingField(
              label: _isDm ? '好友备注' : '群聊备注',
              hint: _isDm ? '添加备注名（100字以内）' : '设置群聊备注（100字以内）',
              controller: _remarkCtrl,
              maxLength: 100,
              busy: _busyKey == 'remark',
              onSave: _busyKey.isNotEmpty ? null : _saveRemark,
            ),
            _settingDivider(c),
            _SwitchRow(
              title: '置顶会话',
              subtitle: settings.isPinned ? '已置顶，显示在会话列表顶部' : '置顶后显示在会话列表顶部',
              value: settings.isPinned,
              enabled: _busyKey.isEmpty,
              onChanged: _togglePinned,
            ),
            _settingDivider(c),
            _SwitchRow(
              title: '消息免打扰',
              subtitle: muted ? '已开启，新消息不再提醒' : '开启后新消息不再提醒',
              value: muted,
              enabled: _busyKey.isEmpty,
              onChanged: _toggleMute,
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: '消息提醒方式',
          subtitle: '选择接收新消息提醒的方式',
          children: [
            _NotifyOption(
              title: '全部消息提醒',
              subtitle: '接收所有新消息的通知提醒',
              icon: Icons.notifications_none_rounded,
              selected: notifyMode == 'all',
              enabled: _busyKey.isEmpty,
              onTap: () => _setNotifyMode('all'),
            ),
            _NotifyOption(
              title: '仅@我时提醒',
              subtitle: '只有被@或提到我时才提醒',
              icon: Icons.alternate_email_rounded,
              selected: notifyMode == 'mention',
              enabled: _busyKey.isEmpty,
              onTap: () => _setNotifyMode('mention'),
            ),
            _NotifyOption(
              title: '消息免打扰',
              subtitle: '不接收任何新消息提醒',
              icon: Icons.notifications_off_outlined,
              selected: notifyMode == 'mute',
              enabled: _busyKey.isEmpty,
              onTap: () => _setNotifyMode('mute'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsSection(
          title: '消息管理',
          children: [
            _MenuRow(
              icon: Icons.delete_outline_rounded,
              label: '清空聊天记录',
              danger: true,
              trailingText: _busyKey == 'clearHistory' ? '清空中…' : '',
              onTap: _busyKey.isEmpty ? _clearHistory : null,
            ),
          ],
        ),
        if (!_isDm) ...[
          const SizedBox(height: 16),
          _SettingsSection(
            title: '群组管理',
            children: [
              _MenuRow(
                icon: Icons.campaign_outlined,
                label: '查看群公告',
                onTap: () => _go('announcement'),
              ),
              _MenuRow(
                icon: Icons.edit_outlined,
                label: '编辑群资料',
                onTap: _canManageRoom && _busyKey.isEmpty ? _openEditor : null,
              ),
              _MenuRow(
                icon: Icons.people_outline,
                label: '群成员与头衔',
                onTap: () => _go('members'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _SettingsSection(
            title: '危险操作',
            children: [
              if (_canManageRoom)
                _MenuRow(
                  icon: Icons.swap_horiz_rounded,
                  label: '转让群主',
                  danger: true,
                  onTap: _busyKey.isEmpty ? () => _go('transfer') : null,
                ),
              if (_canManageRoom)
                _MenuRow(
                  icon: Icons.delete_forever_outlined,
                  label: '解散群聊',
                  danger: true,
                  onTap: _busyKey.isEmpty ? _dissolveGroup : null,
                )
              else
                _MenuRow(
                  icon: Icons.exit_to_app_rounded,
                  label: '退出群聊',
                  danger: true,
                  onTap: _busyKey.isEmpty ? _leaveGroup : null,
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildMyMembership(FlatColors c) {
    return _SettingsSection(
      title: '我在本群的信息',
      subtitle: '昵称和头衔仅在本群内展示',
      children: [
        _InlineSettingField(
          label: '本群昵称',
          hint: '默认使用全局昵称（32字以内）',
          controller: _nicknameCtrl,
          maxLength: 32,
          busy: _busyKey == 'membership',
          onSave: _busyKey.isNotEmpty ? null : _saveMembership,
        ),
        const SizedBox(height: 4),
        _InlineSettingField(
          label: '我的群头衔',
          hint: '例如：设计师（24字以内）',
          controller: _myTitleCtrl,
          maxLength: 24,
          busy: _busyKey == 'membership',
          onSave: _busyKey.isNotEmpty ? null : _saveMembership,
        ),
        const SizedBox(height: 2),
        Text(
          '离开页面后自动保存；群头衔会显示在群成员列表和消息旁。',
          style: TextStyle(fontSize: 11.5, height: 1.5, color: c.textMuted),
        ),
      ],
    );
  }

  Widget _settingDivider(FlatColors c) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Divider(height: 1, thickness: 1, color: c.borderSubtle),
      );

  // ---------------------------------- Files ---------------------------------

  Widget _buildFiles(BuildContext context, FlatColors c) {
    const tabs = <List<String>>[
      ['all', '全部'],
      ['image', '图片'],
      ['video', '视频'],
      ['file', '文件'],
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: ShellSearchField(
            controller: _fileSearchCtrl,
            hint: '搜索文件名',
            height: 34,
            fontSize: 12.5,
            showClear: _fileSearchCtrl.text.isNotEmpty,
            onChanged: (_) {
              setState(() {});
              _fileDebounce.run(() {
                if (mounted) _loadFiles(reset: true);
              });
            },
            onClear: () {
              _fileSearchCtrl.clear();
              _fileDebounce.cancel();
              setState(() {});
              _loadFiles(reset: true);
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
          child: Row(
            children: [
              for (final tab in tabs)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: _TabChip(
                      label: tab[1],
                      selected: _fileKind == tab[0],
                      onTap: () {
                        if (_fileKind == tab[0]) return;
                        setState(() => _fileKind = tab[0]);
                        _loadFiles(reset: true);
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: _filesLoading && _files.isEmpty
              ? Center(
                  child: Text(
                    '正在加载文件…',
                    style: TextStyle(fontSize: 12.5, color: c.textMuted),
                  ),
                )
              : _filesError != null && _files.isEmpty
                  ? _EmptyBlock(
                      icon: Icons.folder_outlined,
                      title: '文件加载失败',
                      subtitle: _filesError!,
                      actionLabel: '重试',
                      onAction: () => _loadFiles(reset: true),
                    )
                  : _files.isEmpty
                      ? const _EmptyBlock(
                          icon: Icons.folder_outlined,
                          title: '暂无相关文件',
                          subtitle: '群里分享的文件、图片和视频会显示在这里。',
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
                          itemCount: _files.length + (_filesHasMore ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index >= _files.length) {
                              return _LoadMoreButton(
                                loading: _filesLoading,
                                onTap: () => _loadFiles(reset: false),
                              );
                            }
                            return _FileRow(
                              controller: controller,
                              file: _files[index],
                              onJump: () => _jump(_files[index].messageId),
                            );
                          },
                        ),
        ),
      ],
    );
  }

  Widget _buildAlbum(BuildContext context, FlatColors c) {
    if (_albumLoading && _album.isEmpty) {
      return Center(
        child: Text(
          '正在加载相册…',
          style: TextStyle(fontSize: 12.5, color: c.textMuted),
        ),
      );
    }
    if (_albumError != null && _album.isEmpty) {
      return _EmptyBlock(
        icon: Icons.photo_library_outlined,
        title: '群相册加载失败',
        subtitle: _albumError!,
        actionLabel: '重试',
        onAction: () => _loadAlbum(reset: true),
      );
    }
    if (_album.isEmpty) {
      return const _EmptyBlock(
        icon: Icons.photo_library_outlined,
        title: '群里还没有分享过图片',
        subtitle: '聊天中发送的图片会自动汇集到这里。',
      );
    }
    final images = _album.where((f) => f.isImage && f.url.isNotEmpty).toList();
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
          sliver: images.isEmpty
              ? SliverToBoxAdapter(
                  child: _EmptyBlock(
                    icon: Icons.photo_library_outlined,
                    title: '群里还没有分享过图片',
                    subtitle: '聊天中发送的图片会自动汇集到这里。',
                  ),
                )
              : SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 6,
                    crossAxisSpacing: 6,
                    childAspectRatio: 1,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final file = images[index];
                      final url = shellAbsUrl(controller, file.url);
                      return Tooltip(
                        message: '定位到图片消息',
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => _jump(file.messageId),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(9),
                              child: Container(
                                color: c.bgSurface2,
                                child: LayoutBuilder(
                                  builder: (context, constraints) {
                                    final dpr =
                                        MediaQuery.devicePixelRatioOf(context);
                                    final cellW = constraints.maxWidth;
                                    return Image.network(
                                      url,
                                      cacheWidth: cellW.isFinite && cellW > 0
                                          ? (cellW * dpr).round()
                                          : null,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Center(
                                        child: Icon(
                                          Icons.image_outlined,
                                          size: 22,
                                          color: c.textMuted,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                    childCount: images.length,
                  ),
                ),
        ),
        if (_albumHasMore)
          SliverToBoxAdapter(
            child: _LoadMoreButton(
              loading: _albumLoading,
              onTap: () => _loadAlbum(reset: false),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 12)),
      ],
    );
  }

  // -------------------------------- Essences --------------------------------

  Widget _buildEssences(BuildContext context, FlatColors c) {
    if (_essenceLoading && _essences.isEmpty) {
      return Center(
        child: Text(
          '正在加载群精华…',
          style: TextStyle(fontSize: 12.5, color: c.textMuted),
        ),
      );
    }
    if (_essenceError != null && _essences.isEmpty) {
      return _EmptyBlock(
        icon: Icons.star_border_rounded,
        title: '群精华加载失败',
        subtitle: _essenceError!,
        actionLabel: '重试',
        onAction: () => _loadEssences(reset: true),
      );
    }
    if (_essences.isEmpty) {
      return const _EmptyBlock(
        icon: Icons.star_border_rounded,
        title: '暂无群精华',
        subtitle: '群主或管理员可在消息上点击星标添加。',
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 16),
      itemCount: _essences.length + (_essenceHasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= _essences.length) {
          return _LoadMoreButton(
            loading: _essenceLoading,
            onTap: () => _loadEssences(reset: false),
          );
        }
        final item = _essences[index];
        final senderName = item.sender.displayName.isNotEmpty
            ? item.sender.displayName
            : item.sender.username;
        final att = item.attachment;
        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.fromLTRB(11, 10, 11, 8),
          decoration: BoxDecoration(
            color: c.bgSurface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  UiAvatar.size(
                    senderName.isNotEmpty ? senderName : '成员',
                    src: shellAbsUrl(controller, item.sender.avatarUrl),
                    size: 28,
                    radius: 8,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      senderName.isNotEmpty ? senderName : '成员',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                  if (att != null)
                    Text(
                      formatBytes(att.size),
                      style: TextStyle(fontSize: 11, color: c.textMuted),
                    ),
                ],
              ),
              if (item.content.trim().isNotEmpty) ...[
                const SizedBox(height: 7),
                Text(
                  item.content.trim(),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    color: c.textSecondary,
                  ),
                ),
              ],
              if (att != null && att.name.trim().isNotEmpty) ...[
                const SizedBox(height: 7),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  decoration: BoxDecoration(
                    color: c.bgInput,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        att.isImage
                            ? Icons.image_outlined
                            : Icons.attach_file_rounded,
                        size: 14,
                        color: c.textMuted,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          att.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  ShellTextButton(
                    label: '定位原文',
                    onTap: _busyKey.isEmpty ? () => _jump(item.id) : null,
                  ),
                  if (_canModerateRoom)
                    ShellTextButton(
                      label: _busyKey == 'remove-essence-${item.id}'
                          ? '处理中…'
                          : '取消精华',
                      danger: true,
                      onTap: _busyKey.isEmpty
                          ? () => _removeEssence(item)
                          : null,
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  // ------------------------------ Announcement ------------------------------

  Widget _buildAnnouncement(BuildContext context, FlatColors c) {
    final canModerate = _canModerateRoom || room.canManage;
    final items = controller.announcementsByRoom[room.id] ??
        const <ChannelAnnouncement>[];
    final loading = controller.announcementsLoading.contains(room.id);
    final error = controller.announcementsError[room.id];
    final hasLoaded = controller.announcementsByRoom.containsKey(room.id);

    Widget listArea;
    if (loading && !hasLoaded) {
      listArea = Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.2, color: c.accent),
        ),
      );
    } else if (error != null && error.isNotEmpty && items.isEmpty) {
      listArea = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded, size: 28, color: c.textMuted),
              const SizedBox(height: 8),
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: c.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              UiButton(
                label: '重试',
                icon: Icons.refresh_rounded,
                variant: UiButtonVariant.secondary,
                size: UiButtonSize.small,
                onPressed: () => controller.loadAnnouncements(room.id),
              ),
            ],
          ),
        ),
      );
    } else if (items.isEmpty) {
      listArea = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.campaign_outlined, size: 30, color: c.textMuted),
              const SizedBox(height: 8),
              Text(
                '暂无群公告',
                style: TextStyle(fontSize: 13, color: c.textMuted),
              ),
            ],
          ),
        ),
      );
    } else {
      final showHeader =
          loading || (error != null && error.isNotEmpty);
      final headerCount = showHeader ? 1 : 0;
      listArea = ListView.builder(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
        itemCount: items.length + headerCount,
        itemBuilder: (context, index) {
          if (showHeader && index == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (loading)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        minHeight: 2,
                        color: c.accent,
                        backgroundColor: c.borderSubtle,
                      ),
                    ),
                  ),
                if (error != null && error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            error,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: c.danger),
                          ),
                        ),
                        ShellTextButton(
                          label: '重试',
                          onTap: () =>
                              controller.loadAnnouncements(room.id),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          }
          final itemIndex = index - headerCount;
          final item = items[itemIndex];
          return Padding(
            padding: EdgeInsets.only(
              bottom: itemIndex == items.length - 1 ? 0 : 10,
            ),
            child: _AnnouncementCard(
              key: ValueKey<int>(item.id),
              item: item,
              isLatest: itemIndex == 0,
              canDelete: canModerate && item.id > 0,
              deleting: _busyKey == 'delete-announcement-${item.id}',
              timeLabel: _formatAnnouncementTime(item.createdAt),
              onDelete: () => _deleteAnnouncement(item),
            ),
          );
        },
      );
    }

    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: c.border),
    );
    return Column(
      children: [
        Expanded(child: listArea),
        if (canModerate)
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: c.borderSubtle)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _announcementCtrl,
                  enabled: _busyKey.isEmpty,
                  maxLength: 2000,
                  minLines: 4,
                  maxLines: 8,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: c.textPrimary,
                  ),
                  decoration: InputDecoration(
                    hintText: '填写新公告内容，发布后所有群成员可见',
                    hintStyle: TextStyle(fontSize: 13, color: c.textMuted),
                    filled: true,
                    fillColor: c.bgInput,
                    counterStyle:
                        TextStyle(fontSize: 11, color: c.textMuted),
                    contentPadding: const EdgeInsets.all(11),
                    border: border,
                    enabledBorder: border,
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: c.accent, width: 1.4),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: UiButton(
                    label:
                        _busyKey == 'announcement' ? '发布中…' : '发布公告',
                    icon: Icons.send_rounded,
                    size: UiButtonSize.small,
                    loading: _busyKey == 'announcement',
                    onPressed: _busyKey.isEmpty ? _publishAnnouncement : null,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  String _announcementTrailing() {
    final list = controller.announcementsByRoom[room.id];
    if (list != null && list.isNotEmpty) {
      return list.length > 1 ? '共 ${list.length} 条' : '查看';
    }
    return room.announcement.trim().isEmpty ? '暂无' : '查看';
  }

  String _formatAnnouncementTime(DateTime? dt) {
    if (dt == null) return '时间未知';
    final local = dt.toLocal();
    String p(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${p(local.month)}-${p(local.day)} ${p(local.hour)}:${p(local.minute)}';
  }
}

// -----------------------------------------------------------------------------
// Reusable local widgets
// -----------------------------------------------------------------------------

InputDecoration _compactInput(FlatColors c, String hint) {
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: BorderSide(color: c.border),
  );
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(fontSize: 12, color: c.textMuted),
    counterText: '',
    filled: true,
    fillColor: c.bgInput,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
    border: border,
    enabledBorder: border,
    disabledBorder: border,
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: c.accent, width: 1.3),
    ),
  );
}

class _CopyLinkRow extends StatelessWidget {
  const _CopyLinkRow({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          decoration: BoxDecoration(
            color: c.bgSurface,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              Icon(Icons.link_rounded, size: 17, color: c.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '复制群聊链接',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: c.textPrimary,
                  ),
                ),
              ),
              Icon(Icons.copy_rounded, size: 15, color: c.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToolItem {
  const _ToolItem({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

class _ToolGrid extends StatelessWidget {
  const _ToolGrid({required this.items});

  final List<_ToolItem> items;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Row(
      children: [
        for (final item in items)
          Expanded(
            child: _HoverTap(
              onTap: item.onTap,
              builder: (hover) => Column(
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 110),
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: hover ? c.accentSoft : c.bgSurface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: hover ? c.accent : c.border,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Icon(item.icon, size: 19, color: c.accent),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _HoverTap extends StatefulWidget {
  const _HoverTap({required this.onTap, required this.builder});

  final VoidCallback? onTap;
  final Widget Function(bool hover) builder;

  @override
  State<_HoverTap> createState() => _HoverTapState();
}

class _HoverTapState extends State<_HoverTap> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: widget.builder(enabled && _hover),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({
    required this.title,
    this.trailing,
    this.onTrailingTap,
  });

  final String title;
  final String? trailing;
  final VoidCallback? onTrailingTap;

  @override
  Widget build(BuildContext context) {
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
            onTrailingTap != null
                ? ShellTextButton(
                    label: trailing!,
                    fontSize: 11.5,
                    color: c.textMuted,
                    onTap: onTrailingTap,
                  )
                : Text(
                    trailing!,
                    style: TextStyle(fontSize: 11.5, color: c.textMuted),
                  ),
        ],
      ),
    );
  }
}

class _AvatarGrid extends StatelessWidget {
  const _AvatarGrid({
    required this.members,
    required this.controller,
    this.showInviteTile = false,
    this.onInvite,
    this.onMemberTap,
    this.threeColumns = false,
  });

  final List<UserInfo> members;
  final AppController controller;
  final bool showInviteTile;
  final VoidCallback? onInvite;
  final ValueChanged<UserInfo>? onMemberTap;
  final bool threeColumns;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final children = <Widget>[
      for (final m in members)
        _HoverTap(
          onTap: onMemberTap == null ? null : () => onMemberTap!(m),
          builder: (hover) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              UiAvatar.size(
                m.displayName.isNotEmpty ? m.displayName : m.username,
                src: shellAbsUrl(controller, m.avatarUrl),
                size: 38,
                radius: 11,
              ),
              const SizedBox(height: 5),
              Text(
                m.displayName.isNotEmpty ? m.displayName : m.username,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  color: hover ? c.accent : c.textSecondary,
                ),
              ),
            ],
          ),
        ),
      if (showInviteTile)
        _HoverTap(
          onTap: onInvite,
          builder: (hover) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: hover ? c.accentSoft : c.bgSurface,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: hover ? c.accent : c.border),
                ),
                alignment: Alignment.center,
                child: Icon(Icons.add, size: 18, color: c.accent),
              ),
              const SizedBox(height: 5),
              Text(
                '邀请',
                style: TextStyle(
                  fontSize: 11,
                  color: hover ? c.accent : c.textMuted,
                ),
              ),
            ],
          ),
        ),
    ];
    if (children.isEmpty) {
      return Text(
        '暂无成员',
        style: TextStyle(fontSize: 12, color: c.textMuted),
      );
    }
    final cols = threeColumns ? 4 : 5;
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i += cols) {
      final row = <Widget>[];
      for (var j = 0; j < cols; j++) {
        row.add(Expanded(
          child: i + j < children.length ? children[i + j] : const SizedBox(),
        ));
      }
      rows.add(Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: row,
        ),
      ));
    }
    return Column(children: rows);
  }
}

class _AnnouncementCard extends StatelessWidget {
  const _AnnouncementCard({
    super.key,
    required this.item,
    required this.isLatest,
    required this.canDelete,
    required this.deleting,
    required this.timeLabel,
    required this.onDelete,
  });

  final ChannelAnnouncement item;
  final bool isLatest;
  final bool canDelete;
  final bool deleting;
  final String timeLabel;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final creator =
        item.creatorName.trim().isEmpty ? '管理员' : item.creatorName.trim();
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration:
          reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, 6 * (1 - t)),
          child: child,
        ),
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 11),
        decoration: BoxDecoration(
          color: c.bgSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isLatest
                ? c.accent.withValues(alpha: 0.45)
                : c.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.campaign_outlined, size: 15, color: c.accent),
                const SizedBox(width: 6),
                if (isLatest) ...[
                  Container(
                    height: 18,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      color: c.accentSoft,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '最新',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            height: 1,
                            color: c.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    timeLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.3,
                      color: c.textMuted,
                    ),
                  ),
                ),
                if (canDelete)
                  ShellIconAction(
                    icon: Icons.delete_outline_rounded,
                    tooltip: deleting ? '删除中…' : '删除公告',
                    onTap: deleting ? null : onDelete,
                    size: 28,
                    iconSize: 16,
                  ),
              ],
            ),
            const SizedBox(height: 6),
            SelectableText(
              item.content,
              style: TextStyle(
                fontSize: 13,
                height: 1.65,
                color: c.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.person_outline_rounded,
                  size: 13,
                  color: c.textMuted,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    creator,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                      color: c.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AnnouncementPreview extends StatelessWidget {
  const _AnnouncementPreview({required this.room, required this.onTap});

  final Room room;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final text = room.announcement.trim();
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          decoration: BoxDecoration(
            color: c.bgSurface,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              Icon(Icons.campaign_outlined, size: 17, color: c.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text.isEmpty ? '暂无群公告' : text.replaceAll(RegExp(r'\s+'), ' '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: text.isEmpty ? c.textMuted : c.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, size: 17, color: c.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    this.onTap,
    this.danger = false,
    this.trailingText = '',
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool danger;
  final String trailingText;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final enabled = onTap != null;
    final fg = danger ? c.danger : c.textPrimary;
    return _HoverTap(
      onTap: onTap,
      builder: (hover) => AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: hover ? (danger ? c.dangerSoft : c.bgHover) : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 17,
              color: enabled ? (danger ? c.danger : c.textSecondary) : c.textMuted,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: enabled ? fg : c.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            if (trailingText.isNotEmpty)
              Text(
                trailingText,
                style: TextStyle(fontSize: 11.5, color: c.textMuted),
              )
            else if (enabled)
              Icon(Icons.chevron_right_rounded, size: 17, color: c.textMuted),
          ],
        ),
      ),
    );
  }
}

class _EmptyBlock extends StatelessWidget {
  const _EmptyBlock({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: c.bgSurface2,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: c.borderSubtle),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 21, color: c.textMuted),
            ),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: c.textSecondary,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, height: 1.55, color: c.textMuted),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 10),
              UiButton(
                label: actionLabel!,
                variant: UiButtonVariant.secondary,
                size: UiButtonSize.small,
                onPressed: onAction,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RadioMemberRow extends StatelessWidget {
  const _RadioMemberRow({
    required this.member,
    required this.controller,
    required this.selected,
    required this.onTap,
  });

  final UserInfo member;
  final AppController controller;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final name =
        member.displayName.isNotEmpty ? member.displayName : member.username;
    return _HoverTap(
      onTap: onTap,
      builder: (hover) => Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? c.accentSoft
              : (hover ? c.bgHover : Colors.transparent),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? c.accent : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 18,
              color: selected ? c.accent : c.textMuted,
            ),
            const SizedBox(width: 8),
            UiAvatar.size(
              name.isNotEmpty ? name : '成员',
              src: shellAbsUrl(controller, member.avatarUrl),
              size: 32,
              radius: 9,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: selected ? c.accent : c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '@${member.username}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: c.textMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DmProfileCard extends StatelessWidget {
  const _DmProfileCard({required this.controller, required this.room});

  final AppController controller;
  final Room room;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final other = room.otherUser;
    final name = other?.displayName.isNotEmpty == true
        ? other!.displayName
        : (room.name.isNotEmpty ? room.name : '私聊');
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          UiAvatar.size(
            name,
            src: shellAbsUrl(
              controller,
              other?.avatarUrl.isNotEmpty == true
                  ? other!.avatarUrl
                  : room.avatarUrl,
            ),
            size: 54,
            radius: 14,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '@${other?.username ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: c.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.children,
    this.subtitle = '',
  });

  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 7),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.textSecondary,
                ),
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11.5, color: c.textMuted),
                ),
              ],
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
          decoration: BoxDecoration(
            color: c.bgSurface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: c.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    );
  }
}

class _InlineSettingField extends StatelessWidget {
  const _InlineSettingField({
    required this.label,
    required this.hint,
    required this.controller,
    required this.maxLength,
    required this.onSave,
    this.busy = false,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final int maxLength;
  final VoidCallback? onSave;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(height: 5),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 34,
                child: TextField(
                  controller: controller,
                  enabled: !busy,
                  maxLength: maxLength,
                  style: TextStyle(fontSize: 12.5, color: c.textPrimary),
                  decoration: _compactInput(c, hint),
                  onSubmitted: (_) => onSave?.call(),
                ),
              ),
            ),
            const SizedBox(width: 6),
            ShellTextButton(
              label: busy ? '保存中…' : '保存',
              fontSize: 12,
              onTap: onSave,
            ),
          ],
        ),
      ],
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(fontSize: 11.5, height: 1.4, color: c.textMuted),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        ShellFlatSwitch(
          value: value,
          enabled: enabled,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _NotifyOption extends StatelessWidget {
  const _NotifyOption({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.enabled = true,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: _HoverTap(
        onTap: enabled ? onTap : null,
        builder: (hover) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? c.accentSoft
                : (hover ? c.bgHover : Colors.transparent),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected ? c.accent : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 17,
                color: selected ? c.accent : c.textMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: selected ? c.accent : c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 11, color: c.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 17,
                color: selected ? c.accent : c.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return _HoverTap(
      onTap: onTap,
      builder: (hover) => AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? c.accentSoft : (hover ? c.bgHover : c.bgInput),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? c.accent : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? c.accent : c.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.controller,
    required this.file,
    required this.onJump,
  });

  final AppController controller;
  final RoomFile file;
  final VoidCallback onJump;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final meta = <String>[];
    if (file.sender.displayName.isNotEmpty) {
      meta.add(file.sender.displayName);
    } else if (file.sender.username.isNotEmpty) {
      meta.add(file.sender.username);
    }
    final size = formatBytes(file.size);
    if (size.isNotEmpty) meta.add(size);
    final url = shellAbsUrl(controller, file.url);
    return _HoverTap(
      onTap: onJump,
      builder: (hover) => Container(
        margin: const EdgeInsets.only(bottom: 3),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: BoxDecoration(
          color: hover ? c.bgHover : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                width: 38,
                height: 38,
                color: c.bgSurface2,
                alignment: Alignment.center,
                child: file.isImage && url.isNotEmpty
                    ? Image.network(
                        url,
                        width: 38,
                        height: 38,
                        cacheWidth:
                            (38 * MediaQuery.devicePixelRatioOf(context))
                                .round(),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Icon(
                          Icons.image_outlined,
                          size: 19,
                          color: c.textMuted,
                        ),
                      )
                    : Icon(
                        _iconFor(file),
                        size: 19,
                        color: c.textMuted,
                      ),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    file.name.trim().isEmpty ? '未命名文件' : file.name.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta.isEmpty ? '点击定位消息' : meta.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: c.textMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            ShellTextButton(
              label: '定位',
              fontSize: 11.5,
              onTap: onJump,
            ),
          ],
        ),
      ),
    );
  }

  IconData _iconFor(RoomFile f) {
    final type = f.type.toLowerCase();
    if (type.startsWith('video/')) return Icons.movie_outlined;
    if (type.startsWith('audio/')) return Icons.music_note_outlined;
    if (type.contains('zip') || type.contains('rar') || type.contains('7z')) {
      return Icons.folder_outlined;
    }
    if (type.startsWith('image/')) return Icons.image_outlined;
    return Icons.insert_drive_file_outlined;
  }
}

class _LoadMoreButton extends StatelessWidget {
  const _LoadMoreButton({required this.loading, required this.onTap});

  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: ShellTextButton(
          label: loading ? '加载中…' : '加载更多',
          color: c.textSecondary,
          fontSize: 12,
          onTap: loading ? null : onTap,
        ),
      ),
    );
  }
}
