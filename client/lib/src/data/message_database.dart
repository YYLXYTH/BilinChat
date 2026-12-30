import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

/// Result wrapper that distinguishes "database unavailable / failed" from a
/// real (possibly null/empty) value so callers can fall back to SharedPreferences.
class DbResult<T> {
  final bool available;
  final T? value;

  const DbResult.unavailable()
      : available = false,
        value = null;

  const DbResult.available(this.value) : available = true;
}

/// Summary row returned by [MessageDatabase.listCachedRooms].
class DbRoomInfo {
  final String roomKey;
  final int messageCount;
  final String? latestCreatedAt;

  const DbRoomInfo({
    required this.roomKey,
    required this.messageCount,
    this.latestCreatedAt,
  });
}

/// SQLite-backed store for cached chat messages and per-user sync metadata.
///
/// Every public method swallows database/plugin errors and reports them via
/// [DbResult.unavailable] / `false` so [CacheStore] can transparently fall
/// back to its legacy SharedPreferences implementation.
class MessageDatabase {
  MessageDatabase({this.directoryResolver, this.factoryOverride});

  final Future<Directory?> Function()? directoryResolver;
  final sqflite.DatabaseFactory? factoryOverride;

  static const int _schemaVersion = 1;

  final Map<String, sqflite.Database> _dbs = {};
  final Map<String, String> _paths = {};
  final Map<String, sqflite.DatabaseFactory> _factories = {};
  final Map<String, Future<sqflite.Database?>> _opening = {};
  final Set<String> _unavailable = {};
  bool _ffiInitialized = false;

  static int _uid(int userId) => userId > 0 ? userId : 0;

  static String _key(String serverUrl, int userId) =>
      '$serverUrl|${_uid(userId)}';

  /// Stable 32-bit FNV-1a hash, used to keep DB file names short and safe.
  static String _hash(String input) {
    var hash = 0x811c9dc5;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  static String _fileName(String serverUrl, int userId) =>
      'bilinchat_${_hash(serverUrl)}_${_uid(userId)}.db';

  Future<Directory?> _resolveDirectory() async {
    if (directoryResolver != null) {
      try {
        return await directoryResolver!();
      } catch (_) {
        return null;
      }
    }
    try {
      return await getApplicationSupportDirectory();
    } catch (_) {}
    try {
      return await getApplicationDocumentsDirectory();
    } catch (_) {}
    return null;
  }

  sqflite.DatabaseFactory? _factory() {
    if (factoryOverride != null) return factoryOverride;
    try {
      if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
        return sqflite.databaseFactory;
      }
      if (Platform.isWindows || Platform.isLinux) {
        if (!_ffiInitialized) {
          sqfliteFfiInit();
          _ffiInitialized = true;
        }
        return databaseFactoryFfi;
      }
    } catch (_) {}
    return null;
  }

  Future<sqflite.Database?> _open(String serverUrl, int userId) async {
    final key = _key(serverUrl, userId);
    if (_unavailable.contains(key)) return null;
    final existing = _dbs[key];
    if (existing != null) {
      try {
        if (existing.isOpen) return existing;
      } catch (_) {}
      _dbs.remove(key);
      _paths.remove(key);
      _factories.remove(key);
    }
    final pending = _opening[key];
    if (pending != null) return pending;

    final future = _doOpen(serverUrl, userId, key);
    _opening[key] = future;
    try {
      final db = await future;
      if (db == null) {
        _unavailable.add(key);
      } else {
        _dbs[key] = db;
      }
      return db;
    } finally {
      _opening.remove(key);
    }
  }

  Future<sqflite.Database?> _doOpen(
    String serverUrl,
    int userId,
    String key,
  ) async {
    try {
      final dir = await _resolveDirectory();
      if (dir == null) return null;
      final factory = _factory();
      if (factory == null) return null;
      final path = p.join(dir.path, _fileName(serverUrl, userId));
      final db = await factory.openDatabase(
        path,
        options: sqflite.OpenDatabaseOptions(
          version: _schemaVersion,
          onCreate: _onCreate,
        ),
      );
      _paths[key] = path;
      _factories[key] = factory;
      return db;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _onCreate(sqflite.Database db, int version) async {
    await db.execute('''
CREATE TABLE messages(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  room_key TEXT NOT NULL,
  server_id TEXT,
  client_id TEXT,
  created_at TEXT,
  json TEXT NOT NULL
)
''');
    await db.execute(
      'CREATE INDEX idx_messages_room_created ON messages(room_key, created_at)',
    );
    await db.execute('CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)');
  }

  /// Returns whether a working database can be opened for this user.
  Future<bool> isAvailable(String serverUrl, int userId) async {
    final db = await _open(serverUrl, userId);
    return db != null;
  }

  static String? _normalizeId(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return '${raw.toInt()}';
    return int.tryParse('$raw')?.toString() ?? '$raw';
  }

  Future<DbResult<List<Map<String, dynamic>>>> loadMessages(
    String serverUrl,
    int userId,
    String roomKey,
  ) async {
    final db = await _open(serverUrl, userId);
    if (db == null) return const DbResult.unavailable();
    try {
      final rows = await db.query(
        'messages',
        columns: ['json'],
        where: 'room_key = ?',
        whereArgs: [roomKey],
        orderBy: 'id ASC',
      );
      final result = <Map<String, dynamic>>[];
      for (final row in rows) {
        final raw = row['json'];
        if (raw is! String || raw.isEmpty) continue;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            result.add(Map<String, dynamic>.from(decoded));
          }
        } catch (_) {}
      }
      return DbResult.available(result);
    } catch (_) {
      return const DbResult.unavailable();
    }
  }

  /// Replaces all rows for [roomKey] with [messages] (as JSON maps).
  /// Returns false when the database is unavailable or the write failed.
  Future<bool> saveMessages(
    String serverUrl,
    int userId,
    String roomKey,
    List<Map<String, dynamic>> messages,
  ) async {
    final db = await _open(serverUrl, userId);
    if (db == null) return false;
    try {
      await db.transaction((txn) async {
        await txn.delete(
          'messages',
          where: 'room_key = ?',
          whereArgs: [roomKey],
        );
        final batch = txn.batch();
        for (final m in messages) {
          batch.insert('messages', {
            'room_key': roomKey,
            'server_id': _normalizeId(m['id']),
            'client_id': m['clientMsgId']?.toString(),
            'created_at': m['createdAt']?.toString(),
            'json': jsonEncode(m),
          });
        }
        await batch.commit(noResult: true);
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> removeMessages(
    String serverUrl,
    int userId,
    String roomKey,
  ) async {
    final db = await _open(serverUrl, userId);
    if (db == null) return false;
    try {
      await db.delete('messages', where: 'room_key = ?', whereArgs: [roomKey]);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<DbResult<List<DbRoomInfo>>> listCachedRooms(
    String serverUrl,
    int userId,
  ) async {
    final db = await _open(serverUrl, userId);
    if (db == null) return const DbResult.unavailable();
    try {
      final rows = await db.rawQuery(
        'SELECT room_key, COUNT(*) AS cnt, '
        'MAX(NULLIF(created_at, \'\')) AS latest '
        'FROM messages GROUP BY room_key',
      );
      final result = <DbRoomInfo>[];
      for (final row in rows) {
        final roomKey = row['room_key'] as String?;
        if (roomKey == null || roomKey.isEmpty) continue;
        final cntRaw = row['cnt'];
        final cnt = cntRaw is num
            ? cntRaw.toInt()
            : int.tryParse('$cntRaw') ?? 0;
        if (cnt <= 0) continue;
        result.add(
          DbRoomInfo(
            roomKey: roomKey,
            messageCount: cnt,
            latestCreatedAt: row['latest'] as String?,
          ),
        );
      }
      return DbResult.available(result);
    } catch (_) {
      return const DbResult.unavailable();
    }
  }

  Future<DbResult<int>> countAllMessages(String serverUrl, int userId) async {
    final db = await _open(serverUrl, userId);
    if (db == null) return const DbResult.unavailable();
    try {
      final rows = await db.rawQuery('SELECT COUNT(*) AS cnt FROM messages');
      final raw = rows.isEmpty ? null : rows.first['cnt'];
      final count = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
      return DbResult.available(count);
    } catch (_) {
      return const DbResult.unavailable();
    }
  }

  /// Deletes rows matching the filter. When [beforeIso] is null every row in
  /// the selected rooms is deleted. Unparseable timestamps are never dropped
  /// when filtering by cutoff, matching the legacy cache semantics.
  Future<DbResult<int>> clearMessagesFiltered(
    String serverUrl,
    int userId, {
    Set<String>? roomKeys,
    String? beforeIso,
  }) async {
    final dropAll = beforeIso == null;
    DateTime? cutoff;
    if (!dropAll) {
      cutoff = DateTime.tryParse(beforeIso);
      if (cutoff == null) return const DbResult.available(0);
    }
    final db = await _open(serverUrl, userId);
    if (db == null) return const DbResult.unavailable();
    try {
      final removed = await db.transaction((txn) async {
        if (roomKeys != null && roomKeys.isEmpty) return 0;
        final whereParts = <String>[];
        final args = <Object?>[];
        if (roomKeys != null) {
          whereParts.add(
            'room_key IN (${List.filled(roomKeys.length, '?').join(',')})',
          );
          args.addAll(roomKeys);
        }
        if (dropAll) {
          final where = whereParts.isEmpty ? null : whereParts.join(' AND ');
          return txn.delete('messages', where: where, whereArgs: args);
        }
        final selectWhere = whereParts.isEmpty
            ? null
            : whereParts.join(' AND ');
        final rows = await txn.query(
          'messages',
          columns: ['id', 'created_at'],
          where: selectWhere,
          whereArgs: args,
        );
        final ids = <int>[];
        for (final row in rows) {
          final createdRaw = row['created_at'];
          if (createdRaw == null) continue;
          final created = DateTime.tryParse('$createdRaw');
          if (created == null) continue;
          if (created.isBefore(cutoff!)) {
            final id = row['id'];
            if (id is int) ids.add(id);
          }
        }
        var count = 0;
        for (var i = 0; i < ids.length; i += 500) {
          final chunk = ids.sublist(
            i,
            i + 500 > ids.length ? ids.length : i + 500,
          );
          count += await txn.delete(
            'messages',
            where: 'id IN (${List.filled(chunk.length, '?').join(',')})',
            whereArgs: chunk,
          );
        }
        return count;
      });
      return DbResult.available(removed);
    } catch (_) {
      return const DbResult.unavailable();
    }
  }

  Future<DbResult<int>> pruneMessagesBefore(
    String serverUrl,
    int userId,
    String cutoffIso,
  ) async {
    final cutoff = DateTime.tryParse(cutoffIso);
    if (cutoff == null) return const DbResult.available(0);
    return clearMessagesFiltered(
      serverUrl,
      userId,
      beforeIso: cutoffIso,
    );
  }

  Future<bool> removeMessageFromRoomCache(
    String serverUrl,
    int userId,
    String roomKey,
    int messageId,
  ) async {
    if (messageId <= 0) return true;
    final db = await _open(serverUrl, userId);
    if (db == null) return false;
    try {
      await db.delete(
        'messages',
        where: 'room_key = ? AND server_id = ?',
        whereArgs: [roomKey, '$messageId'],
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<DbResult<int>> removeMessagesByIds(
    String serverUrl,
    int userId,
    Set<int> messageIds, {
    Set<String>? excludeRoomKeys,
  }) async {
    if (messageIds.isEmpty) return const DbResult.available(0);
    final db = await _open(serverUrl, userId);
    if (db == null) return const DbResult.unavailable();
    try {
      final idStrings = messageIds.map((e) => '$e').toList(growable: false);
      final removed = await db.transaction((txn) async {
        var count = 0;
        final exclude = excludeRoomKeys?.toList(growable: false);
        for (var i = 0; i < idStrings.length; i += 500) {
          final chunk = idStrings.sublist(
            i,
            i + 500 > idStrings.length ? idStrings.length : i + 500,
          );
          final where = StringBuffer(
            'server_id IN (${List.filled(chunk.length, '?').join(',')})',
          );
          final args = <Object?>[...chunk];
          if (exclude != null && exclude.isNotEmpty) {
            where.write(
              ' AND room_key NOT IN (${List.filled(exclude.length, '?').join(',')})',
            );
            args.addAll(exclude);
          }
          count += await txn.delete(
            'messages',
            where: where.toString(),
            whereArgs: args,
          );
        }
        return count;
      });
      return DbResult.available(removed);
    } catch (_) {
      return const DbResult.unavailable();
    }
  }

  Future<DbResult<String?>> getMeta(
    String serverUrl,
    int userId,
    String key,
  ) async {
    final db = await _open(serverUrl, userId);
    if (db == null) return const DbResult.unavailable();
    try {
      final rows = await db.query(
        'meta',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: [key],
        limit: 1,
      );
      if (rows.isEmpty) return const DbResult.available(null);
      final value = rows.first['value'];
      return DbResult.available(value is String ? value : value?.toString());
    } catch (_) {
      return const DbResult.unavailable();
    }
  }

  Future<bool> setMeta(
    String serverUrl,
    int userId,
    String key,
    String value,
  ) async {
    final db = await _open(serverUrl, userId);
    if (db == null) return false;
    try {
      await db.insert(
        'meta',
        {'key': key, 'value': value},
        conflictAlgorithm: sqflite.ConflictAlgorithm.replace,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> deleteMeta(String serverUrl, int userId, String key) async {
    final db = await _open(serverUrl, userId);
    if (db == null) return false;
    try {
      await db.delete('meta', where: 'key = ?', whereArgs: [key]);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> deleteMetaKeys(
    String serverUrl,
    int userId,
    List<String> keys,
  ) async {
    final db = await _open(serverUrl, userId);
    if (db == null) return false;
    try {
      if (keys.isEmpty) return true;
      await db.delete(
        'meta',
        where: 'key IN (${List.filled(keys.length, '?').join(',')})',
        whereArgs: keys,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Closes and removes the database file(s) for [serverUrl]. When [userId]
  /// is null every user database belonging to that server is removed.
  Future<void> deleteForServer(String serverUrl, {int? userId}) async {
    try {
      final hash = _hash(serverUrl);
      final filePrefix = userId == null
          ? 'bilinchat_${hash}_'
          : 'bilinchat_${hash}_${_uid(userId)}.db';
      // Close open handles matching this server/user.
      final openKeys = _dbs.keys.where((k) {
        final parts = k.split('|');
        if (parts.isEmpty || parts.first != serverUrl) return false;
        if (userId == null) return true;
        final parsed = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;
        return parsed == _uid(userId);
      }).toList();
      for (final key in openKeys) {
        final db = _dbs.remove(key);
        final path = _paths.remove(key);
        final factory = _factories.remove(key);
        try {
          if (db != null && db.isOpen) await db.close();
        } catch (_) {}
        try {
          if (path != null && factory != null) {
            await factory.deleteDatabase(path);
          }
        } catch (_) {}
      }
      _unavailable.removeWhere((k) {
        final parts = k.split('|');
        if (parts.isEmpty || parts.first != serverUrl) return false;
        if (userId == null) return true;
        final parsed = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;
        return parsed == _uid(userId);
      });

      final dir = await _resolveDirectory();
      if (dir == null) return;
      try {
        if (!await dir.exists()) return;
      } catch (_) {
        return;
      }
      try {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          final name = p.basename(entity.path);
          if (!name.startsWith(filePrefix)) continue;
          final isDb = name.endsWith('.db') ||
              name.endsWith('.db-wal') ||
              name.endsWith('.db-shm') ||
              name.endsWith('.db-journal');
          if (!isDb) continue;
          try {
            await entity.delete();
          } catch (_) {}
        }
      } catch (_) {}
    } catch (_) {}
  }
}
