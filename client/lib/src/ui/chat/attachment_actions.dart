import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';

import '../../core/api_client.dart';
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

Future<http.Response> _download(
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
  return res;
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
  final cappedToken =
      token.length > 80 ? token.substring(0, 80) : token;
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
  final messenger =
      context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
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

/// Downloads [att] and asks the user where to save it (original filename).
/// Returns the saved path, or null when cancelled / failed.
Future<String?> saveAttachmentWithDialog(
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
  try {
    final res = await _download(controller, att);
    final rawName = att.name.isNotEmpty ? att.name : '附件';
    final safeName = safeAttachmentFileName(rawName);
    final target = await _pickSavePath(safeName);
    if (target == null) return null;
    await File(target).writeAsBytes(res.bodyBytes, flush: true);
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

/// Downloads [att] into the current account's temp cache directory and
/// returns the local path. Reuses an already cached copy when present.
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
    final path = LocalFilesCache.pathFor(serverUrl, userId, fileName);
    final cached = File(path);
    if (!LocalFilesCache.isInAccountCache(serverUrl, userId, path)) {
      throw Exception('缓存路径无效');
    }
    try {
      if (await cached.exists() && await cached.length() > 0) {
        return cached.path;
      }
    } catch (_) {}
    final res = await _download(controller, att);
    final dir = await LocalFilesCache.ensureDirectoryFor(serverUrl, userId);
    final target = File(
      LocalFilesCache.pathFor(
        serverUrl,
        userId,
        fileName,
      ),
    );
    if (!LocalFilesCache.isInAccountCache(serverUrl, userId, target.path)) {
      throw Exception('缓存路径无效');
    }
    if (!await dir.exists()) await dir.create(recursive: true);
    await target.writeAsBytes(res.bodyBytes, flush: true);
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

/// Downloads [att] to a temp file and opens it with the system handler.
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
  final path = await downloadAttachmentToTemp(
    context,
    controller,
    att,
    onToast: onToast,
  );
  if (path == null) return;
  final serverUrl = controller.serverUrl ?? '';
  final userId = controller.session?.userId ?? 0;
  if (!LocalFilesCache.isInAccountCache(serverUrl, userId, path)) {
    const message = '附件缓存路径无效';
    if (context.mounted) {
      _notify(context, onToast, message);
    } else {
      onToast?.call(message);
    }
    return;
  }
  if (!context.mounted) {
    onToast?.call('文件已下载：$path');
    return;
  }
  await openPathExternally(context, path, onToast: onToast);
}
