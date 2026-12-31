import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';

import '../../core/api_client.dart';
import '../../core/auto_media_cache.dart';
import '../../core/local_files_cache.dart';
import '../../core/models.dart';
import '../../platform/platform_bridge.dart';
import '../../state/app_controller.dart';
import 'shell_widgets.dart';

/// Shared attachment helpers used by the message list and the image viewer.

String attachmentAbsUrl(AppController c, String url) {
  if (url.isEmpty) return '';
  if (url.startsWith('http://') || url.startsWith('https://')) return url;
  return c.api.absoluteUrl(url);
}

String attachmentUrl(AppController c, Attachment att) {
  final raw = att.url.isNotEmpty
      ? att.url
      : (att.key.isNotEmpty ? '/files/${Uri.encodeComponent(att.key)}' : '');
  return attachmentAbsUrl(c, raw);
}

Map<String, String> attachmentAuthHeaders(AppController c) {
  final token = c.session?.token ?? '';
  if (token.isEmpty) return const <String, String>{};
  return <String, String>{'Authorization': 'Bearer $token'};
}

String attachmentErrorText(Object e, String fallback) {
  if (e is ApiException) {
    final m = e.message.trim();
    return m.isNotEmpty ? m : fallback;
  }
  final text = '$e'.replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
  return text.isEmpty ? fallback : text;
}

String safeAttachmentFileName(String raw) {
  var name = raw.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  while (name.endsWith('.') || name.endsWith(' ')) {
    name = name.substring(0, name.length - 1).trimRight();
  }
  if (name.isEmpty) name = '附件';
  if (name.length > 180) {
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 && name.length - dot <= 12 ? name.substring(dot) : '';
    name = '${name.substring(0, 180 - ext.length)}$ext';
  }
  return name;
}

bool isAudioAttachment(Attachment att) {
  final type = att.type.trim().toLowerCase();
  if (type.isNotEmpty) {
    if (type.startsWith('audio/')) return true;
    if (type != 'application/octet-stream' && type != 'binary/octet-stream') {
      return false;
    }
  }
  return isAudioMimeType(attachmentMimeForFileName(att.name));
}

/// Best-effort type classification for attachment rows that only have a name.
String attachmentMimeForFileName(String fileName) {
  final lower = fileName.trim().toLowerCase();
  if (lower.endsWith('.mp3')) return 'audio/mpeg';
  if (lower.endsWith('.wav')) return 'audio/wav';
  if (lower.endsWith('.m4a')) return 'audio/mp4';
  if (lower.endsWith('.ogg') || lower.endsWith('.opus')) return 'audio/ogg';
  if (lower.endsWith('.flac')) return 'audio/flac';
  if (lower.endsWith('.aac')) return 'audio/aac';
  return '';
}

/// Whether [att] is auto-cached media (image or audio) rather than explicit
/// manual-download media.
bool isAutoMediaAttachment(Attachment att) =>
    att.isImage || isAudioAttachment(att);

/// Automatically prefetches audio attachments into the account-scoped auto
/// media cache as soon as a rendered message/file row appears. Video and
/// ordinary attachments are never prefetched.
void prefetchAudioAttachment(AppController c, Attachment att) {
  if (!isAudioAttachment(att)) return;
  final url = attachmentUrl(c, att);
  if (url.isEmpty) return;
  AutoMediaCache.instance.prefetch(
    url,
    AutoMediaKind.audio,
    headers: attachmentAuthHeaders(c),
    expectedSize: att.size > 0 ? att.size : null,
    fileNameHint: att.name.isNotEmpty ? att.name : null,
  );
}

void prefetchAudioUrl(
  AppController c, {
  required String url,
  required String type,
  String fileName = '',
  int size = 0,
}) {
  if (url.isEmpty) return;
  final normalizedType = type.trim().toLowerCase();
  final audioType =
      normalizedType.startsWith('audio/') ||
      ((normalizedType.isEmpty ||
              normalizedType == 'application/octet-stream' ||
              normalizedType == 'binary/octet-stream') &&
          isAudioMimeType(attachmentMimeForFileName(fileName)));
  if (!audioType) return;
  AutoMediaCache.instance.prefetch(
    url,
    AutoMediaKind.audio,
    headers: attachmentAuthHeaders(c),
    expectedSize: size > 0 ? size : null,
    fileNameHint: fileName.isNotEmpty ? fileName : null,
  );
}

void _notify(
  BuildContext context,
  void Function(String message)? onToast,
  String message,
) {
  if (onToast != null) {
    onToast(message);
  } else if (context.mounted) {
    shellToast(context, message);
  }
}

class _DownloadResult {
  final Uint8List bytes;
  final String? contentType;

  const _DownloadResult(this.bytes, this.contentType);
}

class _ManualFetchResult {
  final Uint8List bytes;
  final String? cachePath;

  const _ManualFetchResult(this.bytes, this.cachePath);
}

final Map<String, Future<_ManualFetchResult>> _manualDownloads =
    <String, Future<_ManualFetchResult>>{};

Future<_DownloadResult> _downloadChecked(
  AppController controller,
  Attachment att,
) async {
  final url = attachmentUrl(controller, att);
  if (url.isEmpty) throw Exception('附件地址为空');
  final res = await http
      .get(Uri.parse(url), headers: attachmentAuthHeaders(controller))
      .timeout(const Duration(seconds: 60));
  if (res.statusCode != 200) {
    throw Exception('HTTP ${res.statusCode}');
  }
  final bytes = res.bodyBytes;
  if (bytes.isEmpty) {
    throw Exception('文件内容为空');
  }
  final contentLengthRaw = (res.headers['content-length'] ?? '').trim();
  if (contentLengthRaw.isNotEmpty) {
    final contentLength = int.tryParse(contentLengthRaw);
    if (contentLength != null && contentLength != bytes.length) {
      throw Exception('文件大小不匹配');
    }
  }
  if (att.size > 0 && att.size != bytes.length) {
    throw Exception('文件大小不匹配');
  }
  return _DownloadResult(
    bytes,
    res.headers['content-type']?.split(';').first.trim(),
  );
}

/// Shows the native save dialog. Returns null when the user cancels; falls
/// back to the temp directory on desktop only when the dialog is unavailable.
/// On Android the save picker is required: failures propagate so the caller
/// reports an error instead of writing into an app-private temp path.
Future<String?> _pickSavePath(String safeName) async {
  try {
    final target = await FilePicker.platform.saveFile(
      dialogTitle: '保存文件',
      fileName: safeName,
      type: FileType.any,
    );
    if (target == null || target.trim().isEmpty) return null;
    return target;
  } catch (_) {
    if (Platform.isAndroid) rethrow;
    final dir = Directory('${Directory.systemTemp.path}/bilinchat_saved');
    if (!await dir.exists()) await dir.create(recursive: true);
    return '${dir.path}/${DateTime.now().millisecondsSinceEpoch}_$safeName';
  }
}

String _fnv1a32Hex(String input) {
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode(input)) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// Deterministic, filesystem-safe cache file name for [att] within an account.
String attachmentCacheFileName(Attachment att, String safeName) {
  final key = att.key.isNotEmpty ? att.key : att.url;
  final token = key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final cappedToken = token.length > 80 ? token.substring(0, 80) : token;
  final hash = _fnv1a32Hex(key.isEmpty ? 'name:$safeName' : key);
  final prefix = '${hash}_${cappedToken.isEmpty ? 'file' : cappedToken}_';
  final dot = safeName.lastIndexOf('.');
  final ext = dot > 0 && safeName.length - dot <= 12
      ? safeName.substring(dot)
      : '';
  final maxName = 180 - prefix.length;
  var name = safeName;
  if (name.length > maxName) {
    name = '${name.substring(0, maxName - ext.length)}$ext';
  }
  return '$prefix$name';
}

void _showSaved(
  BuildContext context,
  void Function(String message)? onToast,
  String path,
) {
  final messenger = context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
  if (messenger == null) {
    onToast?.call('已保存到：$path');
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text('已保存到：$path'),
        action: SnackBarAction(
          label: '打开',
          onPressed: () {
            unawaited(openPathExternally(context, path, onToast: onToast));
          },
        ),
      ),
    );
}

Future<void> openPathExternally(
  BuildContext context,
  String path, {
  void Function(String message)? onToast,
}) async {
  if (Platform.isWindows) {
    try {
      await PlatformBridge.instance.openPath(path);
      return;
    } catch (_) {}
  }
  try {
    final result = await OpenFilex.open(path);
    if (result.type != ResultType.done) {
      final message = '打开失败：${result.message}';
      if (context.mounted) {
        _notify(context, onToast, message);
      } else {
        onToast?.call(message);
      }
    }
  } catch (e) {
    final message = '打开失败：${attachmentErrorText(e, '未知错误')}';
    if (context.mounted) {
      _notify(context, onToast, message);
    } else {
      onToast?.call(message);
    }
  }
}

Future<_ManualFetchResult> _downloadAndCacheManual(
  AppController controller,
  Attachment att,
  String serverUrl,
  int userId,
  String fileName,
) async {
  final downloaded = await _downloadChecked(controller, att);
  if (userId <= 0 || serverUrl.trim().isEmpty) {
    return _ManualFetchResult(downloaded.bytes, null);
  }
  try {
    final cachePath = await LocalFilesCache.cacheManualBytes(
      serverUrl,
      userId,
      fileName,
      downloaded.bytes,
      expectedSize: att.size > 0 ? att.size : null,
      contentType: downloaded.contentType,
      sourceKey: att.key.isNotEmpty ? att.key : att.url,
    );
    return _ManualFetchResult(downloaded.bytes, cachePath);
  } catch (_) {
    // A manual-cache write failure must never fail the user's saved file.
    return _ManualFetchResult(downloaded.bytes, null);
  }
}

Future<_ManualFetchResult> _fetchForManualSave(
  AppController controller,
  Attachment att,
  String serverUrl,
  int userId,
  String fileName,
) async {
  final expectedSize = att.size > 0 ? att.size : null;
  if (userId > 0 && serverUrl.trim().isNotEmpty) {
    final cached = await LocalFilesCache.readManualCachedFile(
      serverUrl,
      userId,
      fileName,
      expectedSize: expectedSize,
    );
    if (cached != null) {
      return _ManualFetchResult(
        cached,
        LocalFilesCache.pathFor(serverUrl, userId, fileName),
      );
    }
    final key =
        '${LocalFilesCache.accountDirName(serverUrl, userId)}|$fileName';
    final inFlight = _manualDownloads[key];
    if (inFlight != null) return inFlight;
    final future = _downloadAndCacheManual(
      controller,
      att,
      serverUrl,
      userId,
      fileName,
    );
    _manualDownloads[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_manualDownloads[key], future)) {
        _manualDownloads.remove(key);
      }
    }
  }
  final downloaded = await _downloadChecked(controller, att);
  return _ManualFetchResult(downloaded.bytes, null);
}

/// Downloads [att] and asks the user where to save it (original filename).
/// This is the only path that populates the persistent manual download cache.
///
/// The destination picker is shown first so cancelling never downloads or
/// caches anything. Returns the saved path, or null when cancelled / failed.
Future<String?> saveAttachmentWithDialog(
  BuildContext context,
  AppController controller,
  Attachment att, {
  void Function(String message)? onToast,
}) async {
  try {
    final rawName = att.name.isNotEmpty ? att.name : '附件';
    final safeName = safeAttachmentFileName(rawName);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final target = await _pickSavePath(safeName);
    if (target == null) return null;

    messenger?.showSnackBar(
      const SnackBar(
        content: Text('正在准备文件…'),
        duration: Duration(milliseconds: 1200),
      ),
    );

    final serverUrl = controller.serverUrl ?? '';
    final userId = controller.session?.userId ?? 0;
    final fileName = attachmentCacheFileName(att, safeName);
    final fetched = await _fetchForManualSave(
      controller,
      att,
      serverUrl,
      userId,
      fileName,
    );
    await File(target).writeAsBytes(fetched.bytes, flush: true);
    if (context.mounted) {
      _showSaved(context, onToast, target);
    } else {
      onToast?.call('已保存到：$target');
    }
    return target;
  } catch (e) {
    final message = '文件保存失败：${attachmentErrorText(e, '未知错误')}';
    if (context.mounted) {
      _notify(context, onToast, message);
    } else {
      onToast?.call(message);
    }
    return null;
  }
}

/// Downloads [att] into a separate transient directory for external opening.
/// It never writes into the persistent manual download cache.
Future<String?> downloadAttachmentToTemp(
  BuildContext context,
  AppController controller,
  Attachment att, {
  void Function(String message)? onToast,
}) async {
  final serverUrl = controller.serverUrl ?? '';
  final userId = controller.session?.userId ?? 0;
  if (userId <= 0 || serverUrl.trim().isEmpty) {
    _notify(context, onToast, '请先登录');
    return null;
  }
  try {
    final rawName = att.name.isNotEmpty ? att.name : '附件';
    final safeName = safeAttachmentFileName(rawName);
    final fileName = attachmentCacheFileName(att, safeName);
    final downloaded = await _downloadChecked(controller, att);
    await LocalFilesCache.cleanupTransientFor(serverUrl, userId);
    final dir = await LocalFilesCache.ensureTransientDirectoryFor(
      serverUrl,
      userId,
    );
    final path = '${dir.path}${Platform.pathSeparator}$fileName';
    if (!LocalFilesCache.isInTransientCache(serverUrl, userId, path)) {
      throw Exception('临时路径无效');
    }
    final target = File(path);
    final part = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}.part',
    );
    try {
      await part.writeAsBytes(downloaded.bytes, flush: true);
      if (await part.length() != downloaded.bytes.length) {
        throw Exception('临时文件写入不完整');
      }
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
    } catch (_) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    }
    return target.path;
  } catch (e) {
    final message = '文件下载失败：${attachmentErrorText(e, '未知错误')}';
    if (context.mounted) {
      _notify(context, onToast, message);
    } else {
      onToast?.call(message);
    }
    return null;
  }
}

/// Opens [att] with the system handler.
///
/// - Images/audio use the automatic account-scoped media cache.
/// - Ordinary/video attachments reuse an already manually downloaded file when
///   present; otherwise they are downloaded into a separate transient temp
///   directory that never populates the manual cache.
Future<void> openAttachmentExternally(
  BuildContext context,
  AppController controller,
  Attachment att, {
  void Function(String message)? onToast,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(
    const SnackBar(
      content: Text('正在准备文件…'),
      duration: Duration(milliseconds: 1200),
    ),
  );
  final serverUrl = controller.serverUrl ?? '';
  final userId = controller.session?.userId ?? 0;
  if (userId <= 0 || serverUrl.trim().isEmpty) {
    _notify(context, onToast, '请先登录');
    return;
  }
  try {
    final rawName = att.name.isNotEmpty ? att.name : '附件';
    final safeName = safeAttachmentFileName(rawName);
    String? path;

    if (att.isImage || isAudioAttachment(att)) {
      final kind = att.isImage ? AutoMediaKind.image : AutoMediaKind.audio;
      final url = attachmentUrl(controller, att);
      if (url.isEmpty) throw Exception('附件地址为空');
      path = await AutoMediaCache.instance.ensureCachedPath(
        url,
        kind,
        headers: attachmentAuthHeaders(controller),
        expectedSize: att.size > 0 ? att.size : null,
        fileNameHint: safeName,
      );
      if (path == null || !await File(path).exists()) {
        throw Exception('缓存文件不可用');
      }
    } else {
      final fileName = attachmentCacheFileName(att, safeName);
      final cachedPath = await LocalFilesCache.manualCachedPath(
        serverUrl,
        userId,
        fileName,
        expectedSize: att.size > 0 ? att.size : null,
      );
      if (cachedPath != null) {
        if (!LocalFilesCache.isInAccountCache(serverUrl, userId, cachedPath)) {
          throw Exception('附件缓存路径无效');
        }
        path = cachedPath;
      } else {
        if (!context.mounted) return;
        path = await downloadAttachmentToTemp(
          context,
          controller,
          att,
          onToast: onToast,
        );
        if (path == null) return;
        if (!LocalFilesCache.isInTransientCache(serverUrl, userId, path)) {
          throw Exception('临时文件路径无效');
        }
      }
    }

    if (!context.mounted) {
      onToast?.call('文件已准备：$path');
      return;
    }
    await openPathExternally(context, path, onToast: onToast);
  } catch (e) {
    final message = '打开失败：${attachmentErrorText(e, '未知错误')}';
    if (context.mounted) {
      _notify(context, onToast, message);
    } else {
      onToast?.call(message);
    }
  }
}
