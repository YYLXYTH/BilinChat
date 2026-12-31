import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'cache_account.dart';
import 'cache_store.dart' show FileCacheStats;

/// Types of media that are cached automatically (no user action).
enum AutoMediaKind { image, audio }

/// Whether a MIME type should be cached automatically after being displayed.
bool isAutoMediaMimeType(String type) {
  final t = type.trim().toLowerCase();
  return t.startsWith('image/') || t.startsWith('audio/');
}

bool isImageMimeType(String type) =>
    type.trim().toLowerCase().startsWith('image/');
bool isAudioMimeType(String type) =>
    type.trim().toLowerCase().startsWith('audio/');

class AutoMediaCacheStats {
  final FileCacheStats images;
  final FileCacheStats audio;

  const AutoMediaCacheStats({
    this.images = const FileCacheStats(),
    this.audio = const FileCacheStats(),
  });

  int get fileCount => images.fileCount + audio.fileCount;
  int get totalBytes => images.totalBytes + audio.totalBytes;
}

class _AutoEntry {
  String url;
  String fileName;
  int size;
  String? contentType;
  DateTime createdAt;
  DateTime lastAccessAt;

  _AutoEntry({
    required this.url,
    required this.fileName,
    required this.size,
    this.contentType,
    required this.createdAt,
    required this.lastAccessAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'url': url,
    'fileName': fileName,
    'size': size,
    'contentType': contentType,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'lastAccessAt': lastAccessAt.toUtc().toIso8601String(),
  };

  static _AutoEntry? tryParse(dynamic raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final url = map['url']?.toString() ?? '';
    final fileName = map['fileName']?.toString() ?? '';
    if (fileName.isEmpty ||
        fileName.contains('/') ||
        fileName.contains(r'\') ||
        fileName == '.' ||
        fileName == '..') {
      return null;
    }
    final size = map['size'] is num
        ? (map['size'] as num).toInt()
        : int.tryParse('${map['size']}') ?? 0;
    final createdAt =
        DateTime.tryParse('${map['createdAt']}') ?? DateTime.now();
    final lastAccessAt =
        DateTime.tryParse('${map['lastAccessAt']}') ?? createdAt;
    return _AutoEntry(
      url: url,
      fileName: fileName,
      size: size,
      contentType: map['contentType']?.toString(),
      createdAt: createdAt,
      lastAccessAt: lastAccessAt,
    );
  }
}

class _DownloadedBytes {
  final Uint8List bytes;
  final String contentType;

  const _DownloadedBytes(this.bytes, this.contentType);
}

/// Persistent, account-scoped LRU disk cache for automatically cached
/// avatars, chat images and audio attachments.
///
/// Files live under `${applicationSupportDirectory}/bilinchat_media_cache/
/// <account>/<images|audio>/` with URL-hashed file names and an atomic JSON
/// metadata index. The cache is intentionally independent from the explicit
/// manual-download cache ([LocalFilesCache]): video and ordinary attachments
/// never enter this cache automatically.
class AutoMediaCache {
  AutoMediaCache({
    Directory? baseDirectory,
    http.Client? httpClient,
    this.requestTimeout = const Duration(seconds: 60),
  }) : _baseDirectoryOverride = baseDirectory,
       _httpClient = httpClient;

  static final AutoMediaCache instance = AutoMediaCache();

  static const int maxImageBytes = 25 * 1024 * 1024;
  static const int maxAudioBytes = 100 * 1024 * 1024;
  static const int maxImageTotalBytes = 256 * 1024 * 1024;
  static const int maxAudioTotalBytes = 512 * 1024 * 1024;
  static const int maxImageEntries = 800;
  static const int maxAudioEntries = 400;

  final Directory? _baseDirectoryOverride;
  final http.Client? _httpClient;
  final Duration requestTimeout;

  String? _serverUrl;
  int _userId = 0;
  String _accountKey = '';
  Map<String, String> _defaultHeaders = const <String, String>{};
  int _generation = 0;

  final Map<String, Map<String, _AutoEntry>> _memoryIndex =
      <String, Map<String, _AutoEntry>>{};
  final Map<String, Future<void>> _locks = <String, Future<void>>{};
  final Map<String, Future<Uint8List>> _inFlight =
      <String, Future<Uint8List>>{};
  final Set<String> _prefetchAttempted = <String>{};
  final List<_PrefetchTask> _prefetchQueue = <_PrefetchTask>[];
  int _activePrefetches = 0;

  Future<Directory>? _baseDirFuture;

  String get accountKey => _accountKey;
  bool get hasAccount => _serverUrl != null && _userId > 0;

  /// Sets the active account/server scope used by image loading widgets.
  void configure({
    required String? serverUrl,
    required int userId,
    Map<String, String> headers = const <String, String>{},
  }) {
    final normalized = serverUrl == null
        ? ''
        : normalizeCacheServerUrl(serverUrl);
    final nextKey = (normalized.isEmpty || userId <= 0)
        ? ''
        : cacheAccountDirName(normalized, userId);
    final nextHeaders = Map<String, String>.unmodifiable(headers);
    final changed =
        nextKey != _accountKey || normalized != _serverUrl || userId != _userId;
    _serverUrl = normalized.isEmpty ? null : normalized;
    _userId = userId > 0 ? userId : 0;
    _accountKey = nextKey;
    _defaultHeaders = nextHeaders;
    if (changed) {
      _generation++;
      // Drop queued prefetches from the previous account.
      _prefetchQueue.clear();
    }
  }

  void resetScope() => configure(serverUrl: null, userId: 0);

  Future<Directory> _baseDir() {
    final override = _baseDirectoryOverride;
    if (override != null) return Future<Directory>.value(override);
    return _baseDirFuture ??= () async {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(
        '${support.path}${Platform.pathSeparator}bilinchat_media_cache',
      );
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    }();
  }

  Future<Directory> _accountDirFor(String serverUrl, int userId) async {
    final base = await _baseDir();
    final name = cacheAccountDirName(serverUrl, userId);
    return Directory('${base.path}${Platform.pathSeparator}$name');
  }

  Future<Directory> _kindDirFor(
    String serverUrl,
    int userId,
    AutoMediaKind kind,
  ) async {
    final account = await _accountDirFor(serverUrl, userId);
    final dir = Directory(
      '${account.path}${Platform.pathSeparator}${kind.name}',
    );
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  String _memoryKey(String accountKey, AutoMediaKind kind) =>
      '$accountKey|${kind.name}';

  Future<T> _locked<T>(String key, Future<T> Function() action) {
    final previous = _locks[key] ?? Future<void>.value();
    final gate = Completer<void>();
    _locks[key] = gate.future;
    return previous.catchError((_) {}).then((_) async {
      try {
        return await action();
      } finally {
        if (!gate.isCompleted) gate.complete();
        if (identical(_locks[key], gate.future)) _locks.remove(key);
      }
    });
  }

  Map<String, String> _headersFor(String url, Map<String, String>? explicit) {
    if (explicit != null && explicit.isNotEmpty) {
      return Map<String, String>.from(explicit);
    }
    if (_defaultHeaders.isEmpty) return const <String, String>{};
    final server = _serverUrl;
    if (server == null) return const <String, String>{};
    final target = Uri.tryParse(url);
    final base = Uri.tryParse(server);
    if (target == null || base == null) return const <String, String>{};
    if (target.scheme != base.scheme ||
        target.host != base.host ||
        target.port != base.port) {
      return const <String, String>{};
    }
    return Map<String, String>.from(_defaultHeaders);
  }

  static bool _looksLikeImage(Uint8List b) {
    if (b.length < 4) return false;
    // JPEG: FF D8 FF
    if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true;
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) {
      return true;
    }
    // GIF: GIF87a / GIF89a
    if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38) {
      return true;
    }
    // WebP: RIFF....WEBP
    if (b.length >= 12 &&
        b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x46 &&
        b[8] == 0x57 &&
        b[9] == 0x45 &&
        b[10] == 0x42 &&
        b[11] == 0x50) {
      return true;
    }
    // BMP: BM
    if (b[0] == 0x42 && b[1] == 0x4D) return true;
    // ICO
    if (b[0] == 0x00 && b[1] == 0x00 && b[2] == 0x01 && b[3] == 0x00) {
      return true;
    }
    // AVIF / HEIC: ....ftyp
    if (b.length >= 12 &&
        b[4] == 0x66 &&
        b[5] == 0x74 &&
        b[6] == 0x79 &&
        b[7] == 0x70) {
      return true;
    }
    return false;
  }

  static String _fileHash(String url, AutoMediaKind kind) =>
      fnv1a64('${kind.name}|$url');

  static String _extensionFor(
    String url,
    AutoMediaKind kind,
    String? fileNameHint,
    String? contentType,
  ) {
    String source = (fileNameHint ?? '').trim();
    if (source.isEmpty) {
      final uri = Uri.tryParse(url);
      if (uri != null && uri.pathSegments.isNotEmpty) {
        source = uri.pathSegments.last;
      }
    }
    final dot = source.lastIndexOf('.');
    if (dot > 0 && dot < source.length - 1) {
      final ext = source.substring(dot + 1).toLowerCase();
      if (RegExp(r'^[a-z0-9]{1,10}$').hasMatch(ext)) return '.$ext';
    }
    final ct = (contentType ?? '').toLowerCase();
    if (ct.startsWith('image/png')) return '.png';
    if (ct.startsWith('image/jpeg') || ct.startsWith('image/jpg')) {
      return '.jpg';
    }
    if (ct.startsWith('image/gif')) return '.gif';
    if (ct.startsWith('image/webp')) return '.webp';
    if (ct.startsWith('audio/mpeg')) return '.mp3';
    if (ct.startsWith('audio/wav')) return '.wav';
    if (ct.startsWith('audio/ogg')) return '.ogg';
    if (ct.startsWith('audio/mp4') || ct.startsWith('audio/m4a')) return '.m4a';
    return kind == AutoMediaKind.image ? '.img' : '.bin';
  }

  Future<void> _atomicWrite(Directory dir, String name, String content) async {
    final target = File('${dir.path}${Platform.pathSeparator}$name');
    final temp = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}.part',
    );
    try {
      await temp.writeAsString(content, flush: true);
      if (await target.exists()) await target.delete();
      await temp.rename(target.path);
    } catch (_) {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<Map<String, _AutoEntry>> _loadIndex(
    Directory dir,
    AutoMediaKind kind,
    String accountKey,
  ) async {
    final memKey = _memoryKey(accountKey, kind);
    final cached = _memoryIndex[memKey];
    if (cached != null) return cached;

    final entries = <String, _AutoEntry>{};
    final indexFile = File('${dir.path}${Platform.pathSeparator}_index.json');
    var parsed = false;
    try {
      if (await indexFile.exists()) {
        final raw = await indexFile.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final list = decoded['entries'];
          if (list is List) {
            for (final item in list) {
              final entry = _AutoEntry.tryParse(item);
              if (entry == null) continue;
              final key = entry.url.isNotEmpty
                  ? entry.url
                  : 'synthetic:${entry.fileName}';
              entries[key] = entry;
            }
            parsed = true;
          }
        }
      }
    } catch (_) {
      parsed = false;
    }

    if (!parsed) {
      // Rebuild from files on disk so index corruption / deletion cannot lose
      // already downloaded media. The URL mapping is recovered lazily from the
      // deterministic URL hash prefix when a URL is requested.
      entries.clear();
      try {
        if (await dir.exists()) {
          await for (final entity in dir.list(followLinks: false)) {
            if (entity is! File) continue;
            final name = entity.uri.pathSegments.isNotEmpty
                ? entity.uri.pathSegments.last
                : '';
            if (name.isEmpty ||
                name.startsWith('_') ||
                name.startsWith('.') ||
                name.endsWith('.part')) {
              continue;
            }
            try {
              final stat = await entity.stat();
              if (stat.size <= 0) continue;
              entries['synthetic:$name'] = _AutoEntry(
                url: '',
                fileName: name,
                size: stat.size,
                createdAt: stat.modified,
                lastAccessAt: stat.modified,
              );
            } catch (_) {}
          }
        }
      } catch (_) {}
    }

    _memoryIndex[memKey] = entries;
    return entries;
  }

  Future<void> _persistIndex(
    Directory dir,
    AutoMediaKind kind,
    String accountKey,
    Map<String, _AutoEntry> entries,
  ) async {
    _memoryIndex[_memoryKey(accountKey, kind)] = entries;
    final payload = <String, dynamic>{
      'version': 1,
      'entries': entries.values.map((e) => e.toJson()).toList(),
    };
    await _atomicWrite(dir, '_index.json', jsonEncode(payload));
  }

  _AutoEntry? _findEntryByUrl(
    Map<String, _AutoEntry> entries,
    String url,
    String hash,
  ) {
    final direct = entries[url];
    if (direct != null) return direct;
    for (final entry in entries.values) {
      if (entry.fileName.startsWith(hash)) return entry;
    }
    return null;
  }

  Future<void> _removeEntry(
    Directory dir,
    AutoMediaKind kind,
    String accountKey,
    Map<String, _AutoEntry> entries,
    String mapKey,
    _AutoEntry entry,
  ) async {
    try {
      final file = File(
        '${dir.path}${Platform.pathSeparator}${entry.fileName}',
      );
      if (isPathStrictlyInside(dir.path, file.path) && await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
    entries.remove(mapKey);
    for (final key in entries.keys.toList()) {
      if (entries[key]?.fileName == entry.fileName) entries.remove(key);
    }
    await _persistIndex(dir, kind, accountKey, entries);
  }

  Future<Uint8List?> _readCachedLocked(
    String url,
    AutoMediaKind kind, {
    required bool touch,
  }) async {
    if (!hasAccount) return null;
    final server = _serverUrl!;
    final userId = _userId;
    final accountKey = _accountKey;
    final dir = await _kindDirFor(server, userId, kind);
    final hash = _fileHash(url, kind);
    final entries = await _loadIndex(dir, kind, accountKey);
    final entry = _findEntryByUrl(entries, url, hash);
    if (entry == null) return null;
    final file = File('${dir.path}${Platform.pathSeparator}${entry.fileName}');
    if (!isPathStrictlyInside(dir.path, file.path)) {
      await _removeEntry(dir, kind, accountKey, entries, url, entry);
      return null;
    }
    try {
      if (!await file.exists()) {
        await _removeEntry(dir, kind, accountKey, entries, url, entry);
        return null;
      }
      final stat = await file.stat();
      if (stat.size <= 0) {
        await _removeEntry(dir, kind, accountKey, entries, url, entry);
        return null;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty ||
          (kind == AutoMediaKind.image && !_looksLikeImage(bytes))) {
        await _removeEntry(dir, kind, accountKey, entries, url, entry);
        return null;
      }
      // Adopt recovered entries after an index rebuild.
      if (!entries.containsKey(url)) {
        entries.removeWhere((_, e) => e.fileName == entry.fileName);
        entry.url = url;
        entries[url] = entry;
      }
      entry.size = stat.size;
      if (touch) entry.lastAccessAt = DateTime.now();
      // Persist metadata (including recovery) via the same atomic writer.
      await _persistIndex(dir, kind, accountKey, entries);
      return bytes;
    } catch (_) {
      await _removeEntry(dir, kind, accountKey, entries, url, entry);
      return null;
    }
  }

  Future<Uint8List?> readCachedBytes(
    String url,
    AutoMediaKind kind, {
    bool touch = true,
  }) async {
    if (kIsWeb || !hasAccount || url.isEmpty) return null;
    final accountKey = _accountKey;
    return _locked('$accountKey|${kind.name}', () async {
      if (_accountKey != accountKey) return null;
      return _readCachedLocked(url, kind, touch: touch);
    });
  }

  Future<String?> cachedPath(
    String url,
    AutoMediaKind kind, {
    bool touch = true,
  }) async {
    if (kIsWeb || !hasAccount || url.isEmpty) return null;
    final accountKey = _accountKey;
    return _locked('$accountKey|${kind.name}', () async {
      if (_accountKey != accountKey) return null;
      final server = _serverUrl;
      final userId = _userId;
      if (server == null || userId <= 0) return null;
      final bytes = await _readCachedLocked(url, kind, touch: touch);
      if (bytes == null) return null;
      final dir = await _kindDirFor(server, userId, kind);
      final entries = await _loadIndex(dir, kind, accountKey);
      final entry = _findEntryByUrl(entries, url, _fileHash(url, kind));
      if (entry == null) return null;
      final file = File(
        '${dir.path}${Platform.pathSeparator}${entry.fileName}',
      );
      if (!isPathStrictlyInside(dir.path, file.path) || !await file.exists()) {
        return null;
      }
      return file.path;
    });
  }

  Future<_DownloadedBytes> _downloadBytes(
    String url,
    AutoMediaKind kind, {
    required Map<String, String> headers,
    int? expectedSize,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
      throw Exception('无效的媒体地址');
    }
    final client = _httpClient ?? http.Client();
    try {
      final res = await client
          .get(uri, headers: headers)
          .timeout(requestTimeout);
      if (res.statusCode != 200) {
        throw Exception('HTTP ${res.statusCode}');
      }
      final contentType = (res.headers['content-type'] ?? '')
          .split(';')
          .first
          .trim()
          .toLowerCase();
      final bytes = res.bodyBytes;
      if (bytes.isEmpty) throw Exception('文件内容为空');
      if (kind == AutoMediaKind.image) {
        if (!contentType.startsWith('image/')) {
          throw Exception('响应不是有效图片');
        }
        if (!_looksLikeImage(bytes)) {
          throw Exception('图片内容损坏');
        }
        if (bytes.length > maxImageBytes) {
          throw Exception('图片超出缓存大小限制');
        }
      } else {
        if (contentType.startsWith('text/html') ||
            contentType.startsWith('application/json')) {
          throw Exception('响应不是有效音频');
        }
        if (bytes.length > maxAudioBytes) {
          throw Exception('音频超出缓存大小限制');
        }
      }
      final contentLength = int.tryParse(
        (res.headers['content-length'] ?? '').trim(),
      );
      if (contentLength != null &&
          contentLength > 0 &&
          contentLength != bytes.length) {
        throw Exception('文件大小不匹配');
      }
      if (expectedSize != null &&
          expectedSize > 0 &&
          expectedSize != bytes.length) {
        throw Exception('文件大小不匹配');
      }
      return _DownloadedBytes(bytes, contentType);
    } finally {
      if (_httpClient == null) client.close();
    }
  }

  Future<void> _storeLocked(
    String url,
    AutoMediaKind kind,
    _DownloadedBytes downloaded, {
    String? fileNameHint,
  }) async {
    final server = _serverUrl;
    final userId = _userId;
    if (server == null || userId <= 0) return;
    final accountKey = _accountKey;
    final dir = await _kindDirFor(server, userId, kind);
    final entries = await _loadIndex(dir, kind, accountKey);
    final hash = _fileHash(url, kind);
    final existing = _findEntryByUrl(entries, url, hash);
    final ext = _extensionFor(url, kind, fileNameHint, downloaded.contentType);
    final fileName = '$hash$ext';
    final target = File('${dir.path}${Platform.pathSeparator}$fileName');
    if (!isPathStrictlyInside(dir.path, target.path)) {
      throw StateError('Invalid cache path');
    }
    final part = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}.part',
    );
    try {
      await part.writeAsBytes(downloaded.bytes, flush: true);
      final written = await part.length();
      if (written != downloaded.bytes.length) {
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

    final now = DateTime.now();
    if (existing != null && existing.fileName != fileName) {
      try {
        final oldFile = File(
          '${dir.path}${Platform.pathSeparator}${existing.fileName}',
        );
        if (isPathStrictlyInside(dir.path, oldFile.path) &&
            await oldFile.exists()) {
          await oldFile.delete();
        }
      } catch (_) {}
    }
    entries.removeWhere((_, e) => e.fileName == fileName || e.url == url);
    entries[url] = _AutoEntry(
      url: url,
      fileName: fileName,
      size: downloaded.bytes.length,
      contentType: downloaded.contentType,
      createdAt: existing?.createdAt ?? now,
      lastAccessAt: now,
    );

    final maxBytes = kind == AutoMediaKind.image
        ? maxImageTotalBytes
        : maxAudioTotalBytes;
    final maxEntries = kind == AutoMediaKind.image
        ? maxImageEntries
        : maxAudioEntries;
    var totalBytes = entries.values.fold<int>(0, (sum, e) => sum + e.size);
    while (entries.length > maxEntries || totalBytes > maxBytes) {
      final ordered = entries.entries.toList()
        ..sort((a, b) => a.value.lastAccessAt.compareTo(b.value.lastAccessAt));
      if (ordered.isEmpty) break;
      // Prefer evicting older entries; never loop forever on the new entry.
      final victim = ordered.firstWhere(
        (e) => e.key != url,
        orElse: () => ordered.first,
      );
      entries.remove(victim.key);
      totalBytes -= victim.value.size;
      try {
        final victimFile = File(
          '${dir.path}${Platform.pathSeparator}${victim.value.fileName}',
        );
        if (isPathStrictlyInside(dir.path, victimFile.path) &&
            await victimFile.exists()) {
          await victimFile.delete();
        }
      } catch (_) {}
      if (victim.key == url) break;
    }
    await _persistIndex(dir, kind, accountKey, entries);
  }

  /// Returns cached bytes, downloading into the persistent auto cache on a
  /// miss. Concurrent callers for the same URL share one in-flight request.
  Future<Uint8List> getOrFetch(
    String url,
    AutoMediaKind kind, {
    Map<String, String>? headers,
    int? expectedSize,
    String? fileNameHint,
    bool forceRefresh = false,
  }) async {
    if (url.trim().isEmpty) throw Exception('无效的媒体地址');
    if (kIsWeb || !hasAccount) {
      final downloaded = await _downloadBytes(
        url,
        kind,
        headers: _headersFor(url, headers),
        expectedSize: expectedSize,
      );
      return downloaded.bytes;
    }
    final accountKey = _accountKey;
    final generation = _generation;
    final inflightKey = '$accountKey|$generation|${kind.name}|$url';

    if (!forceRefresh) {
      final cached = await readCachedBytes(url, kind);
      if (cached != null) return cached;
    } else {
      await remove(url, kind);
    }

    final existing = _inFlight[inflightKey];
    if (existing != null) return existing;
    final future = () async {
      if (!forceRefresh) {
        final cached = await readCachedBytes(url, kind);
        if (cached != null) return cached;
      }
      final downloaded = await _downloadBytes(
        url,
        kind,
        headers: _headersFor(url, headers),
        expectedSize: expectedSize,
      );
      if (hasAccount &&
          _accountKey == accountKey &&
          _generation == generation) {
        try {
          await _locked('$accountKey|${kind.name}', () async {
            if (!hasAccount ||
                _accountKey != accountKey ||
                _generation != generation) {
              return;
            }
            await _storeLocked(
              url,
              kind,
              downloaded,
              fileNameHint: fileNameHint,
            );
          });
        } catch (_) {
          // Cache write failure must not fail the caller (e.g. inline image).
        }
      }
      return downloaded.bytes;
    }();
    _inFlight[inflightKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[inflightKey], future)) {
        _inFlight.remove(inflightKey);
      }
    }
  }

  /// Ensures [url] exists in the auto cache and returns its local path.
  Future<String?> ensureCachedPath(
    String url,
    AutoMediaKind kind, {
    Map<String, String>? headers,
    int? expectedSize,
    String? fileNameHint,
  }) async {
    if (url.trim().isEmpty) return null;
    await getOrFetch(
      url,
      kind,
      headers: headers,
      expectedSize: expectedSize,
      fileNameHint: fileNameHint,
    );
    return cachedPath(url, kind);
  }

  /// Removes one cached entry (used for corrupted image recovery).
  Future<void> remove(String url, AutoMediaKind kind) async {
    if (kIsWeb || !hasAccount || url.isEmpty) return;
    final accountKey = _accountKey;
    final server = _serverUrl;
    final userId = _userId;
    if (server == null || userId <= 0) return;
    await _locked('$accountKey|${kind.name}', () async {
      final dir = await _kindDirFor(server, userId, kind);
      final entries = await _loadIndex(dir, kind, accountKey);
      final hash = _fileHash(url, kind);
      final entry = _findEntryByUrl(entries, url, hash);
      if (entry == null) return;
      await _removeEntry(
        dir,
        kind,
        accountKey,
        entries,
        entries.containsKey(url) ? url : 'synthetic:${entry.fileName}',
        entry,
      );
    });
  }

  /// Schedules a bounded background prefetch (audio attachments only in UI).
  void prefetch(
    String url,
    AutoMediaKind kind, {
    Map<String, String>? headers,
    int? expectedSize,
    String? fileNameHint,
  }) {
    if (kIsWeb || !hasAccount || url.trim().isEmpty) return;
    final key = '$_accountKey|${kind.name}|$url';
    if (_prefetchAttempted.contains(key)) return;
    _prefetchAttempted.add(key);
    if (_prefetchAttempted.length > 2000) {
      _prefetchAttempted.removeAll(_prefetchAttempted.take(500).toList());
    }
    while (_prefetchQueue.length >= 64) {
      _prefetchQueue.removeAt(0);
    }
    _prefetchQueue.add(
      _PrefetchTask(
        url: url,
        kind: kind,
        headers: headers,
        expectedSize: expectedSize,
        fileNameHint: fileNameHint,
        generation: _generation,
      ),
    );
    _drainPrefetchQueue();
  }

  void _drainPrefetchQueue() {
    while (_activePrefetches < 2 && _prefetchQueue.isNotEmpty) {
      final task = _prefetchQueue.removeAt(0);
      if (task.generation != _generation || !hasAccount) continue;
      _activePrefetches++;
      unawaited(() async {
        try {
          await getOrFetch(
            task.url,
            task.kind,
            headers: task.headers,
            expectedSize: task.expectedSize,
            fileNameHint: task.fileNameHint,
          );
        } catch (_) {
          // Background prefetch failures are silent; a visible audio action
          // will surface errors to the user if needed.
        } finally {
          _activePrefetches--;
          _drainPrefetchQueue();
        }
      }());
    }
  }

  /// Counts auto-cached image/audio files for an account without relying on
  /// the active scope.
  Future<AutoMediaCacheStats> statsForAccount(
    String serverUrl,
    int userId,
  ) async {
    if (kIsWeb) return const AutoMediaCacheStats();
    final normalized = normalizeCacheServerUrl(serverUrl);
    if (userId <= 0 || normalized.isEmpty) {
      return const AutoMediaCacheStats();
    }
    Future<FileCacheStats> scan(AutoMediaKind kind) async {
      final dir = await _kindDirFor(serverUrl, userId, kind);
      var count = 0;
      var bytes = 0;
      try {
        if (!await dir.exists()) return const FileCacheStats();
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.isNotEmpty
              ? entity.uri.pathSegments.last
              : '';
          if (name.isEmpty ||
              name.startsWith('_') ||
              name.startsWith('.') ||
              name.endsWith('.part')) {
            continue;
          }
          try {
            final length = await entity.length();
            if (length <= 0) continue;
            bytes += length;
            count++;
          } catch (_) {}
        }
      } catch (_) {}
      return FileCacheStats(fileCount: count, totalBytes: bytes);
    }

    return AutoMediaCacheStats(
      images: await scan(AutoMediaKind.image),
      audio: await scan(AutoMediaKind.audio),
    );
  }

  /// Deletes auto-cached media for [serverUrl] + [userId]. When [cutoff] is
  /// provided only entries created before it are removed. When [kind] is null
  /// both images and audio are cleared.
  Future<int> clearForAccount(
    String serverUrl,
    int userId, {
    AutoMediaKind? kind,
    DateTime? cutoff,
  }) async {
    if (kIsWeb) return 0;
    final normalized = normalizeCacheServerUrl(serverUrl);
    if (userId <= 0 || normalized.isEmpty) return 0;
    final accountKey = cacheAccountDirName(normalized, userId);
    final activeAccount =
        _accountKey == accountKey &&
        _serverUrl == normalized &&
        _userId == userId;
    if (activeAccount) {
      _generation++;
      _prefetchQueue.clear();
    }
    var removed = 0;
    final kinds = kind == null ? AutoMediaKind.values : <AutoMediaKind>[kind];
    for (final k in kinds) {
      final removedInKind = await _locked<int>(
        '$accountKey|${k.name}',
        () async {
          var count = 0;
          final dir = await _kindDirFor(serverUrl, userId, k);
          final entries = await _loadIndex(dir, k, accountKey);
          final removeKeys = <String>[];
          final referencedFiles = <String>{};
          for (final mapEntry in entries.entries) {
            final entry = mapEntry.value;
            final shouldRemove =
                cutoff == null || entry.createdAt.isBefore(cutoff);
            if (shouldRemove) {
              removeKeys.add(mapEntry.key);
              try {
                final file = File(
                  '${dir.path}${Platform.pathSeparator}${entry.fileName}',
                );
                if (isPathStrictlyInside(dir.path, file.path) &&
                    await file.exists()) {
                  await file.delete();
                  count++;
                }
              } catch (_) {}
            } else {
              referencedFiles.add(entry.fileName);
            }
          }
          for (final key in removeKeys) {
            entries.remove(key);
          }
          // Sweep orphan files / stale partial files.
          try {
            if (await dir.exists()) {
              await for (final entity in dir.list(followLinks: false)) {
                if (entity is! File) continue;
                final name = entity.uri.pathSegments.isNotEmpty
                    ? entity.uri.pathSegments.last
                    : '';
                if (name.isEmpty || name == '_index.json') continue;
                if (referencedFiles.contains(name)) continue;
                try {
                  if (cutoff != null) {
                    final stat = await entity.stat();
                    if (!stat.modified.isBefore(cutoff)) continue;
                  }
                  await entity.delete();
                  if (!name.endsWith('.part')) count++;
                } catch (_) {}
              }
            }
          } catch (_) {}
          if (entries.isEmpty) {
            _memoryIndex.remove(_memoryKey(accountKey, k));
          } else {
            _memoryIndex[_memoryKey(accountKey, k)] = entries;
          }
          try {
            final indexFile = File(
              '${dir.path}${Platform.pathSeparator}_index.json',
            );
            if (entries.isEmpty) {
              if (await indexFile.exists()) await indexFile.delete();
            } else {
              await _persistIndex(dir, k, accountKey, entries);
            }
          } catch (_) {}
          return count;
        },
      );
      removed += removedInKind;
    }
    return removed;
  }
}

class _PrefetchTask {
  const _PrefetchTask({
    required this.url,
    required this.kind,
    required this.headers,
    required this.expectedSize,
    required this.fileNameHint,
    required this.generation,
  });

  final String url;
  final AutoMediaKind kind;
  final Map<String, String>? headers;
  final int? expectedSize;
  final String? fileNameHint;
  final int generation;
}
