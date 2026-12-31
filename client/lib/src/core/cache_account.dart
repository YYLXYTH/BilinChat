import 'dart:convert';
import 'dart:io';

/// Shared account-scoping helpers for disk caches.
///
/// Every persistent cache directory is partitioned by normalized server URL +
/// numeric user id. Path validation resolves `..` segments so callers cannot
/// escape their own account directory.
String normalizeCacheServerUrl(String serverUrl) {
  var s = serverUrl.trim().toLowerCase();
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Stable, deterministic directory name for [serverUrl] + [userId].
String cacheAccountDirName(String serverUrl, int userId) {
  final normalized = normalizeCacheServerUrl(serverUrl);
  if (userId <= 0 || normalized.isEmpty) return '_invalid';
  final hex = fnv1a32('$normalized|$userId');
  return 'u${userId}_$hex';
}

/// FNV-1a 32-bit hash rendered as 8 lower-case hex digits.
String fnv1a32(String input) {
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode(input)) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// 64-bit stable hash built from two independent 32-bit FNV-1a passes.
String fnv1a64(String input) {
  final a = fnv1a32(input);
  final b = fnv1a32('bilin:$input:chat');
  return '$a$b';
}

List<String> _normalizedSegments(String path) {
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

/// Whether [path] resolves strictly inside [root] (not equal to it).
bool isPathStrictlyInside(String root, String path) {
  if (root.trim().isEmpty || path.trim().isEmpty) return false;
  final rootSegments = _normalizedSegments(Directory(root).absolute.path);
  final pathSegments = _normalizedSegments(File(path).absolute.path);
  if (pathSegments.length <= rootSegments.length) return false;
  for (var i = 0; i < rootSegments.length; i++) {
    if (rootSegments[i] != pathSegments[i]) return false;
  }
  return true;
}
