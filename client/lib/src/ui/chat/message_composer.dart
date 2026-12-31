import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models.dart';
import '../../core/pending_attachments.dart';
import '../../state/app_controller.dart';
import '../cached_image.dart';
import '../theme.dart';
import 'message_list.dart' show messageSnippet;

const String _sendModeStorageKey = 'bilinchat.composer.sendMode';

/// Picked mention payload emitted when the composer submits (port of
/// MessageComposer.vue `collectMentions`).
class MentionSelection {
  const MentionSelection({
    this.mentionAll = false,
    this.mentionUserIds = const <int>[],
  });

  final bool mentionAll;
  final List<int> mentionUserIds;
}

/// Port of components/chat/MessageComposer.vue (flat v3 variant).
class MessageComposer extends StatefulWidget {
  const MessageComposer({
    super.key,
    required this.controller,
    required this.room,
    required this.textCtrl,
    required this.onSend,
    required this.onPickImage,
    required this.onPickFile,
    this.onPickCamera,
    this.onPickGallery,
    required this.onRemovePendingAttachment,
    required this.onRetryPendingAttachment,
    required this.onClearError,
    this.pendingAttachments = PendingAttachmentsState.idle,
    this.replyTarget,
    this.onCancelReply,
    this.errorText = '',
    this.disabled = false,
    this.isCompact = false,
  });

  final AppController controller;
  final Room room;
  final TextEditingController textCtrl;

  /// 待发送附件托盘（只属于当前会话）：上传中 / 就绪 / 失败可重试或移除。
  /// 选择文件只入队上传，绝不自动发送；点发送才逐条发送。
  final PendingAttachmentsState pendingAttachments;
  final Message? replyTarget;
  final VoidCallback? onCancelReply;
  final String errorText;
  final bool disabled;
  final bool isCompact;
  final void Function(MentionSelection selection) onSend;
  final VoidCallback onPickImage;
  final VoidCallback onPickFile;

  /// 移动端：拍照加入待发送附件（image_picker）。
  final VoidCallback? onPickCamera;

  /// 移动端：从相册多选图片加入待发送附件（image_picker）。
  final VoidCallback? onPickGallery;
  final void Function(String id) onRemovePendingAttachment;
  final void Function(String id) onRetryPendingAttachment;
  final VoidCallback onClearError;

  @override
  State<MessageComposer> createState() => _MessageComposerState();
}

class _MessageComposerState extends State<MessageComposer> {
  final OverlayPortalController _mentionPortal = OverlayPortalController();
  final LayerLink _mentionLink = LayerLink();
  final OverlayPortalController _sendMenuPortal = OverlayPortalController();
  final LayerLink _sendMenuLink = LayerLink();
  final TextEditingController _mentionSearchCtrl = TextEditingController();
  late final FocusNode _focusNode;

  bool _mentionMenuOpen = false;
  bool _sendMenuOpen = false;
  String _sendMode = 'enter';
  bool _mentionAllPicked = false;
  final List<int> _selectedMentionIds = <int>[];

  AppController get _controller => widget.controller;

  List<UserInfo> get _members => _controller.activeMembers;
  int get _ownUserId => _controller.session?.userId ?? 0;
  int get _maxLength => _controller.site.features.maxMessageLength;
  bool get _canAttach => _controller.site.features.uploads;
  bool get _isGroup => widget.room.kind != 'dm';

  /// image_picker 仅移动端可用；桌面端继续使用文件选择器。
  bool get _isMobileImagePlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  bool get _showMobileMediaButton =>
      _isMobileImagePlatform &&
      (widget.onPickCamera != null || widget.onPickGallery != null);

  Future<void> _openMediaSheet() async {
    final canCamera = widget.onPickCamera != null;
    final canGallery = widget.onPickGallery != null;
    if (!canCamera && !canGallery) return;
    _hideMentionMenu();
    _hideSendMenu();
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (sheetContext) {
        final sc = FlatColors.of(sheetContext);
        return SafeArea(
          child: Container(
            margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
            decoration: BoxDecoration(
              color: sc.bgElevated,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: sc.border),
              boxShadow: [
                BoxShadow(
                  color: sc.shadowFloat,
                  blurRadius: 30,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                  child: Text(
                    '添加图片附件',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      height: 1.35,
                      color: sc.textPrimary,
                    ),
                  ),
                ),
                if (canCamera)
                  _MediaSheetAction(
                    key: const ValueKey<String>('composer-pick-camera'),
                    icon: Icons.photo_camera_outlined,
                    title: '拍照',
                    subtitle: '使用相机拍摄照片并加入待发送附件',
                    onTap: () => Navigator.of(sheetContext).pop('camera'),
                  ),
                if (canCamera && canGallery) const SizedBox(height: 2),
                if (canGallery)
                  _MediaSheetAction(
                    key: const ValueKey<String>('composer-pick-gallery'),
                    icon: Icons.photo_library_outlined,
                    title: '从相册选图',
                    subtitle: '可一次选择多张图片并加入待发送附件',
                    onTap: () => Navigator.of(sheetContext).pop('gallery'),
                  ),
                const SizedBox(height: 4),
                _MediaSheetAction(
                  icon: Icons.close_rounded,
                  title: '取消',
                  subtitle: '',
                  onTap: () => Navigator.of(sheetContext).pop(),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted) return;
    if (picked == 'camera') {
      widget.onPickCamera?.call();
    } else if (picked == 'gallery') {
      widget.onPickGallery?.call();
    }
  }

  bool get _canMentionAll {
    if (!_isGroup) return false;
    final room = widget.room;
    return room.myRole == 'owner' ||
        room.myRole == 'admin' ||
        room.canManage ||
        (room.canModerate) ||
        (_controller.session?.isAdmin ?? false) ||
        _controller.activeCanModerate;
  }

  String get _text => widget.textCtrl.text;
  int get _trimmedLength => _text.trim().length;
  bool get _overLimit => _maxLength > 0 && _trimmedLength > _maxLength;
  bool get _nearLimit =>
      _maxLength > 0 && _text.length >= (_maxLength * 0.8).floor();
  bool get _canSend {
    final pending = widget.pendingAttachments;
    return !widget.disabled &&
        !pending.hasUploading &&
        !pending.hasFailed &&
        !_overLimit &&
        (_trimmedLength > 0 ||
            pending.isNotEmpty ||
            widget.replyTarget != null);
  }

  /// 发送被待发送附件阻塞时的原因；可发送时为空。
  String get _pendingBlockReason =>
      widget.disabled ? '' : pendingSendBlockReason(widget.pendingAttachments);

  String get _placeholderText {
    if (widget.disabled) return '选择会话后开始聊天';
    return _sendMode == 'ctrl-enter'
        ? '输入消息，Ctrl+Enter 发送，Enter 换行'
        : '输入消息，Enter 发送，Shift+Enter 换行';
  }

  String get _tipText => _sendMode == 'ctrl-enter'
      ? 'Ctrl+Enter 发送 · Enter 换行'
      : 'Enter 发送 · Shift+Enter 换行';

  bool get _isComposing {
    final composing = widget.textCtrl.value.composing;
    return composing.isValid && !composing.isCollapsed;
  }

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(debugLabel: 'message_composer');
    _focusNode.addListener(_onFocusChanged);
    widget.textCtrl.addListener(_onTextChanged);
    _mentionSearchCtrl.addListener(_onMentionQueryChanged);
    unawaited(_loadSendMode());
  }

  @override
  void didUpdateWidget(covariant MessageComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.textCtrl != widget.textCtrl) {
      oldWidget.textCtrl.removeListener(_onTextChanged);
      widget.textCtrl.addListener(_onTextChanged);
    }
    if (oldWidget.room.roomKey != widget.room.roomKey) {
      _mentionAllPicked = false;
      _selectedMentionIds.clear();
      _mentionSearchCtrl.clear();
      _mentionMenuOpen = false;
      _mentionPortal.hide();
      _sendMenuOpen = false;
      _sendMenuPortal.hide();
    }
    if (oldWidget.replyTarget == null && widget.replyTarget != null) {
      _focusNode.requestFocus();
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    widget.textCtrl.removeListener(_onTextChanged);
    _mentionSearchCtrl.removeListener(_onMentionQueryChanged);
    _mentionSearchCtrl.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  void _onMentionQueryChanged() {
    if (mounted) setState(() {});
  }

  // ---------------------------------------------------------------------------
  // Menus
  // ---------------------------------------------------------------------------

  Future<void> _loadSendMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_sendModeStorageKey);
      if (!mounted) return;
      if ((saved == 'enter' || saved == 'ctrl-enter') && saved != _sendMode) {
        setState(() => _sendMode = saved!);
      }
    } catch (_) {
      // 忽略本地存储读取失败，保持默认 Enter 发送。
    }
  }

  void _persistSendMode(String mode) {
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_sendModeStorageKey, mode);
      } catch (_) {
        // 忽略本地存储写入失败。
      }
    }());
  }

  void _chooseSendMode(String mode) {
    if (mode != 'enter' && mode != 'ctrl-enter') return;
    _closeSendMenu();
    if (mode != _sendMode) {
      setState(() => _sendMode = mode);
    }
    _persistSendMode(mode);
    _focusNode.requestFocus();
  }

  void _toggleSendMenu() {
    if (_sendMenuOpen) {
      _closeSendMenu();
      return;
    }
    if (_mentionMenuOpen) _closeMentionMenu();
    setState(() => _sendMenuOpen = true);
    _sendMenuPortal.show();
  }

  void _closeSendMenu() {
    _sendMenuPortal.hide();
    if (mounted && _sendMenuOpen) {
      setState(() => _sendMenuOpen = false);
    }
  }

  void _hideSendMenu() {
    _sendMenuPortal.hide();
    _sendMenuOpen = false;
  }

  void _toggleMentionMenu() {
    if (_mentionMenuOpen) {
      _closeMentionMenu();
      return;
    }
    _hideSendMenu();
    _mentionSearchCtrl.clear();
    setState(() => _mentionMenuOpen = true);
    _mentionPortal.show();
  }

  void _closeMentionMenu() {
    _mentionPortal.hide();
    _mentionSearchCtrl.clear();
    if (mounted && _mentionMenuOpen) {
      setState(() => _mentionMenuOpen = false);
    }
  }

  void _hideMentionMenu() {
    _mentionPortal.hide();
    _mentionSearchCtrl.clear();
    _mentionMenuOpen = false;
  }

  // ---------------------------------------------------------------------------
  // Mentions
  // ---------------------------------------------------------------------------

  void _insertAtCursor(String snippet) {
    final ctrl = widget.textCtrl;
    final text = ctrl.text;
    final sel = ctrl.selection;
    var start = sel.isValid
        ? sel.start.clamp(0, text.length).toInt()
        : text.length;
    var end = sel.isValid ? sel.end.clamp(0, text.length).toInt() : text.length;
    if (start > end) {
      final tmp = start;
      start = end;
      end = tmp;
    }
    final next = text.replaceRange(start, end, snippet);
    ctrl.value = ctrl.value.copyWith(
      text: next,
      selection: TextSelection.collapsed(offset: start + snippet.length),
      composing: TextRange.empty,
    );
    _focusNode.requestFocus();
  }

  void _pickMentionAll() {
    if (!_canMentionAll) return;
    _mentionAllPicked = true;
    _closeMentionMenu();
    _insertAtCursor('@全体成员 ');
  }

  void _pickMember(UserInfo member) {
    final name = member.displayName.isNotEmpty
        ? member.displayName
        : member.username;
    if (name.isEmpty) return;
    if (!_selectedMentionIds.contains(member.id)) {
      _selectedMentionIds.add(member.id);
    }
    _closeMentionMenu();
    _insertAtCursor('@$name ');
  }

  bool _memberMatches(UserInfo member) {
    final keyword = _mentionSearchCtrl.text.trim().toLowerCase();
    if (keyword.isEmpty) return true;
    final haystack =
        '${member.displayName} ${member.username} ${member.nickname}'
            .toLowerCase();
    return haystack.contains(keyword);
  }

  MentionSelection _collectMentions() {
    final value = _text;
    final ids = <int>[];
    for (final member in _members) {
      final id = member.id;
      if (id == _ownUserId || !_selectedMentionIds.contains(id)) continue;
      final names = <String>[
        member.displayName,
        member.nickname,
        member.username,
      ].where((n) => n.isNotEmpty).map((n) => '@$n');
      if (names.any(value.contains)) ids.add(id);
    }
    final mentionAll =
        _isGroup &&
        _canMentionAll &&
        _mentionAllPicked &&
        value.contains('@全体成员');
    return MentionSelection(mentionAll: mentionAll, mentionUserIds: ids);
  }

  // ---------------------------------------------------------------------------
  // Submit & keyboard
  // ---------------------------------------------------------------------------

  void _submit() {
    if (!_canSend) return;
    final selection = _collectMentions();
    widget.onSend(selection);
    _mentionAllPicked = false;
    _selectedMentionIds.clear();
    _mentionSearchCtrl.clear();
    _mentionMenuOpen = false;
    _mentionPortal.hide();
    _sendMenuOpen = false;
    _sendMenuPortal.hide();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      if (_mentionMenuOpen) {
        _closeMentionMenu();
        return KeyEventResult.handled;
      }
      if (_sendMenuOpen) {
        _closeSendMenu();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter || _isComposing) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final withModifier = keyboard.isControlPressed || keyboard.isMetaPressed;
    if (_sendMode == 'ctrl-enter') {
      if (withModifier) {
        _submit();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (withModifier) {
      _submit();
      return KeyEventResult.handled;
    }
    if (keyboard.isShiftPressed || keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    _submit();
    return KeyEventResult.handled;
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final padH = widget.isCompact ? 10.0 : 16.0;
    final padBottom = widget.isCompact ? 10.0 : 12.0;
    final reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final animDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 200);
    final pending = widget.pendingAttachments;

    return Container(
      color: c.bgApp,
      padding: EdgeInsets.fromLTRB(padH, 4, padH, padBottom),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedSize(
                duration: animDuration,
                curve: Curves.easeOutCubic,
                alignment: Alignment.bottomCenter,
                child: AnimatedSwitcher(
                  duration: animDuration,
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) {
                    if (reduceMotion) return child;
                    return FadeTransition(
                      opacity: animation,
                      child: SizeTransition(
                        sizeFactor: animation,
                        axisAlignment: 1,
                        child: child,
                      ),
                    );
                  },
                  child: widget.errorText.isEmpty
                      ? const SizedBox.shrink(
                          key: ValueKey<String>('composer-error-none'),
                        )
                      : Padding(
                          key: ValueKey<String>(
                            'composer-error-${widget.errorText}',
                          ),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _buildError(c),
                        ),
                ),
              ),
              AnimatedSize(
                duration: animDuration,
                curve: Curves.easeOutCubic,
                alignment: Alignment.bottomCenter,
                child: AnimatedSwitcher(
                  duration: animDuration,
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) {
                    if (reduceMotion) return child;
                    return FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 0.18),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    );
                  },
                  child: pending.isEmpty
                      ? const SizedBox.shrink(
                          key: ValueKey<String>('pending-tray-empty'),
                        )
                      : Padding(
                          key: const ValueKey<String>('pending-tray'),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _buildPendingTray(c, pending),
                        ),
                ),
              ),
              Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: _handleKeyEvent,
                child: _buildPanel(c),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildError(FlatColors c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: c.dangerSoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: c.danger, shape: BoxShape.circle),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              widget.errorText,
              style: TextStyle(color: c.danger, fontSize: 12.5, height: 1.45),
            ),
          ),
          const SizedBox(width: 10),
          _Pressable(
            onTap: widget.onClearError,
            builder: (context, hover, down) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: hover
                    ? c.danger.withValues(alpha: 0.12)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '关闭',
                style: TextStyle(
                  color: c.danger,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _attachmentUrl(Attachment att) {
    if (att.url.isEmpty && att.key.isEmpty) return '';
    final raw = att.url.isNotEmpty
        ? att.url
        : '/files/${Uri.encodeComponent(att.key)}';
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    return _controller.api.absoluteUrl(raw);
  }

  /// 顶部“待发送附件”托盘：只展示已选文件的上传/就绪/失败状态，
  /// 可重试/移除；绝不在选择或上传完成后自动发送。
  Widget _buildPendingTray(FlatColors c, PendingAttachmentsState pending) {
    final uploading = pending.hasUploading;
    final failed = pending.hasFailed;
    final hint = uploading
        ? '附件上传中…（可继续输入或引用，上传完成后点击发送）'
        : failed
        ? '请先重试或移除上传失败的附件，再点击发送'
        : '点击发送后按加入顺序逐条发送，文字与引用放在第一条';
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: failed ? c.danger.withValues(alpha: 0.6) : c.border,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.attach_file_rounded, size: 14, color: c.textSecondary),
              const SizedBox(width: 4),
              Text(
                '待发送附件（${pending.items.length}）',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: failed ? c.danger : c.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < pending.items.length; i++) ...[
            if (i > 0) const SizedBox(height: 5),
            _buildPendingItem(c, pending.items[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildPendingItem(FlatColors c, PendingAttachment item) {
    final att = item.attachment;
    final isImage =
        item.isReady &&
        att != null &&
        att.type.toLowerCase().startsWith('image/') &&
        _attachmentUrl(att).isNotEmpty;
    final imageSrc = isImage ? _attachmentUrl(att) : '';
    final meta = item.isFailed
        ? (item.error != null && item.error!.trim().isNotEmpty
              ? item.error!.trim()
              : '上传失败')
        : item.isReady
        ? '${formatPendingSize(item.size)} · 已就绪，等待发送'
        : '${formatPendingSize(item.size)} · 上传中…'
              '${item.progress != null ? ' ${(item.progress! * 100).round()}%' : ''}';
    final statusColor = item.isFailed
        ? c.danger
        : (item.isReady ? c.textMuted : c.accent);
    return Container(
      key: ValueKey<String>('pending-item-${item.id}'),
      padding: const EdgeInsets.fromLTRB(6, 5, 4, 5),
      decoration: BoxDecoration(
        color: item.isFailed ? c.dangerSoft : c.bgInput,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: SizedBox(
                  width: 36,
                  height: 36,
                  child: isImage
                      ? Image(
                          image: cachedImageProvider(imageSrc),
                          width: 36,
                          height: 36,
                          fit: BoxFit.cover,
                          filterQuality: FilterQuality.medium,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => Container(
                            color: c.accentSoft,
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.insert_drive_file_outlined,
                              size: 18,
                              color: c.accent,
                            ),
                          ),
                        )
                      : Container(
                          color: item.isFailed ? c.bgSurface : c.accentSoft,
                          alignment: Alignment.center,
                          child: item.isUploading
                              ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: c.accent,
                                  ),
                                )
                              : Icon(
                                  item.isFailed
                                      ? Icons.error_outline_rounded
                                      : Icons.insert_drive_file_outlined,
                                  size: 18,
                                  color: statusColor,
                                ),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      meta,
                      maxLines: item.isFailed ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: item.isFailed ? c.danger : c.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (item.isFailed)
                _TrayAction(
                  key: ValueKey<String>('pending-retry-${item.id}'),
                  label: '重试',
                  tooltip: '重新上传该附件（不会自动重试）',
                  color: c.accent,
                  onTap: () => widget.onRetryPendingAttachment(item.id),
                ),
              _TrayAction(
                key: ValueKey<String>('pending-remove-${item.id}'),
                label: '移除',
                tooltip: '从待发送附件中移除',
                color: c.textSecondary,
                onTap: () => widget.onRemovePendingAttachment(item.id),
              ),
            ],
          ),
          if (item.isUploading)
            Padding(
              padding: const EdgeInsets.fromLTRB(42, 4, 4, 1),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: item.progress,
                  minHeight: 3,
                  backgroundColor: c.bgSurface,
                  color: c.accent,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPanel(FlatColors c) {
    final focused = _focusNode.hasFocus;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: focused ? c.accent : c.border),
        boxShadow: focused
            ? [BoxShadow(color: c.accentRing, spreadRadius: 3)]
            : const <BoxShadow>[],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildReplySlot(c),
          _buildToolbar(c),
          _buildInput(c),
          _buildBar(c),
        ],
      ),
    );
  }

  Widget _buildReplySlot(FlatColors c) {
    final target = widget.replyTarget;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return AnimatedSize(
      duration: duration,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          if (reduceMotion) return child;
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.45),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          );
        },
        child: target == null
            ? const SizedBox.shrink(key: ValueKey<String>('reply-none'))
            : KeyedSubtree(
                key: ValueKey<String>('reply-${target.mergeKey}'),
                child: _buildReplyBar(c, target),
              ),
      ),
    );
  }

  Widget _buildReplyBar(FlatColors c, Message target) {
    final s = target.sender;
    final name = s.displayName.isNotEmpty
        ? s.displayName
        : (s.username.isNotEmpty ? s.username : '成员');
    final recalled = _controller.isMessageRecalled(target.id);
    final snippet = recalled
        ? AppController.recalledReplyNotice
        : messageSnippet(target, maxChars: 80);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 0),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ColoredBox(
          color: c.accentSoft,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(width: 3, color: c.accent),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 5, 4, 5),
                    child: Text.rich(
                      TextSpan(
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          color: c.textSecondary,
                        ),
                        children: [
                          TextSpan(
                            text: '回复 $name',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                          if (snippet.isNotEmpty) TextSpan(text: '：$snippet'),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                Tooltip(
                  message: '取消引用',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onCancelReply,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: c.textSecondary,
                        ),
                      ),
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

  Widget _buildToolbar(FlatColors c) {
    final attachEnabled =
        _canAttach &&
        !widget.pendingAttachments.hasUploading &&
        !widget.disabled;
    final attachTip = !_canAttach
        ? '当前站点未启用文件上传'
        : (widget.pendingAttachments.hasUploading ? '附件上传中…' : '');
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
      child: Row(
        children: [
          _ToolButton(
            icon: Icons.image_outlined,
            tooltip: _canAttach ? '添加图片到待发送附件' : attachTip,
            onTap: attachEnabled ? widget.onPickImage : null,
          ),
          const SizedBox(width: 2),
          _ToolButton(
            icon: Icons.attach_file_rounded,
            tooltip: _canAttach ? '添加文件到待发送附件' : attachTip,
            onTap: attachEnabled ? widget.onPickFile : null,
          ),
          if (_showMobileMediaButton) ...[
            const SizedBox(width: 2),
            _ToolButton(
              icon: Icons.photo_camera_outlined,
              tooltip: _canAttach ? '拍照或从相册选图' : attachTip,
              onTap: attachEnabled ? () => unawaited(_openMediaSheet()) : null,
            ),
          ],
          if (_isGroup) ...[
            const SizedBox(width: 2),
            CompositedTransformTarget(
              link: _mentionLink,
              child: OverlayPortal(
                controller: _mentionPortal,
                overlayChildBuilder: (overlayContext) =>
                    _buildMentionOverlay(c),
                child: _ToolButton(
                  icon: Icons.alternate_email_rounded,
                  tooltip: '提及群成员',
                  active: _mentionMenuOpen,
                  onTap: widget.disabled ? null : _toggleMentionMenu,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInput(FlatColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 11),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44, maxHeight: 180),
        child: TextField(
          controller: widget.textCtrl,
          focusNode: _focusNode,
          enabled: !widget.disabled,
          maxLines: null,
          minLines: 1,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          autocorrect: false,
          cursorColor: c.accent,
          cursorWidth: 1.6,
          style: TextStyle(fontSize: 14.5, height: 1.55, color: c.textPrimary),
          decoration: InputDecoration(
            isCollapsed: true,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            disabledBorder: InputBorder.none,
            errorBorder: InputBorder.none,
            focusedErrorBorder: InputBorder.none,
            filled: false,
            hintText: _placeholderText,
            hintStyle: TextStyle(
              fontSize: 14.5,
              height: 1.55,
              color: c.textMuted,
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 6),
          ),
        ),
      ),
    );
  }

  Widget _buildBar(FlatColors c) {
    final canSend = _canSend;
    final blockReason = _pendingBlockReason;
    final barText = blockReason.isNotEmpty ? blockReason : _tipText;
    return Padding(
      padding: const EdgeInsets.fromLTRB(13, 4, 9, 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Row(
          children: [
            Expanded(
              child: Text(
                barText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: widget.isCompact ? 10.5 : 11.5,
                  height: 1.4,
                  color: blockReason.isNotEmpty ? c.accent : c.textMuted,
                ),
              ),
            ),
            if (_nearLimit) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(
                  color: _overLimit ? c.dangerSoft : c.bgHover,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '$_trimmedLength / $_maxLength',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.4,
                    fontWeight: _overLimit ? FontWeight.w600 : FontWeight.w400,
                    color: _overLimit ? c.danger : c.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
            const SizedBox(width: 8),
            if (widget.isCompact)
              _buildCompactSend(c, canSend)
            else
              _buildSplitSend(c, canSend),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactSend(FlatColors c, bool canSend) {
    return Tooltip(
      message: '发送',
      child: _Pressable(
        onTap: canSend ? _submit : null,
        enabled: !widget.disabled,
        builder: (context, hover, down) => AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 40,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: canSend
                ? (hover ? c.accentFillHover : c.accentFill)
                : c.bgInput,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            Icons.arrow_upward_rounded,
            size: 19,
            color: canSend ? Colors.white : c.textMuted,
          ),
        ),
      ),
    );
  }

  Widget _buildSplitSend(FlatColors c, bool canSend) {
    final mainBg = canSend ? c.accentFill : c.bgInput;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Pressable(
          onTap: canSend ? _submit : null,
          enabled: !widget.disabled,
          builder: (context, hover, down) => Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: canSend && hover ? c.accentFillHover : mainBg,
              borderRadius: const BorderRadius.horizontal(
                left: Radius.circular(8),
              ),
            ),
            child: Text(
              '发送',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1,
                color: canSend ? Colors.white : c.textMuted,
              ),
            ),
          ),
        ),
        CompositedTransformTarget(
          link: _sendMenuLink,
          child: OverlayPortal(
            controller: _sendMenuPortal,
            overlayChildBuilder: (overlayContext) =>
                _buildSendModeOverlay(FlatColors.of(overlayContext)),
            child: Tooltip(
              message: '发送快捷键设置',
              child: _Pressable(
                onTap: widget.disabled ? null : _toggleSendMenu,
                enabled: !widget.disabled,
                builder: (context, hover, down) {
                  final lit = _sendMenuOpen || (hover && !widget.disabled);
                  return Container(
                    width: 28,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: lit
                          ? (canSend ? c.accentFillHover : c.bgHover)
                          : mainBg,
                      borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(8),
                      ),
                      border: Border(
                        left: BorderSide(
                          color: canSend
                              ? Colors.white.withValues(alpha: 0.25)
                              : c.border,
                        ),
                      ),
                    ),
                    child: Icon(
                      Icons.arrow_drop_down_rounded,
                      size: 18,
                      color: canSend ? Colors.white : c.textSecondary,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Overlays
  // ---------------------------------------------------------------------------

  Widget _buildSendModeOverlay(FlatColors c) {
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _closeSendMenu,
            ),
          ),
          CompositedTransformFollower(
            link: _sendMenuLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.topRight,
            followerAnchor: Alignment.bottomRight,
            offset: const Offset(0, -8),
            child: Focus(
              autofocus: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.escape) {
                  _closeSendMenu();
                  _focusNode.requestFocus();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: _buildSendModePanel(c),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSendModePanel(FlatColors c) {
    return Container(
      width: 224,
      padding: const EdgeInsets.all(5),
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSendModeOption(
            c,
            key: const ValueKey<String>('composer-send-mode-enter'),
            mode: 'enter',
            label: '按 Enter 键发送',
            shortcut: 'Enter',
          ),
          const SizedBox(height: 2),
          _buildSendModeOption(
            c,
            key: const ValueKey<String>('composer-send-mode-ctrl-enter'),
            mode: 'ctrl-enter',
            label: '按 Ctrl+Enter 键发送',
            shortcut: 'Ctrl+Enter',
          ),
        ],
      ),
    );
  }

  Widget _buildSendModeOption(
    FlatColors c, {
    required Key key,
    required String mode,
    required String label,
    required String shortcut,
  }) {
    final active = _sendMode == mode;
    return _Pressable(
      key: key,
      onTap: () => _chooseSendMode(mode),
      builder: (context, hover, down) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? c.accentSoft
              : (hover ? c.bgHover : Colors.transparent),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  height: 1.3,
                  color: active ? c.accent : c.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              shortcut,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                height: 1.3,
                color: active ? c.accent : c.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMentionOverlay(FlatColors c) {
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _closeMentionMenu,
            ),
          ),
          CompositedTransformFollower(
            link: _mentionLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.topLeft,
            followerAnchor: Alignment.bottomLeft,
            offset: const Offset(0, -8),
            child: _buildMentionPanel(c),
          ),
        ],
      ),
    );
  }

  Widget _buildMentionPanel(FlatColors c) {
    final query = _mentionSearchCtrl.text.trim().toLowerCase();
    final candidates = _members
        .where((m) => m.id != _ownUserId && _memberMatches(m))
        .toList(growable: false);
    final showEmpty = candidates.isEmpty && !(_canMentionAll && query.isEmpty);
    return Container(
      width: 258,
      clipBehavior: Clip.antiAlias,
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.borderSubtle)),
            ),
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: c.bgInput,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: c.border),
              ),
              child: TextField(
                controller: _mentionSearchCtrl,
                style: TextStyle(fontSize: 12.5, color: c.textPrimary),
                cursorColor: c.accent,
                cursorHeight: 14,
                decoration: InputDecoration(
                  isCollapsed: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                  contentPadding: EdgeInsets.zero,
                  hintText: '搜索群成员',
                  hintStyle: TextStyle(fontSize: 12.5, color: c.textMuted),
                ),
              ),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(5),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_canMentionAll) ...[
                    _MentionItem(
                      title: '全体成员',
                      subtitle: '提醒群内所有成员',
                      highlightAt: true,
                      onTap: _pickMentionAll,
                    ),
                    const SizedBox(height: 2),
                  ],
                  for (final m in candidates) ...[
                    _MentionItem(
                      title: m.displayName.isNotEmpty
                          ? m.displayName
                          : (m.username.isNotEmpty ? m.username : '成员'),
                      subtitle:
                          '@${m.username}${m.title.isNotEmpty ? ' · ${m.title}' : ''}',
                      highlightAt: false,
                      onTap: () => _pickMember(m),
                    ),
                    const SizedBox(height: 2),
                  ],
                  if (showEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 14,
                      ),
                      child: Text(
                        '没有匹配的成员',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: c.textMuted),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Small building blocks
// ---------------------------------------------------------------------------

class _Pressable extends StatefulWidget {
  const _Pressable({
    super.key,
    required this.onTap,
    required this.builder,
    this.enabled = true,
  });

  final VoidCallback? onTap;
  final bool enabled;
  final Widget Function(BuildContext context, bool hovered, bool pressed)
  builder;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _hover = false;
  bool _down = false;

  bool get _enabled => widget.enabled && widget.onTap != null;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        if (!_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (_hover || _down) {
          setState(() {
            _hover = false;
            _down = false;
          });
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _enabled ? (_) => setState(() => _down = true) : null,
        onTapUp: _enabled ? (_) => setState(() => _down = false) : null,
        onTapCancel: _enabled ? () => setState(() => _down = false) : null,
        onTap: _enabled ? widget.onTap : null,
        child: widget.builder(context, _hover && _enabled, _down && _enabled),
      ),
    );
  }
}

class _TrayAction extends StatelessWidget {
  const _TrayAction({
    super.key,
    required this.label,
    required this.tooltip,
    required this.color,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return Tooltip(
      message: tooltip,
      child: _Pressable(
        onTap: onTap,
        builder: (context, hover, down) => AnimatedScale(
          scale: down && !reduce ? 0.96 : 1.0,
          duration: reduce ? Duration.zero : const Duration(milliseconds: 90),
          child: AnimatedContainer(
            duration: reduce
                ? Duration.zero
                : const Duration(milliseconds: 120),
            margin: const EdgeInsets.only(left: 2),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: hover ? color.withValues(alpha: 0.12) : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final enabled = onTap != null;
    return Tooltip(
      message: tooltip,
      child: _Pressable(
        onTap: onTap,
        builder: (context, hover, down) {
          final lit = enabled && (hover || active);
          return AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: lit ? c.accentSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              icon,
              size: 19,
              color: enabled
                  ? (lit ? c.accent : c.textSecondary)
                  : c.textSecondary.withValues(alpha: 0.45),
            ),
          );
        },
      ),
    );
  }
}

class _MentionItem extends StatelessWidget {
  const _MentionItem({
    required this.title,
    required this.subtitle,
    required this.highlightAt,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool highlightAt;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return _Pressable(
      onTap: onTap,
      builder: (context, hover, down) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: BoxDecoration(
          color: hover ? c.bgHover : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: highlightAt ? c.accentFill : c.accentSoft,
                shape: BoxShape.circle,
              ),
              child: Text(
                '@',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  height: 1,
                  color: highlightAt ? Colors.white : c.accent,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.3,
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
  }
}

class _MediaSheetAction extends StatelessWidget {
  const _MediaSheetAction({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return _Pressable(
      onTap: onTap,
      builder: (context, hover, down) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: hover ? c.bgHover : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.accentSoft,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, size: 18, color: c.accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                      color: c.textPrimary,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.3,
                        color: c.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
