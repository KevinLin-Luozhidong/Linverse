// 主线路重试（2026-12-11 用户令“等一会再让智谱答”，分支 fix/remove-workers-fallback）：
// 主模型一时性失败（429 限流／5xx／网络抖动）等 2 秒重试 1 次，总共最多试 2 次；
// 额度用完、length 截断不重试；Workers 保持断开，一次也不请求。
// 全部桩掉外部接口，不出网。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { ask, askStream, _test } = require('../src/ai/providers.js');
const { ABNORMAL_ANSWER_MESSAGE, BUILTIN_QUOTA_MESSAGE, WORKERS_AI_URL, isTransientProviderError, MAINLINE_RETRY_CONFIG } = _test;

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
//（上游错回包）或 { json }（成功回包）或 { sse }（流式成功回包）。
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
    if (r.status) return { ok: false, status: r.status, headers: { get: () => null }, json: async () => ({ error: { message: r.message || '' } }) };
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

// 流中途断网的桩体：先推一个词，随后 read() 直接抛网络错。
function mockSseResFailMidway(firstChunk) {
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
            throw new TypeError('fetch failed');
          },
          releaseLock() {},
        };
      },
    },
  };
}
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
