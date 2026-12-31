import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'auto_media_cache.dart';
import 'cache_account.dart';
import 'cache_store.dart' show FileCacheStats;

/// Helpers for the explicitly downloaded attachment cache
/// (`${Directory.systemTemp.path}/bilinchat_files/<accountDirName>`).
///
/// Manual downloads are stored per account in `bilinchat_files/<account>` and
/// survive logout, session expiry, account switch and server switch until the
/// user clears them. Every operation is scoped to the signed-in account so one
/// account can never read, stat or clear another account's files.
///
/// Transient copies used for opening an attachment externally live in a
/// completely separate directory (`bilinchat_transient/<account>`) and never
/// enter the manual cache.
class LocalFilesCache {
  LocalFilesCache._();

  static const String _rootName = 'bilinchat_files';
  static const String _transientRootName = 'bilinchat_transient';
  static const String _metaFileName = '.index.json';

  static Future<void>? _legacyPurge;

  /// Root directory that holds every account's sub-directory. Kept private so
  /// callers cannot accidentally read or clear files across accounts.
  static Directory get _root =>
      Directory('${Directory.systemTemp.path}/$_rootName');

  static Directory get _transientRoot =>
      Directory('${Directory.systemTemp.path}/$_transientRootName');

  /// Stable, deterministic directory name for [serverUrl] + [userId].
  static String accountDirName(String serverUrl, int userId) =>
      cacheAccountDirName(serverUrl, userId);

  /// Cache directory for the given account. For invalid accounts this returns
  /// a non-existent path under `bilinchat_files/_invalid`.
  static Directory directoryFor(String serverUrl, int userId) {
    final name = accountDirName(serverUrl, userId);
    return Directory('${_root.path}${Platform.pathSeparator}$name');
  }

  /// Transient directory used for external-open copies of ordinary/video
  /// attachments. It is intentionally separate from [directoryFor].
  static Directory transientDirectoryFor(String serverUrl, int userId) {
    final name = accountDirName(serverUrl, userId);
    return Directory('${_transientRoot.path}${Platform.pathSeparator}$name');
  }

  /// Deletes legacy unattributed files stored directly in the cache root
  /// (old versions kept temp copies without an account partition). Account
  /// sub-directories are left untouched.
  static Future<void> purgeLegacyRootFiles() async {
    final root = _root;
    try {
      if (!await root.exists()) return;
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! File) continue;
        try {
          await entity.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Runs [purgeLegacyRootFiles] once per process.
  static Future<void> _ensureLegacyPurged() {
    return _legacyPurge ??= purgeLegacyRootFiles();
  }

  static bool _isInternalName(String name) =>
      name.isEmpty ||
      name.startsWith('.') ||
      name.endsWith('.part') ||
      name == _metaFileName;

  static bool _validAccount(String serverUrl, int userId) {
    return userId > 0 && normalizeCacheServerUrl(serverUrl).isNotEmpty;
  }

  /// Number of files and total bytes stored in the account's manual cache.
  static Future<FileCacheStats> statsFor(String serverUrl, int userId) async {
    await _ensureLegacyPurged();
    if (!_validAccount(serverUrl, userId)) return const FileCacheStats();
    final dir = directoryFor(serverUrl, userId);
    var count = 0;
    var bytes = 0;
    try {
      if (!await dir.exists()) return const FileCacheStats();
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = _baseName(entity.path);
        if (_isInternalName(name)) continue;
        try {
          bytes += await entity.length();
          count++;
        } catch (_) {}
      }
    } catch (_) {}
    return FileCacheStats(fileCount: count, totalBytes: bytes);
  }

  /// Auto-cached image/audio stats for the account (application support disk).
  static Future<AutoMediaCacheStats> autoStatsFor(
    String serverUrl,
    int userId,
  ) async {
    if (!_validAccount(serverUrl, userId)) return const AutoMediaCacheStats();
    return AutoMediaCache.instance.statsForAccount(serverUrl, userId);
  }

  /// Clears auto-cached media for the account by optional [kind] and [cutoff]
  /// (entries with createdAt before cutoff). Used on logout/session expiry with
  /// no cutoff and from settings with an optional time range.
  static Future<int> clearAutoFor(
    String serverUrl,
    int userId, {
    AutoMediaKind? kind,
    DateTime? cutoff,
  }) async {
    if (!_validAccount(serverUrl, userId)) return 0;
    return AutoMediaCache.instance.clearForAccount(
      serverUrl,
      userId,
      kind: kind,
      cutoff: cutoff,
    );
  }

  /// Deletes manual-cache files in the account's directory modified before
  /// [cutoff]; when [cutoff] is null every manual file is removed. Returns
  /// the number of files deleted. Other accounts' directories are never
  /// touched.
  static Future<int> clearFor(
    String serverUrl,
    int userId, {
    DateTime? cutoff,
  }) async {
    await _ensureLegacyPurged();
    if (!_validAccount(serverUrl, userId)) return 0;
    final dir = directoryFor(serverUrl, userId);
    var removed = 0;
    final deletedNames = <String>{};
    try {
      if (!await dir.exists()) return 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = _baseName(entity.path);
        if (_isInternalName(name)) continue;
        try {
          if (cutoff != null) {
            final stat = await entity.stat();
            if (!stat.modified.isBefore(cutoff)) continue;
          }
          await entity.delete();
          deletedNames.add(name);
          removed++;
        } catch (_) {}
      }
    } catch (_) {}
    try {
      if (cutoff == null) {
        final meta = File('${dir.path}${Platform.pathSeparator}$_metaFileName');
        if (await meta.exists()) await meta.delete();
      } else if (deletedNames.isNotEmpty) {
        final meta = await _readMeta(dir);
        for (final name in deletedNames) {
          meta.remove(name);
        }
        await _writeMeta(dir, meta);
      }
    } catch (_) {}
    return removed;
  }

  /// Creates the account's manual cache directory (recursively) and returns it.
  static Future<Directory> ensureDirectoryFor(
    String serverUrl,
    int userId,
  ) async {
    if (!_validAccount(serverUrl, userId)) {
      throw StateError('Invalid account for local file cache');
    }
    await _ensureLegacyPurged();
    final dir = directoryFor(serverUrl, userId);
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Creates the transient external-open directory for the account.
  static Future<Directory> ensureTransientDirectoryFor(
    String serverUrl,
    int userId,
  ) async {
    if (!_validAccount(serverUrl, userId)) {
      throw StateError('Invalid account for transient file cache');
    }
    final dir = transientDirectoryFor(serverUrl, userId);
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Absolute path for [fileName] inside the account's manual cache directory.
  static String pathFor(String serverUrl, int userId, String fileName) {
    final dir = directoryFor(serverUrl, userId);
    return '${dir.path}${Platform.pathSeparator}$fileName';
  }

  /// Whether [path] resolves to a location strictly inside the manual cache
  /// directory of the account identified by [serverUrl] + [userId].
  static bool isInAccountCache(String serverUrl, int userId, String path) {
    if (!_validAccount(serverUrl, userId) || path.trim().isEmpty) return false;
    return isPathStrictlyInside(
      directoryFor(serverUrl, userId).absolute.path,
      File(path).absolute.path,
    );
  }

  /// Whether [path] resolves strictly inside the transient open directory.
  static bool isInTransientCache(String serverUrl, int userId, String path) {
    if (!_validAccount(serverUrl, userId) || path.trim().isEmpty) return false;
    return isPathStrictlyInside(
      transientDirectoryFor(serverUrl, userId).absolute.path,
      File(path).absolute.path,
    );
  }

  static String _baseName(String path) {
    final parts = path.split(RegExp(r'[\\/]+'));
    return parts.isEmpty ? '' : parts.last;
  }

  static Future<Map<String, dynamic>> _readMeta(Directory dir) async {
    final file = File('${dir.path}${Platform.pathSeparator}$_metaFileName');
    try {
      if (!await file.exists()) return <String, dynamic>{};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  static Future<void> _writeMeta(
    Directory dir,
    Map<String, dynamic> meta,
  ) async {
    final target = File('${dir.path}${Platform.pathSeparator}$_metaFileName');
    final temp = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}.part',
    );
    try {
      await temp.writeAsString(jsonEncode(meta), flush: true);
      if (await target.exists()) await target.delete();
      await temp.rename(target.path);
    } catch (_) {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  static String? _manualFileNameInAccount(
    String serverUrl,
    int userId,
    String fileName,
  ) {
    if (!_validAccount(serverUrl, userId)) return null;
    if (fileName.isEmpty ||
        fileName.contains('/') ||
        fileName.contains(r'\') ||
        fileName == '.' ||
        fileName == '..') {
      return null;
    }
    final path = pathFor(serverUrl, userId, fileName);
    if (!isInAccountCache(serverUrl, userId, path)) return null;
    return path;
  }

  /// Reads a complete manual-cache file, validating it is non-empty and (when
  /// [expectedSize] is known) matches the expected attachment size. Partial
  /// `.part` files are never considered. Touches metadata lastAccessAt.
  static Future<Uint8List?> readManualCachedFile(
    String serverUrl,
    int userId,
    String fileName, {
    int? expectedSize,
  }) async {
    final path = _manualFileNameInAccount(serverUrl, userId, fileName);
    if (path == null) return null;
    final file = File(path);
    try {
      if (!await file.exists()) return null;
      final length = await file.length();
      if (length <= 0 ||
          (expectedSize != null &&
              expectedSize > 0 &&
              length != expectedSize)) {
        try {
          await file.delete();
        } catch (_) {}
        await _removeMetaEntry(serverUrl, userId, fileName);
        return null;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      final dir = directoryFor(serverUrl, userId);
      final meta = await _readMeta(dir);
      final now = DateTime.now().toUtc().toIso8601String();
      final prev = meta[fileName];
      final entry = prev is Map
          ? Map<String, dynamic>.from(prev)
          : <String, dynamic>{'createdAt': now, 'size': length};
      entry['size'] = length;
      entry['lastAccessAt'] = now;
      meta[fileName] = entry;
      try {
        await _writeMeta(dir, meta);
      } catch (_) {}
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// Returns the manual-cached file path when a complete cached copy exists
  /// (and matches [expectedSize] if provided), updating lastAccessAt metadata.
  static Future<String?> manualCachedPath(
    String serverUrl,
    int userId,
    String fileName, {
    int? expectedSize,
  }) async {
    final bytes = await readManualCachedFile(
      serverUrl,
      userId,
      fileName,
      expectedSize: expectedSize,
    );
    if (bytes == null) return null;
    return _manualFileNameInAccount(serverUrl, userId, fileName);
  }

  static Future<void> _removeMetaEntry(
    String serverUrl,
    int userId,
    String fileName,
  ) async {
    try {
      final dir = directoryFor(serverUrl, userId);
      final meta = await _readMeta(dir);
      if (meta.remove(fileName) != null) {
        await _writeMeta(dir, meta);
      }
    } catch (_) {}
  }

  /// Atomically stores downloaded bytes into the manual cache (`.part` +
  /// rename), updates metadata and returns the complete cache path.
  static Future<String> cacheManualBytes(
    String serverUrl,
    int userId,
    String fileName,
    Uint8List bytes, {
    int? expectedSize,
    String? contentType,
    String? sourceKey,
  }) async {
    final path = _manualFileNameInAccount(serverUrl, userId, fileName);
    if (path == null) throw StateError('Invalid manual cache path');
    if (bytes.isEmpty) throw Exception('文件内容为空');
    if (expectedSize != null &&
        expectedSize > 0 &&
        bytes.length != expectedSize) {
      throw Exception('文件大小不匹配');
    }
    final dir = await ensureDirectoryFor(serverUrl, userId);
    final target = File(path);
    if (!isInAccountCache(serverUrl, userId, target.path)) {
      throw StateError('Invalid manual cache path');
    }
    final part = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}.part',
    );
    try {
      await part.writeAsBytes(bytes, flush: true);
      final written = await part.length();
      if (written <= 0 || written != bytes.length) {
        throw Exception('缓存写入不完整');
      }
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
    } catch (_) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    }
    try {
      final meta = await _readMeta(dir);
      final now = DateTime.now().toUtc().toIso8601String();
      final prev = meta[fileName];
      final createdAt = prev is Map && prev['createdAt'] != null
          ? prev['createdAt'].toString()
          : now;
      meta[fileName] = <String, dynamic>{
        'size': bytes.length,
        'contentType': contentType,
        'sourceKey': sourceKey,
        'createdAt': createdAt,
        'lastAccessAt': now,
      };
      await _writeMeta(dir, meta);
    } catch (_) {
      // A metadata failure should not discard a complete cached file; the
      // caller treats cache failures as non-fatal for user saves.
      rethrow;
    }
    return target.path;
  }

  /// Cleans transient external-open copies older than [maxAge]. With a zero
  /// duration every transient file for the account is removed.
  static Future<int> cleanupTransientFor(
    String serverUrl,
    int userId, {
    Duration maxAge = const Duration(days: 1),
  }) async {
    if (!_validAccount(serverUrl, userId)) return 0;
    final dir = transientDirectoryFor(serverUrl, userId);
    final cutoff = DateTime.now().subtract(maxAge);
    var removed = 0;
    try {
      if (!await dir.exists()) return 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        try {
          final stat = await entity.stat();
          if (maxAge > Duration.zero && !stat.modified.isBefore(cutoff)) {
            continue;
          }
          await entity.delete();
          removed++;
        } catch (_) {}
      }
    } catch (_) {}
    return removed;
  }

  /// Removes every transient external-open copy for the account.
  static Future<int> clearTransientFor(String serverUrl, int userId) =>
      cleanupTransientFor(serverUrl, userId, maxAge: Duration.zero);
}
