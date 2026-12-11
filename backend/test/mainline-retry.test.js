// 主线路重试（2026-12-11 用户令“等一会再让智谱答”，分支 fix/remove-workers-fallback）：
// 主模型一时性失败（429 限流／5xx／网络抖动）等 2 秒重试 1 次，总共最多试 2 次；
// 额度用完、length 截断不重试；Workers 保持断开，一次也不请求。
// 全部桩掉外部接口，不出网。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { ask, askStream, _test } = require('../src/ai/providers.js');
const { ABNORMAL_ANSWER_MESSAGE, BUILTIN_QUOTA_MESSAGE, WORKERS_AI_URL, isTransientProviderError, isQuotaExhaustedError, callMainLineWithRetry, providerError, todayISO, MAINLINE_RETRY_CONFIG } = _test;

// 测试里退避归零（只验次数与结果，不等 2 秒）；本文件跑在独立进程，不影响其他文件。
MAINLINE_RETRY_CONFIG.delayMs = 0;

const WORKERS_HOST = 'ai.kevinlin.us.ci';
const WORKERS_ORIGIN = new URL(WORKERS_AI_URL).origin;
const assertNoWorkersCall = (calls) => {
  assert.ok(!calls.some((u) => String(u).startsWith(WORKERS_ORIGIN)), `不得请求配置的 Workers 地址 ${WORKERS_ORIGIN}`);
  assert.ok(!calls.some((u) => u.includes(WORKERS_HOST)), 'Workers 地址不得被请求');
};
const abnormalRe = new RegExp(ABNORMAL_ANSWER_MESSAGE.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));

// 按顺序消费的桩 fetch：每项是 Error（直接抛，模拟网络抖动）、{ status, message }
//（上游错回包，可带 body 全量回包体／headers）、{ json }（成功回包）或 { sse }（流式成功回包）。
function stubFetchSequence(responses) {
  const orig = global.fetch;
  const calls = [];
  let i = 0;
  global.fetch = async (url) => {
    calls.push(String(url));
    const u = String(url);
    if (u.includes(WORKERS_HOST)) {
      return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ response: { response: '备用答案' } }) };
    }
    const r = responses[Math.min(i++, responses.length - 1)];
    if (r instanceof Error) throw r;
    if (r.sse) return mockSseRes(r.sse);
    if (r.status) return { ok: false, status: r.status, headers: { get: (h) => (r.headers && r.headers[String(h).toLowerCase()]) || null }, json: async () => r.body || ({ error: { message: r.message || '' } }) };
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => r.json };
  };
  const restore = () => { global.fetch = orig; };
  restore.calls = calls;
  return restore;
}

function mockSseRes(chunks) {
  const enc = new TextEncoder();
  const queue = chunks.map((c) => enc.encode(c));
  return {
    ok: true,
    status: 200,
    headers: { get: () => null },
    body: {
      getReader() {
        let i = 0;
        return {
          async read() {
            if (i >= queue.length) return { done: true, value: undefined };
            return { done: false, value: queue[i++] };
          },
          releaseLock() {},
        };
      },
    },
  };
}

// 流中途断网的桩体：先推一个词，随后 read() 直接抛错（默认网络错）。
function mockSseResFailMidway(firstChunk, err) {
  const enc = new TextEncoder();
  let n = 0;
  return {
    ok: true,
    status: 200,
    headers: { get: () => null },
    body: {
      getReader() {
        return {
          async read() {
            if (n++ === 0) return { done: false, value: enc.encode(firstChunk) };
            throw err || new TypeError('fetch failed');
          },
          releaseLock() {},
        };
      },
    },
  };
}

// 首词前就断的桩体：第一次 read() 直接抛错（一个词都没推过）。
function mockSseResFailBeforeToken(err) {
  return {
    ok: true,
    status: 200,
    headers: { get: () => null },
    body: {
      getReader() {
        return {
          async read() { throw err; },
          releaseLock() {},
        };
      },
    },
  };
}

// undici 流读取断开的典型错：message 是 terminated，根因码在 cause.code。
const terminatedErr = () => {
  const e = new TypeError('terminated');
  e.cause = Object.assign(new Error('other side closed'), { code: 'UND_ERR_SOCKET' });
  return e;
};
const sse = (obj) => `data: ${JSON.stringify(obj)}\n\n`;
const OK_JSON = { choices: [{ message: { content: '集合的表示方法有列举法和描述法。' }, finish_reason: 'stop' }] };
const OK_SSE = [
  sse({ choices: [{ delta: { content: '集合的表示方法有' } }] }),
  sse({ choices: [{ delta: { content: '列举法和描述法。' } }] }),
  sse({ choices: [{ delta: {}, finish_reason: 'stop' }] }),
  'data: [DONE]\n\n',
];
const opts = (extra) => ({
  model: 'deepseek', question: '集合有哪些表示方法？', aiKey: 'k',
  modelName: 'deepseek-flash', historyMsgs: [], ...extra,
});

describe('isTransientProviderError：一时性失败才重试', () => {
  it('429 限流算一时性', () => {
    assert.equal(isTransientProviderError(new Error('智谱请求失败：429（请求过于频繁）')), true);
  });
  it('429＋额度信号不算一时性（额度不重试）', () => {
    assert.equal(isTransientProviderError(new Error('自定义接口请求失败：429（You exceeded your current quota）')), false);
  });
  it('500／502／503 算一时性', () => {
    assert.equal(isTransientProviderError(new Error('DeepSeek请求失败：500（internal error）')), true);
    assert.equal(isTransientProviderError(new Error('DeepSeek请求失败：502（bad gateway）')), true);
    assert.equal(isTransientProviderError(new Error('DeepSeek请求失败：503（service unavailable）')), true);
  });
  it('402 额度不算一时性', () => {
    assert.equal(isTransientProviderError(new Error('智谱请求失败：402（余额不足）')), false);
  });
  it('401 Key 无效不算一时性', () => {
    assert.equal(isTransientProviderError(new Error('自定义接口请求失败：401（invalid api key）')), false);
  });
  it('网络抖动（fetch failed／超时）算一时性', () => {
    assert.equal(isTransientProviderError(new TypeError('fetch failed')), true);
    const t = new Error('The operation was aborted');
    t.name = 'TimeoutError';
    assert.equal(isTransientProviderError(t), true);
    assert.equal(isTransientProviderError(new Error('socket hang up')), true);
  });
  it('生成异常／契约错是校验结论，不算一时性', () => {
    const a = new Error(ABNORMAL_ANSWER_MESSAGE);
    a.code = 'abnormal_answer';
    assert.equal(isTransientProviderError(a), false);
    const c = new Error('契约错');
    c.code = 'validate_contract';
    assert.equal(isTransientProviderError(c), false);
  });
  it('空错不算一时性', () => {
    assert.equal(isTransientProviderError(null), false);
    assert.equal(isTransientProviderError(new Error()), false);
  });
});

describe('ask()：一时性失败重试 1 次，额度／截断不重试', () => {
  it('429 限流后重试成功：答案正常返回，主线路调 2 次，Workers 零请求', async () => {
    const restore = stubFetchSequence([
      { status: 429, message: 'Too Many Requests' },
      { json: OK_JSON },
    ]);
    try {
      const r = await ask(opts({ isBuiltinLine: true }));
      assert.equal(r.answer, '集合的表示方法有列举法和描述法。');
      assert.equal(r.fallback, false);
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('500 后重试成功：答案正常返回，主线路调 2 次', async () => {
    const restore = stubFetchSequence([
      { status: 500, message: 'internal error' },
      { json: OK_JSON },
    ]);
    try {
      const r = await ask(opts({ isBuiltinLine: true }));
      assert.equal(r.answer, '集合的表示方法有列举法和描述法。');
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('网络抖动（fetch failed）后重试成功', async () => {
    const restore = stubFetchSequence([
      new TypeError('fetch failed'),
      { json: OK_JSON },
    ]);
    try {
      const r = await ask(opts({ isBuiltinLine: true }));
      assert.equal(r.answer, '集合的表示方法有列举法和描述法。');
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('一时性失败两次 → 报生成异常，主线路只调 2 次（总共最多试 2 次）', async () => {
    const restore = stubFetchSequence([
      { status: 429, message: 'Too Many Requests' },
      { status: 429, message: 'Too Many Requests' },
    ]);
    try {
      await assert.rejects(() => ask(opts({ isBuiltinLine: true })), abnormalRe);
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('length 截断不重试：直接报生成异常，主线路只调 1 次', async () => {
    const restore = stubFetchSequence([
      { json: { choices: [{ message: { content: '集合的表示方法有列举法和描述法。'.repeat(40) }, finish_reason: 'length' }] } },
    ]);
    try {
      await assert.rejects(() => ask(opts({ isBuiltinLine: true })), abnormalRe);
      assert.equal(restore.calls.length, 1, '截断重试只会再截断，不得重试');
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('额度用完不重试：直接报额度文案，主线路只调 1 次', async () => {
    const restore = stubFetchSequence([
      { status: 401, message: 'insufficient_quota' },
    ]);
    try {
      await assert.rejects(
        () => ask(opts({ isBuiltinLine: true })),
        (err) => err.message === BUILTIN_QUOTA_MESSAGE,
      );
      assert.equal(restore.calls.length, 1, '额度没了等几秒也没用，不得重试');
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
});

describe('askStream()：首词前的一时性失败重试，已推词后不重试', () => {
  it('429 后重试成功：词只推一次，无重复，Workers 零请求', async () => {
    const restore = stubFetchSequence([
      { status: 429, message: 'Too Many Requests' },
      { sse: OK_SSE },
    ]);
    try {
      const tokens = [];
      const r = await askStream(opts({ isBuiltinLine: true, onToken: (t) => tokens.push(t) }));
      assert.equal(r.answer, '集合的表示方法有列举法和描述法。');
      assert.equal(tokens.join(''), '集合的表示方法有列举法和描述法。');
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('一时性失败两次 → 报生成异常，主线路只调 2 次', async () => {
    const restore = stubFetchSequence([
      { status: 429, message: 'Too Many Requests' },
      { status: 503, message: 'service unavailable' },
    ]);
    try {
      await assert.rejects(
        () => askStream(opts({ isBuiltinLine: true, onToken: () => {} })),
        abnormalRe,
      );
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('流中途断网（已推一个词）→ 不重试：直接报生成异常，主线路只调 1 次', async () => {
    const orig = global.fetch;
    const calls = [];
    global.fetch = async (url) => {
      calls.push(String(url));
      return mockSseResFailMidway(sse({ choices: [{ delta: { content: '集合的表示方法有' } }] }));
    };
    try {
      const tokens = [];
      await assert.rejects(
        () => askStream(opts({ isBuiltinLine: true, onToken: (t) => tokens.push(t) })),
        abnormalRe,
      );
      assert.equal(calls.length, 1, '已推半截内容再重试会造成前端重复，不得重试');
      assert.deepEqual(tokens, ['集合的表示方法有']);
      assertNoWorkersCall(calls);
    } finally { global.fetch = orig; }
  });
  it('额度用完不重试：直接报额度文案，主线路只调 1 次', async () => {
    const restore = stubFetchSequence([
      { status: 401, message: 'insufficient_quota' },
    ]);
    try {
      await assert.rejects(
        () => askStream(opts({ isBuiltinLine: true, onToken: () => {} })),
        (err) => err.message === BUILTIN_QUOTA_MESSAGE,
      );
      assert.equal(restore.calls.length, 1);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
});

// ---- 2026-12-11 GPT 审稿小修回归（第 1/3/4/5 项）----

describe('isTransientProviderError：GPT 审稿第 1 项分类回归', () => {
  it('408 算一时性', () => {
    const e = new Error('智谱请求失败：408（request timeout）');
    e.status = 408;
    assert.equal(isTransientProviderError(e), true);
  });
  it('429 正文 Too Many Requests＋code=insufficient_quota → 额度耗尽，不重试', () => {
    const e = new Error('OpenAI请求失败：429（Too Many Requests；code=insufficient_quota）');
    e.status = 429;
    e.providerCode = 'insufficient_quota';
    assert.equal(isQuotaExhaustedError(e), true);
    assert.equal(isTransientProviderError(e), false);
  });
  it('Gemini 每分钟配额（quotaIds 含 PerMinute）→ 一时性，不报额度', () => {
    const e = new Error('Gemini请求失败：429（You exceeded your current quota, please check your plan and billing details.）');
    e.status = 429;
    e.quotaIds = ['GenerateRequestsPerMinutePerProjectPerModel-FreeTier'];
    assert.equal(isQuotaExhaustedError(e), false);
    assert.equal(isTransientProviderError(e), true);
  });
  it('Gemini 每日配额（quotaIds 含 PerDay）→ 额度耗尽，不重试', () => {
    const e = new Error('Gemini请求失败：429（You exceeded your current quota, please check your plan and billing details.）');
    e.status = 429;
    e.quotaIds = ['GenerateRequestsPerDayPerProjectPerModel-FreeTier'];
    assert.equal(isQuotaExhaustedError(e), true);
    assert.equal(isTransientProviderError(e), false);
  });
  it('401 正文含 network error → 永久错，不落到网络词兜底', () => {
    const e = new Error('自定义接口请求失败：401（network error: invalid api key）');
    e.status = 401;
    assert.equal(isTransientProviderError(e), false);
  });
  it('fetch failed 但 cause 是证书过期 → 永久配置错，不重试', () => {
    const e = new TypeError('fetch failed');
    e.cause = Object.assign(new Error('certificate has expired'), { code: 'CERT_HAS_EXPIRED' });
    assert.equal(isTransientProviderError(e), false);
  });
  it('terminated＋cause.code=UND_ERR_SOCKET → 一时性（查错误码链，不只看 message）', () => {
    assert.equal(isTransientProviderError(terminatedErr()), true);
  });
  it('EAI_AGAIN（cause）→ 一时性；ENOTFOUND（cause）→ 多半地址写错，不重试', () => {
    const a = new Error('自定义接口地址解析失败，检查一下地址');
    a.cause = Object.assign(new Error('getaddrinfo EAI_AGAIN api.example.com'), { code: 'EAI_AGAIN' });
    assert.equal(isTransientProviderError(a), true);
    const b = new Error('自定义接口地址解析失败，检查一下地址');
    b.cause = Object.assign(new Error('getaddrinfo ENOTFOUND api.example.com'), { code: 'ENOTFOUND' });
    assert.equal(isTransientProviderError(b), false);
  });
  it('AbortError 主动取消 → 不重试（超时 TimeoutError 才重试）', () => {
    const e = new Error('The operation was aborted');
    e.name = 'AbortError';
    assert.equal(isTransientProviderError(e), false);
  });
});

describe('providerError：结构化字段（status／code／quotaIds／Retry-After）', () => {
  it('Retry-After 秒数 → retryAfterMs；message 格式不变', async () => {
    const res = {
      status: 429,
      headers: { get: (h) => (h === 'retry-after' ? '3' : null) },
      json: async () => ({ error: { message: 'slow down', code: 'rate_limit' } }),
    };
    const e = await providerError(res, '智谱');
    assert.equal(e.message, '智谱请求失败：429（slow down；code=rate_limit）');
    assert.equal(e.status, 429);
    assert.equal(e.providerCode, 'rate_limit');
    assert.equal(e.retryAfterMs, 3000);
  });
  it('Retry-After HTTP 日期 → retryAfterMs 约等于间隔', async () => {
    const when = new Date(Date.now() + 5000).toUTCString();
    const res = {
      status: 503,
      headers: { get: (h) => (h === 'retry-after' ? when : null) },
      json: async () => ({ error: { message: 'unavailable' } }),
    };
    const e = await providerError(res, 'DeepSeek');
    assert.ok(e.retryAfterMs > 3000 && e.retryAfterMs <= 5000, `retryAfterMs=${e.retryAfterMs}`);
  });
  it('Gemini details：quotaIds 与 RetryInfo.retryDelay 都保留', async () => {
    const res = {
      status: 429,
      headers: { get: () => null },
      json: async () => ({
        error: {
          code: 429,
          message: 'You exceeded your current quota',
          status: 'RESOURCE_EXHAUSTED',
          details: [
            { '@type': 'type.googleapis.com/google.rpc.QuotaFailure', violations: [{ quotaId: 'GenerateRequestsPerMinutePerProjectPerModel-FreeTier' }] },
            { '@type': 'type.googleapis.com/google.rpc.RetryInfo', retryDelay: '35s' },
          ],
        },
      }),
    };
    const e = await providerError(res, 'Gemini');
    assert.deepEqual(e.quotaIds, ['GenerateRequestsPerMinutePerProjectPerModel-FreeTier']);
    assert.equal(e.retryAfterMs, 35000);
    assert.equal(e.providerCode, '', 'Gemini 的数字 code 不当结构化错误码');
  });
});

describe('ask()：GPT 审稿第 1/4 项端到端回归', () => {
  it('429＋insufficient_quota 码 → 报额度文案，只调 1 次', async () => {
    const restore = stubFetchSequence([
      { status: 429, body: { error: { message: 'Too Many Requests', code: 'insufficient_quota' } } },
    ]);
    try {
      await assert.rejects(
        () => ask(opts({ isBuiltinLine: true })),
        (err) => err.message === BUILTIN_QUOTA_MESSAGE,
      );
      assert.equal(restore.calls.length, 1);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('Gemini 429 每分钟配额详情 → 重试成功，不误报额度用完', async () => {
    const restore = stubFetchSequence([
      {
        status: 429,
        body: {
          error: {
            code: 429,
            message: 'You exceeded your current quota, please check your plan and billing details.',
            status: 'RESOURCE_EXHAUSTED',
            details: [
              { '@type': 'type.googleapis.com/google.rpc.QuotaFailure', violations: [{ quotaId: 'GenerateRequestsPerMinutePerProjectPerModel-FreeTier' }] },
            ],
          },
        },
      },
      { json: { candidates: [{ content: { parts: [{ text: '集合的表示方法有列举法和描述法。' }] }, finishReason: 'STOP' }] } },
    ]);
    try {
      const r = await ask(opts({ model: 'gemini', modelName: 'gemini-2.0-flash', isBuiltinLine: true }));
      assert.equal(r.answer, '集合的表示方法有列举法和描述法。');
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('408 后重试成功', async () => {
    const restore = stubFetchSequence([
      { status: 408, message: 'request timeout' },
      { json: OK_JSON },
    ]);
    try {
      const r = await ask(opts({ isBuiltinLine: true }));
      assert.equal(r.answer, '集合的表示方法有列举法和描述法。');
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('自定义接口 DNS 一时性失败（EAI_AGAIN）→ 重试成功（真路径，cause 保留）', async () => {
    const dns = require('dns');
    const origLookup = dns.promises.lookup;
    let lookups = 0;
    dns.promises.lookup = async () => {
      lookups++;
      if (lookups === 1) throw Object.assign(new Error('getaddrinfo EAI_AGAIN api.example.com'), { code: 'EAI_AGAIN' });
      return [{ address: '93.184.216.34', family: 4 }];
    };
    const restore = stubFetchSequence([{ json: OK_JSON }]);
    try {
      const r = await ask(opts({
        model: 'custom', endpoint: 'https://api.example.com/v1', modelName: 'custom-model', isBuiltinLine: false,
      }));
      assert.equal(r.answer, '集合的表示方法有列举法和描述法。');
      assert.ok(lookups >= 2, `DNS 应重试，lookups=${lookups}`);
      assert.equal(restore.calls.length, 1, '第一次死在 DNS 解析，没发出 fetch');
      assertNoWorkersCall(restore.calls);
    } finally { restore(); dns.promises.lookup = origLookup; }
  });
  it('第一次 429、第二次额度耗尽 → 报额度文案，共 2 次，无第三次', async () => {
    const restore = stubFetchSequence([
      { status: 429, message: 'Too Many Requests' },
      { status: 401, message: 'insufficient_quota' },
    ]);
    try {
      await assert.rejects(
        () => ask(opts({ isBuiltinLine: true })),
        (err) => err.message === BUILTIN_QUOTA_MESSAGE,
      );
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('第一次 429、第二次 length 截断 → 报生成异常，共 2 次，无第三次', async () => {
    const restore = stubFetchSequence([
      { status: 429, message: 'Too Many Requests' },
      { json: { choices: [{ message: { content: '集合的表示方法有列举法和描述法。'.repeat(40) }, finish_reason: 'length' }] } },
    ]);
    try {
      await assert.rejects(() => ask(opts({ isBuiltinLine: true })), abnormalRe);
      assert.equal(restore.calls.length, 2);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('Retry-After 头被遵守：供应商说等多久就等多久（本文件默认退避已归零）', async () => {
    const restore = stubFetchSequence([
      { status: 429, message: 'Too Many Requests', headers: { 'retry-after': '0.3' } },
      { json: OK_JSON },
    ]);
    try {
      const t0 = Date.now();
      const r = await ask(opts({ isBuiltinLine: true }));
      const elapsed = Date.now() - t0;
      assert.equal(r.answer, '集合的表示方法有列举法和描述法。');
      assert.ok(elapsed >= 250, `应按 Retry-After 等约 300ms，实际 ${elapsed}ms`);
      assert.equal(restore.calls.length, 2);
    } finally { restore(); }
  });
  it('Retry-After 超过剩余总预算 → 直接报生成异常，只调 1 次', async () => {
    const restore = stubFetchSequence([
      { status: 429, message: 'Too Many Requests', headers: { 'retry-after': '30' } },
      { json: OK_JSON },
    ]);
    try {
      await assert.rejects(
        () => ask(opts({ isBuiltinLine: true, deadlineAt: Date.now() + 500 })),
        abnormalRe,
      );
      assert.equal(restore.calls.length, 1, '等待超过剩余预算就结束，不再重试');
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
});

describe('callMainLineWithRetry：共同 deadline 与退避时序（GPT 审稿第 3/5 项）', () => {
  const err429 = () => {
    const e = new Error('智谱请求失败：429（Too Many Requests）');
    e.status = 429;
    return e;
  };
  it('契约错误只调 1 次且错误码保留', async () => {
    let calls = 0;
    const contract = Object.assign(new Error('契约错'), { code: 'validate_contract' });
    await assert.rejects(
      () => callMainLineWithRetry(async () => { calls++; throw contract; }),
      (err) => err.code === 'validate_contract',
    );
    assert.equal(calls, 1);
  });
  it('deadline 已耗尽 → 报生成异常，0 次调用', async () => {
    let calls = 0;
    await assert.rejects(
      () => callMainLineWithRetry(async () => { calls++; return 'ok'; }, { deadlineAt: Date.now() - 1 }),
      abnormalRe,
    );
    assert.equal(calls, 0);
  });
  it('退避时序：1999ms 时仍只调 1 次，2000ms 后才第二次（模拟时钟）', async (t) => {
    MAINLINE_RETRY_CONFIG.delayMs = 2000;
    t.mock.timers.enable({ apis: ['setTimeout'] });
    try {
      let calls = 0;
      const p = callMainLineWithRetry(async () => {
        calls++;
        if (calls === 1) throw err429();
        return 'ok';
      });
      // 让第一次失败落进退避 sleep（微任务冲刷，setImmediate 未被模拟）
      await new Promise((r) => setImmediate(r));
      assert.equal(calls, 1);
      t.mock.timers.tick(1999);
      await new Promise((r) => setImmediate(r));
      assert.equal(calls, 1, '1999ms 时不得提前重试');
      t.mock.timers.tick(1);
      assert.equal(await p, 'ok');
      assert.equal(calls, 2);
    } finally {
      t.mock.timers.reset();
      MAINLINE_RETRY_CONFIG.delayMs = 0;
    }
  });
  it('小总预算＋挂起的尝试 → 预算内报生成异常，不拖满单次上限', async () => {
    let calls = 0;
    // 不用 AbortSignal.timeout 模拟挂起：它的定时器是 unref 的、不保活事件
    // 循环，CI（Node 22）里尝试 Promise 还挂着循环就空转退出，整文件后续
    // 测试被 cancelledByParent。用 ref'd setTimeout 抛同名 TimeoutError。
    const hang = (timeoutMs) => new Promise((_, reject) => {
      calls++;
      setTimeout(() => reject(new DOMException('The operation timed out.', 'TimeoutError')), timeoutMs);
    });
    const t0 = Date.now();
    await assert.rejects(
      () => callMainLineWithRetry(hang, { deadlineAt: Date.now() + 300, attemptCapMs: 60000 }),
      abnormalRe,
    );
    const elapsed = Date.now() - t0;
    assert.equal(calls, 1, '第一次已耗尽预算，不再开第二次');
    assert.ok(elapsed < 3000, `应在约 300ms 预算内返回，实际 ${elapsed}ms`);
  });
  it('快 429＋第二次挂起 → 第二次被剩余预算封顶', async () => {
    let calls = 0;
    const attempt = (timeoutMs) => {
      calls++;
      if (calls === 1) return Promise.reject(err429());
      // 同上：ref'd setTimeout 模拟挂起超时，不用 unref 的 AbortSignal.timeout。
      return new Promise((_, reject) => {
        setTimeout(() => reject(new DOMException('The operation timed out.', 'TimeoutError')), timeoutMs);
      });
    };
    const t0 = Date.now();
    await assert.rejects(
      () => callMainLineWithRetry(attempt, { deadlineAt: Date.now() + 400, attemptCapMs: 60000 }),
      abnormalRe,
    );
    const elapsed = Date.now() - t0;
    assert.equal(calls, 2);
    assert.ok(elapsed < 3000, `第二次应被剩余预算封顶（约 400ms），实际 ${elapsed}ms`);
  });
});

describe('askStream()：GPT 审稿第 2/5 项守卫回归', () => {
  it('首词前 terminated＋UND_ERR_SOCKET → 重试成功', async () => {
    const orig = global.fetch;
    const calls = [];
    let n = 0;
    global.fetch = async (url) => {
      calls.push(String(url));
      n++;
      if (n === 1) return mockSseResFailBeforeToken(terminatedErr());
      return mockSseRes(OK_SSE);
    };
    try {
      const tokens = [];
      const r = await askStream(opts({ isBuiltinLine: true, onToken: (t) => tokens.push(t) }));
      assert.equal(r.answer, '集合的表示方法有列举法和描述法。');
      assert.equal(tokens.join(''), '集合的表示方法有列举法和描述法。');
      assert.equal(calls.length, 2);
      assertNoWorkersCall(calls);
    } finally { global.fetch = orig; }
  });
  it('收到词后 terminated＋UND_ERR_SOCKET → 不重试', async () => {
    const orig = global.fetch;
    const calls = [];
    global.fetch = async (url) => {
      calls.push(String(url));
      return mockSseResFailMidway(sse({ choices: [{ delta: { content: '集合的表示方法有' } }] }), terminatedErr());
    };
    try {
      await assert.rejects(
        () => askStream(opts({ isBuiltinLine: true, onToken: () => {} })),
        abnormalRe,
      );
      assert.equal(calls.length, 1);
      assertNoWorkersCall(calls);
    } finally { global.fetch = orig; }
  });
  it('找词缓冲后失败 → 不重试（缓冲词未推前端也算已攒词）', async () => {
    const orig = global.fetch;
    const calls = [];
    global.fetch = async (url) => {
      calls.push(String(url));
      return mockSseResFailMidway(sse({ choices: [{ delta: { content: 'apple' } }] }));
    };
    try {
      const tokens = [];
      await assert.rejects(
        () => askStream(opts({
          question: '请从英语练习册中找单词，列出你找到的单词',
          isBuiltinLine: true,
          onToken: (t) => tokens.push(t),
        })),
        abnormalRe,
      );
      assert.equal(calls.length, 1, '找词缓冲已攒词，重试会重复/错位，不得重试');
      assert.deepEqual(tokens, [], '找词题终检前不推词');
      assertNoWorkersCall(calls);
    } finally { global.fetch = orig; }
  });
  it('图示碎片后失败 → 不重试', async () => {
    const orig = global.fetch;
    const calls = [];
    global.fetch = async (url) => {
      calls.push(String(url));
      return mockSseResFailMidway(sse({ choices: [{ delta: { content: '```physics-diagram\n{"version":1,' } }] }));
    };
    try {
      await assert.rejects(
        () => askStream(opts({
          question: '斜面上的物体受力分析，摩擦力方向如何？',
          isBuiltinLine: true,
          onToken: () => {},
        })),
        abnormalRe,
      );
      assert.equal(calls.length, 1, '图示碎片已攒进 answer，不得重试');
      assertNoWorkersCall(calls);
    } finally { global.fetch = orig; }
  });

  // 新闻模式桩：搜索走 web_search URL，聊天走 SSE JSON 条目。
  const newsStub = (chatSequence) => {
    const orig = global.fetch;
    const calls = { search: 0, chat: 0, urls: [] };
    let i = 0;
    global.fetch = async (url) => {
      const u = String(url);
      calls.urls.push(u);
      if (u.includes('web_search')) {
        calls.search++;
        return {
          ok: true, status: 200, headers: { get: () => null },
          json: async () => ({
            search_result: [
              { title: '早安新闻早班车', content: '央行：大额存单起点调整，个人不低于10万元。会议于上午9点召开。', link: 'https://example.com/a', publish_date: `${todayISO()}T08:00:00+08:00` },
              { title: '每日资讯简报', content: '本地地铁新线开通试运营，首班车6点发车。', link: 'https://example.com/b', publish_date: `${todayISO()}T07:00:00+08:00` },
            ],
          }),
        };
      }
      calls.chat++;
      const r = chatSequence[Math.min(i++, chatSequence.length - 1)];
      if (r.status) return { ok: false, status: r.status, headers: { get: () => null }, json: async () => ({ error: { message: r.message || '' } }) };
      return r.res;
    };
    const restore = () => { global.fetch = orig; };
    restore.calls = calls;
    return restore;
  };
  const NEWS_ITEMS_JSON = JSON.stringify({
    items: [
      { title: '央行调整大额存单起点', time: '上午9点', summary: '个人不低于10万元。', source: '早安新闻早班车', date: todayISO() },
      { title: '地铁新线开通试运营', time: '', summary: '首班车6点发车。', source: '每日资讯简报', date: todayISO() },
    ],
  });
  const newsOpts = (extra) => opts({
    question: '今日新闻', webSearch: true, searchKey: 'k', searchProvider: 'zhipu',
    isBuiltinLine: true, ...extra,
  });

  it('新闻 partial 已推后失败 → 不重试', async () => {
    const firstItem = `{"items": [${JSON.stringify({ title: '央行调整大额存单起点', time: '上午9点', summary: '个人不低于10万元。', source: '早安新闻早班车', date: todayISO() })},`;
    const restore = newsStub([
      { res: mockSseResFailMidway(sse({ choices: [{ delta: { content: firstItem } }] }), terminatedErr()) },
    ]);
    try {
      const partials = [];
      await assert.rejects(
        () => askStream(newsOpts({ onToken: () => {}, onPartial: (p) => partials.push(p) })),
        abnormalRe,
      );
      assert.equal(restore.calls.search, 1);
      assert.equal(restore.calls.chat, 1, '新闻 partial 已推前端，不得重试');
      assert.ok(partials.length >= 1, '应已推过至少一条 partial');
      assertNoWorkersCall(restore.calls.urls);
    } finally { restore(); }
  });
  it('新闻首词前 429 → 重试成功，新闻答案保留，搜索只调 1 次', async () => {
    const restore = newsStub([
      { status: 429, message: 'Too Many Requests' },
      {
        res: mockSseRes([
          sse({ choices: [{ delta: { content: NEWS_ITEMS_JSON } }] }),
          sse({ choices: [{ delta: {}, finish_reason: 'stop' }] }),
          'data: [DONE]\n\n',
        ]),
      },
    ]);
    try {
      const partials = [];
      const r = await askStream(newsOpts({ onToken: () => {}, onPartial: (p) => partials.push(p) }));
      assert.match(r.answer, /央行调整大额存单起点/);
      assert.match(r.answer, /地铁新线开通试运营/);
      assert.equal(restore.calls.search, 1, '重试只重问模型，不重搜');
      assert.equal(restore.calls.chat, 2);
      assertNoWorkersCall(restore.calls.urls);
    } finally { restore(); }
  });
});
