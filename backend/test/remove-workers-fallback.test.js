// 拆 Workers AI 备用链路回归（2026-12-11，分支 fix/remove-workers-fallback）：
// 主模型失败／额度用完／答案异常时不再请求 Workers，直接报用户可见提示。
// 全部桩掉外部接口，不出网；断言 Workers 地址 ai.kevinlin.us.ci 一次也没被请求。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { ask, askStream, _test } = require('../src/ai/providers.js');
const { ABNORMAL_ANSWER_MESSAGE, BUILTIN_QUOTA_MESSAGE, USER_QUOTA_MESSAGE, WORKERS_AI_URL, isQuotaExhaustedError, sanitizeHistory, MAINLINE_RETRY_CONFIG } = _test;

// 主线路重试（2026-12-11 用户令“等一会再让智谱答”）：一时性失败重试 1 次。
// 测试里退避归零（只验次数，不等 2 秒）；本文件与 mainline-retry.test.js 各跑
// 在独立进程，改这里不影响其他文件。
MAINLINE_RETRY_CONFIG.delayMs = 0;

const WORKERS_HOST = 'ai.kevinlin.us.ci';
const WORKERS_ORIGIN = new URL(WORKERS_AI_URL).origin;
const WORKERS_OK = {
  response: {
    response: '备用答案',
    choices: [{ message: { content: '备用答案' }, finish_reason: 'stop' }],
  },
};
const assertNoWorkersCall = (calls) => {
  // 按实际配置的 Workers 地址断言零调用（不只写死域名：WORKERS_AI_URL 可被环境变量覆盖）。
  assert.ok(!calls.some((u) => String(u).startsWith(WORKERS_ORIGIN)), `不得请求配置的 Workers 地址 ${WORKERS_ORIGIN}`);
  assert.ok(!calls.some((u) => u.includes(WORKERS_HOST)), 'Workers 地址不得被请求');
};
const abnormalRe = new RegExp(ABNORMAL_ANSWER_MESSAGE.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));

// 按 URL 分发桩 fetch：Workers 线正常回答案；其余按 mainJson / streamChunks 回主线路结果。
// restore.calls 记下所有请求 URL。
function stubFetch(mainJson, streamChunks) {
  const orig = global.fetch;
  const calls = [];
  global.fetch = async (url) => {
    calls.push(String(url));
    const u = String(url);
    if (u.includes(WORKERS_HOST)) {
      return { ok: true, status: 200, headers: { get: () => null }, json: async () => WORKERS_OK };
    }
    if (streamChunks) return mockSseRes(streamChunks);
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => mainJson };
  };
  const restore = () => { global.fetch = orig; };
  restore.calls = calls;
  return restore;
}

// 桩 fetch：主线路固定报上游错（status＋message），Workers 线正常回答案。
function stubFetchError(status, message) {
  const orig = global.fetch;
  const calls = [];
  global.fetch = async (url) => {
    calls.push(String(url));
    if (String(url).includes(WORKERS_HOST)) {
      return { ok: true, status: 200, headers: { get: () => null }, json: async () => WORKERS_OK };
    }
    return { ok: false, status, json: async () => ({ error: { message } }) };
  };
  const restore = () => { global.fetch = orig; };
  restore.calls = calls;
  return restore;
}

// 模拟上游 SSE 响应体：按给定字节块逐个返回。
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
const sse = (obj) => `data: ${JSON.stringify(obj)}\n\n`;
const deepseekOpts = (extra) => ({
  model: 'deepseek', question: '集合有哪些表示方法？', aiKey: 'k',
  modelName: 'deepseek-flash', historyMsgs: [], ...extra,
});

describe('isQuotaExhaustedError：只认 402 或含余额／额度／quota 字样的上游错', () => {
  it('402 认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error('智谱请求失败：402（余额不足）')), true);
  });
  it('401＋余额不足字样认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error('自定义接口请求失败：401（余额不足）')), true);
  });
  it('quota exceeded 认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error('自定义接口请求失败：401（quota exceeded）')), true);
  });
  it('insufficient_quota 认作额度用完（401 下靠词认，不能只靠 402）', () => {
    assert.equal(isQuotaExhaustedError(new Error('自定义接口请求失败：401（insufficient_quota）')), true);
  });
  it('纯 402、无正文也认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error('智谱请求失败：402')), true);
  });
  it('429＋“Quota exceeded: requests per minute”是限流，不认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error('自定义接口请求失败：429（Quota exceeded: requests per minute）')), false);
  });
  it('429＋计费额度信号（You exceeded your current quota）认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error('自定义接口请求失败：429（You exceeded your current quota；code=insufficient_quota）')), true);
  });
  it('倒序词形 “You exceeded your current quota” 认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error('自定义接口请求失败：401（You exceeded your current quota）')), true);
  });
  it('401 但只是 Key 无效不认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error('自定义接口请求失败：401（invalid api key）')), false);
  });
  it('429 限流不认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error('智谱请求失败：429（请求过于频繁）')), false);
  });
  it('生成异常文案本身不认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error(ABNORMAL_ANSWER_MESSAGE)), false);
  });
  it('空错不认作额度用完', () => {
    assert.equal(isQuotaExhaustedError(new Error()), false);
    assert.equal(isQuotaExhaustedError(null), false);
  });
});

describe('ask()：主模型失败直接报用户可见提示，不再切 Workers', () => {
  it('内置线路 401 额度用完 → 报内置额度文案', async () => {
    const restore = stubFetchError(401, 'quota exceeded');
    try {
      await assert.rejects(
        () => ask(deepseekOpts({ isBuiltinLine: true })),
        (err) => err.message === BUILTIN_QUOTA_MESSAGE,
      );
      assertNoWorkersCall(restore.calls);
      // 无搜索的 provider 用例：只请求预期主线路一次（失败不重试、不切备用）。
      assert.equal(restore.calls.length, 1);
      assert.ok(restore.calls[0].includes('api.deepseek.com/chat/completions'));
    } finally { restore(); }
  });
  it('用户线路 401 额度用完 → 报用户额度文案', async () => {
    const restore = stubFetchError(401, '余额不足');
    try {
      await assert.rejects(
        () => ask(deepseekOpts({ isBuiltinLine: false })),
        (err) => err.message === USER_QUOTA_MESSAGE,
      );
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('主模型 500 非额度失败 → 统一报生成异常（2026-12-11 GPT 审稿第 3 项），不切 Workers', async () => {
    const restore = stubFetchError(500, 'internal error');
    try {
      await assert.rejects(
        () => ask(deepseekOpts({ isBuiltinLine: true })),
        (err) => err.message === ABNORMAL_ANSWER_MESSAGE,
      );
      assertNoWorkersCall(restore.calls);
      // 500 一时性失败：重试 1 次（共 2 次），再报生成异常。
      assert.equal(restore.calls.length, 2);
      assert.ok(restore.calls[0].includes('api.deepseek.com/chat/completions'));
    } finally { restore(); }
  });
  it('error.code 是 insufficient_quota、正文倒序 → 报额度文案（providerErrorText 保留 code）', async () => {
    const origFetch = global.fetch;
    const calls = [];
    global.fetch = async (url) => {
      calls.push(String(url));
      if (String(url).includes(WORKERS_HOST)) {
        return { ok: true, status: 200, headers: { get: () => null }, json: async () => WORKERS_OK };
      }
      return { ok: false, status: 401, json: async () => ({ error: { message: 'You exceeded your current quota', code: 'insufficient_quota' } }) };
    };
    try {
      await assert.rejects(
        () => ask(deepseekOpts({ isBuiltinLine: true })),
        (err) => err.message === BUILTIN_QUOTA_MESSAGE,
      );
      assertNoWorkersCall(calls);
    } finally { global.fetch = origFetch; }
  });
  it('429＋“Quota exceeded: requests per minute”是限流 → 报生成异常，不是额度文案', async () => {
    const restore = stubFetchError(429, 'Quota exceeded: requests per minute');
    try {
      await assert.rejects(
        () => ask(deepseekOpts({ isBuiltinLine: true })),
        (err) => err.message === ABNORMAL_ANSWER_MESSAGE,
      );
      assertNoWorkersCall(restore.calls);
      // 限流重试 1 次（共 2 次），两次都 429 才报生成异常。
      assert.equal(restore.calls.length, 2);
    } finally { restore(); }
  });
  it('主模型 length 截断 → 报“本次回答生成异常，请重试”', async () => {
    const restore = stubFetch({
      choices: [{ message: { content: '集合的表示方法有列举法和描述法。'.repeat(40) }, finish_reason: 'length' }],
    });
    try {
      await assert.rejects(() => ask(deepseekOpts({ isBuiltinLine: true })), abnormalRe);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
});

describe('askStream()：主模型失败直接报用户可见提示，不再切 Workers', () => {
  it('内置线路 401 额度用完 → 报内置额度文案，不调 onReset', async () => {
    const restore = stubFetchError(401, 'quota exceeded');
    try {
      let resets = 0;
      await assert.rejects(
        () => askStream(deepseekOpts({ isBuiltinLine: true, onToken: () => {}, onReset: () => { resets += 1; } })),
        (err) => err.message === BUILTIN_QUOTA_MESSAGE,
      );
      assert.equal(resets, 0, '不再切备用，onReset 不得被调');
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('主模型流式 length 截断 → 报生成异常，不调 onReset、不调 Workers', async () => {
    const chunks = [
      sse({ choices: [{ delta: { content: '集合的表示方法有列举法和描述法。' } }] }),
      sse({ choices: [{ delta: {}, finish_reason: 'length' }] }),
      'data: [DONE]\n\n',
    ];
    const restore = stubFetch(null, chunks);
    try {
      let resets = 0;
      await assert.rejects(
        () => askStream(deepseekOpts({ isBuiltinLine: true, onToken: () => {}, onReset: () => { resets += 1; } })),
        abnormalRe,
      );
      assert.equal(resets, 0, '不再切备用，onReset 不得被调');
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('主模型流式 500 非额度失败 → 统一报生成异常，不调 onReset、不调 Workers', async () => {
    const restore = stubFetchError(500, 'internal error');
    try {
      let resets = 0;
      await assert.rejects(
        () => askStream(deepseekOpts({ isBuiltinLine: true, onToken: () => {}, onReset: () => { resets += 1; } })),
        (err) => err.message === ABNORMAL_ANSWER_MESSAGE,
      );
      assert.equal(resets, 0, '不再切备用，onReset 不得被调');
      assertNoWorkersCall(restore.calls);
      // 500 一时性失败：重试 1 次（共 2 次），再报生成异常。
      assert.equal(restore.calls.length, 2);
    } finally { restore(); }
  });
});

describe('sanitizeHistory：生成异常／额度提示不进送模历史（2026-12-11 GPT 审稿第 3 项）', () => {
  const history = [
    { role: 'user', content: '集合有哪些表示方法？' },
    { role: 'assistant', content: ABNORMAL_ANSWER_MESSAGE },
    { role: 'user', content: '那列举法呢？' },
    { role: 'assistant', content: BUILTIN_QUOTA_MESSAGE },
    { role: 'assistant', content: USER_QUOTA_MESSAGE },
    { role: 'assistant', content: '列举法是把集合中的元素一一列举出来。' },
  ];
  it('三句提示都被排除，正常问答与用户问题保留', () => {
    const out = sanitizeHistory(history);
    assert.deepEqual(out.map((m) => m.content), [
      '集合有哪些表示方法？',
      '那列举法呢？',
      '列举法是把集合中的元素一一列举出来。',
    ]);
  });
  it('提示前后带空白也排除（trim 后精确匹配）', () => {
    const out = sanitizeHistory([
      { role: 'assistant', content: `  ${BUILTIN_QUOTA_MESSAGE}\n` },
      { role: 'assistant', content: '正常答案。' },
    ]);
    assert.deepEqual(out.map((m) => m.content), ['正常答案。']);
  });
});

describe('Q13 找词：主模型编词仍干净拒答，不走 Workers', () => {
  // 主线路原题面须含“找词”才命中找词门（main 上 isWordFindQuestion 只认“找词”等词）；
  // 模型编出三个词，但 sentSources 里没有单词矩阵，逐字核对不到 → 干净拒答。
  const Q13 = '请从英语练习册的单词矩阵中找词，列出你找到的词';
  const FABRICATED = '找到的单词有：apple、banana、orange。';
  const REFUSAL_NO_IMAGE = '我没有收到对应图片，现有材料只有图片描述，不能确认图片中的词。请告诉我是哪个册次、哪一页，或上传对应图片，我再帮你逐字定位。';
  it('ask()：编词 → 干净拒答，Workers 一次也没请求', async () => {
    const restore = stubFetch({
      choices: [{ message: { content: FABRICATED }, finish_reason: 'stop' }],
    });
    try {
      const r = await ask({
        model: 'deepseek', question: Q13, aiKey: 'k', modelName: 'deepseek-flash',
        historyMsgs: [], sentSources: [], isBuiltinLine: true,
      });
      assert.equal(r.answer, REFUSAL_NO_IMAGE);
      assert.equal(r.fallback, false);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('askStream()：编词 → 干净拒答，不调 onReset、不调 Workers', async () => {
    const chunks = [
      sse({ choices: [{ delta: { content: FABRICATED } }] }),
      sse({ choices: [{ delta: {}, finish_reason: 'stop' }] }),
      'data: [DONE]\n\n',
    ];
    const restore = stubFetch(null, chunks);
    try {
      let resets = 0;
      const tokens = [];
      const r = await askStream({
        model: 'deepseek', question: Q13, aiKey: 'k', modelName: 'deepseek-flash',
        historyMsgs: [], sentSources: [], isBuiltinLine: true,
        onToken: (t) => tokens.push(t), onReset: () => { resets += 1; },
      });
      assert.equal(r.answer, REFUSAL_NO_IMAGE);
      assert.equal(r.fallback, false);
      assert.equal(resets, 0, '拒答不调 onReset');
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
});

describe('Q17 循环续写：主模型循环续写至截断 → 生成异常，不再由备用恢复', () => {
  // 循环续写形状：同一句反复写到 1024 tokens 上限被截断（finish_reason=length）。
  const CYCLIC = '集合的表示方法有列举法和描述法。列举法是把集合中的元素一一列举出来。描述法是用集合所含元素的共同特征表示集合。'.repeat(30);
  it('ask()：循环续写＋length → 报生成异常，Workers 一次也没请求', async () => {
    const restore = stubFetch({
      choices: [{ message: { content: CYCLIC }, finish_reason: 'length' }],
    });
    try {
      await assert.rejects(() => ask(deepseekOpts({ isBuiltinLine: true })), abnormalRe);
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
  it('askStream()：循环续写＋length → 报生成异常，不调 onReset、不调 Workers', async () => {
    const chunks = [
      sse({ choices: [{ delta: { content: CYCLIC.slice(0, 400) } }] }),
      sse({ choices: [{ delta: { content: CYCLIC.slice(400, 800) } }] }),
      sse({ choices: [{ delta: {}, finish_reason: 'length' }] }),
      'data: [DONE]\n\n',
    ];
    const restore = stubFetch(null, chunks);
    try {
      let resets = 0;
      await assert.rejects(
        () => askStream(deepseekOpts({ isBuiltinLine: true, onToken: () => {}, onReset: () => { resets += 1; } })),
        abnormalRe,
      );
      assert.equal(resets, 0, '不再切备用，onReset 不得被调');
      assertNoWorkersCall(restore.calls);
    } finally { restore(); }
  });
});
