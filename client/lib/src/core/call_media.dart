import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'api_client.dart';

/// 原生通话媒体阶段（不使用 WebView / 浏览器）。
enum CallMediaPhase {
  idle,
  connecting,
  connected,
  reconnecting,
  error,
  statusOnly,
  ended,
}

@immutable
class CallParticipantMedia {
  const CallParticipantMedia({
    required this.userId,
    required this.name,
    this.isCreator = false,
    this.isLocal = false,
    this.micOn = false,
    this.cameraOn = false,
    this.screenOn = false,
  });

  final int userId;
  final String name;
  final bool isCreator;
  final bool isLocal;
  final bool micOn;
  final bool cameraOn;
  final bool screenOn;
}

@immutable
class CallVideoTile {
  const CallVideoTile({
    required this.key,
    required this.userId,
    required this.name,
    required this.role,
    this.isLocal = false,
    this.renderer,
    this.hasTrack = false,
  });

  /// 本地：`'local-camera'`；远端：`pubId`。
  final String key;
  final int userId;
  final String name;

  /// `'camera'` 或 `'screen'`。
  final String role;
  final bool isLocal;
  final RTCVideoRenderer? renderer;
  final bool hasTrack;

  bool get isScreen => role == 'screen';
}

@immutable
class CallScreenSource {
  const CallScreenSource({
    required this.id,
    required this.name,
    required this.isScreen,
    this.thumbnail,
  });

  final String id;
  final String name;
  final bool isScreen;
  final Uint8List? thumbnail;
}

@immutable
class CallMediaState {
  const CallMediaState({
    this.phase = CallMediaPhase.idle,
    this.callId = 0,
    this.callKind = 'voice',
    this.error,
    this.mediaErrors = const <String, String>{},
    this.micOn = false,
    this.cameraOn = false,
    this.screenOn = false,
    this.micBusy = false,
    this.cameraBusy = false,
    this.screenBusy = false,
    this.speakerMuted = false,
    this.attempt = 0,
    this.participants = const <CallParticipantMedia>[],
    this.videos = const <CallVideoTile>[],
  });

  static const CallMediaState idle = CallMediaState();

  final CallMediaPhase phase;
  final int callId;
  final String callKind;
  final String? error;

  /// role（`'mic' | 'camera' | 'screen'`）→ 非致命采集/发布错误提示。
  final Map<String, String> mediaErrors;
  final bool micOn;
  final bool cameraOn;
  final bool screenOn;
  final bool micBusy;
  final bool cameraBusy;
  final bool screenBusy;

  /// 本地扬声器静音（仅调节本机播放音量，不影响其它人）。
  final bool speakerMuted;
  final int attempt;
  final List<CallParticipantMedia> participants;
  final List<CallVideoTile> videos;

  bool get isStatusOnly => phase == CallMediaPhase.statusOnly;
  bool get isBusy => phase == CallMediaPhase.connecting;
  bool get hasError => phase == CallMediaPhase.error && (error ?? '').isNotEmpty;

  /// 主舞台屏幕共享 tile（远端屏幕优先，其次本地屏幕）。
  CallVideoTile? get primaryScreenTile {
    for (final v in videos) {
      if (v.isScreen && !v.isLocal) return v;
    }
    for (final v in videos) {
      if (v.isScreen) return v;
    }
    return null;
  }

  CallMediaState copyWith({
    CallMediaPhase? phase,
    int? callId,
    String? callKind,
    String? error,
    bool clearError = false,
    Map<String, String>? mediaErrors,
    bool? micOn,
    bool? cameraOn,
    bool? screenOn,
    bool? micBusy,
    bool? cameraBusy,
    bool? screenBusy,
    bool? speakerMuted,
    int? attempt,
    List<CallParticipantMedia>? participants,
    List<CallVideoTile>? videos,
  }) {
    return CallMediaState(
      phase: phase ?? this.phase,
      callId: callId ?? this.callId,
      callKind: callKind ?? this.callKind,
      error: clearError ? null : (error ?? this.error),
      mediaErrors: mediaErrors ?? this.mediaErrors,
      micOn: micOn ?? this.micOn,
      cameraOn: cameraOn ?? this.cameraOn,
      screenOn: screenOn ?? this.screenOn,
      micBusy: micBusy ?? this.micBusy,
      cameraBusy: cameraBusy ?? this.cameraBusy,
      screenBusy: screenBusy ?? this.screenBusy,
      speakerMuted: speakerMuted ?? this.speakerMuted,
      attempt: attempt ?? this.attempt,
      participants: participants ?? this.participants,
      videos: videos ?? this.videos,
    );
  }

  static CallMediaState failed(
    int callId,
    String message, {
    int attempt = 1,
  }) {
    return CallMediaState(
      phase: CallMediaPhase.error,
      callId: callId,
      error: message.trim().isEmpty ? '通话连接失败，请重试' : message.trim(),
      attempt: attempt,
    );
  }
}

/// `POST /api/calls/:id/sfu/join` 响应的解析结果。
class CallJoinInfo {
  const CallJoinInfo({
    required this.generation,
    required this.ownUserId,
    required this.ownName,
    required this.iceServers,
    this.call = const <String, dynamic>{},
    this.participants = const <Map<String, dynamic>>[],
    this.publications = const <Map<String, dynamic>>[],
    this.subscriptions = const <Map<String, dynamic>>[],
  });

  final String generation;
  final int ownUserId;
  final String ownName;
  final Map<String, dynamic> call;
  final List<Map<String, dynamic>> participants;
  final List<Map<String, dynamic>> publications;
  final List<Map<String, dynamic>> subscriptions;

  /// 已按单 URL 拆平的 ICE servers（flutter_webrtc Windows 每条只取一个 URI）。
  final List<Map<String, dynamic>> iceServers;

  static int _toInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse('$v') ?? 0);

  static List<Map<String, dynamic>> _mapList(dynamic v) => v is List
      ? v
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList(growable: false)
      : const <Map<String, dynamic>>[];

  /// 将 `{urls: [...], username?, credential?}` 拆平为每条单 URL 条目。
  static List<Map<String, dynamic>> flattenIceServers(dynamic raw) {
    final out = <Map<String, dynamic>>[];
    if (raw is! List) {
      return <Map<String, dynamic>>[
        {'urls': 'stun:stun.cloudflare.com:3478'},
      ];
    }
    for (final item in raw) {
      if (item is! Map) continue;
      final urlsRaw = item['urls'];
      final urls = <String>[
        if (urlsRaw is String) urlsRaw,
        if (urlsRaw is List)
          ...urlsRaw.whereType<String>(),
      ];
      for (final url in urls) {
        final u = url.trim();
        if (u.isEmpty) continue;
        out.add(<String, dynamic>{
          'urls': u,
          if (item['username'] != null) 'username': '${item['username']}',
          if (item['credential'] != null) 'credential': '${item['credential']}',
        });
      }
    }
    if (out.isEmpty) {
      out.add(<String, dynamic>{'urls': 'stun:stun.cloudflare.com:3478'});
    }
    return out;
  }

  factory CallJoinInfo.fromResponse(Map<String, dynamic> res) {
    final generation = res['generation']?.toString() ?? '';
    if (generation.isEmpty) {
      throw const FormatException('join 响应缺少 generation');
    }
    final ice = res['iceServers'];
    return CallJoinInfo(
      generation: generation,
      ownUserId: _toInt(res['ownUserId']),
      ownName: res['ownName']?.toString() ?? '',
      call: res['call'] is Map
          ? Map<String, dynamic>.from(res['call'] as Map)
          : const <String, dynamic>{},
      participants: _mapList(res['participants']),
      publications: _mapList(res['publications']),
      subscriptions: _mapList(res['subscriptions']),
      iceServers: flattenIceServers(ice),
    );
  }
}

/// SFU 接口抽象，便于测试注入。
abstract class CallSfuApi {
  Future<Map<String, dynamic>> callSfuJoin(int callId);
  Future<Map<String, dynamic>> callSfuPublish(
    int callId, {
    required String generation,
    required Map<String, dynamic> sessionDescription,
    required List<Map<String, dynamic>> tracks,
  });
  Future<Map<String, dynamic>> callSfuUnpublish(
    int callId, {
    required String generation,
    required String publicationId,
  });
  Future<Map<String, dynamic>> callSfuSync(
    int callId, {
    required String generation,
  });
  Future<Map<String, dynamic>> callSfuRenegotiate(
    int callId, {
    required String generation,
    required Map<String, dynamic> sessionDescription,
  });
  Future<Map<String, dynamic>> callSfuLeave(
    int callId, {
    String? generation,
  });
}

/// 原生通话媒体服务抽象。
abstract class CallMediaService extends ChangeNotifier {
  CallMediaState get state;

  /// 服务内部重新 join 成功后回调最新 call 与 generation（供 controller 同步 token）。
  void Function(Map<String, dynamic> call, String generation)? onSessionUpdated;

  Future<void> start(
    int callId,
    CallJoinInfo join, {
    String callKind = 'voice',
  });

  Future<void> retry();
  void markStatusOnly(int callId);
  Future<void> toggleMic();
  Future<void> toggleCamera();
  Future<void> toggleScreenShare({String? sourceId});
  Future<List<CallScreenSource>> listScreenSources();
  Future<void> setSpeakerMuted(bool muted);

  /// 停止并立即释放麦克风、摄像头、屏幕采集、PeerConnection 与渲染器。
  /// 必须同步先停止本地采集（不可等待网络请求完成后再停）。
  Future<void> stop({bool notifyServer = true});
}

/// 基于 flutter_webrtc + Cloudflare Realtime SFU 的原生媒体实现。
class NativeCallMediaService extends CallMediaService {
  NativeCallMediaService(this._apiProvider);

  final CallSfuApi Function() _apiProvider;

  CallMediaState _state = CallMediaState.idle;
  @override
  CallMediaState get state => _state;

  CallSfuApi get _api => _apiProvider();

  int _epoch = 0;
  int _callId = 0;
  String _callKind = 'voice';
  String _generation = '';
  int _ownUserId = 0;
  String _ownName = '';

  RTCPeerConnection? _producerPc;
  RTCPeerConnection? _consumerPc;

  Timer? _syncTimer;
  bool _syncInFlight = false;
  bool _renegotiating = false;
  Future<void> _publishQueue = Future<void>.value();
  int _attempt = 0;
  int _autoReconnectCount = 0;
  DateTime _lastAutoReconnectAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _autoReconnecting = false;

  final Map<String, MediaStreamTrack> _localTracks = <String, MediaStreamTrack>{};
  final Map<String, MediaStream> _localStreams = <String, MediaStream>{};
  final Map<String, RTCRtpTransceiver> _localTransceivers =
      <String, RTCRtpTransceiver>{};
  final Map<String, String> _localPubIds = <String, String>{};

  RTCVideoRenderer? _localRenderer;
  MediaStream? _localPreviewStream;

  final Map<String, Map<String, dynamic>> _publicationsById =
      <String, Map<String, dynamic>>{};
  final Map<String, String> _pubIdByMid = <String, String>{};
  final Map<String, MediaStreamTrack> _remoteTracksByMid =
      <String, MediaStreamTrack>{};

  // 远端每个 publication 对应独立的本地包装 stream + renderer，保证轨道精确绑定。
  final Map<String, RTCVideoRenderer> _remoteRenderers =
      <String, RTCVideoRenderer>{};
  final Map<String, MediaStream> _remoteStreams = <String, MediaStream>{};
  final Map<String, MediaStreamTrack> _remoteTrackByPub =
      <String, MediaStreamTrack>{};
  final Map<String, MediaStreamTrack> _remoteAudioTracks =
      <String, MediaStreamTrack>{};
  RTCVideoRenderer? _localScreenRenderer;
  MediaStream? _localScreenPreviewStream;

  List<Map<String, dynamic>> _rawParticipants = const <Map<String, dynamic>>[];
  bool _disposedService = false;

  void _emit(CallMediaState next) {
    if (_disposedService) return;
    _state = next;
    notifyListeners();
  }

  Future<T> _enqueuePublish<T>(Future<T> Function() op) {
    final completer = Completer<T>();
    _publishQueue = _publishQueue.then((_) async {
      try {
        completer.complete(await op());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  static bool _isCallGone(Object e) {
    if (e is ApiException) {
      return e.code == 'CALL_ENDED' ||
          e.code == 'NOT_FOUND' ||
          e.status == 404 ||
          (e.status == 409 && e.code != 'TRACK_ALREADY_PUBLISHED' && e.code != 'SFU_SESSION_STALE');
    }
    return false;
  }

  static String _errText(Object e) => e is ApiException ? e.message : '$e';

  @override
  Future<void> start(
    int callId,
    CallJoinInfo join, {
    String callKind = 'voice',
    bool micInitiallyOn = true,
    bool cameraInitiallyOn = true,
    bool screenInitiallyOn = true,
    bool resetReconnectBudget = true,
  }) async {
    if (resetReconnectBudget) _autoReconnectCount = 0;
    final myEpoch = ++_epoch;
    _attempt += 1;
    await _teardownMedia(notifyServer: false, keepState: true);
    if (myEpoch != _epoch || _disposedService) return;

    _callId = callId;
    _callKind = callKind;
    _generation = join.generation;
    _ownUserId = join.ownUserId;
    _ownName = join.ownName;
    _rawParticipants = join.participants;
    _rememberPublications(join.publications);
    _rememberSubscriptions(join.subscriptions);

    _emit(CallMediaState(
      phase: CallMediaPhase.connecting,
      callId: callId,
      callKind: callKind,
      attempt: _attempt,
      participants: _buildParticipants(
        join.participants,
        join.publications,
      ),
    ));

    try {
      await _setupPeerConnections(join.iceServers, myEpoch);
      if (!_isCurrent(myEpoch, callId)) return;

      // 后台立即开始订阅轮询（远端画面/声音不等本地采集完成）。
      _startSyncTimer(myEpoch);
      unawaited(_syncOnce(myEpoch));

      // 根据通话类型尝试开启初始本地媒体；单项失败不阻塞加入房间。
      if (micInitiallyOn) {
        await _enableMicInternal(myEpoch);
      }
      if (!_isCurrent(myEpoch, callId)) return;
      if (cameraInitiallyOn && callKind == 'video') {
        await _enableCameraInternal(myEpoch);
      }
      if (!_isCurrent(myEpoch, callId)) return;
      if (screenInitiallyOn && callKind == 'screen') {
        await _enableScreenInternal(myEpoch, null);
      }
      if (!_isCurrent(myEpoch, callId)) return;

      _rebuildRemoteTiles();
      _emit(_state.copyWith(
        phase: CallMediaPhase.connected,
        clearError: true,
        participants: _buildParticipants(_rawParticipants, _allPublications),
      ));
    } on ApiException catch (e) {
      if (!_isCurrent(myEpoch, callId)) return;
      if (_isCallGone(e)) {
        await _teardownMedia(notifyServer: false, keepState: true);
        if (_isCurrent(myEpoch, callId)) {
          _emit(CallMediaState(
            phase: CallMediaPhase.ended,
            callId: callId,
            callKind: callKind,
            error: e.message,
          ));
        }
        return;
      }
      if (e.status == 503 && e.code == 'CALL_NOT_CONFIGURED') {
        await _teardownMedia(notifyServer: false, keepState: true);
        if (_isCurrent(myEpoch, callId)) {
          _emit(CallMediaState(
            phase: CallMediaPhase.statusOnly,
            callId: callId,
            callKind: callKind,
          ));
        }
        return;
      }
      await _teardownMedia(notifyServer: true, keepState: true);
      if (_isCurrent(myEpoch, callId)) {
        _emit(CallMediaState.failed(callId, _errText(e), attempt: _attempt)
            .copyWith(callKind: callKind));
      }
    } catch (e) {
      if (!_isCurrent(myEpoch, callId)) return;
      await _teardownMedia(notifyServer: true, keepState: true);
      if (_isCurrent(myEpoch, callId)) {
        _emit(CallMediaState.failed(callId, '通话连接失败：${_errText(e)}',
            attempt: _attempt).copyWith(callKind: callKind));
      }
    }
  }

  bool _isCurrent(int myEpoch, int callId) =>
      !_disposedService &&
      myEpoch == _epoch &&
      callId == _callId &&
      _generation.isNotEmpty;

  Future<void> _setupPeerConnections(
    List<Map<String, dynamic>> iceServers,
    int myEpoch,
  ) async {
    final config = <String, dynamic>{
      'iceServers': iceServers,
      'bundlePolicy': 'max-bundle',
      'sdpSemantics': 'unified-plan',
    };
    final producer = await createPeerConnection(config);
    final consumer = await createPeerConnection(config);
    if (myEpoch != _epoch || _disposedService) {
      await producer.close();
      await producer.dispose();
      await consumer.close();
      await consumer.dispose();
      return;
    }
    _producerPc = producer;
    _consumerPc = consumer;

    consumer.onTrack = (RTCTrackEvent event) {
      unawaited(_handleRemoteTrack(event, myEpoch));
    };
    consumer.onRemoveTrack = (MediaStream stream, MediaStreamTrack track) {
      _removeRemoteTrack(track);
    };
    consumer.onConnectionState = (RTCPeerConnectionState state) {
      if (myEpoch != _epoch) return;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _handleConnectionDegraded('媒体连接断开，正在等待重连…');
      }
    };
    producer.onConnectionState = (RTCPeerConnectionState state) {
      if (myEpoch != _epoch) return;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _handleConnectionDegraded('媒体上行连接异常');
      }
    };
  }

  void _handleConnectionDegraded(String message) {
    if (_disposedService || _callId <= 0) return;
    final phase = _state.phase;
    if (phase != CallMediaPhase.connected &&
        phase != CallMediaPhase.reconnecting) {
      return;
    }
    if (phase == CallMediaPhase.connected) {
      _emit(_state.copyWith(
        phase: CallMediaPhase.reconnecting,
        error: message,
      ));
    }
    // 媒体通道已 failed：不能只显示“正在等待重连”干等，直接走自动重连恢复。
    unawaited(_autoReconnectSession());
  }

  Future<void> _waitForIceComplete(RTCPeerConnection pc) async {
    // 必须等 ICE 收集真正完成（host/srflx/relay 候选全部写入 SDP）再发送，
    // 否则只带第一个候选就发布，走 TURN 中继的网络会偶发连不上。
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (DateTime.now().isBefore(deadline)) {
      if (pc.iceGatheringState ==
          RTCIceGatheringState.RTCIceGatheringStateComplete) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
  }

  Future<String> _midForTrack(RTCPeerConnection pc, MediaStreamTrack track) async {
    final transceivers = await pc.getTransceivers();
    for (final t in transceivers) {
      if (t.sender.track?.id != null && t.sender.track?.id == track.id) {
        return t.mid;
      }
    }
    throw StateError('未找到已发布轨道对应的 transceiver mid');
  }

  // ---------------------------------------------------------------------------
  // Local capture + publish
  // ---------------------------------------------------------------------------

  static Map<String, dynamic> get _audioConstraints => const <String, dynamic>{
        'echoCancellation': true,
        'noiseSuppression': true,
        'autoGainControl': true,
      };

  static Map<String, dynamic> get _videoConstraints => const <String, dynamic>{
        'width': <String, int>{'ideal': 1280},
        'height': <String, int>{'ideal': 720},
        'frameRate': <String, int>{'ideal': 30},
      };

  Future<void> _enableMicInternal(int myEpoch) async {
    if (!_isCurrent(myEpoch, _callId) || _localTracks.containsKey('mic')) return;
    _emit(_state.copyWith(micBusy: true));
    try {
      final stream = await navigator.mediaDevices
          .getUserMedia(<String, dynamic>{'audio': _audioConstraints, 'video': false});
      if (myEpoch != _epoch || _disposedService) {
        await _disposeCapturedStream(stream, stopTracks: true);
        return;
      }
      final track = stream.getAudioTracks().isNotEmpty
          ? stream.getAudioTracks().first
          : null;
      if (track == null) {
        await _disposeCapturedStream(stream, stopTracks: true);
        throw StateError('未获取到麦克风轨道');
      }
      _localStreams['mic'] = stream;
      await _publishTrack(
        myEpoch: myEpoch,
        role: 'mic',
        kind: 'audio',
        track: track,
      );
      if (!_isCurrent(myEpoch, _callId)) return;
      track.onEnded = () {
        if (_isCurrent(myEpoch, _callId)) {
          unawaited(_disableRole('mic'));
        }
      };
      _clearMediaError('mic');
      _emit(_state.copyWith(micOn: true, micBusy: false));
    } catch (e) {
      if (myEpoch != _epoch) return;
      await _cleanupRoleCapture('mic');
      _emit(_state.copyWith(
        micOn: false,
        micBusy: false,
        mediaErrors: <String, String>{
          ..._state.mediaErrors,
          'mic': '麦克风开启失败：${_errText(e)}',
        },
      ));
      _handleFatalIfNeeded(e, myEpoch);
    }
  }

  Future<void> _enableCameraInternal(int myEpoch) async {
    if (!_isCurrent(myEpoch, _callId) || _localTracks.containsKey('camera')) {
      return;
    }
    _emit(_state.copyWith(cameraBusy: true));
    MediaStream? stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'video': _videoConstraints,
        'audio': false,
      });
      if (myEpoch != _epoch || _disposedService) {
        await _disposeCapturedStream(stream, stopTracks: true);
        return;
      }
      final track = stream.getVideoTracks().isNotEmpty
          ? stream.getVideoTracks().first
          : null;
      if (track == null) {
        await _disposeCapturedStream(stream, stopTracks: true);
        throw StateError('未获取到摄像头轨道');
      }
      _localStreams['camera'] = stream;
      await _publishTrack(
        myEpoch: myEpoch,
        role: 'camera',
        kind: 'video',
        track: track,
      );
      if (!_isCurrent(myEpoch, _callId)) {
        await _cleanupRoleCapture('camera');
        return;
      }
      await _attachLocalPreview(track);
      track.onEnded = () {
        if (_isCurrent(myEpoch, _callId)) {
          unawaited(_disableRole('camera'));
        }
      };
      _clearMediaError('camera');
      _emit(_state.copyWith(cameraOn: true, cameraBusy: false));
    } catch (e) {
      if (myEpoch != _epoch) {
        if (stream != null) await _disposeCapturedStream(stream, stopTracks: true);
        return;
      }
      await _cleanupRoleCapture('camera');
      _emit(_state.copyWith(
        cameraOn: false,
        cameraBusy: false,
        mediaErrors: <String, String>{
          ..._state.mediaErrors,
          'camera': '摄像头开启失败：${_errText(e)}',
        },
      ));
      _handleFatalIfNeeded(e, myEpoch);
    }
  }

  Future<void> _enableScreenInternal(int myEpoch, String? sourceId) async {
    if (!_isCurrent(myEpoch, _callId) || _localTracks.containsKey('screen')) {
      return;
    }
    _emit(_state.copyWith(screenBusy: true));
    try {
      var id = sourceId;
      if (id == null || id.isEmpty) {
        final sources = await desktopCapturer.getSources(
          types: <SourceType>[SourceType.Screen, SourceType.Window],
          thumbnailSize: ThumbnailSize(320, 180),
        );
        if (sources.isEmpty) throw StateError('未找到可共享的屏幕或窗口');
        id = sources.first.id;
      }
      final stream = await navigator.mediaDevices.getDisplayMedia(
        <String, dynamic>{
          'video': <String, dynamic>{
            'deviceId': <String, dynamic>{'exact': id},
            'mandatory': <String, dynamic>{'frameRate': 30.0},
            'cursor': 'always',
          },
          // SFU 每个参与者 mic 角色唯一占用 audio，屏幕共享发布视频轨。
          'audio': false,
        },
      );
      if (myEpoch != _epoch || _disposedService) {
        await _disposeCapturedStream(stream, stopTracks: true);
        return;
      }
      final track = stream.getVideoTracks().isNotEmpty
          ? stream.getVideoTracks().first
          : null;
      if (track == null) {
        await _disposeCapturedStream(stream, stopTracks: true);
        throw StateError('未获取到屏幕共享轨道');
      }
      _localStreams['screen'] = stream;
      await _publishTrack(
        myEpoch: myEpoch,
        role: 'screen',
        kind: 'video',
        track: track,
      );
      if (!_isCurrent(myEpoch, _callId)) {
        await _cleanupRoleCapture('screen');
        return;
      }
      await _attachLocalScreenPreview(track);
      track.onEnded = () {
        if (_isCurrent(myEpoch, _callId)) {
          unawaited(_disableRole('screen'));
        }
      };
      _clearMediaError('screen');
      _emit(_state.copyWith(screenOn: true, screenBusy: false));
    } catch (e) {
      if (myEpoch != _epoch) return;
      await _cleanupRoleCapture('screen');
      _emit(_state.copyWith(
        screenOn: false,
        screenBusy: false,
        mediaErrors: <String, String>{
          ..._state.mediaErrors,
          'screen': '屏幕共享开启失败：${_errText(e)}',
        },
      ));
      _handleFatalIfNeeded(e, myEpoch);
    }
  }

  Future<void> _publishTrack({
    required int myEpoch,
    required String role,
    required String kind,
    required MediaStreamTrack track,
  }) async {
    await _enqueuePublish<void>(() async {
      if (!_isCurrent(myEpoch, _callId)) {
        throw StateError('通话已离开');
      }
      final pc = _producerPc;
      if (pc == null) throw StateError('发布连接未建立');

      _localTracks[role] = track;
      final transceiver = await pc.addTransceiver(
        track: track,
        kind: kind == 'audio'
            ? RTCRtpMediaType.RTCRtpMediaTypeAudio
            : RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendOnly),
      );
      _localTransceivers[role] = transceiver;

      try {
        final offer = await pc.createOffer(<String, dynamic>{});
        await pc.setLocalDescription(offer);
        await _waitForIceComplete(pc);
        final local = await pc.getLocalDescription() ?? offer;
        final mid = await _midForTrack(pc, track);
        if (!_isCurrent(myEpoch, _callId)) {
          throw StateError('通话已离开');
        }
        final res = await _api.callSfuPublish(
          _callId,
          generation: _generation,
          sessionDescription: <String, dynamic>{
            'type': 'offer',
            'sdp': local.sdp ?? offer.sdp ?? '',
          },
          tracks: <Map<String, dynamic>>[
            <String, dynamic>{'kind': kind, 'role': role, 'mid': mid},
          ],
        );
        if (!_isCurrent(myEpoch, _callId)) {
          throw StateError('通话已离开');
        }
        final answer = res['sessionDescription'];
        if (answer is! Map || answer['sdp'] == null) {
          throw StateError('发布应答缺少 SDP');
        }
        await pc.setRemoteDescription(
          RTCSessionDescription('${answer['sdp']}', 'answer'),
        );
        final pubs = res['publications'];
        if (pubs is List) {
          _rememberPublications(
            pubs.whereType<Map>().map(Map<String, dynamic>.from).toList(),
          );
        }
        final pub = _publicationsById.values.where(
          (p) => p['role'] == role && _asInt(p['userId']) == _ownUserId,
        );
        if (pub.isNotEmpty) {
          _localPubIds[role] = '${pub.first['id']}';
        }
      } catch (_) {
        _localTracks.remove(role);
        _localTransceivers.remove(role);
        try {
          final st = pc.signalingState;
          if (st == RTCSignalingState.RTCSignalingStateHaveLocalOffer) {
            await pc.setLocalDescription(RTCSessionDescription('', 'rollback'));
          }
        } catch (_) {}
        rethrow;
      }
    });
  }

  Future<void> _disableRole(String role) {
    return _enqueuePublish<void>(() async {
      final hadPub = _localPubIds.remove(role);
      final transceiver = _localTransceivers.remove(role);
      final track = _localTracks.remove(role);
      final stream = _localStreams.remove(role);

      // 1) 立即停止本地采集（不等待任何网络请求）。
      if (track != null) {
        track.enabled = false;
        try {
          await track.stop();
        } catch (_) {}
      }

      // 2) 关闭/停用 transceiver。
      if (transceiver != null) {
        try {
          await transceiver.stop();
        } catch (_) {}
      }

      // 3) 解绑本地预览并释放包装流。
      if (role == 'camera' && _localPreviewStream != null) {
        final preview = _localPreviewStream!;
        _localPreviewStream = null;
        try {
          if (track != null) {
            await preview.removeTrack(track, removeFromNative: true);
          }
          await preview.dispose();
        } catch (_) {}
        final r = _localRenderer;
        _localRenderer = null;
        if (r != null) {
          try {
            await r.setSrcObject(stream: null);
          } catch (_) {}
          await r.dispose();
        }
      }
      if (role == 'screen') {
        await _releaseLocalScreenPreview(track);
      }
      if (stream != null) {
        try {
          await stream.dispose();
        } catch (_) {}
      }

      // 4) 通知 SFU 关闭远端订阅（异步尽力而为，不阻塞本地释放）。
      final myEpoch = _epoch;
      if (hadPub != null && _generation.isNotEmpty) {
        try {
          await _api.callSfuUnpublish(
            _callId,
            generation: _generation,
            publicationId: hadPub,
          );
        } catch (e) {
          if (myEpoch == _epoch) _handleFatalIfNeeded(e, myEpoch);
        }
      }
      if (_disposedService) return;
      if (role == 'mic') {
        _emit(_state.copyWith(micOn: false, micBusy: false));
      } else if (role == 'camera') {
        _rebuildRemoteTiles();
        _emit(_state.copyWith(cameraOn: false, cameraBusy: false));
      } else if (role == 'screen') {
        _rebuildRemoteTiles();
        _emit(_state.copyWith(screenOn: false, screenBusy: false));
      }
    });
  }

  Future<void> _cleanupRoleCapture(String role) async {
    final track = _localTracks.remove(role);
    final transceiver = _localTransceivers.remove(role);
    final stream = _localStreams.remove(role);
    _localPubIds.remove(role);
    if (track != null) {
      try {
        await track.stop();
      } catch (_) {}
    }
    if (transceiver != null) {
      try {
        await transceiver.stop();
      } catch (_) {}
    }
    if (role == 'camera' && _localPreviewStream != null) {
      final preview = _localPreviewStream!;
      _localPreviewStream = null;
      try {
        if (track != null) await preview.removeTrack(track);
        await preview.dispose();
      } catch (_) {}
      final r = _localRenderer;
      _localRenderer = null;
      if (r != null) {
        try {
          await r.setSrcObject(stream: null);
        } catch (_) {}
        await r.dispose();
      }
    }
    if (role == 'screen') {
      await _releaseLocalScreenPreview(track);
    }
    if (stream != null) {
      try {
        await stream.dispose();
      } catch (_) {}
    }
  }

  Future<void> _attachLocalScreenPreview(MediaStreamTrack track) async {
    await _releaseLocalScreenPreview(null);
    final renderer = RTCVideoRenderer();
    await renderer.initialize();
    final preview = await createLocalMediaStream('local');
    await preview.addTrack(track);
    _localScreenPreviewStream = preview;
    _localScreenRenderer = renderer;
    await renderer.setSrcObject(stream: preview, trackId: track.id);
  }

  Future<void> _releaseLocalScreenPreview(MediaStreamTrack? track) async {
    final renderer = _localScreenRenderer;
    _localScreenRenderer = null;
    if (renderer != null) {
      try {
        await renderer.setSrcObject(stream: null);
      } catch (_) {}
      await renderer.dispose();
    }
    final preview = _localScreenPreviewStream;
    _localScreenPreviewStream = null;
    if (preview != null) {
      try {
        if (track != null) await preview.removeTrack(track);
        await preview.dispose();
      } catch (_) {}
    }
  }

  Future<void> _attachLocalPreview(MediaStreamTrack track) async {
    final oldStream = _localPreviewStream;
    _localPreviewStream = null;
    if (oldStream != null) {
      try {
        await oldStream.dispose();
      } catch (_) {}
    }
    final oldRenderer = _localRenderer;
    _localRenderer = null;
    if (oldRenderer != null) {
      try {
        await oldRenderer.setSrcObject(stream: null);
      } catch (_) {}
      await oldRenderer.dispose();
    }
    final renderer = RTCVideoRenderer();
    await renderer.initialize();
    final preview = await createLocalMediaStream('local');
    await preview.addTrack(track);
    _localPreviewStream = preview;
    _localRenderer = renderer;
    await renderer.setSrcObject(stream: preview, trackId: track.id);
    _rebuildRemoteTiles();
  }

  Future<void> _disposeCapturedStream(
    MediaStream stream, {
    bool stopTracks = true,
  }) async {
    final tracks = List<MediaStreamTrack>.from(stream.getTracks());
    if (stopTracks) {
      for (final t in tracks) {
        try {
          await t.stop();
        } catch (_) {}
      }
    }
    try {
      await stream.dispose();
    } catch (_) {}
  }

  void _clearMediaError(String role) {
    if (!_state.mediaErrors.containsKey(role)) return;
    final next = Map<String, String>.from(_state.mediaErrors)..remove(role);
    _emit(_state.copyWith(mediaErrors: next));
  }

  void _handleFatalIfNeeded(Object e, int myEpoch) {
    if (!_isCurrent(myEpoch, _callId)) return;
    if (_isCallGone(e)) {
      unawaited(stop(notifyServer: false).then((_) {
        if (!_disposedService) {
          _emit(CallMediaState(
            phase: CallMediaPhase.ended,
            callId: _callId,
            callKind: _callKind,
            error: _errText(e),
          ));
        }
      }));
      return;
    }
    if (e is ApiException && e.code == 'SFU_SESSION_STALE') {
      unawaited(_autoReconnectSession());
    }
  }

  // ---------------------------------------------------------------------------
  // Consumer sync & remote tracks
  // ---------------------------------------------------------------------------

  void _startSyncTimer(int myEpoch) {
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(const Duration(milliseconds: 1800), (_) {
      unawaited(_syncOnce(myEpoch));
    });
  }

  Future<void> _syncOnce(int myEpoch) async {
    if (_syncInFlight || !_isCurrent(myEpoch, _callId)) return;
    _syncInFlight = true;
    try {
      final res = await _api.callSfuSync(
        _callId,
        generation: _generation,
      );
      if (!_isCurrent(myEpoch, _callId)) return;

      final participants = res['participants'];
      if (participants is List) {
        _rawParticipants = participants
            .whereType<Map>()
            .map(Map<String, dynamic>.from)
            .toList(growable: false);
      }
      final pubs = res['publications'];
      if (pubs is List) {
        _publicationsById.clear();
        _rememberPublications(
          pubs.whereType<Map>().map(Map<String, dynamic>.from).toList(),
        );
      }
      final subs = res['subscriptions'];
      if (subs is List) {
        _pubIdByMid.clear();
        _rememberSubscriptions(
          subs.whereType<Map>().map(Map<String, dynamic>.from).toList(),
        );
      }
      _pruneStaleRemoteState();

      // 处理可能因事件顺序而先到达的轨道。
      for (final entry in _remoteTracksByMid.entries.toList()) {
        final pubId = _pubIdByMid[entry.key];
        if (pubId != null) {
          _bindRemoteTrack(pubId, entry.value);
        }
      }
      _rebuildRemoteTiles();
      _emit(_state.copyWith(
        participants: _buildParticipants(_rawParticipants, _allPublications),
        videos: _buildVideoTiles(),
      ));
      if (_state.phase == CallMediaPhase.reconnecting) {
        _emit(_state.copyWith(phase: CallMediaPhase.connected, clearError: true));
      }

      final offer = res['offer'];
      if (offer is Map && (offer['sdp']?.toString().isNotEmpty ?? false)) {
        await _handleConsumerOffer(
          Map<String, dynamic>.from(offer),
          myEpoch,
        );
      }
    } on ApiException catch (e) {
      if (!_isCurrent(myEpoch, _callId)) return;
      if (_isCallGone(e)) {
        await _teardownMedia(notifyServer: false, keepState: true);
        if (_isCurrent(myEpoch, _callId)) {
          _emit(CallMediaState(
            phase: CallMediaPhase.ended,
            callId: _callId,
            callKind: _callKind,
            error: e.message,
          ));
        }
        return;
      }
      if (e.code == 'SFU_SESSION_STALE') {
        unawaited(_autoReconnectSession());
      }
    } catch (_) {
      // 瞬时网络错误不打断媒体，下个周期继续 sync。
    } finally {
      _syncInFlight = false;
    }
  }

  Future<void> _handleConsumerOffer(
    Map<String, dynamic> offer,
    int myEpoch,
  ) async {
    if (_renegotiating || !_isCurrent(myEpoch, _callId)) return;
    _renegotiating = true;
    try {
      final pc = _consumerPc;
      if (pc == null) return;
      await pc.setRemoteDescription(
        RTCSessionDescription('${offer['sdp']}', 'offer'),
      );
      final answer = await pc.createAnswer(<String, dynamic>{});
      await pc.setLocalDescription(answer);
      await _waitForIceComplete(pc);
      if (!_isCurrent(myEpoch, _callId)) return;
      final local = await pc.getLocalDescription() ?? answer;
      await _api.callSfuRenegotiate(
        _callId,
        generation: _generation,
        sessionDescription: <String, dynamic>{
          'type': 'answer',
          'sdp': local.sdp ?? '',
        },
      );
    } catch (e) {
      if (_isCurrent(myEpoch, _callId)) {
        _handleFatalIfNeeded(e, myEpoch);
      }
    } finally {
      _renegotiating = false;
    }
  }

  Future<void> _handleRemoteTrack(RTCTrackEvent event, int myEpoch) async {
    if (myEpoch != _epoch || _disposedService) return;
    var mid = event.transceiver?.mid ?? '';
    if (mid.isEmpty && _consumerPc != null) {
      try {
        final transceivers = await _consumerPc!.getTransceivers();
        for (final t in transceivers) {
          if (t.receiver.track?.id == event.track.id) {
            mid = t.mid;
            break;
          }
        }
      } catch (_) {}
    }
    if (myEpoch != _epoch || _disposedService || mid.isEmpty) return;
    _remoteTracksByMid[mid] = event.track;
    final pubId = _pubIdByMid[mid];
    if (pubId != null) {
      await _bindRemoteTrack(pubId, event.track);
    }
  }

  Future<void> _bindRemoteTrack(
    String pubId,
    MediaStreamTrack track,
  ) async {
    final pub = _publicationsById[pubId];
    if (pub == null || _asInt(pub['userId']) == _ownUserId) return;
    final role = pub['role']?.toString() ?? '';
    if (role == 'mic') {
      _remoteAudioTracks[pubId] = track;
      try {
        await Helper.setVolume(_state.speakerMuted ? 0.0 : 1.0, track);
      } catch (_) {}
      _emit(_state.copyWith());
      return;
    }
    if (role != 'camera' && role != 'screen') return;

    final previousTrack = _remoteTrackByPub[pubId];
    if (previousTrack == track && _remoteRenderers.containsKey(pubId)) return;

    if (previousTrack != null) {
      final oldStream = _remoteStreams.remove(pubId);
      if (oldStream != null) {
        try {
          await oldStream.removeTrack(previousTrack);
        } catch (_) {}
      }
    }

    var stream = _remoteStreams[pubId];
    stream ??= await createLocalMediaStream('local');
    _remoteStreams[pubId] = stream;
    final hasTrack = stream.getTracks().any((t) => t.id == track.id);
    if (!hasTrack) {
      await stream.addTrack(track);
    }
    _remoteTrackByPub[pubId] = track;

    var renderer = _remoteRenderers[pubId];
    if (renderer == null) {
      renderer = RTCVideoRenderer();
      await renderer.initialize();
      _remoteRenderers[pubId] = renderer;
    }
    try {
      await renderer.setSrcObject(stream: stream, trackId: track.id);
    } catch (_) {}

    track.onEnded = () {
      _removeRemoteTrack(track);
      _rebuildRemoteTiles();
      _emit(_state.copyWith());
    };
    _rebuildRemoteTiles();
    if (_state.phase == CallMediaPhase.connected) {
      _emit(_state.copyWith(videos: _buildVideoTiles()));
    }
  }

  void _removeRemoteTrack(MediaStreamTrack track) {
    _remoteTracksByMid.removeWhere((_, t) => t.id == track.id);
    for (final entry in _remoteTrackByPub.entries.toList()) {
      if (entry.value.id == track.id) {
        _remoteTrackByPub.remove(entry.key);
        final stream = _remoteStreams.remove(entry.key);
        if (stream != null) {
          unawaited(stream.removeTrack(track).catchError((Object _) {}));
        }
        final renderer = _remoteRenderers.remove(entry.key);
        if (renderer != null) {
          unawaited(() async { try { await renderer.setSrcObject(stream: null); } catch (_) {} await renderer.dispose(); }());
        }
      }
    }
    _remoteAudioTracks.removeWhere((_, t) => t.id == track.id);
  }

  void _pruneStaleRemoteState() {
    final validPubIds = _pubIdByMid.values.toSet();
    for (final pubId in _remoteTrackByPub.keys.toList()) {
      if (!validPubIds.contains(pubId) ||
          !_publicationsById.containsKey(pubId)) {
        final track = _remoteTrackByPub.remove(pubId);
        final stream = _remoteStreams.remove(pubId);
        if (stream != null) {
          unawaited(stream.dispose().catchError((Object _) {}));
        }
        final renderer = _remoteRenderers.remove(pubId);
        if (renderer != null) {
          unawaited(() async {
            try {
              await renderer.setSrcObject(stream: null);
            } catch (_) {}
            await renderer.dispose();
          }());
        }
        if (track != null) {
          _remoteTracksByMid.removeWhere((_, t) => t.id == track.id);
        }
      }
    }
    for (final mid in _remoteTracksByMid.keys.toList()) {
      if (_pubIdByMid[mid] != null) continue;
      // 保留短暂未映射 mid 等下一轮 sync 映射；若 publication 已不存在则丢弃。
    }
    final validAudioIds = _pubIdByMid.entries
        .where((e) => _publicationsById[e.value]?['role'] == 'mic')
        .map((e) => e.value)
        .toSet();
    _remoteAudioTracks.removeWhere((pubId, _) => !validAudioIds.contains(pubId));
    for (final pubId in _remoteAudioTracks.keys) {
      final t = _remoteAudioTracks[pubId];
      if (t != null) {
        Helper.setVolume(_state.speakerMuted ? 0.0 : 1.0, t).catchError((_) {});
      }
    }
  }

  List<Map<String, dynamic>> get _allPublications => _publicationsById.values.toList(growable: false);

  void _rememberPublications(List<Map<String, dynamic>> pubs) {
    for (final p in pubs) {
      final id = p['id']?.toString() ?? '';
      if (id.isNotEmpty) _publicationsById[id] = p;
    }
  }

  void _rememberSubscriptions(List<Map<String, dynamic>> subs) {
    for (final s in subs) {
      final pubId = s['pubId']?.toString() ?? '';
      final mid = s['mid']?.toString() ?? '';
      if (pubId.isNotEmpty && mid.isNotEmpty) {
        _pubIdByMid[mid] = pubId;
      }
    }
  }

  static int _asInt(dynamic v) =>
      v is num ? v.toInt() : (int.tryParse('$v') ?? 0);

  void _rebuildRemoteTiles() {
    // 无操作辅助：tile 列表由 _buildVideoTiles 派生。
  }

  List<CallVideoTile> _buildVideoTiles() {
    final tiles = <CallVideoTile>[];
    final localCamTrack = _localTracks['camera'];
    if (_state.cameraOn && _localRenderer != null && localCamTrack != null) {
      tiles.add(CallVideoTile(
        key: 'local-camera',
        userId: _ownUserId,
        name: _ownName.isEmpty ? '我' : _ownName,
        role: 'camera',
        isLocal: true,
        renderer: _localRenderer,
        hasTrack: true,
      ));
    }

    if (_state.screenOn &&
        _localScreenRenderer != null &&
        _localTracks['screen'] != null) {
      tiles.add(CallVideoTile(
        key: 'local-screen',
        userId: _ownUserId,
        name: _ownName.isEmpty ? '我' : _ownName,
        role: 'screen',
        isLocal: true,
        renderer: _localScreenRenderer,
        hasTrack: true,
      ));
    }

    final remotePubs = _publicationsById.values
        .where((p) => _asInt(p['userId']) != _ownUserId)
        .toList()
      ..sort((a, b) {
        final ar = a['role'] == 'screen' ? 0 : 1;
        final br = b['role'] == 'screen' ? 0 : 1;
        if (ar != br) return ar - br;
        return _asInt(a['userId']).compareTo(_asInt(b['userId']));
      });
    for (final pub in remotePubs) {
      final pubId = '${pub['id']}';
      final role = pub['role']?.toString() ?? '';
      if (role != 'camera' && role != 'screen') continue;
      final renderer = _remoteRenderers[pubId];
      final track = _remoteTrackByPub[pubId];
      final uid = _asInt(pub['userId']);
      final name = _nameForUser(uid, fallback: '成员 $uid');
      tiles.add(CallVideoTile(
        key: pubId,
        userId: uid,
        name: name,
        role: role,
        renderer: renderer,
        hasTrack: renderer != null && track != null,
      ));
    }
    return tiles;
  }

  String _nameForUser(int userId, {String fallback = ''}) {
    if (userId == _ownUserId && _ownName.isNotEmpty) return _ownName;
    for (final p in _rawParticipants) {
      if (_asInt(p['userId']) == userId) {
        final n = p['name']?.toString() ?? '';
        if (n.isNotEmpty) return n;
      }
    }
    return fallback.isNotEmpty ? fallback : '用户 $userId';
  }

  List<CallParticipantMedia> _buildParticipants(
    List<Map<String, dynamic>> rawParticipants,
    List<Map<String, dynamic>> pubs,
  ) {
    if (rawParticipants.isEmpty && _ownUserId > 0) {
      return <CallParticipantMedia>[
        CallParticipantMedia(
          userId: _ownUserId,
          name: _ownName.isEmpty ? '我' : _ownName,
          isLocal: true,
          micOn: _state.micOn,
          cameraOn: _state.cameraOn,
          screenOn: _state.screenOn,
        ),
      ];
    }
    final rows = <CallParticipantMedia>[];
    for (final p in rawParticipants) {
      final uid = _asInt(p['userId']);
      final isLocal = uid == _ownUserId;
      final userPubs = pubs.where((pub) => _asInt(pub['userId']) == uid).toList();
      final hasRemoteMic = isLocal
          ? _state.micOn
          : (userPubs.any((pub) => pub['role'] == 'mic') &&
              _remoteAudioTracks.keys.any((id) => userPubs.any((pub) => '${pub['id']}' == id)));
      rows.add(CallParticipantMedia(
        userId: uid,
        name: isLocal && _ownName.isNotEmpty
            ? _ownName
            : (p['name']?.toString().isNotEmpty ?? false)
                ? '${p['name']}'
                : _nameForUser(uid),
        isCreator: p['isCreator'] == true,
        isLocal: isLocal,
        micOn: isLocal ? _state.micOn : (hasRemoteMic || userPubs.any((pub) => pub['role'] == 'mic')),
        cameraOn: isLocal ? _state.cameraOn : userPubs.any((pub) => pub['role'] == 'camera'),
        screenOn: isLocal ? _state.screenOn : userPubs.any((pub) => pub['role'] == 'screen'),
      ));
    }
    return rows;
  }

  // ---------------------------------------------------------------------------
  // Public controls
  // ---------------------------------------------------------------------------

  @override
  Future<void> toggleMic() async {
    if (_state.micBusy) return;
    if (_state.micOn) {
      await _disableRole('mic');
    } else if (_state.phase == CallMediaPhase.connected ||
        _state.phase == CallMediaPhase.reconnecting) {
      await _enableMicInternal(_epoch);
    }
  }

  @override
  Future<void> toggleCamera() async {
    if (_state.cameraBusy) return;
    if (_state.cameraOn) {
      await _disableRole('camera');
    } else if (_state.phase == CallMediaPhase.connected ||
        _state.phase == CallMediaPhase.reconnecting) {
      await _enableCameraInternal(_epoch);
    }
  }

  @override
  Future<void> toggleScreenShare({String? sourceId}) async {
    if (_state.screenBusy) return;
    if (_state.screenOn) {
      await _disableRole('screen');
    } else if (_state.phase == CallMediaPhase.connected ||
        _state.phase == CallMediaPhase.reconnecting) {
      await _enableScreenInternal(_epoch, sourceId);
    }
  }

  @override
  Future<List<CallScreenSource>> listScreenSources() async {
    try {
      final sources = await desktopCapturer.getSources(
        types: <SourceType>[SourceType.Screen, SourceType.Window],
        thumbnailSize: ThumbnailSize(320, 180),
      );
      return <CallScreenSource>[
        for (final s in sources)
          CallScreenSource(
            id: s.id,
            name: s.name.isEmpty ? '未命名源' : s.name,
            isScreen: s.type == SourceType.Screen,
            thumbnail: s.thumbnail,
          ),
      ];
    } catch (_) {
      return const <CallScreenSource>[];
    }
  }

  @override
  Future<void> setSpeakerMuted(bool muted) async {
    _emit(_state.copyWith(speakerMuted: muted));
    for (final track in _remoteAudioTracks.values) {
      try {
        await Helper.setVolume(muted ? 0.0 : 1.0, track);
      } catch (_) {}
    }
  }

  @override
  void markStatusOnly(int callId) {
    _epoch++;
    _generation = '';
    unawaited(_teardownMedia(notifyServer: false, keepState: true));
    _callId = callId;
    _emit(CallMediaState(phase: CallMediaPhase.statusOnly, callId: callId));
  }

  Future<void> _autoReconnectSession() async {
    if (_autoReconnecting || _disposedService || _callId <= 0) return;
    final now = DateTime.now();
    // Reset budget if we have been stable for over 30s.
    if (now.difference(_lastAutoReconnectAt).inSeconds > 30) {
      _autoReconnectCount = 0;
    }
    if (_autoReconnectCount >= 3) {
      _emit(CallMediaState.failed(
        _callId,
        '媒体连接中断，点击重试恢复通话',
        attempt: _attempt,
      ).copyWith(callKind: _callKind));
      return;
    }
    final callId = _callId;
    final micWasOn = _state.micOn || _localTracks.containsKey('mic');
    final camWasOn = _state.cameraOn || _localTracks.containsKey('camera');
    final screenWasOn = _state.screenOn || _localTracks.containsKey('screen');
    final kind = screenWasOn ? 'screen' : (camWasOn ? 'video' : _callKind);

    _autoReconnecting = true;
    try {
      while (!_disposedService &&
          _callId == callId &&
          _autoReconnectCount < 3) {
        _autoReconnectCount += 1;
        _lastAutoReconnectAt = DateTime.now();
        _emit(_state.copyWith(
          phase: CallMediaPhase.reconnecting,
          error: '媒体连接中断，正在自动恢复连接…',
        ));
        try {
          await _teardownMedia(notifyServer: true, keepState: true);
          await Future<void>.delayed(const Duration(seconds: 1));
          if (_disposedService || _callId != callId) return;
          final body = await _api.callSfuJoin(callId);
          if (_disposedService || _callId != callId) return;
          final join = CallJoinInfo.fromResponse(body);
          await start(
            callId,
            join,
            callKind: kind,
            micInitiallyOn: micWasOn,
            cameraInitiallyOn: camWasOn && kind != 'screen',
            // 重连后不静默恢复屏幕共享，由用户重新选择共享源。
            screenInitiallyOn: false,
            resetReconnectBudget: false,
          );
          if (_disposedService || _callId != callId) return;
          if (_state.phase == CallMediaPhase.connected) {
            _autoReconnectCount = 0;
            return;
          }
          if (_state.phase == CallMediaPhase.ended ||
              _state.phase == CallMediaPhase.statusOnly) {
            return;
          }
        } on ApiException catch (e) {
          if (_isCallGone(e)) {
            if (!_disposedService) {
              _emit(CallMediaState(
                phase: CallMediaPhase.ended,
                callId: callId,
                callKind: kind,
                error: e.message,
              ));
            }
            return;
          }
        } catch (_) {
          // 单次恢复失败，继续预算内的下一次重试。
        }
        if (_autoReconnectCount < 3) {
          _emit(_state.copyWith(
            phase: CallMediaPhase.reconnecting,
            error: '媒体连接中断，正在自动恢复连接…',
          ));
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      }
      if (!_disposedService &&
          _callId == callId &&
          _state.phase != CallMediaPhase.ended &&
          _state.phase != CallMediaPhase.connected) {
        _emit(CallMediaState.failed(
          callId,
          '自动恢复连接失败，请点击重试',
          attempt: _attempt,
        ).copyWith(callKind: kind));
      }
    } finally {
      _autoReconnecting = false;
    }
  }

  @override
  Future<void> retry() async {
    final callId = _callId > 0 ? _callId : _state.callId;
    if (callId <= 0) return;
    final myEpoch = ++_epoch;
    _attempt += 1;
    _emit(_state.copyWith(
      phase: CallMediaPhase.connecting,
      callId: callId,
      clearError: true,
      attempt: _attempt,
    ));
    await _teardownMedia(notifyServer: true, keepState: true);
    if (myEpoch != _epoch || _disposedService) return;
    try {
      final body = await _api.callSfuJoin(callId);
      if (myEpoch != _epoch || _disposedService) return;
      final join = CallJoinInfo.fromResponse(body);
      final kind = join.call['kind']?.toString() ?? _callKind;
      if (join.call.isNotEmpty) {
        onSessionUpdated?.call(join.call, join.generation);
      }
      await start(callId, join, callKind: kind);
    } on ApiException catch (e) {
      if (myEpoch != _epoch || _disposedService) return;
      if (_isCallGone(e)) {
        _emit(CallMediaState(
          phase: CallMediaPhase.ended,
          callId: callId,
          error: e.message,
          attempt: _attempt,
        ));
      } else if (e.status == 503 && e.code == 'CALL_NOT_CONFIGURED') {
        _emit(CallMediaState(
          phase: CallMediaPhase.statusOnly,
          callId: callId,
          attempt: _attempt,
        ));
      } else {
        _emit(CallMediaState.failed(callId, e.message, attempt: _attempt)
            .copyWith(callKind: _callKind));
      }
    } catch (e) {
      if (myEpoch != _epoch || _disposedService) return;
      _emit(CallMediaState.failed(
        callId,
        '重新连接失败：${_errText(e)}',
        attempt: _attempt,
      ).copyWith(callKind: _callKind));
    }
  }

  @override
  Future<void> stop({bool notifyServer = true}) async {
    _epoch++;
    final callId = _callId > 0 ? _callId : _state.callId;
    final gen = _generation;
    await _teardownMedia(notifyServer: false, keepState: true);
    _callId = 0;
    _generation = '';
    _emit(CallMediaState.idle);
    if (notifyServer && callId > 0) {
      try {
        await _api
            .callSfuLeave(callId, generation: gen.isEmpty ? null : gen)
            .timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
  }

  Future<void> _teardownMedia({
    required bool notifyServer,
    required bool keepState,
  }) async {
    _syncTimer?.cancel();
    _syncTimer = null;
    _syncInFlight = false;
    _renegotiating = false;
    final callId = _callId;
    final gen = _generation;

    // 1. 同步立即停止所有本地采集 track。
    final localTracks = List<MediaStreamTrack>.from(_localTracks.values);
    _localTracks.clear();
    for (final t in localTracks) {
      try {
        t.onEnded = null;
        t.enabled = false;
      } catch (_) {}
      try {
        await t.stop();
      } catch (_) {}
    }

    // 2. 关闭两个 PeerConnection（释放发送端与采集器引用）。
    final producer = _producerPc;
    final consumer = _consumerPc;
    _producerPc = null;
    _consumerPc = null;
    for (final pc in <RTCPeerConnection>[?producer, ?consumer]) {
      try {
        await pc.close();
      } catch (_) {}
      try {
        await pc.dispose();
      } catch (_) {}
    }

    // 3. 释放所有流包装与渲染器。
    for (final s in _localStreams.values.toList()) {
      try {
        await s.dispose();
      } catch (_) {}
    }
    _localStreams.clear();
    if (_localPreviewStream != null) {
      try {
        await _localPreviewStream!.dispose();
      } catch (_) {}
      _localPreviewStream = null;
    }
    if (_localRenderer != null) {
      try {
        await _localRenderer!.setSrcObject(stream: null);
      } catch (_) {}
      try {
        await _localRenderer!.dispose();
      } catch (_) {}
      _localRenderer = null;
    }
    if (_localScreenRenderer != null) {
      try {
        await _localScreenRenderer!.setSrcObject(stream: null);
      } catch (_) {}
      try {
        await _localScreenRenderer!.dispose();
      } catch (_) {}
      _localScreenRenderer = null;
    }
    if (_localScreenPreviewStream != null) {
      try {
        await _localScreenPreviewStream!.dispose();
      } catch (_) {}
      _localScreenPreviewStream = null;
    }
    for (final r in _remoteRenderers.values.toList()) {
      try {
        await r.setSrcObject(stream: null);
      } catch (_) {}
      try {
        await r.dispose();
      } catch (_) {}
    }
    _remoteRenderers.clear();
    for (final s in _remoteStreams.values.toList()) {
      try {
        await s.dispose();
      } catch (_) {}
    }
    _remoteStreams.clear();
    _remoteTrackByPub.clear();
    _remoteAudioTracks.clear();
    _remoteTracksByMid.clear();
    _pubIdByMid.clear();
    _publicationsById.clear();
    _localTransceivers.clear();
    _localPubIds.clear();

    if (notifyServer && callId > 0) {
      unawaited(() async {
        try {
          await _api
              .callSfuLeave(callId, generation: gen.isEmpty ? null : gen)
              .timeout(const Duration(seconds: 4));
        } catch (_) {}
      }());
    }
  }

  @override
  void dispose() {
    _disposedService = true;
    // 同步先停采集，保证调用方无需 await 也不会继续采集。
    for (final t in _localTracks.values) {
      try {
        t.enabled = false;
      } catch (_) {}
      try {
        t.stop();
      } catch (_) {}
    }
    _localTracks.clear();
    unawaited(stop(notifyServer: false));
    super.dispose();
  }
}

/// 测试用 Fake 媒体服务（不触碰真实摄像头/麦克风/PeerConnection）。
class FakeCallMediaService extends CallMediaService {
  FakeCallMediaService({CallMediaState initial = CallMediaState.idle}) : _state = initial;

  CallMediaState _state;
  @override
  CallMediaState get state => _state;

  final List<String> calls = <String>[];
  CallJoinInfo? lastJoin;
  int lastStartCallId = 0;

  void emit(CallMediaState next) {
    _state = next;
    notifyListeners();
  }

  @override
  Future<void> start(
    int callId,
    CallJoinInfo join, {
    String callKind = 'voice',
  }) async {
    calls.add('start:$callId');
    lastStartCallId = callId;
    lastJoin = join;
    _state = CallMediaState(
      phase: CallMediaPhase.connected,
      callId: callId,
      callKind: callKind,
      micOn: true,
      attempt: _state.attempt + 1,
      participants: join.participants
          .map((p) => CallParticipantMedia(
                userId: p['userId'] is num ? (p['userId'] as num).toInt() : int.tryParse('${p['userId']}') ?? 0,
                name: '${p['name'] ?? ''}',
                isCreator: p['isCreator'] == true,
                isLocal: p['userId'].toString() == join.ownUserId.toString(),
              ))
          .toList(),
    );
    notifyListeners();
  }

  @override
  void markStatusOnly(int callId) {
    calls.add('statusOnly:$callId');
    _state = CallMediaState(phase: CallMediaPhase.statusOnly, callId: callId);
    notifyListeners();
  }

  @override
  Future<void> retry() async {
    calls.add('retry');
    _state = _state.copyWith(phase: CallMediaPhase.connected, clearError: true);
    notifyListeners();
  }

  @override
  Future<void> toggleMic() async {
    calls.add('toggleMic');
    _state = _state.copyWith(micOn: !_state.micOn);
    notifyListeners();
  }

  @override
  Future<void> toggleCamera() async {
    calls.add('toggleCamera');
    _state = _state.copyWith(cameraOn: !_state.cameraOn);
    notifyListeners();
  }

  @override
  Future<void> toggleScreenShare({String? sourceId}) async {
    calls.add('toggleScreen:${sourceId ?? ''}');
    _state = _state.copyWith(screenOn: !_state.screenOn);
    notifyListeners();
  }

  @override
  Future<List<CallScreenSource>> listScreenSources() async => const <CallScreenSource>[
        CallScreenSource(id: 'screen:1', name: '整个屏幕', isScreen: true),
      ];

  @override
  Future<void> setSpeakerMuted(bool muted) async {
    _state = _state.copyWith(speakerMuted: muted);
    notifyListeners();
  }

  @override
  Future<void> stop({bool notifyServer = true}) async {
    calls.add('stop:${notifyServer ? 'notify' : 'silent'}');
    _state = CallMediaState.idle;
    notifyListeners();
  }
}
