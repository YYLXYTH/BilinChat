import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../state/app_controller.dart';
import '../cached_image.dart';
import '../common_widgets.dart';
import '../theme.dart';
import 'attachment_actions.dart';
import 'forward_dialog.dart';
import 'image_viewer.dart';
import 'member_badges.dart';
import 'shell_widgets.dart';

/// One-line plain-text preview of a message (used by quote bars / forwards).
String messageSnippet(Message m, {int maxChars = 60}) {
  final text = m.content.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isNotEmpty) {
    return text.length <= maxChars ? text : '${text.substring(0, maxChars)}…';
  }
  final att = m.attachment;
  if (att != null) {
    final name = att.name.isNotEmpty ? att.name : '文件';
    return att.isImage ? '[图片] $name' : '[文件] $name';
  }
  final quote = m.quote;
  if (quote != null) {
    if (quote.recalled) return MessageQuote.recalledPlaceholder;
    if (quote.isForward) return '[聊天记录]';
    final snippet = quote.snippet;
    if (snippet.isNotEmpty) return snippet;
  }
  return '';
}

String _absUrl(AppController c, String url) {
  if (url.isEmpty) return '';
  if (url.startsWith('http://') || url.startsWith('https://')) return url;
  return c.api.absoluteUrl(url);
}

String _attachmentUrl(AppController c, Attachment att) {
  final raw = att.url.isNotEmpty
      ? att.url
      : (att.key.isNotEmpty ? '/files/${Uri.encodeComponent(att.key)}' : '');
  return _absUrl(c, raw);
}

Map<String, String> _authHeaders(AppController c) {
  final token = c.session?.token ?? '';
  if (token.isEmpty) return const <String, String>{};
  return <String, String>{'Authorization': 'Bearer $token'};
}

String _errText(Object e, String fallback) {
  if (e is ApiException) {
    final m = e.message.trim();
    return m.isNotEmpty ? m : fallback;
  }
  final text = '$e'.replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
  return text.isEmpty ? fallback : text;
}

/// Tracks active message multi-select states so the shell can handle the
/// system back button and Escape without reaching into private State objects.
class MessageSelectionRegistry {
  MessageSelectionRegistry._();

  static final Map<String, _MessageListState> _states =
      <String, _MessageListState>{};

  /// Bumped whenever the set of rooms with an active selection changes.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static bool hasSelection(String roomKey) =>
      _states[roomKey]?.hasSelection ?? false;

  static bool exitSelection(String roomKey) {
    final state = _states[roomKey];
    if (state == null || !state.hasSelection) return false;
    state.exitSelection();
    return true;
  }

  static void _set(String roomKey, _MessageListState? state) {
    final current = _states[roomKey];
    if (identical(current, state)) return;
    if (state == null) {
      _states.remove(roomKey);
    } else {
      _states[roomKey] = state;
    }
    void notify() => changes.value++;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => notify());
    } else {
      notify();
    }
  }
}

/// Port of components/chat/MessageList.vue (flat v3 message scroller).
class MessageList extends StatefulWidget {
  const MessageList({
    super.key,
    required this.controller,
    required this.room,
    this.onToast,
    this.onQuote,
  });

  final AppController controller;
  final Room room;
  final void Function(String message)? onToast;

  /// Called when the user picks “引用” from a message context menu.
  final void Function(Message message)? onQuote;

  @override
  State<MessageList> createState() => _MessageListState();
}

class _MessageListState extends State<MessageList> {
  static const double _atBottomThreshold = 120;
  static const int _groupGapMs = 5 * 60 * 1000;
  static const int _readSettleMs = 350;

  final ScrollController _scroll = ScrollController();
  final Map<int, GlobalKey> _msgKeys = <int, GlobalKey>{};

  bool _nearBottom = true;
  final Set<String> _failedImages = <String>{};
  int _activeHighlightId = 0;
  Timer? _highlightTimer;
  Timer? _readTimer;
  int _lastReadId = 0;
  _ScrollSnapshot? _restore;

  // Controller transition tracking.
  int _prevFirstId = 0;
  String _prevLastKey = '';
  int _prevHighlightId = 0;
  int _prevNonce = 0;

  // Multi-select state (keyed by server message id).
  final Set<int> _selectedIds = <int>{};
  bool _forwardingSelection = false;
  String? _registeredSelectionRoom;

  bool get hasSelection => _selectedIds.isNotEmpty;

  AppController get _c => widget.controller;
  Room get _room => widget.room;
  bool get _isDm => _room.kind == 'dm';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _c.addListener(_onControllerChanged);
    final msgs = _c.activeMessages;
    _prevFirstId = _firstServerId(msgs);
    _prevLastKey = _lastKeyOf(msgs);
    _prevHighlightId = _c.highlightMessageId ?? 0;
    _prevNonce = _c.highlightNonce;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final hl = _c.highlightMessageId ?? 0;
      if (hl > 0) {
        _armHighlight(hl);
        _scrollToHighlight(hl, 0);
      } else {
        _jumpToBottom();
        _scheduleRead();
      }
    });
  }

  @override
  void didUpdateWidget(covariant MessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    if (oldWidget.room.roomKey != widget.room.roomKey) {
      if (_registeredSelectionRoom != null) {
        MessageSelectionRegistry._set(_registeredSelectionRoom!, null);
        _registeredSelectionRoom = null;
      }
      if (_selectedIds.isNotEmpty) {
        _selectedIds.clear();
        _forwardingSelection = false;
      }
    }
  }

  @override
  void dispose() {
    _c.removeListener(_onControllerChanged);
    _scroll.removeListener(_onScroll);
    if (_registeredSelectionRoom != null) {
      MessageSelectionRegistry._set(_registeredSelectionRoom!, null);
      _registeredSelectionRoom = null;
    }
    _highlightTimer?.cancel();
    _readTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _syncSelectionRegistration() {
    final key = _room.roomKey;
    final previous = _registeredSelectionRoom;
    if (_selectedIds.isNotEmpty) {
      _registeredSelectionRoom = key;
      MessageSelectionRegistry._set(key, this);
      if (previous != null && previous != key) {
        MessageSelectionRegistry._set(previous, null);
      }
    } else if (previous != null) {
      _registeredSelectionRoom = null;
      MessageSelectionRegistry._set(previous, null);
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  int _firstServerId(List<Message> msgs) {
    for (final m in msgs) {
      if (m.id > 0) return m.id;
    }
    return 0;
  }

  int _latestServerId(List<Message> msgs) {
    var max = 0;
    for (final m in msgs) {
      if (m.id > max) max = m.id;
    }
    return max;
  }

  String _lastKeyOf(List<Message> msgs) {
    if (msgs.isEmpty) return '';
    final last = msgs.last;
    final pending = last.status == MessageSendStatus.sending ? 'p' : '0';
    final failed = last.status == MessageSendStatus.failed ? 'f' : '0';
    return '${last.id}|${last.mergeKey}|$pending|$failed';
  }

  bool _isOwn(Message m) {
    final senderId = m.sender.id;
    final ownId = _c.session?.userId ?? 0;
    return senderId > 0 && senderId == ownId;
  }

  // ---------------------------------------------------------------------------
  // Scroll handling
  // ---------------------------------------------------------------------------

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final near = (pos.maxScrollExtent - pos.pixels) <= _atBottomThreshold;
    if (near != _nearBottom && mounted) {
      setState(() => _nearBottom = near);
    }
    if (near) _scheduleRead();
  }

  void _recomputeNearBottom() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final near = (pos.maxScrollExtent - pos.pixels) <= _atBottomThreshold;
    if (near != _nearBottom && mounted) {
      setState(() => _nearBottom = near);
    }
  }

  void _jumpToBottom() {
    if (!_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    if (!_nearBottom && mounted) setState(() => _nearBottom = true);
    _scheduleRead();
  }

  void _animateToBottom() {
    if (!_scroll.hasClients) return;
    final target = _scroll.position.maxScrollExtent;
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
    if (!_nearBottom && mounted) setState(() => _nearBottom = true);
    _scheduleRead();
  }

  void _scheduleRead() {
    if (_readTimer != null) return;
    _readTimer = Timer(const Duration(milliseconds: _readSettleMs), () {
      _readTimer = null;
      if (!mounted || !_nearBottom) return;
      final c = _c;
      if ((c.highlightMessageId ?? 0) > 0 || c.contextMode) return;
      final latest = _latestServerId(c.activeMessages);
      if (latest <= 0 || latest <= _lastReadId) return;
      _lastReadId = latest;
      unawaited(c.markVisibleRead());
    });
  }

  void _armHighlight(int id) {
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 2800), () {
      _highlightTimer = null;
      if (mounted) setState(() => _activeHighlightId = 0);
    });
  }

  void _scrollToHighlight(int targetId, int attempt) {
    if (!mounted) return;
    final ctx = _msgKeys[targetId]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.5,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
      return;
    }
    if (attempt >= 3) {
      final msgs = _c.activeMessages;
      final idx = msgs.indexWhere((m) => m.id == targetId);
      if (idx >= 0 && _scroll.hasClients && msgs.length > 1) {
        final pos = _scroll.position;
        final frac = idx / (msgs.length - 1);
        _scroll.jumpTo(
          (pos.maxScrollExtent * frac)
              .clamp(0.0, pos.maxScrollExtent)
              .toDouble(),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final ctx2 = _msgKeys[targetId]?.currentContext;
          if (ctx2 != null) {
            Scrollable.ensureVisible(
              ctx2,
              alignment: 0.5,
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOut,
            );
          }
        });
      }
      return;
    }
    Future<void>.delayed(Duration(milliseconds: attempt == 0 ? 120 : 140), () {
      if (mounted) _scrollToHighlight(targetId, attempt + 1);
    });
  }

  // ---------------------------------------------------------------------------
  // Controller change reactions (port of the Vue watchers)
  // ---------------------------------------------------------------------------

  void _onControllerChanged() {
    if (!mounted) return;
    final active = _c.activeRoom;
    if (active == null || active.roomKey != _room.roomKey) return;

    final msgs = _c.activeMessages;
    final firstId = _firstServerId(msgs);
    final lastKey = _lastKeyOf(msgs);
    final hlId = _c.highlightMessageId ?? 0;
    final nonce = _c.highlightNonce;
    final loadingOlder = _c.loadingOlder;

    final prevFirstId = _prevFirstId;
    final lastChanged = lastKey != _prevLastKey;
    final highlightTriggered =
        hlId > 0 && (nonce != _prevNonce || hlId != _prevHighlightId);
    final leftContext = hlId == 0 && _prevHighlightId > 0;
    final snapshot = _restore;
    final olderAdded = snapshot != null && firstId > 0 && firstId < prevFirstId;
    final lastMsg = msgs.isNotEmpty ? msgs.last : null;
    final ownNew =
        lastMsg != null &&
        (lastMsg.id <= 0 ||
            (lastMsg.clientMsgId != null &&
                lastMsg.status != MessageSendStatus.sent));

    // Drop keys for messages that no longer exist.
    final ids = <int>{
      for (final m in msgs)
        if (m.id > 0) m.id,
    };
    _msgKeys.removeWhere((id, _) => !ids.contains(id));
    _selectedIds.removeWhere((id) => !ids.contains(id));
    _syncSelectionRegistration();

    _prevFirstId = firstId;
    _prevLastKey = lastKey;
    _prevHighlightId = hlId;
    _prevNonce = nonce;

    if (highlightTriggered) {
      _highlightTimer?.cancel();
      _activeHighlightId = hlId;
    }
    setState(() {});

    if (highlightTriggered) {
      _armHighlight(hlId);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToHighlight(hlId, 0);
      });
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final pos = _scroll.position;
      if (leftContext && hlId == 0) {
        _restore = null;
        _scroll.jumpTo(pos.maxScrollExtent);
        if (!_nearBottom) setState(() => _nearBottom = true);
        _scheduleRead();
        return;
      }
      if (olderAdded && hlId == 0) {
        final delta = pos.maxScrollExtent - snapshot.maxExtent;
        final target = (snapshot.pixels + delta)
            .clamp(0.0, pos.maxScrollExtent)
            .toDouble();
        _scroll.jumpTo(target);
        _restore = null;
        _recomputeNearBottom();
        return;
      }
      if (!loadingOlder && snapshot != null && hlId == 0 && !olderAdded) {
        // Loading finished without older rows; drop the stale snapshot.
        if (_prevFirstId == firstId) _restore = null;
      }
      if (lastChanged && hlId == 0) {
        if (_nearBottom || ownNew) {
          _animateToBottom();
        }
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  Future<void> _loadOlder() async {
    final c = _c;
    if (c.loadingOlder || !c.hasMoreOlder) return;
    try {
      await c.loadOlderMessages();
    } catch (e) {
      _restore = null;
      if (mounted) widget.onToast?.call(_errText(e, '加载更早消息失败'));
    }
  }

  void _handleLoadOlder() {
    final c = _c;
    if (c.loadingOlder || !c.hasMoreOlder) return;
    if (_scroll.hasClients && (c.highlightMessageId ?? 0) <= 0) {
      final pos = _scroll.position;
      _restore = _ScrollSnapshot(
        maxExtent: pos.maxScrollExtent,
        pixels: pos.pixels,
      );
    }
    unawaited(_loadOlder());
  }

  Future<void> _retry(Message m) async {
    final id = m.clientMsgId;
    if (id == null || id.isEmpty) return;
    try {
      await _c.retryMessage(id);
    } catch (e) {
      if (mounted) widget.onToast?.call(_errText(e, '重新发送失败'));
    }
  }

  void _discard(Message m) {
    final id = m.clientMsgId;
    if (id == null || id.isEmpty) return;
    _c.discardMessage(id);
  }

  // ---------------------------------------------------------------------------
  // Image viewer / file saving
  // ---------------------------------------------------------------------------

  Future<void> _openImage(Message message) async {
    final msgs = _c.activeMessages;
    final items = <ImageViewerItem>[];
    var initial = 0;
    for (final m in msgs) {
      final att = m.attachment;
      if (att == null) continue;
      if (!att.type.toLowerCase().startsWith('image/')) continue;
      final key = '${m.id}:${att.key}:${att.url}';
      if (_failedImages.contains(key)) continue;
      if (attachmentUrl(_c, att).isEmpty) continue;
      final isTarget = m.id > 0
          ? m.id == message.id
          : (m.clientMsgId != null && m.clientMsgId == message.clientMsgId);
      if (isTarget) initial = items.length;
      items.add(ImageViewerItem(message: m, attachment: att));
    }
    if (items.isEmpty) return;
    await ImageViewer.show(
      context,
      controller: _c,
      items: items,
      initialIndex: initial,
      onToast: widget.onToast,
      onForward: (m) {
        if (mounted) unawaited(_forwardSingle(m));
      },
    );
  }

  Future<void> _openFile(Attachment att) async {
    await saveAttachmentWithDialog(context, _c, att, onToast: widget.onToast);
  }

  // ---------------------------------------------------------------------------
  // Context menu / quote / forward / multi-select
  // ---------------------------------------------------------------------------

  Future<void> _showMessageMenu(Message m, Offset globalPosition) async {
    final overlay = Overlay.of(context).context.findRenderObject();
    if (overlay is! RenderBox) return;
    final c = FlatColors.of(context);
    final hasText = m.content.trim().isNotEmpty;
    final att = m.attachment;
    final canShare =
        hasText || (att != null && _attachmentUrl(_c, att).isNotEmpty);
    final canForward = m.id > 0 && m.status == MessageSendStatus.sent;
    final selfId = _c.session?.userId ?? -1;
    final isOwn = m.sender.id == selfId;
    final privileged =
        _room.canModerate ||
        _room.canManage ||
        _room.myRole == 'owner' ||
        _room.myRole == 'admin' ||
        (_c.session?.isAdmin ?? false);
    final created = DateTime.tryParse(m.createdAt)?.toUtc();
    final withinTwoMinutes =
        created == null ||
        DateTime.now().toUtc().difference(created) <=
            const Duration(minutes: 2);
    final canRecall = canForward && (privileged || (isOwn && withinTwoMinutes));
    final action = await showMenu<_MsgMenuAction>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromPoints(globalPosition, globalPosition),
        Offset.zero & overlay.size,
      ),
      color: c.bgElevated,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.border),
      ),
      items: <PopupMenuEntry<_MsgMenuAction>>[
        _menuItem(
          c,
          _MsgMenuAction.copy,
          Icons.copy_rounded,
          '复制',
          enabled: hasText,
        ),
        _menuItem(
          c,
          _MsgMenuAction.share,
          Icons.share_rounded,
          '分享',
          enabled: canShare,
        ),
        if (att != null)
          _menuItem(c, _MsgMenuAction.saveAs, Icons.save_alt_rounded, '另存为'),
        _menuItem(
          c,
          _MsgMenuAction.forward,
          Icons.shortcut_rounded,
          '转发',
          enabled: canForward,
        ),
        _menuItem(c, _MsgMenuAction.quote, Icons.reply_rounded, '引用'),
        if (canRecall)
          _menuItem(c, _MsgMenuAction.recall, Icons.undo_rounded, '撤回'),
        _menuItem(
          c,
          _MsgMenuAction.select,
          Icons.check_box_outlined,
          '多选',
          enabled: canForward,
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _MsgMenuAction.copy:
        await Clipboard.setData(ClipboardData(text: m.content));
        if (mounted) widget.onToast?.call('已复制');
        break;
      case _MsgMenuAction.share:
        await _shareMessage(m);
        break;
      case _MsgMenuAction.saveAs:
        if (att != null) await _openFile(att);
        break;
      case _MsgMenuAction.forward:
        await _forwardSingle(m);
        break;
      case _MsgMenuAction.quote:
        widget.onQuote?.call(m);
        break;
      case _MsgMenuAction.recall:
        await _recallMessage(m, isOwn: isOwn);
        break;
      case _MsgMenuAction.select:
        _enterSelection(m);
        break;
    }
  }

  Future<void> _shareMessage(Message m) async {
    final parts = <String>[];
    final text = m.content.trim();
    if (text.isNotEmpty) parts.add(text);
    final att = m.attachment;
    if (att != null) {
      final url = _attachmentUrl(_c, att);
      if (url.isNotEmpty) parts.add(url);
    }
    if (parts.isEmpty) {
      widget.onToast?.call('没有可分享的内容');
      return;
    }
    try {
      await Share.share(parts.join('\n'));
    } catch (_) {
      // Share sheet unavailable or dismissed; fail silently.
    }
  }

  Future<void> _recallMessage(Message m, {required bool isOwn}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('撤回消息'),
        content: Text(isOwn ? '确认撤回这条消息吗？' : '确认撤回该成员的消息吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('撤回'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _c.recallMessage(m.id);
      if (mounted) widget.onToast?.call('消息已撤回');
    } on ApiException catch (e) {
      if (mounted) {
        widget.onToast?.call(
          e.code == 'RECALL_EXPIRED' ? '超过 2 分钟的消息不能撤回' : e.message,
        );
      }
    } catch (e) {
      if (mounted) widget.onToast?.call(_errText(e, '撤回失败'));
    }
  }

  PopupMenuItem<_MsgMenuAction> _menuItem(
    FlatColors c,
    _MsgMenuAction value,
    IconData icon,
    String label, {
    bool enabled = true,
  }) {
    final fg = enabled ? c.textPrimary : c.textMuted.withValues(alpha: 0.55);
    return PopupMenuItem<_MsgMenuAction>(
      value: value,
      enabled: enabled,
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: enabled ? c.textSecondary : fg),
          const SizedBox(width: 9),
          Text(label, style: TextStyle(fontSize: 13, height: 1.3, color: fg)),
        ],
      ),
    );
  }

  Future<void> _forwardSingle(Message m) async {
    if (m.id <= 0 || m.status != MessageSendStatus.sent) {
      widget.onToast?.call('消息尚未发送完成，无法转发');
      return;
    }
    final target = await ForwardTargetDialog.show(context, _c, title: '转发到');
    if (!mounted || target == null) return;
    try {
      await _c.forwardMessage(m, target);
      if (!mounted) return;
      widget.onToast?.call('已转发到 ${target.displayTitle}');
    } catch (e) {
      if (!mounted) return;
      widget.onToast?.call(_errText(e, '转发失败'));
    }
  }

  Future<void> _forwardSelected() async {
    if (_forwardingSelection || _selectedIds.isEmpty) return;
    final selected = _c.activeMessages
        .where(
          (m) =>
              m.id > 0 &&
              _selectedIds.contains(m.id) &&
              m.status == MessageSendStatus.sent,
        )
        .toList(growable: false);
    if (selected.isEmpty) {
      widget.onToast?.call('所选消息尚未发送完成，无法转发');
      return;
    }
    final target = await ForwardTargetDialog.show(
      context,
      _c,
      title: '转发 ${selected.length} 条消息',
    );
    if (!mounted || target == null) return;
    setState(() => _forwardingSelection = true);
    try {
      await _c.forwardMessages(selected, target);
      if (!mounted) return;
      exitSelection();
      widget.onToast?.call('已转发到 ${target.displayTitle}');
    } catch (e) {
      if (!mounted) return;
      widget.onToast?.call(_errText(e, '转发失败'));
    } finally {
      if (mounted) setState(() => _forwardingSelection = false);
    }
  }

  void _enterSelection(Message m) {
    if (m.id <= 0) return;
    setState(() => _selectedIds.add(m.id));
    _syncSelectionRegistration();
  }

  void _toggleSelect(Message m) {
    if (m.id <= 0) return;
    setState(() {
      if (!_selectedIds.remove(m.id)) _selectedIds.add(m.id);
    });
    _syncSelectionRegistration();
  }

  void exitSelection() {
    if (_selectedIds.isEmpty) return;
    if (mounted) {
      setState(() => _selectedIds.clear());
    } else {
      _selectedIds.clear();
    }
    _forwardingSelection = false;
    _syncSelectionRegistration();
  }

  Future<void> _handleQuoteTap(MessageQuote quote) async {
    // 已撤回的引用没有原消息可跳转，点击忽略并提示（不触发跳转高亮）。
    if (quote.recalled) {
      widget.onToast?.call('原消息已被撤回');
      return;
    }
    if (quote.isForward) {
      await _showForwardDetail(quote);
      return;
    }
    final id = quote.messageId ?? 0;
    if (id <= 0) return;
    if (quote.channelId != null && quote.channelId != _room.id) return;
    try {
      await _c.jumpToMessage(_room, id);
    } catch (e) {
      if (mounted) widget.onToast?.call(_errText(e, '跳转失败'));
    }
  }

  Future<void> _showForwardDetail(MessageQuote quote) async {
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (_) => _ForwardDetailDialog(
        controller: _c,
        quote: quote,
        onToast: widget.onToast,
      ),
    );
  }

  void _markImageFailed(Message m) {
    final att = m.attachment;
    if (att == null) return;
    final key = '${m.id}:${att.key}:${att.url}';
    if (_failedImages.contains(key)) return;
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_failedImages.add(key)) setState(() {});
    });
  }

  // ---------------------------------------------------------------------------
  // Rows
  // ---------------------------------------------------------------------------

  List<_RowItem> _buildRows(List<Message> messages) {
    final result = <_RowItem>[];
    var prevDay = '';
    int? prevSenderId;
    var prevCreatedAt = 0;
    for (final m in messages) {
      final created = validDate(m.createdAt);
      final createdTime = created?.millisecondsSinceEpoch ?? 0;
      final day = created == null
          ? 'unknown'
          : '${created.year}-${created.month}-${created.day}';
      if (day != prevDay) {
        result.add(
          _RowItem.date(day: day, label: formatDateLabel(m.createdAt)),
        );
        prevDay = day;
        prevSenderId = null;
        prevCreatedAt = 0;
      }
      final senderId = m.sender.id;
      final first =
          senderId != prevSenderId ||
          created == null ||
          prevCreatedAt == 0 ||
          createdTime - prevCreatedAt > _groupGapMs ||
          createdTime < prevCreatedAt;
      result.add(_RowItem.message(message: m, own: _isOwn(m), first: first));
      prevSenderId = senderId;
      prevCreatedAt = createdTime;
    }
    return result;
  }

  Key _keyFor(Message m) {
    if (m.id > 0) {
      return _msgKeys.putIfAbsent(
        m.id,
        () => GlobalKey(debugLabel: 'msg-${m.id}'),
      );
    }
    return ValueKey<String>('msg-${m.mergeKey}-${m.status.name}');
  }

  @override
  Widget build(BuildContext context) {
    final controller = _c;
    final msgs = controller.activeMessages;
    final rows = _buildRows(msgs);
    final loading = controller.loadingMessages;
    final showTop = controller.hasMoreOlder || controller.loadingOlder;
    final highlightId = controller.highlightMessageId ?? 0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    final memberById = <int, UserInfo>{
      for (final m in controller.activeMembers) m.id: m,
    };
    final forceBuild = highlightId > 0 || _activeHighlightId > 0;
    final selectionMode = _selectedIds.isNotEmpty;
    final selectedCount = _selectedIds.length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final compact = width < 640;
        final innerPad = compact ? 12.0 : 20.0;
        final avatarGap = compact ? 8.0 : 10.0;
        final bodyFraction = width < 520 ? 0.90 : (width < 760 ? 0.82 : 0.74);
        final touchMode = compact;
        final innerWidth = math.max(0.0, width - innerPad * 2);
        final bodyCap = math.max(80.0, innerWidth - 32.0 - avatarGap - 36.0);
        final double bodyMax = math.min(
          math.min(innerWidth * bodyFraction, bodyCap),
          640.0,
        );

        Widget scroller;
        if (loading && msgs.isEmpty) {
          scroller = ListView(
            controller: _scroll,
            padding: const EdgeInsets.only(top: 14, bottom: 10),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 920),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: innerPad),
                    child: const SimpleSkeleton(itemCount: 5),
                  ),
                ),
              ),
            ],
          );
        } else if (msgs.isEmpty) {
          scroller = SingleChildScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: const Center(child: _EmptyMessages()),
            ),
          );
        } else {
          scroller = ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.only(top: 14, bottom: 10),
            cacheExtent: forceBuild ? 4000 : 250,
            itemCount: rows.length + (showTop ? 1 : 0),
            itemBuilder: (context, index) {
              if (showTop && index == 0) {
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 920),
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: innerPad),
                      child: _LoadOlderButton(
                        loading: controller.loadingOlder,
                        onTap: _handleLoadOlder,
                      ),
                    ),
                  ),
                );
              }
              final row = rows[index - (showTop ? 1 : 0)];
              Widget child;
              if (row.isDate) {
                child = _DateDivider(label: row.dateLabel);
              } else {
                final m = row.message!;
                final own = row.own;
                final member = memberById[m.sender.id];
                final imageUrl =
                    m.attachment != null &&
                        m.attachment!.type.toLowerCase().startsWith('image/')
                    ? _attachmentUrl(controller, m.attachment!)
                    : '';
                final failedImage =
                    m.attachment != null &&
                    _failedImages.contains(
                      '${m.id}:${m.attachment!.key}:${m.attachment!.url}',
                    );
                final renderAsImage = imageUrl.isNotEmpty && !failedImage;
                final selected = m.id > 0 && _selectedIds.contains(m.id);
                child = _MessageRowView(
                  key: _keyFor(m),
                  controller: controller,
                  message: m,
                  own: own,
                  first: row.first,
                  isDm: _isDm,
                  member: member,
                  bodyMax: bodyMax,
                  avatarGap: avatarGap,
                  highlighted:
                      _activeHighlightId > 0 && m.id == _activeHighlightId,
                  renderAsImage: renderAsImage,
                  imageUrl: imageUrl,
                  touchMode: touchMode,
                  selectionMode: selectionMode,
                  selected: selected,
                  onToggleSelect: () => _toggleSelect(m),
                  onContextMenu: (pos) => unawaited(_showMessageMenu(m, pos)),
                  onImageError: () => _markImageFailed(m),
                  onOpenImage: _openImage,
                  onOpenFile: _openFile,
                  onQuoteTap: (quote) => unawaited(_handleQuoteTap(quote)),
                  onRetry: () => unawaited(_retry(m)),
                  onDiscard: () => _discard(m),
                );
              }
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 920),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: innerPad),
                    child: child,
                  ),
                ),
              );
            },
          );
        }

        return Stack(
          children: [
            Positioned.fill(child: scroller),
            if (!_nearBottom &&
                msgs.isNotEmpty &&
                highlightId <= 0 &&
                !selectionMode)
              Positioned(
                right: compact ? 12 : 20,
                bottom: compact ? 10 : 14,
                child: _JumpToBottomButton(onTap: _animateToBottom),
              ),
            Positioned(
              top: 10,
              left: 12,
              right: 12,
              child: IgnorePointer(
                ignoring: !selectionMode,
                child: AnimatedSlide(
                  offset: selectionMode ? Offset.zero : const Offset(0, -1.4),
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  child: AnimatedOpacity(
                    opacity: selectionMode ? 1 : 0,
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    curve: Curves.easeOut,
                    child: Center(
                      child: _SelectionBar(
                        count: selectedCount,
                        busy: _forwardingSelection,
                        onForward: () => unawaited(_forwardSelected()),
                        onCancel: exitSelection,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

enum _MsgMenuAction { copy, share, saveAs, forward, quote, recall, select }

// ---------------------------------------------------------------------------
// Data
// ---------------------------------------------------------------------------

class _ScrollSnapshot {
  const _ScrollSnapshot({required this.maxExtent, required this.pixels});
  final double maxExtent;
  final double pixels;
}

class _RowItem {
  const _RowItem._({
    required this.isDate,
    this.dateLabel = '',
    this.dateDay = '',
    this.message,
    this.own = false,
    this.first = false,
  });

  factory _RowItem.date({required String day, required String label}) =>
      _RowItem._(isDate: true, dateDay: day, dateLabel: label);

  factory _RowItem.message({
    required Message message,
    required bool own,
    required bool first,
  }) => _RowItem._(isDate: false, message: message, own: own, first: first);

  final bool isDate;
  final String dateLabel;
  final String dateDay;
  final Message? message;
  final bool own;
  final bool first;
}

// ---------------------------------------------------------------------------
// Date divider / top button / jump button / empty / hover helper
// ---------------------------------------------------------------------------

class _DateDivider extends StatelessWidget {
  const _DateDivider({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Row(
        children: [
          Expanded(child: Container(height: 1, color: c.borderSubtle)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
                height: 1.4,
                color: c.textMuted,
              ),
            ),
          ),
          Expanded(child: Container(height: 1, color: c.borderSubtle)),
        ],
      ),
    );
  }
}

class _HoverTap extends StatefulWidget {
  const _HoverTap({required this.onTap, required this.builder});

  final VoidCallback? onTap;
  final Widget Function(BuildContext context, bool hovered) builder;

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
      onEnter: (_) {
        if (enabled && !_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (_hover) setState(() => _hover = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: widget.builder(context, _hover && enabled),
      ),
    );
  }
}

class _LoadOlderButton extends StatelessWidget {
  const _LoadOlderButton({required this.loading, required this.onTap});

  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 14),
      child: _HoverTap(
        onTap: loading ? null : onTap,
        builder: (context, hover) => Opacity(
          opacity: loading ? 0.75 : 1,
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              color: hover ? c.bgHover : c.bgSurface,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: hover ? c.borderStrong : c.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (loading) ...[
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: c.accent,
                      backgroundColor: c.borderStrong,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  loading ? '正在加载更早的消息…' : '加载更早消息',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                    color: c.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _JumpToBottomButton extends StatelessWidget {
  const _JumpToBottomButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return _HoverTap(
      onTap: onTap,
      builder: (context, hover) => Tooltip(
        message: '回到最新消息',
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: hover ? c.bgHover : c.bgElevated,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: c.border),
            boxShadow: [
              BoxShadow(
                color: c.shadowFloat,
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 17,
                color: c.accent,
              ),
              const SizedBox(width: 4),
              Text(
                '回到底部',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  color: c.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyMessages extends StatelessWidget {
  const _EmptyMessages();

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 64),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: c.bgSurface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: c.borderSubtle),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.chat_bubble_outline_rounded,
              size: 28,
              color: c.accent,
            ),
          ),
          const SizedBox(height: 13),
          Text(
            '还没有消息',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: c.textPrimary,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '发送第一条消息，开始这段对话。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, height: 1.6, color: c.textMuted),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Mention-aware message text
// ---------------------------------------------------------------------------

class _MentionText extends StatelessWidget {
  const _MentionText({
    required this.content,
    required this.own,
    required this.baseColor,
    required this.accent,
  });

  static final RegExp _pattern = RegExp(r'@全体成员|@[^\s@，。！？、,!?：:；;（）()]+');

  final String content;
  final bool own;
  final Color baseColor;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(
      fontSize: 14.5,
      height: 1.55,
      color: baseColor,
      fontWeight: FontWeight.w400,
    );
    final spans = <InlineSpan>[];
    var last = 0;
    for (final match in _pattern.allMatches(content)) {
      if (match.start > last) {
        spans.add(TextSpan(text: content.substring(last, match.start)));
      }
      final token = match.group(0)!;
      final all = token == '@全体成员';
      spans.add(
        TextSpan(
          text: token,
          style: own
              ? TextStyle(
                  color: Colors.white,
                  fontWeight: all ? FontWeight.w700 : FontWeight.w600,
                  decoration: TextDecoration.underline,
                  decorationColor: Colors.white,
                )
              : TextStyle(
                  color: accent,
                  fontWeight: all ? FontWeight.w700 : FontWeight.w600,
                ),
        ),
      );
      last = match.end;
    }
    if (last < content.length) {
      spans.add(TextSpan(text: content.substring(last)));
    }
    return Text.rich(TextSpan(style: base, children: spans), softWrap: true);
  }
}

// ---------------------------------------------------------------------------
// File card
// ---------------------------------------------------------------------------

class _FileCard extends StatefulWidget {
  const _FileCard({
    required this.attachment,
    required this.own,
    required this.imageType,
    required this.onTap,
  });

  final Attachment attachment;
  final bool own;
  final bool imageType;
  final VoidCallback onTap;

  @override
  State<_FileCard> createState() => _FileCardState();
}

class _FileCardState extends State<_FileCard> {
  bool _hover = false;

  IconData _iconFor(String type) {
    if (widget.imageType) return Icons.image_outlined;
    final t = type.toLowerCase();
    if (t.contains('pdf')) return Icons.picture_as_pdf_outlined;
    if (t.startsWith('video/')) return Icons.movie_outlined;
    if (t.startsWith('text/') ||
        t.contains('json') ||
        t.contains('csv') ||
        t.contains('yaml')) {
      return Icons.description_outlined;
    }
    return Icons.insert_drive_file_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final att = widget.attachment;
    final own = widget.own;
    final meta = formatAttachmentMeta(att.type, att.name, att.size);
    final borderColor = own
        ? Colors.white.withValues(alpha: _hover ? 0.32 : 0.22)
        : (_hover ? c.borderStrong : c.border);
    final bg = own
        ? Colors.white.withValues(alpha: _hover ? 0.22 : 0.14)
        : (_hover ? c.bgHover : c.bgSurface);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          constraints: const BoxConstraints(minWidth: 200, maxWidth: 300),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: own
                      ? Colors.white.withValues(alpha: 0.2)
                      : c.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  _iconFor(att.type),
                  size: 18,
                  color: own ? Colors.white : c.accent,
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      att.name.isNotEmpty ? att.name : '附件',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                        color: own ? Colors.white : c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      meta.isNotEmpty ? meta : '点击查看',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: own
                            ? Colors.white.withValues(alpha: 0.8)
                            : c.textMuted,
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

// ---------------------------------------------------------------------------
// Message row
// ---------------------------------------------------------------------------

class _MessageRowView extends StatefulWidget {
  const _MessageRowView({
    super.key,
    required this.controller,
    required this.message,
    required this.own,
    required this.first,
    required this.isDm,
    required this.member,
    required this.bodyMax,
    required this.avatarGap,
    required this.highlighted,
    required this.renderAsImage,
    required this.imageUrl,
    required this.touchMode,
    required this.selectionMode,
    required this.selected,
    required this.onToggleSelect,
    required this.onContextMenu,
    required this.onImageError,
    required this.onOpenImage,
    required this.onOpenFile,
    required this.onQuoteTap,
    required this.onRetry,
    required this.onDiscard,
  });

  final AppController controller;
  final Message message;
  final bool own;
  final bool first;
  final bool isDm;
  final UserInfo? member;
  final double bodyMax;
  final double avatarGap;
  final bool highlighted;
  final bool renderAsImage;
  final String imageUrl;
  final bool touchMode;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onToggleSelect;
  final void Function(Offset globalPosition) onContextMenu;
  final VoidCallback onImageError;
  final void Function(Message message) onOpenImage;
  final void Function(Attachment attachment) onOpenFile;
  final void Function(MessageQuote quote) onQuoteTap;
  final VoidCallback onRetry;
  final VoidCallback onDiscard;

  @override
  State<_MessageRowView> createState() => _MessageRowViewState();
}

class _MessageRowViewState extends State<_MessageRowView> {
  bool _hovered = false;
  late final bool _playEntrance;
  int? _secondaryPointer;
  Offset _secondaryDown = Offset.zero;

  bool get _isDesktop =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS;

  void _onPointerDown(PointerDownEvent e) {
    if ((e.buttons & kSecondaryMouseButton) != 0) {
      _secondaryPointer = e.pointer;
      _secondaryDown = e.position;
    }
  }

  void _onPointerUp(PointerUpEvent e) {
    if (_secondaryPointer != e.pointer) return;
    _secondaryPointer = null;
    if ((e.position - _secondaryDown).distance <= 8) {
      final box = context.findRenderObject() as RenderBox?;
      final global = box?.localToGlobal(e.localPosition) ?? e.position;
      widget.onContextMenu(global);
    }
  }

  void _onPointerCancel(PointerCancelEvent e) {
    if (_secondaryPointer == e.pointer) _secondaryPointer = null;
  }

  @override
  void initState() {
    super.initState();
    final created = DateTime.tryParse(widget.message.createdAt)?.toLocal();
    final recent =
        created != null &&
        DateTime.now().difference(created).inSeconds.abs() < 30;
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    _playEntrance = recent && !disableAnim;
  }

  Message get _m => widget.message;

  String _displayName() {
    final s = _m.sender;
    if (s.displayName.isNotEmpty) return s.displayName;
    if (s.username.isNotEmpty) return s.username;
    return '成员';
  }

  String _role() {
    final memberRole = widget.member?.role ?? '';
    if (memberRole.isNotEmpty) return memberRole;
    return _m.sender.role;
  }

  String _title() {
    if (_m.sender.title.isNotEmpty) return _m.sender.title;
    return widget.member?.title ?? '';
  }

  int _level() {
    if (_m.sender.level > 0) return _m.sender.level;
    return widget.member?.level ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final own = widget.own;
    final failed = _m.status == MessageSendStatus.failed;
    final pending = _m.status == MessageSendStatus.sending;
    final att = _m.attachment;
    if (att != null && !widget.renderAsImage) {
      prefetchAudioAttachment(widget.controller, att);
    }
    final quote = _m.quote;
    final hasText = _m.content.isNotEmpty;
    final isMedia = widget.renderAsImage;

    final rawAvatar = _m.sender.avatarUrl.isNotEmpty
        ? _m.sender.avatarUrl
        : (widget.member?.avatarUrl ?? '');
    final src = _absUrl(widget.controller, rawAvatar);
    final avatar = UiAvatar(
      fallback: _displayName(),
      src: src,
      width: 32,
      height: 32,
      borderRadius: 9,
      fontSize: 12,
    );

    final bubbleRadius = own
        ? const BorderRadius.only(
            topLeft: Radius.circular(14),
            topRight: Radius.circular(14),
            bottomRight: Radius.circular(4),
            bottomLeft: Radius.circular(14),
          )
        : const BorderRadius.only(
            topLeft: Radius.circular(4),
            topRight: Radius.circular(14),
            bottomRight: Radius.circular(14),
            bottomLeft: Radius.circular(14),
          );

    final bubble = AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      padding: isMedia
          ? const EdgeInsets.all(4)
          : const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      decoration: BoxDecoration(
        color: own ? c.accentFill : c.bgSurface,
        borderRadius: bubbleRadius,
        border: own
            ? Border.all(
                color: widget.highlighted
                    ? c.accent
                    : (failed ? c.danger : Colors.transparent),
              )
            : Border.all(
                color: widget.highlighted
                    ? c.accent
                    : (failed
                          ? c.danger
                          : (widget.first ? c.border : c.borderSubtle)),
              ),
        boxShadow: [
          if (widget.highlighted)
            BoxShadow(color: c.accentSoft2, spreadRadius: 3)
          else if (failed && own)
            BoxShadow(color: c.dangerSoft, spreadRadius: 2),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (quote != null && quote.isReply)
            Padding(
              padding: EdgeInsets.only(
                bottom: (hasText || att != null) ? 6 : 0,
              ),
              child: _QuoteBlock(
                quote: quote,
                own: own,
                onTap: () => widget.onQuoteTap(quote),
              ),
            ),
          if (quote != null && quote.isForward)
            Padding(
              padding: EdgeInsets.only(
                bottom: (hasText || att != null) ? 6 : 0,
              ),
              child: _ForwardCard(
                quote: quote,
                own: own,
                onTap: () => widget.onQuoteTap(quote),
              ),
            ),
          if (hasText)
            Padding(
              padding: isMedia
                  ? const EdgeInsets.fromLTRB(9, 4, 9, 5)
                  : EdgeInsets.zero,
              child: _MentionText(
                content: _m.content,
                own: own,
                baseColor: own ? Colors.white : c.textPrimary,
                accent: c.accent,
              ),
            ),
          if (att != null) ...[
            if (hasText) const SizedBox(height: 6),
            if (isMedia)
              _buildImage(c, att)
            else
              _FileCard(
                attachment: att,
                own: own,
                imageType: att.type.toLowerCase().startsWith('image/'),
                onTap: () => widget.onOpenFile(att),
              ),
          ],
          if (!hasText && att == null && quote == null)
            Text(
              '（空消息）',
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: own ? Colors.white.withValues(alpha: 0.75) : c.textMuted,
              ),
            ),
        ],
      ),
    );

    final bubbleSurface = pending
        ? Opacity(opacity: 0.72, child: bubble)
        : bubble;
    final bubbleLine = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [Flexible(child: bubbleSurface)],
    );

    final body = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: widget.bodyMax),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: own
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          _buildMeta(c),
          const SizedBox(height: 4),
          bubbleLine,
          if (failed) ...[const SizedBox(height: 4), _buildFailedFoot(c)],
          if (pending) ...[const SizedBox(height: 4), _buildPendingFoot(c)],
        ],
      ),
    );

    final rowWidget = MouseRegion(
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPressStart: _isDesktop
              ? null
              : (d) {
                  if (defaultTargetPlatform == TargetPlatform.android) {
                    unawaited(HapticFeedback.mediumImpact());
                  }
                  widget.onContextMenu(d.globalPosition);
                },
          onTap: widget.selectionMode ? widget.onToggleSelect : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            padding: EdgeInsets.only(top: widget.first ? 10 : 0, bottom: 1),
            decoration: BoxDecoration(
              color: widget.selected
                  ? c.accentSoft.withValues(alpha: 0.55)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisAlignment: own
                  ? MainAxisAlignment.end
                  : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.selectionMode) ...[
                  _SelectionCheckbox(
                    selected: widget.selected,
                    enabled: _m.id > 0,
                    onTap: widget.onToggleSelect,
                  ),
                  const SizedBox(width: 8),
                ],
                if (!own) ...[
                  Opacity(opacity: widget.first ? 1 : 0, child: avatar),
                  SizedBox(width: widget.avatarGap),
                ],
                body,
                if (own) ...[SizedBox(width: widget.avatarGap), avatar],
              ],
            ),
          ),
        ),
      ),
    );
    if (!_playEntrance) return rowWidget;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, 8 * (1 - t)),
          child: child,
        ),
      ),
      child: rowWidget,
    );
  }

  Widget _buildMeta(FlatColors c) {
    final time = Text(
      formatFullTime(_m.createdAt),
      style: TextStyle(
        fontSize: 11.5,
        height: 1.35,
        color: c.textMuted,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    if (widget.own) {
      return Padding(
        padding: const EdgeInsets.only(left: 2, right: 2, top: 2),
        child: time,
      );
    }
    final role = _role();
    final title = _title();
    final level = _level();
    return Padding(
      padding: const EdgeInsets.only(left: 2, right: 2, top: 2),
      child: Wrap(
        spacing: 6,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            _displayName(),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              height: 1.35,
              color: c.textSecondary,
            ),
          ),
          if (!widget.isDm)
            ...buildMemberBadgeChips(
              context,
              role: role,
              level: level,
              title: title,
            ),
          time,
        ],
      ),
    );
  }

  Widget _buildImage(FlatColors c, Attachment att) {
    final url = widget.imageUrl;
    final headers = _authHeaders(widget.controller);
    final w = att.width ?? 0;
    final h = att.height ?? 0;
    final avail = math.max(80.0, widget.bodyMax - 8);
    final maxW = math.min(280.0, avail);

    Widget loading(
      BuildContext context,
      Widget child,
      ImageChunkEvent? progress,
    ) {
      if (progress == null) return child;
      return Container(
        color: c.bgInput,
        alignment: Alignment.center,
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
        ),
      );
    }

    Widget error(BuildContext context, Object err, StackTrace? stack) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onImageError();
      });
      return const SizedBox.shrink();
    }

    Widget image;
    if (w > 0 && h > 0) {
      final scale = math.min(
        1.0,
        math.min(math.min(280.0 / w, 280.0 / h), avail / w),
      );
      final dw = math.max(1.0, (w * scale).roundToDouble());
      final dh = math.max(1.0, (h * scale).roundToDouble());
      image = SizedBox(
        width: dw,
        height: dh,
        child: Image(
          image: cachedImageProvider(url, headers: headers),
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          loadingBuilder: loading,
          errorBuilder: error,
        ),
      );
    } else {
      image = ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxW,
          maxHeight: 280,
          minWidth: 120,
          minHeight: 120,
        ),
        child: Image(
          image: cachedImageProvider(url, headers: headers),
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          loadingBuilder: loading,
          errorBuilder: error,
        ),
      );
    }

    return Tooltip(
      message: att.name.isNotEmpty ? att.name : '查看原图',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onOpenImage(_m),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: image,
          ),
        ),
      ),
    );
  }

  Widget _buildFailedFoot(FlatColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: (_m.errorText != null && _m.errorText!.isNotEmpty)
                ? _m.errorText!
                : '发送失败',
            child: Text(
              '发送失败',
              style: TextStyle(fontSize: 12, height: 1.4, color: c.danger),
            ),
          ),
          const SizedBox(width: 6),
          _HoverTap(
            onTap: widget.onRetry,
            builder: (context, hover) => Tooltip(
              message: '重新发送',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: hover ? c.bgHover : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '重试',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                    color: c.danger,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          _HoverTap(
            onTap: widget.onDiscard,
            builder: (context, hover) => Tooltip(
              message: '丢弃这条未发送的消息',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: hover ? c.bgHover : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '丢弃',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    height: 1.4,
                    color: c.textMuted,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPendingFoot(FlatColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 10,
            height: 10,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: c.accent,
              backgroundColor: c.borderStrong,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '发送中…',
            style: TextStyle(fontSize: 12, height: 1.4, color: c.textMuted),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Quote block / forwarded card
// ---------------------------------------------------------------------------

class _QuoteBlock extends StatelessWidget {
  const _QuoteBlock({
    required this.quote,
    required this.own,
    required this.onTap,
  });

  final MessageQuote quote;
  final bool own;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final recalled = quote.recalled;
    final accent = recalled
        ? (own
              ? Colors.white.withValues(alpha: 0.35)
              : c.textMuted.withValues(alpha: 0.55))
        : (own ? Colors.white.withValues(alpha: 0.85) : c.accent);
    final nameColor = recalled
        ? (own ? Colors.white.withValues(alpha: 0.6) : c.textMuted)
        : (own ? Colors.white : c.accent);
    final textColor = recalled
        ? (own ? Colors.white.withValues(alpha: 0.55) : c.textMuted)
        : (own ? Colors.white.withValues(alpha: 0.86) : c.textSecondary);
    final snippet = recalled ? MessageQuote.recalledPlaceholder : quote.snippet;
    final name = quote.senderName.trim().isEmpty ? '' : quote.senderName.trim();
    return _HoverTap(
      onTap: recalled ? null : onTap,
      builder: (context, hover) => ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: Container(
          color: own
              ? Colors.white.withValues(alpha: hover ? 0.2 : 0.14)
              : (hover ? c.bgHover : c.bgInput),
          child: IntrinsicHeight(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(width: 3, color: accent),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 5, 9, 5),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            height: 1.3,
                            color: nameColor,
                          ),
                        ),
                        if (snippet.isNotEmpty) ...[
                          const SizedBox(height: 1),
                          Text(
                            snippet,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.4,
                              color: textColor,
                            ),
                          ),
                        ],
                      ],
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
}

class _ForwardCard extends StatelessWidget {
  const _ForwardCard({
    required this.quote,
    required this.own,
    required this.onTap,
  });

  final MessageQuote quote;
  final bool own;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final items = quote.items;
    final total = items.length;
    final preview = items.take(4).toList(growable: false);
    final title = quote.title.trim().isEmpty ? '聊天记录' : quote.title.trim();
    final fg = own ? Colors.white : c.textPrimary;
    final sub = own ? Colors.white.withValues(alpha: 0.84) : c.textSecondary;
    final accent = own ? Colors.white : c.accent;
    return _HoverTap(
      onTap: onTap,
      builder: (context, hover) => ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 176, maxWidth: 272),
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            color: own
                ? Colors.white.withValues(alpha: hover ? 0.2 : 0.14)
                : (hover ? c.bgHover : c.bgInput),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: own
                  ? Colors.white.withValues(alpha: 0.18)
                  : c.borderSubtle,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.forum_outlined, size: 14, color: accent),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        height: 1.3,
                        color: fg,
                      ),
                    ),
                  ),
                ],
              ),
              if (preview.isNotEmpty) ...[
                const SizedBox(height: 5),
                for (final item in preview)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      '${item.senderName.trim().isEmpty ? '成员' : item.senderName.trim()}: ${item.preview}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, height: 1.45, color: sub),
                    ),
                  ),
              ] else ...[
                const SizedBox(height: 4),
                Text(
                  '暂无聊天记录',
                  style: TextStyle(fontSize: 12, height: 1.4, color: sub),
                ),
              ],
              const SizedBox(height: 4),
              Container(
                height: 1,
                color: own
                    ? Colors.white.withValues(alpha: 0.16)
                    : c.borderSubtle,
              ),
              const SizedBox(height: 5),
              Text(
                total > 0 ? '查看 $total 条聊天记录' : '查看聊天记录',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                  color: accent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Multi-select bar / checkbox
// ---------------------------------------------------------------------------

class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.busy,
    required this.onForward,
    required this.onCancel,
  });

  final int count;
  final bool busy;
  final VoidCallback onForward;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      decoration: BoxDecoration(
        color: c.bgElevated,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(
            color: c.shadowFloat,
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check_circle_rounded, size: 17, color: c.accent),
          const SizedBox(width: 7),
          Text(
            '已选择 $count 条',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.3,
              color: c.textPrimary,
            ),
          ),
          const SizedBox(width: 12),
          UiButton(
            label: busy ? '转发中…' : '转发',
            icon: Icons.shortcut_rounded,
            size: UiButtonSize.small,
            height: 44,
            loading: busy,
            onPressed: busy || count == 0 ? null : onForward,
          ),
          const SizedBox(width: 6),
          UiButton(
            label: '取消',
            variant: UiButtonVariant.secondary,
            size: UiButtonSize.small,
            height: 44,
            onPressed: onCancel,
          ),
        ],
      ),
    );
  }
}

class _SelectionCheckbox extends StatelessWidget {
  const _SelectionCheckbox({
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: selected ? c.accentFill : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(
                  color: selected
                      ? c.accentFill
                      : (enabled ? c.borderStrong : c.borderSubtle),
                  width: 1.5,
                ),
              ),
              child: selected
                  ? const Icon(
                      Icons.check_rounded,
                      size: 17,
                      color: Colors.white,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Forwarded history detail dialog
// ---------------------------------------------------------------------------

class _ForwardDetailDialog extends StatelessWidget {
  const _ForwardDetailDialog({
    required this.controller,
    required this.quote,
    this.onToast,
  });

  final AppController controller;
  final MessageQuote quote;
  final void Function(String message)? onToast;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final items = quote.items;
    final title = quote.title.trim().isEmpty ? '聊天记录' : quote.title.trim();
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 600),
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
                    Icon(Icons.forum_outlined, size: 18, color: c.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        items.isEmpty ? title : '$title（${items.length} 条）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                    ShellIconAction(
                      icon: Icons.close,
                      tooltip: '关闭',
                      onTap: () => Navigator.of(context).maybePop(),
                      size: 30,
                      iconSize: 18,
                    ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 1, color: c.borderSubtle),
              Flexible(
                child: items.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 36),
                        child: Center(
                          child: Text(
                            '暂无聊天记录',
                            style: TextStyle(fontSize: 13, color: c.textMuted),
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                        itemCount: items.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 20,
                          thickness: 1,
                          color: c.borderSubtle,
                        ),
                        itemBuilder: (context, index) => _ForwardDetailItem(
                          controller: controller,
                          item: items[index],
                          onToast: onToast,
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

class _ForwardDetailItem extends StatelessWidget {
  const _ForwardDetailItem({
    required this.controller,
    required this.item,
    this.onToast,
  });

  final AppController controller;
  final ForwardedMessageItem item;
  final void Function(String message)? onToast;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final name = item.senderName.trim().isEmpty ? '成员' : item.senderName.trim();
    final att = item.attachment;
    final rawTime = item.createdAt.trim();
    final time = rawTime.isEmpty ? '' : formatFullTime(rawTime);
    final content = item.content.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                  color: c.textSecondary,
                ),
              ),
            ),
            if (time.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                time,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.3,
                  color: c.textMuted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
        if (content.isNotEmpty) ...[
          const SizedBox(height: 4),
          SelectableText(
            item.content,
            style: TextStyle(fontSize: 14, height: 1.55, color: c.textPrimary),
          ),
        ],
        if (att != null) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: c.bgSurface,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: c.borderSubtle),
            ),
            child: Row(
              children: [
                Icon(
                  att.isImage
                      ? Icons.image_outlined
                      : Icons.insert_drive_file_outlined,
                  size: 18,
                  color: c.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        att.name.isNotEmpty ? att.name : '附件',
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
                        formatAttachmentMeta(att.type, att.name, att.size),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.3,
                          color: c.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                ShellTextButton(
                  label: '另存为',
                  onTap: () => unawaited(
                    saveAttachmentWithDialog(
                      context,
                      controller,
                      att,
                      onToast: onToast,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (content.isEmpty && att == null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '（空消息）',
              style: TextStyle(fontSize: 12.5, color: c.textMuted),
            ),
          ),
      ],
    );
  }
}
