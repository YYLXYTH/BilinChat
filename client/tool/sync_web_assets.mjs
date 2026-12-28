// Derive native client resources from the Web frontend's public assets.
//
// Source of truth (do not hand-draw client placeholders):
//   web_and_workers/frontend/public/logo.svg
//   web_and_workers/frontend/public/new_message.mp3
//
// Windows needs PNG/ICO and Win32 PlaySoundW needs WAV, so we rasterize the
// SVG at the sizes each platform expects and decode the MP3 to PCM WAV.
import { spawnSync } from 'node:child_process';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const clientDir = path.resolve(here, '..');
const repoDir = path.resolve(clientDir, '..');
const webDir = path.join(repoDir, 'web_and_workers');
const webPublic = path.join(webDir, 'frontend', 'public');

const requireFromWeb = createRequire(path.join(webDir, 'package.json'));
const sharp = requireFromWeb('sharp');

const logoSvg = await readFile(path.join(webPublic, 'logo.svg'));

async function renderLogoPng(size) {
  return sharp(logoSvg, { density: 384 })
    .resize(size, size, {
      fit: 'contain',
      background: { r: 0, g: 0, b: 0, alpha: 0 },
    })
    .png()
    .toBuffer();
}

async function writeAsset(relativePath, data) {
  const target = path.join(clientDir, relativePath);
  await mkdir(path.dirname(target), { recursive: true });
  await writeFile(target, data);
  console.log(`synced ${relativePath} (${data.length} bytes)`);
}

await writeAsset('assets/icon.png', await renderLogoPng(512));
await writeAsset('assets/tray_icon.png', await renderLogoPng(32));

// Multi-resolution Windows ICO (PNG-compressed frames, supported since Vista).
const icoSizes = [16, 24, 32, 48, 64, 128, 256];
const icoFrames = [];
for (const size of icoSizes) {
  icoFrames.push({ size, data: await renderLogoPng(size) });
}
const icoHeader = Buffer.alloc(6);
icoHeader.writeUInt16LE(0, 0);
icoHeader.writeUInt16LE(1, 2);
icoHeader.writeUInt16LE(icoFrames.length, 4);
const icoDir = Buffer.alloc(16 * icoFrames.length);
let offset = 6 + icoDir.length;
icoFrames.forEach(({ size, data }, index) => {
  const base = index * 16;
  icoDir.writeUInt8(size >= 256 ? 0 : size, base);
  icoDir.writeUInt8(size >= 256 ? 0 : size, base + 1);
  icoDir.writeUInt8(0, base + 2);
  icoDir.writeUInt8(0, base + 3);
  icoDir.writeUInt16LE(1, base + 4);
  icoDir.writeUInt16LE(32, base + 6);
  icoDir.writeUInt32LE(data.length, base + 8);
  icoDir.writeUInt32LE(offset, base + 12);
  offset += data.length;
});
const ico = Buffer.concat([icoHeader, icoDir, ...icoFrames.map((frame) => frame.data)]);
await writeAsset('windows/runner/resources/app_icon.ico', ico);

const androidIcons = {
  'mipmap-mdpi': 48,
  'mipmap-hdpi': 72,
  'mipmap-xhdpi': 96,
  'mipmap-xxhdpi': 144,
  'mipmap-xxxhdpi': 192,
};
for (const [folder, size] of Object.entries(androidIcons)) {
  await writeAsset(`android/app/src/main/res/${folder}/ic_launcher.png`, await renderLogoPng(size));
}

const ffmpeg = process.env.FFMPEG_PATH || 'ffmpeg';
const wavPath = path.join(clientDir, 'assets', 'notification.wav');
const result = spawnSync(
  ffmpeg,
  [
    '-y',
    '-loglevel',
    'error',
    '-i',
    path.join(webPublic, 'new_message.mp3'),
    '-vn',
    '-acodec',
    'pcm_s16le',
    wavPath,
  ],
  { stdio: 'inherit' },
);
if (result.error) throw result.error;
if (result.status !== 0) {
  throw new Error(`ffmpeg exited with code ${result.status}`);
}
console.log('synced assets/notification.wav from web_and_workers/frontend/public/new_message.mp3');
