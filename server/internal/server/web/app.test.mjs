import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';

import {
	buildOpenEndpoints,
	buildTokenConversionTable,
	formatBalanceAmount,
	formatDateTime,
	formatGroupDigits,
	formatPointAmount,
	formatQuotaDays,
	initWebApp,
	parseRetryAfterSeconds,
	resolveApiOrigin,
	safeHttpsUrl,
	safePurchaseUrl,
} from './app.js';

class FakeElement extends EventTarget {
	constructor(id = '', tag = 'div') {
		super();
		this.id = id;
		this.tagName = tag.toUpperCase();
		this.hidden = false;
		this.disabled = false;
		this.value = '';
		this.textContent = '';
		this.className = '';
		this.type = '';
		this.tabIndex = 0;
		this.children = [];
		this.attrs = new Map();
		this.classList = {
			classes: new Set(),
			toggle: (name, force) => {
				if (force === undefined) {
					if (this.classList.classes.has(name)) {
						this.classList.classes.delete(name);
						return false;
					}
					this.classList.classes.add(name);
					return true;
				}
				if (force) this.classList.classes.add(name);
				else this.classList.classes.delete(name);
				return Boolean(force);
			},
			contains: (name) => this.classList.classes.has(name),
		};
	}
	setAttribute(name, value) {
		this.attrs.set(name, String(value));
	}
	getAttribute(name) {
		return this.attrs.has(name) ? this.attrs.get(name) : null;
	}
	append(...nodes) {
		this.children.push(...nodes);
	}
	replaceChildren(...nodes) {
		this.children = [...nodes];
	}
	focus() {}
}

function createSessionStorage() {
	const store = new Map();
	return {
		getItem: (k) => (store.has(k) ? store.get(k) : null),
		setItem: (k, v) => { store.set(k, String(v)); },
		removeItem: (k) => { store.delete(k); },
		clear: () => { store.clear(); },
	};
}

function setupDOM() {
	const elements = new Map();
	const getEl = (id) => {
		if (!elements.has(id)) elements.set(id, new FakeElement(id));
		return elements.get(id);
	};
	const ids = [
		'logout-btn', 'auth-view', 'auth-heading', 'auth-subtitle', 'auth-tabs',
		'tab-login', 'tab-register', 'auth-notice', 'panel-login', 'panel-register', 'panel-reset',
		'mode-password', 'mode-code', 'form-login-password', 'form-login-code', 'form-register', 'form-reset',
		'login-email', 'login-password', 'code-login-email', 'code-login-code',
		'reg-email', 'reg-code', 'reg-password', 'reset-email', 'reset-code', 'reset-password',
		'send-login-code', 'send-reg-code', 'send-reset-code',
		'submit-login-password', 'submit-login-code', 'submit-register', 'submit-reset',
		'open-reset-btn', 'back-login-btn',
		'quota-view', 'account-avatar', 'account-email', 'account-meta', 'refresh-all-btn',
		'unverified-banner', 'unverified-reset-btn', 'global-notice',
		'quota-day', 'quota-error', 'quota-error-text', 'quota-retry-btn',
		'free-remaining-val', 'free-total-text', 'free-progress',
		'paid-balance-val', 'paid-balance-sub',
		'used-breakdown', 'reserved-row', 'reserved-val',
		'paid-used-row', 'paid-used-val', 'charged-row', 'charged-val',
		'refresh-balance-btn', 'purchase-loading', 'purchase-error', 'purchase-error-text',
		'purchase-retry-load-btn', 'purchase-empty', 'purchase-options',
		'latest-purchase-wrap', 'continue-latest-btn',
		'purchase-notice', 'purchase-notice-text', 'purchase-notice-actions', 'purchase-busy-text',
		'endpoints-notice', 'endpoints-list',
		'api-keys-summary', 'open-key-create-btn', 'refresh-keys-btn', 'revoke-all-keys-btn',
		'keys-unverified-hint', 'key-create-panel', 'form-key-create', 'key-name-input',
		'key-password-input', 'key-create-notice', 'submit-key-create', 'cancel-key-create',
		'key-created-panel', 'key-created-title', 'key-created-value',
		'copy-created-key-btn', 'dismiss-created-key-btn', 'key-created-notice',
		'revoke-all-confirm', 'revoke-all-confirm-text', 'confirm-revoke-all-btn', 'cancel-revoke-all-btn',
		'keys-loading', 'keys-error', 'keys-error-text', 'keys-retry-btn',
		'keys-notice', 'keys-empty', 'keys-list',
		'pricing-version', 'pricing-status', 'pricing-table-wrap', 'pricing-body',
		'token-table-section', 'token-head', 'token-body',
	];
	for (const id of ids) getEl(id);

	const doc = Object.assign(new EventTarget(), {
		visibilityState: 'visible',
		getElementById: (id) => elements.get(id) || null,
		querySelectorAll: () => [],
		createElement: (tag) => new FakeElement('', tag),
	});
	const storage = createSessionStorage();
	globalThis.document = doc;
	globalThis.sessionStorage = storage;
	return { els: Object.fromEntries(ids.map((id) => [id, getEl(id)])), storage, doc };
}

function jsonResponse(body, status = 200, headers = {}) {
	return new Response(JSON.stringify(body), {
		status,
		headers: { 'Content-Type': 'application/json', ...headers },
	});
}

function findButton(root, text) {
	if (!root) return null;
	if (root.tagName === 'BUTTON' && root.textContent === text) return root;
	for (const child of root.children || []) {
		const hit = findButton(child, text);
		if (hit) return hit;
	}
	return null;
}

function collectText(node) {
	if (!node) return '';
	let out = node.textContent || '';
	for (const child of node.children || []) out += ' ' + collectText(child);
	return out;
}

test('格式化与安全链接工具', () => {
	assert.equal(formatGroupDigits(1234567), '1,234,567');
	assert.equal(formatPointAmount(40), '40');
	assert.equal(formatPointAmount(0.0000005), '<0.000001');
	assert.equal(formatPointAmount(1.25), '1.25');
	assert.equal(formatBalanceAmount(40), '40.00');
	assert.equal(formatBalanceAmount(1234.5), '1,234.50');
	assert.equal(formatQuotaDays(25), '25');
	assert.equal(formatQuotaDays(2.5), '2.5');
	assert.equal(safeHttpsUrl('https://pay.example.com/checkout?id=1'), 'https://pay.example.com/checkout?id=1');
	assert.equal(safeHttpsUrl('http://pay.example.com/'), null);
	assert.equal(safeHttpsUrl('javascript:alert(1)'), null);
	assert.equal(safeHttpsUrl('alipays://platformapi/startapp?appId=1'), null);
	assert.equal(safePurchaseUrl('https://pay.example.com/checkout?id=1'), 'https://pay.example.com/checkout?id=1');
	assert.equal(safePurchaseUrl('alipays://platformapi/startapp?appId=1'), 'alipays://platformapi/startapp?appId=1');
	assert.equal(safePurchaseUrl('alipays:not-a-deep-link'), null);
	assert.equal(safePurchaseUrl('http://pay.example.com/'), null);
	assert.equal(safePurchaseUrl('javascript:alert(1)'), null);
	assert.equal(parseRetryAfterSeconds('12'), 12);
	assert.equal(parseRetryAfterSeconds(''), null);
	assert.equal(resolveApiOrigin({ origin: 'https://zhixin.example.com/' }), 'https://zhixin.example.com');
	assert.equal(resolveApiOrigin({ origin: 'null' }), '');
	assert.equal(resolveApiOrigin(undefined), '');
	const endpoints = buildOpenEndpoints('https://zhixin.example.com');
	assert.equal(endpoints.length, 5);
	assert.equal(endpoints[0].url, 'https://zhixin.example.com/v1/open');
	assert.equal(endpoints[1].url, 'https://zhixin.example.com/v1/open/responses');
	assert.equal(endpoints[2].url, 'https://zhixin.example.com/v1/open/embeddings');
	assert.equal(endpoints[3].url, 'https://zhixin.example.com/v1/open/models');
	assert.equal(endpoints[4].url, 'https://zhixin.example.com/v1/open/models/{id}');
	const relEndpoints = buildOpenEndpoints('');
	assert.equal(relEndpoints[1].url, '/v1/open/responses');
	assert.equal(formatDateTime('invalid'), '');
	assert.match(formatDateTime('2026-12-29T12:34:00Z'), /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/);
	const v1Table = buildTokenConversionTable({
		input_points: 100,
		cached_input_points: 2,
		output_points: 400,
		peak_multiplier: 2,
	});
	assert.equal(v1Table.hasPeak, true);
	assert.equal(v1Table.headers.length, 6);
	assert.deepEqual(v1Table.rows[0], {
		label: '未命中缓存输入',
		ratio: '1',
		fraction: '',
		offTokens: '10,000 Token',
		offCost: '100 分（0.50 元）',
		peakTokens: '5,000 Token',
		peakCost: '200 分（1.00 元）',
	});
	assert.deepEqual(v1Table.rows[1], {
		label: '缓存命中输入',
		ratio: '0.02',
		fraction: '（1/50）',
		offTokens: '500,000 Token',
		offCost: '2 分（0.01 元）',
		peakTokens: '250,000 Token',
		peakCost: '4 分（0.02 元）',
	});
	assert.deepEqual(v1Table.rows[2], {
		label: '输出',
		ratio: '4',
		fraction: '',
		offTokens: '2,500 Token',
		offCost: '400 分（2.00 元）',
		peakTokens: '1,250 Token',
		peakCost: '800 分（4.00 元）',
	});
	const flatTable = buildTokenConversionTable({
		input_points: 100,
		cached_input_points: 10,
		output_points: 400,
		peak_multiplier: 1,
	});
	assert.equal(flatTable.hasPeak, false);
	assert.equal(flatTable.headers.length, 4);
});

test('注册登录后渲染额度与档位，并阻止不安全域名', async () => {
	const { els, storage } = setupDOM();
	const calls = [];
	globalThis.fetch = async (url, init = {}) => {
		calls.push({ url, method: init.method || 'GET', body: init.body ? JSON.parse(init.body) : null });
		if (url === '/v1/auth/register/verification') {
			const payload = JSON.parse(init.body);
			if (payload.identifier.endsWith('@outside.example')) {
				return jsonResponse({ code: 'email_domain_not_allowed', extra: { allowed_domains: ['bupt.cn'] } }, 400);
			}
			return new Response(null, { status: 204 });
		}
		if (url === '/v1/auth/register') {
			return jsonResponse({
				access_token: 'acc-1',
				refresh_token: 'ref-1',
				access_expires_at: new Date(Date.now() + 3600_000).toISOString(),
				user_id: 'u-1',
			}, 201);
		}
		if (url === '/v1/me') {
			return jsonResponse({
				user_id: 'u-1',
				created_at: '2026-12-01T00:00:00Z',
				identities: [{ id: 'i-1', kind: 'email', identifier: 'stu@bupt.cn', verified: true }],
			});
		}
		if (url === '/v1/llm/quota') {
			return jsonResponse({
				day: '2026-12-29',
				free_points: 40,
				free_remaining: 32.5,
				used_points: 8,
				chat_used_points: 7.5,
				embedding_used_points: 0,
				pdf_used_points: 0,
				reserved_points: 0.5,
				paid_used_points: 0,
				charged_points: 0,
				remaining_points: 1000,
			});
		}
		if (url === '/v1/llm/usage') {
			return jsonResponse({
				prices: {
					version: 'v1',
					input_points: 100,
					cached_input_points: 2,
					output_points: 400,
					peak_multiplier: 2,
					embedding_points: 25,
					pdf_page_points: 5,
					image_tokens: 2048,
				},
			});
		}
		if (url === '/v1/me/api-keys' && (init.method || 'GET') === 'GET') {
			return jsonResponse({ keys: [] });
		}
		if (url === '/v1/me/model-quota-purchases') {
			return jsonResponse({
				balance_points: 1000,
				product: {
					capability_status: 'ENABLED',
					billing_mode: 'QUANTITY',
					quota_unit: 'POINT',
					options: [{ sku_id: 'sku_1', display_name: '<img src=x onerror=alert(1)>萤火', price: '5', quota_amount: 1000 }],
				},
			});
		}
		throw new Error(`unexpected fetch: ${url}`);
	};

	initWebApp();
	els['reg-email'].value = 'alice@outside.example';
	els['send-reg-code'].dispatchEvent(new Event('click'));
	await setImmediate();
	assert.match(els['auth-notice'].textContent, /@bupt\.cn/);

	els['reg-email'].value = 'stu@bupt.cn';
	els['reg-code'].value = '123456';
	els['reg-password'].value = 'StrongPass123';
	els['form-register'].dispatchEvent(new Event('submit'));
	await setImmediate();
	await setImmediate();

	assert.equal(els['auth-view'].hidden, true);
	assert.equal(els['quota-view'].hidden, false);
	assert.ok(storage.getItem('zhixin_web_session_v1').includes('acc-1'));
	assert.equal(els['account-email'].textContent, 'stu@bupt.cn');
	assert.equal(els['free-remaining-val'].textContent, '32.50 分');
	assert.equal(els['paid-balance-val'].textContent, '1,000.00 分');
	assert.equal(els['used-breakdown'].textContent, '对话 7.5 分');
	assert.equal(els['reserved-row'].hidden, false);
	assert.equal(els['charged-val'].textContent, '今日未扣积分');
	// 文本以 textContent 安全呈现，包含原始标签字符而不会被解释为 HTML。
	assert.match(collectText(els['purchase-options']), /<img src=x onerror=alert\(1\)>萤火/);
	assert.match(collectText(els['purchase-options']), /¥5/);
	assert.match(collectText(els['purchase-options']), /25 天/);
	assert.equal(els['pricing-version'].textContent, '当前生效版本：v1');
	assert.equal(els['pricing-table-wrap'].hidden, false);
	const pricingText = collectText(els['pricing-body']);
	assert.match(pricingText, /未命中 100 · 命中 2 · 输出 400/);
	assert.match(pricingText, /高峰 2 倍/);
	assert.match(pricingText, /25 分 \/ 百万输入 Token/);
	assert.match(pricingText, /5 分 \/ 页/);
	assert.match(pricingText, /2,048/);
	assert.equal(els['token-table-section'].hidden, false);
	const tokenText = collectText(els['token-body']);
	assert.match(tokenText, /10,000 Token/);
	assert.match(tokenText, /500,000 Token/);
	assert.match(tokenText, /2,500 Token/);
	assert.match(tokenText, /1\/50/);
	assert.match(tokenText, /800 分（4\.00 元）/);
});

test('购买失败重试复用 client_request_no，拦截弹窗后提供安全链接与复制入口', async () => {
	const { els, storage } = setupDOM();
	storage.setItem('zhixin_web_session_v1', JSON.stringify({
		access_token: 'acc-1',
		refresh_token: 'ref-1',
		access_expires_at: new Date(Date.now() + 3600_000).toISOString(),
		user_id: 'u-1',
	}));
	const purchaseRequests = [];
	globalThis.open = () => null;
	globalThis.fetch = async (url, init = {}) => {
		if (url === '/v1/me') {
			return jsonResponse({
				user_id: 'u-1',
				created_at: '2026-12-01T00:00:00Z',
				identities: [{ id: 'i-1', kind: 'email', identifier: 'stu@bupt.cn', verified: true }],
			});
		}
		if (url === '/v1/llm/quota') {
			return jsonResponse({
				day: '2026-12-29',
				free_points: 40,
				free_remaining: 40,
				used_points: 0,
				chat_used_points: 0,
				embedding_used_points: 0,
				pdf_used_points: 0,
			});
		}
		if (url === '/v1/llm/usage') {
			return jsonResponse({ code: 'unavailable' }, 503);
		}
		if (url === '/v1/me/api-keys' && (init.method || 'GET') === 'GET') {
			return jsonResponse({ keys: [] });
		}
		if (url === '/v1/me/model-quota-purchases' && (init.method || 'GET') === 'GET') {
			return jsonResponse({
				balance_points: 100,
				product: {
					capability_status: 'ENABLED',
					billing_mode: 'QUANTITY',
					quota_unit: 'POINT',
					options: [{ sku_id: 'sku_1', display_name: '萤火', price: '5', quota_amount: 1000 }],
				},
			});
		}
		if (url === '/v1/me/model-quota-purchases' && init.method === 'POST') {
			const payload = JSON.parse(init.body);
			purchaseRequests.push(payload.client_request_no);
			if (purchaseRequests.length === 1) {
				return jsonResponse({ code: 'unavailable' }, 503);
			}
			return jsonResponse({
				out_request_no: 'np_1',
				sku_id: 'sku_1',
				purchase_url: 'https://pay.example.com/order/np_1',
				expires_at: new Date(Date.now() + 600_000).toISOString(),
			});
		}
		if (url === '/v1/me/model-quota-purchases/quota') {
			return jsonResponse({ remaining: 1100, total: 1100, used: 0 });
		}
		throw new Error(`unexpected fetch: ${url}`);
	};

	initWebApp();
	await setImmediate();
	await setImmediate();

	const buyBtn = findButton(els['purchase-options'], '购买');
	assert.ok(buyBtn);
	buyBtn.dispatchEvent(new Event('click'));
	await setImmediate();
	await setImmediate();
	assert.equal(purchaseRequests.length, 1);

	const retryBtn = findButton(els['purchase-notice-actions'], '重试');
	assert.ok(retryBtn);
	retryBtn.dispatchEvent(new Event('click'));
	await setImmediate();
	await setImmediate();
	assert.equal(purchaseRequests.length, 2);
	assert.equal(purchaseRequests[0], purchaseRequests[1]);
	assert.match(els['purchase-notice-text'].textContent, /拦截了新标签页/);
	const openAnchor = els['purchase-notice-actions'].children.find((c) => c.tagName === 'A');
	assert.equal(openAnchor.href, 'https://pay.example.com/order/np_1');
	assert.equal(openAnchor.rel, 'noopener noreferrer');
	assert.equal(els['latest-purchase-wrap'].hidden, false);

	els['refresh-balance-btn'].dispatchEvent(new Event('click'));
	await setImmediate();
	await setImmediate();
	assert.equal(els['paid-balance-val'].textContent, '1,100.00 分');
	assert.equal(els['latest-purchase-wrap'].hidden, true);
	assert.equal(els['pricing-table-wrap'].hidden, true);
	assert.equal(els['pricing-status'].hidden, false);
});

test('支持 alipays 深链与桌面扫码支付页链接', async () => {
	const { els, storage } = setupDOM();
	storage.setItem('zhixin_web_session_v1', JSON.stringify({
		access_token: 'acc-1',
		refresh_token: 'ref-1',
		access_expires_at: new Date(Date.now() + 3600_000).toISOString(),
		user_id: 'u-1',
	}));
	const openedUrls = [];
	globalThis.open = (url) => {
		openedUrls.push(url);
		return {};
	};
	globalThis.fetch = async (url, init = {}) => {
		if (url === '/v1/me') {
			return jsonResponse({
				user_id: 'u-1',
				created_at: '2026-12-01T00:00:00Z',
				identities: [{ id: 'i-1', kind: 'email', identifier: 'stu@bupt.cn', verified: true }],
			});
		}
		if (url === '/v1/llm/quota') {
			return jsonResponse({
				day: '2026-12-29', free_points: 40, free_remaining: 40, used_points: 0,
				chat_used_points: 0, embedding_used_points: 0, pdf_used_points: 0,
			});
		}
		if (url === '/v1/llm/usage') {
			return jsonResponse({
				prices: {
					version: 'v2',
					input_points: 100,
					cached_input_points: 2,
					output_points: 400,
					peak_multiplier: 1,
					embedding_points: 25,
					pdf_page_points: 5,
					image_tokens: 2048,
				},
			});
		}
		if (url === '/v1/me/api-keys' && (init.method || 'GET') === 'GET') {
			return jsonResponse({ keys: [] });
		}
		if (url === '/v1/me/model-quota-purchases' && (init.method || 'GET') === 'GET') {
			return jsonResponse({
				balance_points: 100,
				latest_purchase: {
					out_request_no: 'np_old',
					sku_id: 'sku_1',
					purchase_url: 'alipays://platformapi/startapp?appId=old',
					expires_at: new Date(Date.now() + 600_000).toISOString(),
				},
				product: {
					capability_status: 'ENABLED',
					billing_mode: 'QUANTITY',
					quota_unit: 'POINT',
					options: [{ sku_id: 'sku_1', display_name: '萤火', price: '5', quota_amount: 1000 }],
				},
			});
		}
		if (url === '/v1/me/model-quota-purchases' && init.method === 'POST') {
			return jsonResponse({
				out_request_no: 'np_qr',
				sku_id: 'sku_1',
				purchase_url: 'alipays://platformapi/startapp?appId=new',
				purchase_qr_code: 'https://mobilecodec.alipay.com/show.htm?code=abc',
				expires_at: new Date(Date.now() + 600_000).toISOString(),
			});
		}
		throw new Error(`unexpected fetch: ${url}`);
	};

	initWebApp();
	await setImmediate();
	await setImmediate();

	assert.equal(els['latest-purchase-wrap'].hidden, false);
	els['continue-latest-btn'].dispatchEvent(new Event('click'));
	await setImmediate();
	assert.equal(openedUrls.length, 0);
	assert.match(els['purchase-notice-text'].textContent, /仅支持唤起支付宝/);
	const oldAlipayLink = els['purchase-notice-actions'].children.find((c) => c.tagName === 'A');
	assert.equal(oldAlipayLink.href, 'alipays://platformapi/startapp?appId=old');
	assert.equal(oldAlipayLink.textContent, '打开支付宝');

	const buyBtn = findButton(els['purchase-options'], '购买');
	buyBtn.dispatchEvent(new Event('click'));
	await setImmediate();
	await setImmediate();
	assert.deepEqual(openedUrls, ['https://mobilecodec.alipay.com/show.htm?code=abc']);
	const anchors = els['purchase-notice-actions'].children.filter((c) => c.tagName === 'A');
	assert.equal(anchors.length, 2);
	assert.equal(anchors[0].textContent, '打开扫码支付页');
	assert.equal(anchors[0].href, 'https://mobilecodec.alipay.com/show.htm?code=abc');
	assert.equal(anchors[1].textContent, '打开支付宝');
	assert.equal(anchors[1].href, 'alipays://platformapi/startapp?appId=new');
});

test('并发刷新令牌复用同一请求，退出登录清理本地状态', async () => {
	const { els, storage } = setupDOM();
	storage.setItem('zhixin_web_session_v1', JSON.stringify({
		access_token: 'expired-acc',
		refresh_token: 'ref-1',
		access_expires_at: new Date(Date.now() - 10_000).toISOString(),
		user_id: 'u-1',
	}));
	let refreshCalls = 0;
	let logoutAuth = '';
	globalThis.fetch = async (url, init = {}) => {
		if (url === '/v1/auth/refresh') {
			refreshCalls += 1;
			const body = JSON.parse(init.body);
			assert.ok(body.request_id);
			return jsonResponse({
				access_token: 'fresh-acc',
				refresh_token: 'ref-2',
				access_expires_at: new Date(Date.now() + 3600_000).toISOString(),
				user_id: 'u-1',
			});
		}
		if (url === '/v1/auth/logout') {
			logoutAuth = init.headers.Authorization;
			return new Response(null, { status: 204 });
		}
		assert.equal(init.headers.Authorization, 'Bearer fresh-acc');
		if (url === '/v1/me') {
			return jsonResponse({
				user_id: 'u-1',
				created_at: '2026-12-01T00:00:00Z',
				identities: [{ id: 'i-1', kind: 'email', identifier: 'unverified@bupt.cn', verified: false }],
			});
		}
		if (url === '/v1/llm/quota') {
			return jsonResponse({
				day: '2026-12-29', free_points: 40, free_remaining: 40, used_points: 0,
				chat_used_points: 0, embedding_used_points: 0, pdf_used_points: 0,
			});
		}
		if (url === '/v1/llm/usage') {
			return jsonResponse({
				prices: {
					version: 'v1',
					input_points: 100,
					cached_input_points: 2,
					output_points: 400,
					peak_multiplier: 2,
					embedding_points: 25,
					pdf_page_points: 5,
					image_tokens: 2048,
				},
			});
		}
		if (url === '/v1/me/api-keys' && (init.method || 'GET') === 'GET') {
			return jsonResponse({ keys: [] });
		}
		if (url === '/v1/me/model-quota-purchases') {
			return jsonResponse({ balance_points: 0 });
		}
		throw new Error(`unexpected fetch: ${url}`);
	};

	initWebApp();
	await setImmediate();
	await setImmediate();
	assert.equal(refreshCalls, 1);
	assert.equal(els['unverified-banner'].hidden, false);
	assert.equal(els['purchase-options'].hidden, true);
	assert.match(els['purchase-empty'].textContent, /验证邮箱/);

	els['logout-btn'].dispatchEvent(new Event('click'));
	await setImmediate();
	assert.equal(storage.getItem('zhixin_web_session_v1'), null);
	assert.equal(els['auth-view'].hidden, false);
	assert.equal(els['login-email'].value, '');
	assert.equal(logoutAuth, 'Bearer fresh-acc');
});

test('复制开放接口地址并处理剪贴板不可用回退', async () => {
	const { els, storage } = setupDOM();
	const prevLocation = globalThis.location;
	const prevNavigator = globalThis.navigator;
	const copied = [];
	let shouldFailCopy = false;
	Object.defineProperty(globalThis, 'location', {
		configurable: true,
		value: { origin: 'https://api.zhixin.example' },
	});
	Object.defineProperty(globalThis, 'navigator', {
		configurable: true,
		value: {
			userAgent: 'node-test',
			clipboard: {
				writeText: async (text) => {
					if (shouldFailCopy) throw new Error('denied');
					copied.push(text);
				},
			},
		},
	});
	try {
		storage.setItem('zhixin_web_session_v1', JSON.stringify({
			access_token: 'acc-1',
			refresh_token: 'ref-1',
			access_expires_at: new Date(Date.now() + 3600_000).toISOString(),
			user_id: 'u-1',
		}));
		globalThis.fetch = async (url) => {
			if (url === '/v1/me') {
				return jsonResponse({
					user_id: 'u-1',
					created_at: '2026-12-01T00:00:00Z',
					identities: [{ id: 'i-1', kind: 'email', identifier: 'stu@bupt.cn', verified: true }],
				});
			}
			if (url === '/v1/llm/quota') {
				return jsonResponse({
					day: '2026-12-29', free_points: 40, free_remaining: 40, used_points: 0,
					chat_used_points: 0, embedding_used_points: 0, pdf_used_points: 0,
				});
			}
			if (url === '/v1/llm/usage') return jsonResponse({ prices: null });
			if (url === '/v1/me/model-quota-purchases') return jsonResponse({ balance_points: 100 });
			if (url === '/v1/me/api-keys') return jsonResponse({ keys: [] });
			throw new Error(`unexpected fetch: ${url}`);
		};

		initWebApp();
		await setImmediate();
		await setImmediate();

		const listText = collectText(els['endpoints-list']);
		assert.match(listText, /https:\/\/api\.zhixin\.example\/v1\/open\/responses/);
		assert.match(listText, /https:\/\/api\.zhixin\.example\/v1\/open\/embeddings/);
		assert.match(listText, /https:\/\/api\.zhixin\.example\/v1\/open\/models/);
		assert.match(listText, /https:\/\/api\.zhixin\.example\/v1\/open\/models\/\{id\}/);

		const copyBtns = els['endpoints-list'].children.map((row) => findButton(row, '复制'));
		assert.equal(copyBtns.length, 5);
		copyBtns[1].dispatchEvent(new Event('click'));
		await setImmediate();
		assert.deepEqual(copied, ['https://api.zhixin.example/v1/open/responses']);
		assert.match(els['endpoints-notice'].textContent, /已复制对话接口/);

		shouldFailCopy = true;
		const copyModelsBtn = findButton(els['endpoints-list'].children[3], '复制');
		copyModelsBtn.dispatchEvent(new Event('click'));
		await setImmediate();
		assert.match(els['endpoints-notice'].textContent, /手动复制/);
		assert.equal(els['endpoints-notice'].className, 'notice is-warning');
	} finally {
		Object.defineProperty(globalThis, 'location', { configurable: true, value: prevLocation });
		Object.defineProperty(globalThis, 'navigator', { configurable: true, value: prevNavigator });
	}
});

test('密钥申请、错密码不退出、一次性展示、单把与全部撤销', async () => {
	const { els, storage } = setupDOM();
	const prevNavigator = globalThis.navigator;
	const copied = [];
	Object.defineProperty(globalThis, 'navigator', {
		configurable: true,
		value: {
			userAgent: 'node-test',
			clipboard: { writeText: async (text) => { copied.push(text); } },
		},
	});
	try {
		storage.setItem('zhixin_web_session_v1', JSON.stringify({
			access_token: 'acc-1',
			refresh_token: 'ref-1',
			access_expires_at: new Date(Date.now() + 3600_000).toISOString(),
			user_id: 'u-1',
		}));
		let keys = [
			{
				id: 'k-old',
				name: '<script>alert(1)</script>旧脚本',
				prefix: 'zx_OldKey12',
				revoked: false,
				created_at: '2026-12-20T08:00:00Z',
				last_used_at: '2026-12-28T10:30:00Z',
			},
			{
				id: 'k-rev',
				name: '已停用',
				prefix: 'zx_Revoked1',
				revoked: true,
				created_at: '2026-12-10T08:00:00Z',
			},
		];
		let refreshCalls = 0;
		let createCalls = 0;
		globalThis.fetch = async (url, init = {}) => {
			if (url === '/v1/auth/refresh') {
				refreshCalls += 1;
				throw new Error('不应因密码错误触发刷新');
			}
			if (url === '/v1/me') {
				return jsonResponse({
					user_id: 'u-1',
					created_at: '2026-12-01T00:00:00Z',
					identities: [{ id: 'i-1', kind: 'email', identifier: 'stu@bupt.cn', verified: true }],
				});
			}
			if (url === '/v1/llm/quota') {
				return jsonResponse({
					day: '2026-12-29', free_points: 40, free_remaining: 40, used_points: 0,
					chat_used_points: 0, embedding_used_points: 0, pdf_used_points: 0,
				});
			}
			if (url === '/v1/llm/usage') return jsonResponse({ prices: null });
			if (url === '/v1/me/model-quota-purchases') return jsonResponse({ balance_points: 500 });
			if (url === '/v1/me/api-keys' && (init.method || 'GET') === 'GET') {
				return jsonResponse({ keys });
			}
			if (url === '/v1/me/api-keys' && init.method === 'POST') {
				createCalls += 1;
				const body = JSON.parse(init.body);
				if (body.password !== 'GoodPass123') {
					return jsonResponse({ code: 'invalid_credentials' }, 401);
				}
				const created = {
					id: 'k-new',
					name: body.name,
					prefix: 'zx_NewKey34',
					key: 'zx_NewKey34567890123456789012345678abcd',
					created_at: '2026-12-29T13:00:00Z',
				};
				keys = [
					{ id: created.id, name: created.name, prefix: created.prefix, revoked: false, created_at: created.created_at },
					...keys,
				];
				return jsonResponse(created, 201);
			}
			if (url === '/v1/me/api-keys/k-new' && init.method === 'DELETE') {
				keys = keys.map((k) => (k.id === 'k-new' ? { ...k, revoked: true } : k));
				return new Response(null, { status: 204 });
			}
			if (url === '/v1/me/api-keys' && init.method === 'DELETE') {
				keys = keys.map((k) => ({ ...k, revoked: true }));
				return new Response(null, { status: 204 });
			}
			throw new Error(`unexpected fetch: ${url} ${init.method || 'GET'}`);
		};

		initWebApp();
		await setImmediate();
		await setImmediate();

		assert.match(els['api-keys-summary'].textContent, /有效 1 \/ 20 把/);
		assert.equal(els['revoke-all-keys-btn'].hidden, false);
		assert.match(collectText(els['keys-list']), /<script>alert\(1\)<\/script>旧脚本/);

		// 展开申请表单并验证输入校验。
		els['open-key-create-btn'].dispatchEvent(new Event('click'));
		assert.equal(els['key-create-panel'].hidden, false);
		els['key-name-input'].value = '   ';
		els['form-key-create'].dispatchEvent(new Event('submit'));
		assert.match(els['key-create-notice'].textContent, /密钥名称/);
		assert.equal(createCalls, 0);

		// 密码错误返回 401 invalid_credentials，不触发刷新、重试或退出登录。
		els['key-name-input'].value = '命令行工具';
		els['key-password-input'].value = 'WrongPass';
		els['form-key-create'].dispatchEvent(new Event('submit'));
		await setImmediate();
		await setImmediate();
		assert.equal(createCalls, 1);
		assert.equal(refreshCalls, 0);
		assert.equal(els['quota-view'].hidden, false);
		assert.equal(els['key-create-notice'].textContent, '当前密码不正确。');

		// 正确密码签发后一次性展示明文并清空表单。
		els['key-password-input'].value = 'GoodPass123';
		els['form-key-create'].dispatchEvent(new Event('submit'));
		await setImmediate();
		await setImmediate();
		assert.equal(els['key-create-panel'].hidden, true);
		assert.equal(els['key-name-input'].value, '');
		assert.equal(els['key-password-input'].value, '');
		assert.equal(els['key-created-panel'].hidden, false);
		assert.equal(els['key-created-value'].textContent, 'zx_NewKey34567890123456789012345678abcd');
		assert.ok(!storage.getItem('zhixin_web_session_v1').includes('zx_NewKey'));
		assert.match(els['api-keys-summary'].textContent, /有效 2 \/ 20 把/);

		els['copy-created-key-btn'].dispatchEvent(new Event('click'));
		await setImmediate();
		assert.deepEqual(copied, ['zx_NewKey34567890123456789012345678abcd']);
		assert.match(els['key-created-notice'].textContent, /已复制完整密钥/);

		// 单把撤销需二次确认；撤销当前刚签发的密钥后同时收起明文区。
		const revokeNewBtn = findButton(els['keys-list'].children[0], '撤销');
		assert.ok(revokeNewBtn);
		revokeNewBtn.dispatchEvent(new Event('click'));
		const confirmNewBtn = findButton(els['keys-list'].children[0], '确认撤销');
		assert.ok(confirmNewBtn);
		confirmNewBtn.dispatchEvent(new Event('click'));
		await setImmediate();
		await setImmediate();
		assert.equal(els['key-created-panel'].hidden, true);
		assert.equal(els['key-created-value'].textContent, '');
		assert.match(els['api-keys-summary'].textContent, /有效 1 \/ 20 把/);
		assert.match(els['keys-notice'].textContent, /已撤销密钥“命令行工具”/);

		// 撤销全部需二次确认。
		els['revoke-all-keys-btn'].dispatchEvent(new Event('click'));
		assert.equal(els['revoke-all-confirm'].hidden, false);
		assert.match(els['revoke-all-confirm-text'].textContent, /1 把有效密钥/);
		els['confirm-revoke-all-btn'].dispatchEvent(new Event('click'));
		await setImmediate();
		await setImmediate();
		assert.equal(els['revoke-all-confirm'].hidden, true);
		assert.equal(els['revoke-all-keys-btn'].hidden, true);
		assert.match(els['api-keys-summary'].textContent, /有效 0 \/ 20 把/);
		assert.match(els['keys-notice'].textContent, /已撤销全部有效密钥/);
	} finally {
		Object.defineProperty(globalThis, 'navigator', { configurable: true, value: prevNavigator });
	}
});

test('有效密钥达到 20 把上限时禁用申请按钮', async () => {
	const { els, storage } = setupDOM();
	storage.setItem('zhixin_web_session_v1', JSON.stringify({
		access_token: 'acc-1',
		refresh_token: 'ref-1',
		access_expires_at: new Date(Date.now() + 3600_000).toISOString(),
		user_id: 'u-1',
	}));
	const fullKeys = Array.from({ length: 20 }, (_, i) => ({
		id: `k-${i}`,
		name: `key-${i}`,
		prefix: `zx_Key${String(i).padStart(5, '0')}`,
		revoked: false,
		created_at: '2026-12-20T08:00:00Z',
	}));
	globalThis.fetch = async (url) => {
		if (url === '/v1/me') {
			return jsonResponse({
				user_id: 'u-1',
				created_at: '2026-12-01T00:00:00Z',
				identities: [{ id: 'i-1', kind: 'email', identifier: 'stu@bupt.cn', verified: true }],
			});
		}
		if (url === '/v1/llm/quota') {
			return jsonResponse({
				day: '2026-12-29', free_points: 40, free_remaining: 40, used_points: 0,
				chat_used_points: 0, embedding_used_points: 0, pdf_used_points: 0,
			});
		}
		if (url === '/v1/llm/usage') return jsonResponse({ prices: null });
		if (url === '/v1/me/model-quota-purchases') return jsonResponse({ balance_points: 100 });
		if (url === '/v1/me/api-keys') return jsonResponse({ keys: fullKeys });
		throw new Error(`unexpected fetch: ${url}`);
	};

	initWebApp();
	await setImmediate();
	await setImmediate();
	assert.equal(els['open-key-create-btn'].disabled, true);
	assert.match(els['api-keys-summary'].textContent, /有效 20 \/ 20 把（已达上限）/);
});

test('已发放额度在即刻收开通、不可用或未开通时都不会被余额卡片漏掉', async () => {
	const cases = [
		{
			name: '两池并存',
			quotaRemaining: 1500,
			grantRemaining: 500,
			overview: { balance_points: 1000, product: { capability_status: 'ENABLED', billing_mode: 'QUANTITY', quota_unit: 'POINT', options: [] } },
			wantVal: '1,500.00 分',
			wantSub: /含已发放 500\.00 分/,
		},
		{
			name: '无发放记录但副本快照高于实时余额时不误标已发放',
			quotaRemaining: 1200,
			grantRemaining: null,
			overview: { balance_points: 1000, product: { capability_status: 'ENABLED', billing_mode: 'QUANTITY', quota_unit: 'POINT', options: [] } },
			wantVal: '1,000.00 分',
			wantSub: /^不过期，应用与个人 API 密钥共用$/,
		},
		{
			name: '即刻收暂时不可用且有发放',
			quotaRemaining: 300,
			grantRemaining: 300,
			overview: { balance_unavailable: true, balance_points: 0 },
			wantVal: '300.00 分',
			wantSub: /含已发放额度，即刻收余额暂时查不到/,
		},
		{
			name: '即刻收暂时不可用且无发放不误标已发放',
			quotaRemaining: 300,
			grantRemaining: null,
			overview: { balance_unavailable: true, balance_points: 0 },
			wantVal: '300.00 分',
			wantSub: /^显示最近同步的余额，即刻收余额暂时查不到$/,
		},
		{
			name: '未开通即刻收',
			quotaRemaining: 200,
			grantRemaining: 200,
			overview: { balance_points: 0 },
			wantVal: '200.00 分',
			wantSub: /应用与个人 API 密钥共用/,
		},
	];
	for (const tc of cases) {
		const { els, storage } = setupDOM();
		storage.setItem('zhixin_web_session_v1', JSON.stringify({
			access_token: 'acc-1',
			refresh_token: 'ref-1',
			access_expires_at: new Date(Date.now() + 3600_000).toISOString(),
			user_id: 'u-1',
		}));
		globalThis.fetch = async (url) => {
			if (url === '/v1/me') {
				return jsonResponse({
					user_id: 'u-1',
					created_at: '2026-12-01T00:00:00Z',
					identities: [{ id: 'i-1', kind: 'email', identifier: 'stu@bupt.cn', verified: true }],
				});
			}
			if (url === '/v1/llm/quota') {
				const quota = {
					day: '2026-12-29', free_points: 40, free_remaining: 40,
					used_points: 0, chat_used_points: 0, embedding_used_points: 0, pdf_used_points: 0,
					remaining_points: tc.quotaRemaining,
				};
				if (tc.grantRemaining !== null) quota.grant_remaining_points = tc.grantRemaining;
				return jsonResponse(quota);
			}
			if (url === '/v1/llm/usage') return jsonResponse({ code: 'unavailable' }, 503);
			if (url === '/v1/me/api-keys') return jsonResponse({ keys: [] });
			if (url === '/v1/me/model-quota-purchases') return jsonResponse(tc.overview);
			throw new Error(`unexpected fetch: ${url}`);
		};
		initWebApp();
		await setImmediate();
		await setImmediate();
		assert.equal(els['paid-balance-val'].textContent, tc.wantVal, tc.name);
		assert.match(els['paid-balance-sub'].textContent, tc.wantSub, tc.name);
	}
});

test('小额消耗四舍五入为零时不再显示今日尚无消耗', async () => {
	const { els, storage } = setupDOM();
	storage.setItem('zhixin_web_session_v1', JSON.stringify({
		access_token: 'acc-1',
		refresh_token: 'ref-1',
		access_expires_at: new Date(Date.now() + 3600_000).toISOString(),
		user_id: 'u-1',
	}));
	globalThis.fetch = async (url) => {
		if (url === '/v1/me') {
			return jsonResponse({
				user_id: 'u-1',
				created_at: '2026-12-01T00:00:00Z',
				identities: [{ id: 'i-1', kind: 'email', identifier: 'stu@bupt.cn', verified: true }],
			});
		}
		if (url === '/v1/llm/quota') {
			return jsonResponse({
				day: '2026-12-29',
				free_points: 40,
				free_remaining: 39.96,
				used_points: 1,
				chat_used_points: 0,
				embedding_used_points: 0,
				pdf_used_points: 0,
			});
		}
		if (url === '/v1/llm/usage') return jsonResponse({ code: 'unavailable' }, 503);
		if (url === '/v1/me/api-keys') return jsonResponse({ keys: [] });
		if (url === '/v1/me/model-quota-purchases') return jsonResponse({ balance_points: 0 });
		throw new Error(`unexpected fetch: ${url}`);
	};
	initWebApp();
	await setImmediate();
	await setImmediate();
	assert.equal(els['free-remaining-val'].textContent, '39.96 分');
	assert.equal(els['used-breakdown'].textContent, '不足 0.1 分（已计入今日用量）');
});
