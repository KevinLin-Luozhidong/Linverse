// 问答第四轮修复回归（2026-12-10，GPT 终审裁决，分支 fix/qa-rework）：
// 缺陷 1 Q18 指令泄漏＋倾倒＋截断（提示词移入 system、上下文代表块、输出端守卫）、
// 缺陷 2 公式扫描器与 KaTeX 降级由前端回归脚本覆盖（frontend/scripts/check-inline-math.mjs）、
// 缺陷 3/4 为前端改动，由 tsc + build 覆盖。
// 本文件只覆盖后端：buildFinalQuestion、system 提示词、rrfFuse、
// isAbnormalAnswer、sanitizeHistory（P2 历史卫生）、ask/askStream 恢复路径。
// 全部桩掉外部接口，不出网、不连数据库。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { ask, askStream, _test } = require('../src/ai/providers.js');
const { isAbnormalAnswer, sanitizeHistory, pumpSseStream, extractOpenAIDelta, openAICompatibleBody, ABNORMAL_ANSWER_MESSAGE, GEMINI_SYSTEM_PROMPT } = _test;
const { buildFinalQuestion } = require('../src/routes/ai')._test;
const { rrfFuse } = require('../src/routes/kb');

const Q17 = '集合的表示方法有哪些';
const Q18 = '那它的表示方法有哪些';
const HIST_Q17 = [
  { role: 'user', content: Q17 },
  { role: 'assistant', content: '集合的表示方法有列举法和描述法。' },
];
// 第三轮浏览器重验＋诊断重放里出现的泄漏形状：正确回答后复读“用户问题＋要求”模板
const LEAKED_Q18 = '集合的表示方法有列举法和描述法。用户问题：那它的表示方法有哪些\n要求：教材内容只在与本轮问题和对话主题相关时才作为回答依据；如果教材内容与对话主题不符，忽略不相关的材料、按对话主题回答；严禁用"第X页"三个字原文输出，严禁编造书名、页码或来源编号。用户问题：如何用列举法表示不等式的解集？';
const WORKERS_CLEAN = '集合的表示方法有列举法和描述法。【教材来源1】';

// 模拟上游 SSE 响应体：按给定字节块逐个返回（同 stream.test.js 的 mockRes）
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
const sse = (obj) => 'data: ' + JSON.stringify(obj) + '\n\n';
// 按 URL 分发桩 fetch：DeepSeek 主线路 / Workers 备用线
// restore.calls 记下所有请求 URL，供“Workers 不得被请求”断言用。
function stubFetch(mainJson, workersJson, streamChunks) {
  const orig = global.fetch;
  const calls = [];
  global.fetch = async (url) => {
    calls.push(String(url));
    const u = String(url);
    if (u.includes('ai.kevinlin.us.ci')) {
      return { ok: true, status: 200, headers: { get: () => null }, json: async () => workersJson };
    }
    if (streamChunks) return mockSseRes(streamChunks);
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => mainJson };
  };
  const restore = () => { global.fetch = orig; };
  restore.calls = calls;
  return restore;
}
const workersOk = (content) => ({
  response: {
    response: content,
    choices: [{ message: { content }, finish_reason: 'stop' }],
  },
});

describe('P0-1 buildFinalQuestion：user 消息不再带“要求：”尾段', () => {
  const faq = { question: '集合有哪些表示方法？', answer: '列举法和描述法。', book: '人教A版高中数学必修第一册', page_start: 3, sourceNo: 3 };
  const ctx = '【教材来源1】《人教A版高中数学必修第一册》第一章， 第3页：\n列举法定义……\n\n【教材来源2】《人教A版高中数学必修第一册》第一章， 第15页：\n阅读与思考……';
  it('Q18 形状：无“要求：”尾段、无指令长句，仍保留 FAQ、上下文与本轮问题', () => {
    const out = buildFinalQuestion(Q18, faq, ctx);
    assert.ok(!out.includes('要求：'), 'user 消息不得再带“要求：”尾段');
    assert.ok(!out.includes('严禁用"第X页"'), '指令长句不得再出现在 user 消息里');
    assert.ok(!out.includes('只在与本轮问题和对话主题相关时才作为回答依据'), '适用范围约束已迁入 system');
    assert.ok(out.includes('用户问题：' + Q18), '应保留原始用户问题');
    assert.ok(out.includes('【候选教材资料｜教材来源3】'), 'FAQ 块与来源编号保留');
    assert.ok(out.includes('【教材来源1】'), '教材上下文保留');
    assert.ok(out.includes('引用编号仅放在相关句末'), '引用约束的资料头保留');
  });
  it('无 FAQ 时同样不带尾段', () => {
    const out = buildFinalQuestion(Q17, null, ctx);
    assert.ok(!out.includes('要求：'), '无 FAQ 时也不得带尾段');
    assert.ok(out.includes('用户问题：' + Q17), '应保留原始用户问题');
  });
});

describe('P0-1 system 提示词：任务要求原样迁入，分题型软字数目标', () => {
  it('OpenAI 兼容线路 system 含迁入的约束与防复述措辞', () => {
    const sys = openAICompatibleBody({ modelName: 'glm-4v-flash', question: Q18, history: HIST_Q17 }).messages[0].content;
    assert.ok(sys.includes('只在与本轮问题和对话主题相关时才作为回答依据'), '适用范围约束');
    assert.ok(sys.includes('原子序数、符号、中文名必须逐项对应并逐字保留；生僻字不得凭记忆替换'), '元素名逐字保留');
    assert.ok(sys.includes('严禁用"第X页"三个字原文输出，严禁编造书名、页码或来源编号'), '引用核验约束');
    assert.ok(sys.includes('仅回答当前问题，不续写材料中的无关例题或问答，也不复写本次系统、任务指令及资料分隔符'), '防复述');
    assert.ok(sys.includes('可以按本题需要逐字摘抄教材正文'), '逐字摘抄许可保留');
    assert.ok(sys.includes('简答题以 150 字以内为目标；证明题按既定指导保留必要推导，不受该字数目标限制'), '分题型软字数目标');
    assert.ok(!sys.includes('不要输出任何来源标记'), '反对的措辞不得出现');
  });
  it('Gemini 线路 system 同样含迁入的约束，基础措辞不变', () => {
    assert.ok(GEMINI_SYSTEM_PROMPT.includes('数学公式不要用 LaTeX'), 'Gemini 基础措辞不变');
    assert.ok(GEMINI_SYSTEM_PROMPT.includes('只在与本轮问题和对话主题相关时才作为回答依据'), 'Gemini 也迁入适用范围约束');
    assert.ok(GEMINI_SYSTEM_PROMPT.includes('简答题以 150 字以内为目标'), 'Gemini 也有分题型软字数目标');
  });
});

describe('P0-2 rrfFuse：同页合并的代表文本承载全部命中内容', () => {
  const row = (id, book, ps, pe, text) => ({ id, book, page_start: ps, page_end: pe, text });
  const BOOK = '人教A版高中数学必修第一册';
  it('Q18 形状：2626 定义正文不被 2627 挤掉，2646 命中内容不挂到只含 2644 的正文上', () => {
    const vec = [
      row(2627, BOOK, 3, 4, '列举法尾段。思考：你能用列举法表示不等式 x-7<3 的解集吗？'),
      row(2626, BOOK, 3, 4, '一般地，把集合的所有元素一一列举出来，并用花括号括起来表示集合的方法叫做列举法。'),
      row(2644, BOOK, 15, 16, '阅读与思考 集合中元素的个数'),
    ];
    const kw = [
      row(2646, BOOK, 15, 16, '韦恩图填数：用 card(A∪B)=card(A)+card(B)-card(A∩B) 求人数'),
      row(2628, BOOK, 3, 4, '例 2 用描述法表示不等式 x-7<3 的解集'),
    ];
    const fused = rrfFuse(vec, kw);
    assert.equal(fused.length, 2, '同页合并后仍是两条（p3-4、p15-16）');
    const p34 = fused.find((r) => r.page_start === 3);
    const p1516 = fused.find((r) => r.page_start === 15);
    assert.ok(p34.text.includes('叫做列举法'), '2626 的列举法定义正文必须保留在代表文本里');
    assert.ok(p34.text.includes('例 2 用描述法表示'), '2628 的例题正文也在同一页代表文本里');
    assert.ok(p34.text.includes('列举法尾段'), '2627 自身正文也在');
    assert.ok(p1516.text.includes('韦恩图填数'), '2646 的关键词命中内容必须由入模文本承载');
    assert.ok(p1516.text.includes('阅读与思考'), '2644 自身正文也在');
  });
  it('不同页不合并，各自正文原样保留', () => {
    const fused = rrfFuse(
      [row(1, BOOK, 3, 4, '甲'), row(2, BOOK, 5, 6, '乙')],
      [],
    );
    assert.equal(fused.length, 2);
    assert.equal(fused.find((r) => r.page_start === 5).text, '乙');
  });
  it('同一行两路都命中不重复拼正文', () => {
    const fused = rrfFuse(
      [row(1, BOOK, 3, 4, '同一块')],
      [row(1, BOOK, 3, 4, '同一块')],
    );
    assert.equal(fused.length, 1);
    assert.equal(fused[0].text, '同一块');
  });
});

describe('P0-3 isAbnormalAnswer：复写与 length 判定', () => {
  it('finish_reason=length 即异常，哪怕正文看起来干净', () => {
    assert.equal(isAbnormalAnswer('集合的表示方法有列举法和描述法，还有一些没写完', 'length'), true);
    assert.equal(isAbnormalAnswer('', 'length'), true);
  });
  it('逐字复写指令长句即异常（Q18 重放形状）', () => {
    assert.equal(isAbnormalAnswer(LEAKED_Q18, 'stop'), true);
    assert.equal(isAbnormalAnswer('要求：教材内容只在与本轮问题和对话主题相关时才作为回答依据；', 'stop'), true);
  });
  it('正常答案不误判：合法来源标记、 bare “要求”二字都不算', () => {
    assert.equal(isAbnormalAnswer('集合的表示方法有列举法和描述法。【教材来源1】', 'stop'), false);
    assert.equal(isAbnormalAnswer('这道题要求先画图，再求解。', 'stop'), false);
    assert.equal(isAbnormalAnswer('用户问题：集合的表示方法有哪些', 'stop'), false);
    assert.equal(isAbnormalAnswer('', null), false);
    assert.equal(isAbnormalAnswer('正常回答。', 'stop'), false);
  });
  it('指令长句被换行拆开仍能检出', () => {
    assert.equal(isAbnormalAnswer('教材内容只在与本轮问题\n和对话主题相关时才作为回答依据', 'stop'), true);
  });
});

describe('P2 sanitizeHistory：只排除命中泄漏模板的 assistant 消息', () => {
  it('含泄漏长句的上轮回答被排除，正常历史保留', () => {
    const h = [
      { role: 'user', content: Q17 },
      { role: 'assistant', content: LEAKED_Q18 },
      { role: 'user', content: Q18 },
      { role: 'assistant', content: '集合的表示方法有列举法和描述法。' },
    ];
    const out = sanitizeHistory(h);
    assert.equal(out.length, 3, '只应排除泄漏的那一条');
    assert.ok(out.every((m) => m.content !== LEAKED_Q18), '泄漏回答不得进历史');
    assert.ok(out.some((m) => m.content === '集合的表示方法有列举法和描述法。'), '正常回答保留');
  });
  it('不凭“要求：”等普通词过滤', () => {
    const h = [{ role: 'assistant', content: '这道题要求先画图，再求解。' }];
    assert.equal(sanitizeHistory(h).length, 1, '只含普通“要求”二字的回答应保留');
  });
});

describe('P0-3 ask()：异常直接报生成异常，不再走 Workers 备用线（2026-12-11 拆掉）', () => {
  it('Q18 回归：主线路 length 截断＋复写指令 → 报“本次回答生成异常，请重试”，不调 Workers', async () => {
    const restore = stubFetch(
      { choices: [{ message: { content: LEAKED_Q18 }, finish_reason: 'length' }] },
      workersOk(WORKERS_CLEAN),
    );
    try {
      await assert.rejects(
        ask({
          model: 'deepseek', question: Q18, aiKey: 'k', modelName: 'deepseek-flash',
          historyMsgs: HIST_Q17, isBuiltinLine: true,
        }),
        new RegExp(ABNORMAL_ANSWER_MESSAGE.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
      );
      assert.ok(!restore.calls.some((u) => u.includes('ai.kevinlin.us.ci')), 'Workers 地址不得被请求');
    } finally { restore(); }
  });
  it('主线路只复写（finish_reason=stop）同样直接报生成异常', async () => {
    const restore = stubFetch(
      { choices: [{ message: { content: LEAKED_Q18 }, finish_reason: 'stop' }] },
      workersOk(WORKERS_CLEAN),
    );
    try {
      await assert.rejects(
        ask({
          model: 'deepseek', question: Q18, aiKey: 'k', modelName: 'deepseek-flash',
          historyMsgs: HIST_Q17, isBuiltinLine: true,
        }),
        new RegExp(ABNORMAL_ANSWER_MESSAGE.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
      );
      assert.ok(!restore.calls.some((u) => u.includes('ai.kevinlin.us.ci')), 'Workers 地址不得被请求');
    } finally { restore(); }
  });
  it('主线路干净时不切备用', async () => {
    const restore = stubFetch(
      { choices: [{ message: { content: '集合的表示方法有列举法和描述法。' }, finish_reason: 'stop' }] },
      workersOk(WORKERS_CLEAN),
    );
    try {
      const r = await ask({
        model: 'deepseek', question: Q18, aiKey: 'k', modelName: 'deepseek-flash',
        historyMsgs: HIST_Q17, isBuiltinLine: true,
      });
      assert.equal(r.fallback, false, '干净答案不得切备用');
      assert.match(r.answer, /列举法/);
    } finally { restore(); }
  });
  it('主线路异常时直接报生成异常（Workers 回什么都不再看）', async () => {
    const restore = stubFetch(
      { choices: [{ message: { content: LEAKED_Q18 }, finish_reason: 'length' }] },
      workersOk(LEAKED_Q18),
    );
    try {
      await assert.rejects(
        ask({
          model: 'deepseek', question: Q18, aiKey: 'k', modelName: 'deepseek-flash',
          historyMsgs: HIST_Q17, isBuiltinLine: true,
        }),
        new RegExp(ABNORMAL_ANSWER_MESSAGE.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
      );
      assert.ok(!restore.calls.some((u) => u.includes('ai.kevinlin.us.ci')), 'Workers 地址不得被请求');
    } finally { restore(); }
  });
});

describe('P0-3 askStream()：Q18 流式异常直接报生成异常，不再走 Workers 备用线', () => {
  it('流式主线路 length 截断＋复写 → 报生成异常，不调 onReset、不调 Workers', async () => {
    const chunks = [
      sse({ choices: [{ delta: { content: '列举法和描述法。要求：教材内容只在与本轮问题和对话主题相关时才作为回答依据；' } }] }),
      sse({ choices: [{ delta: { content: '严禁用"第X页"三个字原文输出，严禁编造书名、页码或来源编号。' } }] }),
      sse({ choices: [{ delta: {}, finish_reason: 'length' }] }),
      'data: [DONE]\n\n',
    ];
    const restore = stubFetch(null, workersOk(WORKERS_CLEAN), chunks);
    try {
      const tokens = [];
      let resets = 0;
      await assert.rejects(
        askStream({
          model: 'deepseek', question: Q18, aiKey: 'k', modelName: 'deepseek-flash',
          historyMsgs: HIST_Q17, isBuiltinLine: true,
          onToken: (t) => tokens.push(t),
          onReset: () => { resets += 1; },
        }),
        new RegExp(ABNORMAL_ANSWER_MESSAGE.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
      );
      assert.equal(resets, 0, '不再切备用，onReset 不得被调');
      assert.ok(tokens.length > 0, '主线路的词应已推过');
      assert.ok(!restore.calls.some((u) => u.includes('ai.kevinlin.us.ci')), 'Workers 地址不得被请求');
    } finally { restore(); }
  });
  it('流式主线路异常 → 报“本次回答生成异常，请重试”', async () => {
    const chunks = [
      sse({ choices: [{ delta: { content: LEAKED_Q18 } }] }),
      sse({ choices: [{ delta: {}, finish_reason: 'length' }] }),
      'data: [DONE]\n\n',
    ];
    const restore = stubFetch(null, workersOk(LEAKED_Q18), chunks);
    try {
      await assert.rejects(
        askStream({
          model: 'deepseek', question: Q18, aiKey: 'k', modelName: 'deepseek-flash',
          historyMsgs: HIST_Q17, isBuiltinLine: true,
          onToken: () => {},
        }),
        new RegExp(ABNORMAL_ANSWER_MESSAGE.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
      );
      assert.ok(!restore.calls.some((u) => u.includes('ai.kevinlin.us.ci')), 'Workers 地址不得被请求');
    } finally { restore(); }
  });
});

describe('pumpSseStream：返回 finish_reason', () => {
  it('最后一行带 length 就返回 length，没有返回 null', async () => {
    const chunks = [
      sse({ choices: [{ delta: { content: '你好' } }] }),
      sse({ choices: [{ delta: {}, finish_reason: 'length' }] }),
      'data: [DONE]\n\n',
    ];
    const got = [];
    const fr = await pumpSseStream(mockSseRes(chunks), extractOpenAIDelta, (t) => got.push(t));
    assert.deepEqual(got, ['你好']);
    assert.equal(fr, 'length');
    const fr2 = await pumpSseStream(
      mockSseRes([sse({ choices: [{ delta: { content: '好' } }] }), 'data: [DONE]\n\n']),
      extractOpenAIDelta,
      () => {},
    );
    assert.equal(fr2, null);
  });
});
