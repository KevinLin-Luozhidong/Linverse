// 内置供应商配置：环境变量 AI_API_PROVIDER + AI_API_KEY 是一对。
// 纯函数测试，不碰数据库、不调外部接口。
const { describe, it, beforeEach, afterEach } = require('node:test');
const assert = require('node:assert/strict');
const { getBuiltinLine, normalizeBuiltinProvider } = require('../src/builtin');

describe('normalizeBuiltinProvider', () => {
  it("'zhipu' 当 'custom'", () => {
    assert.equal(normalizeBuiltinProvider('zhipu'), 'custom');
    assert.equal(normalizeBuiltinProvider('custom'), 'custom');
  });
  it('大小写 / 首尾空格不敏感', () => {
    assert.equal(normalizeBuiltinProvider(' Gemini '), 'gemini');
    assert.equal(normalizeBuiltinProvider('DeepSeek'), 'deepseek');
  });
  it('不认识的值回落智谱，不让拼错的变量搞挂全站', () => {
    assert.equal(normalizeBuiltinProvider('openai2'), 'custom');
    assert.equal(normalizeBuiltinProvider(''), 'custom');
    assert.equal(normalizeBuiltinProvider(undefined), 'custom');
  });
});

describe('getBuiltinLine', () => {
  let savedProvider;
  let savedKey;
  beforeEach(() => {
    savedProvider = process.env.AI_API_PROVIDER;
    savedKey = process.env.AI_API_KEY;
  });
  afterEach(() => {
    if (savedProvider === undefined) delete process.env.AI_API_PROVIDER;
    else process.env.AI_API_PROVIDER = savedProvider;
    if (savedKey === undefined) delete process.env.AI_API_KEY;
    else process.env.AI_API_KEY = savedKey;
  });

  it('默认智谱 + 环境变量 Key', () => {
    delete process.env.AI_API_PROVIDER;
    process.env.AI_API_KEY = 'zhipu-key-123';
    const line = getBuiltinLine();
    assert.equal(line.provider, 'custom');
    assert.equal(line.endpoint, 'https://open.bigmodel.cn/api/paas/v4');
    assert.equal(line.model, 'glm-4v-flash');
    assert.equal(line.search, 'zhipu');
    assert.equal(line.apiKey, 'zhipu-key-123');
  });
  it('gemini / openai / deepseek 各自的线路与搜索分发', () => {
    const cases = [
      ['gemini', 'gemini', 'https://generativelanguage.googleapis.com/v1beta', 'gemini-2.0-flash', 'gemini'],
      ['openai', 'openai', 'https://api.openai.com/v1', 'gpt-4o-mini', 'openai'],
      ['deepseek', 'deepseek', 'https://api.deepseek.com/v1', 'deepseek-chat', 'deepseek'],
    ];
    for (const [env, provider, endpoint, model, search] of cases) {
      process.env.AI_API_PROVIDER = env;
      const line = getBuiltinLine();
      assert.equal(line.provider, provider);
      assert.equal(line.endpoint, endpoint);
      assert.equal(line.model, model);
      assert.equal(line.search, search);
    }
  });
  it('没配 Key 时 apiKey 为空串（上层据此报 no_key，不炸）', () => {
    delete process.env.AI_API_PROVIDER;
    delete process.env.AI_API_KEY;
    assert.equal(getBuiltinLine().apiKey, '');
  });
});
