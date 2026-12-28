import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/call_media.dart';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/models.dart';
import '../../state/app_controller.dart';
import '../common_widgets.dart';
import '../theme.dart';

/// 单次通话最多邀请人数，与服务端 MAX_CALL_INVITEES 保持一致。
const int maxCallInvitees = 50;

bool _reduceMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ||
    MediaQuery.accessibleNavigationOf(context);

/// 将底层设备/网络异常整理为简短可读的提示，避免长串英文堆栈直接暴露。
String _friendlyMediaError(String? raw, {String fallback = '设备操作失败，请重试'}) {
  var text = (raw ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty) return fallback;

  text = text
      .replaceFirst(
        RegExp(
          r'^(Exception|StateError|Bad state|PlatformException)\s*\(?\s*:?\s*',
        ),
        '',
      )
      .trim();
  final lower = text.toLowerCase();
  if (lower.contains('notallowederror') ||
      lower.contains('permissiondenied') ||
      lower.contains('permission denied') ||
      lower.contains('denied by user')) {
    return '设备权限被拒绝，请在系统设置中允许访问后重试';
  }
  if (lower.contains('notfounderror') ||
      lower.contains('devicenotfound') ||
      lower.contains('requested device not found') ||
      lower.contains('could not start audio source') ||
      lower.contains('could not start video source')) {
    return '未找到可用设备，请检查麦克风、摄像头或屏幕连接';
  }
  if (lower.contains('notreadableerror') ||
      lower.contains('trackstart') ||
      lower.contains('in use') ||
      lower.contains('could not be opened')) {
    return '设备正被其他应用占用或无法读取，请关闭占用后重试';
  }
  if (lower.contains('aborterror')) {
    return '设备启动被中断，请重试';
  }

  // 中英混排且英文占比过高时给出简短兜底，避免大段 WebRTC 英文错误刷屏。
  final asciiLetters = RegExp(r'[a-zA-Z]').allMatches(text).length;
  if (asciiLetters > text.length * 0.6 && text.length > 48) {
    return '$fallback（可检查设备连接与权限后重试）';
  }
  if (text.length > 96) {
    text = '${text.substring(0, 96)}…';
  }
  return text;
}

/// 群聊发起通话时先选择邀请人（搜索框 + 当前群聊 + 复选框 + 确定/取消）。
Future<List<int>?> showCallInviteDialog({
  required BuildContext context,
  required AppController controller,
  required String kind,
  required List<UserInfo> members,
}) {
  return showDialog<List<int>>(
    context: context,
    builder: (context) =>
        _CallInviteDialog(controller: controller, kind: kind, members: members),
  );
}

class _CallInviteDialog extends StatefulWidget {
  const _CallInviteDialog({
    required this.controller,
    required this.kind,
    required this.members,
  });

  final AppController controller;
  final String kind;
  final List<UserInfo> members;

  @override
  State<_CallInviteDialog> createState() => _CallInviteDialogState();
}

class _CallInviteDialogState extends State<_CallInviteDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  final Set<int> _selected = <int>{};

  @override
  void initState() {
    super.initState();
    final selfId = widget.controller.session?.userId ?? 0;
    for (final m in widget.members) {
      if (_selected.length >= maxCallInvitees) break;
      if (m.id > 0 && m.id != selfId) _selected.add(m.id);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final selfId = widget.controller.session?.userId ?? 0;
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = widget.members.where((m) {
      if (m.id <= 0 || m.id == selfId) return false;
      if (q.isEmpty) return true;
      return m.displayName.toLowerCase().contains(q) ||
          m.nickname.toLowerCase().contains(q) ||
          m.username.toLowerCase().contains(q);
    }).toList();
    final full = _selected.length >= maxCallInvitees;
    final screen = MediaQuery.sizeOf(context);
    final maxW = math.min(480.0, screen.width * 0.94);
    final maxH = math.max(280.0, screen.height * 0.82);

    return AlertDialog(
      backgroundColor: c.bgSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.border),
      ),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(
        '邀请成员进行${AppController.callKindLabel(widget.kind)}',
        style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w700),
      ),
      content: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW, maxHeight: maxH - 150),
        child: SizedBox(
          width: maxW,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _searchCtrl,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  hintText: '搜索成员姓名或用户名',
                  prefixIcon: Icon(Icons.search_rounded),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Text(
                    '当前群聊',
                    style: TextStyle(fontSize: 12, color: c.textSecondary),
                  ),
                  const Spacer(),
                  AnimatedSwitcher(
                    duration: _reduceMotion(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    child: Text(
                      '已选 ${_selected.length}/$maxCallInvitees 人'
                      '${full ? '（已达上限）' : ''}',
                      key: ValueKey<String>('${_selected.length}-$full'),
                      style: TextStyle(
                        fontSize: 12,
                        color: full ? c.danger : c.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Flexible(
                child: filtered.isEmpty
                    ? Center(
                        child: Text(
                          '没有可邀请的成员',
                          style: TextStyle(color: c.textMuted),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final m = filtered[index];
                          final checked = _selected.contains(m.id);
                          return CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: checked,
                            onChanged: (!checked && full)
                                ? null
                                : (v) {
                                    setState(() {
                                      if (v == true) {
                                        if (_selected.length <
                                            maxCallInvitees) {
                                          _selected.add(m.id);
                                        }
                                      } else {
                                        _selected.remove(m.id);
                                      }
                                    });
                                  },
                            title: Text(
                              m.nickname.isNotEmpty
                                  ? m.nickname
                                  : m.displayName,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.textPrimary),
                            ),
                            subtitle: Text(
                              '@${m.username}',
                              style: TextStyle(color: c.textSecondary),
                            ),
                            secondary: UiAvatar(
                              src: m.avatarUrl,
                              fallback: m.displayName.isNotEmpty
                                  ? m.displayName.characters.first
                                  : '成',
                              width: 32,
                              height: 32,
                              borderRadius: 16,
                              fontSize: 13,
                            ),
                          );
                        },
                      ),
              ),
              if (full)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '最多邀请 $maxCallInvitees 人，已达上限',
                    style: TextStyle(fontSize: 12, color: c.textSecondary),
                  ),
                ),
              const SizedBox(height: 6),
              Text(
                '未选的人不通知；已被邀请但尚未加入的人不计入已加入人数',
                style: TextStyle(fontSize: 12, color: c.textSecondary),
              ),
            ],
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context)
                  .pop(_selected.take(maxCallInvitees).toList()),
          child: const Text('确定'),
        ),
      ],
    );
  }
}

/// 会话上方/全局底部的“正在通话中”横幅：支持返回通话浮层、静音开关与挂断/离开。
class ActiveCallBanner extends StatelessWidget {
  const ActiveCallBanner({
    super.key,
    required this.controller,
    required this.roomKind,
    required this.roomId,
  });

  final AppController controller;
  final String roomKind;
  final int roomId;

  @override
  Widget build(BuildContext context) {
    final call = controller.activeCallForRoom(roomKind, roomId);
    if (call == null) {
      return const SizedBox.shrink(key: ValueKey<String>('active-call-none'));
    }
    return CallBannerCard(
      key: ValueKey<String>('active-call-${call['id']}'),
      controller: controller,
      call: call,
      reduceMotion: _reduceMotion(context),
    );
  }
}

/// 通话状态横幅（房间顶部横幅与全局最小化通话条共用）。
class CallBannerCard extends StatelessWidget {
  const CallBannerCard({
    super.key,
    required this.controller,
    required this.call,
    this.compact = false,
    this.reduceMotion = true,
  });

  final AppController controller;
  final Map<String, dynamic> call;
  final bool compact;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final id = AppController.callIdOf(call);
    final kind = call['kind']?.toString() ?? 'voice';
    final joined = AppController.callJoinedCount(call);
    final busy = controller.callActionBusy;
    final isCurrent =
        AppController.callIdOf(controller.currentCall) == id && id > 0;
    final media = controller.callMedia;
    final connected =
        isCurrent &&
        (media.phase == CallMediaPhase.connected ||
            media.phase == CallMediaPhase.reconnecting);

    String statusText;
    if (isCurrent) {
      switch (media.phase) {
        case CallMediaPhase.connecting:
          statusText = '正在连接通话媒体…';
        case CallMediaPhase.connected:
          statusText = media.micOn ? '麦克风已开启' : '麦克风已静音';
        case CallMediaPhase.reconnecting:
          statusText = '媒体重连中…';
        case CallMediaPhase.error:
          statusText = '媒体连接失败';
        case CallMediaPhase.statusOnly:
          statusText = '仅通话状态（无媒体）';
        case CallMediaPhase.ended:
          statusText = '通话已结束';
        case CallMediaPhase.idle:
          statusText = '通话状态同步中';
      }
    } else {
      statusText = '已加入 $joined 人';
    }

    final label = '通话中 · ${AppController.callKindLabel(kind)} · $statusText';
    return Material(
      color: c.bgSurface,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 16,
          vertical: compact ? 6 : 8,
        ),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: c.borderSubtle),
            top: compact ? BorderSide(color: c.borderSubtle) : BorderSide.none,
          ),
        ),
        child: Row(
          children: [
            _CallPulseDot(
              color: connected ? c.success : c.accent,
              reduceMotion: reduceMotion ? true : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: c.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (isCurrent) ...[
              IconButton(
                tooltip: media.micOn ? '静音' : '取消静音',
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                onPressed: media.micBusy
                    ? null
                    : () => controller.callMediaService.toggleMic(),
                icon: media.micBusy
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: c.textSecondary,
                        ),
                      )
                    : Icon(
                        media.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                        color: media.micOn ? c.textSecondary : c.danger,
                      ),
              ),
              const SizedBox(width: 4),
            ],
            if (!isCurrent && controller.canEndCall(call)) ...[
              TextButton(
                onPressed: busy ? null : () => controller.endActiveCall(call),
                style: TextButton.styleFrom(
                  foregroundColor: c.danger,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                ),
                child: const Text('结束', style: TextStyle(fontSize: 12)),
              ),
              const SizedBox(width: 6),
            ],
            if (isCurrent) ...[
              OutlinedButton(
                onPressed: busy ? null : controller.hangUpCurrentCall,
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.danger,
                  backgroundColor: c.bgSurface,
                  side: BorderSide(color: c.danger.withValues(alpha: 0.35)),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  minimumSize: const Size(0, 30),
                ),
                child: Text(
                  controller.canEndCall(call) ? '挂断' : '离开',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              const SizedBox(width: 6),
            ],
            FilledButton(
              onPressed: busy
                  ? null
                  : () {
                      if (isCurrent) {
                        controller.restoreCallOverlay();
                      } else {
                        unawaited(controller.joinCall(call));
                      }
                    },
              style: FilledButton.styleFrom(
                backgroundColor: c.accentFill,
                foregroundColor: c.textInverse,
                disabledBackgroundColor: c.accentFill.withValues(alpha: 0.55),
                disabledForegroundColor: c.textInverse,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                minimumSize: const Size(0, 30),
              ),
              child: Text(
                busy
                    ? '处理中…'
                    : (isCurrent
                          ? '返回通话'
                          : (kind == 'screen' ? '加入共享' : '加入通话')),
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CallPulseDot extends StatefulWidget {
  const _CallPulseDot({required this.color, this.reduceMotion});

  final Color color;
  final bool? reduceMotion;

  @override
  State<_CallPulseDot> createState() => _CallPulseDotState();
}

class _CallPulseDotState extends State<_CallPulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = widget.reduceMotion ?? _reduceMotion(context);
    if (reduce) {
      _controller.stop();
      _controller.value = 0;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = Curves.easeInOut.transform(_controller.value);
        return Container(
          width: 8 + 2 * t,
          height: 8 + 2 * t,
          decoration: BoxDecoration(
            color: widget.color.withValues(alpha: 0.75 + 0.25 * t),
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: widget.color.withValues(alpha: 0.25 * (1 - t)),
                spreadRadius: 2 + 2 * t,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Flutter 原生通话舞台：直接在应用内完成 WebRTC 语音、视频与屏幕共享。
class CallOverlayView extends StatefulWidget {
  const CallOverlayView({super.key, required this.controller});

  final AppController controller;

  @override
  State<CallOverlayView> createState() => _CallOverlayViewState();
}

class _CallOverlayViewState extends State<CallOverlayView> {
  bool _showMembers = false;
  bool _leaving = false;
  Timer? _ticker;

  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _confirmLeave() async {
    final c = controller.currentCall;
    if (c == null || _leaving) return;
    if (!controller.canEndCurrentCall) {
      setState(() => _leaving = true);
      await controller.hangUpCurrentCall();
      if (mounted) setState(() => _leaving = false);
      return;
    }
    final cColors = FlatColors.of(context);
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: cColors.bgSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: cColors.border),
        ),
        title: Text('离开通话？', style: TextStyle(color: cColors.textPrimary)),
        content: Text(
          '你可以仅自己离开，或结束整场通话（所有人都会断开）。',
          style: TextStyle(color: cColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('cancel'),
            child: const Text('取消'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop('leave'),
            child: const Text('仅我离开'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('end'),
            style: FilledButton.styleFrom(
              backgroundColor: cColors.dangerFill,
              foregroundColor: cColors.textInverse,
            ),
            child: const Text('结束通话'),
          ),
        ],
      ),
    );
    if (choice == null || choice == 'cancel' || !mounted) return;
    setState(() => _leaving = true);
    try {
      if (choice == 'end') {
        await controller.endActiveCall(c);
      } else {
        await controller.hangUpCurrentCall();
      }
    } finally {
      if (mounted) setState(() => _leaving = false);
    }
  }

  Future<void> _handleScreenTap() async {
    final media = controller.callMediaService;
    if (controller.callMedia.screenOn) {
      await media.toggleScreenShare();
      return;
    }
    final sources = await media.listScreenSources();
    if (!mounted) return;
    if (sources.length <= 1) {
      await media.toggleScreenShare(
        sourceId: sources.isNotEmpty ? sources.first.id : null,
      );
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => _ScreenSourcePicker(sources: sources),
    );
    if (selected != null && mounted) {
      await media.toggleScreenShare(sourceId: selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final call = controller.currentCall;
    final media = controller.callMedia;
    final kind = call?['kind']?.toString() ?? media.callKind;
    final name = controller.activeRoom?.name ?? '';
    final selfId = controller.session?.userId ?? 0;

    return ColoredBox(
      key: const ValueKey<String>('call-overlay-native'),
      color: c.bgApp,
      child: Column(
        children: [
          _buildTopBar(c, kind, name),
          if (media.mediaErrors.isNotEmpty) _buildMediaErrorStrip(c, media),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final narrow = constraints.maxWidth < 720;
                final stage = _buildStageArea(c, media, selfId);
                if (narrow || !_showMembers) {
                  if (narrow && _showMembers) {
                    return _buildMembersPanel(
                      c,
                      media,
                      onClose: () => setState(() => _showMembers = false),
                    );
                  }
                  return stage;
                }
                return Row(
                  children: [
                    Expanded(child: stage),
                    SizedBox(width: 260, child: _buildMembersPanel(c, media)),
                  ],
                );
              },
            ),
          ),
          _buildControlBar(c, media),
        ],
      ),
    );
  }

  Widget _buildTopBar(FlatColors c, String kind, String roomName) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: '最小化（继续通话）',
            onPressed: controller.minimizeCallOverlay,
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
            color: c.textSecondary,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  roomName.isNotEmpty
                      ? '$roomName · ${AppController.callKindLabel(kind)}'
                      : AppController.callKindLabel(kind),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
                Text(
                  _connectionLabel(controller.callMedia.phase),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: c.textSecondary),
                ),
              ],
            ),
          ),
          if (MediaQuery.sizeOf(context).width >= 720)
            IconButton(
              tooltip: '成员列表',
              isSelected: _showMembers,
              onPressed: () => setState(() => _showMembers = !_showMembers),
              icon: const Icon(Icons.people_alt_outlined),
              color: _showMembers ? c.accent : c.textSecondary,
            ),
        ],
      ),
    );
  }

  String _connectionLabel(CallMediaPhase phase) {
    switch (phase) {
      case CallMediaPhase.idle:
        return '准备连接';
      case CallMediaPhase.connecting:
        return '正在连接媒体服务器…';
      case CallMediaPhase.connected:
        return '已连接 · 原生实时通话';
      case CallMediaPhase.reconnecting:
        return '网络波动，正在重连…';
      case CallMediaPhase.error:
        return '连接失败';
      case CallMediaPhase.statusOnly:
        return '仅通话状态（媒体未配置）';
      case CallMediaPhase.ended:
        return '通话已结束';
    }
  }

  Widget _buildMediaErrorStrip(FlatColors c, CallMediaState media) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: c.warningSoft,
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final e in media.mediaErrors.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.warning_amber_rounded,
                      size: 14,
                      color: c.warning,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _friendlyMediaError(e.value),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: c.textPrimary),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStageArea(FlatColors c, CallMediaState media, int selfId) {
    if (media.phase == CallMediaPhase.statusOnly) {
      return _StatusCard(
        icon: Icons.info_outline_rounded,
        iconColor: c.warning,
        title: '仅通话状态（无媒体）',
        body: '服务端尚未配置 Cloudflare Realtime SFU，当前仅同步通话状态与成员，不会采集麦克风、摄像头或屏幕。',
        actionLabel: '重新尝试连接',
        onAction: media.isBusy
            ? null
            : () => unawaited(controller.openCallMediaAgain()),
      );
    }
    if (media.phase == CallMediaPhase.error) {
      return _StatusCard(
        icon: Icons.wifi_off_rounded,
        iconColor: c.danger,
        title: '媒体连接失败',
        body: _friendlyMediaError(
          media.error,
          fallback: '无法连接到通话媒体服务，请检查网络后重试。',
        ),
        actionLabel: '重试连接',
        onAction: media.isBusy
            ? null
            : () => unawaited(controller.openCallMediaAgain()),
      );
    }
    if (media.phase == CallMediaPhase.ended) {
      return _StatusCard(
        icon: Icons.call_end_rounded,
        iconColor: c.textMuted,
        title: '通话已结束',
        body: _friendlyMediaError(
          media.error,
          fallback: '对方已挂断或通话已被结束，本地采集已停止。',
        ),
        actionLabel: '关闭',
        onAction: controller.leaveCallLocally,
      );
    }

    final screenTile = media.primaryScreenTile;
    final otherTiles = media.videos.where((v) => !v.isScreen).toList();
    final connected =
        media.phase == CallMediaPhase.connected ||
        media.phase == CallMediaPhase.reconnecting;

    if (screenTile != null) {
      return Column(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
              child: _VideoSurface(tile: screenTile, flat: c, bigLabel: true),
            ),
          ),
          if (otherTiles.isNotEmpty || media.participants.isNotEmpty)
            SizedBox(
              height: 118,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                children: [
                  for (final t in otherTiles)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: SizedBox(
                        width: 170,
                        child: _VideoSurface(tile: t, flat: c),
                      ),
                    ),
                  for (final p in _participantsWithoutTile(
                    media.participants,
                    otherTiles,
                  ))
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: SizedBox(
                        width: 140,
                        child: _AvatarTile(participant: p, flat: c),
                      ),
                    ),
                ],
              ),
            ),
        ],
      );
    }

    final cardUsers = <_StagePerson>[];
    for (final t in otherTiles) {
      cardUsers.add(_StagePerson.tile(t));
    }
    final tiledUserIds = otherTiles.map((t) => t.userId).toSet();
    for (final p in media.participants) {
      if (tiledUserIds.contains(p.userId)) continue;
      cardUsers.add(_StagePerson.person(p));
    }
    if (cardUsers.isEmpty && selfId > 0) {
      cardUsers.add(
        _StagePerson.person(
          CallParticipantMedia(
            userId: selfId,
            name: controller.session?.displayName ?? '我',
            isLocal: true,
            micOn: media.micOn,
          ),
        ),
      );
    }

    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final h = constraints.maxHeight;
              final n = cardUsers.length;
              int cols = 1;
              if (w >= 560) {
                cols = n <= 1 ? 1 : (n <= 4 ? 2 : 3);
              } else {
                cols = n <= 1 ? 1 : 2;
              }
              final rows = ((n + cols - 1) ~/ cols).clamp(1, n).toDouble();
              final aspect = (w / cols) / ((h / rows).clamp(110.0, h));
              return GridView.builder(
                itemCount: cardUsers.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  childAspectRatio: aspect.isFinite && aspect > 0
                      ? aspect
                      : 1.3,
                ),
                itemBuilder: (context, index) {
                  final item = cardUsers[index];
                  final tile = item.tile;
                  if (tile != null) {
                    return _VideoSurface(tile: tile, flat: c);
                  }
                  return _AvatarTile(participant: item.person!, flat: c);
                },
              );
            },
          ),
        ),
        if (media.phase == CallMediaPhase.connecting || !connected)
          Positioned(
            top: 16,
            left: 0,
            right: 0,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: c.bgElevated,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: c.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: c.accent,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      media.phase == CallMediaPhase.reconnecting
                          ? '媒体重连中…'
                          : '正在连接并开启设备…',
                      style: TextStyle(fontSize: 12, color: c.textPrimary),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  List<CallParticipantMedia> _participantsWithoutTile(
    List<CallParticipantMedia> participants,
    List<CallVideoTile> tiles,
  ) {
    final ids = tiles.map((t) => t.userId).toSet();
    return participants.where((p) => !ids.contains(p.userId)).toList();
  }

  Widget _buildMembersPanel(
    FlatColors c,
    CallMediaState media, {
    VoidCallback? onClose,
  }) {
    final list = media.participants;
    return Container(
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(left: BorderSide(color: c.borderSubtle)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '通话成员（${list.length}）',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                if (onClose != null)
                  IconButton(
                    onPressed: onClose,
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: list.length,
              itemBuilder: (context, i) {
                final p = list[i];
                final initial = p.name.isNotEmpty
                    ? p.name.characters.first
                    : '成';
                return ListTile(
                  dense: true,
                  leading: CircleAvatar(
                    radius: 16,
                    backgroundColor: c.accentSoft,
                    child: Text(
                      initial,
                      style: TextStyle(color: c.accent, fontSize: 13),
                    ),
                  ),
                  title: Text(
                    '${p.name}${p.isLocal ? '（我）' : ''}',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: c.textPrimary),
                  ),
                  subtitle: p.isCreator
                      ? Text(
                          '发起人',
                          style: TextStyle(
                            fontSize: 11,
                            color: c.textSecondary,
                          ),
                        )
                      : null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        p.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                        size: 16,
                        color: p.micOn ? c.success : c.textMuted,
                      ),
                      if (p.screenOn) ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.screen_share_rounded,
                          size: 16,
                          color: c.accent,
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControlBar(FlatColors c, CallMediaState media) {
    final controlsEnabled =
        media.phase == CallMediaPhase.connected ||
        media.phase == CallMediaPhase.reconnecting;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(top: BorderSide(color: c.borderSubtle)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 560;
          final showMembersButton = constraints.maxWidth < 720;
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ControlButton(
                  key: const ValueKey<String>('call-btn-mic'),
                  icon: media.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                  label: media.micOn ? '静音' : '取消静音',
                  active: media.micOn,
                  danger: !media.micOn,
                  busy: media.micBusy,
                  compact: narrow,
                  onPressed: controlsEnabled && !media.micBusy
                      ? () => controller.callMediaService.toggleMic()
                      : null,
                ),
                SizedBox(width: narrow ? 8 : 14),
                _ControlButton(
                  key: const ValueKey<String>('call-btn-camera'),
                  icon: media.cameraOn
                      ? Icons.videocam_rounded
                      : Icons.videocam_off_rounded,
                  label: media.cameraOn ? '关闭视频' : '开启视频',
                  active: media.cameraOn,
                  busy: media.cameraBusy,
                  compact: narrow,
                  onPressed: controlsEnabled && !media.cameraBusy
                      ? () => controller.callMediaService.toggleCamera()
                      : null,
                ),
                SizedBox(width: narrow ? 8 : 14),
                _ControlButton(
                  key: const ValueKey<String>('call-btn-screen'),
                  icon: media.screenOn
                      ? Icons.stop_screen_share_rounded
                      : Icons.screen_share_rounded,
                  label: media.screenOn ? '停止共享' : '共享屏幕',
                  active: media.screenOn,
                  accentWhenActive: true,
                  busy: media.screenBusy,
                  compact: narrow,
                  onPressed: controlsEnabled && !media.screenBusy
                      ? () => unawaited(_handleScreenTap())
                      : null,
                ),
                SizedBox(width: narrow ? 8 : 14),
                _ControlButton(
                  key: const ValueKey<String>('call-btn-speaker'),
                  icon: media.speakerMuted
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  label: media.speakerMuted ? '开声音' : '扬声器',
                  active: !media.speakerMuted,
                  compact: narrow,
                  onPressed: () => controller.callMediaService.setSpeakerMuted(
                    !media.speakerMuted,
                  ),
                ),
                if (showMembersButton) ...[
                  SizedBox(width: narrow ? 8 : 14),
                  _ControlButton(
                    key: const ValueKey<String>('call-btn-members'),
                    icon: Icons.people_alt_rounded,
                    label: '成员',
                    active: _showMembers,
                    compact: narrow,
                    onPressed: () =>
                        setState(() => _showMembers = !_showMembers),
                  ),
                ],
                SizedBox(width: narrow ? 8 : 14),
                _ControlButton(
                  key: const ValueKey<String>('call-btn-minimize'),
                  icon: Icons.chat_bubble_outline_rounded,
                  label: '返回聊天',
                  compact: narrow,
                  onPressed: controller.minimizeCallOverlay,
                ),
                SizedBox(width: narrow ? 8 : 14),
                _ControlButton(
                  key: const ValueKey<String>('call-btn-hangup'),
                  icon: Icons.call_end_rounded,
                  label: controller.canEndCurrentCall ? '挂断' : '离开',
                  isHangUp: true,
                  compact: narrow,
                  onPressed: _leaving ? null : () => unawaited(_confirmLeave()),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _StagePerson {
  const _StagePerson.tile(this.tile) : person = null;
  const _StagePerson.person(this.person) : tile = null;

  final CallVideoTile? tile;
  final CallParticipantMedia? person;
}

class _VideoSurface extends StatelessWidget {
  const _VideoSurface({
    required this.tile,
    required this.flat,
    this.bigLabel = false,
  });

  final CallVideoTile tile;
  final FlatColors flat;
  final bool bigLabel;

  @override
  Widget build(BuildContext context) {
    final renderer = tile.renderer;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: flat.borderSubtle),
        ),
        child: Container(
          color: const Color(0xFF11151D),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (renderer != null && tile.hasTrack)
                Positioned.fill(
                  child: RTCVideoView(
                    renderer,
                    objectFit: tile.isScreen
                        ? RTCVideoViewObjectFit.RTCVideoViewObjectFitContain
                        : RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    mirror: tile.isLocal && !tile.isScreen,
                    placeholderBuilder: (_) => _placeholder('画面准备中…'),
                  ),
                )
              else
                Positioned.fill(child: _placeholder('正在接收画面…')),
              Positioned(
                left: 10,
                bottom: 10,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (tile.isScreen) ...[
                          const Icon(
                            Icons.screen_share_rounded,
                            size: 13,
                            color: Colors.white70,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Flexible(
                          child: Text(
                            tile.isScreen
                                ? (tile.isLocal ? '我的屏幕' : '${tile.name} 的屏幕')
                                : '${tile.name}${tile.isLocal ? '（我）' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: bigLabel ? 13 : 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _placeholder(String text) {
    return Container(
      color: const Color(0xFF161B25),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: bigLabel ? 34 : 26,
              backgroundColor: flat.accentSoft2.withValues(alpha: 0.22),
              child: Icon(
                tile.isScreen
                    ? Icons.desktop_windows_rounded
                    : Icons.person_rounded,
                color: Colors.white70,
                size: bigLabel ? 34 : 26,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              text,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class _AvatarTile extends StatelessWidget {
  const _AvatarTile({required this.participant, required this.flat});

  final CallParticipantMedia participant;
  final FlatColors flat;

  @override
  Widget build(BuildContext context) {
    final initial = participant.name.isNotEmpty
        ? participant.name.characters.first
        : '成';
    return Container(
      decoration: BoxDecoration(
        color: flat.bgSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: flat.borderSubtle),
      ),
      child: Stack(
        children: [
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 28,
                  backgroundColor: flat.accentSoft,
                  child: Text(
                    initial,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: flat.accent,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '${participant.name}${participant.isLocal ? '（我）' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: flat.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            right: 10,
            bottom: 10,
            child: Icon(
              participant.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
              size: 18,
              color: participant.micOn ? flat.success : flat.danger,
            ),
          ),
        ],
      ),
    );
  }
}

class _ControlButton extends StatelessWidget {
  const _ControlButton({
    super.key,
    required this.icon,
    required this.label,
    this.active = false,
    this.danger = false,
    this.accentWhenActive = false,
    this.isHangUp = false,
    this.busy = false,
    this.compact = false,
    this.onPressed,
  });

  final IconData icon;
  final String label;
  final bool active;
  final bool danger;
  final bool accentWhenActive;
  final bool isHangUp;
  final bool busy;
  final bool compact;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    Color bg;
    Color fg;
    if (isHangUp) {
      bg = c.dangerFill;
      fg = c.textInverse;
    } else if (accentWhenActive && active) {
      bg = c.accentSoft;
      fg = c.accent;
    } else if (active) {
      bg = c.bgActive;
      fg = c.textPrimary;
    } else if (danger) {
      bg = c.dangerSoft;
      fg = c.danger;
    } else {
      bg = c.bgSurface2;
      fg = c.textSecondary;
    }
    final disabled = onPressed == null;
    return Opacity(
      opacity: disabled && !busy ? 0.5 : 1.0,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          hoverColor: disabled
              ? Colors.transparent
              : c.bgHover.withValues(alpha: 0.35),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 14,
              vertical: 10,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                busy
                    ? SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: fg,
                        ),
                      )
                    : Icon(icon, size: 22, color: fg),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: fg,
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

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.body,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String body;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          margin: const EdgeInsets.all(20),
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: c.bgSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.borderSubtle),
            boxShadow: [
              BoxShadow(
                color: c.shadowFloat.withValues(alpha: c.isDark ? 0.35 : 0.08),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 40, color: iconColor),
              const SizedBox(height: 14),
              Text(
                title,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                body,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: c.textSecondary,
                  height: 1.5,
                ),
              ),
              if (actionLabel != null) ...[
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: onAction,
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accentFill,
                    foregroundColor: c.textInverse,
                    disabledBackgroundColor: c.accentFill.withValues(
                      alpha: 0.55,
                    ),
                    disabledForegroundColor: c.textInverse,
                    elevation: 0,
                  ),
                  child: onAction == null
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: c.textInverse,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(actionLabel!),
                          ],
                        )
                      : Text(actionLabel!),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ScreenSourcePicker extends StatefulWidget {
  const _ScreenSourcePicker({required this.sources});

  final List<CallScreenSource> sources;

  @override
  State<_ScreenSourcePicker> createState() => _ScreenSourcePickerState();
}

class _ScreenSourcePickerState extends State<_ScreenSourcePicker> {
  String? _selected;

  @override
  void initState() {
    super.initState();
    if (widget.sources.isNotEmpty) _selected = widget.sources.first.id;
  }

  @override
  Widget build(BuildContext context) {
    final c = FlatColors.of(context);
    final screen = MediaQuery.sizeOf(context);
    return AlertDialog(
      backgroundColor: c.bgSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.border),
      ),
      title: Text(
        '选择要共享的内容',
        style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: math.min(560, math.max(240, screen.width * 0.86)),
        height: math.min(420, math.max(240, screen.height * 0.55)),
        child: GridView.builder(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 1.55,
          ),
          itemCount: widget.sources.length,
          itemBuilder: (context, i) {
            final s = widget.sources[i];
            final selected = s.id == _selected;
            return InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _selected = s.id),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: selected ? c.accentSoft : c.bgSurface2,
                  border: Border.all(
                    color: selected ? c.accent : c.border,
                    width: selected ? 2 : 1,
                  ),
                ),
                child: Column(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: s.thumbnail != null
                            ? LayoutBuilder(
                                builder: (context, constraints) {
                                  final dpr =
                                      MediaQuery.devicePixelRatioOf(context);
                                  final maxW = constraints.maxWidth;
                                  return Image.memory(
                                    s.thumbnail!,
                                    fit: BoxFit.contain,
                                    cacheWidth: maxW.isFinite && maxW > 0
                                        ? (maxW * dpr).round()
                                        : null,
                                  );
                                },
                              )
                            : Icon(
                                s.isScreen
                                    ? Icons.desktop_windows_rounded
                                    : Icons.window_rounded,
                                size: 36,
                                color: c.textMuted,
                              ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: Text(
                        s.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: c.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _selected == null
              ? null
              : () => Navigator.of(context).pop(_selected),
          style: FilledButton.styleFrom(
            backgroundColor: c.accentFill,
            foregroundColor: c.textInverse,
          ),
          child: const Text('开始共享'),
        ),
      ],
    );
  }
}
