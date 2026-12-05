// 多供应商联网搜索分发测试：桩掉全局 fetch，不真调任何供应商。
// 覆盖：四家返回形状统一、Gemini 没 grounding 当没搜到、OpenAI 没搜当没搜到、
// DeepSeek query 截断 128 字、401 分类、同时搜上限 3 个、ask() 的 searchError。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const providers = require('../src/ai/providers');
const { runSearch, searchWithDeepSeek } = providers._test;
const { ask } = providers;

function stubFetch(handler) {
  const orig = global.fetch;
  global.fetch = handler;
  return () => { global.fetch = orig; };
}
const okJson = (data, status = 200) => ({ ok: status >= 200 && status < 300, status, json: async () => data });
const errJson = (status, message) => ({
  ok: false, status, json: async () => ({ error: { message } }),
});

describe('runSearch 四家分发', () => {
  it('智谱：沿用 web_search，返回统一形状', async () => {
    let seenBody = null;
    const restore = stubFetch(async (url, opts) => {
      assert.match(String(url), /web_search/);
      seenBody = JSON.parse(opts.body);
      return okJson({ search_result: [
        { title: 'A', content: '内容A', link: 'https://example.com/a', publish_date: '2026-12-05T08:00:00+08:00' },
      ]});
    });
    try {
      const { results, timeSensitive } = await runSearch('今日新闻', { searchProvider: 'zhipu', searchKey: 'k' });
      assert.equal(results.length, 1);
      assert.equal(results[0].title, 'A');
      assert.equal(results[0].publish_date, '2026-12-05');
      assert.equal(timeSensitive, true);
      assert.equal(seenBody.search_engine, 'search_std');
    } finally { restore(); }
  });

  it('Gemini：grounding 的正文附第一条，来源带标题链接', async () => {
    let seenBody = null;
    const restore = stubFetch(async (url, opts) => {
      assert.match(String(url), /generativelanguage\.googleapis\.com/);
      assert.match(String(url), /gemini-2\.0-flash:generateContent/);
      seenBody = JSON.parse(opts.body);
      return okJson({ candidates: [{ content: { parts: [{ text: ' grounded 摘要' }] }, groundingMetadata: { groundingChunks: [
        { web: { uri: 'https://example.com/g1', title: '来源一' } },
        { web: { uri: 'https://example.com/g2', title: '来源二' } },
      ] } }] });
    });
    try {
      const { results } = await runSearch('今日新闻', { searchProvider: 'gemini', searchKey: 'k', modelName: 'gemini-2.0-flash' });
      assert.equal(results.length, 2);
      assert.equal(results[0].link, 'https://example.com/g1');
      assert.equal(results[0].title, '来源一');
      assert.match(results[0].content, /grounded 摘要/);
      assert.equal(results[1].content, '');
      assert.deepEqual(seenBody.tools, [{ google_search: {} }]);
    } finally { restore(); }
  });

  it('Gemini：模型没搜（无 groundingMetadata）当没搜到，不假装搜过', async () => {
    const restore = stubFetch(async () => okJson({ candidates: [{ content: { parts: [{ text: '凭记忆答的' }] } }] }));
    try {
      const { results } = await runSearch('集合的定义是什么', { searchProvider: 'gemini', searchKey: 'k', modelName: 'gemini-2.0-flash' });
      assert.equal(results.length, 0);
    } finally { restore(); }
  });

  it('OpenAI：有 web_search_call 才算搜了，引用标注变来源', async () => {
    let seenBody = null;
    const restore = stubFetch(async (url, opts) => {
      assert.match(String(url), /api\.openai\.com\/v1\/responses/);
      seenBody = JSON.parse(opts.body);
      return okJson({ output: [
        { type: 'web_search_call', id: 'ws_1', status: 'completed' },
        { type: 'message', content: [{ type: 'output_text', text: '搜索到的正文', annotations: [
          { type: 'url_citation', url: 'https://example.com/o1', title: '来源甲' },
        ] }] },
      ] });
    });
    try {
      const { results } = await runSearch('今日新闻', { searchProvider: 'openai', searchKey: 'k', modelName: 'gpt-4o-mini' });
      assert.equal(results.length, 1);
      assert.equal(results[0].link, 'https://example.com/o1');
      assert.equal(results[0].title, '来源甲');
      assert.match(results[0].content, /搜索到的正文/);
      assert.deepEqual(seenBody.tools, [{ type: 'web_search' }]);
    } finally { restore(); }
  });

  it('OpenAI：模型没搜（无 web_search_call）当没搜到', async () => {
    const restore = stubFetch(async () => okJson({ output: [
      { type: 'message', content: [{ type: 'output_text', text: '直接答的', annotations: [] }] },
    ] }));
    try {
      const { results } = await runSearch('今日新闻', { searchProvider: 'openai', searchKey: 'k', modelName: 'gpt-4o-mini' });
      assert.equal(results.length, 0);
    } finally { restore(); }
  });

  it('DeepSeek：独立 Search API，summary 做内容、date 归一化、query 截断 128 字', async () => {
    let seenBody = null;
    const restore = stubFetch(async (url, opts) => {
      assert.match(String(url), /api\.deepseek\.com\/v1\/tools\/search/);
      seenBody = JSON.parse(opts.body);
      return okJson({ results: [
        { title: 'D1', url: 'https://example.com/d1', snippet: '短', summary: '长摘要', date: '2026-12-05T00:00:00+00:00', rerank_score: 2.4 },
      ]});
    });
    try {
      const longQ = '今'.repeat(200);
      const { results } = await searchWithDeepSeek(longQ, 'k');
      assert.equal(results.length, 1);
      assert.equal(results[0].content, '长摘要');
      assert.equal(results[0].publish_date, '2026-12-05');
      assert.ok(seenBody.query.length <= 128, `query 长度 ${seenBody.query.length}`);
      assert.equal(seenBody.count, 5);
    } finally { restore(); }
  });

  it('401 归类 invalid_key，500 归类 failed', async () => {
    const restore401 = stubFetch(async () => errJson(401, 'Incorrect API key'));
    try {
      await assert.rejects(
        runSearch('今日新闻', { searchProvider: 'zhipu', searchKey: 'bad' }),
        (e) => e.code === 'invalid_key'
      );
    } finally { restore401(); }
    const restore500 = stubFetch(async () => errJson(500, 'boom'));
    try {
      await assert.rejects(
        runSearch('今日新闻', { searchProvider: 'zhipu', searchKey: 'k' }),
        (e) => e.code === 'failed'
      );
    } finally { restore500(); }
  });

  it('同时搜超过 3 个直接报 busy，不排队', async () => {
    let release;
    const gate = new Promise((resolve) => { release = resolve; });
    const restore = stubFetch(async () => { await gate; return okJson({ search_result: [] }); });
    try {
      const p1 = runSearch('q1', { searchProvider: 'zhipu', searchKey: 'k' });
      const p2 = runSearch('q2', { searchProvider: 'zhipu', searchKey: 'k' });
      const p3 = runSearch('q3', { searchProvider: 'zhipu', searchKey: 'k' });
      await assert.rejects(
        runSearch('q4', { searchProvider: 'zhipu', searchKey: 'k' }),
        (e) => e.code === 'busy'
      );
      release();
      await Promise.all([p1, p2, p3]);
    } finally { restore(); }
  });
});

describe('ask() 的 searchError 分类', () => {
  // 模型调用桩：custom 线路返回固定答案
  function stubModelAndSearch(searchHandler) {
    const orig = global.fetch;
    global.fetch = async (url, opts) => {
      if (String(url).includes('web_search')) return searchHandler(url, opts);
      return okJson({ choices: [{ message: { content: '模型答案' } }] });
    };
    return () => { global.fetch = orig; };
  }
  const base = { model: 'custom', question: '今日新闻', rawQuestion: '今日新闻', aiKey: 'k', endpoint: 'https://open.bigmodel.cn/api/paas/v4', modelName: 'glm-4v-flash', webSearch: true, historyMsgs: [] };

  it('没传 searchKey：不搜、普通问答照常，searchError=no_key', async () => {
    const restore = stubModelAndSearch(async () => okJson({ search_result: [] }));
    try {
      const r = await ask({ ...base, searchKey: '' });
      assert.equal(r.answer, '模型答案');
      assert.equal(r.webSearched, false);
      assert.equal(r.searchError, 'no_key');
    } finally { restore(); }
  });

  it('用户自填 Key 无效：searchError=invalid_key，不悄悄切内置', async () => {
    const restore = stubModelAndSearch(async () => errJson(401, 'Incorrect API key'));
    try {
      const r = await ask({ ...base, searchKey: 'bad-user-key', searchProvider: 'zhipu', searchKeySource: 'user' });
      assert.equal(r.answer, '模型答案');
      assert.equal(r.searchError, 'invalid_key');
    } finally { restore(); }
  });

  it('内置 Key 无效：searchError=failed（不报 invalid_key，别让用户以为是自己填的 Key 坏了）', async () => {
    const restore = stubModelAndSearch(async () => errJson(401, 'Incorrect API key'));
    try {
      const r = await ask({ ...base, searchKey: 'builtin-key', searchProvider: 'zhipu', searchKeySource: 'builtin' });
      assert.equal(r.answer, '模型答案');
      assert.equal(r.searchError, 'failed');
    } finally { restore(); }
  });

  it('搜索超时/500：searchError=failed，答案照常出（不重生成）', async () => {
    const restore = stubModelAndSearch(async () => errJson(500, 'boom'));
    try {
      const r = await ask({ ...base, searchKey: 'k', searchProvider: 'zhipu', searchKeySource: 'builtin' });
      assert.equal(r.answer, '模型答案');
      assert.equal(r.searchError, 'failed');
    } finally { restore(); }
  });

  it('搜到了：webSearched=true、searchError 为 null', async () => {
    const restore = stubModelAndSearch(async () => okJson({ search_result: [
      { title: 'N', content: '新闻内容', link: 'https://example.com/n', publish_date: '2026-12-05' },
    ] }));
    try {
      const r = await ask({ ...base, searchKey: 'k', searchProvider: 'zhipu', searchKeySource: 'builtin' });
      assert.equal(r.webSearched, true);
      assert.equal(r.searchError, null);
    } finally { restore(); }
  });
});
