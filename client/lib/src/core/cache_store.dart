import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Summary of one persisted room conversation in [CacheStore].
class CachedRoomInfo {
  final String roomKey;
  final int messageCount;
  final String? latestCreatedAt;

  const CachedRoomInfo({
    required this.roomKey,
    required this.messageCount,
    this.latestCreatedAt,
  });
}

/// Count and size of the downloaded-attachment temp folder.
class FileCacheStats {
  final int fileCount;
  final int totalBytes;

  const FileCacheStats({this.fileCount = 0, this.totalBytes = 0});
}

/// Aggregate local cache usage shown in the settings page.
class CacheUsageStats {
  final int messageCount;
  final int roomCount;
  final int fileCount;
  final int fileBytes;

  const CacheUsageStats({
    this.messageCount = 0,
    this.roomCount = 0,
    this.fileCount = 0,
    this.fileBytes = 0,
  });
}

class CacheStore {
  CacheStore({FlutterSecureStorage? secureStorage})
      : _secure = secureStorage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  final FlutterSecureStorage _secure;

  static const String serverUrlKey = 'tonechat.serverUrl';
  static const String deviceIdKey = 'tonechat.deviceId';
  static const String themeModeKey = 'tonechat.themeMode';
  static const String notifyEnabledKey = 'tonechat.notifyEnabled';
  static const String notifySoundKey = 'tonechat.notifySound';
  static const String qqPopupKey = 'tonechat.qqPopup';
  static const String minimizeOnCloseKey = 'tonechat.minimizeOnClose';
  static const String minimizeOnStartKey = 'tonechat.minimizeOnStart';
  static const String mutedRoomsKey = 'tonechat.mutedRooms';
  static const String bgtaskEnabledKey = 'tonechat.bgtaskEnabled';

  static const String _secureTokenKey = 'token';
  static const String _fallbackTokenKey = 'tonechat.token';

  Future<SharedPreferences> _prefs() => SharedPreferences.getInstance();

  // Server-wide namespace: `<serverUrl>/`.
  String _prefix(String serverUrl) => '$serverUrl/';

  // Per-user cache namespace: `<serverUrl>/u<userId>/`.
  // All user-state caches (messages, sync cursor, bootstrap payload) live here
  // so that switching accounts on the same server can never mix data.
  String _userPrefix(String serverUrl, int userId) =>
      '${_prefix(serverUrl)}u${userId > 0 ? userId : 0}/';

  String _cachedSessionKey(String serverUrl) =>
      '${_prefix(serverUrl)}cachedSession';

  Future<String?> getServerUrl() async => (await _prefs()).getString(serverUrlKey);

  Future<void> setServerUrl(String? value) async {
    final p = await _prefs();
    if (value == null) {
      await p.remove(serverUrlKey);
    } else {
      await p.setString(serverUrlKey, value);
    }
  }

  Future<String?> getDeviceId() async => (await _prefs()).getString(deviceIdKey);

  Future<void> setDeviceId(String value) async =>
      (await _prefs()).setString(deviceIdKey, value);

  Future<String> getThemeMode() async =>
      (await _prefs()).getString(themeModeKey) ?? 'system';

  Future<void> setThemeMode(String value) async =>
      (await _prefs()).setString(themeModeKey, value);

  Future<bool> getNotifyEnabled() async =>
      (await _prefs()).getBool(notifyEnabledKey) ?? true;

  Future<void> setNotifyEnabled(bool value) async =>
      (await _prefs()).setBool(notifyEnabledKey, value);

  Future<bool> getNotifySound() async =>
      (await _prefs()).getBool(notifySoundKey) ?? true;

  Future<void> setNotifySound(bool value) async =>
      (await _prefs()).setBool(notifySoundKey, value);

  Future<bool> getQqPopup() async =>
      (await _prefs()).getBool(qqPopupKey) ?? true;

  Future<void> setQqPopup(bool value) async =>
      (await _prefs()).setBool(qqPopupKey, value);

  Future<bool> getMinimizeOnClose() async =>
      (await _prefs()).getBool(minimizeOnCloseKey) ?? true;

  Future<void> setMinimizeOnClose(bool value) async =>
      (await _prefs()).setBool(minimizeOnCloseKey, value);

  Future<bool> getMinimizeOnStart() async =>
      (await _prefs()).getBool(minimizeOnStartKey) ?? false;

  Future<void> setMinimizeOnStart(bool value) async =>
      (await _prefs()).setBool(minimizeOnStartKey, value);

  Future<List<String>> getMutedRooms() async =>
      (await _prefs()).getStringList(mutedRoomsKey) ?? <String>[];

  Future<void> setMutedRooms(List<String> value) async =>
      (await _prefs()).setStringList(mutedRoomsKey, value);

  Future<bool> getBgtaskEnabled() async =>
      (await _prefs()).getBool(bgtaskEnabledKey) ?? false;

  Future<void> setBgtaskEnabled(bool value) async =>
      (await _prefs()).setBool(bgtaskEnabledKey, value);

  Future<String?> readToken() async {
    try {
      final value = await _secure.read(key: _secureTokenKey);
      if (value != null) return value;
    } catch (_) {}
    try {
      return (await _prefs()).getString(_fallbackTokenKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> writeToken(String token) async {
    var secureOk = false;
    try {
      await _secure.write(key: _secureTokenKey, value: token);
      secureOk = true;
    } catch (_) {}
    try {
      final p = await _prefs();
      if (secureOk) {
        await p.remove(_fallbackTokenKey);
      } else {
        await p.setString(_fallbackTokenKey, token);
      }
    } catch (_) {}
  }

  Future<void> clearToken() async {
    try {
      await _secure.delete(key: _secureTokenKey);
    } catch (_) {}
    try {
      await (await _prefs()).remove(_fallbackTokenKey);
    } catch (_) {}
  }

  Future<int?> getSyncCursor(String serverUrl, {required int userId}) async =>
      (await _prefs()).getInt('${_userPrefix(serverUrl, userId)}syncCursor');

  Future<void> setSyncCursor(
    String serverUrl,
    int cursor, {
    required int userId,
  }) async => (await _prefs()).setInt(
    '${_userPrefix(serverUrl, userId)}syncCursor',
    cursor,
  );

  Future<String?> getLastSyncTime(
    String serverUrl, {
    required int userId,
  }) async => (await _prefs()).getString(
    '${_userPrefix(serverUrl, userId)}lastSyncTime',
  );

  Future<void> setLastSyncTime(
    String serverUrl,
    String? value, {
    required int userId,
  }) async {
    final p = await _prefs();
    final key = '${_userPrefix(serverUrl, userId)}lastSyncTime';
    if (value == null) {
      await p.remove(key);
    } else {
      await p.setString(key, value);
    }
  }

  Future<String?> getBootstrapEtag(
    String serverUrl, {
    required int userId,
  }) async => (await _prefs()).getString(
    '${_userPrefix(serverUrl, userId)}bootstrapEtag',
  );

  Future<void> setBootstrapEtag(
    String serverUrl,
    String? value, {
    required int userId,
  }) async {
    final p = await _prefs();
    final key = '${_userPrefix(serverUrl, userId)}bootstrapEtag';
    if (value == null) {
      await p.remove(key);
    } else {
      await p.setString(key, value);
    }
  }

  Future<String?> getBootstrapJson(
    String serverUrl, {
    required int userId,
  }) async => (await _prefs()).getString(
    '${_userPrefix(serverUrl, userId)}bootstrapJson',
  );

  Future<void> setBootstrapJson(
    String serverUrl,
    String value, {
    required int userId,
  }) async => (await _prefs()).setString(
    '${_userPrefix(serverUrl, userId)}bootstrapJson',
    value,
  );

  /// Lightweight session metadata (never includes the token) used to keep the
  /// user signed in when the app starts offline.
  Future<Map<String, dynamic>?> getCachedSession(String serverUrl) async {
    final raw = (await _prefs()).getString(_cachedSessionKey(serverUrl));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  Future<void> setCachedSession(
    String serverUrl,
    Map<String, dynamic> value,
  ) async {
    final safe = Map<String, dynamic>.from(value)..remove('token');
    await (await _prefs()).setString(
      _cachedSessionKey(serverUrl),
      jsonEncode(safe),
    );
  }

  Future<void> clearCachedSession(String serverUrl) async {
    await (await _prefs()).remove(_cachedSessionKey(serverUrl));
  }

  String _messagesKey(String serverUrl, int userId, String roomKey) =>
      '${_userPrefix(serverUrl, userId)}messages_$roomKey';

  Future<List<Message>> loadMessages(
    String serverUrl,
    String roomKey, {
    required int userId,
  }) async {
    final raw = (await _prefs()).getString(
      _messagesKey(serverUrl, userId, roomKey),
    );
    if (raw == null || raw.isEmpty) return <Message>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <Message>[];
      return decoded.whereType<Map>().map((m) {
        final map = Map<String, dynamic>.from(m);
        var status = MessageSendStatus.sent;
        final st = map['status']?.toString();
        if (st != null) {
          for (final s in MessageSendStatus.values) {
            if (s.name == st) status = s;
          }
        }
        return Message.fromJson(
          map,
          status: status,
          errorText: map['errorText']?.toString(),
        );
      }).toList();
    } catch (_) {
      return <Message>[];
    }
  }

  Future<void> saveMessages(
    String serverUrl,
    String roomKey,
    List<Message> messages, {
    required int userId,
  }) async {
    final capped = messages.length > 300
        ? messages.sublist(messages.length - 300)
        : messages;
    final list = capped.map((m) {
      final map = m.toJson();
      if (m.status != MessageSendStatus.sent) map['status'] = m.status.name;
      if (m.errorText != null) map['errorText'] = m.errorText;
      return map;
    }).toList();
    await (await _prefs()).setString(
      _messagesKey(serverUrl, userId, roomKey),
      jsonEncode(list),
    );
  }

  Future<void> removeMessages(
    String serverUrl,
    String roomKey, {
    required int userId,
  }) async {
    await (await _prefs()).remove(_messagesKey(serverUrl, userId, roomKey));
  }

  String _messagesPrefix(String serverUrl, int userId) =>
      '${_userPrefix(serverUrl, userId)}messages_';

  static List<Map<String, dynamic>> _decodeCachedMessageMaps(String? raw) {
    if (raw == null || raw.isEmpty) return const <Map<String, dynamic>>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <Map<String, dynamic>>[];
      return decoded
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList(growable: false);
    } catch (_) {
      return const <Map<String, dynamic>>[];
    }
  }

  static int _cachedMessageId(dynamic raw) {
    if (raw is num) return raw.toInt();
    return int.tryParse('$raw') ?? 0;
  }

  static bool _isCachedMessageBefore(
    Map<String, dynamic> map,
    DateTime cutoff,
  ) {
    final raw = map['createdAt'];
    if (raw == null) return false;
    final created = DateTime.tryParse('$raw');
    if (created == null) return false;
    return created.isBefore(cutoff);
  }

  /// Lists persisted conversations for [userId] with message counts and the
  /// newest message timestamp, newest conversation first.
  Future<List<CachedRoomInfo>> listCachedRooms(
    String serverUrl, {
    required int userId,
  }) async {
    final p = await _prefs();
    final prefix = _messagesPrefix(serverUrl, userId);
    final result = <CachedRoomInfo>[];
    for (final key in p.getKeys().where((k) => k.startsWith(prefix))) {
      final maps = _decodeCachedMessageMaps(p.getString(key));
      if (maps.isEmpty) continue;
      DateTime? latest;
      for (final m in maps) {
        final raw = m['createdAt'];
        if (raw == null) continue;
        final created = DateTime.tryParse('$raw');
        if (created != null && (latest == null || created.isAfter(latest))) {
          latest = created;
        }
      }
      result.add(
        CachedRoomInfo(
          roomKey: key.substring(prefix.length),
          messageCount: maps.length,
          latestCreatedAt: latest?.toIso8601String(),
        ),
      );
    }
    result.sort((a, b) {
      final at = a.latestCreatedAt == null
          ? null
          : DateTime.tryParse(a.latestCreatedAt!);
      final bt = b.latestCreatedAt == null
          ? null
          : DateTime.tryParse(b.latestCreatedAt!);
      if (at != null && bt != null) {
        final cmp = bt.compareTo(at);
        if (cmp != 0) return cmp;
      } else if (at != null) {
        return -1;
      } else if (bt != null) {
        return 1;
      }
      return a.roomKey.compareTo(b.roomKey);
    });
    return result;
  }

  /// Total number of persisted messages for [userId].
  Future<int> countAllMessages(
    String serverUrl, {
    required int userId,
  }) async {
    final p = await _prefs();
    final prefix = _messagesPrefix(serverUrl, userId);
    var total = 0;
    for (final key in p.getKeys().where((k) => k.startsWith(prefix))) {
      total += _decodeCachedMessageMaps(p.getString(key)).length;
    }
    return total;
  }

  /// Removes persisted messages older than [beforeIso] (or all messages when
  /// [beforeIso] is null) within [roomKeys] (null means every room).
  /// Returns the number of cached message rows removed.
  Future<int> clearMessagesFiltered(
    String serverUrl, {
    required int userId,
    Set<String>? roomKeys,
    String? beforeIso,
  }) async {
    final p = await _prefs();
    final prefix = _messagesPrefix(serverUrl, userId);
    final dropAll = beforeIso == null;
    final cutoff = dropAll ? null : DateTime.tryParse(beforeIso);
    // An unparseable cutoff must never wipe the whole cache.
    if (!dropAll && cutoff == null) return 0;
    var removed = 0;
    final keys = p.getKeys().where((k) => k.startsWith(prefix)).toList();
    for (final key in keys) {
      final roomKey = key.substring(prefix.length);
      if (roomKeys != null && !roomKeys.contains(roomKey)) continue;
      final maps = _decodeCachedMessageMaps(p.getString(key));
      if (maps.isEmpty) continue;
      final kept = dropAll
          ? const <Map<String, dynamic>>[]
          : maps
              .where((m) => !_isCachedMessageBefore(m, cutoff!))
              .toList(growable: false);
      final drop = maps.length - kept.length;
      if (drop <= 0) continue;
      removed += drop;
      if (kept.isEmpty) {
        await p.remove(key);
      } else {
        await p.setString(key, jsonEncode(kept));
      }
    }
    return removed;
  }

  /// Drops persisted messages older than [cutoffIso] across every room of
  /// [userId]. Rooms without parseable timestamps are kept untouched.
  Future<int> pruneMessagesBefore(
    String serverUrl,
    String cutoffIso, {
    required int userId,
  }) async {
    final cutoff = DateTime.tryParse(cutoffIso);
    if (cutoff == null) return 0;
    final p = await _prefs();
    final prefix = _messagesPrefix(serverUrl, userId);
    var removed = 0;
    final keys = p.getKeys().where((k) => k.startsWith(prefix)).toList();
    for (final key in keys) {
      final maps = _decodeCachedMessageMaps(p.getString(key));
      if (maps.isEmpty) continue;
      final kept = maps
          .where((m) => !_isCachedMessageBefore(m, cutoff))
          .toList(growable: false);
      final drop = maps.length - kept.length;
      if (drop <= 0) continue;
      removed += drop;
      if (kept.isEmpty) {
        await p.remove(key);
      } else {
        await p.setString(key, jsonEncode(kept));
      }
    }
    return removed;
  }

  /// Removes a single deleted message id from one persisted room list.
  Future<void> removeMessageFromRoomCache(
    String serverUrl,
    String roomKey,
    int messageId, {
    required int userId,
  }) async {
    if (messageId <= 0) return;
    final p = await _prefs();
    final key = _messagesKey(serverUrl, userId, roomKey);
    final maps = _decodeCachedMessageMaps(p.getString(key));
    if (maps.isEmpty) return;
    final kept = maps
        .where((m) => _cachedMessageId(m['id']) != messageId)
        .toList(growable: false);
    if (kept.length == maps.length) return;
    if (kept.isEmpty) {
      await p.remove(key);
    } else {
      await p.setString(key, jsonEncode(kept));
    }
  }

  /// Removes any of [messageIds] from persisted room lists, optionally
  /// skipping [excludeRoomKeys]. Returns the number of cached rows removed.
  Future<int> removeMessagesByIds(
    String serverUrl,
    Set<int> messageIds, {
    required int userId,
    Set<String>? excludeRoomKeys,
  }) async {
    if (messageIds.isEmpty) return 0;
    final p = await _prefs();
    final prefix = _messagesPrefix(serverUrl, userId);
    var removed = 0;
    final keys = p.getKeys().where((k) => k.startsWith(prefix)).toList();
    for (final key in keys) {
      final roomKey = key.substring(prefix.length);
      if (excludeRoomKeys != null && excludeRoomKeys.contains(roomKey)) {
        continue;
      }
      final maps = _decodeCachedMessageMaps(p.getString(key));
      if (maps.isEmpty) continue;
      final kept = maps
          .where((m) => !messageIds.contains(_cachedMessageId(m['id'])))
          .toList(growable: false);
      final drop = maps.length - kept.length;
      if (drop <= 0) continue;
      removed += drop;
      if (kept.isEmpty) {
        await p.remove(key);
      } else {
        await p.setString(key, jsonEncode(kept));
      }
    }
    return removed;
  }

  /// Drops sync metadata (cursor, last sync time, bootstrap etag/snapshot) for
  /// [userId] while keeping message history and global preferences.
  Future<void> clearOtherCache(
    String serverUrl, {
    required int userId,
  }) async {
    final p = await _prefs();
    final prefix = _userPrefix(serverUrl, userId);
    for (final suffix in const <String>[
      'syncCursor',
      'lastSyncTime',
      'bootstrapEtag',
      'bootstrapJson',
    ]) {
      await p.remove('$prefix$suffix');
    }
  }

  /// Removes cached state for [serverUrl]. When [userId] is given only that
  /// user's namespace is cleared; otherwise every cache entry for the server
  /// (all users, sync cursor, bootstrap snapshot, cached session) is removed.
  Future<void> clearForServer(String serverUrl, {int? userId}) async {
    final p = await _prefs();
    final prefix = userId != null
        ? _userPrefix(serverUrl, userId)
        : _prefix(serverUrl);
    final keys = p.getKeys().where((k) => k.startsWith(prefix)).toList();
    for (final k in keys) {
      await p.remove(k);
    }
  }

  /// Clears everything cached for [userId] on [serverUrl]: messages, sync
  /// cursor, bootstrap snapshot, and the cached session if it belongs to this
  /// user. Other accounts' namespaces on the same server are left untouched.
  Future<void> clearUserCache(String serverUrl, int userId) async {
    if (userId <= 0) return;
    await clearForServer(serverUrl, userId: userId);
    final cached = await getCachedSession(serverUrl);
    final rawId = cached?['userId'];
    final cachedId = rawId is num ? rawId.toInt() : int.tryParse('$rawId') ?? 0;
    if (cachedId == userId) {
      await clearCachedSession(serverUrl);
    }
  }
}
