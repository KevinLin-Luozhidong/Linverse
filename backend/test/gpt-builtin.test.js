// GPT 内置线路（2026-12-18 用户改令：GPT 替换智谱成为默认主答模型）。
// 纯函数 + 桩 fetch/pool 测试，不碰真实数据库、不调外部接口、不带真 Key。
const { describe, it, beforeEach, afterEach } = require('node:test');
const assert = require('node:assert/strict');
const { getGptLine } = require('../src/builtin');
const providers = require('../src/ai/providers');
const { gptResponsesBody, extractResponsesDelta, pumpSseStream } = providers._test;

describe('getGptLine', () => {
  let savedKey; let savedModel;
  beforeEach(() => { savedKey = process.env.GPT_API_KEY; savedModel = process.env.GPT_MODEL; });
  afterEach(() => {
    if (savedKey === undefined) delete process.env.GPT_API_KEY; else process.env.GPT_API_KEY = savedKey;
    if (savedModel === undefined) delete process.env.GPT_MODEL; else process.env.GPT_MODEL = savedModel;
  });
  it('默认 gpt-6.1-sol + Jarvis 地址 + 环境变量 Key', () => {
    process.env.GPT_API_KEY = 'test-gpt-key';
    delete process.env.GPT_MODEL;
    const line = getGptLine();
    assert.equal(line.provider, 'gpt');
    assert.equal(line.endpoint, 'https://jarvisai.to/v1');
    assert.equal(line.model, 'gpt-6.1-sol');
    assert.equal(line.apiKey, 'test-gpt-key');
  });
  it('GPT_MODEL 可覆盖模型名（6.3 恢复后切换）', () => {
    process.env.GPT_MODEL = 'gpt-6.3-astra';
    assert.equal(getGptLine().model, 'gpt-6.3-astra');
  });
  it('没配 Key 时 apiKey 为空（路由据此兜底智谱）', () => {
    delete process.env.GPT_API_KEY;
    assert.equal(getGptLine().apiKey, '');
  });
});

describe('gptResponsesBody', () => {
  it('带 instructions 系统提示、stream=true、历史在问题之前', () => {
    const body = gptResponsesBody({
      modelName: 'gpt-6.1-sol', question: '牛顿第一定律是什么？',
      historyMsgs: [
        { role: 'user', content: '什么是惯性' },
        { role: 'assistant', content: '保持原有运动状态的性质。' },
      ],
      diagrams: false,
    });
    assert.equal(body.model, 'gpt-6.1-sol');
    assert.equal(body.stream, true);
    assert.match(body.instructions, /高中学习助手/);
    assert.equal(body.input.length, 3);
    assert.equal(body.input[2].content, '牛顿第一定律是什么？');
    // 请求体里绝不能出现 Key
    assert.doesNotMatch(JSON.stringify(body), /sk-/);
  });
  it('历史清洗：生成异常/拒答不进送模历史', () => {
    const body = gptResponsesBody({
      modelName: 'gpt-6.1-sol', question: '集合的定义',
      historyMsgs: [{ role: 'assistant', content: '本次回答生成异常，请重试' }],
      diagrams: false,
    });
    assert.equal(body.input.length, 1);
  });
});

describe('extractResponsesDelta', () => {
  it('只抠 output_text 增量，推理增量不进正文', () => {
    assert.equal(extractResponsesDelta({ type: 'response.output_text.delta', delta: '牛顿' }), '牛顿');
    assert.equal(extractResponsesDelta({ type: 'response.reasoning_summary_text.delta', delta: '想' }), '');
    assert.equal(extractResponsesDelta({ type: 'response.created' }), '');
    assert.equal(extractResponsesDelta(null), '');
  });
});

function sseResponse(lines) {
  const text = lines.map((l) => `data: ${JSON.stringify(l)}\n\n`).join('');
  return new Response(text, { status: 200, headers: { 'Content-Type': 'text/event-stream' } });
}

describe('pumpSseStream Responses 事件', () => {
  it('incomplete max_output_tokens 映射 length', async () => {
    const res = sseResponse([
      { type: 'response.output_text.delta', delta: '半截' },
      { type: 'response.incomplete', response: { status: 'incomplete', incomplete_details: { reason: 'max_output_tokens' } } },
    ]);
    let out = '';
    const fr = await pumpSseStream(res, extractResponsesDelta, (t) => { out += t; });
    assert.equal(out, '半截');
    assert.equal(fr, 'length');
  });
  it('incomplete 非截断原因抛错走兜底', async () => {
    const res = sseResponse([
      { type: 'response.output_text.delta', delta: '半截' },
      { type: 'response.incomplete', response: { status: 'incomplete', incomplete_details: { reason: 'content_filter' } } },
    ]);
    await assert.rejects(() => pumpSseStream(res, extractResponsesDelta, () => {}), /回答不完整/);
  });
  it('response.failed 抛错且不带 Key', async () => {
    const res = sseResponse([
      { type: 'response.failed', response: { error: { code: 'server_error', message: '上游挂了' } } },
    ]);
    await assert.rejects(
      () => pumpSseStream(res, extractResponsesDelta, () => {}),
      (e) => /上游挂了/.test(e.message) && !/sk-/.test(e.message)
    );
  });
});

describe('consumeGptQuota', () => {
  function stubModule(resolvedPath, exportsObj) {
    require.cache[resolvedPath] = { id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj };
  }
  function makePool(state) {
    const calls = [];
    const client = {
      calls,
      async query(sql, params) {
        calls.push(sql);
        if (sql === 'BEGIN' || sql === 'COMMIT' || sql === 'ROLLBACK') return { rows: [] };
        if (sql.includes('pg_advisory_xact_lock(727002)')) return { rows: [] };
        if (sql.startsWith('DELETE FROM gpt_events')) return { rows: [] };
        if (sql.includes('SUM(used)') && sql.includes('gpt_usage')) return { rows: [{ total: state.siteTotal }] };
        if (sql.includes('profile_id = $1 AND created_at')) return { rows: [{ c: state.rateAcc }] };
        if (sql.includes('ip = $1 AND created_at')) return { rows: [{ c: state.rateIp }] };
        if (sql.includes('INSERT INTO gpt_usage')) {
          assert.equal(params[1], 100); // 每账号每天 100 次
          if (state.accountUsed === null) { state.accountUsed = 1; return { rows: [{ used: 1 }] }; }
          if (state.accountUsed < 100) { state.accountUsed += 1; return { rows: [{ used: state.accountUsed }] }; }
          return { rows: [] };
        }
        if (sql.startsWith('INSERT INTO gpt_events')) return { rows: [] };
        throw new Error('unexpected SQL: ' + sql);
      },
      release() {},
    };
    return { connect: async () => client, __client: client };
  }
  function loadDao(state) {
    const pool = makePool(state);
    stubModule(require.resolve('../src/db/index.js'), { query: async () => ({ rows: [] }), pool });
    delete require.cache[require.resolve('../src/db/dao.js')];
    return { dao: require('../src/db/dao.js'), pool };
  }
  it('首用放行并记事件', async () => {
    const { dao, pool } = loadDao({ siteTotal: 0, rateAcc: 0, rateIp: 0, accountUsed: null });
    assert.deepEqual(await dao.consumeGptQuota(42, '1.2.3.4'), { allowed: true });
    assert.match(pool.__client.calls.join('\n'), /COMMIT/);
  });
  it('账号日限满 100：拒绝 account 并 ROLLBACK', async () => {
    const { dao, pool } = loadDao({ siteTotal: 500, rateAcc: 0, rateIp: 0, accountUsed: 100 });
    assert.deepEqual(await dao.consumeGptQuota(42, '1.2.3.4'), { allowed: false, reason: 'account' });
    assert.match(pool.__client.calls.join('\n'), /ROLLBACK/);
  });
  it('全站日限满 1000：拒绝 site', async () => {
    const { dao } = loadDao({ siteTotal: 1000, rateAcc: 0, rateIp: 0, accountUsed: null });
    assert.deepEqual(await dao.consumeGptQuota(42, '1.2.3.4'), { allowed: false, reason: 'site' });
  });
  it('每分钟太快：拒绝 rate_account', async () => {
    const { dao } = loadDao({ siteTotal: 0, rateAcc: 5, rateIp: 0, accountUsed: null });
    assert.deepEqual(await dao.consumeGptQuota(42, '1.2.3.4'), { allowed: false, reason: 'rate_account' });
  });
});
