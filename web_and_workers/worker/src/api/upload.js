import { getRuntimeConfig } from '../db.js';
import { detectImageSize } from '../image-size.js';
import { checkRateLimit } from '../rate-limit.js';
import { parseAllowedFileTypes } from '../runtime-config.js';
import { errorResponse, publicFileUrl, randomToken } from '../utils.js';

const AVATAR_CACHE_CONTROL = 'public, max-age=31536000, immutable';
const AUTO_MEDIA_CACHE_CONTROL = 'private, max-age=31536000, immutable';
const NO_STORE_CACHE_CONTROL = 'no-store';
const UPLOAD_RATE_LIMIT = 60;
const UPLOAD_RATE_WINDOW_SECONDS = 60;
const BLOCKED_MIME_TYPES = new Set([
  'text/html',
  'application/xhtml+xml',
  'image/svg+xml',
  'text/javascript',
  'application/javascript',
  'text/xml',
  'application/xml'
]);
const MIME_EXTENSIONS = {
  'image/png': 'png',
  'image/jpeg': 'jpg',
  'image/jpg': 'jpg',
  'image/gif': 'gif',
  'image/webp': 'webp',
  'image/bmp': 'bmp',
  'image/avif': 'avif',
  'video/mp4': 'mp4',
  'video/webm': 'webm',
  'video/quicktime': 'mov',
  'audio/mpeg': 'mp3',
  'audio/mp4': 'm4a',
  'audio/ogg': 'ogg',
  'audio/wav': 'wav',
  'audio/webm': 'webm',
  'application/pdf': 'pdf',
  'text/plain': 'txt',
  'text/csv': 'csv',
  'application/zip': 'zip',
  'application/json': 'json',
  'application/java-archive': 'jar'
};
const EXTENSION_MIME_TYPES = {
  jpg: 'image/jpeg',
  jpeg: 'image/jpeg',
  png: 'image/png',
  gif: 'image/gif',
  webp: 'image/webp',
  bmp: 'image/bmp',
  avif: 'image/avif',
  svg: 'image/svg+xml',
  mp4: 'video/mp4',
  webm: 'video/webm',
  mov: 'video/quicktime',
  mkv: 'video/x-matroska',
  m4v: 'video/x-m4v',
  mp3: 'audio/mpeg',
  wav: 'audio/wav',
  m4a: 'audio/mp4',
  ogg: 'audio/ogg',
  pdf: 'application/pdf',
  txt: 'text/plain',
  md: 'text/markdown',
  log: 'text/plain',
  csv: 'text/csv',
  json: 'application/json',
  yaml: 'text/yaml',
  yml: 'text/yaml',
  zip: 'application/zip',
  jar: 'application/java-archive',
  '7z': 'application/x-7z-compressed',
  rar: 'application/vnd.rar',
  apk: 'application/vnd.android.package-archive',
  exe: 'application/vnd.microsoft.portable-executable',
  doc: 'application/msword',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xls: 'application/vnd.ms-excel',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ppt: 'application/vnd.ms-powerpoint',
  pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  html: 'text/html',
  htm: 'text/html',
  xml: 'application/xml',
  js: 'text/javascript'
};

function resolveContentType(filename, rawType) {
  const normalizedRaw = normalizeContentType(rawType);
  const match = /\.([A-Za-z0-9]{1,12})$/.exec(String(filename || '').trim());
  const fromExt = match ? EXTENSION_MIME_TYPES[match[1].toLowerCase()] : '';
  if (
    !normalizedRaw ||
    normalizedRaw === 'application/octet-stream' ||
    normalizedRaw === 'binary/octet-stream' ||
    normalizedRaw === 'application/unknown'
  ) {
    return fromExt || normalizedRaw;
  }
  return normalizedRaw;
}

function normalizeContentType(value) {
  return String(value || '')
    .split(';')[0]
    .trim()
    .toLowerCase();
}

function isAutoCachedMediaType(contentType) {
  return contentType.startsWith('image/') || contentType.startsWith('audio/');
}

export function resolveFileCacheControl({ isAvatar, contentType, download = false }) {
  if (download) {
    return NO_STORE_CACHE_CONTROL;
  }
  if (isAvatar) {
    return AVATAR_CACHE_CONTROL;
  }
  return isAutoCachedMediaType(contentType)
    ? AUTO_MEDIA_CACHE_CONTROL
    : NO_STORE_CACHE_CONTROL;
}

function isInlineContentType(contentType) {
  if (!contentType) {
    return false;
  }
  if (contentType === 'application/pdf' || contentType === 'text/plain') {
    return true;
  }
  if (contentType.startsWith('image/')) {
    return contentType !== 'image/svg+xml';
  }
  if (contentType.startsWith('video/')) {
    return true;
  }
  if (contentType.startsWith('audio/')) {
    return true;
  }
  return false;
}

function sanitizeFilename(value) {
  const cleaned = Array.from(String(value || '').trim().replace(/[/\\]/g, '_'))
    .filter((ch) => {
      const code = ch.charCodeAt(0);
      return code > 0x1f && code !== 0x7f;
    })
    .join('');
  return cleaned.slice(0, 180) || 'file';
}

function contentDispositionValue(kind, filename) {
  const safeUtf8 = sanitizeFilename(filename);
  const safeAscii = safeUtf8
    .replace(/[^\x20-\x7E]/g, '')
    .replace(/"/g, '')
    .trim()
    .slice(0, 150) || 'file';
  return `${kind}; filename="${safeAscii}"; filename*=UTF-8''${encodeURIComponent(safeUtf8)}`;
}

function clampDimension(value) {
  const numeric = Number(value);
  if (!Number.isFinite(numeric)) {
    return null;
  }
  const rounded = Math.floor(numeric);
  if (rounded < 1 || rounded > 20000) {
    return null;
  }
  return rounded;
}

function uploadError(message, status = 400, code = 'VALIDATION') {
  const error = new Error(message);
  error.status = status;
  error.code = code;
  return error;
}

function fileExtension(name) {
  const match = /\.([A-Za-z0-9]{1,12})$/.exec(String(name || '').trim());
  return match ? `.${match[1].toLowerCase()}` : '';
}

function isTypeAllowed(allowed, contentType, filename) {
  if (!allowed.length) return true;
  const ext = fileExtension(filename);
  return allowed.some((token) =>
    token.startsWith('.') ? token === ext : Boolean(contentType) && contentType.startsWith(token)
  );
}

export function validateUploadRules(settings, { filename, contentType, size }) {
  const maxFileSize = Number(settings.maxUploadBytes || 0);
  if (maxFileSize > 0 && size > maxFileSize) {
    throw uploadError(
      `文件大小不能超过 ${Math.round(maxFileSize / 1024 / 1024)}MB（当前 ${(size / 1024 / 1024).toFixed(1)}MB）`,
      413,
      'PAYLOAD_TOO_LARGE'
    );
  }

  if (BLOCKED_MIME_TYPES.has(contentType)) {
    throw uploadError('出于安全考虑，网页脚本/HTML/SVG 文件不允许上传');
  }

  const allowed = parseAllowedFileTypes(settings.allowedFileTypes);
  if (!isTypeAllowed(allowed, contentType, filename)) {
    const ext = fileExtension(filename);
    throw uploadError(
      `不支持上传 ${ext ? `${ext} 类型的` : '此类型的'}文件。管理员可在「管理后台 → 系统设置 → 允许上传的文件类型」中添加 ${ext || contentType}`
    );
  }
}

function deriveExtension(filename, contentType) {
  const match = /\.([A-Za-z0-9]{1,8})$/.exec(String(filename || '').trim());
  if (match) {
    return `.${match[1].toLowerCase()}`;
  }
  const mapped = MIME_EXTENSIONS[contentType];
  return mapped ? `.${mapped}` : '';
}

function parseRangeHeader(header, size) {
  const text = String(header || '').trim();
  if (!text) {
    return { type: 'none' };
  }
  const match = /^bytes=(\d*)-(\d*)$/i.exec(text);
  if (!match) {
    return { type: 'invalid' };
  }
  const startRaw = match[1];
  const endRaw = match[2];
  if (!startRaw && !endRaw) {
    return { type: 'invalid' };
  }
  if (!Number.isFinite(size) || size <= 0) {
    return { type: 'invalid' };
  }

  if (!startRaw) {
    const suffix = Number(endRaw);
    if (!Number.isFinite(suffix) || suffix <= 0) {
      return { type: 'invalid' };
    }
    const length = Math.min(Math.floor(suffix), size);
    const offset = size - length;
    return {
      type: 'range',
      offset,
      length,
      start: offset,
      end: size - 1
    };
  }

  const start = Number(startRaw);
  if (!Number.isFinite(start) || start < 0 || start >= size) {
    return { type: 'invalid' };
  }
  let end = endRaw === '' ? size - 1 : Number(endRaw);
  if (!Number.isFinite(end) || end < start) {
    return { type: 'invalid' };
  }
  end = Math.min(Math.floor(end), size - 1);
  return {
    type: 'range',
    offset: Math.floor(start),
    length: end - Math.floor(start) + 1,
    start: Math.floor(start),
    end
  };
}

function formatEtag(value) {
  const text = String(value || '').trim();
  if (!text) {
    return '';
  }
  if (text.startsWith('"') || text.startsWith('W/"')) {
    return text;
  }
  return `"${text}"`;
}

export function registerUploadRoutes(app) {
  app.post('/api/upload', async (c) => {
    const session = c.get('session');
    const rate = await checkRateLimit(c.env, {
      bucket: 'upload',
      key: String(session.userId),
      limit: UPLOAD_RATE_LIMIT,
      windowSeconds: UPLOAD_RATE_WINDOW_SECONDS
    });
    if (!rate.allowed) {
      return errorResponse(
        '操作太频繁，请稍后再试',
        429,
        'RATE_LIMITED',
        { 'Retry-After': String(rate.retryAfter) }
      );
    }

    if (!c.env.FILES) {
      return errorResponse('文件存储未配置', 503, 'UPLOAD_FAILED');
    }

    let settings;
    try {
      settings = await getRuntimeConfig(c.env.DB);
    } catch (error) {
      console.error('load runtime config failed', error);
      return errorResponse('读取站点配置失败，请稍后再试', 500, 'INTERNAL');
    }

    // Reject oversized bodies by Content-Length BEFORE parsing multipart body.
    const contentLength = Number(c.req.header('content-length') || 0);
    if (
      Number.isFinite(contentLength) &&
      contentLength > settings.maxUploadBytes + 128 * 1024
    ) {
      return errorResponse(
        `文件大小不能超过 ${Math.round(settings.maxUploadBytes / 1024 / 1024)}MB`,
        413,
        'PAYLOAD_TOO_LARGE'
      );
    }

    let form;
    try {
      form = await c.req.raw.formData();
    } catch {
      return errorResponse('上传请求格式无效', 400, 'VALIDATION');
    }

    const file = form.get('file');
    if (
      !file ||
      typeof file !== 'object' ||
      typeof file.arrayBuffer !== 'function' ||
      typeof file.size !== 'number'
    ) {
      return errorResponse('请选择要上传的文件', 400, 'VALIDATION');
    }
    if (file.size <= 0) {
      return errorResponse('文件不能为空', 400, 'VALIDATION');
    }

    const contentType = resolveContentType(file.name, file.type);
    try {
      validateUploadRules(settings, {
        filename: file.name,
        contentType,
        size: file.size
      });
    } catch (error) {
      return errorResponse(
        error.message || '文件校验失败',
        error.status || 400,
        error.code || 'VALIDATION'
      );
    }

    const purposeRaw = String(form.get('purpose') || 'attachment').trim().toLowerCase();
    if (purposeRaw && purposeRaw !== 'avatar' && purposeRaw !== 'attachment') {
      return errorResponse('上传用途无效', 400, 'VALIDATION');
    }
    const purpose = purposeRaw === 'avatar' ? 'avatar' : 'attachment';

    if (!contentType) {
      return errorResponse('该文件类型不允许上传', 400, 'VALIDATION');
    }
    if (purpose === 'avatar' && !contentType.startsWith('image/')) {
      return errorResponse('头像必须是图片文件', 400, 'VALIDATION');
    }

    let buffer;
    try {
      buffer = new Uint8Array(await file.arrayBuffer());
    } catch {
      return errorResponse('读取上传文件失败', 400, 'VALIDATION');
    }
    if (!buffer.length) {
      return errorResponse('文件不能为空', 400, 'VALIDATION');
    }

    let width = null;
    let height = null;
    if (contentType.startsWith('image/')) {
      const detected = detectImageSize(buffer);
      if (detected) {
        width = clampDimension(detected.width);
        height = clampDimension(detected.height);
      }
      if (width === null || height === null) {
        width = clampDimension(form.get('width'));
        height = clampDimension(form.get('height'));
      }
    }

    const originalName = sanitizeFilename(
      typeof file.name === 'string' && file.name.trim() ? file.name : 'file'
    );
    const ext = deriveExtension(originalName, contentType);
    const now = new Date();
    const year = String(now.getUTCFullYear());
    const month = String(now.getUTCMonth() + 1).padStart(2, '0');
    const prefix = purpose === 'avatar' ? 'avatars' : 'attachments';
    const key = `${prefix}/${year}/${month}/${randomToken(16)}${ext}`;

    try {
      await c.env.FILES.put(key, buffer, {
        httpMetadata: {
          contentType,
          cacheControl: resolveFileCacheControl({
            isAvatar: purpose === 'avatar',
            contentType
          })
        },
        customMetadata: {
          name: encodeURIComponent(originalName),
          uploader: String(session.userId)
        }
      });
    } catch (error) {
      console.error('R2 put failed', error);
      return errorResponse('文件上传失败，请稍后再试', 500, 'UPLOAD_FAILED');
    }

    return c.json({
      file: {
        key,
        url: publicFileUrl(key),
        name: originalName,
        type: contentType,
        size: file.size,
        width: width || null,
        height: height || null
      }
    });
  });

  app.on(['GET', 'HEAD'], '/files/:key{.+}', async (c) => {
    let key;
    try {
      const pathname = new URL(c.req.url).pathname;
      key = decodeURIComponent(pathname.slice('/files/'.length));
    } catch {
      return errorResponse('文件不存在', 404, 'NOT_FOUND');
    }

    if (
      !/^(attachments|avatars)\/[A-Za-z0-9/_\-.]+$/.test(key) ||
      key.includes('..') ||
      key.includes('//')
    ) {
      return errorResponse('文件不存在', 404, 'NOT_FOUND');
    }

    if (!c.env.FILES) {
      return errorResponse('文件不存在', 404, 'NOT_FOUND');
    }

    const rangeHeader = c.req.header('range');
    let head = null;
    let parsedRange = { type: 'none' };
    if (rangeHeader) {
      head = await c.env.FILES.head(key);
      if (!head) {
        return errorResponse('文件不存在', 404, 'NOT_FOUND');
      }
      parsedRange = parseRangeHeader(rangeHeader, Number(head.size || 0));
      if (parsedRange.type === 'invalid') {
        return new Response('Requested Range Not Satisfiable', {
          status: 416,
          headers: {
            'Content-Range': `bytes */${Number(head.size || 0)}`,
            'Accept-Ranges': 'bytes'
          }
        });
      }
    }

    let object;
    try {
      object =
        parsedRange.type === 'range'
          ? await c.env.FILES.get(key, {
              range: { offset: parsedRange.offset, length: parsedRange.length }
            })
          : await c.env.FILES.get(key);
    } catch (error) {
      console.error('R2 get failed', error);
      return errorResponse('文件读取失败', 500, 'INTERNAL');
    }

    if (!object) {
      return errorResponse('文件不存在', 404, 'NOT_FOUND');
    }

    const httpMetadata = object.httpMetadata || head?.httpMetadata || {};
    const customMetadata = object.customMetadata || head?.customMetadata || {};
    const storedType = normalizeContentType(httpMetadata.contentType) || 'application/octet-stream';
    const download = c.req.query('download') === '1';
    const inline = download ? false : isInlineContentType(storedType);
    const responseType = inline
      ? storedType === 'text/plain'
        ? 'text/plain; charset=utf-8'
        : storedType
      : 'application/octet-stream';

    let filename = 'file';
    const rawName = customMetadata?.name;
    if (typeof rawName === 'string' && rawName) {
      try {
        filename = decodeURIComponent(rawName);
      } catch {
        filename = rawName;
      }
    }

    const totalSize = head ? Number(head.size || 0) : Number(object.size || 0);
    const isRange = parsedRange.type === 'range';
    const headers = new Headers();
    headers.set('Content-Type', responseType);
    headers.set(
      'Content-Disposition',
      contentDispositionValue(inline ? 'inline' : 'attachment', filename)
    );
    headers.set(
      'Cache-Control',
      resolveFileCacheControl({
        isAvatar: key.startsWith('avatars/'),
        contentType: storedType,
        download
      })
    );
    headers.set('Accept-Ranges', 'bytes');
    headers.set('X-Content-Type-Options', 'nosniff');
    if (!inline) {
      headers.set('Content-Security-Policy', "default-src 'none'");
    }

    const etag = formatEtag(object.etag || head?.etag);
    if (etag) {
      headers.set('ETag', etag);
    }

    if (isRange) {
      headers.set('Content-Range', `bytes ${parsedRange.start}-${parsedRange.end}/${totalSize}`);
      headers.set('Content-Length', String(parsedRange.length));
    } else {
      headers.set('Content-Length', String(totalSize));
    }

    const isHead = c.req.method === 'HEAD';
    const body = isHead ? null : object.body ?? null;
    return new Response(body, {
      status: isRange ? 206 : 200,
      headers
    });
  });
}
