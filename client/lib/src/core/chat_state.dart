import 'models.dart';

int _compareMessages(Message a, Message b) {
  final aServer = a.id > 0;
  final bServer = b.id > 0;
  if (aServer && bServer) {
    if (a.id != b.id) return a.id.compareTo(b.id);
    return a.createdAt.compareTo(b.createdAt);
  }
  if (aServer != bServer) return aServer ? -1 : 1;
  final ta = DateTime.tryParse(a.createdAt);
  final tb = DateTime.tryParse(b.createdAt);
  if (ta != null && tb != null) {
    final cmp = ta.compareTo(tb);
    if (cmp != 0) return cmp;
  } else {
    final cmp = a.createdAt.compareTo(b.createdAt);
    if (cmp != 0) return cmp;
  }
  return (a.clientMsgId ?? a.localId).compareTo(b.clientMsgId ?? b.localId);
}

void _upsertMessage(List<Message> list, Message msg) {
  var byId = -1;
  var byCid = -1;
  final cid = msg.clientMsgId;

  for (var i = 0; i < list.length; i++) {
    final m = list[i];
    if (msg.id > 0 && m.id == msg.id) byId = i;
    if (cid != null &&
        cid.isNotEmpty &&
        m.clientMsgId == cid &&
        (m.id > 0 || msg.id > 0 || m.localId == msg.localId)) {
      byCid = i;
    }
  }

  final existingIdx = byCid >= 0 ? byCid : byId;
  if (existingIdx < 0) {
    list.add(msg);
    return;
  }

  final current = list[existingIdx];
  Message next;
  // Never downgrade an acknowledged server message back to a local echo.
  if (current.id > 0 && msg.id <= 0) {
    next = current;
  } else {
    next = msg.roomId == null && current.roomId != null
        ? msg.copyWith(roomId: current.roomId)
        : msg;
  }

  // If both indices matched different entries (local id=0 + server id>0),
  // collapse them into a single canonical message.
  if (byId >= 0 && byCid >= 0 && byId != byCid) {
    final first = byId < byCid ? byId : byCid;
    final second = byId < byCid ? byCid : byId;
    final winner = list[byId].id > 0 ? list[byId] : next;
    list[first] = winner.id > 0 ? winner : next;
    list.removeAt(second);
    return;
  }

  list[existingIdx] = next;
}

/// Merges messages by server id and clientMsgId, sorts, and caps list length.
List<Message> mergeMessages(
  List<Message> existing,
  Iterable<Message> incoming, {
  int maxPerRoom = 300,
}) {
  final result = <Message>[];
  for (final m in existing) {
    _upsertMessage(result, m);
  }
  for (final m in incoming) {
    _upsertMessage(result, m);
  }
  result.sort(_compareMessages);
  if (maxPerRoom > 0 && result.length > maxPerRoom) {
    return result.sublist(result.length - maxPerRoom);
  }
  return result;
}

Message? latestMessageOf(List<Message> list) {
  if (list.isEmpty) return null;
  var best = list.first;
  for (var i = 1; i < list.length; i++) {
    if (_compareMessages(list[i], best) > 0) best = list[i];
  }
  return best;
}

bool isSameMessageGroup(Message? prev, Message current) {
  if (prev == null) return false;
  if (prev.sender.id != current.sender.id) return false;
  final t1 = DateTime.tryParse(prev.createdAt)?.toLocal();
  final t2 = DateTime.tryParse(current.createdAt)?.toLocal();
  if (t1 == null || t2 == null) return false;
  if (t1.year != t2.year || t1.month != t2.month || t1.day != t2.day) {
    return false;
  }
  final diffMs = t2.difference(t1).inMilliseconds;
  return diffMs >= 0 && diffMs <= 300 * 1000;
}

int nextUnreadCount({
  required int currentUnread,
  required Message message,
  required int myUserId,
  required bool viewingAndVisible,
}) {
  if (message.sender.id == myUserId || viewingAndVisible) return currentUnread;
  return currentUnread + 1;
}

bool shouldNotifyMessage({
  required bool notificationsEnabled,
  required bool roomMuted,
  required bool isOwn,
  required bool viewingAndVisible,
}) {
  return notificationsEnabled && !roomMuted && !isOwn && !viewingAndVisible;
}

class SyncCursorState {
  int cursor;
  String? lastSyncTime;

  SyncCursorState({this.cursor = 0, this.lastSyncTime});

  Map<String, dynamic> toJson() => {
        'cursor': cursor,
        'lastSyncTime': lastSyncTime,
      };

  factory SyncCursorState.fromJson(Map<String, dynamic> j) {
    final raw = j['cursor'];
    return SyncCursorState(
      cursor: raw is num ? raw.toInt() : (int.tryParse('$raw') ?? 0),
      lastSyncTime: j['lastSyncTime']?.toString(),
    );
  }

  void applySyncPage(Map<String, dynamic> page) {
    cursor = (page['cursor'] as num?)?.toInt() ?? cursor;
    lastSyncTime = page['serverTime']?.toString() ?? lastSyncTime;
  }

  /// Realtime events are already reflected in memory and must not advance the
  /// incremental sync cursor (only `/api/sync` responses advance it).
  void onRealtimeEvent() {}
}
