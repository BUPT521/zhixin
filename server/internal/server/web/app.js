const SESSION_STORAGE_KEY = 'zhixin_web_session_v1';
const DEVICE_NAME = '知新网页端';
const CODE_COOLDOWN_SECONDS = 60;
const REFRESH_GRACE_MS = 60 * 1000;
const REFRESH_AHEAD_MS = 60 * 1000;
const RESUME_RECHECK_DELAY_MS = 4000;
const MAX_ACTIVE_API_KEYS = 20;
const COPY_RESET_MS = 1800;
const YUAN_PER_POINT = 0.005;

function formatRatioParts(value, base) {
	if (!Number.isFinite(base) || base <= 0 || !Number.isFinite(value) || value < 0) {
		return { ratio: '—', fraction: '' };
	}
	const ratio = value / base;
	const ratioText = ratio === Math.trunc(ratio)
		? String(Math.trunc(ratio))
		: ratio.toFixed(6).replace(/0+$/, '').replace(/\.$/, '');
	let fraction = '';
	if (ratio > 0 && ratio < 1) {
		const inv = 1 / ratio;
		const rounded = Math.round(inv);
		if (rounded > 1 && Math.abs(inv - rounded) < 1e-6) {
			fraction = `（1/${rounded}）`;
		}
	}
	return { ratio: ratioText, fraction };
}

function formatTokensPerPoint(pointsPerMillion) {
	if (!Number.isFinite(pointsPerMillion) || pointsPerMillion <= 0) return '—';
	const tokens = 1000000 / pointsPerMillion;
	const rounded = Math.round(tokens);
	if (Math.abs(tokens - rounded) < 1e-6) {
		return `${formatGroupDigits(rounded)} Token`;
	}
	return `${formatPointAmount(tokens)} Token`;
}

function formatPointsWithYuan(points) {
	if (!Number.isFinite(points) || points < 0) return '—';
	const yuan = points * YUAN_PER_POINT;
	const yuanText = yuan === 0 || yuan >= 0.01 ? yuan.toFixed(2) : yuan.toFixed(4).replace(/0+$/, '');
	return `${formatPointAmount(points)} 分（${yuanText} 元）`;
}

export function buildTokenConversionTable(prices) {
	const input = Number(prices && prices.input_points) || 0;
	const cached = Number(prices && prices.cached_input_points) || 0;
	const output = Number(prices && prices.output_points) || 0;
	const mult = Math.max(1, Number(prices && prices.peak_multiplier) || 1);
	const hasPeak = mult > 1;
	const headers = [
		'Token 类型',
		hasPeak ? '空闲倍率（相对未命中输入）' : '倍率（相对未命中输入）',
		hasPeak ? '空闲（每 1 分可换）' : '每 1 分可换',
		hasPeak ? '空闲（每百万 Token）' : '每百万 Token',
	];
	if (hasPeak) {
		headers.push(`高峰 ${mult}×（每 1 分可换）`, `高峰 ${mult}×（每百万 Token）`);
	}
	const items = [
		{ label: '未命中缓存输入', rate: input },
		{ label: '缓存命中输入', rate: cached },
		{ label: '输出', rate: output },
	];
	const rows = items.map(({ label, rate }) => {
		const ratioParts = formatRatioParts(rate, input);
		const cells = {
			label,
			ratio: ratioParts.ratio,
			fraction: ratioParts.fraction,
			offTokens: formatTokensPerPoint(rate),
			offCost: formatPointsWithYuan(rate),
			peakTokens: hasPeak ? formatTokensPerPoint(rate * mult) : '',
			peakCost: hasPeak ? formatPointsWithYuan(rate * mult) : '',
		};
		return cells;
	});
	return { hasPeak, headers, rows };
}

export function resolveApiOrigin(loc = globalThis.location) {
	if (!loc || typeof loc.origin !== 'string') return '';
	const origin = loc.origin.trim().replace(/\/+$/, '');
	if (!origin || origin === 'null') return '';
	return origin;
}

export function buildOpenEndpoints(origin = resolveApiOrigin()) {
	const base = origin ? `${origin}/v1/open` : '/v1/open';
	return [
		{
			id: 'base',
			label: '基础地址（Base URL）',
			method: '前缀',
			url: base,
			desc: '供兼容 OpenAI Responses 协议的 SDK 或工具填写基础地址',
		},
		{
			id: 'responses',
			label: '对话接口',
			method: 'POST',
			url: `${base}/responses`,
			desc: '标准 OpenAI Responses 协议，流式原速转发',
		},
		{
			id: 'embeddings',
			label: '嵌入接口',
			method: 'POST',
			url: `${base}/embeddings`,
			desc: '标准 Embeddings 形状；purpose 可选 query 或 document，省略按 document',
		},
		{
			id: 'models',
			label: '模型列表',
			method: 'GET',
			url: `${base}/models`,
			desc: '查询当前实例可用模型 ID、更新时间、对话能力与嵌入维度',
		},
		{
			id: 'model_detail',
			label: '模型详情',
			method: 'GET',
			url: `${base}/models/{id}`,
			desc: '按模型 ID 查询单个可用模型的元数据与能力信息',
		},
	];
}

export function formatDateTime(raw) {
	if (!raw) return '';
	const date = new Date(raw);
	if (!Number.isFinite(date.getTime())) return '';
	const pad = (n) => String(n).padStart(2, '0');
	return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

export function formatGroupDigits(value) {
	const num = Math.trunc(Number(value));
	if (!Number.isFinite(num)) return '0';
	return num.toLocaleString('en-US');
}

export function formatPointAmount(value) {
	const num = Number(value);
	if (!Number.isFinite(num)) return '0';
	if (num === Math.trunc(num)) return formatGroupDigits(num);
	if (num > 0 && num < 0.000001) return '<0.000001';
	return num.toFixed(6).replace(/0+$/, '').replace(/\.$/, '');
}

export function formatBalanceAmount(value) {
	const num = Number(value);
	if (!Number.isFinite(num)) return '0.00';
	const fixed = num.toFixed(2).split('.');
	return `${formatGroupDigits(fixed[0])}.${fixed[1]}`;
}

export function formatQuotaDays(days) {
	if (!Number.isFinite(days) || days <= 0) return '0';
	if (days >= 10) return String(Math.round(days));
	return days.toFixed(1).replace(/\.0$/, '');
}

export function safeHttpsUrl(raw) {
	if (typeof raw !== 'string') return null;
	const trimmed = raw.trim();
	if (!trimmed || /[\u0000-\u001f\u007f]/.test(trimmed)) return null;
	try {
		const parsed = new URL(trimmed);
		return parsed.protocol === 'https:' ? parsed.href : null;
	} catch {
		return null;
	}
}

export function safePurchaseUrl(raw) {
	if (typeof raw !== 'string') return null;
	const trimmed = raw.trim();
	if (!trimmed || /[\u0000-\u001f\u007f]/.test(trimmed)) return null;
	try {
		const parsed = new URL(trimmed);
		if (parsed.protocol === 'https:') return parsed.href;
		if (parsed.protocol === 'alipays:' && /^alipays:\/\//i.test(trimmed)) return parsed.href;
		return null;
	} catch {
		return null;
	}
}

function isMobileBrowser() {
	const ua = (globalThis.navigator && globalThis.navigator.userAgent) || '';
	return /Android|iPhone|iPad|iPod|HarmonyOS/i.test(ua);
}

function isAlipayScheme(url) {
	return typeof url === 'string' && /^alipays:\/\//i.test(url);
}

export function parseRetryAfterSeconds(headerValue) {
	if (!headerValue) return null;
	const trimmed = String(headerValue).trim();
	if (/^[0-9]+$/.test(trimmed)) {
		const secs = Number(trimmed);
		return secs > 0 ? secs : null;
	}
	const dateMs = Date.parse(trimmed);
	if (Number.isFinite(dateMs)) {
		const diff = Math.ceil((dateMs - Date.now()) / 1000);
		return diff > 0 ? diff : null;
	}
	return null;
}

function generateRequestId() {
	if (globalThis.crypto && typeof globalThis.crypto.randomUUID === 'function') {
		return globalThis.crypto.randomUUID();
	}
	if (globalThis.crypto && typeof globalThis.crypto.getRandomValues === 'function') {
		const bytes = new Uint8Array(16);
		globalThis.crypto.getRandomValues(bytes);
		bytes[6] = (bytes[6] & 0x0f) | 0x40;
		bytes[8] = (bytes[8] & 0x3f) | 0x80;
		const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
		return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
	}
	throw new Error('当前浏览器不支持安全的随机请求号生成。');
}

function codePointLength(str) {
	return Array.from(str).length;
}

function isEmailInput(raw) {
	const value = raw.trim();
	if (!value || value.length > 254 || /\s/.test(value)) return false;
	const at = value.indexOf('@');
	return at > 0 && at === value.lastIndexOf('@') && at < value.length - 1;
}

function productStatusText(status) {
	switch (status) {
		case 'NOT_CONFIGURED': return '商品还没有配置，暂时不能购买。';
		case 'CONFIGURING': return '商品正在配置，暂时不能购买。';
		case 'PENDING': return '商品正在审核，暂时不能购买。';
		case 'ACTION_REQUIRED': return '商品暂不可购买。';
		case 'DISABLED': return '商品已下架，已有积分仍可使用。';
		case 'TERMINATED': return '商品已归档，已有积分仍可使用。';
		default: return '暂时不能购买。';
	}
}

function formatApiError(problem, retryAfter, context) {
	const code = problem && typeof problem.code === 'string' ? problem.code : '';
	if (code === 'rate_limited') {
		return retryAfter
			? `请求过于频繁，请 ${retryAfter} 秒后再试。`
			: '请求过于频繁，请稍后再试。';
	}
	if (code === 'email_domain_not_allowed') {
		const domains = problem && problem.extra && Array.isArray(problem.extra.allowed_domains)
			? problem.extra.allowed_domains.filter((d) => typeof d === 'string' && d)
			: [];
		if (domains.length > 0) {
			return `当前仅开放 ${domains.map((d) => `@${d}`).join('、')} 邮箱注册。`;
		}
		return '当前邮箱后缀不在允许注册范围内。';
	}
	if (code === 'invalid_code') return '验证码错误、已过期或尝试次数过多，请核对或重新获取。';
	if (code === 'identifier_taken') return '该邮箱已经注册，请直接登录。';
	if (code === 'invalid_credentials') {
		return context === 'api_key_create' ? '当前密码不正确。' : '邮箱或密码不正确。';
	}
	if (code === 'contact_unverified') {
		return context === 'login_code'
			? '该邮箱尚未验证，请先通过“忘记密码”重设密码并完成验证。'
			: '邮箱尚未验证，请先完成验证或联系服务管理员。';
	}
	if (code === 'conflict') {
		if (context === 'purchase') return '商品已下架，或当前出售的不是积分包，暂时不能购买。';
		if (context === 'api_key_create') return `每个账号最多保留 ${MAX_ACTIVE_API_KEYS} 把有效密钥，请先撤销旧密钥后再申请。`;
		return '请求存在冲突，请刷新后重试。';
	}
	if (code === 'unavailable') {
		if (context === 'send_code') return '当前服务未开启邮件发送，请联系服务管理员。';
		if (context === 'purchase') return '暂时无法查询商品或创建购买链接，请稍后再试。';
		return '服务暂时不可用，请稍后重试。';
	}
	if (code === 'invalid_request') {
		if (context === 'register' || context === 'reset') return '请检查邮箱格式、6 位数字验证码与 8 到 128 位密码。';
		if (context === 'send_code') return '请输入有效的邮箱地址。';
		if (context === 'login_code') return '请输入有效的邮箱地址和 6 位数字验证码。';
		if (context === 'api_key_create') return '请填写 1 到 64 个字符的密钥名称与当前密码。';
		return '请检查输入内容后重试。';
	}
	if (code === 'unauthorized') return '登录状态已过期，请重新登录。';
	return '操作失败，请稍后重试。';
}

function loadStoredSession() {
	try {
		const raw = globalThis.sessionStorage.getItem(SESSION_STORAGE_KEY);
		if (!raw) return null;
		const parsed = JSON.parse(raw);
		if (!parsed || typeof parsed.access_token !== 'string' || typeof parsed.refresh_token !== 'string') {
			return null;
		}
		return parsed;
	} catch {
		return null;
	}
}

function saveStoredSession(session) {
	try {
		if (!session) {
			globalThis.sessionStorage.removeItem(SESSION_STORAGE_KEY);
		} else {
			globalThis.sessionStorage.setItem(SESSION_STORAGE_KEY, JSON.stringify(session));
		}
	} catch {
		// 浏览器禁用 sessionStorage 时仍保留内存会话。
	}
}

export function initWebApp() {
	const $ = (id) => document.getElementById(id);

	const state = {
		session: loadStoredSession(),
		sessionEpoch: 0,
		refreshPromise: null,
		authTab: 'login',
		loginMode: 'password',
		resetMode: false,
		authBusy: false,
		me: null,
		quota: null,
		quotaError: null,
		overview: null,
		overviewLoaded: false,
		overviewError: null,
		usage: null,
		usageError: null,
		keys: [],
		keysLoaded: false,
		keysError: null,
		keysBusy: false,
		keysNotice: null,
		keysNoticeTone: 'is-info',
		keyCreateOpen: false,
		keyCreateBusy: false,
		keyCreateNotice: null,
		keyCreateNoticeTone: 'is-error',
		createdKey: null,
		createdKeyNotice: null,
		createdKeyNoticeTone: 'is-ok',
		confirmRevokeId: null,
		confirmRevokeAll: false,
		endpointsNotice: null,
		endpointsNoticeTone: 'is-ok',
		copiedEndpointId: null,
		copyResetTimer: null,
		purchaseBusy: false,
		purchaseBusyLabel: '',
		purchaseNotice: null,
		purchaseNoticeTone: 'info',
		pendingPurchase: null, // { option, requestNo }
		activePaymentLink: null,
		lastLink: null,
		paidRequestNo: null,
		awaitingReturn: false,
		pageWasHidden: false,
		queuedRefresh: false,
		cooldownUntil: 0,
		cooldownTimer: null,
		recheckTimer: null,
		codeTimers: new Map(),
	};

	const els = {
		logoutBtn: $('logout-btn'),
		authView: $('auth-view'),
		authHeading: $('auth-heading'),
		authSubtitle: $('auth-subtitle'),
		authTabs: $('auth-tabs'),
		tabLogin: $('tab-login'),
		tabRegister: $('tab-register'),
		authNotice: $('auth-notice'),
		panelLogin: $('panel-login'),
		panelRegister: $('panel-register'),
		panelReset: $('panel-reset'),
		modePassword: $('mode-password'),
		modeCode: $('mode-code'),
		formLoginPassword: $('form-login-password'),
		formLoginCode: $('form-login-code'),
		formRegister: $('form-register'),
		formReset: $('form-reset'),
		loginEmail: $('login-email'),
		loginPassword: $('login-password'),
		codeLoginEmail: $('code-login-email'),
		codeLoginCode: $('code-login-code'),
		regEmail: $('reg-email'),
		regCode: $('reg-code'),
		regPassword: $('reg-password'),
		resetEmail: $('reset-email'),
		resetCode: $('reset-code'),
		resetPassword: $('reset-password'),
		sendLoginCode: $('send-login-code'),
		sendRegCode: $('send-reg-code'),
		sendResetCode: $('send-reset-code'),
		submitLoginPassword: $('submit-login-password'),
		submitLoginCode: $('submit-login-code'),
		submitRegister: $('submit-register'),
		submitReset: $('submit-reset'),
		openResetBtn: $('open-reset-btn'),
		backLoginBtn: $('back-login-btn'),

		quotaView: $('quota-view'),
		accountAvatar: $('account-avatar'),
		accountEmail: $('account-email'),
		accountMeta: $('account-meta'),
		refreshAllBtn: $('refresh-all-btn'),
		unverifiedBanner: $('unverified-banner'),
		unverifiedResetBtn: $('unverified-reset-btn'),
		globalNotice: $('global-notice'),

		quotaDay: $('quota-day'),
		quotaError: $('quota-error'),
		quotaErrorText: $('quota-error-text'),
		quotaRetryBtn: $('quota-retry-btn'),
		freeRemainingVal: $('free-remaining-val'),
		freeTotalText: $('free-total-text'),
		freeProgress: $('free-progress'),
		paidBalanceVal: $('paid-balance-val'),
		paidBalanceSub: $('paid-balance-sub'),
		usedBreakdown: $('used-breakdown'),
		reservedRow: $('reserved-row'),
		reservedVal: $('reserved-val'),
		paidUsedRow: $('paid-used-row'),
		paidUsedVal: $('paid-used-val'),
		chargedRow: $('charged-row'),
		chargedVal: $('charged-val'),

		refreshBalanceBtn: $('refresh-balance-btn'),
		purchaseLoading: $('purchase-loading'),
		purchaseError: $('purchase-error'),
		purchaseErrorText: $('purchase-error-text'),
		purchaseRetryLoadBtn: $('purchase-retry-load-btn'),
		purchaseEmpty: $('purchase-empty'),
		purchaseOptions: $('purchase-options'),
		latestPurchaseWrap: $('latest-purchase-wrap'),
		continueLatestBtn: $('continue-latest-btn'),
		purchaseNotice: $('purchase-notice'),
		purchaseNoticeText: $('purchase-notice-text'),
		purchaseNoticeActions: $('purchase-notice-actions'),
		purchaseBusyText: $('purchase-busy-text'),

		endpointsNotice: $('endpoints-notice'),
		endpointsList: $('endpoints-list'),

		apiKeysSummary: $('api-keys-summary'),
		openKeyCreateBtn: $('open-key-create-btn'),
		refreshKeysBtn: $('refresh-keys-btn'),
		revokeAllKeysBtn: $('revoke-all-keys-btn'),
		keysUnverifiedHint: $('keys-unverified-hint'),
		keyCreatePanel: $('key-create-panel'),
		formKeyCreate: $('form-key-create'),
		keyNameInput: $('key-name-input'),
		keyPasswordInput: $('key-password-input'),
		keyCreateNotice: $('key-create-notice'),
		submitKeyCreate: $('submit-key-create'),
		cancelKeyCreate: $('cancel-key-create'),
		keyCreatedPanel: $('key-created-panel'),
		keyCreatedTitle: $('key-created-title'),
		keyCreatedValue: $('key-created-value'),
		copyCreatedKeyBtn: $('copy-created-key-btn'),
		dismissCreatedKeyBtn: $('dismiss-created-key-btn'),
		keyCreatedNotice: $('key-created-notice'),
		revokeAllConfirm: $('revoke-all-confirm'),
		revokeAllConfirmText: $('revoke-all-confirm-text'),
		confirmRevokeAllBtn: $('confirm-revoke-all-btn'),
		cancelRevokeAllBtn: $('cancel-revoke-all-btn'),
		keysLoading: $('keys-loading'),
		keysError: $('keys-error'),
		keysErrorText: $('keys-error-text'),
		keysRetryBtn: $('keys-retry-btn'),
		keysNotice: $('keys-notice'),
		keysEmpty: $('keys-empty'),
		keysList: $('keys-list'),

		pricingVersion: $('pricing-version'),
		pricingStatus: $('pricing-status'),
		pricingTableWrap: $('pricing-table-wrap'),
		pricingBody: $('pricing-body'),
		tokenTableSection: $('token-table-section'),
		tokenHead: $('token-head'),
		tokenBody: $('token-body'),
	};

	function setNotice(el, message, tone = 'is-error') {
		if (!message) {
			el.textContent = '';
			el.hidden = true;
			el.className = 'notice';
			return;
		}
		el.setAttribute('role', tone === 'is-error' ? 'alert' : 'status');
		el.textContent = message;
		el.className = `notice ${tone}`;
		el.hidden = false;
	}

	function setAuthNotice(message, tone = 'is-error') {
		setNotice(els.authNotice, message, tone);
	}

	function setGlobalNotice(message, tone = 'is-info') {
		setNotice(els.globalNotice, message, tone);
	}

	function clearTimers() {
		if (state.cooldownTimer) {
			clearTimeout(state.cooldownTimer);
			state.cooldownTimer = null;
		}
		if (state.recheckTimer) {
			clearTimeout(state.recheckTimer);
			state.recheckTimer = null;
		}
		if (state.copyResetTimer) {
			clearTimeout(state.copyResetTimer);
			state.copyResetTimer = null;
		}
	}

	function resetPasswordVisibility(inputEl) {
		if (!inputEl) return;
		inputEl.type = 'password';
		for (const btn of document.querySelectorAll('.toggle-pw')) {
			if (btn.getAttribute('data-toggle-target') === inputEl.id) {
				btn.textContent = '显示';
				btn.setAttribute('aria-label', '显示密码');
			}
		}
	}

	function setSession(tokens) {
		state.session = {
			access_token: tokens.access_token,
			refresh_token: tokens.refresh_token,
			access_expires_at: tokens.access_expires_at || '',
			refresh_expires_at: tokens.refresh_expires_at || '',
			user_id: tokens.user_id || '',
			refresh_request_id: '',
			refresh_started_at: 0,
		};
		saveStoredSession(state.session);
	}

	function clearSession(noticeMessage = '') {
		clearTimers();
		state.sessionEpoch += 1;
		state.session = null;
		state.refreshPromise = null;
		state.me = null;
		state.quota = null;
		state.quotaError = null;
		state.overview = null;
		state.overviewLoaded = false;
		state.overviewError = null;
		state.usage = null;
		state.usageError = null;
		state.keys = [];
		state.keysLoaded = false;
		state.keysError = null;
		state.keysBusy = false;
		state.keysNotice = null;
		state.keysNoticeTone = 'is-info';
		state.keyCreateOpen = false;
		state.keyCreateBusy = false;
		state.keyCreateNotice = null;
		state.keyCreateNoticeTone = 'is-error';
		state.createdKey = null;
		state.createdKeyNotice = null;
		state.createdKeyNoticeTone = 'is-ok';
		state.confirmRevokeId = null;
		state.confirmRevokeAll = false;
		state.endpointsNotice = null;
		state.endpointsNoticeTone = 'is-ok';
		state.copiedEndpointId = null;
		state.purchaseBusy = false;
		if (els.keyCreatedValue) els.keyCreatedValue.textContent = '';
		state.purchaseBusyLabel = '';
		state.purchaseNotice = null;
		state.pendingPurchase = null;
		state.activePaymentLink = null;
		state.lastLink = null;
		state.paidRequestNo = null;
		state.awaitingReturn = false;
		state.queuedRefresh = false;
		state.cooldownUntil = 0;
		saveStoredSession(null);
		renderView();
		if (noticeMessage) setAuthNotice(noticeMessage, 'is-info');
	}

	async function readProblem(response) {
		const retryAfter = parseRetryAfterSeconds(response.headers.get('Retry-After'));
		let body = null;
		try {
			body = await response.json();
		} catch {
			body = null;
		}
		return { problem: body, retryAfter };
	}

	async function publicRequest(path, payload, errorContext) {
		let response;
		try {
			response = await fetch(path, {
				method: 'POST',
				headers: {
					'Content-Type': 'application/json',
					Accept: 'application/json, application/problem+json',
				},
				body: JSON.stringify(payload),
			});
		} catch {
			throw new Error('网络不可用，请检查连接后重试。');
		}
		if (response.ok) {
			if (response.status === 204) return null;
			return response.json();
		}
		const { problem, retryAfter } = await readProblem(response);
		const err = new Error(formatApiError(problem, retryAfter, errorContext));
		err.status = response.status;
		err.code = problem && problem.code;
		err.retryAfter = retryAfter;
		throw err;
	}

	function tokenNeedsRefresh(session) {
		if (!session || !session.access_expires_at) return false;
		const expiresMs = Date.parse(session.access_expires_at);
		if (!Number.isFinite(expiresMs)) return false;
		return expiresMs - Date.now() <= REFRESH_AHEAD_MS;
	}

	async function refreshSession(epoch) {
		if (state.refreshPromise) return state.refreshPromise;
		const current = state.session;
		if (!current || !current.refresh_token) {
			throw Object.assign(new Error('登录状态已过期，请重新登录。'), { status: 401 });
		}
		const now = Date.now();
		let requestId = current.refresh_request_id;
		let startedAt = Number(current.refresh_started_at) || 0;
		// 仅在 60 秒宽限期内沿用同一个 request_id，避免轮换响应丢失后的重试触发盗用检测。
		if (!requestId || !startedAt || now - startedAt >= REFRESH_GRACE_MS) {
			requestId = generateRequestId();
			startedAt = now;
			current.refresh_request_id = requestId;
			current.refresh_started_at = startedAt;
			saveStoredSession(current);
		}
		state.refreshPromise = (async () => {
			let response;
			try {
				response = await fetch('/v1/auth/refresh', {
					method: 'POST',
					headers: {
						'Content-Type': 'application/json',
						Accept: 'application/json, application/problem+json',
					},
					body: JSON.stringify({
						refresh_token: current.refresh_token,
						request_id: requestId,
					}),
				});
			} catch {
				throw new Error('网络不可用，无法刷新登录状态。');
			}
			if (epoch !== state.sessionEpoch) {
				throw Object.assign(new Error('stale'), { stale: true });
			}
			if (!response.ok) {
				const { problem, retryAfter } = await readProblem(response);
				if (response.status === 401) {
					clearSession('登录状态已过期，请重新登录。');
				}
				const err = new Error(formatApiError(problem, retryAfter, 'refresh'));
				err.status = response.status;
				err.retryAfter = retryAfter;
				throw err;
			}
			const tokens = await response.json();
			if (epoch !== state.sessionEpoch) {
				throw Object.assign(new Error('stale'), { stale: true });
			}
			setSession(tokens);
			return state.session;
		})();
		try {
			return await state.refreshPromise;
		} finally {
			state.refreshPromise = null;
		}
	}

	async function authFetch(path, options = {}, errorContext = '') {
		const epoch = state.sessionEpoch;
		if (!state.session) {
			throw Object.assign(new Error('请先登录。'), { status: 401 });
		}
		if (tokenNeedsRefresh(state.session)) {
			await refreshSession(epoch);
		}
		const send = async () => {
			const headers = {
				Accept: 'application/json, application/problem+json',
				Authorization: `Bearer ${state.session.access_token}`,
				...(options.headers || {}),
			};
			if (options.body !== undefined) {
				headers['Content-Type'] = 'application/json';
			}
			let response;
			try {
				response = await fetch(path, {
					method: options.method || 'GET',
					headers,
					body: options.body !== undefined ? JSON.stringify(options.body) : undefined,
				});
			} catch {
				throw new Error('网络不可用，请检查连接后重试。');
			}
			if (epoch !== state.sessionEpoch) {
				throw Object.assign(new Error('stale'), { stale: true });
			}
			return response;
		};
		let response = await send();
		let cachedProblem = null;
		if (response.status === 401 && state.session) {
			cachedProblem = await readProblem(response);
			// 签发 API 密钥等接口在当前密码错误时也返回 401 invalid_credentials，
			// 不能误判为登录失效，否则会多消耗一次密码失败预算并退出当前会话。
			if (!cachedProblem.problem || cachedProblem.problem.code !== 'invalid_credentials') {
				await refreshSession(epoch);
				response = await send();
				cachedProblem = null;
			}
		}
		if (response.status === 401) {
			if (!cachedProblem) cachedProblem = await readProblem(response);
			if (cachedProblem.problem && cachedProblem.problem.code === 'invalid_credentials') {
				const err = new Error(formatApiError(cachedProblem.problem, cachedProblem.retryAfter, errorContext));
				err.status = 401;
				err.code = 'invalid_credentials';
				err.retryAfter = cachedProblem.retryAfter;
				throw err;
			}
			clearSession('登录状态已过期，请重新登录。');
			throw Object.assign(new Error('登录状态已过期，请重新登录。'), { status: 401, stale: true });
		}
		if (response.ok) {
			if (response.status === 204) return null;
			return response.json();
		}
		const { problem, retryAfter } = await readProblem(response);
		const err = new Error(formatApiError(problem, retryAfter, errorContext));
		err.status = response.status;
		err.code = problem && problem.code;
		err.retryAfter = retryAfter;
		throw err;
	}

	function primaryIdentity() {
		const list = state.me && Array.isArray(state.me.identities) ? state.me.identities : [];
		return list.find((item) => item.kind === 'email') || list[0] || null;
	}

	function isContactVerified() {
		if (!state.me || !Array.isArray(state.me.identities)) return true;
		return state.me.identities.some((item) => Boolean(item.verified));
	}

	function isCooling() {
		return state.cooldownUntil > Date.now();
	}

	function startCooldown(seconds) {
		const wait = seconds > 0 ? seconds : 30;
		state.cooldownUntil = Date.now() + wait * 1000;
		if (state.cooldownTimer) clearTimeout(state.cooldownTimer);
		state.cooldownTimer = setTimeout(() => {
			state.cooldownTimer = null;
			state.cooldownUntil = 0;
			renderPurchase();
		}, wait * 1000);
		renderPurchase();
	}

	function activeLatestLink() {
		const now = Date.now();
		const candidates = [state.lastLink, state.overview && state.overview.latest_purchase];
		for (const item of candidates) {
			if (!item) continue;
			if (item.out_request_no && item.out_request_no === state.paidRequestNo) continue;
			const safePurchase = safePurchaseUrl(item.purchase_url);
			const safeQr = safeHttpsUrl(item.purchase_qr_code);
			if (!safePurchase && !safeQr) continue;
			const expiresMs = Date.parse(item.expires_at);
			if (Number.isFinite(expiresMs) && expiresMs > now) {
				return {
					...item,
					purchase_url: safePurchase || '',
					purchase_qr_code: safeQr || '',
				};
			}
		}
		return null;
	}

	function renderAuthMode() {
		const isRegister = !state.resetMode && state.authTab === 'register';
		const isLogin = !state.resetMode && state.authTab === 'login';
		els.authTabs.hidden = state.resetMode;
		els.panelLogin.hidden = !isLogin;
		els.panelRegister.hidden = !isRegister;
		els.panelReset.hidden = !state.resetMode;

		els.tabLogin.setAttribute('aria-selected', String(isLogin));
		els.tabLogin.tabIndex = isLogin ? 0 : -1;
		els.tabRegister.setAttribute('aria-selected', String(isRegister));
		els.tabRegister.tabIndex = isRegister ? 0 : -1;

		const pwMode = state.loginMode === 'password';
		els.modePassword.classList.toggle('is-active', pwMode);
		els.modePassword.setAttribute('aria-selected', String(pwMode));
		els.modePassword.tabIndex = pwMode ? 0 : -1;
		els.modeCode.classList.toggle('is-active', !pwMode);
		els.modeCode.setAttribute('aria-selected', String(!pwMode));
		els.modeCode.tabIndex = !pwMode ? 0 : -1;
		els.formLoginPassword.hidden = !pwMode;
		els.formLoginCode.hidden = pwMode;

		if (state.resetMode) {
			els.authHeading.textContent = '重设密码';
			els.authSubtitle.textContent = '通过邮箱验证码设置新密码并验证邮箱。';
		} else if (isRegister) {
			els.authHeading.textContent = '注册知新账号';
			els.authSubtitle.textContent = '验证邮箱后即可登录查看 API 额度与充值。';
		} else {
			els.authHeading.textContent = '登录知新账号';
			els.authSubtitle.textContent = '网页端开放账号注册、登录、额度与价目查看、积分充值、API 地址复制与个人密钥管理。';
		}
	}

	function renderAccountHeader() {
		const ident = primaryIdentity();
		const label = ident ? ident.identifier : (state.me ? state.me.user_id : '知新账号');
		els.accountEmail.textContent = label || '加载中…';
		const initial = label ? label.trim().charAt(0).toUpperCase() : '知';
		els.accountAvatar.textContent = initial || '知';
		if (state.me && state.me.created_at) {
			const created = new Date(state.me.created_at);
			els.accountMeta.textContent = Number.isFinite(created.getTime())
				? `创建于 ${created.toLocaleDateString('zh-CN')}`
				: '';
		} else {
			els.accountMeta.textContent = '';
		}
		els.unverifiedBanner.hidden = isContactVerified();
	}

	function renderQuota() {
		if (state.quotaError) {
			els.quotaErrorText.textContent = state.quotaError;
			els.quotaError.hidden = false;
		} else {
			els.quotaError.hidden = true;
		}
		const q = state.quota;
		const ov = state.overview;
		const verified = isContactVerified();

		if (!q) {
			els.quotaDay.textContent = '';
			els.freeRemainingVal.textContent = '—';
			els.freeTotalText.textContent = state.quotaError ? '' : '读取中…';
			els.freeProgress.hidden = true;
			els.usedBreakdown.textContent = state.quotaError ? '暂时无法读取' : '读取中…';
			els.reservedRow.hidden = true;
			els.paidUsedRow.hidden = true;
			els.chargedRow.hidden = true;
		} else {
			els.quotaDay.textContent = q.day ? `统计日期 ${q.day}` : '';
			const freeTotal = Number(q.free_points) || 0;
			if (freeTotal <= 0) {
				els.freeRemainingVal.textContent = '不限';
				els.freeTotalText.textContent = '每日免费额度不限';
				els.freeProgress.hidden = true;
			} else if (typeof q.free_remaining === 'number' && Number.isFinite(q.free_remaining)) {
				const rem = Math.max(0, q.free_remaining);
				els.freeRemainingVal.textContent = `${formatBalanceAmount(rem)} 分`;
				els.freeTotalText.textContent = `每日免费额度 ${formatBalanceAmount(freeTotal)} 分`;
				const pct = Math.max(0, Math.min(100, Math.round((rem / freeTotal) * 100)));
				els.freeProgress.value = pct;
				els.freeProgress.hidden = false;
			} else {
				els.freeRemainingVal.textContent = '—';
				els.freeTotalText.textContent = `每日免费额度 ${formatBalanceAmount(freeTotal)} 分`;
				els.freeProgress.hidden = true;
			}

			const parts = [];
			if (Number(q.chat_used_points) > 0) parts.push(`对话 ${formatPointAmount(q.chat_used_points)} 分`);
			if (Number(q.embedding_used_points) > 0) parts.push(`语义检索 ${formatPointAmount(q.embedding_used_points)} 分`);
			if (Number(q.pdf_used_points) > 0) parts.push(`图片与 PDF 识别 ${formatPointAmount(q.pdf_used_points)} 分`);
			if (parts.length > 0) {
				els.usedBreakdown.textContent = parts.join(' · ');
			} else if (Number(q.used_points) > 0) {
				els.usedBreakdown.textContent = '不足 0.1 分（已计入今日用量）';
			} else {
				els.usedBreakdown.textContent = '今日尚无消耗';
			}

			const reserved = Number(q.reserved_points) || 0;
			els.reservedRow.hidden = reserved <= 0;
			els.reservedVal.textContent = `${formatPointAmount(reserved)} 分`;

			const paidUsed = Number(q.paid_used_points) || 0;
			els.paidUsedRow.hidden = paidUsed <= 0;
			els.paidUsedVal.textContent = `${formatPointAmount(paidUsed)} 分`;

			if (typeof q.charged_points === 'number' && Number.isFinite(q.charged_points)) {
				els.chargedRow.hidden = false;
				els.chargedVal.textContent = q.charged_points <= 0
					? '今日未扣积分'
					: `${formatGroupDigits(q.charged_points)} 分`;
			} else {
				els.chargedRow.hidden = true;
			}
		}

		// 购买积分余额合并展示本地赠送额度与即刻收余额；是否含已发放额度以服务端
		// 返回的 grant_remaining_points 为准，不用两个快照之差反推。
		const quotaRemaining = q && typeof q.remaining_points === 'number' && Number.isFinite(q.remaining_points)
			? q.remaining_points
			: null;
		const grantRemaining = q && typeof q.grant_remaining_points === 'number' && Number.isFinite(q.grant_remaining_points)
			? q.grant_remaining_points
			: null;
		const hasGrant = grantRemaining !== null && grantRemaining > 0;
		const overviewRemaining = ov && !ov.balance_unavailable && (ov.product || Number(ov.balance_points) > 0)
			? Number(ov.balance_points)
			: null;
		if (!verified) {
			els.paidBalanceVal.textContent = '—';
			els.paidBalanceSub.textContent = '邮箱验证后可查看';
		} else if (quotaRemaining !== null && (overviewRemaining === null || hasGrant)) {
			els.paidBalanceVal.textContent = `${formatBalanceAmount(quotaRemaining)} 分`;
			if (ov && ov.balance_unavailable) {
				els.paidBalanceSub.textContent = hasGrant
					? '含已发放额度，即刻收余额暂时查不到'
					: '显示最近同步的余额，即刻收余额暂时查不到';
			} else if (overviewRemaining !== null && hasGrant) {
				els.paidBalanceSub.textContent = `不过期，含已发放 ${formatBalanceAmount(grantRemaining)} 分（应用与个人 API 密钥共用）`;
			} else {
				els.paidBalanceSub.textContent = '不过期，应用与个人 API 密钥共用';
			}
		} else if (ov && ov.balance_unavailable) {
			els.paidBalanceVal.textContent = '暂时查不到';
			els.paidBalanceSub.textContent = '稍后可点击刷新余额';
		} else if (overviewRemaining !== null) {
			els.paidBalanceVal.textContent = `${formatBalanceAmount(overviewRemaining)} 分`;
			els.paidBalanceSub.textContent = '不过期，应用与个人 API 密钥共用';
		} else if (state.overviewLoaded && !state.overviewError) {
			els.paidBalanceVal.textContent = '未开通';
			els.paidBalanceSub.textContent = '当前服务未开通积分包';
		} else {
			els.paidBalanceVal.textContent = '—';
			els.paidBalanceSub.textContent = state.overviewError ? '暂时无法读取余额' : '读取中…';
		}
	}

	function renderPurchaseNotice() {
		const notice = state.purchaseNotice;
		if (!notice) {
			els.purchaseNotice.hidden = true;
			els.purchaseNoticeText.textContent = '';
			els.purchaseNoticeActions.replaceChildren();
			return;
		}
		els.purchaseNotice.className = `notice is-${state.purchaseNoticeTone}`;
		els.purchaseNoticeText.textContent = notice;
		const actions = [];
		const enabled = !state.purchaseBusy && !isCooling();

		if (state.activePaymentLink) {
			const safePurchase = safePurchaseUrl(state.activePaymentLink.purchase_url);
			const safeQr = safeHttpsUrl(state.activePaymentLink.purchase_qr_code);
			if (safeQr) {
				const qrAnchor = document.createElement('a');
				qrAnchor.className = 'btn-secondary btn-sm link-btn';
				qrAnchor.href = safeQr;
				qrAnchor.target = '_blank';
				qrAnchor.rel = 'noopener noreferrer';
				qrAnchor.textContent = '打开扫码支付页';
				qrAnchor.addEventListener('click', () => {
					state.awaitingReturn = true;
				});
				actions.push(qrAnchor);
			}
			if (safePurchase && safePurchase !== safeQr) {
				const openAnchor = document.createElement('a');
				openAnchor.className = safeQr ? 'btn-ghost btn-sm link-btn' : 'btn-secondary btn-sm link-btn';
				openAnchor.href = safePurchase;
				if (!isAlipayScheme(safePurchase)) {
					openAnchor.target = '_blank';
				}
				openAnchor.rel = 'noopener noreferrer';
				openAnchor.textContent = isAlipayScheme(safePurchase) ? '打开支付宝' : '打开购买页';
				openAnchor.addEventListener('click', () => {
					state.awaitingReturn = true;
				});
				actions.push(openAnchor);
			}
			if (safeQr || safePurchase) {
				const copyBtn = document.createElement('button');
				copyBtn.type = 'button';
				copyBtn.className = 'btn-ghost btn-sm';
				copyBtn.textContent = '复制链接';
				copyBtn.disabled = state.purchaseBusy;
				copyBtn.addEventListener('click', () => {
					void copyActivePaymentLink();
				});
				actions.push(copyBtn);
			}
		} else if (state.pendingPurchase) {
			const retryBtn = document.createElement('button');
			retryBtn.type = 'button';
			retryBtn.className = 'btn-ghost btn-sm';
			retryBtn.textContent = '重试';
			retryBtn.disabled = !enabled;
			retryBtn.addEventListener('click', () => {
				const pending = state.pendingPurchase;
				if (pending) void buyOption(pending.option, pending.requestNo);
			});
			actions.push(retryBtn);
		}

		els.purchaseNoticeActions.replaceChildren(...actions);
		els.purchaseNotice.hidden = false;
	}

	function renderPurchase() {
		const verified = isContactVerified();
		const enabled = !state.purchaseBusy && !isCooling();
		els.refreshBalanceBtn.disabled = state.purchaseBusy || !verified;
		els.purchaseBusyText.hidden = !state.purchaseBusy;
		els.purchaseBusyText.textContent = state.purchaseBusyLabel || '';

		if (!state.overviewLoaded && !state.overviewError) {
			els.purchaseLoading.hidden = false;
			els.purchaseError.hidden = true;
			els.purchaseEmpty.hidden = true;
			els.purchaseOptions.hidden = true;
			els.latestPurchaseWrap.hidden = true;
			renderPurchaseNotice();
			return;
		}
		els.purchaseLoading.hidden = true;

		if (state.overviewError) {
			els.purchaseErrorText.textContent = state.overviewError;
			els.purchaseError.hidden = false;
			if (!state.overview) {
				els.purchaseEmpty.hidden = true;
				els.purchaseOptions.hidden = true;
				els.latestPurchaseWrap.hidden = true;
				renderPurchaseNotice();
				return;
			}
		} else {
			els.purchaseError.hidden = true;
		}

		if (!verified) {
			els.purchaseEmpty.textContent = '请先验证邮箱后再查看积分包档位与购买。';
			els.purchaseEmpty.hidden = false;
			els.purchaseOptions.hidden = true;
			els.latestPurchaseWrap.hidden = true;
			renderPurchaseNotice();
			return;
		}

		const product = state.overview && state.overview.product;
		if (!product) {
			els.purchaseEmpty.textContent = '当前服务尚未开通在线积分包购买，每日免费额度可正常使用。';
			els.purchaseEmpty.hidden = false;
			els.purchaseOptions.hidden = true;
			els.latestPurchaseWrap.hidden = true;
			renderPurchaseNotice();
			return;
		}
		if (product.capability_status !== 'ENABLED') {
			els.purchaseEmpty.textContent = productStatusText(product.capability_status);
			els.purchaseEmpty.hidden = false;
			els.purchaseOptions.hidden = true;
			els.latestPurchaseWrap.hidden = true;
			renderPurchaseNotice();
			return;
		}
		if (product.billing_mode !== 'QUANTITY' || product.quota_unit !== 'POINT') {
			els.purchaseEmpty.textContent = '当前商品不是按积分出售的规格，暂时不能购买。';
			els.purchaseEmpty.hidden = false;
			els.purchaseOptions.hidden = true;
			els.latestPurchaseWrap.hidden = true;
			renderPurchaseNotice();
			return;
		}

		const options = Array.isArray(product.options) ? product.options : [];
		if (options.length === 0) {
			els.purchaseEmpty.textContent = '暂时没有可供购买的积分档位。';
			els.purchaseEmpty.hidden = false;
			els.purchaseOptions.hidden = true;
		} else {
			els.purchaseEmpty.hidden = true;
			const freePoints = state.quota ? Number(state.quota.free_points) || 0 : 0;
			const rows = options.map((option) => {
				const row = document.createElement('div');
				row.className = 'option-row';

				const info = document.createElement('div');
				info.className = 'option-info';

				const top = document.createElement('div');
				top.className = 'option-top';
				const name = document.createElement('span');
				name.className = 'option-name';
				name.textContent = option.display_name || '积分包';
				const price = document.createElement('span');
				price.className = 'option-price tabular';
				price.textContent = `¥${option.price}`;
				top.append(name, price);

				const pts = document.createElement('span');
				pts.className = 'option-points tabular';
				pts.textContent = `${formatGroupDigits(option.quota_amount)} 分`;
				info.append(top, pts);

				if (freePoints > 0 && Number(option.quota_amount) > 0) {
					const conv = document.createElement('span');
					conv.className = 'option-conv';
					conv.textContent = `按当前免费额度折合 ${formatQuotaDays(option.quota_amount / freePoints)} 天用量`;
					info.append(conv);
				}

				const btn = document.createElement('button');
				btn.type = 'button';
				btn.className = 'btn-primary btn-sm';
				btn.textContent = '购买';
				btn.setAttribute('aria-label', `购买 ${option.display_name || '积分包'}`);
				btn.disabled = !enabled;
				btn.addEventListener('click', () => {
					void buyOption(option);
				});

				row.append(info, btn);
				return row;
			});
			els.purchaseOptions.replaceChildren(...rows);
			els.purchaseOptions.hidden = false;
		}

		const latest = activeLatestLink();
		els.latestPurchaseWrap.hidden = !latest;
		els.continueLatestBtn.disabled = !enabled;
		renderPurchaseNotice();
	}

	async function copyText(text) {
		const nav = globalThis.navigator;
		if (nav && nav.clipboard && typeof nav.clipboard.writeText === 'function') {
			await nav.clipboard.writeText(text);
			return;
		}
		throw new Error('clipboard_unavailable');
	}

	function activeKeyCount() {
		return state.keys.filter((item) => !item.revoked).length;
	}

	function renderEndpoints() {
		if (!els.endpointsList || !els.endpointsNotice) return;
		const endpoints = buildOpenEndpoints();
		const rows = endpoints.map((item) => {
			const row = document.createElement('div');
			row.className = 'endpoint-row';

			const info = document.createElement('div');
			info.className = 'endpoint-info';

			const head = document.createElement('div');
			head.className = 'endpoint-head';
			const label = document.createElement('span');
			label.className = 'endpoint-label';
			label.textContent = item.label;
			const method = document.createElement('span');
			method.className = 'endpoint-method';
			method.textContent = item.method;
			head.append(label, method);

			const url = document.createElement('code');
			url.className = 'mono-block endpoint-url';
			url.textContent = item.url;

			const desc = document.createElement('span');
			desc.className = 'endpoint-desc';
			desc.textContent = item.desc;

			info.append(head, url, desc);

			const btn = document.createElement('button');
			btn.type = 'button';
			btn.className = 'btn-secondary btn-sm';
			btn.textContent = state.copiedEndpointId === item.id ? '已复制' : '复制';
			btn.setAttribute('aria-label', `复制${item.label}`);
			btn.addEventListener('click', () => {
				void copyEndpoint(item);
			});

			row.append(info, btn);
			return row;
		});
		els.endpointsList.replaceChildren(...rows);
		setNotice(els.endpointsNotice, state.endpointsNotice, state.endpointsNoticeTone);
	}

	async function copyEndpoint(item) {
		try {
			await copyText(item.url);
			state.copiedEndpointId = item.id;
			state.endpointsNoticeTone = 'is-ok';
			state.endpointsNotice = `已复制${item.label}。`;
			if (state.copyResetTimer) clearTimeout(state.copyResetTimer);
			state.copyResetTimer = setTimeout(() => {
				state.copyResetTimer = null;
				if (state.copiedEndpointId === item.id) {
					state.copiedEndpointId = null;
					renderEndpoints();
				}
			}, COPY_RESET_MS);
		} catch {
			state.copiedEndpointId = null;
			state.endpointsNoticeTone = 'is-warning';
			state.endpointsNotice = `无法自动复制${item.label}，请选中地址后手动复制。`;
		}
		renderEndpoints();
	}

	function renderApiKeys() {
		if (!els.keysList) return;
		const verified = isContactVerified();
		const activeCount = activeKeyCount();
		const atLimit = activeCount >= MAX_ACTIVE_API_KEYS;
		const busy = state.keysBusy || state.keyCreateBusy;

		if (state.keysLoaded) {
			els.apiKeysSummary.textContent = atLimit
				? `有效 ${activeCount} / ${MAX_ACTIVE_API_KEYS} 把（已达上限） · 仅消耗购买积分，不使用每日免费额度`
				: `有效 ${activeCount} / ${MAX_ACTIVE_API_KEYS} 把 · 仅消耗购买积分，不使用每日免费额度`;
		} else {
			els.apiKeysSummary.textContent = `最多同时保留 ${MAX_ACTIVE_API_KEYS} 把有效密钥 · 仅消耗购买积分，不使用每日免费额度`;
		}

		els.keysUnverifiedHint.hidden = verified;
		els.openKeyCreateBtn.disabled = busy || (state.keysLoaded && atLimit);
		els.openKeyCreateBtn.textContent = state.keyCreateOpen ? '收起申请表单' : '申请新密钥';
		els.refreshKeysBtn.disabled = busy;
		els.revokeAllKeysBtn.hidden = activeCount === 0;
		els.revokeAllKeysBtn.disabled = busy;

		els.keyCreatePanel.hidden = !state.keyCreateOpen;
		els.submitKeyCreate.disabled = busy;
		els.cancelKeyCreate.disabled = busy;
		setNotice(els.keyCreateNotice, state.keyCreateNotice, state.keyCreateNoticeTone);

		if (state.createdKey) {
			els.keyCreatedPanel.hidden = false;
			els.keyCreatedTitle.textContent = `密钥“${state.createdKey.name || '未命名密钥'}”已签发`;
			els.keyCreatedValue.textContent = state.createdKey.key;
			setNotice(els.keyCreatedNotice, state.createdKeyNotice, state.createdKeyNoticeTone);
		} else {
			els.keyCreatedPanel.hidden = true;
			els.keyCreatedValue.textContent = '';
			setNotice(els.keyCreatedNotice, '');
		}

		if (state.confirmRevokeAll && activeCount > 0) {
			els.revokeAllConfirm.hidden = false;
			els.revokeAllConfirmText.textContent = `确认撤销全部 ${activeCount} 把有效密钥？撤销后立即失效，使用这些密钥的工具将无法继续调用模型，当前登录状态不受影响。`;
			els.confirmRevokeAllBtn.disabled = busy;
			els.cancelRevokeAllBtn.disabled = busy;
		} else {
			state.confirmRevokeAll = false;
			els.revokeAllConfirm.hidden = true;
		}

		setNotice(els.keysNotice, state.keysNotice, state.keysNoticeTone);

		if (!state.keysLoaded && !state.keysError) {
			els.keysLoading.hidden = false;
			els.keysError.hidden = true;
			els.keysEmpty.hidden = true;
			els.keysList.hidden = true;
			return;
		}
		els.keysLoading.hidden = true;

		if (state.keysError) {
			els.keysErrorText.textContent = state.keysError;
			els.keysError.hidden = false;
			if (!state.keysLoaded) {
				els.keysEmpty.hidden = true;
				els.keysList.hidden = true;
				return;
			}
		} else {
			els.keysError.hidden = true;
		}

		if (state.keys.length === 0) {
			els.keysEmpty.hidden = Boolean(state.keysError);
			els.keysList.hidden = true;
			els.keysList.replaceChildren();
			return;
		}

		els.keysEmpty.hidden = true;
		const rows = state.keys.map((key) => {
			const row = document.createElement('div');
			row.className = key.revoked ? 'key-row is-revoked' : 'key-row';

			const info = document.createElement('div');
			info.className = 'key-info';

			const head = document.createElement('div');
			head.className = 'key-head';
			const displayName = key.name || '未命名密钥';
			const nameEl = document.createElement('span');
			nameEl.className = 'key-name';
			nameEl.textContent = displayName;
			const tag = document.createElement('span');
			tag.className = key.revoked ? 'status-tag is-revoked' : 'status-tag is-active';
			tag.textContent = key.revoked ? '已撤销' : '有效';
			head.append(nameEl, tag);

			const createdText = formatDateTime(key.created_at);
			const lastUsedText = key.last_used_at
				? `最近使用 ${formatDateTime(key.last_used_at)}`
				: '尚未使用';
			const metaParts = [`${key.prefix || 'zx_'}…`];
			if (createdText) metaParts.push(`创建于 ${createdText}`);
			metaParts.push(lastUsedText);
			const meta = document.createElement('span');
			meta.className = 'key-meta tabular';
			meta.textContent = metaParts.join(' · ');

			info.append(head, meta);
			row.append(info);

			if (!key.revoked) {
				const actions = document.createElement('div');
				actions.className = 'key-actions';
				if (state.confirmRevokeId === key.id) {
					const tip = document.createElement('span');
					tip.className = 'key-confirm-text';
					tip.textContent = '撤销后立即失效';
					const confirmBtn = document.createElement('button');
					confirmBtn.type = 'button';
					confirmBtn.className = 'btn-danger btn-sm';
					confirmBtn.textContent = '确认撤销';
					confirmBtn.disabled = busy;
					confirmBtn.setAttribute('aria-label', `确认撤销 ${displayName}`);
					confirmBtn.addEventListener('click', () => {
						void revokeApiKey(key);
					});
					const cancelBtn = document.createElement('button');
					cancelBtn.type = 'button';
					cancelBtn.className = 'btn-ghost btn-sm';
					cancelBtn.textContent = '取消';
					cancelBtn.disabled = busy;
					cancelBtn.addEventListener('click', () => {
						state.confirmRevokeId = null;
						renderApiKeys();
					});
					actions.append(tip, confirmBtn, cancelBtn);
				} else {
					const revokeBtn = document.createElement('button');
					revokeBtn.type = 'button';
					revokeBtn.className = 'btn-danger-ghost btn-sm';
					revokeBtn.textContent = '撤销';
					revokeBtn.disabled = busy;
					revokeBtn.setAttribute('aria-label', `撤销 ${displayName}`);
					revokeBtn.addEventListener('click', () => {
						state.confirmRevokeAll = false;
						state.confirmRevokeId = key.id;
						state.keysNotice = null;
						renderApiKeys();
					});
					actions.append(revokeBtn);
				}
				row.append(actions);
			}

			return row;
		});
		els.keysList.replaceChildren(...rows);
		els.keysList.hidden = false;
	}

	async function refreshApiKeys(clearNotice = false) {
		if (!state.session) return;
		const epoch = state.sessionEpoch;
		state.keysBusy = true;
		if (clearNotice) state.keysNotice = null;
		renderApiKeys();
		try {
			const data = await authFetch('/v1/me/api-keys', {}, 'api_keys');
			if (epoch !== state.sessionEpoch) return;
			state.keys = data && Array.isArray(data.keys) ? data.keys : [];
			state.keysLoaded = true;
			state.keysError = null;
		} catch (err) {
			if (err && err.stale) return;
			state.keysError = (err && err.message) || '暂时无法读取密钥列表。';
		} finally {
			if (epoch === state.sessionEpoch) {
				state.keysBusy = false;
				renderApiKeys();
			}
		}
	}

	async function createApiKey(name, password) {
		if (!state.session || state.keyCreateBusy || state.keysBusy) return;
		const epoch = state.sessionEpoch;
		state.keyCreateBusy = true;
		state.keyCreateNotice = null;
		state.keysNotice = null;
		renderApiKeys();
		let created = null;
		try {
			created = await authFetch('/v1/me/api-keys', {
				method: 'POST',
				body: { name, password },
			}, 'api_key_create');
			if (epoch !== state.sessionEpoch) return;
			state.createdKey = created;
			state.createdKeyNotice = null;
			state.keyCreateOpen = false;
			state.keyCreateNotice = null;
			els.keyNameInput.value = '';
			els.keyPasswordInput.value = '';
			resetPasswordVisibility(els.keyPasswordInput);
		} catch (err) {
			if (err && err.stale) return;
			state.keyCreateNoticeTone = 'is-error';
			state.keyCreateNotice = (err && err.message) || '申请密钥失败，请稍后重试。';
		} finally {
			if (epoch === state.sessionEpoch) {
				state.keyCreateBusy = false;
				renderApiKeys();
			}
		}
		if (created && epoch === state.sessionEpoch) {
			await refreshApiKeys(false);
		}
	}

	async function copyCreatedKey() {
		if (!state.createdKey || !state.createdKey.key) return;
		try {
			await copyText(state.createdKey.key);
			state.createdKeyNoticeTone = 'is-ok';
			state.createdKeyNotice = '已复制完整密钥，请妥善保管。';
		} catch {
			state.createdKeyNoticeTone = 'is-warning';
			state.createdKeyNotice = '无法自动复制密钥，请选中上方密钥文本后手动复制。';
		}
		renderApiKeys();
	}

	async function revokeApiKey(key) {
		if (!state.session || state.keysBusy || state.keyCreateBusy) return;
		const epoch = state.sessionEpoch;
		state.keysBusy = true;
		state.keysNotice = null;
		renderApiKeys();
		let shouldRefresh = false;
		try {
			await authFetch(`/v1/me/api-keys/${encodeURIComponent(key.id)}`, {
				method: 'DELETE',
			}, 'api_key_revoke');
			if (epoch !== state.sessionEpoch) return;
			state.confirmRevokeId = null;
			if (state.createdKey && state.createdKey.id === key.id) {
				state.createdKey = null;
			}
			state.keysNoticeTone = 'is-ok';
			state.keysNotice = `已撤销密钥“${key.name || '未命名密钥'}”。`;
			shouldRefresh = true;
		} catch (err) {
			if (err && err.stale) return;
			state.confirmRevokeId = null;
			if (err && err.status === 404) {
				state.keysNoticeTone = 'is-info';
				state.keysNotice = '该密钥已失效或不存在，已为你刷新列表。';
				shouldRefresh = true;
			} else {
				state.keysNoticeTone = 'is-error';
				state.keysNotice = (err && err.message) || '撤销密钥失败，请稍后重试。';
			}
		} finally {
			if (epoch === state.sessionEpoch) {
				state.keysBusy = false;
				renderApiKeys();
			}
		}
		if (shouldRefresh && epoch === state.sessionEpoch) {
			await refreshApiKeys(false);
		}
	}

	async function revokeAllApiKeys() {
		if (!state.session || state.keysBusy || state.keyCreateBusy) return;
		const epoch = state.sessionEpoch;
		state.keysBusy = true;
		state.keysNotice = null;
		renderApiKeys();
		let shouldRefresh = false;
		try {
			await authFetch('/v1/me/api-keys', {
				method: 'DELETE',
			}, 'api_key_revoke_all');
			if (epoch !== state.sessionEpoch) return;
			state.confirmRevokeAll = false;
			state.confirmRevokeId = null;
			state.createdKey = null;
			state.keysNoticeTone = 'is-ok';
			state.keysNotice = '已撤销全部有效密钥。';
			shouldRefresh = true;
		} catch (err) {
			if (err && err.stale) return;
			state.confirmRevokeAll = false;
			state.keysNoticeTone = 'is-error';
			state.keysNotice = (err && err.message) || '撤销全部密钥失败，请稍后重试。';
		} finally {
			if (epoch === state.sessionEpoch) {
				state.keysBusy = false;
				renderApiKeys();
			}
		}
		if (shouldRefresh && epoch === state.sessionEpoch) {
			await refreshApiKeys(false);
		}
	}

	function renderPricing() {
		if (!els.pricingVersion || !els.pricingBody || !els.pricingTableWrap || !els.pricingStatus) return;
		const prices = state.usage && state.usage.prices;
		if (!prices) {
			els.pricingTableWrap.hidden = true;
			els.pricingBody.replaceChildren();
			if (els.tokenTableSection) els.tokenTableSection.hidden = true;
			if (els.tokenHead) els.tokenHead.replaceChildren();
			if (els.tokenBody) els.tokenBody.replaceChildren();
			if (state.usageError) {
				els.pricingVersion.textContent = '实时价目暂不可用';
				els.pricingStatus.textContent = state.usageError;
				els.pricingStatus.hidden = false;
			} else {
				els.pricingVersion.textContent = '正在读取实时价目…';
				els.pricingStatus.hidden = true;
			}
			return;
		}
		const mult = Math.max(1, Number(prices.peak_multiplier) || 1);
		const input = Number(prices.input_points) || 0;
		const cached = Number(prices.cached_input_points) || 0;
		const output = Number(prices.output_points) || 0;
		const embedding = Number(prices.embedding_points) || 0;
		const page = Number(prices.pdf_page_points) || 0;
		const imageTokens = Number(prices.image_tokens) || 2048;
		const hasPeak = mult > 1;
		const rows = [
			[
				hasPeak ? '对话（空闲时段）' : '对话',
				`未命中 ${formatPointAmount(input)} · 命中 ${formatPointAmount(cached)} · 输出 ${formatPointAmount(output)} 分 / 百万 Token`,
				`每张图片折 ${formatGroupDigits(imageTokens)} 个输入 Token`,
			],
		];
		if (hasPeak) {
			rows.push([
				`对话（高峰 ${mult} 倍）`,
				`未命中 ${formatPointAmount(input * mult)} · 命中 ${formatPointAmount(cached * mult)} · 输出 ${formatPointAmount(output * mult)} 分 / 百万 Token`,
				'工作日 09:00–12:00、14:00–18:00（北京时间）',
			]);
		}
		rows.push(
			[
				'语义检索嵌入',
				`${formatPointAmount(embedding)} 分 / 百万输入 Token`,
				'按成功返回向量的文本输入计量，不分峰谷',
			],
			[
				'图片与 PDF 精细解析',
				`${formatPointAmount(page)} 分 / 页`,
				'一张图计一页；复用页、空页与端侧轻量解析免费，不分峰谷',
			],
		);
		els.pricingVersion.textContent = `当前生效版本：${String(prices.version || 'v1')}`;
		els.pricingStatus.hidden = true;
		els.pricingBody.replaceChildren(...rows.map(([name, price, note]) => {
			const tr = document.createElement('tr');
			const tdName = document.createElement('td');
			tdName.textContent = name;
			const tdPrice = document.createElement('td');
			tdPrice.className = 'tabular';
			tdPrice.textContent = price;
			const tdNote = document.createElement('td');
			tdNote.textContent = note;
			tr.append(tdName, tdPrice, tdNote);
			return tr;
		}));
		els.pricingTableWrap.hidden = false;
		if (els.tokenTableSection && els.tokenHead && els.tokenBody) {
			const table = buildTokenConversionTable(prices);
			const headRow = document.createElement('tr');
			for (const title of table.headers) {
				const th = document.createElement('th');
				th.setAttribute('scope', 'col');
				th.textContent = title;
				headRow.append(th);
			}
			els.tokenHead.replaceChildren(headRow);
			els.tokenBody.replaceChildren(...table.rows.map((item) => {
				const tr = document.createElement('tr');
				const tdLabel = document.createElement('td');
				tdLabel.textContent = item.label;
				const tdRatio = document.createElement('td');
				tdRatio.className = 'tabular';
				const chip = document.createElement('code');
				chip.className = 'ratio-chip';
				chip.textContent = item.ratio;
				tdRatio.append(chip);
				if (item.fraction) {
					const frac = document.createElement('span');
					frac.textContent = item.fraction;
					tdRatio.append(frac);
				}
				const tdOffTokens = document.createElement('td');
				tdOffTokens.className = 'tabular';
				tdOffTokens.textContent = item.offTokens;
				const tdOffCost = document.createElement('td');
				tdOffCost.className = 'tabular';
				tdOffCost.textContent = item.offCost;
				tr.append(tdLabel, tdRatio, tdOffTokens, tdOffCost);
				if (table.hasPeak) {
					const tdPeakTokens = document.createElement('td');
					tdPeakTokens.className = 'tabular';
					tdPeakTokens.textContent = item.peakTokens;
					const tdPeakCost = document.createElement('td');
					tdPeakCost.className = 'tabular';
					tdPeakCost.textContent = item.peakCost;
					tr.append(tdPeakTokens, tdPeakCost);
				}
				return tr;
			}));
			els.tokenTableSection.hidden = false;
		}
	}

	function renderView() {
		const signedIn = Boolean(state.session);
		els.authView.hidden = signedIn;
		els.quotaView.hidden = !signedIn;
		els.logoutBtn.hidden = !signedIn;
		if (signedIn) {
			renderAccountHeader();
			renderQuota();
			renderPurchase();
			renderEndpoints();
			renderApiKeys();
			renderPricing();
		} else {
			renderAuthMode();
		}
	}

	async function loadAccountData() {
		if (!state.session) return;
		const epoch = state.sessionEpoch;
		els.refreshAllBtn.disabled = true;
		setGlobalNotice('');
		const [meRes, quotaRes, overviewRes, usageRes, keysRes] = await Promise.allSettled([
			authFetch('/v1/me', {}, 'me'),
			authFetch('/v1/llm/quota', {}, 'quota'),
			authFetch('/v1/me/model-quota-purchases', {}, 'overview'),
			authFetch('/v1/llm/usage', {}, 'usage'),
			authFetch('/v1/me/api-keys', {}, 'api_keys'),
		]);
		if (epoch !== state.sessionEpoch) return;
		els.refreshAllBtn.disabled = false;

		if (meRes.status === 'fulfilled') {
			state.me = meRes.value;
		} else if (!meRes.reason || !meRes.reason.stale) {
			setGlobalNotice((meRes.reason && meRes.reason.message) || '暂时无法读取账号信息。', 'is-error');
		}

		if (quotaRes.status === 'fulfilled') {
			state.quota = quotaRes.value;
			state.quotaError = null;
		} else if (!quotaRes.reason || !quotaRes.reason.stale) {
			state.quotaError = (quotaRes.reason && quotaRes.reason.message) || '暂时无法读取今日额度。';
		}

		if (overviewRes.status === 'fulfilled') {
			state.overview = overviewRes.value;
			state.overviewLoaded = true;
			state.overviewError = null;
		} else if (!overviewRes.reason || !overviewRes.reason.stale) {
			state.overviewLoaded = true;
			state.overviewError = (overviewRes.reason && overviewRes.reason.message) || '暂时无法读取购买信息。';
		}

		if (usageRes.status === 'fulfilled') {
			state.usage = usageRes.value;
			state.usageError = null;
		} else if (!usageRes.reason || !usageRes.reason.stale) {
			state.usage = null;
			state.usageError = (usageRes.reason && usageRes.reason.message) || '暂时无法读取实时价目。';
		}

		if (keysRes.status === 'fulfilled') {
			state.keys = keysRes.value && Array.isArray(keysRes.value.keys) ? keysRes.value.keys : [];
			state.keysLoaded = true;
			state.keysError = null;
		} else if (!keysRes.reason || !keysRes.reason.stale) {
			state.keysError = (keysRes.reason && keysRes.reason.message) || '暂时无法读取密钥列表。';
		}

		renderAccountHeader();
		renderQuota();
		renderPurchase();
		renderEndpoints();
		renderApiKeys();
		renderPricing();
	}

	async function refreshQuotaOnly() {
		const epoch = state.sessionEpoch;
		try {
			const quota = await authFetch('/v1/llm/quota', {}, 'quota');
			if (epoch !== state.sessionEpoch) return;
			state.quota = quota;
			state.quotaError = null;
			renderQuota();
		} catch (err) {
			if (err && err.stale) return;
			state.quotaError = err.message || '暂时无法读取今日额度。';
			renderQuota();
		}
	}

	async function refreshOverviewOnly() {
		const epoch = state.sessionEpoch;
		try {
			const overview = await authFetch('/v1/me/model-quota-purchases', {}, 'overview');
			if (epoch !== state.sessionEpoch) return;
			state.overview = overview;
			state.overviewLoaded = true;
			state.overviewError = null;
			renderQuota();
			renderPurchase();
			return overview;
		} catch (err) {
			if (err && err.stale) return null;
			state.overviewLoaded = true;
			state.overviewError = err.message || '暂时无法读取购买信息。';
			renderPurchase();
			return null;
		}
	}

	async function refreshBalance(quiet = false) {
		if (!state.session) return false;
		if (state.purchaseBusy) {
			state.queuedRefresh = true;
			return false;
		}
		const epoch = state.sessionEpoch;
		const previous = state.overview && !state.overview.balance_unavailable
			? Number(state.overview.balance_points)
			: null;
		state.purchaseBusy = true;
		state.purchaseBusyLabel = quiet ? '正在核对积分余额…' : '正在刷新余额…';
		if (!quiet) {
			state.purchaseNotice = null;
			state.pendingPurchase = null;
		}
		renderPurchase();

		let refreshed = false;
		try {
			const balance = await authFetch('/v1/me/model-quota-purchases/quota', {}, 'balance');
			if (epoch !== state.sessionEpoch) return false;
			refreshed = true;
			const remaining = Number(balance.remaining) || 0;
			state.overview = {
				...(state.overview || {}),
				balance_points: remaining,
				balance_unavailable: false,
			};
			state.overviewLoaded = true;
			const increased = previous !== null && remaining > previous;
			if (increased) {
				const link = activeLatestLink();
				if (link && link.out_request_no) state.paidRequestNo = link.out_request_no;
				state.activePaymentLink = null;
				state.purchaseNoticeTone = 'ok';
				state.purchaseNotice = `余额已更新：当前可用 ${formatBalanceAmount(remaining)} 分。`;
				await refreshQuotaOnly();
			} else if (!quiet) {
				state.purchaseNoticeTone = 'info';
				state.purchaseNotice = `当前可用余额 ${formatBalanceAmount(remaining)} 分。`;
			}
		} catch (err) {
			if (err && err.stale) return false;
			state.purchaseNoticeTone = 'error';
			state.purchaseNotice = err.status === 429
				? err.message
				: '暂时无法查询余额，请稍后再试。';
		} finally {
			if (epoch === state.sessionEpoch) {
				state.purchaseBusy = false;
				state.purchaseBusyLabel = '';
				renderQuota();
				renderPurchase();
				if (state.queuedRefresh) {
					state.queuedRefresh = false;
					void refreshBalance(true);
				}
			}
		}
		return refreshed;
	}

	async function refreshAfterReturn() {
		const before = state.overview && !state.overview.balance_unavailable
			? Number(state.overview.balance_points)
			: null;
		const link = activeLatestLink();
		const ok = await refreshBalance(true);
		if (!ok || before === null) return;
		const after = state.overview && !state.overview.balance_unavailable
			? Number(state.overview.balance_points)
			: null;
		const expired = link && Number.isFinite(Date.parse(link.expires_at)) && Date.parse(link.expires_at) <= Date.now();
		if ((after !== null && after !== before) || expired) return;
		if (state.recheckTimer) clearTimeout(state.recheckTimer);
		state.recheckTimer = setTimeout(() => {
			state.recheckTimer = null;
			if (state.session) void refreshBalance(true);
		}, RESUME_RECHECK_DELAY_MS);
	}

	function openPurchaseLink(link) {
		const safePurchase = safePurchaseUrl(link && link.purchase_url);
		const safeQr = safeHttpsUrl(link && link.purchase_qr_code);
		if (!safePurchase && !safeQr) {
			state.activePaymentLink = null;
			state.purchaseNoticeTone = 'error';
			state.purchaseNotice = '服务端返回的购买链接无效，请稍后重试。';
			return;
		}
		const normalized = {
			...link,
			purchase_url: safePurchase || '',
			purchase_qr_code: safeQr || '',
		};
		state.lastLink = normalized;
		state.activePaymentLink = normalized;
		state.awaitingReturn = true;
		state.pendingPurchase = null;

		const mobile = isMobileBrowser();
		const preferredUrl = mobile
			? (safePurchase || safeQr)
			: (safeQr || (!isAlipayScheme(safePurchase) ? safePurchase : ''));
		if (!preferredUrl) {
			state.purchaseNoticeTone = 'info';
			state.purchaseNotice = '当前链接仅支持唤起支付宝应用。电脑端可重新点击档位获取扫码支付页，或使用手机浏览器打开本页付款。';
			return;
		}
		let opened = null;
		try {
			opened = globalThis.open(preferredUrl, '_blank', 'noopener,noreferrer');
		} catch {
			opened = null;
		}
		if (opened) {
			state.purchaseNoticeTone = 'info';
			state.purchaseNotice = preferredUrl === safeQr
				? '已在新标签页打开扫码支付页，使用支付宝扫码付款后回到本页，余额会自动刷新。'
				: '已在新标签页打开购买页。完成付款后回到本页，余额会自动刷新。';
		} else {
			state.purchaseNoticeTone = 'warning';
			state.purchaseNotice = preferredUrl === safeQr
				? '浏览器拦截了新标签页，请点击“打开扫码支付页”或复制链接完成付款。'
				: isAlipayScheme(preferredUrl)
					? '浏览器未能自动拉起支付宝，请点击“打开支付宝”或复制链接完成付款。'
					: '浏览器拦截了新标签页，请点击“打开购买页”或复制链接完成付款。';
		}
	}

	async function copyActivePaymentLink() {
		const link = state.activePaymentLink;
		const safePurchase = safePurchaseUrl(link && link.purchase_url);
		const safeQr = safeHttpsUrl(link && link.purchase_qr_code);
		const target = isMobileBrowser() ? (safePurchase || safeQr) : (safeQr || safePurchase);
		if (!target) return;
		try {
			await navigator.clipboard.writeText(target);
			state.purchaseNoticeTone = 'ok';
			state.purchaseNotice = '购买链接已复制，可在浏览器或支付宝中打开。';
		} catch {
			state.purchaseNoticeTone = 'warning';
			state.purchaseNotice = '无法自动复制链接，请直接点击上方按钮打开。';
		}
		renderPurchase();
	}

	async function buyOption(option, retryRequestNo = null) {
		if (!state.session || state.purchaseBusy || isCooling()) return;
		const epoch = state.sessionEpoch;
		let requestNo = retryRequestNo;
		if (!requestNo) {
			try {
				requestNo = generateRequestId();
			} catch (err) {
				state.purchaseNoticeTone = 'error';
				state.purchaseNotice = err.message;
				renderPurchase();
				return;
			}
		}
		state.purchaseBusy = true;
		state.purchaseBusyLabel = '正在获取购买链接…';
		state.purchaseNotice = null;
		state.activePaymentLink = null;
		renderPurchase();

		try {
			const link = await authFetch('/v1/me/model-quota-purchases', {
				method: 'POST',
				body: {
					sku_id: option.sku_id,
					client_request_no: requestNo,
				},
			}, 'purchase');
			if (epoch !== state.sessionEpoch) return;
			openPurchaseLink(link);
		} catch (err) {
			if (err && err.stale) return;
			state.purchaseNoticeTone = 'error';
			state.purchaseNotice = err.message || '暂时无法获取购买链接，请稍后重试。';
			if (err && err.status === 429) {
				state.pendingPurchase = null;
				startCooldown(err.retryAfter || 30);
			} else if (err && (err.status === 409 || err.status === 403 || err.status === 400)) {
				state.pendingPurchase = null;
			} else {
				// 网络抖动或 503 重试沿用同一个 client_request_no，避免重复创单。
				state.pendingPurchase = { option, requestNo };
			}
		} finally {
			if (epoch === state.sessionEpoch) {
				state.purchaseBusy = false;
				state.purchaseBusyLabel = '';
				renderPurchase();
				if (state.queuedRefresh) {
					state.queuedRefresh = false;
					void refreshBalance(true);
				}
			}
		}
	}

	async function continueLatestPurchase() {
		if (!state.session || state.purchaseBusy || isCooling()) return;
		let latest = activeLatestLink();
		if (!latest) {
			const epoch = state.sessionEpoch;
			if (state.overview && state.overview.latest_purchase && state.overview.latest_purchase.out_request_no === state.paidRequestNo) {
				state.purchaseNoticeTone = 'info';
				state.purchaseNotice = '上次购买已经到账，不再重复打开同一张购买页。';
				renderPurchase();
				return;
			}
			state.purchaseBusy = true;
			state.purchaseBusyLabel = '正在核对购买链接…';
			renderPurchase();
			await refreshOverviewOnly();
			if (epoch !== state.sessionEpoch) return;
			state.purchaseBusy = false;
			state.purchaseBusyLabel = '';
			latest = activeLatestLink();
			if (!latest) {
				state.purchaseNoticeTone = 'info';
				state.purchaseNotice = '上次的购买链接已经过期，请重新选择档位购买。';
				renderPurchase();
				return;
			}
		}
		openPurchaseLink(latest);
		renderPurchase();
	}

	function setCodeCooldown(purpose, btn, seconds) {
		const prev = state.codeTimers.get(purpose);
		if (prev) clearInterval(prev.interval);
		let remain = seconds;
		const update = () => {
			if (remain <= 0) {
				clearInterval(entry.interval);
				state.codeTimers.delete(purpose);
				btn.disabled = false;
				btn.textContent = '获取验证码';
			} else {
				btn.disabled = true;
				btn.textContent = `${remain} 秒后重发`;
				remain -= 1;
			}
		};
		const entry = { interval: null };
		update();
		entry.interval = setInterval(update, 1000);
		state.codeTimers.set(purpose, entry);
	}

	async function sendCode(purpose, emailInput, btn) {
		const identifier = emailInput.value.trim();
		if (!isEmailInput(identifier)) {
			setAuthNotice('请输入有效的邮箱地址。');
			emailInput.focus();
			return;
		}
		const endpoint = {
			register: '/v1/auth/register/verification',
			login: '/v1/auth/login/verification',
			reset: '/v1/auth/password/forgot',
		}[purpose];
		btn.disabled = true;
		setAuthNotice('');
		try {
			await publicRequest(endpoint, { identifier }, 'send_code');
			setCodeCooldown(purpose, btn, CODE_COOLDOWN_SECONDS);
			const hint = purpose === 'register'
				? '如果该邮箱尚未注册，验证码已发出，请查收（含垃圾邮件箱）。'
				: purpose === 'login'
					? '如果该邮箱已注册且已验证，验证码已发出，请查收。'
					: '如果该邮箱已注册，重设密码验证码已发出，请查收。';
			setAuthNotice(hint, 'is-ok');
		} catch (err) {
			btn.disabled = false;
			setAuthNotice(err.message || '发送验证码失败，请稍后重试。');
		}
	}

	function setAuthBusy(busy) {
		state.authBusy = busy;
		els.submitLoginPassword.disabled = busy;
		els.submitLoginCode.disabled = busy;
		els.submitRegister.disabled = busy;
		els.submitReset.disabled = busy;
	}

	async function signInSuccess(tokens) {
		state.sessionEpoch += 1;
		setSession(tokens);
		setAuthNotice('');
		els.loginPassword.value = '';
		els.regPassword.value = '';
		els.resetPassword.value = '';
		els.regCode.value = '';
		els.codeLoginCode.value = '';
		els.resetCode.value = '';
		renderView();
		await loadAccountData();
	}

	// 事件绑定
	els.tabLogin.addEventListener('click', () => {
		state.resetMode = false;
		state.authTab = 'login';
		setAuthNotice('');
		renderAuthMode();
	});
	els.tabRegister.addEventListener('click', () => {
		state.resetMode = false;
		state.authTab = 'register';
		setAuthNotice('');
		renderAuthMode();
	});
	els.modePassword.addEventListener('click', () => {
		state.loginMode = 'password';
		setAuthNotice('');
		renderAuthMode();
	});
	els.modeCode.addEventListener('click', () => {
		state.loginMode = 'code';
		if (!els.codeLoginEmail.value && els.loginEmail.value) {
			els.codeLoginEmail.value = els.loginEmail.value.trim();
		}
		setAuthNotice('');
		renderAuthMode();
	});
	els.openResetBtn.addEventListener('click', () => {
		state.resetMode = true;
		if (!els.resetEmail.value && els.loginEmail.value) {
			els.resetEmail.value = els.loginEmail.value.trim();
		}
		setAuthNotice('');
		renderAuthMode();
	});
	els.backLoginBtn.addEventListener('click', () => {
		state.resetMode = false;
		state.authTab = 'login';
		setAuthNotice('');
		renderAuthMode();
	});

	for (const btn of document.querySelectorAll('.toggle-pw')) {
		btn.addEventListener('click', () => {
			const target = $(btn.getAttribute('data-toggle-target'));
			if (!target) return;
			const show = target.type === 'password';
			target.type = show ? 'text' : 'password';
			btn.textContent = show ? '隐藏' : '显示';
			btn.setAttribute('aria-label', show ? '隐藏密码' : '显示密码');
		});
	}

	els.sendLoginCode.addEventListener('click', () => void sendCode('login', els.codeLoginEmail, els.sendLoginCode));
	els.sendRegCode.addEventListener('click', () => void sendCode('register', els.regEmail, els.sendRegCode));
	els.sendResetCode.addEventListener('click', () => void sendCode('reset', els.resetEmail, els.sendResetCode));

	els.formLoginPassword.addEventListener('submit', async (e) => {
		e.preventDefault();
		if (state.authBusy) return;
		const identifier = els.loginEmail.value.trim();
		const password = els.loginPassword.value;
		if (!isEmailInput(identifier)) {
			setAuthNotice('请输入有效的邮箱地址。');
			els.loginEmail.focus();
			return;
		}
		if (codePointLength(password) < 8 || codePointLength(password) > 128) {
			setAuthNotice('密码长度应为 8 到 128 位字符。');
			els.loginPassword.focus();
			return;
		}
		setAuthBusy(true);
		setAuthNotice('');
		try {
			const tokens = await publicRequest('/v1/auth/login', {
				identifier,
				password,
				device_name: DEVICE_NAME,
			}, 'login');
			await signInSuccess(tokens);
		} catch (err) {
			setAuthNotice(err.message || '登录失败，请稍后重试。');
		} finally {
			setAuthBusy(false);
		}
	});

	els.formLoginCode.addEventListener('submit', async (e) => {
		e.preventDefault();
		if (state.authBusy) return;
		const identifier = els.codeLoginEmail.value.trim();
		const code = els.codeLoginCode.value.trim();
		if (!isEmailInput(identifier)) {
			setAuthNotice('请输入有效的邮箱地址。');
			els.codeLoginEmail.focus();
			return;
		}
		if (!/^[0-9]{6}$/.test(code)) {
			setAuthNotice('请输入 6 位数字验证码。');
			els.codeLoginCode.focus();
			return;
		}
		setAuthBusy(true);
		setAuthNotice('');
		try {
			const tokens = await publicRequest('/v1/auth/login/code', {
				identifier,
				code,
				device_name: DEVICE_NAME,
			}, 'login_code');
			await signInSuccess(tokens);
		} catch (err) {
			setAuthNotice(err.message || '登录失败，请稍后重试。');
		} finally {
			setAuthBusy(false);
		}
	});

	els.formRegister.addEventListener('submit', async (e) => {
		e.preventDefault();
		if (state.authBusy) return;
		const identifier = els.regEmail.value.trim();
		const code = els.regCode.value.trim();
		const password = els.regPassword.value;
		if (!isEmailInput(identifier)) {
			setAuthNotice('请输入有效的邮箱地址。');
			els.regEmail.focus();
			return;
		}
		if (!/^[0-9]{6}$/.test(code)) {
			setAuthNotice('请输入 6 位数字验证码。');
			els.regCode.focus();
			return;
		}
		if (codePointLength(password) < 8 || codePointLength(password) > 128) {
			setAuthNotice('密码长度应为 8 到 128 位字符。');
			els.regPassword.focus();
			return;
		}
		setAuthBusy(true);
		setAuthNotice('');
		try {
			const tokens = await publicRequest('/v1/auth/register', {
				identifier,
				code,
				password,
				device_name: DEVICE_NAME,
			}, 'register');
			await signInSuccess(tokens);
		} catch (err) {
			setAuthNotice(err.message || '注册失败，请稍后重试。');
		} finally {
			setAuthBusy(false);
		}
	});

	els.formReset.addEventListener('submit', async (e) => {
		e.preventDefault();
		if (state.authBusy) return;
		const identifier = els.resetEmail.value.trim();
		const code = els.resetCode.value.trim();
		const newPassword = els.resetPassword.value;
		if (!isEmailInput(identifier)) {
			setAuthNotice('请输入有效的邮箱地址。');
			els.resetEmail.focus();
			return;
		}
		if (!/^[0-9]{6}$/.test(code)) {
			setAuthNotice('请输入 6 位数字验证码。');
			els.resetCode.focus();
			return;
		}
		if (codePointLength(newPassword) < 8 || codePointLength(newPassword) > 128) {
			setAuthNotice('新密码长度应为 8 到 128 位字符。');
			els.resetPassword.focus();
			return;
		}
		setAuthBusy(true);
		setAuthNotice('');
		try {
			await publicRequest('/v1/auth/password/reset', {
				identifier,
				code,
				new_password: newPassword,
			}, 'reset');
			els.loginEmail.value = identifier;
			els.resetPassword.value = '';
			els.resetCode.value = '';
			state.resetMode = false;
			state.authTab = 'login';
			state.loginMode = 'password';
			renderAuthMode();
			setAuthNotice('密码已重设，请使用新密码登录。', 'is-ok');
		} catch (err) {
			setAuthNotice(err.message || '重设密码失败，请稍后重试。');
		} finally {
			setAuthBusy(false);
		}
	});

	function logout(openReset = false) {
		const session = state.session;
		const ident = primaryIdentity();
		clearSession();
		els.loginEmail.value = '';
		els.loginPassword.value = '';
		els.codeLoginEmail.value = '';
		els.codeLoginCode.value = '';
		els.regEmail.value = '';
		els.regCode.value = '';
		els.regPassword.value = '';
		els.resetEmail.value = '';
		els.resetCode.value = '';
		els.resetPassword.value = '';
		els.keyNameInput.value = '';
		els.keyPasswordInput.value = '';
		resetPasswordVisibility(els.keyPasswordInput);
		if (openReset) {
			state.resetMode = true;
			if (ident && ident.identifier) els.resetEmail.value = ident.identifier;
			renderAuthMode();
		}
		if (session && session.access_token) {
			fetch('/v1/auth/logout', {
				method: 'POST',
				keepalive: true,
				headers: { Authorization: `Bearer ${session.access_token}` },
			}).catch(() => {});
		}
	}

	els.logoutBtn.addEventListener('click', () => logout(false));
	els.unverifiedResetBtn.addEventListener('click', () => logout(true));
	els.refreshAllBtn.addEventListener('click', () => void loadAccountData());
	els.quotaRetryBtn.addEventListener('click', () => void refreshQuotaOnly());
	els.purchaseRetryLoadBtn.addEventListener('click', () => void refreshOverviewOnly());
	els.refreshBalanceBtn.addEventListener('click', () => void refreshBalance(false));
	els.continueLatestBtn.addEventListener('click', () => void continueLatestPurchase());

	els.openKeyCreateBtn.addEventListener('click', () => {
		state.keyCreateOpen = !state.keyCreateOpen;
		state.keyCreateNotice = null;
		state.confirmRevokeAll = false;
		state.confirmRevokeId = null;
		renderApiKeys();
		if (state.keyCreateOpen) els.keyNameInput.focus();
	});
	els.cancelKeyCreate.addEventListener('click', () => {
		state.keyCreateOpen = false;
		state.keyCreateNotice = null;
		els.keyNameInput.value = '';
		els.keyPasswordInput.value = '';
		resetPasswordVisibility(els.keyPasswordInput);
		renderApiKeys();
	});
	els.formKeyCreate.addEventListener('submit', async (e) => {
		e.preventDefault();
		if (state.keyCreateBusy || state.keysBusy) return;
		const name = els.keyNameInput.value.trim();
		const password = els.keyPasswordInput.value;
		if (!name) {
			state.keyCreateNoticeTone = 'is-error';
			state.keyCreateNotice = '请先填写密钥名称（1 到 64 个字符）。';
			renderApiKeys();
			els.keyNameInput.focus();
			return;
		}
		if (codePointLength(name) > 64) {
			state.keyCreateNoticeTone = 'is-error';
			state.keyCreateNotice = '密钥名称最多 64 个字符。';
			renderApiKeys();
			els.keyNameInput.focus();
			return;
		}
		if (!password) {
			state.keyCreateNoticeTone = 'is-error';
			state.keyCreateNotice = '请输入当前账号密码以确认申请。';
			renderApiKeys();
			els.keyPasswordInput.focus();
			return;
		}
		if (codePointLength(password) > 128) {
			state.keyCreateNoticeTone = 'is-error';
			state.keyCreateNotice = '密码长度不能超过 128 个字符。';
			renderApiKeys();
			els.keyPasswordInput.focus();
			return;
		}
		await createApiKey(name, password);
	});
	els.copyCreatedKeyBtn.addEventListener('click', () => void copyCreatedKey());
	els.dismissCreatedKeyBtn.addEventListener('click', () => {
		state.createdKey = null;
		state.createdKeyNotice = null;
		renderApiKeys();
	});
	els.refreshKeysBtn.addEventListener('click', () => void refreshApiKeys(true));
	els.keysRetryBtn.addEventListener('click', () => void refreshApiKeys(true));
	els.revokeAllKeysBtn.addEventListener('click', () => {
		state.confirmRevokeAll = true;
		state.confirmRevokeId = null;
		state.keysNotice = null;
		renderApiKeys();
	});
	els.confirmRevokeAllBtn.addEventListener('click', () => void revokeAllApiKeys());
	els.cancelRevokeAllBtn.addEventListener('click', () => {
		state.confirmRevokeAll = false;
		renderApiKeys();
	});

	document.addEventListener('visibilitychange', () => {
		if (document.visibilityState === 'hidden') {
			state.pageWasHidden = true;
			return;
		}
		if (document.visibilityState !== 'visible') return;
		const returned = state.pageWasHidden;
		state.pageWasHidden = false;
		if (returned && state.awaitingReturn && state.session) {
			state.awaitingReturn = false;
			void refreshAfterReturn();
		}
	});

	renderView();
	if (state.session) {
		void loadAccountData();
	}
}

if (typeof document !== 'undefined' && document.getElementById('auth-view')) {
	initWebApp();
}
