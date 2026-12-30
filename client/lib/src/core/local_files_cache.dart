import 'dart:convert';
import 'dart:io';

import 'cache_store.dart' show FileCacheStats;

/// Helpers for the downloaded-attachment temp cache
/// (`${Directory.systemTemp.path}/bilinchat_files`).
///
/// Temporary attachment files are stored per account in
/// `bilinchat_files/<accountDirName>` and are never removed on logout, session
/// expiry, account switch or server switch. Every operation is scoped to the
/// currently signed-in account so one account can never read, stat or clear
/// another account's files.
class LocalFilesCache {
  LocalFilesCache._();

  static const String _rootName = 'bilinchat_files';
  static const String _invalidDirName = '_invalid';

  static Future<void>? _legacyPurge;

  /// Root directory that holds every account's sub-directory. Kept private so
  /// callers cannot accidentally read or clear files across accounts.
  static Directory get _root =>
      Directory('${Directory.systemTemp.path}/$_rootName');

  /// Stable, deterministic directory name for [serverUrl] + [userId].
  ///
  /// The server URL is trimmed, lower-cased and stripped of trailing slashes;
  /// the result is `u<userId>_<fnv1a32-hex>`. Invalid accounts map to
  /// [_invalidDirName] which is never created or used.
  static String accountDirName(String serverUrl, int userId) {
    final normalized = _normalizeServerUrl(serverUrl);
    if (userId <= 0 || normalized.isEmpty) return _invalidDirName;
    final hex = _fnv1a32('$normalized|$userId');
    return 'u${userId}_$hex';
  }

  /// Cache directory for the given account. For invalid accounts this returns
  /// a non-existent path under `bilinchat_files/_invalid`.
  static Directory directoryFor(String serverUrl, int userId) {
    final name = accountDirName(serverUrl, userId);
    return Directory('${_root.path}${Platform.pathSeparator}$name');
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

  /// Number of files and total bytes stored in the account's cache directory.
  static Future<FileCacheStats> statsFor(String serverUrl, int userId) async {
    await _ensureLegacyPurged();
    final normalized = _normalizeServerUrl(serverUrl);
    if (userId <= 0 || normalized.isEmpty) return const FileCacheStats();
    final dir = directoryFor(serverUrl, userId);
    var count = 0;
    var bytes = 0;
    try {
      if (!await dir.exists()) return const FileCacheStats();
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        try {
          bytes += await entity.length();
          count++;
        } catch (_) {}
      }
    } catch (_) {}
    return FileCacheStats(fileCount: count, totalBytes: bytes);
  }

  /// Deletes files in the account's cache directory modified before [cutoff];
  /// when [cutoff] is null every file in that directory is removed. Returns
  /// the number of files deleted. Other accounts' directories are never
  /// touched.
  static Future<int> clearFor(
    String serverUrl,
    int userId, {
    DateTime? cutoff,
  }) async {
    await _ensureLegacyPurged();
    final normalized = _normalizeServerUrl(serverUrl);
    if (userId <= 0 || normalized.isEmpty) return 0;
    final dir = directoryFor(serverUrl, userId);
    var removed = 0;
    try {
      if (!await dir.exists()) return 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        try {
          if (cutoff != null) {
            final stat = await entity.stat();
            if (!stat.modified.isBefore(cutoff)) continue;
          }
          await entity.delete();
          removed++;
        } catch (_) {}
      }
    } catch (_) {}
    return removed;
  }

  /// Creates the account's cache directory (recursively) and returns it.
  static Future<Directory> ensureDirectoryFor(
    String serverUrl,
    int userId,
  ) async {
    final normalized = _normalizeServerUrl(serverUrl);
    if (userId <= 0 || normalized.isEmpty) {
      throw StateError('Invalid account for local file cache');
    }
    await _ensureLegacyPurged();
    final dir = directoryFor(serverUrl, userId);
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Absolute path for [fileName] inside the account's cache directory.
  static String pathFor(String serverUrl, int userId, String fileName) {
    final dir = directoryFor(serverUrl, userId);
    return '${dir.path}${Platform.pathSeparator}$fileName';
  }

  /// Whether [path] resolves to a location strictly inside the cache
  /// directory of the account identified by [serverUrl] + [userId].
  static bool isInAccountCache(String serverUrl, int userId, String path) {
    final normalized = _normalizeServerUrl(serverUrl);
    if (userId <= 0 || normalized.isEmpty || path.trim().isEmpty) {
      return false;
    }
    final dirSegments = _normalizedSegments(directoryFor(serverUrl, userId).absolute.path);
    final pathSegments = _normalizedSegments(File(path).absolute.path);
    if (pathSegments.length <= dirSegments.length) return false;
    for (var i = 0; i < dirSegments.length; i++) {
      if (dirSegments[i] != pathSegments[i]) return false;
    }
    return true;
  }

  static String _normalizeServerUrl(String serverUrl) {
    var s = serverUrl.trim().toLowerCase();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  static List<String> _normalizedSegments(String path) {
    final parts = path.split(RegExp(r'[\\/]+'));
    final out = <String>[];
    for (final raw in parts) {
      var part = raw;
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (out.isNotEmpty) out.removeLast();
        continue;
      }
      if (Platform.isWindows) part = part.toLowerCase();
      out.add(part);
    }
    return out;
  }

  /// FNV-1a 32-bit hash rendered as 8 lower-case hex digits.
  static String _fnv1a32(String input) {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(input)) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}
