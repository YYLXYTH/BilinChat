import 'dart:async';
import 'dart:convert';

import 'package:edgechat_client/src/core/api_client.dart';
import 'package:edgechat_client/src/core/call_media.dart';
import 'package:edgechat_client/src/core/models.dart';
import 'package:edgechat_client/src/state/app_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: <String, String>{'content-type': 'application/json'},
    );

Map<String, dynamic> _call({
  int id = 10,
  String status = 'active',
  int createdBy = 2,
  String kind = 'voice',
  String channelKind = 'public',
  int channelId = 5,
  List<Map<String, dynamic>>? participants,
}) =>
    <String, dynamic>{
      'id': id,
      'kind': kind,
      'status': status,
      'channelId': channelId,
      'channelKind': channelKind,
      'createdBy': createdBy,
      'creatorName': '发起人',
      'participants': participants ??
          <Map<String, dynamic>>[
            <String, dynamic>{'userId': createdBy, 'role': 'creator'},
          ],
    };

Map<String, dynamic> _event(String name, Map<String, dynamic> payload) =>
    <String, dynamic>{'type': 'event', 'event': name, ...payload};

class _Harness {
  _Harness(this.controller, this.requests);

  final AppController controller;
  final List<String> requests;
  Future<http.Response> Function(http.Request req)? tokenResponder;

  AppController get c => controller;
}

_Harness _make({
  int userId = 1,
  bool isAdmin = false,
  required Future<http.Response> Function(http.Request req, int index) handler,
}) {
  final requests = <String>[];
  var index = 0;
  late final _Harness harness;
  final client = MockClient((req) async {
    requests.add('${req.method} ${req.url.path}');
    final responder = harness.tokenResponder;
    if (responder != null &&
        req.method == 'POST' &&
        RegExp(r'^/api/calls/\d+/sfu/join$').hasMatch(req.url.path)) {
      return responder(req);
    }
    final i = index++;
    return handler(req, i);
  });
  final c = AppController(callMediaService: FakeCallMediaService());
  c.debugSetSession(
    SessionInfo(
      token: 'tok',
      userId: userId,
      username: 'user$userId',
      displayName: '用户$userId',
      isAdmin: isAdmin,
    ),
  );
  c.debugSetApi(
    ApiClient(baseUrl: 'http://test.local', token: 'tok', httpClient: client),
  );
  harness = _Harness(c, requests);
  return harness;
}

Future<void> _joinViaToken(
  _Harness h, {
  required Map<String, dynamic> call,
  String token = 'auth-token',
  String status = 'active',
}) async {
  h.tokenResponder = (req) async => _json(<String, dynamic>{
        'call': _call(
          id: call['id'] as int,
          createdBy: call['createdBy'] as int,
          status: status,
          kind: call['kind'] as String? ?? 'voice',
          channelKind: call['channelKind'] as String? ?? 'public',
          channelId: call['channelId'] as int? ?? 5,
        ),
        'generation': token,
      });
  await h.c.joinCall(call);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  group('终态与乱序', () {
    test('每房间只接受更大的 call.id，ended 记墓碑且拒绝同 id 复活', () async {
      final h = _make(handler: (req, i) async => _json(<String, dynamic>{}));
      final c = h.c;

      await c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 10)}),
      );
      expect(c.activeCallForRoom('public', 5)?['id'], 10);

      // 同房间更小 id 的 active 事件被忽略。
      await c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 9)}),
      );
      expect(c.activeCallForRoom('public', 5)?['id'], 10);

      // 旧 id 的 ended 事件不能结束新通话。
      await c.debugHandleCallEvent(
        'call_ended',
        _event('call_ended', {
          'callId': 9,
          'room': {'id': 5, 'kind': 'public'},
        }),
      );
      expect(c.activeCallForRoom('public', 5)?['id'], 10);

      // ended 终态：移除并记墓碑。
      await c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 10, status: 'ended')}),
      );
      expect(c.activeCallForRoom('public', 5), isNull);
      expect(c.debugEndedCallIds, contains(10));

      // 同 id 迟到 active 事件必须被忽略。
      await c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 10)}),
      );
      expect(c.activeCallForRoom('public', 5), isNull);

      // 更高 id 的新通话可以开始，旧通话的迟到 ended 不影响它。
      await c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 11)}),
      );
      expect(c.activeCallForRoom('public', 5)?['id'], 11);
      await c.debugHandleCallEvent(
        'call_ended',
        _event('call_ended', {
          'callId': 10,
          'room': {'id': 5, 'kind': 'public'},
        }),
      );
      expect(c.activeCallForRoom('public', 5)?['id'], 11);

      // 另一个房间独立（id 10 已是全局墓碑，不能再被其它房间的 active 复用）。
      await c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 10, channelId: 6)}),
      );
      expect(c.activeCallForRoom('public', 6), isNull);
      await c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 12, channelId: 6)}),
      );
      expect(c.activeCallForRoom('public', 6)?['id'], 12);
      expect(c.activeCallForRoom('public', 5)?['id'], 11);
      c.dispose();
    });

    test('call_state ended / call_ended 关闭匹配浮层并清空 token', () async {
      final h = _make(handler: (req, i) async => _json(<String, dynamic>{}));
      final c = h.c;
      final call = _call(id: 10, createdBy: 2);
      await c.debugHandleCallEvent('call_state', _event('call_state', {'call': call}));
      await _joinViaToken(h, call: call);
      expect(c.inCallOverlay, true);
      expect(c.currentCallToken, 'auth-token');

      await c.debugHandleCallEvent(
        'call_ended',
        _event('call_ended', {
          'callId': 10,
          'room': {'id': 5, 'kind': 'public'},
        }),
      );
      expect(c.inCallOverlay, false);
      expect(c.currentCall, isNull);
      expect(c.currentCallToken, isNull);
      expect(c.activeCallForRoom('public', 5), isNull);
      c.dispose();
    });
  });

  group('joinCall /sfu/join 终态与迟到响应', () {
    test('409 CALL_ENDED 移除通话、关闭匹配浮层并记墓碑', () async {
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/sfu/join') {
          return _json(<String, dynamic>{'error': '通话已结束', 'code': 'CALL_ENDED'}, 409);
        }
        return _json(<String, dynamic>{});
      });
      final c = h.c;
      await c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 10)}),
      );
      final res = await c.joinCall(_call(id: 10));
      expect(res, isNull);
      expect(c.inCallOverlay, false);
      expect(c.currentCall, isNull);
      expect(c.activeCallForRoom('public', 5), isNull);
      expect(c.debugEndedCallIds, contains(10));
      expect(c.lastError, isNotNull);
      c.dispose();
    });

    test('404 NOT_FOUND 与非 active 的 token 响应都按终态清理', () async {
      final notFound = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/sfu/join') {
          return _json(<String, dynamic>{'error': '通话不存在', 'code': 'NOT_FOUND'}, 404);
        }
        return _json(<String, dynamic>{});
      });
      await notFound.c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 10)}),
      );
      expect(await notFound.c.joinCall(_call(id: 10)), isNull);
      expect(notFound.c.activeCallForRoom('public', 5), isNull);
      expect(notFound.c.debugEndedCallIds, contains(10));
      notFound.c.dispose();

      final ended = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/12/sfu/join') {
          return _json(<String, dynamic>{
            'call': _call(id: 12, status: 'ended', createdBy: 1),
            'generation': 'late-token',
          });
        }
        return _json(<String, dynamic>{});
      });
      await ended.c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 12, createdBy: 1)}),
      );
      expect(await ended.c.joinCall(_call(id: 12, createdBy: 1)), isNull);
      expect(ended.c.inCallOverlay, false);
      expect(ended.c.currentCall, isNull);
      expect(ended.c.currentCallToken, isNull);
      expect(ended.c.activeCallForRoom('public', 5), isNull);
      expect(ended.c.debugEndedCallIds, contains(12));
      ended.c.dispose();
    });

    test('等待 /sfu/join 期间收到 call_ended，迟到成功响应不得打开浮层', () async {
      final gate = Completer<http.Response>();
      final seen = Completer<void>();
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/sfu/join') {
          seen.complete();
          return gate.future;
        }
        return _json(<String, dynamic>{});
      });
      final c = h.c;
      final call = _call(id: 10);
      await c.debugHandleCallEvent('call_state', _event('call_state', {'call': call}));

      final joining = c.joinCall(call);
      await seen.future;
      expect(c.callActionBusy, true);

      await c.debugHandleCallEvent(
        'call_ended',
        _event('call_ended', {
          'callId': 10,
          'room': {'id': 5, 'kind': 'public'},
        }),
      );
      gate.complete(_json(<String, dynamic>{
        'call': _call(id: 10, createdBy: 1),
        'generation': 'late-token',
      }));
      final res = await joining;
      expect(res, isNull);
      expect(c.inCallOverlay, false);
      expect(c.currentCall, isNull);
      expect(c.currentCallToken, isNull);
      expect(c.activeCallForRoom('public', 5), isNull);
      expect(c.callActionBusy, false);
      c.dispose();
    });

    test('等待 /sfu/join 期间切换账号（logout），旧账号迟到响应被忽略', () async {
      final gate = Completer<http.Response>();
      final seen = Completer<void>();
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/sfu/join') {
          seen.complete();
          return gate.future;
        }
        return _json(<String, dynamic>{});
      });
      final c = h.c;
      final call = _call(id: 10);
      await c.debugHandleCallEvent('call_state', _event('call_state', {'call': call}));
      final joining = c.joinCall(call);
      await seen.future;

      await c.logout();
      c.debugSetSession(
        const SessionInfo(token: 'tok2', userId: 3, username: 'u3', displayName: '丙'),
      );
      gate.complete(_json(<String, dynamic>{
        'call': _call(id: 10, createdBy: 1),
        'generation': 'old-account-token',
      }));
      expect(await joining, isNull);
      expect(c.inCallOverlay, false);
      expect(c.currentCall, isNull);
      expect(c.currentCallToken, isNull);
      expect(c.activeCalls, isEmpty);
      c.dispose();
    });

    test('仅 503 CALL_NOT_CONFIGURED 诚实降级为仅状态/无媒体；其他 503 报错可重试', () async {
      final degrade = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/sfu/join') {
          return _json(<String, dynamic>{
            'error': '通话服务尚未配置',
            'code': 'CALL_NOT_CONFIGURED',
          }, 503);
        }
        return _json(<String, dynamic>{});
      });
      await degrade.c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 10)}),
      );
      final merged = await degrade.c.joinCall(_call(id: 10));
      expect(merged, isNotNull);
      expect(degrade.c.inCallOverlay, true);
      expect(degrade.c.currentCallToken, isNull);
      expect(degrade.c.activeCallForRoom('public', 5)?['id'], 10);
      degrade.c.dispose();

      for (final entry in <String, int>{
        'CALL_MEDIA_UNAVAILABLE': 503,
        'CALL_MEDIA_ERROR': 502,
        '': 503,
      }.entries) {
        final h = _make(handler: (req, i) async {
          if (req.url.path == '/api/calls/10/sfu/join') {
            return _json(<String, dynamic>{
              'error': '通话媒体服务暂不可用',
              'code': entry.key,
            }, entry.value);
          }
          return _json(<String, dynamic>{});
        });
        await h.c.debugHandleCallEvent(
          'call_state',
          _event('call_state', {'call': _call(id: 10)}),
        );
        final res = await h.c.joinCall(_call(id: 10));
        expect(res, isNull, reason: '${entry.key}/${entry.value}');
        expect(h.c.inCallOverlay, false);
        expect(h.c.lastError, isNotNull);
        expect(h.c.activeCallForRoom('public', 5)?['id'], 10);
        h.c.dispose();
      }
    });

    test('startCall 在 CALL_NOT_CONFIGURED 时只打开仅状态浮层', () async {
      final h = _make(handler: (req, i) async {
        if (req.method == 'POST' && req.url.path == '/api/calls') {
          return _json(<String, dynamic>{'call': _call(id: 10, createdBy: 1)}, 201);
        }
        if (req.url.path == '/api/calls/10/sfu/join') {
          return _json(<String, dynamic>{
            'error': '通话服务尚未配置',
            'code': 'CALL_NOT_CONFIGURED',
          }, 503);
        }
        return _json(<String, dynamic>{});
      });
      const room = Room(id: 5, kind: 'public', name: '测试群');
      final res = await h.c.startCall(room, 'voice', <int>[2]);
      expect(res, isNotNull);
      expect(h.c.inCallOverlay, true);
      expect(h.c.currentCall?['id'], 10);
      expect(h.c.currentCallToken, isNull);
      expect(h.c.callActionBusy, false);
      h.c.dispose();
    });
  });

  group('挂断：主叫/管理员结束，普通成员只本地离开', () {
    test('主叫挂断调用 /end 并移除通话，无错误提示', () async {
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/end') {
          return _json(<String, dynamic>{
            'call': _call(id: 10, status: 'ended', createdBy: 1),
          });
        }
        return _json(<String, dynamic>{});
      });
      final call = _call(id: 10, createdBy: 1);
      await h.c.debugHandleCallEvent('call_state', _event('call_state', {'call': call}));
      await _joinViaToken(h, call: call);
      expect(h.c.canEndCurrentCall, true);

      await h.c.hangUpCurrentCall();
      expect(h.requests, contains('POST /api/calls/10/end'));
      expect(h.c.inCallOverlay, false);
      expect(h.c.currentCall, isNull);
      expect(h.c.currentCallToken, isNull);
      expect(h.c.activeCallForRoom('public', 5), isNull);
      expect(h.c.debugEndedCallIds, contains(10));
      expect(h.c.lastError, isNull);
      h.c.dispose();
    });

    test('普通参与者挂断不调用 /end，仅本地退出，房间通话仍 active', () async {
      final h = _make(handler: (req, i) async => _json(<String, dynamic>{}));
      final call = _call(id: 10, createdBy: 2);
      await h.c.debugHandleCallEvent('call_state', _event('call_state', {'call': call}));
      await _joinViaToken(h, call: call);
      expect(h.c.canEndCurrentCall, false);

      await h.c.hangUpCurrentCall();
      expect(h.requests.where((r) => r.endsWith('/end')), isEmpty);
      expect(h.c.inCallOverlay, false);
      expect(h.c.currentCall, isNull);
      expect(h.c.currentCallToken, isNull);
      expect(h.c.activeCallForRoom('public', 5)?['id'], 10);
      expect(h.c.lastError, isNull);
      // 没有被本地误记为终态，之后仍可再次加入。
      expect(h.c.debugEndedCallIds, isNot(contains(10)));
      h.c.dispose();
    });

    test('群主/管理员角色可以调用 /end 结束他人的通话', () async {
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/end') {
          return _json(<String, dynamic>{
            'call': _call(id: 10, status: 'ended', createdBy: 2),
          });
        }
        return _json(<String, dynamic>{});
      });
      h.c.rooms = <Room>[
        const Room(id: 5, kind: 'public', name: '测试群', myRole: 'owner'),
      ];
      final call = _call(id: 10, createdBy: 2);
      await h.c.debugHandleCallEvent('call_state', _event('call_state', {'call': call}));
      await _joinViaToken(h, call: call);
      expect(h.c.canEndCurrentCall, true);
      await h.c.hangUpCurrentCall();
      expect(h.requests, contains('POST /api/calls/10/end'));
      expect(h.c.activeCallForRoom('public', 5), isNull);
      expect(h.c.lastError, isNull);
      h.c.dispose();
    });

    test('/end 403 按本地离开处理；其他失败向用户报错且不静默', () async {
      final forbidden = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/end') {
          return _json(<String, dynamic>{'error': '无权结束通话', 'code': 'FORBIDDEN'}, 403);
        }
        return _json(<String, dynamic>{});
      });
      final call = _call(id: 10, createdBy: 1);
      await forbidden.c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': call}),
      );
      await _joinViaToken(forbidden, call: call);
      await forbidden.c.hangUpCurrentCall();
      expect(forbidden.requests, contains('POST /api/calls/10/end'));
      expect(forbidden.c.inCallOverlay, false);
      expect(forbidden.c.lastError, '你没有权限结束该通话，已离开通话');
      expect(forbidden.c.activeCallForRoom('public', 5)?['id'], 10);
      forbidden.c.dispose();

      final failing = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/end') {
          return _json(<String, dynamic>{'error': '服务器内部错误'}, 500);
        }
        return _json(<String, dynamic>{});
      });
      await failing.c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': call}),
      );
      await _joinViaToken(failing, call: call);
      await failing.c.hangUpCurrentCall();
      // 结束失败必须保留浮层与重试入口，不能提前关闭。
      expect(failing.c.inCallOverlay, true);
      expect(failing.c.currentCall?['id'], 10);
      expect(failing.c.callEndError, isNotNull);
      expect(failing.c.lastError, isNotNull);
      expect(failing.c.lastError, contains('结束通话失败'));
      expect(failing.c.activeCallForRoom('public', 5)?['id'], 10);
      failing.c.dispose();
    });

    test('加入与挂断有进行中锁，重复操作不会并发请求', () async {
      final joinGate = Completer<http.Response>();
      var joinCalls = 0;
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/sfu/join') {
          joinCalls++;
          return joinGate.future;
        }
        return _json(<String, dynamic>{});
      });
      final call = _call(id: 10, createdBy: 2);
      await h.c.debugHandleCallEvent('call_state', _event('call_state', {'call': call}));

      final first = h.c.joinCall(call);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(h.c.callActionBusy, true);
      expect(await h.c.joinCall(call), isNull);
      expect(joinCalls, 1);
      joinGate.complete(_json(<String, dynamic>{
        'call': _call(id: 10, createdBy: 2),
        'generation': 't',
      }));
      expect(await first, isNotNull);
      expect(h.c.callActionBusy, false);
      h.c.dispose();
    });

    test('startCall 进行中锁阻止并发创建', () async {
      final createGate = Completer<http.Response>();
      var createCalls = 0;
      final h = _make(handler: (req, i) async {
        if (req.method == 'POST' && req.url.path == '/api/calls') {
          createCalls++;
          return createGate.future;
        }
        if (req.url.path == '/api/calls/10/sfu/join') {
          return _json(<String, dynamic>{
            'error': '通话服务尚未配置',
            'code': 'CALL_NOT_CONFIGURED',
          }, 503);
        }
        return _json(<String, dynamic>{});
      });
      const room = Room(id: 5, kind: 'public', name: '测试群');
      final first = h.c.startCall(room, 'voice', <int>[2]);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(await h.c.startCall(room, 'voice', <int>[2]), isNull);
      expect(createCalls, 1);
      createGate.complete(_json(<String, dynamic>{'call': _call(id: 10, createdBy: 1)}, 201));
      expect(await first, isNotNull);
      expect(h.c.callActionBusy, false);
      h.c.dispose();
    });
  });

  group('重连/恢复对账 /active 快照', () {
    test('刷新后关闭已消失通话、更新仍在的通话并保留 token', () async {
      var snapshot = <Map<String, dynamic>>[
        _call(id: 10, createdBy: 2, kind: 'video', channelId: 5, participants: [
          {'userId': 2, 'role': 'creator'},
          {'userId': 1, 'role': 'joined'},
          {'userId': 3, 'role': 'invited'},
        ]),
      ];
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/active') {
          return _json(<String, dynamic>{'calls': snapshot});
        }
        return _json(<String, dynamic>{});
      });
      final call10 = _call(id: 10, createdBy: 2, kind: 'voice', channelId: 5);
      final call30 = _call(id: 30, createdBy: 2, kind: 'voice', channelId: 6);
      await h.c.debugHandleCallEvent('call_state', _event('call_state', {'call': call10}));
      await h.c.debugHandleCallEvent('call_state', _event('call_state', {'call': call30}));
      await _joinViaToken(h, call: call10);
      expect(h.c.currentCallToken, 'auth-token');
      expect(h.c.activeCallForRoom('public', 6)?['id'], 30);

      await h.c.refreshActiveCalls();
      // 仍在的通话：更新载荷（kind/participants），浮层保持打开，token 保留。
      expect(h.c.activeCallForRoom('public', 5)?['id'], 10);
      expect(h.c.activeCallForRoom('public', 5)?['kind'], 'video');
      expect(h.c.currentCall?['kind'], 'video');
      expect(h.c.inCallOverlay, true);
      expect(h.c.currentCallToken, 'auth-token');
      expect(AppController.callJoinedCount(h.c.currentCall), 2);
      expect(AppController.callInvitedCount(h.c.currentCall), 1);
      // 已消失的通话：移除、记墓碑并关闭浮层。
      expect(h.c.activeCallForRoom('public', 6), isNull);
      expect(h.c.debugEndedCallIds, contains(30));

      snapshot = <Map<String, dynamic>>[];
      await h.c.refreshActiveCalls();
      expect(h.c.activeCalls, isEmpty);
      expect(h.c.inCallOverlay, false);
      expect(h.c.currentCall, isNull);
      expect(h.c.currentCallToken, isNull);
      expect(h.c.debugEndedCallIds, contains(10));
      h.c.dispose();
    });

    test('快照在途期间处理过房间事件：丢弃旧快照并重拉，旧快照不覆盖新事件', () async {
      final firstSnapshot = Completer<http.Response>();
      final seenFirst = Completer<void>();
      var activeCallsReq = 0;
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/active') {
          activeCallsReq++;
          if (activeCallsReq == 1) {
            seenFirst.complete();
            return firstSnapshot.future;
          }
          return _json(<String, dynamic>{
            'calls': [_call(id: 11, createdBy: 2)],
          });
        }
        return _json(<String, dynamic>{});
      });

      final refreshing = h.c.refreshActiveCalls();
      await seenFirst.future;
      // 旧快照在途时收到更新的 call_state（id 11）。
      await h.c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': _call(id: 11, createdBy: 2)}),
      );
      // 旧快照返回更旧的 id 10：不得覆盖事件带来的 id 11。
      firstSnapshot.complete(_json(<String, dynamic>{
        'calls': [_call(id: 10, createdBy: 2)],
      }));
      await refreshing;
      expect(activeCallsReq, 2);
      expect(h.c.activeCallForRoom('public', 5)?['id'], 11);
      expect(h.c.debugEndedCallIds, isNot(contains(11)));
      h.c.dispose();
    });

    test('快照出现同房间更旧 id 时保留本地更新的 active 与浮层', () async {
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/active') {
          return _json(<String, dynamic>{
            'calls': [_call(id: 11, createdBy: 2)],
          });
        }
        return _json(<String, dynamic>{});
      });
      final call12 = _call(id: 12, createdBy: 2);
      await h.c.debugHandleCallEvent('call_state', _event('call_state', {'call': call12}));
      await _joinViaToken(h, call: call12);
      expect(h.c.currentCall?['id'], 12);
      expect(h.c.currentCallToken, 'auth-token');

      await h.c.refreshActiveCalls();
      expect(h.c.activeCallForRoom('public', 5)?['id'], 12);
      expect(h.c.currentCall?['id'], 12);
      expect(h.c.currentCallToken, 'auth-token');
      expect(h.c.inCallOverlay, true);
      expect(h.c.debugEndedCallIds, isNot(contains(12)));
      h.c.dispose();
    });

    test('旧刷新序号的迟到快照被丢弃，不覆盖新刷新结果', () async {
      final firstSnapshot = Completer<http.Response>();
      final seenFirst = Completer<void>();
      var activeCallsReq = 0;
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/active') {
          activeCallsReq++;
          if (activeCallsReq == 1) {
            seenFirst.complete();
            return firstSnapshot.future;
          }
          return _json(<String, dynamic>{
            'calls': [_call(id: 11, createdBy: 2)],
          });
        }
        return _json(<String, dynamic>{});
      });

      final older = h.c.refreshActiveCalls();
      await seenFirst.future;
      await h.c.refreshActiveCalls();
      expect(h.c.activeCallForRoom('public', 5)?['id'], 11);
      firstSnapshot.complete(_json(<String, dynamic>{
        'calls': [_call(id: 10, createdBy: 2)],
      }));
      await older;
      expect(h.c.activeCallForRoom('public', 5)?['id'], 11);
      expect(h.c.debugEndedCallIds, isNot(contains(11)));
      h.c.dispose();
    });

    test('logout 后旧账号的迟到 /active 快照被忽略', () async {
      final gate = Completer<http.Response>();
      final seen = Completer<void>();
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/active') {
          seen.complete();
          return gate.future;
        }
        return _json(<String, dynamic>{});
      });
      final refreshing = h.c.refreshActiveCalls();
      await seen.future;
      await h.c.logout();
      gate.complete(_json(<String, dynamic>{
        'calls': [_call(id: 10, createdBy: 2)],
      }));
      await refreshing;
      expect(h.c.activeCalls, isEmpty);
      h.c.dispose();
    });
  });

  group('在线人数、邀请通知与状态清理', () {
    test('已加入人数只统计 creator/joined，invited 单独统计', () {
      final call = _call(participants: [
        {'userId': 1, 'role': 'creator'},
        {'userId': 2, 'role': 'joined'},
        {'userId': 3, 'role': 'invited'},
        {'userId': 4, 'role': 'invited'},
      ]);
      expect(AppController.callJoinedCount(call), 2);
      expect(AppController.callInvitedCount(call), 2);
      expect(AppController.callJoinedCount(_call(participants: [])), 0);
      expect(AppController.callJoinedCount(null), 0);
    });

    test('call_invited 仅 active 且非自己才通知，去重且墓碑 id 不再通知', () async {
      final h = _make(handler: (req, i) async => _json(<String, dynamic>{}));
      final notified = <int>[];
      h.c.debugOnCallInviteNotified = (id, title, body) => notified.add(id);

      // 非 active 的邀请（已结束）不通知。
      await h.c.debugHandleCallEvent(
        'call_invited',
        _event('call_invited', {
          'call': _call(id: 21, createdBy: 2, status: 'ended'),
          'room': {'id': 5, 'kind': 'public', 'name': '群'},
        }),
      );
      expect(notified, isEmpty);
      expect(h.c.activeCallForRoom('public', 5), isNull);

      // 同一 id 后续 active 邀请也因墓碑被忽略。
      await h.c.debugHandleCallEvent(
        'call_invited',
        _event('call_invited', {
          'call': _call(id: 21, createdBy: 2, status: 'active'),
          'room': {'id': 5, 'kind': 'public', 'name': '群'},
        }),
      );
      expect(notified, isEmpty);
      expect(h.c.activeCallForRoom('public', 5), isNull);

      // 自己创建的不通知。
      await h.c.debugHandleCallEvent(
        'call_invited',
        _event('call_invited', {
          'call': _call(id: 22, createdBy: 1, status: 'active', channelId: 6),
          'room': {'id': 6, 'kind': 'public', 'name': '群2'},
        }),
      );
      expect(notified, isEmpty);

      // 他人 active 邀请通知一次，重复事件去重。
      final invite = _event('call_invited', {
        'call': _call(id: 23, createdBy: 2, status: 'active', channelId: 7),
        'room': {'id': 7, 'kind': 'public', 'name': '群3'},
      });
      await h.c.debugHandleCallEvent('call_invited', invite);
      await h.c.debugHandleCallEvent('call_invited', invite);
      expect(notified, <int>[23]);
      expect(h.c.activeCallForRoom('public', 7)?['id'], 23);
      expect(h.c.debugNotifiedCallInvites, contains(23));
      h.c.dispose();
    });

    test('logout 先尽力结束主叫通话，再清空全部通话状态与邀请去重', () async {
      final endGate = Completer<http.Response>();
      final h = _make(handler: (req, i) async {
        if (req.url.path == '/api/calls/10/end') {
          return endGate.future;
        }
        return _json(<String, dynamic>{});
      });
      final notified = <int>[];
      h.c.debugOnCallInviteNotified = (id, title, body) => notified.add(id);
      final ownCall = _call(id: 10, createdBy: 1);
      final otherRoomCall = _call(id: 30, createdBy: 2, channelId: 6);
      await h.c.debugHandleCallEvent('call_state', _event('call_state', {'call': ownCall}));
      await h.c.debugHandleCallEvent(
        'call_state',
        _event('call_state', {'call': otherRoomCall}),
      );
      await h.c.debugHandleCallEvent(
        'call_invited',
        _event('call_invited', {
          'call': _call(id: 23, createdBy: 2, status: 'active', channelId: 7),
          'room': {'id': 7, 'kind': 'public', 'name': '群3'},
        }),
      );
      await _joinViaToken(h, call: ownCall);
      expect(h.c.currentCall?['id'], 10);
      expect(h.c.currentCallToken, 'auth-token');
      expect(h.c.inCallOverlay, true);
      expect(notified, <int>[23]);

      final loggingOut = h.c.logout();
      // /end 在 logout 中被调用且被等待（尽力结束当前通话）。
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(h.requests, contains('POST /api/calls/10/end'));
      // 本地通话状态已立即清理。
      expect(h.c.activeCalls, isEmpty);
      expect(h.c.currentCall, isNull);
      expect(h.c.currentCallToken, isNull);
      expect(h.c.inCallOverlay, false);
      expect(h.c.debugHasNotifiedInvite, false);
      expect(h.c.debugNotifiedCallInvites, isEmpty);
      expect(h.c.debugEndedCallIds, isEmpty);
      endGate.complete(_json(<String, dynamic>{
        'call': _call(id: 10, status: 'ended', createdBy: 1),
      }));
      await loggingOut;
      expect(h.c.activeCalls, isEmpty);
      // 新账号同一 call.id 邀请应重新通知（邀请去重已清理）。
      h.c.debugSetSession(
        const SessionInfo(token: 'tok3', userId: 3, username: 'u3', displayName: '丙'),
      );
      await h.c.debugHandleCallEvent(
        'call_invited',
        _event('call_invited', {
          'call': _call(id: 23, createdBy: 2, status: 'active', channelId: 7),
          'room': {'id': 7, 'kind': 'public', 'name': '群3'},
        }),
      );
      expect(notified, <int>[23, 23]);
      expect(h.c.activeCallForRoom('public', 7)?['id'], 23);
      h.c.dispose();
    });

    test('dispose 清理通话状态并尽力结束当前通话', () async {
      final requests = <String>[];
      final client = MockClient((req) async {
        requests.add('${req.method} ${req.url.path}');
        if (req.url.path == '/api/calls/10/sfu/join') {
          return _json(<String, dynamic>{
            'call': _call(id: 10, createdBy: 1),
            'generation': 'auth-token',
          });
        }
        return _json(<String, dynamic>{});
      });
      final c = AppController(callMediaService: FakeCallMediaService());
      c.debugSetSession(
        const SessionInfo(token: 'tok', userId: 1, username: 'u', displayName: '甲'),
      );
      c.debugSetApi(
        ApiClient(baseUrl: 'http://test.local', token: 'tok', httpClient: client),
      );
      final ownCall = _call(id: 10, createdBy: 1);
      await c.debugHandleCallEvent('call_state', _event('call_state', {'call': ownCall}));
      await c.joinCall(ownCall);
      expect(c.inCallOverlay, true);
      expect(c.currentCallToken, 'auth-token');
      c.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(requests, contains('POST /api/calls/10/end'));
      expect(c.activeCalls, isEmpty);
      expect(c.currentCall, isNull);
      expect(c.currentCallToken, isNull);
      expect(c.inCallOverlay, false);
      expect(c.debugHasNotifiedInvite, false);
    });
  });
}
