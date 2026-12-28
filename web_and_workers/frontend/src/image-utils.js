/**
 * Downscale raster images in the browser before upload (avatars / site icons).
 * Falls back to the original file whenever anything is unsupported.
 */
export async function shrinkImageFile(file, { maxSize = 512, quality = 0.86 } = {}) {
	if (!file || !String(file.type || '').startsWith('image/')) {
		return file;
	}
	if (String(file.type).includes('svg')) {
		return file;
	}

	try {
		if (typeof document === 'undefined' || typeof createImageBitmap !== 'function') {
			return file;
		}
		const bitmap = await createImageBitmap(file);
		const sourceWidth = bitmap.width || 0;
		const sourceHeight = bitmap.height || 0;
		const longestSide = Math.max(sourceWidth, sourceHeight);
		if (!longestSide) {
			bitmap.close?.();
			return file;
		}

		const scale = Math.min(1, maxSize / longestSide);
		const width = Math.max(1, Math.round(sourceWidth * scale));
		const height = Math.max(1, Math.round(sourceHeight * scale));

		if (scale === 1 && file.type === 'image/jpeg' && file.size <= 400 * 1024) {
			bitmap.close?.();
			return file;
		}

		const canvas = document.createElement('canvas');
		canvas.width = width;
		canvas.height = height;
		const context = canvas.getContext('2d');
		if (!context) {
			bitmap.close?.();
			return file;
		}
		context.drawImage(bitmap, 0, 0, width, height);
		bitmap.close?.();

		const blob = await new Promise((resolve) => {
			canvas.toBlob(resolve, 'image/jpeg', quality);
		});
		if (!blob) {
			return file;
		}

		const baseName = String(file.name || 'image').replace(/\.[^.]+$/, '') || 'image';
		return new File([blob], `${baseName}.jpg`, {
			type: 'image/jpeg',
			lastModified: Date.now()
		});
	} catch {
		return file;
	}
}
