import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:edgechat_client/src/core/api_client.dart';
import 'package:edgechat_client/src/core/cache_store.dart';
import 'package:edgechat_client/src/core/models.dart';
import 'package:edgechat_client/src/core/server_url.dart';
import 'package:edgechat_client/src/core/chat_state.dart';
import 'package:edgechat_client/src/core/local_files_cache.dart';

void main() {
  group('服务器地址规范化', () {
    test('默认补 https、去尾斜杠、去多余路径与 query、保留端口', () {
      expect(normalizeServerUrl('chat.example.com/'), 'https://chat.example.com');
      expect(normalizeServerUrl('http://127.0.0.1:8799/'), 'http://127.0.0.1:8799');
      expect(normalizeServerUrl('http://127.0.0.1:8799/foo/bar/?a=1'), 'http://127.0.0.1:8799');
      expect(normalizeServerUrl('  https://example.com/chat/  '), 'https://example.com');
      expect(normalizeServerUrl('ws://127.0.0.1:8799/api/ws'), 'http://127.0.0.1:8799');
      expect(normalizeServerUrl('wss://chat.example.com/x'), 'https://chat.example.com');
    });

    test('非法输入抛出 FormatException', () {
      expect(() => normalizeServerUrl('   '), throwsFormatException);
      expect(() => normalizeServerUrl('ftp://example.com'), throwsFormatException);
    });

    test('WS URL 协议与参数编码', () {
      final ws = Uri.parse(inboxWsUrl('http://127.0.0.1:8799', 'dev-1', 'tok/+=?'));
      expect(ws.scheme, 'ws');
      expect(ws.path, '/api/ws/inbox');
      expect(ws.queryParameters['deviceId'], 'dev-1');
      expect(ws.queryParameters['token'], 'tok/+=?');
      expect(Uri.parse(inboxWsUrl('https://a.com', 'd', 't')).scheme, 'wss');
    });

    test('邀请链接解析', () {
      expect(extractInviteToken('https://a.com/register/abc123?x=1'), 'abc123');
      expect(extractInviteToken('edgechat://register/tok999'), 'tok999');
      expect(extractInviteToken('plainToken'), 'plainToken');
      expect(extractServerFromInviteUrl('https://a.com:8443/register/tok'), 'https://a.com:8443');
    });
  });

  group('消息去重与乐观收敛', () {
    const sender = UserInfo(id: 1, username: 'u1', displayName: '甲');
    final t0 = DateTime.utc(2026, 12, 24, 8, 0, 0).toIso8601String();

    Message localMsg(String cid, String content) => Message(
          id: 0, clientMsgId: cid, roomId: 10, content: content, createdAt: t0, sender: sender,
          status: MessageSendStatus.sending,
        );

    test('本地 sending 与服务端同 clientMsgId 收敛为一条已发送消息', () {
      final local = localMsg('uuid-1', '你好');
      expect(local.localId, 'local-uuid-1');
      final server = localMsg('uuid-1', '你好').copyWith(id: 42, status: MessageSendStatus.sent);
      final merged = mergeMessages([local], [server]);
      expect(merged.length, 1);
      expect(merged.first.id, 42);
      expect(merged.first.status, MessageSendStatus.sent);
    });

    test('相同服务器 id 去重且排序升序、本地发送中排在末尾', () {
      final m1 = Message(id: 1, content: '1', createdAt: t0, sender: sender);
      final m3 = Message(id: 3, content: '3', createdAt: t0, sender: sender);
      final m2 = Message(id: 2, content: '2b', createdAt: t0, sender: sender);
      final m2dup = Message(id: 2, content: '2a', createdAt: t0, sender: sender);
      final out = mergeMessages([m3, m1], [m2, m2dup, localMsg('c9', '待发')]);
      expect(out.length, 4);
      expect(out.map((e) => e.id).toList(), [1, 2, 3, 0]);
    });

    test('5 分钟同发送者分组合并规则', () {
      final a = Message(id: 1, content: 'a', createdAt: '2026-12-24T08:00:00Z', sender: sender);
      final b = Message(id: 2, content: 'b', createdAt: '2026-12-24T08:05:00Z', sender: sender);
      final c = Message(id: 3, content: 'c', createdAt: '2026-12-24T08:11:01Z', sender: sender);
      final other = Message(id: 4, content: 'd', createdAt: '2026-12-24T08:11:30Z',
          sender: const UserInfo(id: 2, username: 'u2', displayName: '乙'));
      expect(isSameMessageGroup(null, a), false);
      expect(isSameMessageGroup(a, b), true);
      expect(isSameMessageGroup(b, c), false);
      expect(isSameMessageGroup(c, other), false);
    });
  });

  group('同步游标策略', () {
    test('仅 catch-up 分页推进游标与 lastSyncTime，实时事件绝不推进', () {
      final st = SyncCursorState(cursor: 100);
      st.onRealtimeEvent();
      expect(st.cursor, 100);
      expect(st.lastSyncTime, isNull);

      st.applySyncPage({'cursor': 120, 'serverTime': '2026-12-24T08:01:00.000Z', 'hasMore': true});
      expect(st.cursor, 120);
      expect(st.lastSyncTime, '2026-12-24T08:01:00.000Z');

      st.onRealtimeEvent();
      expect(st.cursor, 120);
      expect(st.lastSyncTime, '2026-12-24T08:01:00.000Z');

      st.applySyncPage({'cursor': 250, 'serverTime': '2026-12-24T08:02:00.000Z', 'hasMore': false});
      expect(st.cursor, 250);
      expect(st.lastSyncTime, '2026-12-24T08:02:00.000Z');
    });
  });

  group('未读与通知抑制规则', () {
    const msg = Message(
      id: 1, content: 'hi', createdAt: '2026-12-24T08:00:00Z',
      sender: UserInfo(id: 2, username: 'bob', displayName: 'Bob'),
    );

    test('自己消息或正在查看会话可见时不增加未读', () {
      expect(nextUnreadCount(currentUnread: 3, message: msg, myUserId: 2, viewingAndVisible: false), 3);
      expect(nextUnreadCount(currentUnread: 3, message: msg, myUserId: 1, viewingAndVisible: true), 3);
      expect(nextUnreadCount(currentUnread: 3, message: msg, myUserId: 1, viewingAndVisible: false), 4);
    });

    test('通知总开关、静音、自己消息、正在查看时均抑制通知', () {
      expect(shouldNotifyMessage(notificationsEnabled: true, roomMuted: false, isOwn: false, viewingAndVisible: false), true);
      expect(shouldNotifyMessage(notificationsEnabled: false, roomMuted: false, isOwn: false, viewingAndVisible: false), false);
      expect(shouldNotifyMessage(notificationsEnabled: true, roomMuted: true, isOwn: false, viewingAndVisible: false), false);
      expect(shouldNotifyMessage(notificationsEnabled: true, roomMuted: false, isOwn: true, viewingAndVisible: false), false);
      expect(shouldNotifyMessage(notificationsEnabled: true, roomMuted: false, isOwn: false, viewingAndVisible: true), false);
    });
  });

  group('缓存按服务器与账号隔离', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    test('不同服务器/账号的消息与游标互不串用，清理只影响当前账号', () async {
      final store = CacheStore();
      const serverA = 'https://a.example.com';
      const serverB = 'https://b.example.com';
      const sender = UserInfo(id: 1, username: 'u1', displayName: '甲');
      final t0 = DateTime.utc(2026, 12, 24, 8, 0, 0).toIso8601String();
      Message msg(int id, String content) => Message(
            id: id,
            content: content,
            createdAt: t0,
            sender: sender,
          );

      await store.saveMessages(serverA, 'public:10', [msg(1, 'a-u1')], userId: 1);
      await store.saveMessages(serverA, 'public:10', [msg(2, 'a-u2')], userId: 2);
      await store.saveMessages(serverB, 'public:10', [msg(3, 'b-u1')], userId: 1);
      await store.setSyncCursor(serverA, 11, userId: 1);
      await store.setSyncCursor(serverA, 22, userId: 2);
      await store.setBootstrapJson(serverA, '{"u":1}', userId: 1);
      await store.setCachedSession(serverA, {'userId': 1, 'username': 'u1'});

      expect((await store.loadMessages(serverA, 'public:10', userId: 1)).single.content, 'a-u1');
      expect((await store.loadMessages(serverA, 'public:10', userId: 2)).single.content, 'a-u2');
      expect((await store.loadMessages(serverB, 'public:10', userId: 1)).single.content, 'b-u1');
      expect(await store.getSyncCursor(serverA, userId: 1), 11);
      expect(await store.getSyncCursor(serverA, userId: 2), 22);
      expect(await store.getBootstrapJson(serverA, userId: 1), '{"u":1}');

      await store.clearUserCache(serverA, 1);
      expect(await store.loadMessages(serverA, 'public:10', userId: 1), isEmpty);
      expect(await store.getSyncCursor(serverA, userId: 1), isNull);
      expect(await store.getBootstrapJson(serverA, userId: 1), isNull);
      expect(await store.getCachedSession(serverA), isNull);

      expect((await store.loadMessages(serverA, 'public:10', userId: 2)).single.content, 'a-u2');
      expect(await store.getSyncCursor(serverA, userId: 2), 22);
      expect((await store.loadMessages(serverB, 'public:10', userId: 1)).single.content, 'b-u1');
    });

    test('清理账号时保留属于其他账号的缓存会话', () async {
      final store = CacheStore();
      const server = 'https://a.example.com';
      await store.setCachedSession(server, {'userId': 2, 'username': 'u2'});
      await store.clearUserCache(server, 1);
      expect((await store.getCachedSession(server))?['userId'], 2);
    });

    test('缓存统计、按房间/时间过滤清理与保留其他账号', () async {
      final store = CacheStore();
      const server = 'https://a.example.com';
      const sender = UserInfo(id: 1, username: 'u1', displayName: '甲');
      final oldAt = '2026-12-01T08:00:00.000Z';
      final newAt = '2026-12-20T08:00:00.000Z';
      Message msg(int id, String createdAt) =>
          Message(id: id, content: 'm$id', createdAt: createdAt, sender: sender);

      await store.saveMessages(server, 'public:10', [
        msg(1, oldAt),
        msg(2, newAt),
      ], userId: 1);
      await store.saveMessages(server, 'dm:11', [
        msg(3, oldAt),
      ], userId: 1);
      await store.saveMessages(server, 'dm:11', [msg(4, oldAt)], userId: 2);

      final rooms = await store.listCachedRooms(server, userId: 1);
      expect(rooms.map((r) => r.roomKey).toList(), ['public:10', 'dm:11']);
      expect(rooms.first.messageCount, 2);
      expect(rooms.first.latestCreatedAt, newAt);
      expect(await store.countAllMessages(server, userId: 1), 3);
      expect(await store.countAllMessages(server, userId: 2), 1);

      // 仅清理 public:10 中早于截止时间的消息。
      final removed = await store.clearMessagesFiltered(
        server,
        userId: 1,
        roomKeys: {'public:10'},
        beforeIso: '2026-12-10T00:00:00.000Z',
      );
      expect(removed, 1);
      final kept = await store.loadMessages(server, 'public:10', userId: 1);
      expect(kept.map((m) => m.id).toList(), [2]);
      expect((await store.loadMessages(server, 'dm:11', userId: 1)).length, 1);

      // 时间不合法时不做任何清理。
      expect(
        await store.clearMessagesFiltered(
          server,
          userId: 1,
          beforeIso: 'not-a-date',
        ),
        0,
      );

      // beforeIso 为 null 表示全部清理所选房间；其他账号不受影响。
      expect(
        await store.clearMessagesFiltered(
          server,
          userId: 1,
          roomKeys: {'dm:11'},
        ),
        1,
      );
      expect(await store.loadMessages(server, 'dm:11', userId: 1), isEmpty);
      expect((await store.loadMessages(server, 'dm:11', userId: 2)).length, 1);

      // pruneMessagesBefore 清理所有房间中超过保留期的消息。
      await store.saveMessages(server, 'dm:11', [
        msg(5, oldAt),
        msg(6, newAt),
      ], userId: 1);
      final pruned = await store.pruneMessagesBefore(
        server,
        '2026-12-10T00:00:00.000Z',
        userId: 1,
      );
      expect(pruned, 1);
      final after = await store.listCachedRooms(server, userId: 1);
      expect(after.length, 2);
      expect(after.fold<int>(0, (sum, r) => sum + r.messageCount), 2);
    });

    test('clearOtherCache 仅清同步元数据，保留消息与全局偏好', () async {
      final store = CacheStore();
      const server = 'https://a.example.com';
      const sender = UserInfo(id: 1, username: 'u1', displayName: '甲');
      await store.saveMessages(server, 'public:10', [
        Message(id: 1, content: 'hi', createdAt: '2026-12-20T08:00:00Z', sender: sender),
      ], userId: 1);
      await store.setSyncCursor(server, 10, userId: 1);
      await store.setLastSyncTime(server, '2026-12-20T08:00:00Z', userId: 1);
      await store.setBootstrapEtag(server, 'etag-1', userId: 1);
      await store.setBootstrapJson(server, '{"channels":[]}', userId: 1);
      await store.setSyncCursor(server, 20, userId: 2);
      await store.setThemeMode('dark');

      await store.clearOtherCache(server, userId: 1);

      expect(await store.getSyncCursor(server, userId: 1), isNull);
      expect(await store.getLastSyncTime(server, userId: 1), isNull);
      expect(await store.getBootstrapEtag(server, userId: 1), isNull);
      expect(await store.getBootstrapJson(server, userId: 1), isNull);
      expect((await store.loadMessages(server, 'public:10', userId: 1)).length, 1);
      expect(await store.getSyncCursor(server, userId: 2), 20);
      expect(await store.getThemeMode(), 'dark');
    });

    test('删除消息同步移除持久化缓存中的对应 id', () async {
      final store = CacheStore();
      const server = 'https://a.example.com';
      const sender = UserInfo(id: 1, username: 'u1', displayName: '甲');
      Message msg(int id) => Message(
            id: id,
            content: 'm$id',
            createdAt: '2026-12-20T08:00:00Z',
            sender: sender,
          );
      await store.saveMessages(server, 'public:10', [msg(1), msg(2)], userId: 1);
      await store.saveMessages(server, 'public:11', [msg(2), msg(3)], userId: 1);

      await store.removeMessageFromRoomCache(server, 'public:10', 1, userId: 1);
      expect((await store.loadMessages(server, 'public:10', userId: 1)).map((m) => m.id), [2]);

      final removed = await store.removeMessagesByIds(
        server,
        {2},
        userId: 1,
      );
      expect(removed, 2);
      expect(await store.loadMessages(server, 'public:10', userId: 1), isEmpty);
      expect((await store.loadMessages(server, 'public:11', userId: 1)).map((m) => m.id), [3]);
    });
  });

  group('附件文件缓存按账号隔离', () {
    test('目录名稳定、统计/清理互不影响，且仅允许当前账号路径', () async {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final serverA = 'https://cache-a-$stamp.example.com/';
      final serverB = 'https://cache-b-$stamp.example.com';
      const userA = 990001;
      const userB = 990002;

      expect(
        LocalFilesCache.accountDirName(serverA, userA),
        LocalFilesCache.accountDirName(
          '  ${serverA.toLowerCase()}  ',
          userA,
        ),
      );
      expect(
        LocalFilesCache.accountDirName(serverA, userA),
        isNot(LocalFilesCache.accountDirName(serverA, userB)),
      );
      expect(LocalFilesCache.accountDirName(serverA, 0), '_invalid');

      final dirA = await LocalFilesCache.ensureDirectoryFor(serverA, userA);
      final dirB = await LocalFilesCache.ensureDirectoryFor(serverB, userB);
      try {
        final fileA1 = File(LocalFilesCache.pathFor(serverA, userA, 'a1.txt'));
        final fileA2 = File(LocalFilesCache.pathFor(serverA, userA, 'a2.txt'));
        final fileB1 = File(LocalFilesCache.pathFor(serverB, userB, 'b1.txt'));
        await fileA1.writeAsString('12345');
        await fileA2.writeAsString('abc');
        await fileB1.writeAsString('b');
        final old = DateTime.now().subtract(const Duration(days: 30));
        await fileA1.setLastModified(old);
        await fileA2.setLastModified(old);
        await fileB1.setLastModified(old);

        final statsA = await LocalFilesCache.statsFor(serverA, userA);
        expect(statsA.fileCount, 2);
        expect(statsA.totalBytes, 8);
        final statsB = await LocalFilesCache.statsFor(serverB, userB);
        expect(statsB.fileCount, 1);
        expect(statsB.totalBytes, 1);
        expect(
          (await LocalFilesCache.statsFor(serverA, 0)).fileCount,
          0,
        );

        expect(
          LocalFilesCache.isInAccountCache(serverA, userA, fileA1.path),
          true,
        );
        expect(
          LocalFilesCache.isInAccountCache(serverA, userA, fileB1.path),
          false,
        );
        expect(
          LocalFilesCache.isInAccountCache(serverB, userB, fileA1.path),
          false,
        );
        expect(
          LocalFilesCache.isInAccountCache(
            serverA,
            userA,
            '${dirA.path}/../${LocalFilesCache.accountDirName(serverB, userB)}/b1.txt',
          ),
          false,
        );
        expect(LocalFilesCache.isInAccountCache(serverA, userA, ''), false);
        expect(LocalFilesCache.isInAccountCache(serverA, 0, fileA1.path), false);

        final cutoff = DateTime.now().subtract(const Duration(days: 1));
        expect(
          await LocalFilesCache.clearFor(serverA, userA, cutoff: cutoff),
          2,
        );
        expect(await fileA1.exists(), false);
        expect(await fileA2.exists(), false);
        expect(await fileB1.exists(), true);
        expect(
          await LocalFilesCache.clearFor(serverA, 0),
          0,
        );

        // 旧版散落在根目录的未归属文件会被清理，账号子目录保留。
        final root = Directory('${Directory.systemTemp.path}/edgechat_files');
        if (!await root.exists()) await root.create(recursive: true);
        final legacy = File('${root.path}/legacy_$stamp.tmp');
        await legacy.writeAsString('legacy');
        await LocalFilesCache.purgeLegacyRootFiles();
        expect(await legacy.exists(), false);
        expect(await fileB1.exists(), true);
        expect(await dirA.exists(), true);
      } finally {
        await dirA.delete(recursive: true);
        await dirB.delete(recursive: true);
      }
    });
  });

  group('ApiClient 网络错误分类与上传超时', () {
    Future<ApiException> capture(Future<dynamic> Function() action) async {
      try {
        await action();
      } on ApiException catch (e) {
        return e;
      }
      fail('应抛出 ApiException');
    }

    Future<String> codeFor(Object error) async {
      final api = ApiClient(
        baseUrl: 'https://example.com',
        httpClient: MockClient((_) async => throw error),
      );
      return (await capture(() => api.get('/api/test'))).code;
    }

    test('超时、DNS、拒绝连接、无网络、TLS、取消分别归类', () async {
      expect(await codeFor(TimeoutException('slow')), 'TIMEOUT');
      expect(await codeFor(const SocketException('Failed host lookup: example.com')), 'DNS_ERROR');
      expect(await codeFor(const SocketException('Connection refused', osError: OSError('refused', 10061))), 'CONNECTION_REFUSED');
      expect(await codeFor(const SocketException('Network is unreachable', osError: OSError('unreachable', 10051))), 'NO_NETWORK');
      expect(await codeFor(const HandshakeException('CERTIFICATE_VERIFY_FAILED')), 'TLS_ERROR');
      expect(await codeFor(http.ClientException('Request aborted by abortTrigger')), 'CANCELLED');
      expect(await codeFor(http.ClientException('Connection closed before full header was received')), 'NETWORK_ERROR');
      expect(await codeFor(HttpException('Connection closed while receiving data')), 'NETWORK_ERROR');
    });

    test('上传超时覆盖发送与读取响应体的完整过程', () async {
      final tmp = File('${Directory.systemTemp.path}/edgechat_upload_timeout_test.txt')
        ..writeAsStringSync('hello');
      try {
        final api = ApiClient(
          baseUrl: 'https://example.com',
          httpClient: _SlowBodyClient(
            headerDelay: const Duration(milliseconds: 130),
            bodyDelay: const Duration(milliseconds: 130),
          ),
        );
        final sw = Stopwatch()..start();
        final err = await capture(() => api.uploadFile(
              filePath: tmp.path,
              fileName: 'test.txt',
              purpose: 'file',
              uploadTimeout: const Duration(milliseconds: 210),
            ));
        expect(err.code, 'TIMEOUT');
        // 每个阶段单独都短于 210ms，只有整体超时才会触发。
        expect(sw.elapsedMilliseconds, lessThan(1000));
        await Future<void>.delayed(const Duration(milliseconds: 120));
      } finally {
        if (tmp.existsSync()) tmp.deleteSync();
      }
    });
  });
}

class _SlowBodyClient extends http.BaseClient {
  _SlowBodyClient({required this.headerDelay, required this.bodyDelay});

  final Duration headerDelay;
  final Duration bodyDelay;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await Future<void>.delayed(headerDelay);
    final controller = StreamController<List<int>>();
    Future<void>.delayed(bodyDelay, () {
      if (controller.isClosed) return;
      controller.add(utf8.encode('{"file":{"id":1,"key":"k"}}'));
      controller.close();
    });
    return http.StreamedResponse(controller.stream, 200, request: request);
  }
}
