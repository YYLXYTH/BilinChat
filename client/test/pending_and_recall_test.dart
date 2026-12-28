import 'dart:convert';

import 'package:edgechat_client/src/core/api_client.dart';
import 'package:edgechat_client/src/core/models.dart';
import 'package:edgechat_client/src/core/pending_attachments.dart';
import 'package:edgechat_client/src/state/app_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: <String, String>{'content-type': 'application/json'},
    );

PendingAttachment _item(String id, String roomKey, {PendingAttachmentStatus status = PendingAttachmentStatus.ready, int index = 0}) {
  return PendingAttachment(
    id: id,
    roomKey: roomKey,
    name: '$id.png',
    path: '/tmp/$id.png',
    size: 1024 + index,
    mime: 'image/png',
    status: status,
    attachment: status == PendingAttachmentStatus.ready
        ? Attachment(
            key: 'k-$id',
            name: '$id.png',
            type: 'image/png',
            size: 1024 + index,
            url: 'https://example.com/$id.png',
          )
        : null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PendingAttachmentsState', () {
    test('blocks sending while uploading or failed; switching rooms isolates items', () {
      var state = const PendingAttachmentsState(roomKey: 'public:5');
      expect(pendingSendBlockReason(state), isEmpty);

      state = state.added('public:5', [_item('a', 'public:5')]);
      expect(pendingSendBlockReason(state), isEmpty);
      expect(state.canSendAttachments, isTrue);

      state = state.added('public:5', [_item('b', 'public:5', status: PendingAttachmentStatus.uploading)]);
      expect(state.hasUploading, isTrue);
      expect(pendingSendBlockReason(state), isNotEmpty);
      expect(state.forRoom('public:6').isEmpty, isTrue);

      state = state.updated('b', (e) => e.copyWith(status: PendingAttachmentStatus.failed, error: 'network'));
      expect(state.blockedByFailure, isTrue);
      expect(state.canSendAttachments, isFalse);
      expect(pendingSendBlockReason(state), isNotEmpty);
    });
  });

  group('sendPendingAttachments', () {
    test('3 attachments -> 3 POST /api/messages, text and quote only on the first', () async {
      final bodies = <Map<String, dynamic>>[];
      var msgId = 100;
      final client = MockClient((req) async {
        if (req.url.path == '/api/messages' && req.method == 'POST') {
          final body = Map<String, dynamic>.from(jsonDecode(req.body) as Map);
          bodies.add(body);
          msgId++;
          return _json({
            'message': {
              'id': msgId,
              'channelId': 5,
              'content': body['content'],
              'attachment': body['attachment'],
              'quote': body['quote'],
              'createdAt': DateTime.now().toUtc().toIso8601String(),
              'sender': {'id': 1, 'username': 'me', 'displayName': 'Me'},
            }
          });
        }
        return _json({'message': 'unexpected'}, 404);
      });
      final c = AppController();
      addTearDown(c.dispose);
      c.debugSetSession(SessionInfo(token: 'tok', userId: 1, username: 'me', displayName: 'Me'));
      c.debugSetApi(ApiClient(baseUrl: 'https://example.com', token: 'tok', httpClient: client));

      final room = const Room(id: 5, kind: 'public', name: 'Room');
      c.pendingAttachments = PendingAttachmentsState(
        roomKey: room.roomKey,
        items: [_item('1', room.roomKey, index: 0), _item('2', room.roomKey, index: 1), _item('3', room.roomKey, index: 2)],
      );

      final quote = const MessageQuote(kind: 'reply', messageId: 88, channelId: 5, senderName: 'Alice', content: 'orig');
      final outcome = await c.sendPendingAttachments(
        room,
        text: '  说明  ',
        quote: quote,
        mentionAll: true,
        mentionUserIds: [7],
      );

      expect(outcome.allSent, isTrue);
      expect(outcome.sentCount, 3);
      expect(bodies, hasLength(3));
      expect(bodies[0]['content'], '说明');
      expect(bodies[0]['quote'], isNotNull);
      expect(bodies[0]['mentionAll'], isTrue);
      for (var i = 1; i < 3; i++) {
        expect(bodies[i]['content'], '');
        expect(bodies[i].containsKey('quote'), isFalse);
        expect(bodies[i].containsKey('mentionAll'), isFalse);
      }
      expect(c.pendingAttachments.isEmpty, isTrue);
    });

    test('uploading/failed blocks send without hitting POST /api/messages', () async {
      var postCount = 0;
      final client = MockClient((req) async {
        postCount++;
        return _json({'message': {} });
      });
      final c = AppController();
      addTearDown(c.dispose);
      c.debugSetSession(SessionInfo(token: 'tok', userId: 1, username: 'me', displayName: 'Me'));
      c.debugSetApi(ApiClient(baseUrl: 'https://example.com', token: 'tok', httpClient: client));
      const room = Room(id: 5, kind: 'public', name: 'Room');
      c.pendingAttachments = PendingAttachmentsState(
        roomKey: room.roomKey,
        items: [_item('1', room.roomKey), _item('2', room.roomKey, status: PendingAttachmentStatus.failed)],
      );
      final out = await c.sendPendingAttachments(room, text: 'hi');
      expect(out.sentCount, 0);
      expect(out.skippedReason, 'failed');
      expect(postCount, 0);
    });
  });

  group('MessageQuote recalled', () {
    test('recalled=true drops content and attachment and never exposes them via display/payload', () {
      final q = MessageQuote.fromJson({
        'kind': 'reply',
        'messageId': 42,
        'channelId': 5,
        'senderName': 'Bob',
        'content': 'sensitive text',
        'attachment': {'name': 'secret.png', 'type': 'image/png'},
        'recalled': true,
      });
      expect(q.recalled, isTrue);
      expect(q.content, isEmpty);
      expect(q.hasAttachmentSummary, isFalse);
      expect(q.snippet, MessageQuote.recalledPlaceholder);
      expect(q.toRequestPayload(), isNull);

      // Even a stale cached quote flipped via asRecalled strips its payload.
      final cached = const MessageQuote(kind: 'reply', messageId: 9, senderName: 'Bob', content: 'old', attachmentName: 'f.zip');
      final marked = cached.asRecalled();
      expect(marked.recalled, isTrue);
      expect(marked.content, isEmpty);
      expect(marked.hasAttachmentSummary, isFalse);
      expect(marked.snippet, MessageQuote.recalledPlaceholder);
    });
  });
}
