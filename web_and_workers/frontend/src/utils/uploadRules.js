// Client-side mirror of the worker upload rules (worker/src/api/upload.js).
// Used to fail fast with a specific Chinese reason before hitting /api/upload.

export const BLOCKED_MIME_TYPES = new Set([
	'text/html',
	'application/xhtml+xml',
	'image/svg+xml',
	'text/javascript',
	'application/javascript',
	'text/xml',
	'application/xml'
]);

// Extension -> effective MIME used when the browser reports an empty or
// generic (application/octet-stream) type.
export const EXTENSION_MIME_TYPES = {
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

const GENERIC_MIME_TYPES = new Set([
	'',
	'application/octet-stream',
	'binary/octet-stream',
	'application/unknown'
]);

export function normalizeContentType(value) {
	return String(value || '')
		.split(';')[0]
		.trim()
		.toLowerCase();
}

export function fileExtension(filename) {
	const match = /\.([A-Za-z0-9]{1,12})$/.exec(String(filename || '').trim());
	return match ? `.${match[1].toLowerCase()}` : '';
}

export function resolveContentType(filename, rawType) {
	const normalizedRaw = normalizeContentType(rawType);
	const ext = fileExtension(filename).slice(1);
	const fromExt = ext ? EXTENSION_MIME_TYPES[ext] || '' : '';
	if (GENERIC_MIME_TYPES.has(normalizedRaw)) {
		return fromExt || normalizedRaw;
	}
	return normalizedRaw;
}

export function parseAllowedFileTypes(value) {
	const source = Array.isArray(value) ? value.join(',') : String(value || '');
	return source
		.split(',')
		.map((token) => token.trim().toLowerCase())
		.filter(Boolean);
}

export function formatMegabytes(bytes) {
	const value = Number(bytes || 0) / 1024 / 1024;
	if (!Number.isFinite(value)) {
		return '0';
	}
	return String(Number(value.toFixed(1)));
}

/**
 * Check a single file against the current site upload features.
 * @param {File} file
 * @param {{ maxUploadBytes?: number, allowedFileTypes?: string }} features
 * @returns {{ ok: true } | { ok: false, message: string }}
 */
export function checkUploadFile(file, features = {}) {
	if (!file) {
		return { ok: false, message: '未选择文件' };
	}
	const maxBytes = Number(features?.maxUploadBytes || 20 * 1024 * 1024);
	const size = Number(file.size || 0);
	if (maxBytes > 0 && size > maxBytes) {
		return {
			ok: false,
			message: `文件大小超过上限（最大 ${formatMegabytes(maxBytes)} MB，当前 ${formatMegabytes(size)} MB）`
		};
	}

	const filename = String(file.name || '');
	const rawType = normalizeContentType(file.type);
	const ext = fileExtension(filename);
	const extKey = ext.slice(1);
	// If the browser reports a generic type, fall back to the extension map
	// before running the blocked-MIME check (catches renamed .html/.svg/.js).
	const effectiveType = GENERIC_MIME_TYPES.has(rawType)
		? EXTENSION_MIME_TYPES[extKey] || rawType
		: rawType;

	if (BLOCKED_MIME_TYPES.has(rawType) || BLOCKED_MIME_TYPES.has(effectiveType)) {
		return { ok: false, message: '出于安全考虑，网页脚本/HTML/SVG 文件不允许上传' };
	}

	const allowed = parseAllowedFileTypes(features?.allowedFileTypes);
	if (!allowed.length) {
		return { ok: true };
	}

	const typeAllowed = allowed.some((token) => {
		if (token.startsWith('.')) {
			return token === ext;
		}
		return Boolean(effectiveType) && effectiveType.startsWith(token);
	});
	if (typeAllowed) {
		return { ok: true };
	}

	const typeLabel = ext || effectiveType || '未知类型';
	return {
		ok: false,
		message: `不支持上传 ${ext ? `${ext} 类型的` : '此类型的'}文件（${typeLabel}）。管理员可在「管理后台 → 系统设置 → 允许上传的文件类型」中添加 ${typeLabel}`
	};
}

export default { checkUploadFile, parseAllowedFileTypes, resolveContentType, fileExtension };
