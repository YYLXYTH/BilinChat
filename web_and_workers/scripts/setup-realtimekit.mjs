#!/usr/bin/env node
/**
 * 自动配置 Cloudflare RealtimeKit：
 *   1. 验证 API Token 并检查 RealtimeKit 权限；
 *   2. 查找或自动创建 RealtimeKit App（默认名 bilinchat）；
 *   3. 尽力创建通话所需的 group_call_participant / group_call_host 预设（已存在则跳过）；
 *   4. 将 REALTIMEKIT_API_TOKEN / REALTIMEKIT_APP_ID / REALTIMEKIT_ACCOUNT_ID 写入 Worker secrets。
 *
 * 用法：
 *   CLOUDFLARE_API_TOKEN=cfut_... CLOUDFLARE_ACCOUNT_ID=xxx node scripts/setup-realtimekit.mjs
 * 可选环境变量：
 *   REALTIMEKIT_API_TOKEN / REALTIMEKIT_APP_ID / REALTIMEKIT_ACCOUNT_ID / REALTIMEKIT_APP_NAME
 *   --local-only：只生成 App 和 .dev.vars（本地开发用），不写远程 Worker secrets。
 *   --strict：配置失败时返回非零退出码并中止（deploy.bat 默认非 strict，不阻塞部署）。
 */
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const scriptDir = dirname(fileURLToPath(import.meta.url));
const rootDir = resolve(scriptDir, '..');
const wranglerBin = join(rootDir, 'node_modules', 'wrangler', 'bin', 'wrangler.js');
const API = 'https://api.cloudflare.com/client/v4';

const args = process.argv.slice(2);
const localOnly = args.includes('--local-only');
const strict = args.includes('--strict');

function presetConfig() {
	return {
		view_type: 'GROUP_CALL',
		config: {
			max_screenshare_count: 4,
			max_video_streams: { desktop: 16, mobile: 8 },
			media: {
				screenshare: { frame_rate: 15, quality: 'hd' },
				video: { frame_rate: 24, quality: 'hd', simulcast: true },
				audio: { enable_high_bitrate: true, enable_stereo: false }
			}
		}
	};
}

function presetPermissions() {
	return {
		accept_waiting_requests: false,
		can_accept_production_requests: false,
		can_change_participant_permissions: false,
		can_edit_display_name: true,
		can_livestream: false,
		can_record: false,
		can_spotlight: false,
		chat: {
			private: { can_receive: true, can_send: true, files: false, text: true },
			public: { can_send: true, files: false, text: true }
		},
		connected_meetings: {
			can_alter_connected_meetings: false,
			can_switch_connected_meetings: false,
			can_switch_to_parent_meeting: false
		},
		disable_participant_audio: false,
		disable_participant_screensharing: false,
		disable_participant_video: false,
		hidden_participant: false,
		kick_participant: false,
		media: {
			audio: { can_produce: 'ALLOWED' },
			screenshare: { can_produce: 'ALLOWED' },
			video: { can_produce: 'ALLOWED' }
		},
		pin_participant: false,
		plugins: {
			can_close: false,
			can_edit_config: false,
			can_start: false,
			can_write: false
		},
		polls: { can_create: false, can_edit: false, can_vote: true },
		remote_participant_permissions: false,
		remove_participant: false,
		update_participant_permissions: false,
		waiting_room: false
	};
}

async function main() {
	const token = String(
		process.env.REALTIMEKIT_API_TOKEN || process.env.CLOUDFLARE_API_TOKEN || ''
	).trim();
	const accountId = String(
		process.env.REALTIMEKIT_ACCOUNT_ID ||
			process.env.CLOUDFLARE_ACCOUNT_ID ||
			process.env.CF_ACCOUNT_ID ||
			''
	).trim();
	const appName = String(process.env.REALTIMEKIT_APP_NAME || 'bilinchat').trim();

	if (!token || !accountId) {
		console.error(
			'[realtimekit] 缺少 CLOUDFLARE_API_TOKEN 或 CLOUDFLARE_ACCOUNT_ID，跳过 RealtimeKit 配置。'
		);
		process.exitCode = strict ? 1 : 0;
		return;
	}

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

	async function ensurePresets(appId) {
		const listed = await cf(`/accounts/${accountId}/realtime/kit/${appId}/presets`);
		const existing = new Set(
			(Array.isArray(listed.json?.data) ? listed.json.data : []).map((p) =>
				String(p.name)
			)
		);
		for (const name of ['group_call_participant', 'group_call_host']) {
			if (existing.has(name)) {
				console.log(`[realtimekit] 预设已存在：${name}`);
				continue;
			}
			const created = await cf(
				`/accounts/${accountId}/realtime/kit/${appId}/presets`,
				{
					method: 'POST',
					body: {
						name,
						...presetConfig(),
						permissions: presetPermissions()
					}
				}
			);
			if (created.ok) {
				console.log(`[realtimekit] 已创建预设：${name}`);
			} else {
				// 权限结构若随版本调整，不阻塞主流程：后端会自动回退到 App 的第一个 preset。
				console.warn(
					`[realtimekit] 预设 ${name} 创建跳过（后端将自动回退到默认预设）：HTTP ${created.status}`
				);
			}
		}
	}

	async function findOrCreateApp() {
		const existingAppId = String(process.env.REALTIMEKIT_APP_ID || '').trim();
		if (existingAppId) {
			return existingAppId;
		}
		const list = await cf(`/accounts/${accountId}/realtime/kit/apps`);
		if (!list.ok) {
			const msg = list.json?.errors?.[0]?.message || `HTTP ${list.status}`;
			console.error(
				`[realtimekit] 无法访问 RealtimeKit 接口（${msg}）。请确认 CLOUDFLARE_API_TOKEN 有效且具备 Realtime 权限。`
			);
			process.exitCode = strict ? 1 : 2;
			return null;
		}
		const apps = Array.isArray(list.json?.data) ? list.json.data : [];
		const found = apps.find((a) => a.name === appName) || apps[0];
		if (found?.id) {
			console.log(`[realtimekit] 使用已有 App：${found.name || appName} (${found.id})`);
			return found.id;
		}
		const created = await cf(`/accounts/${accountId}/realtime/kit/apps`, {
			method: 'POST',
			body: { name: appName }
		});
		const appId =
			created.json?.data?.app?.id ||
			created.json?.data?.id ||
			created.json?.result?.app?.id ||
			'';
		if (!created.ok || !appId) {
			console.error(
				`[realtimekit] 自动创建 RealtimeKit App 失败：HTTP ${created.status}`
			);
			process.exitCode = strict ? 1 : 2;
			return null;
		}
		console.log(`[realtimekit] 已自动创建 RealtimeKit App：${appName} (${appId})`);
		return appId;
	}

	function putSecret(name, value) {
		execFileSync(process.execPath, [wranglerBin, 'secret', 'put', name], {
			cwd: rootDir,
			input: `${value}\n`,
			stdio: ['pipe', 'inherit', 'inherit']
		});
	}

	const appId = await findOrCreateApp();
	if (!appId) {
		return;
	}
	await ensurePresets(appId);

	if (process.exitCode) {
		return;
	}

	if (localOnly) {
		const devVarsPath = join(rootDir, '.dev.vars');
		const lines = [
			`REALTIMEKIT_APP_ID=${appId}`,
			`REALTIMEKIT_API_TOKEN=${token}`,
			`REALTIMEKIT_ACCOUNT_ID=${accountId}`
		];
		const prev = existsSync(devVarsPath) ? readFileSync(devVarsPath, 'utf8') : '';
		const filtered = prev
			.split(/\r?\n/)
			.filter((l) => l && !/^REALTIMEKIT_(APP_ID|API_TOKEN|ACCOUNT_ID)=/.test(l));
		writeFileSync(devVarsPath, `${[...filtered, ...lines].join('\n')}\n`);
		console.log('[realtimekit] 已写入 .dev.vars（本地开发用）');
		return;
	}

	if (!existsSync(wranglerBin)) {
		console.error('[realtimekit] 未找到 wrangler，请先 npm install');
		process.exitCode = 1;
		return;
	}
	putSecret('REALTIMEKIT_APP_ID', appId);
	putSecret('REALTIMEKIT_API_TOKEN', token);
	putSecret('REALTIMEKIT_ACCOUNT_ID', accountId);
	console.log('[realtimekit] 三个 REALTIMEKIT_* secret 已写入 Worker，媒体通话配置完成。');
}

main().catch((error) => {
	console.error('[realtimekit] 发生意外错误：', error);
	process.exitCode = 1;
});
