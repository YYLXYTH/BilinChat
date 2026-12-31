import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../core/api_client.dart';
import '../core/auto_media_cache.dart';
import '../core/cache_store.dart';
import '../core/call_media.dart';
import '../core/chat_state.dart';
import '../core/inbox_service.dart';
import '../core/local_files_cache.dart';
import '../core/models.dart';
import '../core/pending_attachments.dart';
import '../core/server_url.dart';
import '../core/upload_rules.dart';
import '../platform/platform_bridge.dart';

class AppController extends ChangeNotifier {
  AppController({CallMediaService? callMediaService}) {
    this.callMediaService =
        callMediaService ?? NativeCallMediaService(() => api);
    this.callMediaService.onSessionUpdated = _onCallSessionUpdated;
    this.callMediaService.addListener(_onCallMediaServiceChanged);
    _bindInboxCallbacks();
  }

  void _onCallMediaServiceChanged() {
    _safeNotify();
  }

  void _onCallSessionUpdated(Map<String, dynamic> call, String generation) {
    final callId = _callIdOf(call) > 0
        ? _callIdOf(call)
        : _callIdOf(currentCall);
    if (callId > 0 && _callIdOf(currentCall) == callId) {
      currentCall = Map<String, dynamic>.from(call)..['status'] = 'active';
      currentCallToken = generation;
      activeCalls[_callRoomKeyOf(call)] = currentCall!;
      _callEventSeq++;
      _safeNotify();
    }
  }

  final CacheStore cacheStore = CacheStore();
  late final InboxService inbox = InboxService();

  // 通话状态与 Flutter 原生 WebRTC 媒体（SFU 信令 + flutter_webrtc 采集/渲染）。
  final Map<String, Map<String, dynamic>> activeCalls = {};
  Map<String, dynamic>? currentCall;

  /// 当前通话媒体会话 generation（非空表示已进入原生媒体会话）。
  String? currentCallToken;

  /// 当前通话的原生媒体会话服务（WebRTC 信令、设备采集与 SFU 连接状态）。
  late final CallMediaService callMediaService;

  CallMediaState get callMedia => callMediaService.state;

  String? callEndError;
  bool inCallOverlay = false;
  bool _callActionBusy = false;
  bool get callActionBusy => _callActionBusy;
  int _callActionSeq = 0;
  int _callResetEpoch = 0;
  int _callEventSeq = 0;
  int _callRefreshSeq = 0;
  int _sessionEpoch = 0;

  // 终态墓碑：ended 的 call.id 后续 active 事件一律忽略。
  final Set<int> _endedCallIds = <int>{};
  // 每个房间已见过的最大 call.id（call.id 自增，可作版本号）。
  final Map<String, int> _roomCallVersion = <String, int>{};
  final Set<int> _notifiedCallInvites = <int>{};

  @visibleForTesting
  void Function(int callId, String title, String body)?
  debugOnCallInviteNotified;

  static int _callInt(dynamic v) {
    if (v is num) return v.toInt();
    return int.tryParse('$v') ?? 0;
  }

  static int _callIdOf(Map<String, dynamic>? call) =>
      call == null ? 0 : _callInt(call['id']);

  static String _callRoomKeyOf(Map<String, dynamic>? call) {
    if (call == null) return '';
    final kind = call['channelKind']?.toString() ?? '';
    final id = _callInt(call['channelId']);
    if (kind.isEmpty || id <= 0) return '';
    return '$kind:$id';
  }

  static String? _callRoomKeyOfRef(dynamic ref) {
    if (ref is! Map) return null;
    final kind =
        ref['kind']?.toString() ?? ref['channelKind']?.toString() ?? '';
    final id = _callInt(ref['id'] ?? ref['channelId']);
    if (kind.isEmpty || id <= 0) return null;
    return '$kind:$id';
  }

  String? _roomKeyForCallId(int callId) {
    if (callId <= 0) return null;
    for (final entry in activeCalls.entries) {
      if (_callIdOf(entry.value) == callId) return entry.key;
    }
    final cur = currentCall;
    if (cur != null && _callIdOf(cur) == callId) {
      final key = _callRoomKeyOf(cur);
      if (key.isNotEmpty) return key;
    }
    return null;
  }

  Map<String, dynamic>? activeCallForRoom(String kind, int id) {
    return activeCalls['$kind:$id'];
  }

  /// 通话对象 id（0 表示无效）。
  static int callIdOf(Map<String, dynamic>? call) => _callIdOf(call);

  static String callKindLabel(String kind) {
    if (kind == 'video') return '视频通话';
    if (kind == 'screen') return '屏幕共享';
    return '语音通话';
  }

  /// 已加入人数：只统计 creator / joined，不把 invited 算作已加入。
  static int callJoinedCount(Map<String, dynamic>? call) =>
      _callRoleCount(call, const <String>{'creator', 'joined'});

  /// 已邀请但尚未加入的人数。
  static int callInvitedCount(Map<String, dynamic>? call) =>
      _callRoleCount(call, const <String>{'invited'});

  static int _callRoleCount(Map<String, dynamic>? call, Set<String> roles) {
    if (call == null) return 0;
    final participants = call['participants'];
    if (participants is! List) return 0;
    final seen = <int>{};
    final anonymous = <int>{};
    var unknown = 0;
    for (final raw in participants) {
      if (raw is! Map) continue;
      final role = raw['role']?.toString() ?? '';
      if (!roles.contains(role)) continue;
      final uid = _callInt(raw['userId'] ?? raw['user_id']);
      if (uid > 0) {
        seen.add(uid);
      } else {
        anonymous.add(unknown++);
      }
    }
    return seen.length + anonymous.length;
  }

  bool canEndCall(Map<String, dynamic>? call) {
    if (call == null) return false;
    final selfId = session?.userId ?? 0;
    if (selfId <= 0) return false;
    if (_callInt(call['createdBy']) == selfId) return true;
    if (session?.isAdmin ?? false) return true;
    final kind = call['channelKind']?.toString() ?? '';
    final id = _callInt(call['channelId']);
    Room? room;
    if (id > 0) {
      for (final r in rooms) {
        if (r.id == id && (kind.isEmpty || r.kind == kind)) {
          room = r;
          break;
        }
      }
      final active = activeRoom;
      if (room == null &&
          active != null &&
          active.id == id &&
          (kind.isEmpty || active.kind == kind)) {
        room = active;
      }
    }
    if (room == null) return false;
    return room.myRole == 'owner' || room.myRole == 'admin';
  }

  bool get canEndCurrentCall => canEndCall(currentCall);

  void _rememberEndedCall(int callId) {
    if (callId <= 0) return;
    _endedCallIds.add(callId);
    if (_endedCallIds.length > 4096) {
      _endedCallIds.remove(_endedCallIds.first);
    }
  }

  void _closeOverlayIfMatches(int callId) {
    if (callId <= 0) return;
    if (_callIdOf(currentCall) == callId) {
      inCallOverlay = false;
      currentCall = null;
      currentCallToken = null;
      callEndError = null;
      unawaited(callMediaService.stop(notifyServer: false));
    }
  }

  /// 记录通话终态并清理本地状态；不会触碰比房间版本更旧的事件（由调用方先判断）。
  void _applyCallTerminal(int callId, {String? roomKey}) {
    if (callId <= 0) return;
    final key =
        roomKey ?? _roomKeyForCallId(callId) ?? _callRoomKeyOf(currentCall);
    if (key.isNotEmpty) {
      final known = _roomCallVersion[key] ?? 0;
      if (callId >= known) _roomCallVersion[key] = callId;
    }
    _rememberEndedCall(callId);
    activeCalls.removeWhere((roomKey, value) {
      final cid = _callIdOf(value);
      if (cid == callId) return true;
      if (roomKey == key && cid > 0 && cid < callId) {
        _rememberEndedCall(cid);
        _closeOverlayIfMatches(cid);
        return true;
      }
      return false;
    });
    _closeOverlayIfMatches(callId);
    final cur = currentCall;
    if (cur != null &&
        key.isNotEmpty &&
        _callRoomKeyOf(cur) == key &&
        _callIdOf(cur) <= callId) {
      _closeOverlayIfMatches(_callIdOf(cur));
    }
    _callEventSeq++;
  }

  /// 应用一个通话对象；返回是否作为 active 通话生效。
  bool _upsertCall(Map<String, dynamic> call) {
    final id = _callIdOf(call);
    if (id <= 0) return false;
    final key = _callRoomKeyOf(call);
    if (key.isEmpty) return false;
    if (_endedCallIds.contains(id)) return false;
    final known = _roomCallVersion[key] ?? 0;
    if (id < known) return false;
    if (call['status'] == 'active') {
      _roomCallVersion[key] = id;
      final previous = activeCalls[key];
      final previousId = _callIdOf(previous);
      if (previousId > 0 && previousId != id) {
        _rememberEndedCall(previousId);
        _closeOverlayIfMatches(previousId);
      }
      final cur = currentCall;
      if (cur != null && _callRoomKeyOf(cur) == key && _callIdOf(cur) != id) {
        final curId = _callIdOf(cur);
        _rememberEndedCall(curId);
        _closeOverlayIfMatches(curId);
      }
      activeCalls[key] = call;
      if (cur != null && _callIdOf(cur) == id) {
        currentCall = Map<String, dynamic>.from(call);
      }
      _callEventSeq++;
      return true;
    }
    // ended 是终态：记录墓碑、移除该房间的 active 并关闭匹配的浮层。
    _applyCallTerminal(id, roomKey: key);
    return false;
  }

  Future<void> _handleCallEvent(String name, Map<String, dynamic> event) async {
    final rawCall = event['call'];
    final call = rawCall is Map
        ? Map<String, dynamic>.from(rawCall)
        : <String, dynamic>{};
    if (name == 'call_state') {
      if (call.isNotEmpty) _upsertCall(call);
      _safeNotify();
      return;
    }
    if (name == 'call_ended') {
      final callId = _callInt(event['callId']);
      if (callId <= 0) return;
      final roomKey =
          _callRoomKeyOfRef(event['room']) ??
          _roomKeyForCallId(callId) ??
          (_callIdOf(currentCall) == callId
              ? _callRoomKeyOf(currentCall)
              : null);
      if (roomKey != null &&
          roomKey.isNotEmpty &&
          callId < (_roomCallVersion[roomKey] ?? 0)) {
        // 旧通话的迟到结束事件，不能影响房间内更新的通话。
        return;
      }
      _applyCallTerminal(callId, roomKey: roomKey);
      _safeNotify();
      return;
    }
    if (name == 'call_invited' && call.isNotEmpty) {
      final acceptedActive = _upsertCall(call);
      final callId = _callIdOf(call);
      final selfId = session?.userId ?? 0;
      final isActive = call['status'] == 'active';
      final fromOther = selfId > 0 && _callInt(call['createdBy']) != selfId;
      if (acceptedActive &&
          isActive &&
          callId > 0 &&
          fromOther &&
          !_endedCallIds.contains(callId) &&
          !_notifiedCallInvites.contains(callId) &&
          notifyEnabled &&
          !appMutedFromTray) {
        _notifiedCallInvites.add(callId);
        final inviter = event['inviter'];
        final inviterName = inviter is Map
            ? (inviter['displayName']?.toString() ?? '')
            : '';
        final roomInfo = event['room'];
        final roomName = roomInfo is Map
            ? (roomInfo['name']?.toString() ?? '')
            : '';
        final label = callKindLabel('${call['kind'] ?? 'voice'}');
        final title = roomName.isNotEmpty
            ? roomName
            : (inviterName.isNotEmpty ? inviterName : '会话邀请');
        final body = '邀请你进行$label';
        final epoch = _sessionEpoch;
        if (_disposed || epoch != _sessionEpoch) return;
        try {
          debugOnCallInviteNotified?.call(callId, title, body);
          await PlatformBridge.instance.showMessageNotification(
            roomId: _callInt(call['channelId']) > 0
                ? _callInt(call['channelId'])
                : -callId,
            kind: call['channelKind']?.toString() ?? 'public',
            title: title,
            body: body,
            sound: notifySound,
            qqPopup: qqPopupEnabled,
          );
        } catch (_) {}
      }
      _safeNotify();
    }
  }

  /// 对账 /active 快照。请求期间若处理过通话事件（或本地变更），丢弃并重拉，
  /// 旧账号 / 旧刷新序号 / 已销毁后的响应一律丢弃。
  Future<void> refreshActiveCalls() async {
    if (_disposed || session == null) return;
    final epoch = _sessionEpoch;
    final refreshId = ++_callRefreshSeq;
    for (var attempt = 0; attempt < 3; attempt++) {
      final seq = _callEventSeq;
      List<Map<String, dynamic>> list;
      try {
        list = await api.activeCalls();
      } catch (_) {
        return;
      }
      if (_disposed || epoch != _sessionEpoch) return;
      if (refreshId != _callRefreshSeq) return;
      if (_callEventSeq != seq) {
        // 快照在途期间该房间（或其它房间）有事件/本地变更，旧快照作废重拉。
        continue;
      }
      _applyActiveCallsSnapshot(list);
      return;
    }
  }

  void _applyActiveCallsSnapshot(List<Map<String, dynamic>> list) {
    final next = <String, Map<String, dynamic>>{};
    // 快照里出现但比本地已知版本更旧的房间：旧快照不能覆盖/结束本地更新的通话。
    final staleOlderRooms = <String>{};
    for (final raw in list) {
      final call = Map<String, dynamic>.from(raw);
      final id = _callIdOf(call);
      if (id <= 0) continue;
      final key = _callRoomKeyOf(call);
      if (key.isEmpty) continue;
      if (call['status'] != 'active') {
        if (!_endedCallIds.contains(id) && id >= (_roomCallVersion[key] ?? 0)) {
          _applyCallTerminal(id, roomKey: key);
        }
        continue;
      }
      if (_endedCallIds.contains(id)) continue;
      final known = _roomCallVersion[key] ?? 0;
      if (id < known) {
        staleOlderRooms.add(key);
        continue;
      }
      final existing = next[key];
      if (existing == null || _callIdOf(existing) < id) {
        next[key] = call;
        _roomCallVersion[key] = id;
      }
    }

    // 快照中消失的旧通话视为已结束，记录墓碑防止迟到 active 事件复活。
    // 例外：该房间快照只给了更旧的 id（staleOlderRooms），保留本地更新的 active。
    for (final entry in activeCalls.entries) {
      final oldId = _callIdOf(entry.value);
      final kept = next[entry.key];
      if (kept == null ||
          (staleOlderRooms.contains(entry.key) && _callIdOf(kept) < oldId)) {
        if (kept == null && staleOlderRooms.contains(entry.key)) {
          next[entry.key] = Map<String, dynamic>.from(entry.value);
          final known = _roomCallVersion[entry.key] ?? 0;
          if (oldId > known) _roomCallVersion[entry.key] = oldId;
          continue;
        }
        _rememberEndedCall(oldId);
        _closeOverlayIfMatches(oldId);
        continue;
      }
      if (_callIdOf(kept) != oldId) {
        _rememberEndedCall(oldId);
        _closeOverlayIfMatches(oldId);
      }
    }
    final cur = currentCall;
    if (cur != null) {
      final curId = _callIdOf(cur);
      final curKey = _callRoomKeyOf(cur);
      final snap = curKey.isEmpty ? null : next[curKey];
      if (snap != null && _callIdOf(snap) == curId) {
        // 仍在进行：用快照更新当前通话信息（参与者/状态），保留已获取的 token。
        currentCall = Map<String, dynamic>.from(snap);
      } else {
        // 已消失或被更新的通话取代：关闭浮层。
        _rememberEndedCall(curId);
        _closeOverlayIfMatches(curId);
      }
    }

    activeCalls
      ..clear()
      ..addAll(next);
    _callEventSeq++;
    _safeNotify();
  }

  int? _beginCallAction() {
    if (_callActionBusy) return null;
    _callActionBusy = true;
    final token = ++_callActionSeq;
    _safeNotify();
    return token;
  }

  void _endCallAction(int token) {
    if (token != _callActionSeq) return;
    if (!_callActionBusy) return;
    _callActionBusy = false;
    _safeNotify();
  }

  Future<Map<String, dynamic>?> startCall(
    Room room,
    String kind,
    List<int> inviteUserIds,
  ) async {
    final action = _beginCallAction();
    if (action == null) return null;
    final epoch = _sessionEpoch;
    final resetEpoch = _callResetEpoch;
    try {
      final created = await api.createCall(
        channelId: room.id,
        channelKind: room.kind,
        kind: kind,
        inviteUserIds: inviteUserIds,
      );
      if (_disposed ||
          epoch != _sessionEpoch ||
          resetEpoch != _callResetEpoch) {
        return null;
      }
      if (created.isEmpty) return null;
      final accepted = _upsertCall(created);
      if (!accepted) {
        _safeNotify();
        return null;
      }
      _safeNotify();
      return await _joinCallInternal(created, epoch, resetEpoch);
    } catch (e) {
      if (_disposed ||
          epoch != _sessionEpoch ||
          resetEpoch != _callResetEpoch) {
        return null;
      }
      lastError = _errText(e);
      _safeNotify();
      return null;
    } finally {
      _endCallAction(action);
    }
  }

  Future<Map<String, dynamic>?> joinCall(Map<String, dynamic> call) async {
    final action = _beginCallAction();
    if (action == null) return null;
    final epoch = _sessionEpoch;
    final resetEpoch = _callResetEpoch;
    try {
      return await _joinCallInternal(call, epoch, resetEpoch);
    } finally {
      _endCallAction(action);
    }
  }

  bool _callStateStillValid(int callId, int epoch, int resetEpoch) {
    if (_disposed || epoch != _sessionEpoch || resetEpoch != _callResetEpoch) {
      return false;
    }
    if (callId <= 0 || _endedCallIds.contains(callId)) return false;
    return true;
  }

  Future<Map<String, dynamic>?> _joinCallInternal(
    Map<String, dynamic> call,
    int epoch,
    int resetEpoch,
  ) async {
    final callId = _callIdOf(call);
    if (callId <= 0) return null;
    final originalKey = _callRoomKeyOf(call);
    if (!_callStateStillValid(callId, epoch, resetEpoch)) return null;
    if (originalKey.isNotEmpty &&
        callId < (_roomCallVersion[originalKey] ?? 0)) {
      return null;
    }
    var generation = '';
    var merged = Map<String, dynamic>.from(call);
    var statusOnly = false;
    CallJoinInfo? joinInfo;
    final client = api;
    try {
      final res = await client.callSfuJoin(callId);
      final info = CallJoinInfo.fromResponse(res);
      generation = info.generation;
      joinInfo = info;
      if (res['call'] is Map) {
        merged = Map<String, dynamic>.from(res['call'] as Map);
      }
    } on FormatException catch (e) {
      if (!_callStateStillValid(callId, epoch, resetEpoch)) return null;
      lastError = '获取通话媒体参数失败：${e.message}';
      _safeNotify();
      return null;
    } on ApiException catch (e) {
      if (!_callStateStillValid(callId, epoch, resetEpoch)) return null;
      if (e.status == 409 ||
          e.status == 404 ||
          e.code == 'CALL_ENDED' ||
          e.code == 'NOT_FOUND') {
        _applyCallTerminal(callId, roomKey: originalKey);
        lastError = e.message;
        _safeNotify();
        return null;
      }
      if (e.status == 503 && e.code == 'CALL_NOT_CONFIGURED') {
        statusOnly = true;
        generation = '';
      } else {
        lastError = e.message;
        _safeNotify();
        return null;
      }
    } catch (e) {
      if (!_callStateStillValid(callId, epoch, resetEpoch)) return null;
      lastError = _errText(e);
      _safeNotify();
      return null;
    }
    if (!_callStateStillValid(callId, epoch, resetEpoch)) {
      if (joinInfo != null) {
        unawaited(
          client
              .callSfuLeave(callId, generation: joinInfo.generation)
              .catchError((_) => <String, dynamic>{}),
        );
      }
      return null;
    }
    final mergedId = _callIdOf(merged);
    if (mergedId > 0 && mergedId != callId) return null;
    final mergedKey = _callRoomKeyOf(merged);
    final key = mergedKey.isNotEmpty ? mergedKey : originalKey;
    if (key.isNotEmpty && callId < (_roomCallVersion[key] ?? 0)) {
      if (joinInfo != null) {
        unawaited(
          client
              .callSfuLeave(callId, generation: joinInfo.generation)
              .catchError((_) => <String, dynamic>{}),
        );
      }
      return null;
    }
    final mergedStatus = merged['status']?.toString();
    if (mergedStatus != null && mergedStatus != 'active') {
      _applyCallTerminal(callId, roomKey: key);
      _safeNotify();
      return null;
    }
    merged = Map<String, dynamic>.from(merged)..['status'] = 'active';
    if (!_upsertCall(merged)) {
      _closeOverlayIfMatches(callId);
      _safeNotify();
      return null;
    }
    currentCall = merged;
    currentCallToken = generation.isEmpty ? null : generation;
    callEndError = null;
    inCallOverlay = true;
    final callKind = merged['kind']?.toString() ?? 'voice';
    if (statusOnly || joinInfo == null || generation.isEmpty) {
      callMediaService.markStatusOnly(callId);
      _safeNotify();
      return merged;
    }
    _safeNotify();
    final svc = callMediaService;
    unawaited(
      svc.start(callId, joinInfo, callKind: callKind).catchError((Object e) {
        if (_disposed || !_callStateStillValid(callId, epoch, resetEpoch))
          return;
        lastError = _errText(e);
        _safeNotify();
      }),
    );
    return merged;
  }

  Future<void> openCallMediaAgain() async {
    final call = currentCall;
    final callId = _callIdOf(call);
    if (call == null || callId <= 0) return;
    if (callMedia.isStatusOnly || callMedia.isBusy) return;
    if (currentCallToken == null || currentCallToken!.isEmpty) {
      final action = _beginCallAction();
      if (action == null) return;
      try {
        await _joinCallInternal(
          Map<String, dynamic>.from(call),
          _sessionEpoch,
          _callResetEpoch,
        );
      } finally {
        _endCallAction(action);
      }
      return;
    }
    await callMediaService.retry();
  }

  void minimizeCallOverlay() {
    if (!inCallOverlay) return;
    inCallOverlay = false;
    _safeNotify();
  }

  void restoreCallOverlay() {
    if (currentCall == null || inCallOverlay) return;
    if (_endedCallIds.contains(_callIdOf(currentCall))) return;
    inCallOverlay = true;
    _safeNotify();
  }

  /// 离开当前通话（本地立即停止采集并通知 SFU 离开，不调用 /end 结束整场通话）。
  void leaveCallLocally() {
    final call = currentCall;
    if (call == null && !inCallOverlay) return;
    inCallOverlay = false;
    currentCall = null;
    currentCallToken = null;
    callEndError = null;
    unawaited(callMediaService.stop(notifyServer: true));
    _callEventSeq++;
    _safeNotify();
  }

  /// 挂断：主叫或被服务端允许的角色（管理员 / 群主 / 管理员角色）才调用 /end；
  /// 普通成员只本地离开。结束失败时保留浮层与重试入口；403/404/409 明确提示后关闭。
  Future<void> hangUpCurrentCall() async {
    final call = currentCall;
    if (call == null) {
      if (inCallOverlay) leaveCallLocally();
      return;
    }
    final action = _beginCallAction();
    if (action == null) return;
    final callId = _callIdOf(call);
    final roomKey = _callRoomKeyOf(call);
    final shouldEnd = callId > 0 && canEndCall(call);
    unawaited(callMediaService.stop(notifyServer: true));
    final epoch = _sessionEpoch;
    final resetEpoch = _callResetEpoch;
    final client = _api;
    if (!shouldEnd) {
      leaveCallLocally();
      _endCallAction(action);
      return;
    }
    callEndError = null;
    _safeNotify();
    try {
      if (client == null) {
        callEndError = '结束通话失败：网络未就绪';
        lastError = callEndError;
        _safeNotify();
        return;
      }
      try {
        await client.endCall(callId).timeout(const Duration(seconds: 8));
        if (_disposed ||
            epoch != _sessionEpoch ||
            resetEpoch != _callResetEpoch) {
          return;
        }
        callEndError = null;
        _applyCallTerminal(callId, roomKey: roomKey);
        _safeNotify();
      } on ApiException catch (e) {
        if (_disposed ||
            epoch != _sessionEpoch ||
            resetEpoch != _callResetEpoch) {
          return;
        }
        if (e.status == 403) {
          // 无权限结束：明确提示后按本地离开处理，服务端通话对其他成员仍有效。
          lastError = '你没有权限结束该通话，已离开通话';
          leaveCallLocally();
          return;
        }
        if (e.status == 404 ||
            e.status == 409 ||
            e.code == 'NOT_FOUND' ||
            e.code == 'CALL_ENDED') {
          _applyCallTerminal(callId, roomKey: roomKey);
          lastError = e.message;
          _safeNotify();
          return;
        }
        callEndError = '结束通话失败：${e.message}';
        lastError = callEndError;
        _safeNotify();
      } catch (e) {
        if (_disposed ||
            epoch != _sessionEpoch ||
            resetEpoch != _callResetEpoch) {
          return;
        }
        callEndError = '结束通话失败：${_errText(e)}';
        lastError = callEndError;
        _safeNotify();
      }
    } finally {
      _endCallAction(action);
    }
  }

  /// 兼容旧调用入口：按角色区分离开 / 结束，不再一律调用 /end。
  Future<void> leaveCallOverlay({bool endCallForAll = false}) {
    return hangUpCurrentCall();
  }

  /// 直接从通话横幅结束指定通话（即使尚未进入媒体浮层，发起人/群主/管理员也能结束）。
  Future<bool> endActiveCall(Map<String, dynamic> call) async {
    final callId = _callIdOf(call);
    if (callId <= 0 || !canEndCall(call)) return false;
    final action = _beginCallAction();
    if (action == null) return false;
    final roomKey = _callRoomKeyOf(call);
    final epoch = _sessionEpoch;
    final resetEpoch = _callResetEpoch;
    final client = _api;
    try {
      if (client == null) {
        lastError = '结束通话失败：网络未就绪';
        _safeNotify();
        return false;
      }
      try {
        await client.endCall(callId).timeout(const Duration(seconds: 8));
        if (_disposed ||
            epoch != _sessionEpoch ||
            resetEpoch != _callResetEpoch) {
          return false;
        }
        callEndError = null;
        _applyCallTerminal(callId, roomKey: roomKey);
        _safeNotify();
        return true;
      } on ApiException catch (e) {
        if (_disposed ||
            epoch != _sessionEpoch ||
            resetEpoch != _callResetEpoch) {
          return false;
        }
        if (e.status == 404 ||
            e.status == 409 ||
            e.code == 'NOT_FOUND' ||
            e.code == 'CALL_ENDED') {
          _applyCallTerminal(callId, roomKey: roomKey);
          _safeNotify();
          return true;
        }
        lastError = e.message;
        _safeNotify();
        return false;
      } catch (e) {
        if (_disposed ||
            epoch != _sessionEpoch ||
            resetEpoch != _callResetEpoch) {
          return false;
        }
        lastError = _errText(e);
        _safeNotify();
        return false;
      }
    } finally {
      _endCallAction(action);
    }
  }

  /// 清理全部通话本地状态（含邀请去重、墓碑与房间版本）。
  void _clearCallStateLocal() {
    _callResetEpoch++;
    _callEventSeq++;
    _callActionSeq++;
    _callActionBusy = false;
    activeCalls.clear();
    currentCall = null;
    currentCallToken = null;
    callEndError = null;
    unawaited(callMediaService.stop(notifyServer: false));
    inCallOverlay = false;
    _notifiedCallInvites.clear();
    _endedCallIds.clear();
    _roomCallVersion.clear();
  }

  /// 尽力离开/结束当前及所有自己可结束的通话，然后清空通话状态。用于 logout / 会话过期 / 切换服务器 / dispose。
  Future<void> _clearCallState() async {
    final pendingEnds = <int, String?>{};
    void collect(Map<String, dynamic>? call) {
      final id = _callIdOf(call);
      if (id > 0 && canEndCall(call)) {
        pendingEnds[id] = _callRoomKeyOf(call);
      }
    }

    collect(currentCall);
    for (final call in activeCalls.values) {
      collect(call);
    }
    final client = _api;
    _clearCallStateLocal();
    _safeNotify();
    if (pendingEnds.isEmpty || client == null) return;
    for (final entry in pendingEnds.entries) {
      try {
        await client.endCall(entry.key).timeout(const Duration(seconds: 3));
      } catch (_) {
        // 退出/过期时尽力而为，失败不阻塞本地清理。
      }
    }
  }

  @visibleForTesting
  Future<void> debugHandleCallEvent(String name, Map<String, dynamic> event) =>
      _handleCallEvent(name, event);

  @visibleForTesting
  void debugSetApi(ApiClient client) {
    _api = client;
  }

  @visibleForTesting
  void debugEmitCallMedia(CallMediaState state) {
    final svc = callMediaService;
    if (svc is FakeCallMediaService) {
      svc.emit(state);
    }
  }

  @visibleForTesting
  void debugSetSession(SessionInfo? value) {
    session = value;
  }

  @visibleForTesting
  bool get debugHasNotifiedInvite => _notifiedCallInvites.isNotEmpty;

  @visibleForTesting
  Set<int> get debugEndedCallIds => Set<int>.unmodifiable(_endedCallIds);

  @visibleForTesting
  Set<int> get debugNotifiedCallInvites =>
      Set<int>.unmodifiable(_notifiedCallInvites);

  bool initialized = false;
  String? serverUrl;
  SiteInfo site = const SiteInfo();
  SessionInfo? session;
  ApiClient? _api;

  ApiClient get api => _api ??= ApiClient(
    baseUrl: serverUrl ?? 'http://127.0.0.1',
    token: session?.token,
  );

  bool authBusy = false;
  String? authError;
  int retryAfterSeconds = 0;
  String? serverUrlError;
  Map<String, dynamic>? inviteInfo;
  String? inviteError;

  List<Room> rooms = [];
  List<UserInfo> users = [];
  Room? activeRoom;

  Map<String, List<Message>> messagesByRoom = <String, List<Message>>{};

  List<Message> get activeMessages => activeRoom == null
      ? const []
      : (messagesByRoom[activeRoom!.roomKey] ?? const []);

  // Web-v3 room members / context / highlight state.
  final Map<String, List<UserInfo>> roomMembers = <String, List<UserInfo>>{};
  bool membersLoading = false;
  int? highlightMessageId;
  int highlightNonce = 0;
  bool contextMode = false;

  // Group announcement history keyed by channel id (newest first).
  final Map<int, List<ChannelAnnouncement>> announcementsByRoom =
      <int, List<ChannelAnnouncement>>{};
  final Set<int> announcementsLoading = <int>{};
  final Map<int, String> announcementsError = <int, String>{};

  List<UserInfo> get activeMembers => activeRoom == null
      ? const <UserInfo>[]
      : (roomMembers[activeRoom!.roomKey] ?? const <UserInfo>[]);

  bool get activeCanManage => activeRoom?.canManage ?? false;

  bool get activeCanModerate {
    final room = activeRoom;
    if (room == null) return false;
    if (room.canManage || room.canModerate) return true;
    if (session?.isAdmin ?? false) return true;
    return room.myRole == 'owner' || room.myRole == 'admin';
  }

  bool loadingRooms = false;
  bool loadingMessages = false;
  bool loadingOlder = false;
  bool hasMoreOlder = true;

  bool uploading = false;
  String? lastError;

  /// 当前会话的待发送附件托盘（只属于 activeRoom；切换会话/登出时清空）。
  PendingAttachmentsState pendingAttachments = PendingAttachmentsState.idle;

  /// 本地已知被撤回的消息 id（用于取消引用目标与标记回复引用为“已撤回”）。
  final Set<int> recalledMessageIds = <int>{};
  static const String recalledReplyNotice = '原消息已被撤回，已取消引用';

  bool isMessageRecalled(int messageId) =>
      messageId > 0 && recalledMessageIds.contains(messageId);

  String wsStatus = 'disconnected';

  int get totalUnread => rooms.fold<int>(0, (sum, r) => sum + r.unreadCount);

  ThemeMode themeMode = ThemeMode.system;
  bool notifyEnabled = true;
  bool notifySound = true;
  bool minimizeOnClose = true;
  bool minimizeOnStart = false;
  bool qqPopupEnabled = true;
  bool autoStart = false;
  Set<String> mutedRoomKeys = <String>{};

  int? pendingOpenRoomId;
  String? pendingOpenRoomKind;

  bool appMutedFromTray = false;
  bool isWindowActive = true;
  int _overlayRouteCount = 0;
  bool get overlayPageOpen => _overlayRouteCount > 0;
  bool get isRoomViewVisible => isWindowActive && _overlayRouteCount == 0;
  String deviceId = '';

  SyncCursorState cursorState = SyncCursorState();
  String? _etag;
  bool _cursorInitialized = false;
  bool _cursorMetaLoaded = false;
  bool _disposed = false;

  Timer? _retryTimer;
  Timer? _markReadTimer;
  Timer? _roomsChangedTimer;
  Timer? _wsReconnectTimer;
  Timer? _profileChangedTimer;

  final Map<int, int> _pendingReads = <int, int>{};
  final Set<String> _loadingMessageKeys = <String>{};
  final Set<String> _historyLoadedKeys = <String>{};
  final Set<int> _notifiedMessageIds = <int>{};
  final Set<int> _handledRealtimeMessageIds = <int>{};
  final Map<int, int> _lastReadByChannel = <int, int>{};

  Future<void>? _catchUpFuture;
  bool _catchUpDirty = false;
  bool _inboxCallbacksBound = false;

  @override
  void dispose() {
    // The tray "quit" action may dispose the controller before the widget tree
    // tears down (and BilinChatAppState.dispose disposes it again); keep this
    // idempotent so ChangeNotifier.dispose is never called twice.
    if (_disposed) return;
    _disposed = true;
    unawaited(callMediaService.stop(notifyServer: false));
    _retryTimer?.cancel();
    _markReadTimer?.cancel();
    _roomsChangedTimer?.cancel();
    _wsReconnectTimer?.cancel();
    _profileChangedTimer?.cancel();
    _sessionEpoch++;
    unawaited(inbox.close());
    // 先尽力结束/离开当前通话，再关闭 HTTP 客户端。
    unawaited(_clearCallState().whenComplete(() => _api?.client.close()));
    super.dispose();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void _notifyTrayUnread() {
    try {
      unawaited(
        PlatformBridge.instance
            .updateTrayUnread(totalUnread, site.siteName)
            .catchError((Object _) {}),
      );
    } catch (_) {}
  }

  String _errText(Object e) => e is ApiException ? e.message : e.toString();

  /// Shared error boundary for new API actions: records [lastError], expires
  /// the session on 401 and rethrows so the UI can show a snackbar.
  Future<T> _apiGuard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on ApiException catch (e) {
      if (e.status == 401) {
        await _expireSession();
      }
      lastError = e.message;
      _safeNotify();
      rethrow;
    } catch (e) {
      lastError = _errText(e);
      _safeNotify();
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Initialization & server configuration
  // ---------------------------------------------------------------------------

  int get _cacheUserId => session?.userId ?? 0;

  /// Currently signed-in account id (0 when signed out).
  int get currentUserId => _cacheUserId;

  /// Keeps the persistent auto media cache scoped to the active account and
  /// sends the bearer token only to the configured server origin.
  void _syncAutoMediaCacheScope() {
    final url = serverUrl;
    final s = session;
    if (url == null || url.trim().isEmpty || s == null || s.userId <= 0) {
      AutoMediaCache.instance.resetScope();
      return;
    }
    final headers = s.token.isNotEmpty
        ? <String, String>{'Authorization': 'Bearer ${s.token}'}
        : const <String, String>{};
    AutoMediaCache.instance.configure(
      serverUrl: url,
      userId: s.userId,
      headers: headers,
    );
  }

  Future<SessionInfo?> _restoreCachedSession(String url, String token) async {
    final cached = await cacheStore.getCachedSession(url);
    if (cached == null) return null;
    try {
      final restored = SessionInfo.fromJson(cached, token);
      if (restored.userId <= 0) return null;
      return restored;
    } catch (_) {
      return null;
    }
  }

  Future<void> _cacheSessionInfo(String url, SessionInfo value) async {
    try {
      await cacheStore.setCachedSession(url, value.toJson());
    } catch (_) {}
  }

  Future<void> _afterSessionReady() async {
    try {
      await _loadSyncMeta();
      await bootstrap(silent: true, timeout: const Duration(seconds: 6));
    } catch (_) {}
    if (session != null) {
      _connectInbox();
      unawaited(catchUpSync());
    }
  }

  Future<void> init() async {
    if (initialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      serverUrl = prefs.getString(CacheStore.serverUrlKey);
      if (serverUrl != null && serverUrl!.isNotEmpty) {
        try {
          serverUrl = normalizeServerUrl(serverUrl!);
        } catch (_) {
          serverUrl = null;
        }
      }

      final themeName = prefs.getString(CacheStore.themeModeKey) ?? 'system';
      themeMode = switch (themeName) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
      notifyEnabled = prefs.getBool(CacheStore.notifyEnabledKey) ?? true;
      notifySound = prefs.getBool(CacheStore.notifySoundKey) ?? true;
      qqPopupEnabled = prefs.getBool(CacheStore.qqPopupKey) ?? true;
      minimizeOnClose = prefs.getBool(CacheStore.minimizeOnCloseKey) ?? true;
      minimizeOnStart = prefs.getBool(CacheStore.minimizeOnStartKey) ?? false;
      mutedRoomKeys =
          (prefs.getStringList(CacheStore.mutedRoomsKey) ?? const <String>[])
              .toSet();

      var did = prefs.getString(CacheStore.deviceIdKey);
      if (did == null || did.isEmpty) {
        did = const Uuid().v4();
        await prefs.setString(CacheStore.deviceIdKey, did);
      }
      deviceId = did;

      try {
        autoStart = await PlatformBridge.instance.getAutoStart();
      } catch (_) {}

      _bindInboxCallbacks();

      final url = serverUrl;
      if (url != null && url.isNotEmpty) {
        final client = _api = ApiClient(baseUrl: url);
        String? token;
        try {
          token = await cacheStore.readToken();
        } catch (_) {}
        final hasToken = token != null && token.isNotEmpty;

        // fetchSite and /api/auth/session are independent: run them in
        // parallel with short timeouts so a slow network cannot stall startup.
        const startupTimeout = Duration(seconds: 6);
        final siteFuture = client.fetchSite().timeout(startupTimeout);
        Future<dynamic>? sessionFuture;
        if (hasToken) {
          client.token = token;
          sessionFuture = client
              .get('/api/auth/session')
              .timeout(startupTimeout);
        }

        try {
          site = await siteFuture;
        } catch (_) {}

        if (sessionFuture != null) {
          try {
            final body = await sessionFuture;
            if (body is Map) {
              final parsed = SessionInfo.fromJson(
                Map<String, dynamic>.from(body),
                token,
              );
              if (parsed.userId > 0) session = parsed;
            }
          } on ApiException catch (e) {
            if (e.status == 401) {
              // Only an explicit auth rejection clears stored credentials.
              try {
                final cached = await cacheStore.getCachedSession(url);
                final rawId = cached?['userId'];
                final cachedId = rawId is num
                    ? rawId.toInt()
                    : int.tryParse('$rawId') ?? 0;
                if (cachedId > 0) {
                  await LocalFilesCache.clearAutoFor(url, cachedId);
                  await LocalFilesCache.clearTransientFor(url, cachedId);
                }
              } catch (_) {}
              await cacheStore.clearToken();
              await cacheStore.clearCachedSession(url);
              client.token = null;
              session = null;
            }
          } catch (_) {
            // Offline / timeout / bad response: keep stored credentials.
          }
          if (session == null && client.token != null) {
            session = await _restoreCachedSession(url, token!);
          }
        }

        if (session != null) {
          await _cacheSessionInfo(url, session!);
          await _afterSessionReady();
        }
      }
    } catch (_) {
      // Startup must always complete so the splash screen never hangs.
    } finally {
      _syncAutoMediaCacheScope();
      initialized = true;
      _safeNotify();
    }
  }

  Future<bool> saveServerUrl(String input) async {
    String normalized;
    try {
      normalized = normalizeServerUrl(input);
    } on FormatException catch (e) {
      serverUrlError = e.message;
      _safeNotify();
      return false;
    }

    try {
      final temp = ApiClient(baseUrl: normalized);
      final fetched = await temp.fetchSite().timeout(
        const Duration(seconds: 12),
      );
      temp.client.close();
      await cacheStore.setServerUrl(normalized);
      serverUrl = normalized;
      site = fetched;
      serverUrlError = null;
      _etag = null;
      _cursorInitialized = false;
      _cursorMetaLoaded = false;
      cursorState = SyncCursorState();
      _api = ApiClient(baseUrl: normalized, token: session?.token);
      _syncAutoMediaCacheScope();
      _safeNotify();
      return true;
    } catch (e) {
      serverUrlError = _errText(e);
      _safeNotify();
      return false;
    }
  }

  Future<bool> switchServer(String input) async {
    String normalized;
    try {
      normalized = normalizeServerUrl(input);
    } on FormatException catch (e) {
      serverUrlError = e.message;
      _safeNotify();
      return false;
    }

    SiteInfo newSite;
    try {
      final temp = ApiClient(baseUrl: normalized);
      newSite = await temp.fetchSite().timeout(const Duration(seconds: 12));
      temp.client.close();
    } catch (e) {
      serverUrlError = _errText(e);
      _safeNotify();
      return false;
    }

    final oldUrl = serverUrl;
    final oldApi = _api;
    final oldUserId = session?.userId ?? 0;
    _sessionEpoch++;
    await _clearCallState();
    await inbox.close();
    _wsReconnectTimer?.cancel();
    _markReadTimer?.cancel();
    _pendingReads.clear();
    if (oldUrl != null && oldApi != null) {
      try {
        await oldApi
            .post('/api/auth/logout')
            .timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
    await cacheStore.clearToken();
    if (oldUrl != null) {
      await cacheStore.clearForServer(oldUrl);
      if (oldUserId > 0) {
        await LocalFilesCache.clearAutoFor(oldUrl, oldUserId);
        await LocalFilesCache.clearTransientFor(oldUrl, oldUserId);
      }
    }
    await cacheStore.clearForServer(normalized);
    oldApi?.client.close();

    _resetSessionMemory();
    serverUrl = normalized;
    site = newSite;
    serverUrlError = null;
    authError = null;
    await cacheStore.setServerUrl(normalized);
    _api = ApiClient(baseUrl: normalized);
    _bindInboxCallbacks();
    _safeNotify();
    return true;
  }

  void _resetSessionMemory() {
    _sessionEpoch++;
    _clearCallStateLocal();
    session = null;
    rooms = <Room>[];
    users = <UserInfo>[];
    activeRoom = null;
    messagesByRoom = <String, List<Message>>{};
    roomMembers.clear();
    announcementsByRoom.clear();
    announcementsLoading.clear();
    announcementsError.clear();
    membersLoading = false;
    highlightMessageId = null;
    highlightNonce = 0;
    contextMode = false;
    pendingAttachments = PendingAttachmentsState.idle;
    recalledMessageIds.clear();
    _profileChangedTimer?.cancel();
    _profileChangedTimer = null;
    _pendingReads.clear();
    _loadingMessageKeys.clear();
    _historyLoadedKeys.clear();
    _lastReadByChannel.clear();
    _notifiedMessageIds.clear();
    _handledRealtimeMessageIds.clear();
    cursorState = SyncCursorState();
    _etag = null;
    _cursorInitialized = false;
    _cursorMetaLoaded = false;
    pendingOpenRoomId = null;
    pendingOpenRoomKind = null;
    wsStatus = 'disconnected';
    _syncAutoMediaCacheScope();
  }

  Future<void> _loadSyncMeta() async {
    final url = serverUrl;
    if (url == null) return;
    final userId = _cacheUserId;
    final savedCursor = await cacheStore.getSyncCursor(url, userId: userId);
    if (savedCursor != null) {
      cursorState.cursor = savedCursor;
      _cursorInitialized = true;
    } else {
      _cursorInitialized = false;
    }
    cursorState.lastSyncTime = await cacheStore.getLastSyncTime(
      url,
      userId: userId,
    );
    _etag = await cacheStore.getBootstrapEtag(url, userId: userId);
    _cursorMetaLoaded = true;
  }

  void _startRetryCountdown(int seconds) {
    _retryTimer?.cancel();
    retryAfterSeconds = seconds > 0 ? seconds : 60;
    _retryTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      retryAfterSeconds = retryAfterSeconds > 0 ? retryAfterSeconds - 1 : 0;
      if (retryAfterSeconds <= 0) timer.cancel();
      _safeNotify();
    });
  }

  // ---------------------------------------------------------------------------
  // Authentication
  // ---------------------------------------------------------------------------

  Future<bool> login(
    String username,
    String password, {
    bool rememberMe = true,
  }) async {
    if (serverUrl == null || serverUrl!.isEmpty) {
      authError = '请先设置服务器地址';
      _safeNotify();
      return false;
    }
    _api ??= ApiClient(baseUrl: serverUrl!);
    authBusy = true;
    authError = null;
    retryAfterSeconds = 0;
    _retryTimer?.cancel();
    _safeNotify();

    try {
      final body = await api.post('/api/auth/login', <String, dynamic>{
        'username': username.trim(),
        'password': password,
      });
      final map = body is Map
          ? Map<String, dynamic>.from(body)
          : <String, dynamic>{};
      final rawToken = map['token']?.toString() ?? '';
      final s = SessionInfo.fromJson(
        map,
        rawToken.isNotEmpty ? rawToken : null,
      );
      final token = s.token.isNotEmpty ? s.token : rawToken;
      if (token.isEmpty) {
        throw const ApiException(status: 500, message: '登录响应缺少会话令牌');
      }
      final nextSession = s.token.isNotEmpty
          ? s
          : SessionInfo(
              token: token,
              userId: s.userId,
              username: s.username,
              displayName: s.displayName,
              avatarUrl: s.avatarUrl,
              isAdmin: s.isAdmin,
            );
      final server = serverUrl!;
      final previousUserId = session?.userId ?? 0;
      if (rememberMe) {
        await cacheStore.writeToken(token);
      } else {
        // Do not stay signed in across restarts: keep the token in memory only.
        await cacheStore.clearToken();
      }
      // Local history survives restoring the same remembered account, so only
      // drop cached user-state on an account switch, or when the user opted
      // out of staying signed in (no persistent chat cache in that case).
      final accountSwitched =
          previousUserId != 0 && previousUserId != nextSession.userId;
      if (accountSwitched) {
        await cacheStore.clearForServer(server);
      } else if (!rememberMe) {
        await cacheStore.clearForServer(server, userId: nextSession.userId);
      }
      api.token = token;
      _resetSessionMemory();
      session = nextSession;
      _syncAutoMediaCacheScope();
      authError = null;
      if (rememberMe) {
        await _cacheSessionInfo(server, nextSession);
      } else {
        await cacheStore.clearCachedSession(server);
      }

      try {
        await _loadSyncMeta();
        await bootstrap();
      } catch (_) {}
      if (session != null) {
        _connectInbox();
        unawaited(catchUpSync());
      }
      return session != null;
    } catch (e) {
      authError = _errText(e);
      if (e is ApiException && e.status == 429) {
        _startRetryCountdown(e.retryAfterSeconds);
      }
      return false;
    } finally {
      authBusy = false;
      _safeNotify();
    }
  }

  Future<bool> registerPublic(
    String username,
    String password,
    String displayName,
  ) async {
    authBusy = true;
    authError = null;
    _safeNotify();
    var ok = false;
    try {
      await api.post('/api/auth/register', <String, dynamic>{
        'username': username.trim(),
        'password': password,
        'displayName': displayName.trim().isEmpty
            ? username.trim()
            : displayName.trim(),
      });
      ok = true;
    } catch (e) {
      authError = _errText(e);
      if (e is ApiException && e.status == 429) {
        _startRetryCountdown(e.retryAfterSeconds);
      }
    } finally {
      authBusy = false;
      _safeNotify();
    }
    if (!ok) return false;
    return login(username, password);
  }

  Future<bool> checkInvite(String tokenOrUrl) async {
    final token = extractInviteToken(tokenOrUrl);
    if (token.isEmpty) {
      inviteError = '无效的邀请 token 或链接';
      inviteInfo = null;
      _safeNotify();
      return false;
    }
    try {
      final body = await api.get(
        '/api/register-links/${Uri.encodeComponent(token)}',
      );
      final map = body is Map
          ? Map<String, dynamic>.from(body)
          : <String, dynamic>{};
      inviteInfo = <String, dynamic>{...map, 'token': token};
      inviteError = null;
      _safeNotify();
      return true;
    } catch (e) {
      inviteInfo = null;
      inviteError = _errText(e);
      _safeNotify();
      return false;
    }
  }

  Future<bool> registerInvite(
    String tokenOrUrl,
    String username,
    String password,
    String displayName,
  ) async {
    final token = extractInviteToken(tokenOrUrl);
    if (token.isEmpty) {
      authError = '无效的邀请 token 或链接';
      _safeNotify();
      return false;
    }
    authBusy = true;
    authError = null;
    _safeNotify();
    var ok = false;
    try {
      await api.post(
        '/api/register-links/${Uri.encodeComponent(token)}/register',
        <String, dynamic>{
          'username': username.trim(),
          'password': password,
          'displayName': displayName.trim().isEmpty
              ? username.trim()
              : displayName.trim(),
        },
      );
      ok = true;
    } catch (e) {
      authError = _errText(e);
      if (e is ApiException && e.status == 429) {
        _startRetryCountdown(e.retryAfterSeconds);
      }
    } finally {
      authBusy = false;
      _safeNotify();
    }
    if (!ok) return false;
    return login(username, password);
  }

  Future<void> _stopAndroidBackgroundService() async {
    try {
      await PlatformBridge.instance.stopBackgroundService();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('bilinchat.bgtaskEnabled', false);
    } catch (_) {}
  }

  Future<void> logout() async {
    final url = serverUrl;
    final userId = session?.userId ?? 0;
    _wsReconnectTimer?.cancel();
    _sessionEpoch++;
    await _clearCallState();
    unawaited(_stopAndroidBackgroundService());
    await inbox.close();
    if (_api != null) {
      try {
        await _api!
            .post('/api/auth/logout')
            .timeout(const Duration(seconds: 5));
      } catch (_) {}
      _api!.token = null;
    }
    await cacheStore.clearToken();
    if (url != null) {
      // Clear this user's cached state (messages, sync cursor, bootstrap
      // snapshot, cached session) so nothing leaks across accounts.
      if (userId > 0) {
        await cacheStore.clearUserCache(url, userId);
      } else {
        await cacheStore.clearForServer(url);
      }
      if (userId > 0) {
        await LocalFilesCache.clearAutoFor(url, userId);
        await LocalFilesCache.clearTransientFor(url, userId);
      }
    }
    _markReadTimer?.cancel();
    _pendingReads.clear();
    _resetSessionMemory();
    authError = null;
    _safeNotify();
  }

  Future<void> _expireSession() async {
    final url = serverUrl;
    final userId = session?.userId ?? 0;
    _wsReconnectTimer?.cancel();
    _sessionEpoch++;
    await _clearCallState();
    unawaited(_stopAndroidBackgroundService());
    await inbox.close();
    await cacheStore.clearToken();
    if (url != null) {
      if (userId > 0) {
        await cacheStore.clearUserCache(url, userId);
      } else {
        await cacheStore.clearForServer(url);
      }
      if (userId > 0) {
        await LocalFilesCache.clearAutoFor(url, userId);
        await LocalFilesCache.clearTransientFor(url, userId);
      }
    }
    _api?.token = null;
    _markReadTimer?.cancel();
    _pendingReads.clear();
    _resetSessionMemory();
    _safeNotify();
  }

  void clearAuthError() {
    authError = null;
    _safeNotify();
  }

  void clearLastError() {
    lastError = null;
    _safeNotify();
  }

  void clearPendingOpenRoom() {
    pendingOpenRoomId = null;
    pendingOpenRoomKind = null;
    _safeNotify();
  }

  void consumePendingOpenRoom() => clearPendingOpenRoom();

  Future<void> consumeNotificationTarget(int roomId, String kind) async {
    for (final r in rooms) {
      if (r.id == roomId && (kind.isEmpty || r.kind == kind)) {
        clearPendingOpenRoom();
        selectRoom(r);
        return;
      }
    }
    pendingOpenRoomId = roomId;
    pendingOpenRoomKind = kind;
    _safeNotify();
    await bootstrap(silent: true);
    final targetId = pendingOpenRoomId;
    final targetKind = pendingOpenRoomKind;
    if (targetId == null) return;
    for (final r in rooms) {
      if (r.id == targetId &&
          (targetKind == null || targetKind.isEmpty || r.kind == targetKind)) {
        pendingOpenRoomId = null;
        pendingOpenRoomKind = null;
        selectRoom(r);
        return;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Bootstrap & rooms & messages
  // ---------------------------------------------------------------------------

  static List<Map<String, dynamic>> _listOfMaps(dynamic v) {
    if (v is! List) return <Map<String, dynamic>>[];
    return v.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
  }

  void _sortRooms() {
    rooms.sort((a, b) {
      final pa = a.mySettings.isPinned;
      final pb = b.mySettings.isPinned;
      if (pa != pb) return pa ? -1 : 1;
      final ta = a.lastMessageAt;
      final tb = b.lastMessageAt;
      final ha = ta != null && ta.isNotEmpty;
      final hb = tb != null && tb.isNotEmpty;
      if (ha != hb) return ha ? -1 : 1;
      if (ha && hb) {
        final cmp = tb.compareTo(ta);
        if (cmp != 0) return cmp;
      }
      return b.id.compareTo(a.id);
    });
  }

  bool _isAfter(String? a, String? b) {
    if (a == null || a.isEmpty) return false;
    if (b == null || b.isEmpty) return true;
    final da = DateTime.tryParse(a);
    final db = DateTime.tryParse(b);
    if (da != null && db != null) return da.isAfter(db);
    return a.compareTo(b) > 0;
  }

  Future<void> bootstrap({
    bool silent = false,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final url = serverUrl;
    if (url == null || url.isEmpty) return;
    final epoch = _sessionEpoch;
    if (!_cursorMetaLoaded) await _loadSyncMeta();
    if (epoch != _sessionEpoch) return;
    if (session != null && (api.token == null || api.token!.isEmpty)) {
      api.token = session!.token;
    }
    final userId = _cacheUserId;

    loadingRooms = true;
    if (!silent) _safeNotify();
    try {
      final body = await api.bootstrapWithCache(etag: _etag, timeout: timeout);
      // Drop stale responses that raced a logout / account switch.
      if (epoch != _sessionEpoch || serverUrl != url) return;
      final newEtag = body['etag']?.toString();
      if (newEtag != null && newEtag.isNotEmpty) {
        _etag = newEtag;
        await cacheStore.setBootstrapEtag(url, _etag, userId: userId);
        if (epoch != _sessionEpoch) return;
      }

      if (body['notModified'] == true) {
        if (rooms.isEmpty) {
          final cachedRaw = await cacheStore.getBootstrapJson(
            url,
            userId: userId,
          );
          if (epoch != _sessionEpoch) return;
          if (cachedRaw != null) {
            try {
              final decoded = jsonDecode(cachedRaw);
              if (decoded is Map) {
                _applyBootstrapPayload(Map<String, dynamic>.from(decoded));
              }
            } catch (_) {}
          }
        }
      } else {
        final clean = Map<String, dynamic>.from(body)..remove('etag');
        _applyBootstrapPayload(clean);
        await cacheStore.setBootstrapJson(
          url,
          jsonEncode(clean),
          userId: userId,
        );
        if (epoch != _sessionEpoch) return;
      }
      _notifyTrayUnread();
      unawaited(_syncNativeNotificationPrefs());
      unawaited(refreshActiveCalls());
    } on ApiException catch (e) {
      if (e.status == 401 && session != null && epoch == _sessionEpoch) {
        await _expireSession();
        return;
      }
      if (!silent) lastError = e.message;
    } catch (e) {
      if (!silent) lastError = _errText(e);
    } finally {
      if (epoch == _sessionEpoch) loadingRooms = false;
      _safeNotify();
    }
  }

  void _applyBootstrapPayload(Map<String, dynamic> data) {
    final usersList = _listOfMaps(data['users']);
    if (usersList.isNotEmpty || data.containsKey('users')) {
      users = usersList.map(UserInfo.fromJson).toList();
    }

    final merged = <String, Room>{};
    for (final raw in _listOfMaps(data['channels'])) {
      final r = Room.fromJson(raw);
      merged[r.roomKey] = r;
    }
    for (final raw in _listOfMaps(data['dms'])) {
      final r = Room.fromJson(raw);
      merged[r.roomKey] = r;
    }

    final existingByKey = <String, Room>{for (final r in rooms) r.roomKey: r};
    final nextRooms = <Room>[];
    for (final parsed in merged.values) {
      final old = existingByKey[parsed.roomKey];
      var lastMessage = parsed.lastMessage;
      var lastMessageAt = parsed.lastMessageAt;
      if (old != null && _isAfter(old.lastMessageAt, lastMessageAt)) {
        lastMessageAt = old.lastMessageAt;
        lastMessage = old.lastMessage;
      }
      var unread = parsed.unreadCount;
      var mentionCount = parsed.mentionCount;
      var previewTag = parsed.previewTag;
      final viewingActive =
          activeRoom?.roomKey == parsed.roomKey &&
          isRoomViewVisible &&
          !isRoomMuted(parsed);
      if (viewingActive) {
        unread = 0;
        mentionCount = 0;
        previewTag = '';
      }
      nextRooms.add(
        parsed.copyWith(
          lastMessageAt: lastMessageAt,
          lastMessage: lastMessage,
          clearLastMessage: lastMessage == null,
          unreadCount: unread,
          mentionCount: mentionCount,
          previewTag: previewTag,
        ),
      );
    }

    rooms = nextRooms;
    _sortRooms();

    if (!_cursorInitialized) {
      final latest = data['latestMessageId'];
      final latestId = latest is num
          ? latest.toInt()
          : int.tryParse('$latest') ?? 0;
      cursorState.cursor = latestId;
      _cursorInitialized = true;
      if (serverUrl != null) {
        unawaited(
          cacheStore.setSyncCursor(serverUrl!, latestId, userId: _cacheUserId),
        );
      }
    }

    final active = activeRoom;
    if (active != null) {
      for (final r in rooms) {
        if (r.roomKey == active.roomKey) {
          activeRoom = r;
          break;
        }
      }
    }
  }

  bool isRoomMuted(Room room) =>
      mutedRoomKeys.contains(room.roomKey) || room.isMutedByPrefs;

  void toggleMute(Room room) {
    final next = <String>{...mutedRoomKeys};
    final wasMuted = next.contains(room.roomKey);
    final muting = !wasMuted;
    if (muting) {
      next.add(room.roomKey);
    } else {
      next.remove(room.roomKey);
    }
    mutedRoomKeys = next;
    unawaited(cacheStore.setMutedRooms(next.toList()));
    // Keep per-room settings in sync with the legacy mute toggle.
    for (var i = 0; i < rooms.length; i++) {
      final r = rooms[i];
      if (r.roomKey == room.roomKey) {
        if (muting && r.mySettings.notifyMode != 'mute') {
          rooms[i] = r.copyWith(
            mySettings: r.mySettings.copyWith(notifyMode: 'mute'),
          );
        } else if (!muting && r.mySettings.notifyMode == 'mute') {
          rooms[i] = r.copyWith(
            mySettings: r.mySettings.copyWith(notifyMode: 'all'),
          );
        }
        break;
      }
    }
    final active = activeRoom;
    if (active != null && active.roomKey == room.roomKey) {
      if (muting && active.mySettings.notifyMode != 'mute') {
        activeRoom = active.copyWith(
          mySettings: active.mySettings.copyWith(notifyMode: 'mute'),
        );
      } else if (!muting && active.mySettings.notifyMode == 'mute') {
        activeRoom = active.copyWith(
          mySettings: active.mySettings.copyWith(notifyMode: 'all'),
        );
      }
    }
    unawaited(_syncNativeNotificationPrefs());
    _safeNotify();
  }

  /// Applies [settings] to the matching room in [rooms], [activeRoom], and keeps
  /// [mutedRoomKeys] in sync. Matches by [roomKey] when given, otherwise by the
  /// channel id (channels table ids are globally unique across kinds).
  void _applyRoomSettings(
    int channelId,
    RoomSettings settings, {
    String? roomKey,
  }) {
    String? resolvedKey = roomKey;
    var matchedRooms = false;
    for (var i = 0; i < rooms.length; i++) {
      final r = rooms[i];
      final matches = resolvedKey != null
          ? r.roomKey == resolvedKey
          : r.id == channelId;
      if (matches) {
        rooms[i] = r.copyWith(mySettings: settings);
        resolvedKey ??= r.roomKey;
        matchedRooms = true;
      }
    }
    final active = activeRoom;
    if (active != null) {
      final matches = resolvedKey != null
          ? active.roomKey == resolvedKey
          : active.id == channelId;
      if (matches) {
        activeRoom = active.copyWith(mySettings: settings);
        resolvedKey ??= active.roomKey;
      }
    }
    if (matchedRooms) _sortRooms();
    if (resolvedKey != null) {
      final next = <String>{...mutedRoomKeys};
      if (settings.notifyMode == 'mute') {
        next.add(resolvedKey);
      } else {
        next.remove(resolvedKey);
      }
      if (next.length != mutedRoomKeys.length ||
          !next.containsAll(mutedRoomKeys)) {
        mutedRoomKeys = next;
        unawaited(cacheStore.setMutedRooms(next.toList()));
      }
    }
    unawaited(_syncNativeNotificationPrefs());
  }

  void selectRoom(Room room) {
    Room target = room;
    for (final r in rooms) {
      if (r.roomKey == room.roomKey) {
        target = r;
        break;
      }
    }
    final switching = activeRoom?.roomKey != target.roomKey;
    activeRoom = target;
    if (switching) {
      contextMode = false;
      highlightMessageId = null;
      // 待发送附件托盘属于原会话：切换时清空，绝不跨会话发送。
      if (!pendingAttachments.isEmpty) {
        pendingAttachments = PendingAttachmentsState.idle;
      }
    }
    hasMoreOlder = true;
    loadingOlder = false;

    if (!isRoomMuted(target) && isRoomViewVisible) {
      _zeroUnread(target.roomKey);
      _queueReadForRoom(target);
      scheduleMarkRead();
    }

    final key = target.roomKey;
    if (!_historyLoadedKeys.contains(key) ||
        (messagesByRoom[key] == null || messagesByRoom[key]!.isEmpty)) {
      unawaited(_loadRoomMessages(target));
    }
    if (target.kind != 'dm' && target.isMember) {
      final cached = roomMembers[key];
      if (cached == null || cached.isEmpty) {
        unawaited(fetchMembers(target).catchError((Object _) {}));
      }
    }
    _safeNotify();
  }

  void closeActiveRoom() {
    activeRoom = null;
    loadingMessages = false;
    hasMoreOlder = true;
    contextMode = false;
    highlightMessageId = null;
    pendingAttachments = PendingAttachmentsState.idle;
    _safeNotify();
  }

  void _zeroUnread(String roomKey) {
    var changed = false;
    for (var i = 0; i < rooms.length; i++) {
      final r = rooms[i];
      if (r.roomKey == roomKey &&
          (r.unreadCount != 0 ||
              r.mentionCount != 0 ||
              r.previewTag.isNotEmpty)) {
        rooms[i] = r.copyWith(unreadCount: 0, mentionCount: 0, previewTag: '');
        changed = true;
      }
    }
    final active = activeRoom;
    if (active?.roomKey == roomKey &&
        (active!.unreadCount != 0 ||
            active.mentionCount != 0 ||
            active.previewTag.isNotEmpty)) {
      activeRoom = active.copyWith(
        unreadCount: 0,
        mentionCount: 0,
        previewTag: '',
      );
      changed = true;
    }
    if (changed) _notifyTrayUnread();
  }

  void _queueReadForRoom(Room room) {
    if (!room.isMember) return;
    final list = messagesByRoom[room.roomKey] ?? const <Message>[];
    var maxId = 0;
    for (final m in list) {
      if (m.id > maxId) maxId = m.id;
    }
    final lmId = room.lastMessage?.id ?? 0;
    if (lmId > maxId) maxId = lmId;
    if (maxId <= 0) return;
    final prev = _pendingReads[room.id] ?? 0;
    if (maxId > prev) _pendingReads[room.id] = maxId;
  }

  Future<void> _loadRoomMessages(Room room) async {
    final key = room.roomKey;
    if (_loadingMessageKeys.contains(key)) return;
    if (room.kind != 'dm' && !room.isMember) return;
    final epoch = _sessionEpoch;
    final userId = _cacheUserId;
    _loadingMessageKeys.add(key);
    if (activeRoom?.roomKey == key) {
      loadingMessages = true;
      _safeNotify();
    }
    try {
      final cached = await cacheStore.loadMessages(
        serverUrl ?? '',
        key,
        userId: userId,
      );
      if (epoch != _sessionEpoch) return;
      if (cached.isNotEmpty) {
        // A jump-to-message context load owns the list while contextMode is on.
        if (contextMode &&
            highlightMessageId != null &&
            activeRoom?.roomKey == key) {
          unawaited(catchUpSync());
          return;
        }
        // Local-first: render persisted history right away and let incremental
        // sync fill in anything newer. No blocking GET /api/messages here, so
        // cached conversations also open when offline.
        final merged = mergeMessages(
          messagesByRoom[key] ?? const <Message>[],
          cached,
        );
        messagesByRoom[key] = merged;
        _historyLoadedKeys.add(key);
        if (activeRoom?.roomKey == key) {
          hasMoreOlder = cached.length >= 50;
          loadingMessages = false;
        }
        if (merged.isNotEmpty) {
          final latest = latestMessageOf(merged);
          if (latest != null) {
            _updateRoomLastMessage(key, latest, sort: false);
          }
        }
        if (activeRoom?.roomKey == key &&
            isRoomViewVisible &&
            !isRoomMuted(room)) {
          _queueReadForRoom(room);
          scheduleMarkRead();
        }
        _safeNotify();
        unawaited(catchUpSync());
        return;
      }

      final body = await api.get(
        '/api/messages',
        query: <String, String>{
          'kind': room.kind,
          'roomId': '${room.id}',
          'limit': '50',
        },
      );
      if (epoch != _sessionEpoch) return;
      final rawList = body is Map ? body['messages'] : null;
      final incoming = _listOfMaps(rawList)
          .map((m) => Message.fromJson(m, roomId: room.id))
          .toList();
      final cutoff = _parseRetentionCutoff(
        body is Map ? body['retentionCutoff'] : null,
      );
      if (cutoff != null) {
        await _pruneLocalMessagesBefore(cutoff);
        if (epoch != _sessionEpoch) return;
      }
      final existing = messagesByRoom[key] ?? cached;
      final keptExisting = cutoff == null
          ? existing
          : _filterMessagesBefore(existing, cutoff);
      final keptIncoming = cutoff == null
          ? incoming
          : _filterMessagesBefore(incoming, cutoff);

      final merged = mergeMessages(keptExisting, keptIncoming);
      // A jump-to-message context load owns the list while contextMode is on.
      if (contextMode &&
          highlightMessageId != null &&
          activeRoom?.roomKey == key) {
        return;
      }
      messagesByRoom[key] = merged;
      _historyLoadedKeys.add(key);
      if (serverUrl != null) {
        unawaited(
          cacheStore.saveMessages(serverUrl!, key, merged, userId: userId),
        );
      }
      if (activeRoom?.roomKey == key) {
        hasMoreOlder = keptIncoming.length >= 50;
      }
      if (merged.isNotEmpty) {
        _updateRoomLastMessage(room.roomKey, merged.last, sort: false);
      }
      if (activeRoom?.roomKey == key &&
          isRoomViewVisible &&
          !isRoomMuted(room)) {
        _queueReadForRoom(room);
        scheduleMarkRead();
      }
    } on ApiException catch (e) {
      if (e.status == 401) {
        if (epoch == _sessionEpoch) await _expireSession();
      } else if (epoch == _sessionEpoch && activeRoom?.roomKey == key) {
        lastError = e.message;
      }
    } catch (e) {
      if (epoch == _sessionEpoch && activeRoom?.roomKey == key) {
        lastError = _errText(e);
      }
    } finally {
      _loadingMessageKeys.remove(key);
      if (epoch == _sessionEpoch && activeRoom?.roomKey == key) {
        loadingMessages = false;
      }
      _safeNotify();
    }
  }

  Future<void> loadOlderMessages() async {
    final room = activeRoom;
    if (room == null || !hasMoreOlder || loadingOlder) return;
    var minId = 0;
    for (final m in activeMessages) {
      if (m.id > 0 && (minId == 0 || m.id < minId)) minId = m.id;
    }
    if (minId == 0) {
      hasMoreOlder = false;
      _safeNotify();
      return;
    }
    loadingOlder = true;
    _safeNotify();
    try {
      final body = await api.get(
        '/api/messages',
        query: <String, String>{
          'kind': room.kind,
          'roomId': '${room.id}',
          'before': '$minId',
          'limit': '30',
        },
      );
      final incoming = _listOfMaps(body is Map ? body['messages'] : null)
          .map((m) => Message.fromJson(m, roomId: room.id))
          .toList();
      final merged = mergeMessages(
        messagesByRoom[room.roomKey] ?? const <Message>[],
        incoming,
      );
      messagesByRoom[room.roomKey] = merged;
      if (serverUrl != null) {
        unawaited(
          cacheStore.saveMessages(
            serverUrl!,
            room.roomKey,
            merged,
            userId: _cacheUserId,
          ),
        );
      }
      if (incoming.length < 30) hasMoreOlder = false;
    } catch (e) {
      lastError = _errText(e);
    } finally {
      loadingOlder = false;
      _safeNotify();
    }
  }

  UserInfo _selfUser() {
    final s = session;
    if (s == null) return const UserInfo(id: 0, username: '', displayName: '');
    return UserInfo(
      id: s.userId,
      username: s.username,
      displayName: s.displayName,
      avatarUrl: s.avatarUrl,
    );
  }

  void _updateRoomLastMessage(String roomKey, Message msg, {bool sort = true}) {
    for (var i = 0; i < rooms.length; i++) {
      if (rooms[i].roomKey == roomKey) {
        final r = rooms[i];
        final shouldReplace =
            _isAfter(msg.createdAt, r.lastMessageAt) ||
            r.lastMessage == null ||
            (msg.id > 0 && msg.id >= (r.lastMessage?.id ?? 0));
        if (shouldReplace) {
          rooms[i] = r.copyWith(lastMessage: msg, lastMessageAt: msg.createdAt);
        }
        break;
      }
    }
    if (activeRoom?.roomKey == roomKey) {
      final current = activeRoom!;
      if (current.lastMessage == null ||
          _isAfter(msg.createdAt, current.lastMessageAt) ||
          msg.id >= (current.lastMessage?.id ?? 0)) {
        activeRoom = current.copyWith(
          lastMessage: msg,
          lastMessageAt: msg.createdAt,
        );
      }
    }
    if (sort) _sortRooms();
  }

  Future<void> sendMessage(
    String content, {
    Attachment? attachment,
    MessageQuote? quote,
    bool mentionAll = false,
    List<int> mentionUserIds = const [],
  }) async {
    final room = activeRoom;
    if (room == null) return;
    await sendMessageToRoom(
      room,
      content,
      attachment: attachment,
      quote: quote,
      mentionAll: mentionAll,
      mentionUserIds: mentionUserIds,
    );
  }

  /// 撤回消息并同步本地列表；失败时抛出 ApiException（含服务端提示）。
  Future<void> recallMessage(int messageId) async {
    await api.recallMessage(messageId);
    if (_applyMessageDeleted(messageId)) {
      _safeNotify();
    }
  }

  void _rememberRecalled(int messageId) {
    if (messageId <= 0) return;
    recalledMessageIds.add(messageId);
    if (recalledMessageIds.length > 4096) {
      recalledMessageIds.remove(recalledMessageIds.first);
    }
  }

  bool _roomKeyMatchesFilter(String key, int roomId, String kind) {
    if (roomId <= 0) return true;
    final parts = key.split(':');
    final keyKind = parts.isNotEmpty ? parts.first : '';
    final keyId = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
    if (keyId != roomId) return false;
    return kind.isEmpty || keyKind == kind;
  }

  /// 把本地所有引用 [messageId] 的回复引用标记为“已撤回”，并清空原内容/附件摘要。
  bool _markRepliesRecalled(int messageId, {int roomId = 0, String kind = ''}) {
    if (messageId <= 0) return false;
    var changed = false;
    final keys = messagesByRoom.keys.toList();
    for (final key in keys) {
      if (!_roomKeyMatchesFilter(key, roomId, kind)) continue;
      final list = messagesByRoom[key];
      if (list == null || list.isEmpty) continue;
      var listChanged = false;
      final updatedById = <int, Message>{};
      final next = <Message>[];
      for (final m in list) {
        final q = m.quote;
        if (q != null && q.isReply && q.messageId == messageId && !q.recalled) {
          final updated = m.copyWith(quote: q.asRecalled());
          next.add(updated);
          if (m.id > 0) updatedById[m.id] = updated;
          listChanged = true;
        } else {
          next.add(m);
        }
      }
      if (!listChanged) continue;
      messagesByRoom[key] = next;
      changed = true;
      if (serverUrl != null) {
        unawaited(
          cacheStore.saveMessages(serverUrl!, key, next, userId: _cacheUserId),
        );
      }
      _syncRoomLastMessage(key, updatedById);
    }
    return changed;
  }

  void _syncRoomLastMessage(String key, Map<int, Message> updatedById) {
    if (updatedById.isEmpty) return;
    Room? patch(Room r) {
      if (r.roomKey != key) return null;
      final lm = r.lastMessage;
      if (lm == null) return null;
      final u = updatedById[lm.id];
      if (u == null) return null;
      return r.copyWith(lastMessage: u, lastMessageAt: u.createdAt);
    }

    for (var i = 0; i < rooms.length; i++) {
      final n = patch(rooms[i]);
      if (n != null) rooms[i] = n;
    }
    final active = activeRoom;
    if (active != null) {
      final n = patch(active);
      if (n != null) activeRoom = n;
    }
  }

  /// 本地处理消息撤回（message_deleted 事件 / 自己的撤回请求 / 同步页）：
  /// 1) 移除原消息；2) 记入 recalledMessageIds（用于取消引用目标）；
  /// 3) 标记所有引用它的回复为已撤回并清空原内容/附件预览。
  bool _applyMessageDeleted(int messageId, {int roomId = 0, String kind = ''}) {
    if (messageId <= 0) return false;
    _rememberRecalled(messageId);
    var changed = _removeMessageLocally(messageId, roomId, kind);
    // Server `resolveQuote` only checks view access, not same-room: a reply in
    // ANY room may quote this message id, so never filter recalled replies by
    // room here.
    if (_markRepliesRecalled(messageId)) {
      changed = true;
    }
    // Rooms that are not loaded in memory still keep a persisted copy: drop
    // the deleted id there too so it never reappears when the room is opened.
    final url = serverUrl;
    if (roomId > 0 && url != null) {
      final keys = <String>{};
      if (kind.isNotEmpty) {
        keys.add('$kind:$roomId');
      } else {
        for (final r in rooms) {
          if (r.id == roomId) keys.add(r.roomKey);
        }
      }
      for (final key in keys) {
        if (messagesByRoom.containsKey(key)) continue;
        unawaited(
          cacheStore.removeMessageFromRoomCache(
            url,
            key,
            messageId,
            userId: _cacheUserId,
          ),
        );
      }
    }
    return changed;
  }

  bool _removeMessageLocally(int messageId, int roomId, String kind) {
    var changed = false;
    final keys = messagesByRoom.keys.toList();
    for (final key in keys) {
      if (roomId > 0) {
        final parts = key.split(':');
        final keyKind = parts.isNotEmpty ? parts.first : '';
        final keyId = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
        if (keyId != roomId || (kind.isNotEmpty && keyKind != kind)) {
          continue;
        }
      }
      final list = messagesByRoom[key];
      if (list == null || list.isEmpty) continue;
      final next = list.where((m) => m.id != messageId).toList(growable: false);
      if (next.length != list.length) {
        messagesByRoom[key] = next;
        changed = true;
        if (serverUrl != null) {
          final url = serverUrl!;
          final uid = _cacheUserId;
          unawaited(
            next.isEmpty
                ? cacheStore.removeMessages(url, key, userId: uid)
                : cacheStore.saveMessages(url, key, next, userId: uid),
          );
        }
      }
    }
    return changed;
  }

  /// Sends a message to any accessible [room] without switching [activeRoom].
  /// Used by the composer (active room) and by single/merged forwarding.
  /// Failures stay as a retryable local "failed" row (legacy behavior).
  Future<void> sendMessageToRoom(
    Room room,
    String content, {
    Attachment? attachment,
    MessageQuote? quote,
    bool mentionAll = false,
    List<int> mentionUserIds = const [],
  }) async {
    await _sendOneMessage(
      room,
      content: content,
      attachment: attachment,
      quote: quote,
      mentionAll: mentionAll,
      mentionUserIds: mentionUserIds,
      keepFailedLocal: true,
    );
  }

  /// Core single-message sender. Adds an optimistic local row synchronously,
  /// posts it, and reports success/failure. With [keepFailedLocal] false the
  /// optimistic row is rolled back on failure (pending-attachment tray keeps
  /// the item instead, so there is never a duplicate failed bubble).
  Future<({bool ok, String? error})> _sendOneMessage(
    Room room, {
    required String content,
    Attachment? attachment,
    MessageQuote? quote,
    bool mentionAll = false,
    List<int> mentionUserIds = const [],
    bool keepFailedLocal = true,
  }) async {
    final trimmed = content.trim();
    if (trimmed.isEmpty && attachment == null && quote == null) {
      return (ok: false, error: null);
    }
    if (quote != null && quote.toRequestPayload() == null) {
      // Quote cannot be resolved by the server (e.g. local message without id
      // or a recalled quote).
      if (trimmed.isEmpty && attachment == null) {
        return (ok: false, error: null);
      }
      quote = null;
    }
    final maxLen = site.features.maxMessageLength;
    if (maxLen > 0 && trimmed.length > maxLen) {
      lastError = '消息内容不能超过 $maxLen 字';
      _safeNotify();
      return (ok: false, error: lastError);
    }
    if (session != null && (api.token == null || api.token!.isEmpty)) {
      api.token = session!.token;
    }

    final clientMsgId = const Uuid().v4();
    final local = Message(
      id: 0,
      clientMsgId: clientMsgId,
      roomId: room.id,
      content: trimmed,
      createdAt: DateTime.now().toUtc().toIso8601String(),
      sender: _selfUser(),
      attachment: attachment,
      quote: quote,
      status: MessageSendStatus.sending,
      mentionAll: mentionAll,
      mentionedUserIds: mentionUserIds.isEmpty
          ? const <int>[]
          : List<int>.unmodifiable(mentionUserIds),
    );
    final key = room.roomKey;
    messagesByRoom[key] = mergeMessages(
      messagesByRoom[key] ?? const <Message>[],
      <Message>[local],
    );
    _updateRoomLastMessage(key, local);
    _safeNotify();
    if (serverUrl != null) {
      unawaited(
        cacheStore.saveMessages(
          serverUrl!,
          key,
          messagesByRoom[key]!,
          userId: _cacheUserId,
        ),
      );
    }
    return _performSendMessage(room, local, keepFailedLocal: keepFailedLocal);
  }

  /// Forwards one message as a regular message (content + attachment, no quote).
  Future<void> forwardMessage(Message source, Room targetRoom) async {
    if (source.id <= 0) {
      throw const ApiException(
        status: 400,
        code: 'VALIDATION',
        message: '消息尚未发送完成，无法转发',
      );
    }
    await sendMessageToRoom(
      targetRoom,
      source.content,
      attachment: source.attachment,
    );
  }

  /// Merged forward: sends an empty message carrying a `forward` quote.
  Future<void> forwardMessages(List<Message> sources, Room targetRoom) async {
    final valid = sources.where((m) => m.id > 0).toList();
    if (valid.isEmpty) {
      throw const ApiException(
        status: 400,
        code: 'VALIDATION',
        message: '所选消息尚未发送完成，无法转发',
      );
    }
    final limited = valid.length > 30 ? valid.sublist(0, 30) : valid;
    final ids = limited.map((m) => m.id).toList();
    final items = limited
        .map(
          (m) => ForwardedMessageItem(
            senderName: _displayNameOf(m.sender),
            createdAt: m.createdAt,
            content: m.content,
            attachment: m.attachment,
          ),
        )
        .toList();
    final quote = MessageQuote(
      kind: 'forward',
      title: '聊天记录',
      items: items,
      messageIds: ids,
    );
    await sendMessageToRoom(targetRoom, '', quote: quote);
  }

  static String _displayNameOf(UserInfo s) {
    if (s.displayName.isNotEmpty) return s.displayName;
    if (s.username.isNotEmpty) return s.username;
    return '成员';
  }

  Future<void> _performSend(Room room, Message local) async {
    await _performSendMessage(room, local, keepFailedLocal: true);
  }

  Future<({bool ok, String? error})> _performSendMessage(
    Room room,
    Message local, {
    bool keepFailedLocal = true,
  }) async {
    final key = room.roomKey;
    try {
      final quotePayload = local.quote?.toRequestPayload();
      final body = await api.post('/api/messages', <String, dynamic>{
        'kind': room.kind,
        'channelId': room.id,
        'content': local.content,
        'clientMsgId': local.clientMsgId,
        if (local.attachment != null) 'attachment': local.attachment!.toJson(),
        if (quotePayload != null) 'quote': quotePayload,
        if (local.mentionAll) 'mentionAll': true,
        if (local.mentionedUserIds.isNotEmpty)
          'mentionedUserIds': local.mentionedUserIds,
      });
      final msgMap = body is Map && body['message'] is Map
          ? Map<String, dynamic>.from(body['message'] as Map)
          : null;
      if (msgMap != null) {
        final serverMsg = Message.fromJson(msgMap, roomId: room.id);
        messagesByRoom[key] = mergeMessages(
          messagesByRoom[key] ?? const <Message>[],
          <Message>[serverMsg],
        );
        _updateRoomLastMessage(key, serverMsg);
        if (serverUrl != null) {
          unawaited(
            cacheStore.saveMessages(
              serverUrl!,
              key,
              messagesByRoom[key]!,
              userId: _cacheUserId,
            ),
          );
        }
      }
      _safeNotify();
      return (ok: true, error: null);
    } catch (e) {
      final detail = _errText(e);
      final list = messagesByRoom[key];
      if (list != null) {
        if (keepFailedLocal) {
          for (var i = 0; i < list.length; i++) {
            if (list[i].clientMsgId == local.clientMsgId) {
              list[i] = list[i].copyWith(
                status: MessageSendStatus.failed,
                errorText: detail,
              );
            }
          }
          messagesByRoom[key] = <Message>[...list];
        } else {
          // 回滚乐观行：附件留在待发送托盘里，避免“失败气泡 + 托盘项”重复。
          messagesByRoom[key] = list
              .where((m) => m.clientMsgId != local.clientMsgId)
              .toList(growable: false);
          _restoreRoomLastMessageAfterRollback(key, local.clientMsgId);
        }
      }
      if (serverUrl != null && messagesByRoom[key] != null) {
        unawaited(
          cacheStore.saveMessages(
            serverUrl!,
            key,
            messagesByRoom[key]!,
            userId: _cacheUserId,
          ),
        );
      }
      _safeNotify();
      return (ok: false, error: detail);
    }
  }

  void _restoreRoomLastMessageAfterRollback(String key, String? clientMsgId) {
    if (clientMsgId == null || clientMsgId.isEmpty) return;
    final latest = latestMessageOf(messagesByRoom[key] ?? const <Message>[]);
    Room? patch(Room r) {
      if (r.roomKey != key) return null;
      if (r.lastMessage?.clientMsgId != clientMsgId) return null;
      if (latest == null) {
        return r.copyWith(clearLastMessage: true, clearLastMessageAt: true);
      }
      return r.copyWith(lastMessage: latest, lastMessageAt: latest.createdAt);
    }

    for (var i = 0; i < rooms.length; i++) {
      final next = patch(rooms[i]);
      if (next != null) rooms[i] = next;
    }
    final active = activeRoom;
    if (active != null) {
      final next = patch(active);
      if (next != null) activeRoom = next;
    }
  }

  Future<void> retryMessage(String clientMsgId) async {
    final room = activeRoom;
    if (room == null) return;
    final key = room.roomKey;
    final list = messagesByRoom[key];
    if (list == null) return;
    Message? target;
    for (final m in list) {
      if (m.clientMsgId == clientMsgId &&
          m.status == MessageSendStatus.failed) {
        target = m;
        break;
      }
    }
    if (target == null) return;
    final t = target;
    final retry = Message(
      id: t.id,
      clientMsgId: t.clientMsgId,
      roomId: t.roomId ?? room.id,
      content: t.content,
      createdAt: t.createdAt,
      sender: t.sender,
      attachment: t.attachment,
      quote: t.quote,
      status: MessageSendStatus.sending,
      mentionAll: t.mentionAll,
      mentionMe: t.mentionMe,
      mentionedUserIds: t.mentionedUserIds,
    );
    for (var i = 0; i < list.length; i++) {
      if (list[i].clientMsgId == clientMsgId) list[i] = retry;
    }
    _safeNotify();
    await _performSend(room, retry);
  }

  void discardMessage(String clientMsgId) {
    final room = activeRoom;
    if (room == null) return;
    final list = messagesByRoom[room.roomKey];
    if (list == null) return;
    list.removeWhere((m) => m.clientMsgId == clientMsgId);
    if (serverUrl != null) {
      unawaited(
        cacheStore.saveMessages(
          serverUrl!,
          room.roomKey,
          list,
          userId: _cacheUserId,
        ),
      );
    }
    _safeNotify();
  }

  // ---------------------------------------------------------------------------
  // Pending attachments tray (current room only)
  // ---------------------------------------------------------------------------

  int _pendingSeq = 0;

  /// 当前会话的待发送附件托盘视图。
  PendingAttachmentsState get pendingAttachmentsForActiveRoom {
    final key = activeRoom?.roomKey ?? '';
    return key.isEmpty
        ? PendingAttachmentsState.idle
        : pendingAttachments.forRoom(key);
  }

  /// 校验并把选中的文件加入当前会话的待发送托盘并开始上传。
  /// 只会入队并上传，绝不自动发送任何消息。
  Future<PendingAttachmentAddResult> addPendingAttachments(
    Room room,
    List<PendingFileInput> picked,
  ) async {
    final features = site.features;
    final rejected = <String>[];
    final accepted = <PendingFileInput>[];
    for (final f in picked) {
      final name = f.name.trim().isEmpty ? '附件' : f.name.trim();
      if (f.path.isEmpty) {
        rejected.add('$name：无法读取文件路径');
        continue;
      }
      int size;
      try {
        size = await File(f.path).length();
      } catch (e) {
        rejected.add('$name：无法读取文件（${_errText(e)}）');
        continue;
      }
      final mime = contentTypeForFileName(name);
      final check = checkUpload(
        filename: name,
        size: size,
        mimeType: mime,
        features: features,
      );
      if (!check.allowed) {
        rejected.add('$name：${check.message}');
        continue;
      }
      accepted.add(
        PendingFileInput(path: f.path, name: name, size: size, mime: mime),
      );
    }
    if (accepted.isEmpty) {
      return PendingAttachmentAddResult(added: const [], rejected: rejected);
    }
    final key = room.roomKey;
    if (pendingAttachments.isNotEmpty && pendingAttachments.roomKey != key) {
      pendingAttachments = PendingAttachmentsState.idle;
    }
    if (activeRoom?.roomKey != key) {
      // 只能给当前会话排队；调用方应保证 room 为 activeRoom。
      return PendingAttachmentAddResult(added: const [], rejected: rejected);
    }
    final epoch = _sessionEpoch;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final created = <PendingAttachment>[
      for (final f in accepted)
        PendingAttachment(
          id: 'pa-${++_pendingSeq}-$stamp',
          roomKey: key,
          name: f.name,
          path: f.path,
          size: f.size,
          mime: f.mime,
        ),
    ];
    pendingAttachments = pendingAttachments.added(key, created);
    _safeNotify();
    for (final item in created) {
      unawaited(_runPendingUpload(item.id, epoch));
    }
    return PendingAttachmentAddResult(added: created, rejected: rejected);
  }

  Future<void> _runPendingUpload(String itemId, int epoch) async {
    final current = pendingAttachments.byId(itemId);
    if (current == null) return;
    final key = current.roomKey;
    pendingAttachments = pendingAttachments.updated(
      itemId,
      (e) => PendingAttachment(
        id: e.id,
        roomKey: e.roomKey,
        name: e.name,
        path: e.path,
        size: e.size,
        mime: e.mime,
      ),
    );
    _safeNotify();
    var lastTick = -1;
    try {
      final att = await uploadAttachment(
        current.path,
        current.name,
        onProgress: (sent, total) {
          if (_disposed || epoch != _sessionEpoch) return;
          if (pendingAttachments.roomKey != key) return;
          final cur = pendingAttachments.byId(itemId);
          if (cur == null || !cur.isUploading) return;
          final double? p = total > 0
              ? (sent / total).clamp(0.0, 1.0).toDouble()
              : null;
          final tick = p == null ? -1 : (p * 100).floor();
          if (tick == lastTick) return;
          lastTick = tick;
          pendingAttachments = pendingAttachments.updated(
            itemId,
            (e) => e.copyWith(progress: p),
          );
          _safeNotify();
        },
      );
      if (_disposed || epoch != _sessionEpoch) return;
      if (pendingAttachments.roomKey != key) return;
      final cur = pendingAttachments.byId(itemId);
      if (cur == null || !cur.isUploading) return;
      if (att == null || (att.key.isEmpty && att.url.isEmpty)) {
        pendingAttachments = pendingAttachments.updated(
          itemId,
          (e) => e.copyWith(
            status: PendingAttachmentStatus.failed,
            error: '服务器未返回附件信息',
            clearProgress: true,
          ),
        );
      } else {
        pendingAttachments = pendingAttachments.updated(
          itemId,
          (e) => e.copyWith(
            status: PendingAttachmentStatus.ready,
            attachment: att,
            progress: 1,
            clearError: true,
          ),
        );
      }
    } catch (e) {
      if (_disposed || epoch != _sessionEpoch) return;
      if (pendingAttachments.roomKey != key) return;
      final cur = pendingAttachments.byId(itemId);
      if (cur == null || !cur.isUploading) return;
      pendingAttachments = pendingAttachments.updated(
        itemId,
        (e) => e.copyWith(
          status: PendingAttachmentStatus.failed,
          error: _errText(e),
          clearProgress: true,
        ),
      );
    }
    _safeNotify();
  }

  /// 从托盘移除一项（上传中的条目被移除后，其迟到结果会被丢弃）。
  void removePendingAttachment(String id) {
    if (pendingAttachments.byId(id) == null) return;
    pendingAttachments = pendingAttachments.removed(id);
    _safeNotify();
  }

  /// 用户显式重试某个上传失败的附件（不会自动重试）。
  Future<void> retryPendingAttachment(String id) async {
    final cur = pendingAttachments.byId(id);
    if (cur == null || !cur.isFailed) return;
    await _runPendingUpload(id, _sessionEpoch);
  }

  void clearPendingAttachments() {
    if (pendingAttachments.isEmpty) return;
    pendingAttachments = PendingAttachmentsState.idle;
    _safeNotify();
  }

  /// 发送待发送托盘中的全部就绪附件：每个附件一条消息，按加入顺序；
  /// 文本、引用与 @ 只放在第一条消息上。任一失败立即停止，未成功的条目
  /// 保留在托盘里供重试/移除；成功的条目会从托盘中移除。
  Future<PendingSendOutcome> sendPendingAttachments(
    Room room, {
    required String text,
    MessageQuote? quote,
    bool mentionAll = false,
    List<int> mentionUserIds = const [],
  }) async {
    final key = room.roomKey;
    if (pendingAttachments.roomKey != key || pendingAttachments.isEmpty) {
      return const PendingSendOutcome(
        sentCount: 0,
        total: 0,
        skippedReason: 'empty',
      );
    }
    if (pendingAttachments.hasUploading) {
      return const PendingSendOutcome(
        sentCount: 0,
        total: 0,
        skippedReason: 'uploading',
        error: '附件上传中…',
      );
    }
    if (pendingAttachments.hasFailed) {
      return const PendingSendOutcome(
        sentCount: 0,
        total: 0,
        skippedReason: 'failed',
        error: '请先重试或移除上传失败的附件',
      );
    }
    final ready = pendingAttachments.items.where((e) => e.isReady).toList();
    if (ready.isEmpty) {
      return const PendingSendOutcome(
        sentCount: 0,
        total: 0,
        skippedReason: 'empty',
      );
    }
    final trimmed = text.trim();
    final maxLen = site.features.maxMessageLength;
    if (maxLen > 0 && trimmed.length > maxLen) {
      return PendingSendOutcome(
        sentCount: 0,
        total: ready.length,
        error: '消息长度超过上限（$maxLen 字）',
      );
    }
    final epoch = _sessionEpoch;
    var sent = 0;
    String? failure;
    for (var i = 0; i < ready.length; i++) {
      if (_disposed || epoch != _sessionEpoch) break;
      final item = ready[i];
      final att = item.attachment;
      if (att == null) break;
      final res = await _sendOneMessage(
        room,
        content: i == 0 ? trimmed : '',
        attachment: att,
        quote: i == 0 ? quote : null,
        mentionAll: i == 0 && mentionAll,
        mentionUserIds: i == 0 ? mentionUserIds : const <int>[],
        keepFailedLocal: false,
      );
      if (!res.ok) {
        failure = res.error ?? '发送失败';
        break;
      }
      sent++;
      if (!_disposed &&
          epoch == _sessionEpoch &&
          pendingAttachments.roomKey == key) {
        pendingAttachments = pendingAttachments.removed(item.id);
        _safeNotify();
      }
    }
    if (failure != null) {
      lastError = '发送附件失败：$failure';
      _safeNotify();
    }
    return PendingSendOutcome(
      sentCount: sent,
      total: ready.length,
      error: failure,
    );
  }

  Future<Attachment?> uploadAttachment(
    String filePath,
    String fileName, {
    int? width,
    int? height,
    String purpose = 'attachment',
    void Function(int sent, int total)? onProgress,
  }) async {
    final size = await File(filePath).length();
    final check = checkUpload(
      filename: fileName,
      size: size,
      mimeType: contentTypeForFileName(fileName),
      features: site.features,
    );
    if (!check.allowed) {
      throw ApiException(
        status: 400,
        code: 'VALIDATION',
        message: check.message,
        retryAfterSeconds: 0,
      );
    }
    uploading = true;
    _safeNotify();
    try {
      return await api.uploadFile(
        filePath: filePath,
        fileName: fileName,
        purpose: purpose,
        width: width,
        height: height,
        onProgress: onProgress,
      );
    } finally {
      uploading = false;
      _safeNotify();
    }
  }

  // ---------------------------------------------------------------------------
  // Read receipts
  // ---------------------------------------------------------------------------

  void scheduleMarkRead() {
    final room = activeRoom;
    if (room != null && isRoomViewVisible) {
      _queueReadForRoom(room);
      if (room.unreadCount != 0) _zeroUnread(room.roomKey);
    }
    if (_pendingReads.isEmpty) return;
    _markReadTimer?.cancel();
    _markReadTimer = Timer(const Duration(milliseconds: 350), () {
      _markReadTimer = null;
      unawaited(_flushReads());
    });
    _safeNotify();
  }

  Future<void> markVisibleRead() async {
    final room = activeRoom;
    if (room == null) return;
    if (isRoomViewVisible) {
      _zeroUnread(room.roomKey);
      _queueReadForRoom(room);
    }
    _markReadTimer?.cancel();
    _markReadTimer = null;
    _safeNotify();
    await _flushReads();
  }

  Future<void> _flushReads() async {
    if (_pendingReads.isEmpty) return;
    final entries = <Map<String, dynamic>>[];
    final ids = _pendingReads.keys.toList()..sort();
    for (final channelId in ids) {
      final lastId = _pendingReads[channelId] ?? 0;
      entries.add(<String, dynamic>{
        'channelId': channelId,
        'lastReadMessageId': lastId,
      });
    }
    _pendingReads.clear();
    if (entries.isEmpty) return;

    final memberIds = rooms.where((r) => r.isMember).map((r) => r.id).toSet();
    final filtered = entries
        .where((e) => memberIds.contains(e['channelId']) || rooms.isEmpty)
        .toList();
    if (filtered.isEmpty) return;

    try {
      for (var i = 0; i < filtered.length; i += 50) {
        final end = (i + 50 < filtered.length) ? i + 50 : filtered.length;
        final chunk = filtered.sublist(i, end);
        await api.post('/api/reads', <String, dynamic>{'reads': chunk});
      }
    } catch (_) {
      // Transient failure: unread state will reconcile via sync/bootstrap.
    }
  }

  // ---------------------------------------------------------------------------
  // Group / DM management
  // ---------------------------------------------------------------------------

  Future<Room?> createGroup({
    required String name,
    required String description,
    required String kind,
    List<int> memberIds = const [],
  }) async {
    final body = await api.post('/api/channels', <String, dynamic>{
      'name': name,
      'description': description,
      'kind': kind,
      'memberUserIds': memberIds,
    });
    Room? created;
    if (body is Map && body['channel'] is Map) {
      final map = Map<String, dynamic>.from(body['channel'] as Map);
      map.putIfAbsent('kind', () => kind);
      created = Room.fromJson(map);
    }
    await bootstrap(silent: true);
    final createdRoom = created;
    if (createdRoom != null) {
      for (final r in rooms) {
        if (r.roomKey == createdRoom.roomKey) return r;
      }
    }
    return created;
  }

  Future<Room?> openDm(int userId) async {
    final body = await api.post('/api/dm/open', <String, dynamic>{
      'userId': userId,
    });
    Room? fallback;
    if (body is Map && body['dm'] is Map) {
      fallback = Room.fromJson(Map<String, dynamic>.from(body['dm'] as Map));
    }
    await bootstrap();
    final fb = fallback;
    if (fb != null) {
      for (final r in rooms) {
        if (r.roomKey == fb.roomKey) return r;
      }
    }
    return fallback;
  }

  Future<void> joinChannel(int channelId) async {
    await api.post('/api/channels/$channelId/join');
    await bootstrap(silent: true);
    final current = activeRoom;
    if (current?.id == channelId) {
      for (final r in rooms) {
        if (r.id == channelId) {
          activeRoom = r;
          break;
        }
      }
    }
    _safeNotify();
  }

  Future<List<UserInfo>> loadMembers(Room room) async {
    final body = await api.get('/api/channels/${room.id}/members');
    final list = _listOfMaps(body is Map ? body['members'] : null);
    return list.map(UserInfo.fromJson).toList();
  }

  Future<void> inviteMembers(int channelId, List<int> userIds) async {
    await api.post('/api/channels/$channelId/invite', <String, dynamic>{
      'userIds': userIds,
    });
    await bootstrap(silent: true);
  }

  Future<void> removeMember(int channelId, int userId) async {
    await api.delete('/api/channels/$channelId/members/$userId');
    await bootstrap(silent: true);
  }

  Future<void> editChannel(
    int channelId, {
    String? name,
    String? description,
    String? avatarKey,
  }) async {
    await api.patch('/api/channels/$channelId', <String, dynamic>{
      if (name != null) 'name': name,
      if (description != null) 'description': description,
      if (avatarKey != null) 'avatarKey': avatarKey,
    });
    await bootstrap(silent: true);
  }

  Future<void> deleteChannel(int channelId) async {
    await api.delete('/api/channels/$channelId');
    Room? removed;
    for (final r in rooms) {
      if (r.id == channelId) {
        removed = r;
        break;
      }
    }
    if (activeRoom?.id == channelId) closeActiveRoom();
    final rm = removed;
    if (rm != null) {
      rooms.removeWhere((r) => r.roomKey == rm.roomKey);
      messagesByRoom.remove(rm.roomKey);
      announcementsByRoom.remove(rm.id);
      announcementsLoading.remove(rm.id);
      announcementsError.remove(rm.id);
      if (serverUrl != null) {
        unawaited(
          cacheStore.removeMessages(
            serverUrl!,
            rm.roomKey,
            userId: _cacheUserId,
          ),
        );
      }
    }
    _safeNotify();
    await bootstrap(silent: true);
  }

  // ---------------------------------------------------------------------------
  // Web-v3 group management, settings, files/essences, search & context
  // ---------------------------------------------------------------------------

  Future<void> fetchMembers(Room room) async {
    membersLoading = true;
    _safeNotify();
    try {
      await _apiGuard(() async {
        final body = await api.get('/api/channels/${room.id}/members');
        final map = body is Map
            ? Map<String, dynamic>.from(body)
            : <String, dynamic>{};
        final members = _listOfMaps(map['members'])
            .map(UserInfo.fromJson)
            .toList();
        final key = room.roomKey;
        roomMembers[key] = members;
        final roomInfo = map['room'] is Map
            ? Map<String, dynamic>.from(map['room'] as Map)
            : null;
        if (roomInfo != null) {
          Room applyInfo(Room r) {
            var next = r;
            if (roomInfo['canManage'] is bool) {
              next = next.copyWith(canManage: roomInfo['canManage'] as bool);
            }
            if (roomInfo['canModerate'] is bool) {
              next = next.copyWith(
                canModerate: roomInfo['canModerate'] as bool,
              );
            }
            if (roomInfo['announcement'] != null) {
              next = next.copyWith(announcement: '${roomInfo['announcement']}');
            }
            if (roomInfo['announcementUpdatedAt'] != null) {
              next = next.copyWith(
                announcementUpdatedAt: '${roomInfo['announcementUpdatedAt']}',
              );
            }
            if (roomInfo['myRole'] != null) {
              next = next.copyWith(myRole: '${roomInfo['myRole']}');
            }
            if (roomInfo['myTitle'] != null) {
              next = next.copyWith(myTitle: '${roomInfo['myTitle']}');
            } else {
              final selfId = session?.userId;
              for (final m in members) {
                if (m.id == selfId) {
                  next = next.copyWith(myTitle: m.title);
                  break;
                }
              }
            }
            return next;
          }

          for (var i = 0; i < rooms.length; i++) {
            if (rooms[i].roomKey == key) {
              rooms[i] = applyInfo(rooms[i]);
            }
          }
          if (activeRoom?.roomKey == key) {
            activeRoom = applyInfo(activeRoom!);
          }
        }
        _safeNotify();
      });
    } finally {
      membersLoading = false;
      _safeNotify();
    }
  }

  Future<void> updateRoomPreferences(
    Room room, {
    String? remark,
    bool? isPinned,
    String? notifyMode,
  }) {
    return _apiGuard(() async {
      final settings = await api.updateChannelPreferences(
        room.id,
        remark: remark,
        isPinned: isPinned,
        notifyMode: notifyMode,
      );
      _applyRoomSettings(room.id, settings, roomKey: room.roomKey);
      unawaited(_syncNativeNotificationPrefs());
      _safeNotify();
    });
  }

  Future<void> clearRoomHistory(Room room) {
    return _apiGuard(() async {
      final body = await api.clearChannelHistory(room.id);
      final settingsMap = body['settings'] is Map
          ? Map<String, dynamic>.from(body['settings'] as Map)
          : null;
      var settings = settingsMap != null
          ? RoomSettings.fromJson(settingsMap)
          : room.mySettings;
      final clearedRaw = body['clearedBeforeMessageId'];
      if (clearedRaw != null) {
        final cleared = clearedRaw is num
            ? clearedRaw.toInt()
            : int.tryParse('$clearedRaw') ?? settings.clearedBeforeMessageId;
        if (cleared > settings.clearedBeforeMessageId) {
          settings = settings.copyWith(clearedBeforeMessageId: cleared);
        }
      }
      final key = room.roomKey;
      _applyRoomSettings(room.id, settings, roomKey: key);
      final cleared = settings.clearedBeforeMessageId;
      final list = messagesByRoom[key];
      if (list != null) {
        final kept = list.where((m) => !(m.id > 0 && m.id <= cleared)).toList();
        messagesByRoom[key] = kept;
        if (serverUrl != null) {
          unawaited(
            cacheStore.saveMessages(
              serverUrl!,
              key,
              kept,
              userId: _cacheUserId,
            ),
          );
        }
      }
      for (var i = 0; i < rooms.length; i++) {
        if (rooms[i].roomKey == key) {
          rooms[i] = rooms[i].copyWith(
            clearLastMessage: true,
            clearLastMessageAt: true,
            unreadCount: 0,
            mentionCount: 0,
            previewTag: '',
          );
        }
      }
      if (activeRoom?.roomKey == key) {
        activeRoom = activeRoom!.copyWith(
          clearLastMessage: true,
          clearLastMessageAt: true,
          unreadCount: 0,
          mentionCount: 0,
          previewTag: '',
        );
      }
      _notifyTrayUnread();
      _safeNotify();
    });
  }

  Future<void> saveMyMembership(Room room, {String? nickname, String? title}) {
    return _apiGuard(() async {
      await api.updateMyMembership(room.id, nickname: nickname, title: title);
      await fetchMembers(room);
      await bootstrap(silent: true);
      _safeNotify();
    });
  }

  Future<void> setRoomMemberTitle(Room room, int userId, String title) {
    return _apiGuard(() async {
      await api.setMemberTitle(room.id, userId, title);
      await fetchMembers(room);
      _safeNotify();
    });
  }

  Future<void> inviteToChannel(Room room, List<int> userIds) {
    return _apiGuard(() async {
      await api.inviteMembers(room.id, userIds);
      await fetchMembers(room);
      await bootstrap(silent: true);
      _safeNotify();
    });
  }

  Future<void> removeFromChannel(Room room, int userId) {
    return _apiGuard(() async {
      await api.removeMember(room.id, userId);
      await fetchMembers(room);
      await bootstrap(silent: true);
      _safeNotify();
    });
  }

  Future<void> leaveRoom(Room room) {
    return _apiGuard(() async {
      await api.leaveChannel(room.id);
      final key = room.roomKey;
      rooms.removeWhere((r) => r.roomKey == key);
      messagesByRoom.remove(key);
      roomMembers.remove(key);
      announcementsByRoom.remove(room.id);
      announcementsLoading.remove(room.id);
      announcementsError.remove(room.id);
      _historyLoadedKeys.remove(key);
      if (activeRoom?.roomKey == key) closeActiveRoom();
      if (serverUrl != null) {
        unawaited(
          cacheStore.removeMessages(serverUrl!, key, userId: _cacheUserId),
        );
      }
      _notifyTrayUnread();
      _safeNotify();
      await bootstrap(silent: true);
    });
  }

  Future<void> transferRoomOwner(Room room, int userId) {
    return _apiGuard(() async {
      final members = await api.transferChannelOwner(room.id, userId);
      roomMembers[room.roomKey] = members;
      await fetchMembers(room);
      await bootstrap(silent: true);
      _safeNotify();
    });
  }

  void _applyRoomAnnouncement(Room room, String content, String? updatedAt) {
    final key = room.roomKey;
    for (var i = 0; i < rooms.length; i++) {
      if (rooms[i].roomKey == key) {
        rooms[i] = rooms[i].copyWith(
          announcement: content,
          announcementUpdatedAt: updatedAt,
          clearAnnouncementUpdatedAt: updatedAt == null,
        );
      }
    }
    if (activeRoom?.roomKey == key) {
      activeRoom = activeRoom!.copyWith(
        announcement: content,
        announcementUpdatedAt: updatedAt,
        clearAnnouncementUpdatedAt: updatedAt == null,
      );
    }
  }

  Future<void> loadAnnouncements(int roomId, {bool silent = false}) async {
    if (roomId <= 0) return;
    if (!silent) {
      announcementsError.remove(roomId);
      if (announcementsLoading.add(roomId)) _safeNotify();
    }
    try {
      final items = await api.fetchChannelAnnouncements(roomId);
      announcementsByRoom[roomId] = items;
      announcementsError.remove(roomId);
    } on ApiException catch (e) {
      if (e.status == 401) {
        await _expireSession();
        return;
      }
      if (!silent) announcementsError[roomId] = e.message;
    } catch (e) {
      if (!silent) announcementsError[roomId] = _errText(e);
    } finally {
      announcementsLoading.remove(roomId);
      _safeNotify();
    }
  }

  Future<void> createAnnouncement(Room room, String content) {
    return _apiGuard(() async {
      final text = content.trim();
      if (text.isEmpty) {
        throw const ApiException(
          status: 400,
          code: 'VALIDATION',
          message: '公告内容不能为空',
        );
      }
      final items = await api.createChannelAnnouncement(room.id, text);
      announcementsByRoom[room.id] = items;
      announcementsError.remove(room.id);
      final latest = items.isNotEmpty ? items.first : null;
      _applyRoomAnnouncement(
        room,
        latest?.content ?? text,
        latest?.createdAt?.toUtc().toIso8601String() ??
            DateTime.now().toUtc().toIso8601String(),
      );
      _safeNotify();
    });
  }

  Future<void> deleteAnnouncement(Room room, int announcementId) {
    return _apiGuard(() async {
      final items = await api.deleteChannelAnnouncement(
        room.id,
        announcementId,
      );
      announcementsByRoom[room.id] = items;
      announcementsError.remove(room.id);
      final latest = items.isNotEmpty ? items.first : null;
      _applyRoomAnnouncement(
        room,
        latest?.content ?? '',
        latest?.createdAt?.toUtc().toIso8601String(),
      );
      _safeNotify();
    });
  }

  Future<void> updateAnnouncement(Room room, String announcement) {
    return _apiGuard(() async {
      final body = await api.patch(
        '/api/channels/${room.id}',
        <String, dynamic>{'announcement': announcement},
      );
      final channel = body is Map && body['channel'] is Map
          ? Map<String, dynamic>.from(body['channel'] as Map)
          : const <String, dynamic>{};
      final nextAnnouncement = channel['announcement'] != null
          ? '${channel['announcement']}'
          : announcement;
      final nextUpdatedAt = channel['announcementUpdatedAt'] != null
          ? '${channel['announcementUpdatedAt']}'
          : null;
      _applyRoomAnnouncement(room, nextAnnouncement, nextUpdatedAt);
      _safeNotify();
      // The PATCH endpoint appends history (or clears it when empty); keep the
      // cached announcement list in sync with the server.
      unawaited(loadAnnouncements(room.id, silent: true));
      await bootstrap(silent: true);
    });
  }

  Future<void> jumpToMessage(Room room, int messageId) {
    return _apiGuard(() async {
      Room target = room;
      for (final r in rooms) {
        if (r.roomKey == room.roomKey) {
          target = r;
          break;
        }
      }
      if (activeRoom?.roomKey != target.roomKey) {
        selectRoom(target);
        final current = activeRoom;
        if (current != null && current.roomKey == target.roomKey) {
          target = current;
        }
      }
      final ctx = await api.getMessageContext(
        roomId: target.id,
        messageId: messageId,
        limit: 15,
      );
      final key = target.roomKey;
      final msgs = List<Message>.of(ctx.messages);
      messagesByRoom[key] = msgs;
      _historyLoadedKeys.add(key);
      if (serverUrl != null) {
        unawaited(
          cacheStore.saveMessages(serverUrl!, key, msgs, userId: _cacheUserId),
        );
      }
      contextMode = true;
      highlightMessageId = messageId;
      highlightNonce++;
      if (activeRoom?.roomKey == key) {
        hasMoreOlder = ctx.hasMoreBefore;
        loadingOlder = false;
      }
      _safeNotify();
    });
  }

  Future<void> returnToLatest() async {
    final room = activeRoom;
    if (room == null) return;
    final key = room.roomKey;
    contextMode = false;
    highlightMessageId = null;
    _safeNotify();
    try {
      final body = await api.get(
        '/api/messages',
        query: <String, String>{
          'kind': room.kind,
          'roomId': '${room.id}',
          'limit': '50',
        },
      );
      final incoming = _listOfMaps(body is Map ? body['messages'] : null)
          .map((m) => Message.fromJson(m, roomId: room.id))
          .toList();
      final existing = messagesByRoom[key] ?? const <Message>[];
      final pending = existing.where((m) => m.id <= 0).toList();
      final merged = mergeMessages(<Message>[
        ...incoming,
        ...pending,
      ], const <Message>[]);
      messagesByRoom[key] = merged;
      _historyLoadedKeys.add(key);
      if (serverUrl != null) {
        unawaited(
          cacheStore.saveMessages(
            serverUrl!,
            key,
            merged,
            userId: _cacheUserId,
          ),
        );
      }
      if (activeRoom?.roomKey == key) {
        hasMoreOlder = incoming.length >= 50;
        loadingOlder = false;
      }
      final latest = latestMessageOf(merged);
      if (latest != null) {
        _updateRoomLastMessage(key, latest, sort: false);
      }
      _safeNotify();
    } on ApiException catch (e) {
      if (e.status == 401) {
        await _expireSession();
      }
      lastError = e.message;
      _safeNotify();
      rethrow;
    } catch (e) {
      lastError = _errText(e);
      _safeNotify();
      rethrow;
    }
  }

  Future<MessageSearchResults> searchMessages(
    String keyword, {
    int? roomId,
    String? kind,
    int? before,
  }) {
    return api.searchMessages(
      keyword: keyword,
      roomId: roomId,
      kind: kind,
      before: before,
    );
  }

  Future<void> setPushIncludePreview(bool value) {
    return _apiGuard(() async {
      final body = await api.updateMyPreferences(pushIncludePreview: value);
      final current = session;
      if (current != null) {
        if (body['session'] is Map) {
          session = SessionInfo.fromJson(body, current.token);
        } else {
          session = current.copyWith(pushIncludePreview: value);
        }
      }
      _safeNotify();
    });
  }

  // ---------------------------------------------------------------------------
  // Preferences & profile
  // ---------------------------------------------------------------------------

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    final name = switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    await cacheStore.setThemeMode(name);
    _safeNotify();
  }

  Future<void> setNotifyEnabled(bool v) async {
    notifyEnabled = v;
    await cacheStore.setNotifyEnabled(v);
    unawaited(_syncNativeNotificationPrefs());
    _safeNotify();
  }

  Future<void> setNotifySound(bool v) async {
    notifySound = v;
    await cacheStore.setNotifySound(v);
    _safeNotify();
  }

  Future<void> setQqPopupEnabled(bool v) async {
    qqPopupEnabled = v;
    await cacheStore.setQqPopup(v);
    _safeNotify();
  }

  Future<void> setMinimizeOnClose(bool v) async {
    minimizeOnClose = v;
    await cacheStore.setMinimizeOnClose(v);
    try {
      await PlatformBridge.instance.setCloseToTray(v);
    } catch (_) {}
    _safeNotify();
  }

  Future<void> setMinimizeOnStart(bool v) async {
    minimizeOnStart = v;
    await cacheStore.setMinimizeOnStart(v);
    _safeNotify();
  }

  Future<void> setAutoStart(bool v) async {
    try {
      await PlatformBridge.instance.setAutoStart(v);
      autoStart = await PlatformBridge.instance.getAutoStart();
      _safeNotify();
    } catch (e) {
      try {
        autoStart = await PlatformBridge.instance.getAutoStart();
      } catch (_) {}
      lastError = '设置开机自启失败：$e';
      _safeNotify();
      rethrow;
    }
  }

  Future<void> updateProfile({String? displayName, String? avatarKey}) async {
    final body = await api.patch('/api/me/profile', <String, dynamic>{
      if (displayName != null) 'displayName': displayName,
      if (avatarKey != null) 'avatarKey': avatarKey,
    });
    if (body is Map && body['session'] is Map) {
      session = SessionInfo.fromJson(
        Map<String, dynamic>.from(body),
        session?.token ?? api.token,
      );
    }
    _safeNotify();
  }

  Future<void> changePassword(
    String currentPassword,
    String newPassword,
  ) async {
    await api.post('/api/auth/change-password', <String, dynamic>{
      'currentPassword': currentPassword,
      'newPassword': newPassword,
    });
  }

  // ---------------------------------------------------------------------------
  // Inbox WebSocket & realtime sync
  // ---------------------------------------------------------------------------

  void _bindInboxCallbacks() {
    if (_inboxCallbacksBound) return;
    _inboxCallbacksBound = true;
    inbox.onStatus = (status) {
      wsStatus = status;
      _safeNotify();
    };
    inbox.onReady = () {
      _wsReconnectTimer?.cancel();
      unawaited(catchUpSync());
      unawaited(refreshActiveCalls());
    };
    inbox.onMessage = _handleInboxEvent;
    inbox.onCloseCode = _handleWsCloseCode;
  }

  void _connectInbox() {
    final url = serverUrl;
    final token = session?.token;
    if (url == null || token == null || token.isEmpty || deviceId.isEmpty)
      return;
    _bindInboxCallbacks();
    _wsReconnectTimer?.cancel();
    wsStatus = 'connecting';
    try {
      inbox.connect(
        url: inboxWsUrl(url, deviceId, token),
        headers: <String, String>{'Authorization': 'Bearer $token'},
      );
    } catch (_) {
      wsStatus = 'reconnecting';
    }
    _safeNotify();
  }

  void _handleWsCloseCode(int code) {
    if (code == 4401) {
      unawaited(_expireSession());
    } else if (code == 4403) {
      unawaited(bootstrap(silent: true));
      unawaited(catchUpSync());
      if (session != null) {
        _wsReconnectTimer?.cancel();
        _wsReconnectTimer = Timer(const Duration(seconds: 3), () {
          if (session != null && !_disposed) {
            _connectInbox();
          }
        });
      }
    }
  }

  void _handleInboxEvent(Map<String, dynamic> event) {
    if (event['type'] != 'event') return;
    final name = event['event'];

    if (name == 'message') {
      final roomRaw = event['room'];
      final msgRaw = event['message'];
      if (msgRaw is! Map) return;
      final roomInfo = roomRaw is Map
          ? Map<String, dynamic>.from(roomRaw)
          : <String, dynamic>{};
      final msgMap = Map<String, dynamic>.from(msgRaw);

      final idVal = roomInfo['id'] ?? msgMap['roomId'] ?? msgMap['channelId'];
      final roomId = idVal is num ? idVal.toInt() : int.tryParse('$idVal') ?? 0;
      if (roomId <= 0) return;

      var kind = roomInfo['kind']?.toString();
      if (kind == null || kind.isEmpty) {
        for (final r in rooms) {
          if (r.id == roomId) {
            kind = r.kind;
            break;
          }
        }
      }
      kind ??= 'public';
      final key = '$kind:$roomId';

      final msg = Message.fromJson(msgMap, roomId: roomId);
      // Realtime delivery is at-least-once: ignore events for a server message
      // id we have already merged/handled so unread counts, notifications and
      // list mutations stay idempotent.
      if (msg.id > 0) {
        final existing = messagesByRoom[key] ?? const <Message>[];
        if (existing.any((m) => m.id == msg.id) ||
            !_handledRealtimeMessageIds.add(msg.id)) {
          return;
        }
      }
      final merged = mergeMessages(
        messagesByRoom[key] ?? const <Message>[],
        <Message>[msg],
      );
      messagesByRoom[key] = merged;

      final selfId = session?.userId ?? -1;
      final own = event['own'] == true || msg.sender.id == selfId;
      final viewing = activeRoom?.roomKey == key && isRoomViewVisible;
      final mentionsMe =
          !own &&
          (msg.mentionAll ||
              msg.mentionMe ||
              msg.mentionedUserIds.contains(selfId) ||
              (kind != 'dm' && msg.content.contains('@全体成员')));

      Room? targetRoom;
      for (final r in rooms) {
        if (r.roomKey == key) targetRoom = r;
      }

      final displayRoom =
          targetRoom ??
          Room(
            id: roomId,
            kind: kind,
            name: roomInfo['name']?.toString() ?? '',
            lastMessage: msg,
            lastMessageAt: msg.createdAt,
            unreadCount: 0,
          );

      var unread = displayRoom.unreadCount;
      var mentionCount = displayRoom.mentionCount;
      var previewTag = displayRoom.previewTag;
      if (!own && msg.sender.id != selfId) {
        final nextUnread = nextUnreadCount(
          currentUnread: unread,
          message: msg,
          myUserId: selfId,
          viewingAndVisible: viewing,
        );
        if (nextUnread > unread) {
          unread = nextUnread;
          if (mentionsMe) {
            mentionCount += 1;
            previewTag = '[有人@我]';
          }
        }
      }
      if (viewing) {
        unread = 0;
        mentionCount = 0;
        previewTag = '';
      }
      final shouldUpdateLast =
          displayRoom.lastMessageAt == null ||
          _isAfter(msg.createdAt, displayRoom.lastMessageAt) ||
          (msg.id > 0 && msg.id >= (displayRoom.lastMessage?.id ?? 0));
      final updatedRoom = displayRoom.copyWith(
        lastMessage: shouldUpdateLast ? msg : displayRoom.lastMessage,
        lastMessageAt: shouldUpdateLast
            ? msg.createdAt
            : displayRoom.lastMessageAt,
        unreadCount: viewing ? 0 : unread,
        mentionCount: viewing ? 0 : mentionCount,
        previewTag: viewing ? '' : previewTag,
      );
      var foundIdx = false;
      for (var i = 0; i < rooms.length; i++) {
        if (rooms[i].roomKey == key) {
          rooms[i] = updatedRoom;
          foundIdx = true;
          break;
        }
      }
      if (!foundIdx) rooms.add(updatedRoom);
      if (activeRoom?.roomKey == key) activeRoom = updatedRoom;

      // Realtime arrivals never advance the incremental sync cursor.
      cursorState.onRealtimeEvent();
      _sortRooms();

      if (serverUrl != null) {
        unawaited(
          cacheStore.saveMessages(
            serverUrl!,
            key,
            merged,
            userId: _cacheUserId,
          ),
        );
      }

      if (viewing) {
        _queueReadForRoom(updatedRoom);
        scheduleMarkRead();
      }

      final notifyMode = updatedRoom.mySettings.notifyMode;
      final suppressForMentionMode = notifyMode == 'mention' && !mentionsMe;
      if (shouldNotifyMessage(
        notificationsEnabled: notifyEnabled && !appMutedFromTray,
        roomMuted:
            notifyMode == 'mute' ||
            isRoomMuted(updatedRoom) ||
            suppressForMentionMode,
        isOwn: own || msg.sender.id == selfId,
        viewingAndVisible: viewing,
      )) {
        _rememberNotified(msg.id);
        unawaited(
          _deliverLocalNotification(
            target: updatedRoom,
            title: updatedRoom.kind == 'dm'
                ? msg.sender.displayName
                : updatedRoom.title,
            body: msg.content.isNotEmpty
                ? msg.content
                : '[文件] ${msg.attachment?.name ?? ''}',
          ),
        );
      }

      if (targetRoom == null) {
        unawaited(bootstrap(silent: true));
      }
      _notifyTrayUnread();
      _safeNotify();
    } else if (name == 'call_state' ||
        name == 'call_ended' ||
        name == 'call_invited') {
      unawaited(_handleCallEvent(name.toString(), event));
    } else if (name == 'message_deleted') {
      final roomInfo = event['room'] is Map
          ? Map<String, dynamic>.from(event['room'] as Map)
          : <String, dynamic>{};
      final rawMsgId = event['messageId'];
      final messageId = rawMsgId is num
          ? rawMsgId.toInt()
          : int.tryParse('$rawMsgId') ?? 0;
      if (messageId <= 0) return;
      final rawRoomId = roomInfo['id'];
      final roomId = rawRoomId is num
          ? rawRoomId.toInt()
          : int.tryParse('$rawRoomId') ?? 0;
      final kind = roomInfo['kind']?.toString() ?? '';
      // 即使原消息不在本地列表，也必须标记引用它的回复为已撤回并通知 UI
      // 取消当前引用目标（AppController.recalledReplyNotice）。
      _applyMessageDeleted(messageId, roomId: roomId, kind: kind);
      _safeNotify();
      unawaited(bootstrap(silent: true));
    } else if (name == 'rooms_changed') {
      _roomsChangedTimer?.cancel();
      _roomsChangedTimer = Timer(const Duration(seconds: 1), () {
        unawaited(bootstrap(silent: true));
        unawaited(catchUpSync());
      });
    } else if (name == 'preferences_changed') {
      final rawId = event['channelId'];
      final channelId = rawId is num
          ? rawId.toInt()
          : int.tryParse('$rawId') ?? 0;
      final rawSettings = event['settings'];
      if (channelId > 0 && rawSettings is Map) {
        final settings = RoomSettings.fromJson(
          Map<String, dynamic>.from(rawSettings),
        );
        _applyRoomSettings(channelId, settings);
        _safeNotify();
      }
    } else if (name == 'reads_updated') {
      final reads = event['reads'];
      if (reads is List) {
        var changed = false;
        for (final raw in reads) {
          if (raw is! Map) continue;
          final read = Map<String, dynamic>.from(raw);
          final rawId = read['channelId'];
          final channelId = rawId is num
              ? rawId.toInt()
              : int.tryParse('$rawId') ?? 0;
          final rawCursor = read['lastReadMessageId'];
          final lastRead = rawCursor is num
              ? rawCursor.toInt()
              : int.tryParse('$rawCursor') ?? 0;
          if (channelId <= 0) continue;
          final prevRead = _lastReadByChannel[channelId] ?? 0;
          if (lastRead > prevRead) _lastReadByChannel[channelId] = lastRead;
          bool shouldApply(Room r) {
            if (r.id != channelId) return false;
            if (r.unreadCount == 0 &&
                r.mentionCount == 0 &&
                r.previewTag.isEmpty) {
              return false;
            }
            return lastRead >= (r.lastMessage?.id ?? 0);
          }

          for (var i = 0; i < rooms.length; i++) {
            if (shouldApply(rooms[i])) {
              rooms[i] = rooms[i].copyWith(
                unreadCount: 0,
                mentionCount: 0,
                previewTag: '',
              );
              changed = true;
            }
          }
          final active = activeRoom;
          if (active != null && shouldApply(active)) {
            activeRoom = active.copyWith(
              unreadCount: 0,
              mentionCount: 0,
              previewTag: '',
            );
            changed = true;
          }
        }
        if (changed) {
          _notifyTrayUnread();
          _safeNotify();
        }
      }
    } else if (name == 'profile_changed') {
      _profileChangedTimer?.cancel();
      _profileChangedTimer = Timer(const Duration(milliseconds: 500), () {
        unawaited(bootstrap(silent: true));
      });
    } else if (name == 'room_removed') {
      final roomInfo = event['room'] is Map
          ? Map<String, dynamic>.from(event['room'] as Map)
          : <String, dynamic>{};
      final rawId = roomInfo['id'];
      final roomId = rawId is num ? rawId.toInt() : int.tryParse('$rawId') ?? 0;
      var kind = roomInfo['kind']?.toString() ?? '';
      if (kind.isEmpty) {
        for (final r in rooms) {
          if (r.id == roomId) {
            kind = r.kind;
            break;
          }
        }
      }
      final key = '$kind:$roomId';
      rooms.removeWhere((r) => r.id == roomId && r.kind == kind);
      messagesByRoom.remove(key);
      roomMembers.remove(key);
      announcementsByRoom.remove(roomId);
      announcementsLoading.remove(roomId);
      announcementsError.remove(roomId);
      _historyLoadedKeys.remove(key);
      if (serverUrl != null) {
        unawaited(
          cacheStore.removeMessages(serverUrl!, key, userId: _cacheUserId),
        );
      }
      if (activeRoom != null &&
          activeRoom!.id == roomId &&
          (kind.isEmpty || activeRoom!.kind == kind)) {
        closeActiveRoom();
        lastError = '你已被移出该群组或群组已删除';
      }
      _notifyTrayUnread();
      _safeNotify();
      unawaited(bootstrap(silent: true));
    }
  }

  void _rememberNotified(int messageId) {
    if (messageId <= 0) return;
    _notifiedMessageIds.add(messageId);
    if (_notifiedMessageIds.length > 2000) {
      _notifiedMessageIds.clear();
    }
  }

  void beginOverlayRoute() {
    _overlayRouteCount++;
    _safeNotify();
  }

  void endOverlayRoute() {
    if (_overlayRouteCount > 0) _overlayRouteCount--;
    if (isRoomViewVisible) {
      unawaited(markVisibleRead());
    }
    _safeNotify();
  }

  void setOverlayPageOpen(bool open) {
    if (open) {
      beginOverlayRoute();
    } else {
      endOverlayRoute();
    }
  }

  Future<void> _syncNativeNotificationPrefs() async {
    try {
      final mentionOnly = <String>[
        for (final r in rooms)
          if (r.mySettings.notifyMode == 'mention') r.roomKey,
      ];
      await PlatformBridge.instance.syncNotificationFilters(
        selfUserId: session?.userId ?? 0,
        notifyEnabled: notifyEnabled && !appMutedFromTray,
        mutedRooms: mutedRoomKeys.toList(),
        mentionOnlyRooms: mentionOnly,
      );
    } catch (_) {}
  }

  Future<bool> _shouldLetAndroidServiceNotify() async {
    if (!Platform.isAndroid || isWindowActive) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('bilinchat.bgtaskEnabled') != true) return false;
      return await PlatformBridge.instance.isBackgroundServiceRunning();
    } catch (_) {
      return false;
    }
  }

  Future<void> _deliverLocalNotification({
    required Room target,
    required String title,
    required String body,
  }) async {
    try {
      if (await _shouldLetAndroidServiceNotify()) return;
      await PlatformBridge.instance.showMessageNotification(
        roomId: target.id,
        kind: target.kind,
        title: title,
        body: body,
        sound: notifySound,
        qqPopup: qqPopupEnabled,
      );
    } catch (_) {}
  }

  Future<void> _notifyCaughtUpMessages(List<Message> incoming) async {
    if (incoming.isEmpty ||
        session == null ||
        !notifyEnabled ||
        appMutedFromTray) {
      return;
    }
    final selfId = session?.userId ?? -1;
    final now = DateTime.now().toUtc();
    var sent = 0;
    for (final msg in incoming) {
      if (sent >= 5) break;
      if (msg.id <= 0 ||
          msg.sender.id == selfId ||
          _notifiedMessageIds.contains(msg.id)) {
        continue;
      }
      final created = DateTime.tryParse(msg.createdAt)?.toUtc();
      if (created != null && now.difference(created).inHours > 24) continue;
      Room? target;
      for (final r in rooms) {
        if (msg.roomId != null && r.id == msg.roomId) {
          target = r;
          break;
        }
      }
      if (target == null) continue;
      if (msg.id <= (_lastReadByChannel[target.id] ?? 0)) continue;
      final key = target.roomKey;
      final mode = target.mySettings.notifyMode;
      final mentionsMe =
          msg.mentionAll ||
          msg.mentionMe ||
          msg.mentionedUserIds.contains(selfId) ||
          (target.kind != 'dm' && msg.content.contains('@全体成员'));
      final muted =
          mode == 'mute' ||
          isRoomMuted(target) ||
          (mode == 'mention' && target.kind != 'dm' && !mentionsMe);
      if (muted) continue;
      final viewing = isRoomViewVisible && activeRoom?.roomKey == key;
      if (viewing) continue;
      _rememberNotified(msg.id);
      sent++;
      unawaited(
        _deliverLocalNotification(
          target: target,
          title: target.kind == 'dm' ? msg.sender.displayName : target.title,
          body: msg.content.isNotEmpty
              ? msg.content
              : '[文件] ${msg.attachment?.name ?? ''}',
        ),
      );
    }
  }

  void setWindowActive(bool active) {
    if (isWindowActive == active) return;
    isWindowActive = active;
    if (active) {
      onAppResumed();
    } else {
      _safeNotify();
    }
  }

  void onAppResumed() {
    isWindowActive = true;
    if (isRoomViewVisible) {
      scheduleMarkRead();
    }
    if (session == null || serverUrl == null) return;
    try {
      inbox.reconnectNow();
    } catch (_) {}
    unawaited(bootstrap(silent: true));
    unawaited(catchUpSync());
    unawaited(refreshActiveCalls());
  }

  void onWindowFocusChanged(bool focused) {
    setWindowActive(focused);
  }

  Future<void> catchUpSync() => _catchUp();

  Future<void> _catchUp() async {
    final running = _catchUpFuture;
    if (running != null) {
      _catchUpDirty = true;
      return running;
    }
    final future = _drainCatchUp();
    _catchUpFuture = future;
    try {
      await future;
    } finally {
      if (identical(_catchUpFuture, future)) _catchUpFuture = null;
    }
  }

  Future<void> _drainCatchUp() async {
    var guard = 0;
    do {
      _catchUpDirty = false;
      await _performCatchUp();
      guard++;
    } while (_catchUpDirty && session != null && guard < 5);
  }

  Future<void> _performCatchUp() async {
    if (session == null || serverUrl == null) return;
    if (!_cursorInitialized) {
      await bootstrap(silent: true);
      if (!_cursorInitialized) return;
    }

    var pages = 0;
    final caughtUp = <Message>[];
    try {
      while (session != null && pages < 200) {
        pages++;
        final query = <String, String>{
          'since': '${cursorState.cursor}',
          'limit': '100',
          if (cursorState.lastSyncTime != null &&
              cursorState.lastSyncTime!.isNotEmpty)
            'sinceTime': cursorState.lastSyncTime!,
        };
        final raw = await api.get('/api/sync', query: query);
        if (raw is! Map) break;
        final page = Map<String, dynamic>.from(raw);

        final snapshotRooms = _listOfMaps(page['rooms']);
        final kindByRoomId = <int, String>{for (final r in rooms) r.id: r.kind};
        for (final r in snapshotRooms) {
          final id = r['id'] is num ? (r['id'] as num).toInt() : 0;
          if (id > 0 && r['kind'] != null) kindByRoomId[id] = '${r['kind']}';
        }

        final affectedKeys = <String>{};
        final byRoomIncoming = <String, List<Message>>{};
        for (final mMap in _listOfMaps(page['messages'])) {
          final msg = Message.fromJson(mMap);
          final roomRaw = mMap['room'];
          final roomInfo = roomRaw is Map
              ? Map<String, dynamic>.from(roomRaw)
              : const <String, dynamic>{};
          final rid =
              msg.roomId ??
              (roomInfo['id'] is num
                  ? (roomInfo['id'] as num).toInt()
                  : null) ??
              0;
          if (rid <= 0) continue;
          final kind =
              roomInfo['kind']?.toString() ??
              mMap['kind']?.toString() ??
              kindByRoomId[rid] ??
              'public';
          final key = '$kind:$rid';
          byRoomIncoming.putIfAbsent(key, () => <Message>[]).add(msg);
          caughtUp.add(msg.copyWith(roomId: rid));
        }

        byRoomIncoming.forEach((key, msgs) {
          messagesByRoom[key] = mergeMessages(
            messagesByRoom[key] ?? const <Message>[],
            msgs,
          );
          affectedKeys.add(key);
        });

        final deletedIds = <int>{};
        for (final d
            in (page['deletedMessageIds'] is List
                ? page['deletedMessageIds'] as List
                : const <dynamic>[])) {
          if (d is num) {
            deletedIds.add(d.toInt());
          } else {
            final n = int.tryParse('$d');
            if (n != null) deletedIds.add(n);
          }
        }
        if (deletedIds.isNotEmpty) {
          for (final id in deletedIds) {
            _applyMessageDeleted(id);
          }
          for (final key in messagesByRoom.keys) {
            affectedKeys.add(key);
          }
          final url = serverUrl;
          if (url != null) {
            // Deleted ids arrive without room info: also drop them from the
            // persisted copies of rooms that are not loaded in memory.
            await cacheStore.removeMessagesByIds(
              url,
              deletedIds,
              userId: _cacheUserId,
              excludeRoomKeys: messagesByRoom.keys.toSet(),
            );
          }
        }

        final retentionCutoff = _parseRetentionCutoff(page['retentionCutoff']);
        if (retentionCutoff != null) {
          await _pruneLocalMessagesBefore(retentionCutoff);
        }

        if (serverUrl != null) {
          for (final key in affectedKeys) {
            final list = messagesByRoom[key];
            if (list != null) {
              await cacheStore.saveMessages(
                serverUrl!,
                key,
                list,
                userId: _cacheUserId,
              );
            }
          }
        }

        if (snapshotRooms.isNotEmpty) {
          final next = <String, Room>{for (final r in rooms) r.roomKey: r};
          for (final rawRoom in snapshotRooms) {
            final snap = Room.fromJson(rawRoom);
            final old = next[snap.roomKey];
            next[snap.roomKey] = old == null
                ? snap
                : old.copyWith(
                    name: snap.name,
                    description: snap.description,
                    avatarUrl: snap.avatarUrl,
                    otherUser: snap.otherUser,
                  );
          }
          rooms = next.values.toList();
          _sortRooms();
        }

        for (final read in _listOfMaps(page['reads'])) {
          final cid = read['channelId'];
          final lrm = read['lastReadMessageId'];
          if (cid is num) {
            final channelId = cid.toInt();
            final lastRead = lrm is num
                ? lrm.toInt()
                : int.tryParse('$lrm') ?? 0;
            final prev = _lastReadByChannel[channelId] ?? 0;
            _lastReadByChannel[channelId] = lastRead > prev ? lastRead : prev;
          }
        }

        cursorState.applySyncPage(page);
        if (serverUrl != null) {
          await cacheStore.setSyncCursor(
            serverUrl!,
            cursorState.cursor,
            userId: _cacheUserId,
          );
          await cacheStore.setLastSyncTime(
            serverUrl!,
            cursorState.lastSyncTime,
            userId: _cacheUserId,
          );
        }

        if (page['hasMore'] != true) break;
      }
      if (session != null) {
        await bootstrap(silent: true);
      }
      unawaited(_syncNativeNotificationPrefs());
      await _notifyCaughtUpMessages(caughtUp);
      _safeNotify();
    } on ApiException catch (e) {
      if (e.status == 401 && session != null) {
        await _expireSession();
      }
    } catch (_) {
      // Network hiccup: next WS ready / resume / rooms_changed will retry.
    }
  }

  // ---------------------------------------------------------------------------
  // 本地缓存统计与清理（设置页）
  // ---------------------------------------------------------------------------

  static DateTime? _parseRetentionCutoff(dynamic raw) {
    if (raw == null) return null;
    final text = '$raw'.trim();
    if (text.isEmpty) return null;
    return DateTime.tryParse(text);
  }

  static List<Message> _filterMessagesBefore(
    Iterable<Message> messages,
    DateTime cutoff,
  ) {
    return messages.where((m) {
      final created = DateTime.tryParse(m.createdAt);
      if (created == null) return true;
      return !created.isBefore(cutoff);
    }).toList();
  }

  static List<Message> _messagesNotBefore(
    List<Message> messages,
    DateTime? cutoff,
  ) {
    if (cutoff == null) return const <Message>[];
    return _filterMessagesBefore(messages, cutoff);
  }

  /// Drops in-memory and persisted messages older than [cutoff] (the server's
  /// retention window). Messages without a parseable timestamp are kept.
  /// Returns the number of in-memory messages removed.
  Future<int> _pruneLocalMessagesBefore(DateTime cutoff) async {
    final url = serverUrl;
    if (url == null || url.isEmpty) return 0;
    final userId = _cacheUserId;
    var removed = 0;
    final keys = messagesByRoom.keys.toList();
    for (final key in keys) {
      final list = messagesByRoom[key];
      if (list == null || list.isEmpty) continue;
      final kept = _filterMessagesBefore(list, cutoff);
      final drop = list.length - kept.length;
      if (drop <= 0) continue;
      removed += drop;
      messagesByRoom[key] = kept;
      final latest = latestMessageOf(kept);
      if (latest != null) {
        _updateRoomLastMessage(key, latest, sort: false);
      }
      if (kept.isEmpty) {
        _historyLoadedKeys.remove(key);
        await cacheStore.removeMessages(url, key, userId: userId);
      } else {
        await cacheStore.saveMessages(url, key, kept, userId: userId);
      }
    }
    // Rooms that are not loaded in memory right now (e.g. after a restart)
    // still need to respect the server retention window.
    await cacheStore.pruneMessagesBefore(
      url,
      cutoff.toUtc().toIso8601String(),
      userId: userId,
    );
    // Auto-cached media that predates the retention window can no longer be
    // referenced by any message still on the server. Explicit manual downloads
    // are intentionally kept until the user clears them.
    await LocalFilesCache.clearAutoFor(url, userId, cutoff: cutoff);
    if (removed > 0) _safeNotify();
    return removed;
  }

  Future<List<CachedRoomInfo>> getCachedRoomInfos() async {
    final url = serverUrl;
    final userId = _cacheUserId;
    if (url == null || url.isEmpty || userId <= 0) {
      return const <CachedRoomInfo>[];
    }
    return cacheStore.listCachedRooms(url, userId: userId);
  }

  Future<CacheUsageStats> getCacheStats() async {
    final url = serverUrl;
    final userId = _cacheUserId;
    final rooms = (url == null || url.isEmpty || userId <= 0)
        ? const <CachedRoomInfo>[]
        : await cacheStore.listCachedRooms(url, userId: userId);
    final files = (url == null || url.isEmpty || userId <= 0)
        ? const FileCacheStats()
        : await LocalFilesCache.statsFor(url, userId);
    final autoMedia = (url == null || url.isEmpty || userId <= 0)
        ? const AutoMediaCacheStats()
        : await LocalFilesCache.autoStatsFor(url, userId);
    return CacheUsageStats(
      messageCount: rooms.fold<int>(0, (sum, r) => sum + r.messageCount),
      roomCount: rooms.length,
      fileCount: files.fileCount,
      fileBytes: files.totalBytes,
      autoImageCount: autoMedia.images.fileCount,
      autoImageBytes: autoMedia.images.totalBytes,
      autoAudioCount: autoMedia.audio.fileCount,
      autoAudioBytes: autoMedia.audio.totalBytes,
    );
  }

  /// Clears the selected local cache categories for the signed-in account.
  /// - [messages]: chat history rows, optionally limited to [roomKeys].
  /// - [files]: downloaded attachment temp files.
  /// - [otherCache]: sync cursor / last sync time / bootstrap snapshot.
  /// When [allTime] is true everything in the selected categories is removed;
  /// otherwise only entries older than [beforeIso] are removed.
  /// Returns the number of cache entries removed (messages + temp files).
  Future<int> clearLocalCache({
    required bool messages,
    required bool files,
    required bool otherCache,
    bool autoImages = false,
    bool autoAudio = false,
    String? beforeIso,
    Set<String>? roomKeys,
    required bool allTime,
  }) async {
    final url = serverUrl;
    final userId = _cacheUserId;
    if (url == null || url.isEmpty || userId <= 0) return 0;
    DateTime? cutoff;
    if (!allTime) {
      cutoff = beforeIso == null ? null : DateTime.tryParse(beforeIso);
      // An invalid time range must never turn into "clear everything".
      if (cutoff == null) return 0;
    }
    final cutoffIso = cutoff?.toUtc().toIso8601String();
    var removedMessages = 0;
    var removedFiles = 0;

    if (messages) {
      var memoryRemoved = 0;
      final keys = messagesByRoom.keys.toList();
      for (final key in keys) {
        if (roomKeys != null && !roomKeys.contains(key)) continue;
        final list = messagesByRoom[key];
        if (list == null || list.isEmpty) continue;
        final kept = _messagesNotBefore(list, cutoff);
        final drop = list.length - kept.length;
        if (drop <= 0) continue;
        memoryRemoved += drop;
        messagesByRoom[key] = kept;
        if (kept.isEmpty) {
          _historyLoadedKeys.remove(key);
          if (activeRoom?.roomKey == key) hasMoreOlder = true;
        } else {
          final latest = latestMessageOf(kept);
          if (latest != null) _updateRoomLastMessage(key, latest, sort: false);
        }
      }
      final persistedRemoved = await cacheStore.clearMessagesFiltered(
        url,
        userId: userId,
        roomKeys: roomKeys,
        beforeIso: cutoffIso,
      );
      // Loaded rooms are persisted as well, so both counts overlap; persisted
      // rows additionally cover rooms never opened in this session.
      removedMessages = persistedRemoved > memoryRemoved
          ? persistedRemoved
          : memoryRemoved;
      if (memoryRemoved > 0) _safeNotify();
    }

    if (otherCache) {
      var skipOther = false;
      if (!allTime) {
        // Only clear sync metadata that predates the chosen cutoff; keep the
        // cursor/bootstrap intact when the last sync is newer.
        final lastSync = await cacheStore.getLastSyncTime(url, userId: userId);
        final parsed = lastSync == null ? null : DateTime.tryParse(lastSync);
        if (parsed != null && !parsed.isBefore(cutoff!)) {
          skipOther = true;
        }
      }
      if (!skipOther) {
        await cacheStore.clearOtherCache(url, userId: userId);
        cursorState = SyncCursorState();
        _cursorInitialized = false;
        _cursorMetaLoaded = false;
        _etag = null;
      }
    }

    if (files) {
      removedFiles += await LocalFilesCache.clearFor(
        url,
        userId,
        cutoff: cutoff,
      );
    }
    if (autoImages) {
      removedFiles += await LocalFilesCache.clearAutoFor(
        url,
        userId,
        kind: AutoMediaKind.image,
        cutoff: cutoff,
      );
    }
    if (autoAudio) {
      removedFiles += await LocalFilesCache.clearAutoFor(
        url,
        userId,
        kind: AutoMediaKind.audio,
        cutoff: cutoff,
      );
    }

    _safeNotify();
    return removedMessages + removedFiles;
  }
}
