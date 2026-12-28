// Client-side upload validation mirroring the Worker's upload rules.
// Pure Dart: safe to import from unit tests without Flutter bindings.

import 'api_client.dart';
import 'models.dart';

class UploadCheckResult {
  const UploadCheckResult._({
    required this.allowed,
    this.code = '',
    this.message = '',
  });

  const UploadCheckResult.ok() : this._(allowed: true);

  const UploadCheckResult.rejected(String code, String message)
      : this._(allowed: false, code: code, message: message);

  final bool allowed;
  final String code;
  final String message;
}

/// MIME types that are always rejected regardless of the allow-list.
const Set<String> kBlockedUploadMimes = <String>{
  'text/html',
  'application/xhtml+xml',
  'image/svg+xml',
  'text/javascript',
  'application/javascript',
  'text/xml',
  'application/xml',
};

const String kBlockedUploadMessage = '出于安全考虑，网页脚本/HTML/SVG 文件不允许上传';

const Map<String, String> _extraMimeByExt = <String, String>{
  'html': 'text/html',
  'htm': 'text/html',
  'xhtml': 'application/xhtml+xml',
  'svg': 'image/svg+xml',
  'js': 'application/javascript',
  'mjs': 'application/javascript',
  'xml': 'text/xml',
  'txt': 'text/plain',
  'log': 'text/plain',
  'md': 'text/markdown',
  'csv': 'text/csv',
  'json': 'application/json',
  'yaml': 'text/yaml',
  'yml': 'text/yaml',
  'pdf': 'application/pdf',
  '7z': 'application/x-7z-compressed',
  'rar': 'application/vnd.rar',
  'apk': 'application/vnd.android.package-archive',
  'exe': 'application/x-msdownload',
  'jar': 'application/java-archive',
  'zip': 'application/zip',
};

/// Lowercase extension including the leading dot (e.g. `.jar`), or `''`.
String uploadExtensionOf(String filename) {
  final base = filename.replaceAll('\\', '/').split('/').last.trim();
  final dot = base.lastIndexOf('.');
  if (dot <= 0 || dot >= base.length - 1) return '';
  final ext = base.substring(dot).toLowerCase();
  if (!RegExp(r'^\.[a-z0-9]{1,12}$').hasMatch(ext)) return '';
  return ext;
}

String _normalizeMime(String raw) {
  var mime = raw.trim().toLowerCase();
  final semi = mime.indexOf(';');
  if (semi >= 0) mime = mime.substring(0, semi).trim();
  return mime;
}

/// Resolves the effective MIME type for [filename]: the caller-provided type
/// when it is specific, otherwise a lookup by extension.
String effectiveUploadMime(String filename, String? mimeType) {
  final provided = _normalizeMime(mimeType ?? '');
  if (provided.isNotEmpty && provided != 'application/octet-stream') {
    return provided;
  }
  final ext = uploadExtensionOf(filename).replaceFirst('.', '');
  if (ext.isEmpty) return provided.isEmpty ? 'application/octet-stream' : provided;
  final extra = _extraMimeByExt[ext];
  if (extra != null) return extra;
  final mapped = contentTypeForFileName(filename);
  if (mapped.isNotEmpty && mapped != 'application/octet-stream') return mapped;
  return 'application/octet-stream';
}

String _formatMb(int bytes) {
  final mb = bytes / (1024 * 1024);
  if ((mb - mb.roundToDouble()).abs() < 0.05) return mb.round().toString();
  return mb.toStringAsFixed(1);
}

String _unsupportedMessage(String token) =>
    '不支持上传 $token 类型的文件。管理员可在「管理后台 → 系统设置 → 允许上传的文件类型」中添加 $token';

/// Validates a single file against the site's upload limits.
UploadCheckResult checkUpload({
  required String filename,
  required int size,
  String? mimeType,
  required SiteFeatures features,
}) {
  final maxBytes = features.maxUploadBytes;
  if (maxBytes > 0 && size > maxBytes) {
    return UploadCheckResult.rejected(
      'PAYLOAD_TOO_LARGE',
      '文件大小超过上限（最大 ${_formatMb(maxBytes)} MB，当前 ${_formatMb(size)} MB）',
    );
  }

  final ext = uploadExtensionOf(filename);
  final mime = effectiveUploadMime(filename, mimeType);

  if (kBlockedUploadMimes.contains(mime)) {
    return const UploadCheckResult.rejected('BLOCKED_TYPE', kBlockedUploadMessage);
  }

  final tokens = features.allowedFileTypes
      .split(',')
      .map((t) => t.trim().toLowerCase())
      .where((t) => t.isNotEmpty)
      .toList();
  if (tokens.isEmpty) return const UploadCheckResult.ok();

  var allowed = false;
  for (final token in tokens) {
    if (token.startsWith('.')) {
      if (ext.isNotEmpty && ext == token) {
        allowed = true;
        break;
      }
    } else if (mime.startsWith(token)) {
      allowed = true;
      break;
    }
  }
  if (allowed) return const UploadCheckResult.ok();

  final token = ext.isEmpty ? '无扩展名' : ext;
  return UploadCheckResult.rejected('UNSUPPORTED_TYPE', _unsupportedMessage(token));
}
