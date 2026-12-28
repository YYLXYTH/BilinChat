// Small browser helpers shared by the image viewer, message list and context menu.

export async function copyText(text) {
	const value = String(text ?? '');
	if (!value) {
		return false;
	}
	try {
		if (navigator.clipboard?.writeText) {
			await navigator.clipboard.writeText(value);
			return true;
		}
	} catch {
		// fall through to the legacy path
	}
	try {
		const textarea = document.createElement('textarea');
		textarea.value = value;
		textarea.setAttribute('readonly', '');
		textarea.style.position = 'fixed';
		textarea.style.top = '0';
		textarea.style.left = '0';
		textarea.style.opacity = '0';
		textarea.style.pointerEvents = 'none';
		document.body.appendChild(textarea);
		textarea.focus();
		textarea.select();
		textarea.setSelectionRange(0, value.length);
		const ok = document.execCommand('copy');
		textarea.remove();
		return ok;
	} catch {
		return false;
	}
}

function triggerAnchorDownload(href, filename, newTab = false) {
	const link = document.createElement('a');
	link.href = href;
	link.download = filename || 'download';
	link.rel = 'noopener';
	if (newTab) {
		link.target = '_blank';
	}
	link.style.display = 'none';
	document.body.appendChild(link);
	link.click();
	link.remove();
}

/**
 * Save a same-origin attachment with its original filename.
 * Fetches the blob first so the `download` attribute is honoured; falls back
 * to a `?download=1` anchor when fetch fails.
 * @returns {Promise<boolean>} true when the blob download succeeded
 */
export async function downloadFile(url, filename) {
	const name = filename || 'download';
	if (!url) {
		return false;
	}
	try {
		const response = await fetch(url, { credentials: 'include' });
		if (!response.ok) {
			throw new Error('下载失败');
		}
		const blob = await response.blob();
		const objectUrl = URL.createObjectURL(blob);
		triggerAnchorDownload(objectUrl, name, false);
		setTimeout(() => URL.revokeObjectURL(objectUrl), 4000);
		return true;
	} catch {
		const fallback = `${url}${url.includes('?') ? '&' : '?'}download=1`;
		triggerAnchorDownload(fallback, name, true);
		return false;
	}
}

async function blobToPng(blob) {
	if (blob.type === 'image/png') {
		return blob;
	}
	const bitmap = await createImageBitmap(blob);
	const canvas = document.createElement('canvas');
	canvas.width = bitmap.width;
	canvas.height = bitmap.height;
	const context = canvas.getContext('2d');
	if (!context) {
		throw new Error('无法处理图片');
	}
	context.drawImage(bitmap, 0, 0);
	if (typeof bitmap.close === 'function') {
		bitmap.close();
	}
	const png = await new Promise((resolve) => canvas.toBlob(resolve, 'image/png'));
	if (!png) {
		throw new Error('无法转换图片');
	}
	return png;
}

/**
 * Copy an image to the clipboard. Falls back to copying its absolute URL.
 * @returns {Promise<'image' | 'url'>}
 */
export async function copyImage(url) {
	const absoluteUrl = new URL(url, window.location.origin).href;
	if (typeof ClipboardItem !== 'undefined' && navigator.clipboard?.write) {
		try {
			const response = await fetch(url, { credentials: 'include' });
			if (!response.ok) {
				throw new Error('读取图片失败');
			}
			const blob = await response.blob();
			const png = await blobToPng(blob);
			await navigator.clipboard.write([new ClipboardItem({ 'image/png': png })]);
			return 'image';
		} catch {
			// fall through to URL copy
		}
	}
	const ok = await copyText(absoluteUrl);
	if (!ok) {
		throw new Error('复制失败，请手动复制图片链接');
	}
	return 'url';
}
