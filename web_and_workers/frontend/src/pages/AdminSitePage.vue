<script setup>
import { computed, onMounted, reactive, ref } from 'vue';
import { useRouter } from 'vue-router';
import api from '../api.js';
import store from '../store.js';
import MetricCard from '../components/admin/MetricCard.vue';
import SectionHeader from '../components/admin/SectionHeader.vue';
import UiButton from '../components/ui/Button.vue';

const SITE_DEFAULTS = {
  siteName: '',
  siteIconUrl: '',
  allowPublicRegister: false,
  maxMessageLength: 4000,
  messageRetentionDays: 7,
  softDeleteRetentionDays: 60,
  gcBatchSize: 500,
  gcMaxBatchesPerRun: 20,
  allowedFileTypes: 'image/,video/,application/pdf,text/',
  maxUploadMb: 20,
  ntfyAllowedHosts: 'ntfy.sh',
  allowLocalPush: false,
  clientDeepLinkBase: ''
};

const router = useRouter();
const loading = ref(false);
const error = ref('');
const info = ref('');
const savingSite = ref(false);
const iconUploading = ref(false);
const users = ref([]);
const channels = ref([]);
const dms = ref([]);
const iconFileInputEl = ref(null);

const siteForm = reactive({ ...SITE_DEFAULTS });

const formBusy = computed(() => loading.value || savingSite.value);

const publicGroupCount = computed(
  () => channels.value.filter((channel) => channel.kind === 'public').length
);
const privateGroupCount = computed(
  () => channels.value.filter((channel) => channel.kind === 'private').length
);

function toNumberOr(value, fallback) {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function applySiteToForm(site) {
  const source = site || {};
  siteForm.siteName = String(source.siteName ?? SITE_DEFAULTS.siteName);
  siteForm.siteIconUrl = String(source.siteIconUrl ?? SITE_DEFAULTS.siteIconUrl);
  siteForm.allowPublicRegister = source.allowPublicRegister === true;
  siteForm.maxMessageLength = toNumberOr(
    source.maxMessageLength,
    SITE_DEFAULTS.maxMessageLength
  );
  siteForm.messageRetentionDays = toNumberOr(
    source.messageRetentionDays,
    SITE_DEFAULTS.messageRetentionDays
  );
  siteForm.softDeleteRetentionDays = toNumberOr(
    source.softDeleteRetentionDays,
    SITE_DEFAULTS.softDeleteRetentionDays
  );
  siteForm.gcBatchSize = toNumberOr(source.gcBatchSize, SITE_DEFAULTS.gcBatchSize);
  siteForm.gcMaxBatchesPerRun = toNumberOr(
    source.gcMaxBatchesPerRun,
    SITE_DEFAULTS.gcMaxBatchesPerRun
  );
  siteForm.allowedFileTypes = String(
    source.allowedFileTypes ?? SITE_DEFAULTS.allowedFileTypes
  );
  siteForm.maxUploadMb = toNumberOr(source.maxUploadMb, SITE_DEFAULTS.maxUploadMb);
  siteForm.ntfyAllowedHosts = String(
    source.ntfyAllowedHosts ?? SITE_DEFAULTS.ntfyAllowedHosts
  );
  siteForm.allowLocalPush = source.allowLocalPush === true;
  siteForm.clientDeepLinkBase = String(
    source.clientDeepLinkBase ?? SITE_DEFAULTS.clientDeepLinkBase
  );
}

function readIntegerField(key, label, min, max) {
  const value = Number(siteForm[key]);
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new Error(`${label}需为 ${min}-${max} 的整数`);
  }
  return value;
}

function buildSitePayload() {
  const siteName = String(siteForm.siteName || '').trim();
  if (!siteName) {
    throw new Error('请填写站点名称');
  }
  const allowedFileTypes = String(siteForm.allowedFileTypes || '').trim();
  if (!allowedFileTypes) {
    throw new Error('请填写允许的文件类型');
  }
  const ntfyAllowedHosts = String(siteForm.ntfyAllowedHosts || '').trim();
  if (!ntfyAllowedHosts) {
    throw new Error('请填写允许的 ntfy 推送主机名');
  }
  return {
    siteName,
    siteIconUrl: String(siteForm.siteIconUrl || '').trim(),
    allowPublicRegister: siteForm.allowPublicRegister === true,
    maxMessageLength: readIntegerField('maxMessageLength', '单条消息最大长度', 1, 10000),
    messageRetentionDays: readIntegerField('messageRetentionDays', '消息保留天数', 1, 3650),
    softDeleteRetentionDays: readIntegerField(
      'softDeleteRetentionDays',
      '软删除保留天数',
      1,
      3650
    ),
    gcBatchSize: readIntegerField('gcBatchSize', 'GC 每批条数', 10, 1000),
    gcMaxBatchesPerRun: readIntegerField('gcMaxBatchesPerRun', 'GC 每轮最多批次数', 1, 100),
    allowedFileTypes,
    maxUploadMb: readIntegerField('maxUploadMb', '单文件大小上限 MB', 1, 100),
    ntfyAllowedHosts,
    allowLocalPush: siteForm.allowLocalPush === true,
    clientDeepLinkBase: String(siteForm.clientDeepLinkBase || '').trim()
  };
}

async function loadOverview() {
  loading.value = true;
  error.value = '';
  try {
    const payload = await api.adminOverview();
    users.value = payload.users || [];
    channels.value = payload.channels || [];
    dms.value = payload.dms || [];
    applySiteToForm(payload.site);
  } catch (currentError) {
    error.value = currentError?.message || '站点概况加载失败';
  } finally {
    loading.value = false;
  }
}

async function resetSiteForm() {
  info.value = '';
  await loadOverview();
  if (!error.value) {
    info.value = '已重置为当前已保存值';
  }
}

function openIconPicker() {
  if (iconUploading.value || formBusy.value) {
    return;
  }
  iconFileInputEl.value?.click();
}

async function uploadSiteIcon(event) {
  const file = event.target.files?.[0];
  if (!file) {
    return;
  }

  iconUploading.value = true;
  error.value = '';
  info.value = '';
  try {
    const payload = await api.uploadFile(file);
    siteForm.siteIconUrl = payload.file.url;
    info.value = '图标已上传，保存设置后生效';
  } catch (currentError) {
    error.value = currentError?.message || '图标上传失败';
  } finally {
    iconUploading.value = false;
    event.target.value = '';
  }
}

async function saveSiteSettings() {
  if (savingSite.value || iconUploading.value) {
    return;
  }
  error.value = '';
  info.value = '';

  let payload;
  try {
    payload = buildSitePayload();
  } catch (validationError) {
    error.value = validationError?.message || '请检查设置项';
    return;
  }

  savingSite.value = true;
  try {
    const result = await api.updateAdminSiteSettings(payload);
    applySiteToForm(result?.site);
    store.setSite(result?.site);
    info.value = '系统设置已保存';
  } catch (currentError) {
    error.value = currentError?.message || '保存系统设置失败';
  } finally {
    savingSite.value = false;
  }
}

onMounted(loadOverview);
</script>

<template>
	<div class="admin-section">
		<SectionHeader
			title="系统设置"
			description="管理站点配置、消息与清理、上传限制和推送服务。"
		>
			<template #actions>
				<UiButton variant="secondary" :disabled="loading" @click="loadOverview">
					{{ loading ? '加载中…' : '刷新概况' }}
				</UiButton>
			</template>
		</SectionHeader>

		<p v-if="error" class="error-text" role="alert">{{ error }}</p>
		<p v-if="info" class="admin-info" role="status">{{ info }}</p>
		<p v-if="loading" class="muted" role="status">站点概况加载中…</p>

		<section class="admin-metrics" aria-label="站点概况">
			<MetricCard label="站内用户" :value="users.length" />
			<MetricCard label="公开群组" :value="publicGroupCount" />
			<MetricCard label="私有群组" :value="privateGroupCount" />
			<MetricCard label="私信会话" :value="dms.length" />
		</section>

		<form class="admin-grid admin-grid--two" novalidate @submit.prevent="saveSiteSettings">
			<div class="admin-panel">
				<h2 class="admin-panel__title">站点与注册</h2>
				<div class="admin-form">
					<label class="field">
						<span>站点名称</span>
						<input
							v-model.trim="siteForm.siteName"
							name="siteName"
							placeholder="例如：BilinChat"
							:disabled="formBusy"
						/>
					</label>
					<label class="field">
						<span>站点图标 URL</span>
						<input
							v-model.trim="siteForm.siteIconUrl"
							name="siteIconUrl"
							placeholder="/files/... 或 https://..."
							:disabled="formBusy"
						/>
					</label>

					<div class="admin-site-preview">
						<div
							class="admin-site-preview__icon"
							:class="{ 'admin-site-preview__icon--empty': !siteForm.siteIconUrl }"
						>
							<img v-if="siteForm.siteIconUrl" :src="siteForm.siteIconUrl" alt="站点图标预览" />
							<span v-else>{{ (siteForm.siteName || 'E').slice(0, 1) }}</span>
						</div>
						<div class="admin-site-preview__meta">
							<strong>{{ siteForm.siteName || 'BilinChat' }}</strong>
							<span>{{ siteForm.siteIconUrl || '未设置图标 URL' }}</span>
						</div>
					</div>

					<input
						ref="iconFileInputEl"
						class="hidden-input"
						type="file"
						accept="image/*"
						@change="uploadSiteIcon"
					/>
					<div class="form-actions">
						<UiButton
							variant="secondary"
							:disabled="iconUploading || formBusy"
							@click="openIconPicker"
						>
							{{ iconUploading ? '上传中…' : '上传图标' }}
						</UiButton>
						<span class="admin-form__hint muted">图标上传后需点击“保存设置”才会应用到全站。</span>
					</div>

					<label class="admin-check">
						<input
							v-model="siteForm.allowPublicRegister"
							type="checkbox"
							name="allowPublicRegister"
							:disabled="formBusy"
						/>
						<span>允许公开注册</span>
					</label>
					<p class="admin-form__hint muted">
						开启后登录页显示“注册账号”，任何人均可注册；关闭后登录页不显示注册入口，仅管理员生成的邀请链接可注册（首次部署无用户时除外：第一个注册用户将自动成为管理员）。
					</p>
				</div>
			</div>

			<div class="admin-panel">
				<h2 class="admin-panel__title">消息与清理</h2>
				<div class="admin-form">
					<label class="field">
						<span>单条消息最大长度</span>
						<input
							v-model.number="siteForm.maxMessageLength"
							name="maxMessageLength"
							type="number"
							min="1"
							max="10000"
							step="1"
							:disabled="formBusy"
						/>
					</label>
					<label class="field">
						<span>消息保留天数</span>
						<input
							v-model.number="siteForm.messageRetentionDays"
							name="messageRetentionDays"
							type="number"
							min="1"
							max="3650"
							step="1"
							:disabled="formBusy"
						/>
					</label>
					<label class="field">
						<span>软删除保留天数</span>
						<input
							v-model.number="siteForm.softDeleteRetentionDays"
							name="softDeleteRetentionDays"
							type="number"
							min="1"
							max="3650"
							step="1"
							:disabled="formBusy"
						/>
					</label>

					<details>
						<summary class="muted">高级维护参数</summary>
						<div class="admin-form">
							<p class="admin-form__hint muted">高级维护参数，通常无需修改。</p>
							<label class="field">
								<span>GC 每批条数</span>
								<input
									v-model.number="siteForm.gcBatchSize"
									name="gcBatchSize"
									type="number"
									min="10"
									max="1000"
									step="1"
									:disabled="formBusy"
								/>
							</label>
							<label class="field">
								<span>GC 每轮最多批次数</span>
								<input
									v-model.number="siteForm.gcMaxBatchesPerRun"
									name="gcMaxBatchesPerRun"
									type="number"
									min="1"
									max="100"
									step="1"
									:disabled="formBusy"
								/>
							</label>
						</div>
					</details>
				</div>
			</div>

			<div class="admin-panel">
				<h2 class="admin-panel__title">上传与文件</h2>
				<div class="admin-form">
					<label class="field">
						<span>单文件大小上限（MB）</span>
						<input
							v-model.number="siteForm.maxUploadMb"
							name="maxUploadMb"
							type="number"
							min="1"
							max="100"
							step="1"
							:disabled="formBusy"
						/>
					</label>
					<label class="field">
						<span>允许的文件类型</span>
						<textarea
							v-model.trim="siteForm.allowedFileTypes"
							name="allowedFileTypes"
							class="ui-textarea"
							rows="4"
							placeholder="image/,video/,application/pdf,text/"
							:disabled="formBusy"
						></textarea>
					</label>
					<p class="admin-form__hint muted">
						逗号分隔的 MIME 类型或前缀，如 image/,video/,application/（放行全部 application 类型，含 .jar）、application/pdf,text/。
					</p>
				</div>
			</div>

			<div class="admin-panel">
				<h2 class="admin-panel__title">推送服务</h2>
				<div class="admin-form">
					<label class="field">
						<span>允许的 ntfy 推送主机名</span>
						<textarea
							v-model.trim="siteForm.ntfyAllowedHosts"
							name="ntfyAllowedHosts"
							class="ui-textarea"
							rows="3"
							placeholder="ntfy.sh"
							:disabled="formBusy"
						></textarea>
					</label>
					<p class="admin-form__hint muted">允许的 ntfy 推送主机名，逗号分隔。</p>
					<label class="admin-check">
						<input
							v-model="siteForm.allowLocalPush"
							type="checkbox"
							name="allowLocalPush"
							:disabled="formBusy"
						/>
						<span>允许本机调试推送地址（localhost / 127.0.0.1，仅开发调试）</span>
					</label>
					<label class="field">
						<span>客户端通知跳转基础地址（选填）</span>
						<input
							v-model.trim="siteForm.clientDeepLinkBase"
							name="clientDeepLinkBase"
							type="url"
							placeholder="例如：https://chat.example.com"
							:disabled="formBusy"
						/>
					</label>
					<p class="admin-form__hint muted">选填，客户端通知点击跳转的基础地址。</p>
				</div>
			</div>

			<div class="admin-panel admin-panel--wide">
				<h2 class="admin-panel__title">保存设置</h2>
				<p class="admin-form__hint muted">
					以上系统设置将一并保存。图标上传后点击“保存设置”才会应用到全站。
				</p>
				<div class="form-actions">
					<UiButton type="submit" :disabled="savingSite || iconUploading || loading">
						{{ savingSite ? '保存中…' : '保存设置' }}
					</UiButton>
					<UiButton variant="secondary" :disabled="formBusy || iconUploading" @click="resetSiteForm">
						重置为当前已保存值
					</UiButton>
				</div>
			</div>

			<div class="admin-panel admin-panel--wide">
				<h2 class="admin-panel__title">后台入口说明</h2>
				<div class="admin-note-list">
					<div class="admin-note">
						<strong>用户管理</strong>
						<span>负责账号生命周期，包括创建、禁用、角色调整、删号、密码重置与注册链接。</span>
					</div>
					<div class="admin-note">
						<strong>消息查看</strong>
						<span>负责全站消息检索，以及打开任意群组和私信的完整对话。</span>
					</div>
					<div class="admin-note">
						<strong>系统设置</strong>
						<span>负责站点外观、注册策略、消息与清理、上传限制和推送服务配置。</span>
					</div>
				</div>
				<div class="inline-actions">
					<UiButton variant="secondary" size="sm" @click="router.push('/admin/users')">
						去用户管理
					</UiButton>
					<UiButton variant="secondary" size="sm" @click="router.push('/admin/messages')">
						去消息查看
					</UiButton>
				</div>
			</div>
		</form>
	</div>
</template>
