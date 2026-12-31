import 'dart:async';
import 'dart:io' show File, FileSystemEntity, FileSystemEntityType, Platform;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/pending_attachments.dart';
import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';
import 'call_widgets.dart';
import 'message_composer.dart';
import 'message_list.dart';

String _absUrl(AppController controller, String url) {
  if (url.isEmpty) return '';
  if (url.startsWith('http://') || url.startsWith('https://')) return url;
  return controller.api.absoluteUrl(url);
}

/// 按会话保存的输入草稿：内存 Map 保证切换会话即时恢复，
/// 同时按 serverUrl / userId / roomKey 隔离写入 SharedPreferences。
final Map<String, String> _composerDraftMemory = <String, String>{};

String _composerDraftKey(AppController controller, String roomKey) {
  final serverUrl = (controller.serverUrl ?? '').trim();
  final userId = controller.session?.userId ?? 0;
  return 'bilinchat.composer.draft.$serverUrl|$userId|$roomKey';
}

String _errorTextOf(Object error) {
  if (error is ApiException) {
    final m = error.message.trim();
    return m.isNotEmpty ? m : '操作失败';
  }
  var text = '$error'.trim();
  if (text.startsWith('Exception: ')) {
    text = text.substring('Exception: '.length).trim();
  }
  return text.isEmpty ? '操作失败' : text;
}

/// Native port of the Web v3 chat room pane
/// (ChatHeader + MessageList + MessageComposer + context/join banners + toast).
class ChatRoomView extends StatefulWidget {
  const ChatRoomView({
    super.key,
    required this.controller,
    this.isCompact = false,
    this.onOpenSidePanel,
    this.onOpenInvite,
    this.onBack,
  });

  final AppController controller;
  final bool isCompact;
  final void Function(String view)? onOpenSidePanel;
  final VoidCallback? onOpenInvite;
  final VoidCallback? onBack;

  @override
  State<ChatRoomView> createState() => _ChatRoomViewState();
}

class _ChatRoomViewState extends State<ChatRoomView> {
  final TextEditingController _msgCtrl = TextEditingController();
  Message? _replyTarget;
  String _errorText = '';
  String _toastText = '';
  Timer? _toastTimer;
  bool _joining = false;
  bool _dragOverlayVisible = false;
  String _roomKey = '';
  String _draftStorageKey = '';
  bool _restoringDraft = false;
  int _draftLoadToken = 0;
  Future<void> _draftWriteQueue = Future<void>.value();

  bool get _supportsDesktopDrop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux);

  AppController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _roomKey = _controller.activeRoom?.roomKey ?? '';
    _controller.addListener(_onControllerChanged);
    _msgCtrl.addListener(_onMessageTextChanged);
    _restoreDraftForRoom(_roomKey);
  }

  @override
  void didUpdateWidget(covariant ChatRoomView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (_msgCtrl.text.isNotEmpty) _saveCurrentDraft(_msgCtrl.text);
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _roomKey = widget.controller.activeRoom?.roomKey ?? '';
      _replyTarget = null;
      _errorText = '';
      _joining = false;
      _dragOverlayVisible = false;
      _restoreDraftForRoom(_roomKey);
    }
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _draftLoadToken++;
    _controller.removeListener(_onControllerChanged);
    _msgCtrl.removeListener(_onMessageTextChanged);
    _msgCtrl.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Per-room composer drafts
  // ---------------------------------------------------------------------------

  void _setComposerText(String text) {
    _restoringDraft = true;
    try {
      _msgCtrl.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    } finally {
      _restoringDraft = false;
    }
  }

  void _onMessageTextChanged() {
    if (_restoringDraft) return;
    _draftLoadToken++;
    _saveCurrentDraft(_msgCtrl.text);
  }

  void _saveCurrentDraft(String text) {
    final key = _draftStorageKey;
    if (key.isEmpty) return;
    if (text.isEmpty) {
      _removeDraftByKey(key);
    } else {
      _composerDraftMemory[key] = text;
      _enqueueDraftWrite((prefs) => prefs.setString(key, text));
    }
  }

  void _removeDraftByKey(String key) {
    if (key.isEmpty) return;
    _composerDraftMemory.remove(key);
    _enqueueDraftWrite((prefs) => prefs.remove(key));
  }

  void _clearDraftAfterSendSuccess(String key, String sentRawText) {
    if (key.isEmpty) return;
    final existing = _composerDraftMemory[key];
    if (existing == null) return;
    if (key == _draftStorageKey && _msgCtrl.text.isNotEmpty) return;
    if (existing != sentRawText) return;
    _removeDraftByKey(key);
  }

  void _enqueueDraftWrite(
    Future<void> Function(SharedPreferences prefs) action,
  ) {
    _draftWriteQueue = _draftWriteQueue.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await action(prefs);
      } catch (_) {
        // 忽略本地草稿存储失败，内存草稿仍然可用。
      }
    });
  }

  void _restoreDraftForRoom(String roomKey) {
    final token = ++_draftLoadToken;
    _draftStorageKey = roomKey.isEmpty
        ? ''
        : _composerDraftKey(_controller, roomKey);
    final key = _draftStorageKey;
    if (key.isEmpty) {
      _setComposerText('');
      return;
    }
    final cached = _composerDraftMemory[key];
    if (cached != null) {
      _setComposerText(cached);
      return;
    }
    _setComposerText('');
    unawaited(_loadDraftFromPrefs(key, roomKey, token));
  }

  Future<void> _loadDraftFromPrefs(
    String key,
    String roomKey,
    int token,
  ) async {
    String stored = '';
    try {
      final prefs = await SharedPreferences.getInstance();
      stored = prefs.getString(key) ?? '';
    } catch (_) {
      return;
    }
    if (!mounted) return;
    if (token != _draftLoadToken) return;
    if (_roomKey != roomKey || _draftStorageKey != key) return;
    if (_msgCtrl.text.isNotEmpty) return;
    if (stored.isEmpty) return;
    _composerDraftMemory[key] = stored;
    _setComposerText(stored);
  }

  /// Reset all room-scoped composer state when the active room switches.
  /// Runs inside the controller notification before ListenableBuilder rebuilds.
  void _onControllerChanged() {
    final key = _controller.activeRoom?.roomKey ?? '';
    if (key != _roomKey) {
      // 离开旧会话时仅保存非空输入；空输入可能来自发送中的临时清空，
      // 不能在这里删除草稿（只有发送成功或用户清空才删除）。
      if (_msgCtrl.text.isNotEmpty) _saveCurrentDraft(_msgCtrl.text);
      _roomKey = key;
      _replyTarget = null;
      _errorText = '';
      _joining = false;
      _dragOverlayVisible = false;
      _restoreDraftForRoom(key);
      if (mounted) setState(() {});
      return;
    }
    // 当前引用目标被撤回：立即取消引用并提示（与 Web 行为一致）。
    final target = _replyTarget;
    if (target != null && _controller.isMessageRecalled(target.id)) {
      _replyTarget = null;
      if (mounted) {
        setState(() {});
        _showToast(AppController.recalledReplyNotice);
      }
    }
  }

  void _showToast(String message) {
    final text = message.trim();
    if (text.isEmpty || !mounted) return;
    _toastTimer?.cancel();
    setState(() => _toastText = text);
    _toastTimer = Timer(const Duration(milliseconds: 2800), () {
      _toastTimer = null;
      if (mounted) setState(() => _toastText = '');
    });
  }

  bool _canSendToRoom(Room room) => room.kind == 'dm' || room.isMember;

  bool _canAttachTo(Room room) =>
      _controller.site.features.uploads && _canSendToRoom(room);

  // ---------------------------------------------------------------------------
  // Sending & attachments
  // ---------------------------------------------------------------------------

  String _displayNameOf(UserInfo s) {
    if (s.displayName.isNotEmpty) return s.displayName;
    if (s.username.isNotEmpty) return s.username;
    return '成员';
  }

  Future<void> _send(MentionSelection selection) async {
    final c = _controller;
    final room = c.activeRoom;
    if (room == null || !_canSendToRoom(room)) return;
    final rawText = _msgCtrl.text;
    final text = rawText.trim();
    final sentDraftKey = _draftStorageKey;
    final replyTarget = _replyTarget;
    final replyRecalled =
        replyTarget != null && c.isMessageRecalled(replyTarget.id);
    if (replyRecalled) {
      if (mounted) {
        setState(() => _replyTarget = null);
        _showToast(AppController.recalledReplyNotice);
      }
    }
    final MessageQuote? quote =
        replyTarget != null && !replyRecalled && replyTarget.id > 0
        ? MessageQuote(
            kind: 'reply',
            messageId: replyTarget.id,
            channelId: room.id,
            senderName: _displayNameOf(replyTarget.sender),
            content: replyTarget.content,
            attachmentName: replyTarget.attachment?.name ?? '',
            attachmentType: replyTarget.attachment?.type ?? '',
            attachmentSize: replyTarget.attachment?.size ?? 0,
          )
        : null;
    final maxLen = c.site.features.maxMessageLength;
    if (maxLen > 0 && text.length > maxLen) {
      _showToast('消息长度超过上限（$maxLen 字）');
      return;
    }
    final pending = c.pendingAttachmentsForActiveRoom;
    if (pending.isNotEmpty) {
      // 待发送附件托盘：上传中或有失败项时阻塞发送，不清空输入。
      if (pending.hasUploading) {
        _showToast('附件上传中…');
        return;
      }
      if (pending.hasFailed) {
        _showToast('请先重试或移除上传失败的附件');
        return;
      }
      if (text.isEmpty && quote == null && pending.readyCount == 0) return;
      final roomKey = room.roomKey;
      final outcome = await c.sendPendingAttachments(
        room,
        text: text,
        quote: quote,
        mentionAll: selection.mentionAll,
        mentionUserIds: selection.mentionUserIds,
      );
      if (!mounted) return;
      if (_roomKey != roomKey) {
        if (outcome.error == null) {
          _clearDraftAfterSendSuccess(sentDraftKey, rawText);
        }
        return;
      }
      if (outcome.error != null) {
        final message = outcome.sentCount > 0
            ? '已发送 ${outcome.sentCount} 个附件，其余发送失败：${outcome.error}'
            : '发送失败：${outcome.error}';
        setState(() => _errorText = message);
        _showToast(message);
        // 失败：保留托盘（sendPendingAttachments 已保留未成功项）、输入文本、
        // 草稿与引用供重试。
        return;
      }
      // 仅全部成功后才清空输入、草稿与引用。
      _setComposerText('');
      _clearDraftAfterSendSuccess(sentDraftKey, rawText);
      setState(() {
        _replyTarget = null;
        _errorText = '';
      });
      return;
    }
    if (text.isEmpty && quote == null) return;
    // sendMessage adds the optimistic local row synchronously before awaiting
    // the network, so the composer can be cleared right away (Web behavior).
    final future = c.sendMessage(
      text,
      quote: quote,
      mentionAll: selection.mentionAll,
      mentionUserIds: selection.mentionUserIds,
    );
    _setComposerText('');
    if (mounted) {
      setState(() {
        _replyTarget = null;
        _errorText = '';
      });
    }
    final sentRoomKey = room.roomKey;
    try {
      await future;
      if (!mounted) return;
      _clearDraftAfterSendSuccess(sentDraftKey, rawText);
    } catch (e) {
      if (!mounted) return;
      if (_roomKey != sentRoomKey) return;
      final message = _errorTextOf(e);
      if (_msgCtrl.text.isEmpty && rawText.isNotEmpty) {
        _setComposerText(rawText);
        _saveCurrentDraft(rawText);
      }
      setState(() => _errorText = message);
      _showToast(message);
    }
  }

  void _startReply(Message m) {
    if (m.id <= 0) {
      _showToast('消息尚未发送完成，无法引用');
      return;
    }
    setState(() => _replyTarget = m);
  }

  void _cancelReply() {
    if (_replyTarget == null) return;
    setState(() => _replyTarget = null);
  }

  Future<void> _pickImage() => _pick(FileType.image);

  Future<void> _pickFile() => _pick(FileType.any);

  Future<void> _pick(FileType type) async {
    final room = _controller.activeRoom;
    if (room == null || !_canAttachTo(room)) return;
    if (_controller.pendingAttachmentsForActiveRoom.hasUploading) {
      _showToast('附件上传中…');
      return;
    }
    try {
      final result = await FilePicker.platform.pickFiles(
        type: type,
        withData: false,
        allowMultiple: true,
      );
      if (result == null || result.files.isEmpty) return;
      await _handlePickedFiles(result.files);
    } catch (e) {
      if (mounted) _showToast('选择文件失败：${_errorTextOf(e)}');
    }
  }

  Future<void> _pickCamera() async {
    final room = _controller.activeRoom;
    if (room == null || !_canAttachTo(room)) return;
    if (_controller.pendingAttachmentsForActiveRoom.hasUploading) {
      _showToast('附件上传中…');
      return;
    }
    try {
      final shot = await ImagePicker().pickImage(
        source: ImageSource.camera,
        imageQuality: 85,
        maxWidth: 1920,
      );
      if (!mounted) return;
      if (shot == null) {
        _showToast('已取消拍照');
        return;
      }
      await _handleXFiles(<XFile>[shot]);
    } on PlatformException catch (e) {
      if (!mounted) return;
      final detail = (e.message ?? '').trim();
      _showToast('拍照失败：${detail.isNotEmpty ? detail : '无法使用相机'}');
    } catch (e) {
      if (!mounted) return;
      _showToast('拍照失败：${_errorTextOf(e)}');
    }
  }

  Future<void> _pickGallery() async {
    final room = _controller.activeRoom;
    if (room == null || !_canAttachTo(room)) return;
    if (_controller.pendingAttachmentsForActiveRoom.hasUploading) {
      _showToast('附件上传中…');
      return;
    }
    try {
      final images = await ImagePicker().pickMultiImage(
        imageQuality: 85,
        maxWidth: 1920,
      );
      if (!mounted) return;
      if (images.isEmpty) {
        _showToast('未选择图片');
        return;
      }
      await _handleXFiles(images);
    } on PlatformException catch (e) {
      if (!mounted) return;
      final detail = (e.message ?? '').trim();
      _showToast('选择图片失败：${detail.isNotEmpty ? detail : '无法访问相册'}');
    } catch (e) {
      if (!mounted) return;
      _showToast('选择图片失败：${_errorTextOf(e)}');
    }
  }

  /// 把 image_picker / 拖放返回的 XFile 转成现有附件管线期望的 PlatformFile。
  /// 目录、缺失或无法读取的文件会被安全跳过并提示。
  Future<void> _handleXFiles(List<XFile> files) async {
    if (files.isEmpty) return;
    final converted = <PlatformFile>[];
    final problems = <String>[];
    for (final file in files) {
      final path = file.path;
      final rawName = file.name.trim();
      final displayName = rawName.isNotEmpty ? rawName : '附件';
      if (path.isEmpty) {
        problems.add('$displayName：无法读取文件路径');
        continue;
      }
      try {
        final type = FileSystemEntity.typeSync(path, followLinks: true);
        // 静默忽略拖入的目录，不作为附件。
        if (type == FileSystemEntityType.directory) continue;
        if (type != FileSystemEntityType.file) {
          continue;
        }
        final size = await File(path).length();
        converted.add(PlatformFile(name: displayName, path: path, size: size));
      } catch (e) {
        problems.add('$displayName：无法读取文件（${_errorTextOf(e)}）');
      }
    }
    if (converted.isNotEmpty) {
      await _handlePickedFiles(converted);
    }
    if (problems.isNotEmpty && mounted) {
      _showToast(
        problems.length == 1 ? problems.first : '${problems.length} 个文件无法读取',
      );
    }
  }

  Future<void> _handleDroppedFiles(DropDoneDetails details) async {
    if (!mounted) return;
    if (_dragOverlayVisible) {
      setState(() => _dragOverlayVisible = false);
    }
    final room = _controller.activeRoom;
    if (room == null) return;
    if (!_canAttachTo(room)) {
      _showToast('当前会话无法添加附件');
      return;
    }
    if (_controller.pendingAttachmentsForActiveRoom.hasUploading) {
      _showToast('附件上传中…');
      return;
    }
    if (details.files.isEmpty) return;
    await _handleXFiles(details.files);
  }

  /// 校验后把选中的文件加入待发送附件托盘并开始上传。
  /// 绝不自动发送消息：用户仍需点击发送（或按 Enter）。
  Future<void> _handlePickedFiles(List<PlatformFile> files) async {
    final c = _controller;
    final room = c.activeRoom;
    if (room == null || !_canAttachTo(room)) return;
    final roomKey = room.roomKey;
    final picked = <PendingFileInput>[];
    final noPath = <String>[];
    for (final file in files) {
      final displayName = file.name.isNotEmpty ? file.name : '附件';
      final path = file.path;
      if (path == null || path.isEmpty) {
        noPath.add('$displayName：无法读取文件路径');
        continue;
      }
      picked.add(
        PendingFileInput(path: path, name: displayName, size: 0, mime: ''),
      );
    }
    final result = await c.addPendingAttachments(room, picked);
    if (!mounted || _roomKey != roomKey) return;
    final rejected = <String>[...result.rejected, ...noPath];
    if (rejected.isNotEmpty) {
      _showIssueToastAndDialog(
        toast: rejected.length == 1
            ? rejected.first
            : '${rejected.length} 个文件未通过校验',
        title: '以下文件无法上传',
        intro: result.hasAdded
            ? '共 ${rejected.length} 个文件未通过校验，其余 ${result.added.length} 个已加入待发送附件并开始上传（不会自动发送）：'
            : '共 ${rejected.length} 个文件未通过校验：',
        lines: rejected,
      );
      return;
    }
    if (result.hasAdded) {
      _showToast(
        result.added.length == 1
            ? '已加入待发送附件：${result.added.first.name}'
            : '已加入 ${result.added.length} 个待发送附件',
      );
    }
  }

  void _showIssueToastAndDialog({
    required String toast,
    required String title,
    required String intro,
    required List<String> lines,
  }) {
    _showToast(toast);
    if (!mounted) return;
    unawaited(_showIssueDialog(title: title, intro: intro, lines: lines));
  }

  Future<void> _showIssueDialog({
    required String title,
    required String intro,
    required List<String> lines,
  }) {
    final c = FlatColors.of(context);
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 480),
          child: Material(
            color: c.bgElevated,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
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
                      Icon(
                        Icons.error_outline_rounded,
                        size: 19,
                        color: c.danger,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(ctx).maybePop(),
                        icon: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: c.textSecondary,
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, thickness: 1, color: c.borderSubtle),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (intro.isNotEmpty) ...[
                          Text(
                            intro,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.5,
                              color: c.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                        for (final line in lines)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Container(
                                    width: 4,
                                    height: 4,
                                    decoration: BoxDecoration(
                                      color: c.danger,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: SelectableText(
                                    line,
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 1.5,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      onPressed: () => Navigator.of(ctx).maybePop(),
                      style: FilledButton.styleFrom(
                        backgroundColor: c.accentFill,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        minimumSize: const Size(0, 34),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 8,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(9),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: const Text('知道了'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _clearError() {
    if (_errorText.isEmpty) return;
    setState(() => _errorText = '');
  }

  Future<void> _joinRoom(Room room) async {
    if (_joining) return;
    setState(() => _joining = true);
    try {
      await _controller.joinChannel(room.id);
      if (mounted) _showToast('已加入群组');
    } catch (e) {
      if (mounted) _showToast(_errorTextOf(e));
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  Future<void> _returnToLatest() async {
    try {
      await _controller.returnToLatest();
    } catch (e) {
      if (mounted) _showToast(_errorTextOf(e));
    }
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return ColoredBox(
      color: c.bgApp,
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final controller = _controller;
          final room = controller.activeRoom;
          final showOverlay =
              controller.inCallOverlay && controller.currentCall != null;
          final reduceMotion =
              MediaQuery.disableAnimationsOf(context) ||
              MediaQuery.accessibleNavigationOf(context);
          final switchDuration = reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 220);
          return Stack(
            children: [
              Positioned.fill(
                child: room == null
                    ? _buildNoRoom()
                    : _buildRoom(context, c, room),
              ),
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: switchDuration,
                  reverseDuration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (currentChild, previousChildren) => Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      ...previousChildren,
                      if (currentChild != null) currentChild,
                    ],
                  ),
                  transitionBuilder: (child, animation) {
                    if (reduceMotion) return child;
                    return FadeTransition(
                      opacity: animation,
                      child: ScaleTransition(
                        scale: Tween<double>(
                          begin: 0.975,
                          end: 1.0,
                        ).animate(animation),
                        child: child,
                      ),
                    );
                  },
                  child: showOverlay
                      ? CallOverlayView(
                          key: ValueKey<String>(
                            'call-overlay-${AppController.callIdOf(controller.currentCall)}',
                          ),
                          controller: controller,
                        )
                      : const SizedBox.shrink(
                          key: ValueKey<String>('call-overlay-none'),
                        ),
                ),
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: 28,
                child: IgnorePointer(
                  child: Center(
                    child: AnimatedSwitcher(
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 190),
                      reverseDuration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 140),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, animation) {
                        if (reduceMotion) return child;
                        final curved = CurvedAnimation(
                          parent: animation,
                          curve: Curves.easeOutCubic,
                        );
                        return FadeTransition(
                          opacity: curved,
                          child: SlideTransition(
                            position: Tween<Offset>(
                              begin: const Offset(0, 0.25),
                              end: Offset.zero,
                            ).animate(curved),
                            child: ScaleTransition(
                              scale: Tween<double>(
                                begin: 0.96,
                                end: 1.0,
                              ).animate(curved),
                              child: child,
                            ),
                          ),
                        );
                      },
                      child: _toastText.isEmpty
                          ? const SizedBox.shrink(
                              key: ValueKey<String>('toast-none'),
                            )
                          : _ToastBubble(
                              key: ValueKey<String>('toast-$_toastText'),
                              text: _toastText,
                            ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildNoRoom() {
    return const EmptyState(
      title: '选择一个会话开始聊天',
      subtitle: '从左侧会话列表选择联系人或群组，也可以新建群组或发起私信。',
      icon: Icons.chat_bubble_outline_rounded,
    );
  }

  Widget _buildRoom(BuildContext context, FlatColors c, Room room) {
    final controller = _controller;
    final isDm = room.kind == 'dm';
    final contextActive =
        controller.contextMode || (controller.highlightMessageId ?? 0) > 0;
    final canSend = _canSendToRoom(room);
    final roomKey = room.roomKey;

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ChatHeader(
          controller: controller,
          room: room,
          isCompact: widget.isCompact,
          onOpenSidePanel: widget.onOpenSidePanel,
          onOpenInvite: widget.onOpenInvite,
          onBack: widget.onBack,
        ),
        ActiveCallBanner(
          controller: controller,
          roomKind: room.kind,
          roomId: room.id,
        ),
        if (contextActive) _buildContextBar(c),
        if (!isDm && !room.isMember) _buildJoinBanner(c, room),
        Expanded(
          child: MessageList(
            key: ValueKey<String>('chat-messages-$roomKey'),
            controller: controller,
            room: room,
            onToast: _showToast,
            onQuote: _startReply,
          ),
        ),
        MessageComposer(
          key: ValueKey<String>('chat-composer-$roomKey'),
          controller: controller,
          room: room,
          textCtrl: _msgCtrl,
          pendingAttachments: controller.pendingAttachmentsForActiveRoom,
          replyTarget: _replyTarget,
          onCancelReply: _cancelReply,
          errorText: _errorText,
          disabled: !canSend,
          isCompact: widget.isCompact,
          onSend: (selection) => unawaited(_send(selection)),
          onPickImage: () => unawaited(_pickImage()),
          onPickFile: () => unawaited(_pickFile()),
          onPickCamera: () => unawaited(_pickCamera()),
          onPickGallery: () => unawaited(_pickGallery()),
          onRemovePendingAttachment: (id) {
            if (controller.activeRoom?.roomKey != roomKey) return;
            controller.removePendingAttachment(id);
          },
          onRetryPendingAttachment: (id) {
            if (controller.activeRoom?.roomKey != roomKey) return;
            unawaited(controller.retryPendingAttachment(id));
          },
          onClearError: _clearError,
        ),
      ],
    );
    if (!_supportsDesktopDrop) return body;
    return DropTarget(
      key: ValueKey<String>('chat-drop-target-$roomKey'),
      onDragEntered: (_) {
        if (!mounted || _dragOverlayVisible) return;
        if (!_canAttachTo(room)) return;
        setState(() => _dragOverlayVisible = true);
      },
      onDragExited: (_) {
        if (mounted && _dragOverlayVisible) {
          setState(() => _dragOverlayVisible = false);
        }
      },
      onDragDone: (details) => unawaited(_handleDroppedFiles(details)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          body,
          if (_dragOverlayVisible)
            Positioned.fill(child: IgnorePointer(child: _buildDropOverlay(c))),
        ],
      ),
    );
  }

  Widget _buildDropOverlay(FlatColors c) {
    return Container(
      color: c.accent.withValues(alpha: 0.12),
      alignment: Alignment.center,
      child: Container(
        margin: const EdgeInsets.all(16),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
        decoration: BoxDecoration(
          color: c.bgElevated.withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: c.accent, width: 1.5),
          boxShadow: [
            BoxShadow(
              color: c.shadowFloat,
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.upload_file_rounded, size: 30, color: c.accent),
            const SizedBox(height: 8),
            Text(
              '松开以发送文件',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                height: 1.35,
                color: c.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '文件会先加入待发送附件，点击发送后才会发出',
              style: TextStyle(fontSize: 12, height: 1.35, color: c.textMuted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContextBar(FlatColors c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: c.accentSoft,
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              '正在定位历史消息',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: c.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => unawaited(_returnToLatest()),
            style: TextButton.styleFrom(
              foregroundColor: c.accent,
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
            child: const Text('回到最新消息'),
          ),
        ],
      ),
    );
  }

  Widget _buildJoinBanner(FlatColors c, Room room) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: c.accentSoft,
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.info_outline_rounded, size: 16, color: c.accent),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              '你尚未加入该公开群组，加入后即可发言',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: c.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 10),
          FilledButton(
            onPressed: _joining ? null : () => unawaited(_joinRoom(room)),
            style: FilledButton.styleFrom(
              backgroundColor: c.accentFill,
              foregroundColor: Colors.white,
              disabledBackgroundColor: c.bgInput,
              disabledForegroundColor: c.textMuted,
              elevation: 0,
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              textStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
            child: Text(_joining ? '加入中…' : '加入群组'),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Toast
// ---------------------------------------------------------------------------

class _ToastBubble extends StatelessWidget {
  const _ToastBubble({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: c.bgElevated,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
          boxShadow: [
            BoxShadow(
              color: c.shadowFloat,
              blurRadius: 28,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: c.accent,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  height: 1.4,
                  color: c.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Chat header (with anchored grid dropdown)
// ---------------------------------------------------------------------------

class _SidePanelItem {
  const _SidePanelItem(this.label, this.icon, this.view);

  final String label;
  final IconData icon;
  final String view;
}

class _ChatHeader extends StatefulWidget {
  const _ChatHeader({
    required this.controller,
    required this.room,
    required this.isCompact,
    this.onOpenSidePanel,
    this.onOpenInvite,
    this.onBack,
  });

  final AppController controller;
  final Room room;
  final bool isCompact;
  final void Function(String view)? onOpenSidePanel;
  final VoidCallback? onOpenInvite;
  final VoidCallback? onBack;

  @override
  State<_ChatHeader> createState() => _ChatHeaderState();
}

class _ChatHeaderState extends State<_ChatHeader> {
  final LayerLink _menuLink = LayerLink();
  final OverlayPortalController _menuPortal = OverlayPortalController();
  bool _menuOpen = false;
  bool _titleHover = false;
  bool _callFlowBusy = false;

  @override
  void didUpdateWidget(covariant _ChatHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.room.roomKey != widget.room.roomKey ||
        (widget.isCompact && !oldWidget.isCompact)) {
      _menuPortal.hide();
      _menuOpen = false;
      _titleHover = false;
    }
  }

  void _toggleMenu() {
    if (widget.isCompact) return;
    if (_menuOpen) {
      _closeMenu();
      return;
    }
    setState(() => _menuOpen = true);
    _menuPortal.show();
  }

  void _closeMenu() {
    _menuPortal.hide();
    if (mounted && _menuOpen) setState(() => _menuOpen = false);
  }

  void _openView(String view) {
    _closeMenu();
    widget.onOpenSidePanel?.call(view);
  }

  Future<void> _startCall(
    BuildContext context,
    AppController controller,
    Room room,
    String kind,
  ) async {
    if (_callFlowBusy || controller.callActionBusy) return;
    // 非群成员不提供通话入口（DM 仍由服务端校验成员身份）。
    if (room.kind != 'dm' && !room.isMember) return;
    setState(() => _callFlowBusy = true);
    try {
      final existing = controller.activeCallForRoom(room.kind, room.id);
      if (existing != null) {
        await controller.joinCall(existing);
        return;
      }
      List<int> invitees;
      if (room.kind == 'dm') {
        final otherId = room.otherUser?.id ?? 0;
        invitees = otherId > 0 ? <int>[otherId] : <int>[];
      } else {
        String? loadError;
        var skipInvitees = false;
        while (true) {
          try {
            await controller.fetchMembers(room);
            loadError = null;
            break;
          } catch (e) {
            loadError = _errorTextOf(e);
          }
          if (!mounted || !context.mounted) return;
          final action = await showDialog<String>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('无法加载群成员'),
              content: Text(loadError ?? '加载群成员失败'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop('cancel'),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop('none'),
                  child: const Text('不邀请任何人直接发起'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop('retry'),
                  child: const Text('重试'),
                ),
              ],
            ),
          );
          if (!mounted || !context.mounted) return;
          if (action == 'retry') continue;
          if (action == 'none') {
            loadError = null;
            skipInvitees = true;
            break;
          }
          return;
        }
        if (!mounted || !context.mounted) return;
        final members = skipInvitees
            ? const <UserInfo>[]
            : (controller.roomMembers[room.roomKey] ?? const <UserInfo>[]);
        final selected = await showCallInviteDialog(
          context: context,
          controller: controller,
          kind: kind,
          members: members,
        );
        if (selected == null) return;
        invitees = selected.take(maxCallInvitees).toList();
      }
      if (!mounted || !context.mounted) return;
      final result = await controller.startCall(room, kind, invitees);
      if (result == null && mounted && context.mounted) {
        final msg = controller.lastError;
        if (msg != null && msg.isNotEmpty) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(msg)));
        }
      }
    } finally {
      if (mounted) setState(() => _callFlowBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final controller = widget.controller;
    final room = widget.room;
    final isDm = room.kind == 'dm';
    final height = widget.isCompact ? 58.0 : 64.0;
    final padH = widget.isCompact ? 10.0 : 16.0;
    final gap = widget.isCompact ? 8.0 : 11.0;

    final other = room.otherUser;
    final otherName = other == null
        ? ''
        : (other.displayName.isNotEmpty
              ? other.displayName
              : (other.username.isNotEmpty ? other.username : ''));
    final groupName = room.name.trim();

    final avatarFallback = isDm
        ? (otherName.isNotEmpty ? otherName : '聊')
        : (groupName.isNotEmpty ? groupName : '群');
    final baseTitle = isDm
        ? (otherName.isNotEmpty
              ? otherName
              : (groupName.isNotEmpty ? groupName : '私信'))
        : (groupName.isNotEmpty ? groupName : '群组');
    final members = controller.activeMembers;
    final count = members.isNotEmpty ? members.length : room.memberCount;
    final title = !isDm && count > 0 ? '$baseTitle ($count)' : baseTitle;

    final String subtitle;
    if (isDm) {
      final uname = other?.username ?? '';
      subtitle = uname.isNotEmpty ? '@$uname' : '私信';
    } else if (!room.isMember) {
      subtitle = '未加入';
    } else {
      final kindLabel = room.kind == 'private' ? '私有群组' : '公开群组';
      subtitle = '$count 名成员 · $kindLabel';
    }

    final avatarSize = widget.isCompact ? 36.0 : 42.0;
    final avatarRadius = widget.isCompact ? 11.0 : 12.0;
    final avatarSrc = _absUrl(controller, room.effectiveAvatarUrl);

    final ws = controller.wsStatus;
    Widget? wsBadge;
    if (ws == 'connecting') {
      wsBadge = const UiBadge(text: '连接中…', variant: UiBadgeVariant.secondary);
    } else if (ws == 'reconnecting') {
      wsBadge = const UiBadge(text: '正在重新连接…', variant: UiBadgeVariant.warning);
    } else if (ws == 'closed') {
      wsBadge = const UiBadge(text: '实时连接已断开', variant: UiBadgeVariant.warning);
    }

    return SizedBox(
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.bgSurface,
          border: Border(bottom: BorderSide(color: c.borderSubtle)),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: padH),
          child: Row(
            children: [
              if (widget.isCompact) ...[
                _HeaderIconButton(
                  icon: Icons.chevron_left_rounded,
                  tooltip: '返回会话列表',
                  compact: true,
                  onTap: widget.onBack ?? controller.closeActiveRoom,
                ),
                const SizedBox(width: 3),
              ],
              UiAvatar(
                fallback: avatarFallback,
                src: avatarSrc,
                width: avatarSize,
                height: avatarSize,
                borderRadius: avatarRadius,
                fontSize: widget.isCompact ? 14 : 15,
              ),
              SizedBox(width: gap),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: widget.isCompact
                      ? _buildStaticTitle(c, title, subtitle)
                      : CompositedTransformTarget(
                          link: _menuLink,
                          child: OverlayPortal(
                            controller: _menuPortal,
                            overlayChildBuilder: (overlayContext) =>
                                _buildMenuOverlay(c, isDm),
                            child: _buildTitleButton(c, title, subtitle),
                          ),
                        ),
                ),
              ),
              if (wsBadge != null) ...[const SizedBox(width: 6), wsBadge],
              if (!isDm && room.isMember) ...[
                const SizedBox(width: 4),
                _HeaderIconButton(
                  icon: Icons.person_add_alt_1_outlined,
                  tooltip: '邀请成员',
                  onTap: widget.onOpenInvite == null
                      ? null
                      : () {
                          _closeMenu();
                          widget.onOpenInvite?.call();
                        },
                ),
              ],
              const SizedBox(width: 2),
              if (isDm || room.isMember) ...[
                Builder(
                  builder: (_) {
                    final callDisabled =
                        _callFlowBusy || controller.callActionBusy;
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_callFlowBusy) ...[
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: c.accent,
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                        _HeaderIconButton(
                          icon: Icons.call_outlined,
                          tooltip: '语音通话',
                          onTap: callDisabled
                              ? null
                              : () => _startCall(
                                  context,
                                  controller,
                                  room,
                                  'voice',
                                ),
                        ),
                        _HeaderIconButton(
                          icon: Icons.videocam_outlined,
                          tooltip: '视频通话',
                          onTap: callDisabled
                              ? null
                              : () => _startCall(
                                  context,
                                  controller,
                                  room,
                                  'video',
                                ),
                        ),
                        _HeaderIconButton(
                          icon: Icons.screen_share_outlined,
                          tooltip: '共享屏幕',
                          onTap: callDisabled
                              ? null
                              : () => _startCall(
                                  context,
                                  controller,
                                  room,
                                  'screen',
                                ),
                        ),
                      ],
                    );
                  },
                ),
              ],
              if (widget.isCompact)
                _HeaderIconButton(
                  icon: Icons.more_horiz_rounded,
                  tooltip: isDm ? '私聊设置' : '群聊设置',
                  onTap: widget.onOpenSidePanel == null
                      ? null
                      : () {
                          _closeMenu();
                          widget.onOpenSidePanel?.call('settings');
                        },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStaticTitle(FlatColors c, String title, String subtitle) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              height: 1.25,
              color: c.textPrimary,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, height: 1.3, color: c.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildTitleButton(FlatColors c, String title, String subtitle) {
    final lit = _titleHover || _menuOpen;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (!_titleHover) setState(() => _titleHover = true);
      },
      onExit: (_) {
        if (_titleHover) setState(() => _titleHover = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleMenu,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: lit ? c.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 15,
                    color: lit ? c.accent : c.textMuted,
                  ),
                ],
              ),
              const SizedBox(height: 1),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, height: 1.3, color: c.textMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMenuOverlay(FlatColors c, bool isDm) {
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _closeMenu,
            ),
          ),
          CompositedTransformFollower(
            link: _menuLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomLeft,
            followerAnchor: Alignment.topLeft,
            offset: const Offset(0, 8),
            child: Focus(
              autofocus: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.escape) {
                  _closeMenu();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: _buildMenuPanel(c, isDm),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMenuPanel(FlatColors c, bool isDm) {
    final items = <_SidePanelItem>[
      _SidePanelItem(isDm ? '聊天文件' : '群文件', Icons.folder_outlined, 'files'),
      _SidePanelItem(
        isDm ? '聊天图片' : '群相册',
        Icons.photo_library_outlined,
        'album',
      ),
      if (!isDm) ...[
        const _SidePanelItem('群公告', Icons.campaign_outlined, 'announcement'),
        const _SidePanelItem('群主页', Icons.home_outlined, 'home'),
      ],
      _SidePanelItem(
        isDm ? '私聊设置' : '群聊设置',
        Icons.settings_outlined,
        'settings',
      ),
    ];

    return Container(
      width: 282,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: c.bgElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(
            color: c.shadowFloat,
            blurRadius: 30,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final item in items)
            SizedBox(
              width: 86,
              child: _HeaderMenuItem(
                label: item.label,
                icon: item.icon,
                onTap: () => _openView(item.view),
              ),
            ),
        ],
      ),
    );
  }
}

class _HeaderMenuItem extends StatefulWidget {
  const _HeaderMenuItem({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  State<_HeaderMenuItem> createState() => _HeaderMenuItemState();
}

class _HeaderMenuItemState extends State<_HeaderMenuItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (!_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (_hover) setState(() => _hover = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 7),
          decoration: BoxDecoration(
            color: _hover ? c.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _hover ? c.accentSoft : c.bgSurface2,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(widget.icon, size: 18, color: c.accent),
              ),
              const SizedBox(height: 6),
              Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  height: 1.25,
                  color: _hover ? c.textPrimary : c.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeaderIconButton extends StatefulWidget {
  const _HeaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.compact = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool compact;

  @override
  State<_HeaderIconButton> createState() => _HeaderIconButtonState();
}

class _HeaderIconButtonState extends State<_HeaderIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final enabled = widget.onTap != null;
    final size = widget.compact ? 30.0 : 34.0;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) {
          if (enabled && !_hover) setState(() => _hover = true);
        },
        onExit: (_) {
          if (_hover) setState(() => _hover = false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: enabled && _hover ? c.bgHover : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(
              widget.icon,
              size: widget.compact ? 21 : 20,
              color: !enabled
                  ? c.textMuted.withValues(alpha: 0.45)
                  : (_hover ? c.textPrimary : c.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}
