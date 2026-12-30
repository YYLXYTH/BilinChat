/// Pure-Dart parser for BilinChat deep links.
///
/// Supported forms:
/// - `bilinchat://register/<token>`
/// - `bilinchat://room/<id>?msg=<id>`
/// - `https://<host>/register/<token>`
/// - `https://<host>/join/<token>`
/// - `https://<host>/room/<id>?msg=<id>`
class DeepLinkTarget {
  const DeepLinkTarget({
    this.kind = DeepLinkKind.unknown,
    this.token,
    this.roomId,
    this.messageId,
    this.raw,
  });

  /// One of [DeepLinkKind.register], [DeepLinkKind.room], [DeepLinkKind.unknown].
  final String kind;
  final String? token;
  final int? roomId;
  final int? messageId;
  final String? raw;

  bool get isRegister => kind == DeepLinkKind.register;
  bool get isRoom => kind == DeepLinkKind.room;
  bool get isUnknown => kind == DeepLinkKind.unknown;

  @override
  String toString() =>
      'DeepLinkTarget(kind: $kind, token: $token, roomId: $roomId, '
      'messageId: $messageId)';
}

class DeepLinkKind {
  static const String register = 'register';
  static const String room = 'room';
  static const String unknown = 'unknown';
}

const DeepLinkTarget _unknownTarget = DeepLinkTarget();

/// Returns true when [raw] looks like a BilinChat deep link / share URL.
bool looksLikeDeepLink(String? raw) {
  if (raw == null) return false;
  final text = _clean(raw);
  if (text.isEmpty) return false;
  if (text.toLowerCase().startsWith('bilinchat://')) return true;
  return !parseDeepLink(text).isUnknown;
}

/// Parses [raw] into a [DeepLinkTarget]. Never throws; unknown input yields
/// [DeepLinkTarget] with `kind == 'unknown'`.
DeepLinkTarget parseDeepLink(String? raw) {
  final text = _clean(raw ?? '');
  if (text.isEmpty || RegExp(r'\s').hasMatch(text)) return _unknownTarget;
  final uri = Uri.tryParse(text);
  if (uri == null) return _unknownTarget;

  final scheme = uri.scheme.toLowerCase();
  List<String> segments;
  if (scheme == 'bilinchat') {
    segments = <String>[
      if (uri.host.isNotEmpty) uri.host,
      ...uri.pathSegments,
    ].where((s) => s.isNotEmpty).toList();
  } else if (scheme == 'http' || scheme == 'https') {
    if (uri.host.isEmpty) return _unknownTarget;
    segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  } else {
    return _unknownTarget;
  }

  final query = uri.queryParameters;

  for (var i = 0; i < segments.length; i++) {
    final key = segments[i].toLowerCase();
    if (key == 'register' || key == 'join' || key == 'invite') {
      String? token;
      if (i + 1 < segments.length) {
        token = segments[i + 1].trim();
      }
      if (token == null || token.isEmpty) {
        final q = query['token'] ?? query['invite'] ?? query['code'];
        if (q != null && q.trim().isNotEmpty) token = q.trim();
      }
      if (token != null && token.isNotEmpty) {
        return DeepLinkTarget(
          kind: DeepLinkKind.register,
          token: token,
          raw: text,
        );
      }
      return DeepLinkTarget(kind: DeepLinkKind.unknown, raw: text);
    }
    if (key == 'room') {
      if (i + 1 >= segments.length) return _unknownTarget;
      final roomId = int.tryParse(segments[i + 1].trim());
      if (roomId == null || roomId <= 0) {
        return DeepLinkTarget(kind: DeepLinkKind.unknown, raw: text);
      }
      final msgRaw = query['msg'] ??
          query['messageId'] ??
          query['message'] ??
          query['mid'];
      final msgId = msgRaw == null ? null : int.tryParse(msgRaw.trim());
      return DeepLinkTarget(
        kind: DeepLinkKind.room,
        roomId: roomId,
        messageId: msgId != null && msgId > 0 ? msgId : null,
        raw: text,
      );
    }
  }
  return DeepLinkTarget(kind: DeepLinkKind.unknown, raw: text);
}

String _clean(String raw) {
  var text = raw.trim();
  // Strip wrapping angle brackets / quotes sometimes added by chat clients.
  if (text.length >= 2) {
    final first = text[0];
    final last = text[text.length - 1];
    if ((first == '<' && last == '>') || (first == '"' && last == '"')) {
      text = text.substring(1, text.length - 1).trim();
    }
  }
  while (text.endsWith('/') || text.endsWith('?') || text.endsWith('#')) {
    text = text.substring(0, text.length - 1);
  }
  return text;
}
