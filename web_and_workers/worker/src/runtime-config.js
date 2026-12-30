import { ApiError } from './errors.js';

// Runtime configuration lives in the D1 `site_settings` table.
// This module must stay free of imports from db.js to avoid dependency cycles.

export const SITE_SETTING_DEFAULTS = Object.freeze({
  site_name: 'BilinChat',
  site_icon_url: '',
  allow_public_register: 'false',
  max_message_length: '4000',
  message_retention_days: '7',
  soft_delete_retention_days: '60',
  gc_batch_size: '500',
  gc_max_batches_per_run: '20',
  allowed_file_types: 'image/,video/,application/pdf,text/',
  max_upload_mb: '20',
  ntfy_allowed_hosts: 'ntfy.sh',
  allow_local_push: 'false',
  client_deep_link_base: ''
});

export const SITE_SETTING_KEYS = Object.freeze(Object.keys(SITE_SETTING_DEFAULTS));

const DEFAULT_FILE_TYPE_PREFIXES = Object.freeze(
  SITE_SETTING_DEFAULTS.allowed_file_types.split(',')
);
const DEFAULT_PUSH_HOSTS = Object.freeze(['ntfy.sh']);
const LOCAL_PUSH_HOSTS = Object.freeze(['localhost', '127.0.0.1']);

const FILE_TYPE_TOKEN_PATTERN = /^[a-z0-9.+-]+\/(?:[a-z0-9.+-]+)?$/i;
const FILE_EXT_TOKEN_PATTERN = /^\.[a-z0-9]{1,12}$/i;
const PUSH_HOST_PATTERN = /^[a-z0-9.-]+(?::\d{1,5})?$/i;

const SITE_NAME_MAX_LENGTH = 60;
const SITE_ICON_URL_MAX_LENGTH = 512;
const CSV_MAX_LENGTH = 500;
const CLIENT_DEEP_LINK_BASE_MAX_LENGTH = 500;

const INTEGER_RULES = Object.freeze([
  {
    field: 'maxMessageLength',
    key: 'max_message_length',
    min: 1,
    max: 10000,
    label: '最大消息长度'
  },
  {
    field: 'messageRetentionDays',
    key: 'message_retention_days',
    min: 1,
    max: 3650,
    label: '消息保留天数'
  },
  {
    field: 'softDeleteRetentionDays',
    key: 'soft_delete_retention_days',
    min: 1,
    max: 3650,
    label: '软删除保留天数'
  },
  {
    field: 'gcBatchSize',
    key: 'gc_batch_size',
    min: 10,
    max: 1000,
    label: 'GC 批量大小'
  },
  {
    field: 'gcMaxBatchesPerRun',
    key: 'gc_max_batches_per_run',
    min: 1,
    max: 100,
    label: 'GC 每轮最大批次数'
  },
  {
    field: 'maxUploadMb',
    key: 'max_upload_mb',
    min: 1,
    max: 100,
    label: '最大上传大小（MB）'
  }
]);

const BOOLEAN_RULES = Object.freeze([
  {
    field: 'allowPublicRegister',
    key: 'allow_public_register',
    label: '公开注册开关'
  },
  {
    field: 'allowLocalPush',
    key: 'allow_local_push',
    label: '本地推送开关'
  }
]);

const MIME_TOP_LEVEL_TYPES = new Set([
  'image',
  'video',
  'audio',
  'text',
  'application',
  'font',
  'model',
  'multipart'
]);

function normalizeFileTypeToken(value) {
  const token = String(value ?? '')
    .trim()
    .toLowerCase();
  if (!token) return '';
  if (token.startsWith('.')) {
    return FILE_EXT_TOKEN_PATTERN.test(token) ? token : '';
  }
  if (token.includes('/')) {
    if (!FILE_TYPE_TOKEN_PATTERN.test(token)) return '';
    const [top, sub] = token.split('/');
    if (sub) return token;
    return MIME_TOP_LEVEL_TYPES.has(top) ? `${top}/` : '';
  }
  if (!/^[a-z0-9.+-]+$/.test(token)) return '';
  if (MIME_TOP_LEVEL_TYPES.has(token)) return `${token}/`;
  return '';
}

export function parseAllowedFileTypes(value) {
  const tokens = String(value ?? '')
    .split(',')
    .map((item) => normalizeFileTypeToken(item))
    .filter(
      (item) =>
        item &&
        (FILE_TYPE_TOKEN_PATTERN.test(item) || FILE_EXT_TOKEN_PATTERN.test(item))
    );
  const unique = [...new Set(tokens)];
  return unique.length ? unique : [...DEFAULT_FILE_TYPE_PREFIXES];
}

export function parseAllowedPushHosts(value) {
  const hosts = String(value ?? '')
    .split(',')
    .map((item) => item.trim().toLowerCase())
    .filter((item) => item && PUSH_HOST_PATTERN.test(item));
  const unique = [...new Set(hosts)];
  return unique.length ? unique : [...DEFAULT_PUSH_HOSTS];
}

export function parseBoolean(value) {
  if (value === true || value === 1) {
    return true;
  }
  if (typeof value === 'string') {
    const normalized = value.trim().toLowerCase();
    return normalized === 'true' || normalized === '1';
  }
  return false;
}

export function parsePositiveInt(value, fallback, min, max) {
  let parsed;
  if (typeof value === 'number') {
    parsed = value;
  } else if (typeof value === 'string' && value.trim() !== '') {
    parsed = Number(value.trim());
  } else {
    return fallback;
  }
  if (!Number.isFinite(parsed)) {
    return fallback;
  }
  let result = Math.trunc(parsed);
  if (Number.isFinite(min)) {
    result = Math.max(min, result);
  }
  if (Number.isFinite(max)) {
    result = Math.min(max, result);
  }
  return result;
}

function isValidDeepLinkBase(value) {
  let url;
  try {
    url = new URL(value);
  } catch {
    return false;
  }
  return url.protocol === 'http:' || url.protocol === 'https:';
}

function normalizeDeepLinkBase(value) {
  const text = String(value ?? '').trim();
  if (!text || text.length > CLIENT_DEEP_LINK_BASE_MAX_LENGTH) {
    return '';
  }
  return isValidDeepLinkBase(text) ? text : '';
}

export function normalizeSiteSettings(map) {
  const source = map && typeof map === 'object' ? map : {};

  const integers = {};
  for (const rule of INTEGER_RULES) {
    integers[rule.field] = parsePositiveInt(
      source[rule.key],
      Number(SITE_SETTING_DEFAULTS[rule.key]),
      rule.min,
      rule.max
    );
  }

  const booleans = {};
  for (const rule of BOOLEAN_RULES) {
    booleans[rule.field] = parseBoolean(source[rule.key]);
  }

  const maxUploadMb = integers.maxUploadMb;

  return {
    siteName: String(source.site_name ?? '').trim() || SITE_SETTING_DEFAULTS.site_name,
    siteIconUrl: String(source.site_icon_url ?? '').trim(),
    allowPublicRegister: booleans.allowPublicRegister,
    maxMessageLength: integers.maxMessageLength,
    messageRetentionDays: integers.messageRetentionDays,
    softDeleteRetentionDays: integers.softDeleteRetentionDays,
    gcBatchSize: integers.gcBatchSize,
    gcMaxBatchesPerRun: integers.gcMaxBatchesPerRun,
    allowedFileTypes: parseAllowedFileTypes(source.allowed_file_types).join(','),
    maxUploadMb,
    maxUploadBytes: maxUploadMb * 1024 * 1024,
    ntfyAllowedHosts: parseAllowedPushHosts(source.ntfy_allowed_hosts).join(','),
    allowLocalPush: booleans.allowLocalPush,
    clientDeepLinkBase: normalizeDeepLinkBase(source.client_deep_link_base)
  };
}

function parseStrictBoolean(value) {
  if (value === true || value === false) {
    return value;
  }
  if (value === 1 || value === 0) {
    return value === 1;
  }
  if (typeof value === 'string') {
    const normalized = value.trim().toLowerCase();
    if (normalized === 'true' || normalized === '1') {
      return true;
    }
    if (normalized === 'false' || normalized === '0') {
      return false;
    }
  }
  return null;
}

function parseStrictInt(value, rule) {
  let parsed;
  if (typeof value === 'number') {
    if (!Number.isFinite(value) || !Number.isInteger(value)) {
      throw new ApiError(`${rule.label}必须为整数`, 400);
    }
    parsed = value;
  } else if (typeof value === 'string') {
    const text = value.trim();
    if (!/^-?\d+$/.test(text)) {
      throw new ApiError(`${rule.label}必须为整数`, 400);
    }
    parsed = Number(text);
    if (!Number.isSafeInteger(parsed)) {
      throw new ApiError(`${rule.label}必须为整数`, 400);
    }
  } else {
    throw new ApiError(`${rule.label}必须为整数`, 400);
  }
  if (parsed < rule.min || parsed > rule.max) {
    throw new ApiError(`${rule.label}必须在 ${rule.min}-${rule.max} 之间`, 400);
  }
  return parsed;
}

function parseFileTypesInput(value) {
  if (typeof value !== 'string') {
    throw new ApiError('允许上传的文件类型必须为字符串', 400);
  }
  const raw = value.trim();
  if (raw.length > CSV_MAX_LENGTH) {
    throw new ApiError(`允许上传的文件类型不能超过 ${CSV_MAX_LENGTH} 个字符`, 400);
  }
  const tokens = [];
  for (const item of raw.split(',')) {
    if (!item.trim()) {
      continue;
    }
    const token = normalizeFileTypeToken(item);
    if (
      !token ||
      (!FILE_TYPE_TOKEN_PATTERN.test(token) && !FILE_EXT_TOKEN_PATTERN.test(token))
    ) {
      throw new ApiError(`允许上传的文件类型格式无效：${item.trim().slice(0, 40)}`, 400);
    }
    if (!tokens.includes(token)) {
      tokens.push(token);
      if (tokens.length > 64) {
        throw new ApiError('允许上传的文件类型数量过多（最多 64 项）', 400);
      }
    }
  }
  if (!tokens.length) {
    throw new ApiError('允许上传的文件类型不能为空', 400);
  }
  const normalized = tokens.join(',');
  if (normalized.length > CSV_MAX_LENGTH) {
    throw new ApiError(`允许上传的文件类型不能超过 ${CSV_MAX_LENGTH} 个字符`, 400);
  }
  return normalized;
}

function parsePushHostsInput(value) {
  if (typeof value !== 'string') {
    throw new ApiError('推送允许的主机必须为字符串', 400);
  }
  const raw = value.trim();
  if (raw.length > CSV_MAX_LENGTH) {
    throw new ApiError(`推送允许的主机不能超过 ${CSV_MAX_LENGTH} 个字符`, 400);
  }
  const hosts = [];
  for (const item of raw.split(',')) {
    const host = item.trim().toLowerCase();
    if (!host) {
      continue;
    }
    if (!PUSH_HOST_PATTERN.test(host)) {
      throw new ApiError(`推送允许的主机格式无效：${host.slice(0, 60)}`, 400);
    }
    if (!hosts.includes(host)) {
      hosts.push(host);
    }
  }
  if (!hosts.length) {
    throw new ApiError('推送允许的主机不能为空', 400);
  }
  const normalized = hosts.join(',');
  if (normalized.length > CSV_MAX_LENGTH) {
    throw new ApiError(`推送允许的主机不能超过 ${CSV_MAX_LENGTH} 个字符`, 400);
  }
  return normalized;
}

function parseDeepLinkBaseInput(value) {
  if (value === null) {
    return '';
  }
  if (typeof value !== 'string') {
    throw new ApiError('客户端深链基础地址必须为字符串', 400);
  }
  const text = value.trim();
  if (!text) {
    return '';
  }
  if (text.length > CLIENT_DEEP_LINK_BASE_MAX_LENGTH) {
    throw new ApiError(
      `客户端深链基础地址不能超过 ${CLIENT_DEEP_LINK_BASE_MAX_LENGTH} 个字符`,
      400
    );
  }
  if (!isValidDeepLinkBase(text)) {
    throw new ApiError('客户端深链基础地址必须为有效的 http/https 地址', 400);
  }
  return text;
}

// Validates a camelCase settings patch and returns an object keyed by the
// `site_settings.setting_key` column names, with normalized string values.
// Unknown keys (including maxUploadBytes) and undefined values are ignored.
export function validateSiteSettingsPatch(patch) {
  if (!patch || typeof patch !== 'object' || Array.isArray(patch)) {
    return {};
  }
  const values = {};

  if (patch.siteName !== undefined) {
    if (typeof patch.siteName !== 'string') {
      throw new ApiError('站点名称必须为字符串', 400);
    }
    const siteName = patch.siteName.trim();
    if (!siteName) {
      throw new ApiError('站点名称不能为空', 400);
    }
    if (siteName.length > SITE_NAME_MAX_LENGTH) {
      throw new ApiError(`站点名称不能超过 ${SITE_NAME_MAX_LENGTH} 个字符`, 400);
    }
    values.site_name = siteName;
  }

  if (patch.siteIconUrl !== undefined) {
    if (patch.siteIconUrl === null) {
      values.site_icon_url = '';
    } else {
      if (typeof patch.siteIconUrl !== 'string') {
        throw new ApiError('站点图标地址必须为字符串', 400);
      }
      const siteIconUrl = patch.siteIconUrl.trim();
      if (siteIconUrl.length > SITE_ICON_URL_MAX_LENGTH) {
        throw new ApiError(
          `站点图标地址不能超过 ${SITE_ICON_URL_MAX_LENGTH} 个字符`,
          400
        );
      }
      values.site_icon_url = siteIconUrl;
    }
  }

  for (const rule of INTEGER_RULES) {
    if (patch[rule.field] === undefined) {
      continue;
    }
    values[rule.key] = String(parseStrictInt(patch[rule.field], rule));
  }

  for (const rule of BOOLEAN_RULES) {
    if (patch[rule.field] === undefined) {
      continue;
    }
    const parsed = parseStrictBoolean(patch[rule.field]);
    if (parsed === null) {
      throw new ApiError(`${rule.label}必须为布尔值`, 400);
    }
    values[rule.key] = parsed ? 'true' : 'false';
  }

  if (patch.allowedFileTypes !== undefined) {
    values.allowed_file_types = parseFileTypesInput(patch.allowedFileTypes);
  }

  if (patch.ntfyAllowedHosts !== undefined) {
    values.ntfy_allowed_hosts = parsePushHostsInput(patch.ntfyAllowedHosts);
  }

  if (patch.clientDeepLinkBase !== undefined) {
    values.client_deep_link_base = parseDeepLinkBaseInput(patch.clientDeepLinkBase);
  }

  return values;
}

/**
 * Resolve Cloudflare RealtimeKit credentials from the Worker environment.
 * Returns null when the integration is not fully configured. Callers must
 * never forward `apiToken` to clients or logs.
 */
export function resolveRealtimeKitConfig(env) {
  const appId = String(env?.REALTIMEKIT_APP_ID ?? env?.appId ?? '').trim();
  const apiToken = String(env?.REALTIMEKIT_API_TOKEN ?? env?.apiToken ?? '').trim();
  const accountId = String(
    env?.REALTIMEKIT_ACCOUNT_ID ??
      env?.CLOUDFLARE_ACCOUNT_ID ??
      env?.CF_ACCOUNT_ID ??
      env?.accountId ??
      ''
  ).trim();
  if (!appId || !apiToken || !accountId) {
    return null;
  }
  return { appId, apiToken, accountId };
}

export function isRealtimeKitConfigured(env) {
  return Boolean(resolveRealtimeKitConfig(env));
}

/**
 * Resolve Cloudflare Realtime SFU credentials from the Worker environment.
 * `bearerToken` (the SFU App Secret) must stay server-side; it is only ever
 * sent to https://rtc.live.cloudflare.com/v1 from the Worker/DO.
 */
export function resolveSfuConfig(env) {
  const appId = String(env?.REALTIME_SFU_APP_ID ?? '').trim();
  const bearerToken = String(env?.REALTIME_SFU_BEARER_TOKEN ?? '').trim();
  if (!appId || !bearerToken) {
    return null;
  }
  return { appId, bearerToken };
}

export function isSfuConfigured(env) {
  return Boolean(resolveSfuConfig(env));
}

/** Optional Cloudflare TURN key used to mint short-lived ICE servers. */
export function resolveTurnConfig(env) {
  const keyId = String(env?.REALTIME_TURN_KEY_ID ?? '').trim();
  const apiToken = String(env?.REALTIME_TURN_KEY_SECRET ?? '').trim();
  if (!keyId || !apiToken) {
    return null;
  }
  return { keyId, apiToken };
}

/** Calls media is ready only when the Cloudflare Realtime SFU is configured. */
export function isCallsMediaReady(env) {
  return isSfuConfigured(env);
}

export function buildFeatures(settings, env) {
  const source = settings && typeof settings === 'object' ? settings : {};
  const pushAllowedHosts = parseAllowedPushHosts(source.ntfyAllowedHosts);
  if (parseBoolean(source.allowLocalPush)) {
    for (const host of LOCAL_PUSH_HOSTS) {
      if (!pushAllowedHosts.includes(host)) {
        pushAllowedHosts.push(host);
      }
    }
  }

  const maxUploadMb = parsePositiveInt(
    source.maxUploadMb,
    Number(SITE_SETTING_DEFAULTS.max_upload_mb),
    1,
    100
  );
  const maxUploadBytes = parsePositiveInt(
    source.maxUploadBytes,
    maxUploadMb * 1024 * 1024,
    1,
    100 * 1024 * 1024
  );

  return {
    apiVersion: 2,
    uploads: Boolean(env?.FILES),
    push: 'ntfy',
    pushAllowedHosts,
    maxMessageLength: parsePositiveInt(
      source.maxMessageLength,
      Number(SITE_SETTING_DEFAULTS.max_message_length),
      1,
      10000
    ),
    maxUploadBytes,
    allowedFileTypes: parseAllowedFileTypes(
      source.allowedFileTypes || SITE_SETTING_DEFAULTS.allowed_file_types
    ).join(','),
    retentionDays: parsePositiveInt(
      source.messageRetentionDays,
      Number(SITE_SETTING_DEFAULTS.message_retention_days),
      1,
      3650
    ),
    pushTopicMinLength: 16,
    calls: {
      enabled: true,
      mediaReady: isCallsMediaReady(env)
    }
  };
}
