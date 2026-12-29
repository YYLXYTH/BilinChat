import 'package:tonechat_client/src/core/api_client.dart';
import 'package:tonechat_client/src/core/call_media.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  group('CallJoinInfo', () {
    test('flattenIceServers 拆平多 URL 并保留 username/credential', () {
      final list = CallJoinInfo.flattenIceServers(<dynamic>[
        <String, dynamic>{
          'urls': <String>['stun:stun1.example.com:3478', 'turn:turn.example.com:3478'],
          'username': 'u',
          'credential': 'c',
        },
      ]);
      expect(list.length, 2);
      expect(list[0]['urls'], 'stun:stun1.example.com:3478');
      expect(list[0]['username'], 'u');
      expect(list[1]['urls'], 'turn:turn.example.com:3478');
      expect(list[1]['credential'], 'c');
    });

    test('空 urls 回退默认 STUN', () {
      final list = CallJoinInfo.flattenIceServers(null);
      expect(list.single['urls'], isNotEmpty);
    });

    test('fromResponse 解析 generation 与 call，缺 generation 抛 FormatException', () {
      final info = CallJoinInfo.fromResponse(<String, dynamic>{
        'generation': 'gen-abcdef12',
        'ownUserId': 7,
        'ownName': '小明',
        'call': <String, dynamic>{'id': 10, 'kind': 'video'},
        'iceServers': <dynamic>[],
      });
      expect(info.generation, 'gen-abcdef12');
      expect(info.ownUserId, 7);
      expect(info.call['kind'], 'video');

      expect(() => CallJoinInfo.fromResponse(<String, dynamic>{}),
          throwsA(isA<FormatException>()));
    });
  });

  group('FakeCallMediaService', () {
    test('start / toggle / stop 状态流转与本地采集状态正确同步', () async {
      final svc = FakeCallMediaService();
      var notified = 0;
      svc.addListener(() => notified++);
      final join = CallJoinInfo.fromResponse(<String, dynamic>{
        'generation': 'gen-12345678',
        'ownUserId': 1,
        'ownName': '我',
        'participants': <dynamic>[
          <String, dynamic>{'userId': 1, 'name': '我', 'isCreator': true},
        ],
      });
      await svc.start(10, join, callKind: 'voice');
      expect(svc.state.phase, CallMediaPhase.connected);
      expect(svc.state.micOn, true);
      expect(svc.state.participants.single.isLocal, true);

      await svc.toggleMic();
      expect(svc.state.micOn, false);
      await svc.toggleCamera();
      expect(svc.state.cameraOn, true);
      await svc.toggleScreenShare(sourceId: 'screen:1');
      expect(svc.state.screenOn, true);

      await svc.stop(notifyServer: true);
      expect(svc.state.phase, CallMediaPhase.idle);
      expect(svc.calls, contains('stop:notify'));
      expect(notified, greaterThan(0));
    });

    test('CallMediaState.copyWith 支持 clearError 和 primaryScreenTile 优先级', () {
      final err = CallMediaState.failed(1, '网络错误');
      expect(err.hasError, isTrue);
      final cleared = err.copyWith(phase: CallMediaPhase.connected, clearError: true);
      expect(cleared.error, isNull);
      expect(cleared.phase, CallMediaPhase.connected);

      const tiles = CallMediaState(
        videos: <CallVideoTile>[
          CallVideoTile(key: 'local-screen', userId: 1, name: '我', role: 'screen', isLocal: true),
          CallVideoTile(key: 'remote-screen', userId: 2, name: '他', role: 'screen'),
        ],
      );
      expect(tiles.primaryScreenTile?.key, 'remote-screen');
    });
  });

  group('ApiClient SFU routes', () {
    test('SFU 方法调用对应 /sfu/* 路由并发送 generation', () async {
      final seen = <String>[];
      final bodies = <String>[];
      final client = ApiClient(
        baseUrl: 'http://test.local',
        token: 'tok',
        httpClient: _FakeHttpClient(seen, bodies),
      );
      await client.callSfuJoin(10);
      await client.callSfuPublish(
        10,
        generation: 'g12345678',
        sessionDescription: <String, dynamic>{'type': 'offer', 'sdp': 'v=0'},
        tracks: <Map<String, dynamic>>[
          <String, dynamic>{'kind': 'audio', 'role': 'mic', 'mid': '0'},
        ],
      );
      await client.callSfuUnpublish(10, generation: 'g12345678', publicationId: 'pub1');
      await client.callSfuSync(10, generation: 'g12345678');
      await client.callSfuRenegotiate(
        10,
        generation: 'g12345678',
        sessionDescription: <String, dynamic>{'type': 'answer', 'sdp': 'v=0'},
      );
      await client.callSfuLeave(10, generation: 'g12345678');
      expect(seen, <String>[
        '/api/calls/10/sfu/join',
        '/api/calls/10/sfu/publish',
        '/api/calls/10/sfu/unpublish',
        '/api/calls/10/sfu/sync',
        '/api/calls/10/sfu/renegotiate',
        '/api/calls/10/sfu/leave',
      ]);
      expect(bodies[1], contains('g12345678'));
      expect(bodies[5], contains('g12345678'));
    });
  });
}

class _FakeHttpClient extends http.BaseClient {
  _FakeHttpClient(this.paths, this.bodies);
  final List<String> paths;
  final List<String> bodies;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = request as http.Request;
    paths.add(request.url.path);
    bodies.add(req.body);
    final body = request.url.path.endsWith('/join')
        ? '{"generation":"g12345678","ownUserId":1,"ownName":"me","iceServers":[]}'
        : '{"ok":true,"revision":1,"publications":[]}';
    return http.StreamedResponse(
      Stream<List<int>>.value(body.codeUnits),
      200,
      headers: <String, String>{'content-type': 'application/json'},
    );
  }
}
