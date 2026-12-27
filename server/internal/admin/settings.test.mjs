import assert from 'node:assert/strict';
import { test } from 'node:test';

globalThis.ResizeObserver = class {};
globalThis.document = Object.assign(new EventTarget(), {
  querySelector: () => new EventTarget(),
  querySelectorAll: () => [],
});
const { servicePlan } = await import('./ui/settings.js');

function control(key, kind, value, next, overridden = false) {
  return {
    field: { key, kind, label: key, value, overridden }, secret: kind === 'secret',
    input: { value: next, selectedOptions: [{ text: '自托管服务' }] },
    clear: { checked: false }, row: { hidden: true },
  };
}

test('筛选不遗漏其他组的改动，确认时不展示地址和凭据，切换服务不提交隐藏令牌', () => {
  const parser = {
    group: 'PDF 与 OCR', mode: 'live', reset: {},
    controls: [
      control('PDF_PARSER_PROVIDER', 'provider', 'paddleocr', 'http'),
      control('PDF_PARSER_URL', 'url', '', 'https://example.test/parse'),
      control('PDF_PARSER_KEY', 'secret', '未配置', 'example-secret'),
      control('PADDLEOCR_ACCESS_TOKEN', 'secret', '已配置', 'unused-token'),
    ],
  };
  const quota = {
    group: '模型与积分', mode: 'restart', reset: {},
    controls: [control('LLM_DAILY_FREE_POINTS', 'number', '40', '53')],
  };
  const { changes, message } = servicePlan([parser, quota]);
  assert.deepEqual(changes.values, {
    PDF_PARSER_PROVIDER: 'http', PDF_PARSER_URL: 'https://example.test/parse',
    PDF_PARSER_KEY: 'example-secret', LLM_DAILY_FREE_POINTS: '53',
  });
  assert.match(message, /40 → 53/);
  assert.doesNotMatch(message, /example|unused/);
});

test('恢复只提交被覆盖的键，清除凭据优先于输入，不提交只读配置', () => {
  const key = control('SPEECH_API_KEY', 'secret', '已配置', 'unused');
  key.clear.checked = true;
  const mode = 'restart';
  const { changes, message } = servicePlan([
    { group: '语音输入', mode, reset: {}, controls: [key] },
    { group: '模型超时', mode, reset: { checked: true }, controls: [
      control('LLM_HEADER_TIMEOUT', 'duration', '6s', '5m', true),
      control('LLM_STREAM_TOTAL_TIMEOUT', 'duration', '100s', '99s'),
    ] },
    { group: '服务与安全', mode: 'deployment', reset: {}, controls: [
      control('ADDR', 'text', '原地址', '意外修改'),
    ] },
  ]);
  assert.deepEqual(changes, { values: { SPEECH_API_KEY: '' }, reset: ['LLM_HEADER_TIMEOUT'] });
  assert.match(message, /清除凭据/);
  assert.doesNotMatch(message, /意外修改|5m|unused/);
});
