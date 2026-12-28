/**
 * Minimal pure-JS image dimension detector.
 * Supports PNG, JPEG, GIF, and WebP (VP8 / VP8L / VP8X).
 * Returns `{ width, height }` or `null` for unsupported/malformed input.
 */

function readUint16BE(bytes, offset) {
  if (offset + 2 > bytes.length) return null;
  return (bytes[offset] << 8) | bytes[offset + 1];
}

function readUint32BE(bytes, offset) {
  if (offset + 4 > bytes.length) return null;
  return (
    bytes[offset] * 0x1000000 +
    ((bytes[offset + 1] << 16) | (bytes[offset + 2] << 8) | bytes[offset + 3])
  );
}

function readUint16LE(bytes, offset) {
  if (offset + 2 > bytes.length) return null;
  return bytes[offset] | (bytes[offset + 1] << 8);
}

function readUint32LE(bytes, offset) {
  if (offset + 4 > bytes.length) return null;
  return (
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24)
  ) >>> 0;
}

function matchesAscii(bytes, offset, text) {
  if (offset + text.length > bytes.length) return false;
  for (let i = 0; i < text.length; i += 1) {
    if (bytes[offset + i] !== text.charCodeAt(i)) return false;
  }
  return true;
}

function validSize(width, height) {
  if (!Number.isFinite(width) || !Number.isFinite(height)) return null;
  const w = Math.floor(width);
  const h = Math.floor(height);
  if (w <= 0 || h <= 0) return null;
  return { width: w, height: h };
}

function detectPng(bytes) {
  if (bytes.length < 24) return null;
  if (
    bytes[0] !== 0x89 ||
    bytes[1] !== 0x50 ||
    bytes[2] !== 0x4e ||
    bytes[3] !== 0x47 ||
    bytes[4] !== 0x0d ||
    bytes[5] !== 0x0a ||
    bytes[6] !== 0x1a ||
    bytes[7] !== 0x0a
  ) {
    return null;
  }
  if (!matchesAscii(bytes, 12, 'IHDR')) return null;
  const width = readUint32BE(bytes, 16);
  const height = readUint32BE(bytes, 20);
  return validSize(width, height);
}

function detectGif(bytes) {
  if (bytes.length < 10) return null;
  if (!matchesAscii(bytes, 0, 'GIF87a') && !matchesAscii(bytes, 0, 'GIF89a')) {
    return null;
  }
  const width = readUint16LE(bytes, 6);
  const height = readUint16LE(bytes, 8);
  return validSize(width, height);
}

function isJpegSofMarker(marker) {
  if (marker < 0xc0 || marker > 0xcf) return false;
  // 0xC4 (DHT), 0xC8 (JPG), 0xCC (DAC) are not SOF markers.
  return marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc;
}

function detectJpeg(bytes) {
  if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) return null;
  let offset = 2;
  while (offset + 1 < bytes.length) {
    if (bytes[offset] !== 0xff) {
      offset += 1;
      continue;
    }
    // Skip fill bytes.
    while (offset < bytes.length && bytes[offset] === 0xff) {
      offset += 1;
    }
    if (offset >= bytes.length) break;
    const marker = bytes[offset];
    offset += 1;

    if (marker === 0xd8 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      continue;
    }
    if (marker === 0xd9 || marker === 0xda) {
      break;
    }

    const segmentLength = readUint16BE(bytes, offset);
    if (segmentLength === null || segmentLength < 2) return null;
    if (isJpegSofMarker(marker)) {
      // offset points at length (2 bytes), then precision (1), height (2), width (2).
      const height = readUint16BE(bytes, offset + 3);
      const width = readUint16BE(bytes, offset + 5);
      return validSize(width, height);
    }
    offset += segmentLength;
  }
  return null;
}

function detectWebp(bytes) {
  if (bytes.length < 30) {
    // VP8X needs 30 bytes; other variants are handled below with their own checks.
    if (bytes.length < 16 || !matchesAscii(bytes, 0, 'RIFF') || !matchesAscii(bytes, 8, 'WEBP')) {
      return null;
    }
  }
  if (!matchesAscii(bytes, 0, 'RIFF') || !matchesAscii(bytes, 8, 'WEBP')) {
    return null;
  }

  if (matchesAscii(bytes, 12, 'VP8X')) {
    if (bytes.length < 30) return null;
    const width =
      (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16)) + 1;
    const height =
      (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16)) + 1;
    return validSize(width, height);
  }

  if (matchesAscii(bytes, 12, 'VP8L')) {
    if (bytes.length < 25) return null;
    if (bytes[20] !== 0x2f) return null;
    const bits = readUint32LE(bytes, 21);
    if (bits === null) return null;
    const width = (bits & 0x3fff) + 1;
    const height = ((bits >> 14) & 0x3fff) + 1;
    return validSize(width, height);
  }

  if (matchesAscii(bytes, 12, 'VP8 ')) {
    if (bytes.length < 30) return null;
    // Key frame start code 9d 01 2a at offset 23..25.
    if (bytes[23] !== 0x9d || bytes[24] !== 0x01 || bytes[25] !== 0x2a) {
      return null;
    }
    const width = readUint16LE(bytes, 26);
    const height = readUint16LE(bytes, 28);
    if (width === null || height === null) return null;
    return validSize(width & 0x3fff, height & 0x3fff);
  }

  return null;
}

export function detectImageSize(input) {
  try {
    const bytes = input instanceof Uint8Array ? input : new Uint8Array(input || []);
    if (bytes.length < 10) {
      return null;
    }

    const png = detectPng(bytes);
    if (png) return png;

    const gif = detectGif(bytes);
    if (gif) return gif;

    const jpeg = detectJpeg(bytes);
    if (jpeg) return jpeg;

    const webp = detectWebp(bytes);
    if (webp) return webp;

    return null;
  } catch {
    return null;
  }
}
