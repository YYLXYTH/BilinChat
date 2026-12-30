#!/usr/bin/env node
/**
 * 自动配置 Cloudflare Realtime SFU（及可选 TURN）凭据：
 *   1. 解析 CLOUDFLARE_API_TOKEN（缺省时回退到本机 wrangler OAuth 登录态，权限不足会明确提示）；
 *   2. 解析 CLOUDFLARE_ACCOUNT_ID（缺省时从 `wrangler whoami` 输出或 OAuth token 解析）；
 *   3. 创建或复用同名 SFU App（POST/GET /accounts/{id}/realtime/sfu_apps），
 *      将 uid → REALTIME_SFU_APP_ID、创建时返回的 secret → REALTIME_SFU_BEARER_TOKEN；
 *   4. 默认同时创建或复用 TURN Key（POST/GET /accounts/{id}/realtime/turn_keys，--no-turn 可关闭），
 *      将 uid → REALTIME_TURN_KEY_ID、secret → REALTIME_TURN_KEY_SECRET；
 *   5. 通过 `wrangler secret put <NAME>`（stdin 传入值，cwd=web_and_workers）写入 Worker bilinchat。
 *
 * 注意：SFU App Secret 与 TURN Key Secret 仅在创建（或 SFU rotate）时返回，无法事后查询。
 * 复用已有 App/Key 时若无法取得 secret，脚本不会覆盖对应的 Worker secret，并会给出提示。
 *
 * 用法：
 *   CLOUDFLARE_API_TOKEN=... CLOUDFLARE_ACCOUNT_ID=... node scripts/setup-sfu.mjs
 * 可选参数：
 *   --app-name <name>   SFU 应用名称（默认 bilinchat，也可用环境变量 REALTIME_SFU_APP_NAME）
 *   --with-turn         同时配置 TURN Key（默认开启）
 *   --no-turn           不配置 TURN Key
 *   --skip-secrets      只创建/查询应用，不执行 wrangler secret put
 *   --dry-run           只打印计划（不创建资源、不写 secret、不输出任何 secret 值）
 *   --rotate-secret     复用已有同名 SFU App 时主动轮换 App Secret（旧 secret 最多 7 天内仍有效）
 * 可选环境变量（用于复用已有 App/TURN Key 时补全 secret）：
 *   REALTIME_SFU_BEARER_TOKEN / REALTIME_TURN_KEY_SECRET / REALTIME_SFU_APP_ID / REALTIME_TURN_KEY_ID
 *   --ensure           确保模式（默认开启，--no-ensure 关闭）：先检查 Worker 已有 secrets，齐全则跳过；缺哪个补哪个。
 * 说明：本脚本出错时返回非零退出码（部署脚本会通过 && 中止后续 deploy），不会自动执行 deploy。
 */
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const scriptDir = dirname(fileURLToPath(import.meta.url));
const rootDir = resolve(scriptDir, '..');
const API = 'https://api.cloudflare.com/client/v4';
const WORKER_NAME = 'bilinchat';
const APP_NAME_DEFAULT = 'bilinchat';

const args = process.argv.slice(2);
const ensureMode = !args.includes('--no-ensure');
const skipSecrets = args.includes('--skip-secrets');
const dryRun = args.includes('--dry-run');
const rotateSecret = args.includes('--rotate-secret');

function argValue(flag, fallback) {
	const idx = args.indexOf(flag);
	if (idx !== -1 && args[idx + 1] && !args[idx + 1].startsWith('--')) {
		return args[idx + 1];
	}
	const inline = args.find((a) => a.startsWith(`${flag}=`));
	if (inline) {
		return inline.slice(flag.length + 1);
	}
	return fallback;
}

const appName = String(
	argValue('--app-name', process.env.REALTIME_SFU_APP_NAME || APP_NAME_DEFAULT)
).trim() || APP_NAME_DEFAULT;
const turnKeyName = String(argValue('--turn-key-name', `${appName}-turn`)).trim();
const withTurn = args.includes('--no-turn') ? false : true;

function wranglerCommand(wranglerArgs) {
	const localBin = join(rootDir, 'node_modules', 'wrangler', 'bin', 'wrangler.js');
	if (existsSync(localBin)) {
		return { file: process.execPath, argv: [localBin, ...wranglerArgs] };
	}
	return {
		file: process.platform === 'win32' ? 'npx.cmd' : 'npx',
		argv: ['wrangler', ...wranglerArgs]
	};
}

function runWrangler(wranglerArgs, { input, capture = false } = {}) {
	const { file, argv } = wranglerCommand(wranglerArgs);
	return execFileSync(file, argv, {
		cwd: rootDir,
		input,
		encoding: 'utf8',
		stdio:
			input !== undefined
				? ['pipe', capture ? 'pipe' : 'inherit', capture ? 'pipe' : 'inherit']
				: ['ignore', 'pipe', 'pipe']
	});
}

function listWorkerSecretNames() {
	try {
		const out = runWrangler(['secret', 'list', '--name', WORKER_NAME], { capture: true });
		const start = String(out || '').indexOf('[');
		if (start === -1) return new Set();
		const parsed = JSON.parse(String(out).slice(start));
		return new Set((Array.isArray(parsed) ? parsed : []).map((item) => String(item?.name || '')));
	} catch (error) {
		console.warn(`[sfu] 读取 Worker ${WORKER_NAME} 现有 secrets 失败，将按缺失处理：${error?.message || error}`);
		return new Set();
	}
}

function wranglerConfigPaths() {
	const home = homedir();
	const configHome =
		process.env.XDG_CONFIG_HOME || (process.env.APPDATA ? join(process.env.APPDATA, 'xdg.config') : '');
	const candidates = [
		process.env.WRANGLER_HOME ? join(process.env.WRANGLER_HOME, 'config', 'default.toml') : '',
		join(home, '.wrangler', 'config', 'default.toml'),
		configHome ? join(configHome, '.wrangler', 'config', 'default.toml') : '',
		join(home, '.config', '.wrangler', 'config', 'default.toml')
	].filter(Boolean);
	return candidates;
}

function readWranglerOAuthToken() {
	for (const file of wranglerConfigPaths()) {
		try {
			if (!existsSync(file)) continue;
			const text = readFileSync(file, 'utf8');
			const match = text.match(/oauth_token\s*=\s*"([^"]+)"/);
			if (match?.[1]) return match[1].trim();
		} catch {
			// ignore unreadable candidate paths
		}
	}
	return '';
}

function resolveAccountIdFromWhoami() {
	try {
		const out = runWrangler(['whoami'], { capture: true });
		const match = String(out || '').match(/\b[0-9a-f]{32}\b/i);
		return match ? match[0] : '';
	} catch {
		return '';
	}
}

async function resolveCredentials() {
	let token = String(process.env.CLOUDFLARE_API_TOKEN || process.env.CF_API_TOKEN || '').trim();
	let accountId = String(
		process.env.CLOUDFLARE_ACCOUNT_ID || process.env.CF_ACCOUNT_ID || ''
	).trim();

	if (!token) {
		token = readWranglerOAuthToken();
		if (token) {
			console.log('[sfu] 未设置 CLOUDFLARE_API_TOKEN，尝试使用本机 wrangler OAuth 登录态调用 API。');
		}
	}

	if (!accountId && token) {
		try {
			const res = await fetch(`${API}/accounts?per_page=20`, {
				headers: { Authorization: `Bearer ${token}` }
			});
			const json = await res.json().catch(() => null);
			const first = Array.isArray(json?.result) ? json.result[0] : null;
			if (json?.success && first?.id) {
				accountId = String(first.id).trim();
				console.log(`[sfu] 从账户列表解析到 Account ID：${accountId}`);
			}
		} catch {
			// fall through to whoami
		}
	}
	if (!accountId) {
		accountId = resolveAccountIdFromWhoami();
		if (accountId) {
			console.log(`[sfu] 从 wrangler whoami 解析到 Account ID：${accountId}`);
		}
	}
	return { token, accountId };
}

function redact(text, secrets) {
	let out = String(text || '');
	for (const value of secrets) {
		if (value && value.length >= 4) {
			out = out.split(value).join('[REDACTED]');
		}
	}
	return out;
}

async function main() {
	const existingSecretNames = skipSecrets ? new Set() : listWorkerSecretNames();
	const envAppId = String(process.env.REALTIME_SFU_APP_ID || '').trim();
	const envToken = String(process.env.REALTIME_SFU_BEARER_TOKEN || '').trim();
	const hasAppId = existingSecretNames.has('REALTIME_SFU_APP_ID') && !envAppId;
	const hasBearerToken = existingSecretNames.has('REALTIME_SFU_BEARER_TOKEN') && !envToken;

	if (ensureMode && hasAppId && hasBearerToken && !rotateSecret) {
		console.log('[sfu] Worker 已配置 REALTIME_SFU_APP_ID 与 REALTIME_SFU_BEARER_TOKEN，确保模式跳过（--rotate-secret 可轮换）。');
		return;
	}
	console.log(
		`[sfu] 当前 Worker SFU secrets 状态：REALTIME_SFU_APP_ID=${existingSecretNames.has('REALTIME_SFU_APP_ID') ? '已存在' : '缺失'}，REALTIME_SFU_BEARER_TOKEN=${existingSecretNames.has('REALTIME_SFU_BEARER_TOKEN') ? '已存在' : '缺失'}`
	);

	const { token, accountId } = await resolveCredentials();

	if (!token || !accountId) {
		console.error(
			'[sfu] 缺少 CLOUDFLARE_API_TOKEN 或无法确定 CLOUDFLARE_ACCOUNT_ID。' +
				'请先 `npx wrangler login`，或设置 CLOUDFLARE_API_TOKEN（需 Realtime / Realtime Admin 权限）和 CLOUDFLARE_ACCOUNT_ID。'
		);
		process.exitCode = 1;
		return;
	}

	console.log(`[sfu] Account ID：${accountId}，SFU App 名称：${appName}，TURN：${withTurn ? turnKeyName : '关闭'}`);

	async function cf(path, { method = 'GET', body } = {}) {
		const res = await fetch(`${API}${path}`, {
			method,
			headers: {
				Authorization: `Bearer ${token}`,
				...(body ? { 'Content-Type': 'application/json' } : {})
			},
			body: body ? JSON.stringify(body) : undefined
		});
		const json = await res.json().catch(() => null);
		return { status: res.status, ok: res.ok && json?.success !== false, json };
	}

	function explainApiFailure(label, result) {
		const err = result.json?.errors?.[0];
		const msg = err?.message || `HTTP ${result.status}`;
		if (result.status === 401 || result.status === 403 || err?.code === 10000) {
			console.error(
				`[sfu] ${label}鉴权失败（${msg}）。` +
					'wrangler 的 OAuth 令牌通常不包含 Realtime 权限。请在 Dashboard「我的个人资料 → API 令牌」创建令牌，' +
					'权限勾选「账户 → Realtime → 编辑」（或 Realtime Admin / Calls Write），' +
					'然后设置环境变量 CLOUDFLARE_API_TOKEN 后重跑本脚本。'
			);
		} else {
			console.error(`[sfu] ${label}失败：${msg}（HTTP ${result.status}）`);
		}
	}

	const planned = new Map(); // secret name -> value (kept in memory only, never logged)
	const explicitAppId = String(process.env.REALTIME_SFU_APP_ID || '').trim();

	async function findOrCreateSfuApp() {
		const list = await cf(`/accounts/${accountId}/realtime/sfu_apps`);
		if (!list.ok) {
			if (explicitAppId) {
				console.warn('[sfu] 查询 SFU 应用列表失败，但已提供 REALTIME_SFU_APP_ID，继续使用该 App ID。');
				if (!dryRun && process.env.REALTIME_SFU_BEARER_TOKEN) {
					planned.set('REALTIME_SFU_BEARER_TOKEN', String(process.env.REALTIME_SFU_BEARER_TOKEN).trim());
				}
				return explicitAppId;
			}
			explainApiFailure('查询 Realtime SFU 应用', list);
			return null;
		}
		const apps = Array.isArray(list.json?.result) ? list.json.result : [];
		let app = apps.find((a) => a && a.name === appName) || null;
		if (app && explicitAppId) {
			app = apps.find((a) => a.uid === explicitAppId) || app;
		}

		if (app?.uid) {
			console.log(`[sfu] 复用已有 SFU 应用：${app.name || appName} (uid=${app.uid})`);
			if (!dryRun) {
				const envSecret = String(process.env.REALTIME_SFU_BEARER_TOKEN || '').trim();
				if (envSecret) {
					planned.set('REALTIME_SFU_BEARER_TOKEN', envSecret);
				} else if (rotateSecret || (ensureMode && !existingSecretNames.has('REALTIME_SFU_BEARER_TOKEN'))) {
					console.log('[sfu] 复用已有 SFU App 但 Worker 缺少 REALTIME_SFU_BEARER_TOKEN，自动轮换 secret 以补全…');
					const rotated = await cf(
						`/accounts/${accountId}/realtime/sfu_apps/${encodeURIComponent(app.uid)}/secrets/rotate`,
						{ method: 'POST' }
					);
					const rotatedSecret = rotated.json?.result?.secret || '';
					if (rotated.ok && rotatedSecret) {
						planned.set('REALTIME_SFU_BEARER_TOKEN', rotatedSecret);
						console.log('[sfu] 已轮换 SFU App Secret（旧 secret 在最多 7 天宽限期内仍有效）。');
					} else {
						explainApiFailure('轮换 SFU App Secret', rotated);
						return null;
					}
				} else {
					console.log(
						'[sfu] 已有 SFU 应用的 secret 无法通过 API 查询，本次保留 Worker 上已有的 REALTIME_SFU_BEARER_TOKEN。' +
							'若 Worker 尚未设置或已丢失，请通过环境变量 REALTIME_SFU_BEARER_TOKEN 传入、使用 --rotate-secret 轮换，或手动 `npx wrangler secret put REALTIME_SFU_BEARER_TOKEN`。'
					);
				}
			}
			return String(app.uid);
		}

		if (explicitAppId) {
			console.log(`[sfu] 使用环境变量指定的 REALTIME_SFU_APP_ID：${explicitAppId}`);
			if (!dryRun && process.env.REALTIME_SFU_BEARER_TOKEN) {
				planned.set('REALTIME_SFU_BEARER_TOKEN', String(process.env.REALTIME_SFU_BEARER_TOKEN).trim());
			}
			return explicitAppId;
		}

		if (dryRun) {
			console.log(`[sfu] [dry-run] 将创建 SFU 应用：POST /accounts/${accountId}/realtime/sfu_apps body={"name":"${appName}"}`);
			return '(dry-run-app-uid)';
		}

		const created = await cf(`/accounts/${accountId}/realtime/sfu_apps`, {
			method: 'POST',
			body: { name: appName }
		});
		const uid = String(created.json?.result?.uid || '');
		const secret = String(created.json?.result?.secret || '');
		if (!created.ok || !uid || !secret) {
			explainApiFailure('创建 Realtime SFU 应用', created);
			return null;
		}
		planned.set('REALTIME_SFU_BEARER_TOKEN', secret);
		console.log(`[sfu] 已创建 SFU 应用：${appName} (uid=${uid})，已取得创建时返回的 App Secret。`);
		return uid;
	}

	async function findOrCreateTurnKey() {
		if (!withTurn) return true;
		const list = await cf(`/accounts/${accountId}/realtime/turn_keys`);
		if (!list.ok) {
			explainApiFailure('查询 Realtime TURN Key', list);
			return false;
		}
		const keys = Array.isArray(list.json?.result) ? list.json.result : [];
		const existing = keys.find((k) => k && k.name === turnKeyName) || null;
		if (existing?.uid) {
			console.log(`[sfu] 复用已有 TURN Key：${existing.name || turnKeyName} (uid=${existing.uid})`);
			planned.set('REALTIME_TURN_KEY_ID', String(existing.uid));
			if (!dryRun) {
				const envSecret = String(process.env.REALTIME_TURN_KEY_SECRET || '').trim();
				if (envSecret) {
					planned.set('REALTIME_TURN_KEY_SECRET', envSecret);
				} else {
					console.log(
						'[sfu] 已有 TURN Key 的 secret 无法通过 API 查询，本次保留 Worker 上已有的 REALTIME_TURN_KEY_SECRET。' +
							'若 Worker 尚未设置，请通过环境变量 REALTIME_TURN_KEY_SECRET 传入或在 Dashboard 新建 TURN Key。'
					);
				}
			}
			return true;
		}
		if (dryRun) {
			console.log(`[sfu] [dry-run] 将创建 TURN Key：POST /accounts/${accountId}/realtime/turn_keys body={"name":"${turnKeyName}"}`);
			planned.set('REALTIME_TURN_KEY_ID', '(dry-run-turn-key-id)');
			return true;
		}
		const created = await cf(`/accounts/${accountId}/realtime/turn_keys`, {
			method: 'POST',
			body: { name: turnKeyName }
		});
		const uid = String(created.json?.result?.uid || '');
		const secret = String(created.json?.result?.secret || '');
		if (!created.ok || !uid || !secret) {
			explainApiFailure('创建 TURN Key', created);
			return false;
		}
		planned.set('REALTIME_TURN_KEY_ID', uid);
		planned.set('REALTIME_TURN_KEY_SECRET', secret);
		console.log(`[sfu] 已创建 TURN Key：${turnKeyName} (uid=${uid})。`);
		return true;
	}

	const appId = await findOrCreateSfuApp();
	if (!appId || process.exitCode) {
		process.exitCode = process.exitCode || 1;
		return;
	}
	planned.set('REALTIME_SFU_APP_ID', appId);
	const turnOk = await findOrCreateTurnKey();
	if (turnOk === false) {
		if (ensureMode) {
			console.warn('[sfu] TURN Key 配置未完成（TURN 为可选增强项），继续写入已就绪的 SFU secrets。');
			process.exitCode = 0;
		} else {
			process.exitCode = process.exitCode || 1;
			return;
		}
	}

	if (dryRun) {
		console.log(
			`[sfu] [dry-run] 计划写入 Worker ${WORKER_NAME} 的 secrets（仅名称）：${[...planned.keys()].join(', ')}`
		);
		return;
	}
	if (skipSecrets) {
		console.log(
			`[sfu] 已指定 --skip-secrets，跳过写入 Worker secrets。待写入名称：${[...planned.keys()].join(', ')}`
		);
		return;
	}

	const written = [];
	const retained = [];
	for (const [name, value] of planned) {
		if (!value || value.startsWith('(dry-run')) {
			retained.push(name);
			continue;
		}
		try {
			runWrangler(['secret', 'put', name, '--name', WORKER_NAME], {
				input: `${value}\n`,
				capture: true
			});
			written.push(name);
			console.log(`[sfu] 已写入 secret：${name}`);
		} catch (error) {
			const detail = redact(`${error?.stderr || ''}\n${error?.stdout || ''}\n${error?.message || ''}`, [
				value,
				token
			]).trim();
			console.error(`[sfu] 写入 secret ${name} 失败：${detail.slice(0, 500)}`);
			process.exitCode = 1;
			return;
		}
	}

	console.log(
		`[sfu] 完成：本次写入 Worker ${WORKER_NAME} secrets：${written.join(', ') || '(无)'}` +
			(retained.length ? `；未覆盖需保留的 secret：${retained.join(', ')}` : '') +
			'。无需重新部署即可生效（Worker 会在下次请求读取新 secret，如未生效可重新部署一次）。'
	);
}

main().catch((error) => {
	console.error('[sfu] 发生意外错误：', error?.message || error);
	process.exitCode = 1;
});
