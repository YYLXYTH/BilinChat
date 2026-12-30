import assert from 'node:assert/strict';
import test from 'node:test';
import { ApiError } from '../worker/src/errors.js';
import {
	buildFeatures,
	normalizeSiteSettings,
	parseAllowedFileTypes,
	parseAllowedPushHosts,
	parseBoolean,
	parsePositiveInt,
	SITE_SETTING_DEFAULTS,
	SITE_SETTING_KEYS,
	validateSiteSettingsPatch
} from '../worker/src/runtime-config.js';

test('SITE_SETTING_DEFAULTS covers every setting key', () => {
	assert.ok(SITE_SETTING_KEYS.includes('site_name'));
	assert.ok(SITE_SETTING_KEYS.includes('client_deep_link_base'));
	assert.equal(SITE_SETTING_KEYS.length, 13);
	assert.equal(SITE_SETTING_DEFAULTS.max_message_length, '4000');
	assert.equal(SITE_SETTING_DEFAULTS.allowed_file_types, 'image/,video/,application/pdf,text/');
});

test('parseAllowedFileTypes trims, lowercases, filters and falls back to defaults', () => {
	assert.deepEqual(parseAllowedFileTypes(' Image/ , video/ ,, TEXT/plain '), [
		'image/',
		'video/',
		'text/plain'
	]);
	assert.deepEqual(parseAllowedFileTypes('image/,IMAGE/,image/'), ['image/']);
	assert.deepEqual(parseAllowedFileTypes(''), parseAllowedFileTypes(null));
	assert.deepEqual(parseAllowedFileTypes('not-a-type,image/*'), [
		'image/',
		'video/',
		'application/pdf',
		'text/'
	]);
	assert.deepEqual(parseAllowedFileTypes(null), [
		'image/',
		'video/',
		'application/pdf',
		'text/'
	]);
});

test('parseAllowedPushHosts trims, lowercases, accepts ports and falls back', () => {
	assert.deepEqual(parseAllowedPushHosts(' Ntfy.sh , push.example.com:8443 '), [
		'ntfy.sh',
		'push.example.com:8443'
	]);
	assert.deepEqual(parseAllowedPushHosts('ntfy.sh,NTFY.SH'), ['ntfy.sh']);
	assert.deepEqual(parseAllowedPushHosts(''), ['ntfy.sh']);
	assert.deepEqual(parseAllowedPushHosts('bad host,https://x'), ['ntfy.sh']);
	assert.deepEqual(parseAllowedPushHosts(undefined), ['ntfy.sh']);
});

test('parseBoolean only treats true-ish values as true', () => {
	assert.equal(parseBoolean(true), true);
	assert.equal(parseBoolean('true'), true);
	assert.equal(parseBoolean(' TRUE '), true);
	assert.equal(parseBoolean('1'), true);
	assert.equal(parseBoolean(1), true);
	for (const value of [false, 'false', '0', 0, '', null, undefined, 'yes', {}, []]) {
		assert.equal(parseBoolean(value), false);
	}
});

test('parsePositiveInt falls back or clamps into range', () => {
	assert.equal(parsePositiveInt('42', 7, 1, 100), 42);
	assert.equal(parsePositiveInt(42, 7, 1, 100), 42);
	assert.equal(parsePositiveInt(undefined, 7, 1, 100), 7);
	assert.equal(parsePositiveInt(null, 7, 1, 100), 7);
	assert.equal(parsePositiveInt('', 7, 1, 100), 7);
	assert.equal(parsePositiveInt('abc', 7, 1, 100), 7);
	assert.equal(parsePositiveInt(Number.NaN, 7, 1, 100), 7);
	assert.equal(parsePositiveInt('999', 7, 1, 100), 100);
	assert.equal(parsePositiveInt('0', 7, 1, 100), 1);
	assert.equal(parsePositiveInt('-5', 7, 1, 100), 1);
	assert.equal(parsePositiveInt(12.9, 7, 1, 100), 12);
	assert.equal(parsePositiveInt(true, 7, 1, 100), 7);
});

test('normalizeSiteSettings returns defaults with the exact expected keys', () => {
	const settings = normalizeSiteSettings(undefined);
	assert.deepEqual(Object.keys(settings), [
		'siteName',
		'siteIconUrl',
		'allowPublicRegister',
		'maxMessageLength',
		'messageRetentionDays',
		'softDeleteRetentionDays',
		'gcBatchSize',
		'gcMaxBatchesPerRun',
		'allowedFileTypes',
		'maxUploadMb',
		'maxUploadBytes',
		'ntfyAllowedHosts',
		'allowLocalPush',
		'clientDeepLinkBase'
	]);
	assert.deepEqual(settings, {
		siteName: 'BilinChat',
		siteIconUrl: '',
		allowPublicRegister: false,
		maxMessageLength: 4000,
		messageRetentionDays: 7,
		softDeleteRetentionDays: 60,
		gcBatchSize: 500,
		gcMaxBatchesPerRun: 20,
		allowedFileTypes: 'image/,video/,application/pdf,text/',
		maxUploadMb: 20,
		maxUploadBytes: 20 * 1024 * 1024,
		ntfyAllowedHosts: 'ntfy.sh',
		allowLocalPush: false,
		clientDeepLinkBase: ''
	});
});

test('normalizeSiteSettings parses stored strings, clamps numbers and never throws', () => {
	const settings = normalizeSiteSettings({
		site_name: '  My Chat  ',
		site_icon_url: '  /files/icon.png ',
		allow_public_register: 'true',
		max_message_length: '999999',
		message_retention_days: 'not-a-number',
		soft_delete_retention_days: '0',
		gc_batch_size: '5',
		gc_max_batches_per_run: '250',
		allowed_file_types: ' IMAGE/ , application/pdf,IMAGE/ ',
		max_upload_mb: '10',
		ntfy_allowed_hosts: ' Ntfy.sh , Push.Example.com ',
		allow_local_push: '1',
		client_deep_link_base: ' https://chat.example.com/app/ '
	});
	assert.equal(settings.siteName, 'My Chat');
	assert.equal(settings.siteIconUrl, '/files/icon.png');
	assert.equal(settings.allowPublicRegister, true);
	assert.equal(settings.maxMessageLength, 10000);
	assert.equal(settings.messageRetentionDays, 7);
	assert.equal(settings.softDeleteRetentionDays, 1);
	assert.equal(settings.gcBatchSize, 10);
	assert.equal(settings.gcMaxBatchesPerRun, 100);
	assert.equal(settings.allowedFileTypes, 'image/,application/pdf');
	assert.equal(settings.maxUploadMb, 10);
	assert.equal(settings.maxUploadBytes, 10 * 1024 * 1024);
	assert.equal(settings.ntfyAllowedHosts, 'ntfy.sh,push.example.com');
	assert.equal(settings.allowLocalPush, true);
	assert.equal(settings.clientDeepLinkBase, 'https://chat.example.com/app/');

	const broken = normalizeSiteSettings({
		site_name: '   ',
		allowed_file_types: 'garbage',
		ntfy_allowed_hosts: ',,',
		max_upload_mb: 'oops',
		client_deep_link_base: 'ftp://not-allowed.example.com'
	});
	assert.equal(broken.siteName, 'BilinChat');
	assert.equal(broken.allowedFileTypes, 'image/,video/,application/pdf,text/');
	assert.equal(broken.ntfyAllowedHosts, 'ntfy.sh');
	assert.equal(broken.maxUploadMb, 20);
	assert.equal(broken.maxUploadBytes, 20 * 1024 * 1024);
	assert.equal(broken.clientDeepLinkBase, '');
});

test('validateSiteSettingsPatch normalizes provided fields into DB keys', () => {
	const patch = validateSiteSettingsPatch({
		siteName: '  BilinChat 2  ',
		siteIconUrl: ' /files/icon.png ',
		allowPublicRegister: 'true',
		maxMessageLength: '5000',
		messageRetentionDays: 30,
		softDeleteRetentionDays: '14',
		gcBatchSize: 250,
		gcMaxBatchesPerRun: '10',
		allowedFileTypes: ' IMAGE/ , application/pdf , image/ ',
		maxUploadMb: '50',
		allowLocalPush: false,
		ntfyAllowedHosts: ' Ntfy.sh ,Push.Example.com ',
		clientDeepLinkBase: ' https://chat.example.com/app/ ',
		maxUploadBytes: 123,
		unknownKey: 'ignored'
	});
	assert.deepEqual(patch, {
		site_name: 'BilinChat 2',
		site_icon_url: '/files/icon.png',
		allow_public_register: 'true',
		max_message_length: '5000',
		message_retention_days: '30',
		soft_delete_retention_days: '14',
		gc_batch_size: '250',
		gc_max_batches_per_run: '10',
		allowed_file_types: 'image/,application/pdf',
		max_upload_mb: '50',
		ntfy_allowed_hosts: 'ntfy.sh,push.example.com',
		allow_local_push: 'false',
		client_deep_link_base: 'https://chat.example.com/app/'
	});

	const roundTrip = normalizeSiteSettings(patch);
	assert.equal(roundTrip.siteName, 'BilinChat 2');
	assert.equal(roundTrip.allowPublicRegister, true);
	assert.equal(roundTrip.maxMessageLength, 5000);
	assert.equal(roundTrip.gcBatchSize, 250);
	assert.equal(roundTrip.maxUploadMb, 50);
	assert.equal(roundTrip.maxUploadBytes, 50 * 1024 * 1024);
	assert.equal(roundTrip.clientDeepLinkBase, 'https://chat.example.com/app/');
});

test('validateSiteSettingsPatch ignores undefined, maxUploadBytes and empty patches', () => {
	assert.deepEqual(validateSiteSettingsPatch(undefined), {});
	assert.deepEqual(validateSiteSettingsPatch(null), {});
	assert.deepEqual(validateSiteSettingsPatch([]), {});
	assert.deepEqual(validateSiteSettingsPatch({ siteName: undefined, maxUploadBytes: 1 }), {});
	assert.deepEqual(validateSiteSettingsPatch({ clientDeepLinkBase: '' }), {
		client_deep_link_base: ''
	});
	assert.deepEqual(validateSiteSettingsPatch({ siteIconUrl: '' }), { site_icon_url: '' });
	assert.deepEqual(validateSiteSettingsPatch({ allowLocalPush: 'false' }), {
		allow_local_push: 'false'
	});
});

test('validateSiteSettingsPatch rejects invalid values with ApiError(400)', () => {
	const invalidPatches = [
		{ siteName: '' },
		{ siteName: '   ' },
		{ siteName: 'x'.repeat(61) },
		{ siteName: 123 },
		{ siteIconUrl: 'x'.repeat(513) },
		{ siteIconUrl: 1 },
		{ allowPublicRegister: 'yes' },
		{ allowPublicRegister: 2 },
		{ allowLocalPush: null },
		{ maxMessageLength: 0 },
		{ maxMessageLength: 10001 },
		{ maxMessageLength: '10.5' },
		{ maxMessageLength: 'abc' },
		{ maxMessageLength: null },
		{ messageRetentionDays: 0 },
		{ messageRetentionDays: 3651 },
		{ messageRetentionDays: '1e3' },
		{ softDeleteRetentionDays: 3651 },
		{ softDeleteRetentionDays: 1.5 },
		{ gcBatchSize: 9 },
		{ gcBatchSize: 1001 },
		{ gcBatchSize: true },
		{ gcMaxBatchesPerRun: 0 },
		{ gcMaxBatchesPerRun: 101 },
		{ maxUploadMb: 0 },
		{ maxUploadMb: 101 },
		{ allowedFileTypes: '' },
		{ allowedFileTypes: ' , , ' },
		{ allowedFileTypes: 'image/*' },
		{ allowedFileTypes: 'garbage' },
		{ allowedFileTypes: `image/,${'a/'.repeat(200)}` },
		{ allowedFileTypes: ['image/'] },
		{ ntfyAllowedHosts: '' },
		{ ntfyAllowedHosts: ' , ' },
		{ ntfyAllowedHosts: 'https://ntfy.sh' },
		{ ntfyAllowedHosts: 'bad host' },
		{ ntfyAllowedHosts: 'a'.repeat(501) },
		{ ntfyAllowedHosts: null },
		{ clientDeepLinkBase: 'not a url' },
		{ clientDeepLinkBase: 'ftp://example.com' },
		{ clientDeepLinkBase: 'javascript:alert(1)' },
		{ clientDeepLinkBase: `https://example.com/${'a'.repeat(500)}` },
		{ clientDeepLinkBase: 42 }
	];

	for (const patch of invalidPatches) {
		assert.throws(
			() => validateSiteSettingsPatch(patch),
			(error) => {
				assert.ok(error instanceof ApiError, `expected ApiError for ${JSON.stringify(patch)}`);
				assert.equal(error.status, 400);
				assert.ok(error.message.length > 0);
				return true;
			},
			`patch should be rejected: ${JSON.stringify(patch)}`
		);
	}
});

test('validateSiteSettingsPatch accepts boundary values and numeric strings', () => {
	assert.deepEqual(
		validateSiteSettingsPatch({
			siteName: 'x'.repeat(60),
			siteIconUrl: 'x'.repeat(512),
			allowPublicRegister: false,
			maxMessageLength: 1,
			messageRetentionDays: '3650',
			softDeleteRetentionDays: 1,
			gcBatchSize: '10',
			gcMaxBatchesPerRun: 100,
			allowedFileTypes: 'image/',
			maxUploadMb: 100,
			ntfyAllowedHosts: 'ntfy.sh:8443',
			allowLocalPush: true,
			clientDeepLinkBase: 'http://localhost:8080/app/'
		}),
		{
			site_name: 'x'.repeat(60),
			site_icon_url: 'x'.repeat(512),
			allow_public_register: 'false',
			max_message_length: '1',
			message_retention_days: '3650',
			soft_delete_retention_days: '1',
			gc_batch_size: '10',
			gc_max_batches_per_run: '100',
			allowed_file_types: 'image/',
			max_upload_mb: '100',
			ntfy_allowed_hosts: 'ntfy.sh:8443',
			allow_local_push: 'true',
			client_deep_link_base: 'http://localhost:8080/app/'
		}
	);
	assert.deepEqual(validateSiteSettingsPatch({ maxMessageLength: 10000 }), {
		max_message_length: '10000'
	});
	assert.deepEqual(validateSiteSettingsPatch({ maxMessageLength: ' 42 ' }), {
		max_message_length: '42'
	});
});

test('buildFeatures derives feature flags from runtime settings', () => {
	assert.deepEqual(buildFeatures(normalizeSiteSettings({}), undefined), {
		apiVersion: 2,
		uploads: false,
		push: 'ntfy',
		pushAllowedHosts: ['ntfy.sh'],
		maxMessageLength: 4000,
		maxUploadBytes: 20 * 1024 * 1024,
		allowedFileTypes: 'image/,video/,application/pdf,text/',
		retentionDays: 7,
		pushTopicMinLength: 16,
		calls: { enabled: true, mediaReady: false }
	});
	assert.deepEqual(parseAllowedFileTypes('.jar,application/java-archive'), [
		'.jar',
		'application/java-archive'
	]);

	const settings = normalizeSiteSettings({
		ntfy_allowed_hosts: 'ntfy.sh,push.example.com',
		allow_local_push: 'true',
		max_message_length: '1500',
		max_upload_mb: '5',
		message_retention_days: '30'
	});
	assert.deepEqual(buildFeatures(settings, { FILES: {} }), {
		apiVersion: 2,
		uploads: true,
		push: 'ntfy',
		pushAllowedHosts: ['ntfy.sh', 'push.example.com', 'localhost', '127.0.0.1'],
		maxMessageLength: 1500,
		maxUploadBytes: 5 * 1024 * 1024,
		allowedFileTypes: 'image/,video/,application/pdf,text/',
		retentionDays: 30,
		pushTopicMinLength: 16,
		calls: { enabled: true, mediaReady: false }
	});

	// Calls media becomes ready only when the SFU credentials are present (RealtimeKit alone is not enough).
	const rtkOnly = buildFeatures(settings, {
		FILES: {},
		REALTIMEKIT_APP_ID: 'app-id',
		REALTIMEKIT_API_TOKEN: 'token-value',
		REALTIMEKIT_ACCOUNT_ID: 'account-id'
	});
	assert.deepEqual(rtkOnly.calls, { enabled: true, mediaReady: false });
	const mediaReady = buildFeatures(settings, {
		FILES: {},
		REALTIME_SFU_APP_ID: 'app-id',
		REALTIME_SFU_BEARER_TOKEN: 'token-value'
	});
	assert.deepEqual(mediaReady.calls, { enabled: true, mediaReady: true });
	assert.equal(JSON.stringify(mediaReady).includes('token-value'), false);

	// Tolerates a raw/missing settings object without throwing.
	const fallback = buildFeatures(undefined, {});
	assert.deepEqual(fallback.pushAllowedHosts, ['ntfy.sh']);
	assert.equal(fallback.maxUploadBytes, 20 * 1024 * 1024);
	assert.equal(fallback.maxMessageLength, 4000);
	assert.equal(fallback.retentionDays, 7);
});
