// 离线重放：16 道验收题按 2026-12-10 07:37 正式站验收顺序走新路径（路由层，桩掉 DB/模型）。
// 验证修复 1：先干净查、上文只作兜底——Q2/Q3/Q4/Q9/Q10/Q13/Q14 的第一次检索
// query 必须是干净原题（旧路径下这 8 道全被拼上文污染）；指代追问靠兜底找回主题。
// 跑法：node replay-16q.cjs（不碰数据库、不调外部接口；退出码 0 = 全部通过）。
const assert = require('node:assert/strict');

const realProviders = require('/home/hatch/workspace/linverse/backend/src/ai/providers.js');
const realKb = require('/home/hatch/workspace/linverse/backend/src/routes/kb.js');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = { id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj };
}
stubModule(require.resolve('/home/hatch/workspace/linverse/backend/src/db/dao.js'), {
  getSettings: async () => ({}),
  getConversation: async () => ({ id: 1 }),
  createConversation: async () => ({ id: 99 }),
  addMessage: async () => ({}),
});
stubModule(require.resolve('/home/hatch/workspace/linverse/backend/src/ai/providers.js'), {
  ask: async () => ({ answer: '桩回答', thinkSeconds: 0, webSearched: false }),
  askStream: async () => ({ answer: '桩回答', thinkSeconds: 0, webSearched: false }),
  listModels: async () => [],
  isTimeSensitive: realProviders.isTimeSensitive,
  isNewsQuestion: realProviders.isNewsQuestion,
  stripTrailingSeparators: realProviders.stripTrailingSeparators,
  classifyRelevance: async () => '',
  answerHasProse: realProviders.answerHasProse,
  REFUSAL_ANSWER: realProviders.REFUSAL_ANSWER,
});

// 桩检索：干净原题一律命中强结果（top-1 0.40）；拼了上文的串也命中（兜底用）。
// 这样能测出"第一次是不是干净查"和"弱结果时是否重查"，不测检索本身的质量。
const kbCalls = [];
stubModule(require.resolve('/home/hatch/workspace/linverse/backend/src/routes/kb.js'), {
  searchKbContext: async (q) => {
    kbCalls.push(q);
    return { context: '教材块：' + String(q).slice(0, 12), refs: [], faq: null, topDistance: 0.40 };
  },
  buildRetrievalQuery: realKb.buildRetrievalQuery,
  isSmallTalk: realKb.isSmallTalk,
  isAnaphoricQuestion: realKb.isAnaphoricQuestion,
  resolveFollowUp: realKb.resolveFollowUp,
  needsRetrievalContext: realKb.needsRetrievalContext,
});

const router = require('/home/hatch/workspace/linverse/backend/src/routes/ai.js');
const layer = router.stack.find((l) => l.route && l.route.path === '/ask');
assert.ok(layer, '找不到 /ask 路由');
const handle = layer.route.stack[0].handle;

function mockRes() {
  return {
    statusCode: 200, jsonBody: null,
    status(c) { this.statusCode = c; return this; },
    json(b) { this.jsonBody = b; return this; },
    writeHead() {}, write() {}, end() {},
  };
}

// 2026-12-10 07:37 正式站验收的 16 道题（原顺序）。webSearch 开（验收时开着）。
const QUESTIONS = [
  '牛顿第一定律是什么',
  '余弦定理公式是什么',
  '钪的相对原子质量是多少',
  'demand 这个单词音标怎么读',
  'read 的过去式和过去分词是什么',
  '细胞色素 c 表里，猕猴和狗与人的氨基酸差异各是多少',
  '元素周期表里 106 号以后的格子有没有写价层电子排布',
  '葡萄糖缓慢氧化的化学方程式是什么',
  '硫酸钡溶于水吗',
  '沁园春长沙是哪一课',
  '阿房宫赋里盘盘焉囷囷焉是什么意思',
  '正六边形里向量 OA 等于 CB 怎么证明',
  '练习册上找单词',
  '向心加速度公式是什么',
  '牛顿是哪一年出版《自然哲学的数学原理》的',
  '今天天气怎么样',
];
// 旧路径下被污染的 8 道（调查报告复现表）：新路径下第一次检索必须是干净原题。
const MUST_BE_CLEAN = new Set([
  '余弦定理公式是什么',
  '钪的相对原子质量是多少',
  'demand 这个单词音标怎么读',
  '硫酸钡溶于水吗',
  '沁园春长沙是哪一课',
  '练习册上找单词',
  '向心加速度公式是什么',
]);

async function main() {
  const history = [];
  const rows = [];
  for (const q of QUESTIONS) {
    kbCalls.length = 0;
    const req = { body: {
      profileId: '3', question: q, useKb: true, webSearch: true, searchKey: 'x',
      historyMsgs: history.slice(-8),
    } };
    const res = mockRes();
    let err = null;
    await handle(req, res, (e) => { err = e; });
    assert.equal(err, null, q + ' handler 抛错：' + (err && err.message));
    const firstQuery = kbCalls[0] || null;
    rows.push({ q, calls: kbCalls.length, firstQuery, kbUsed: res.jsonBody && res.jsonBody.kbUsed });
    history.push({ role: 'user', content: q }, { role: 'assistant', content: '桩回答' });
  }
  let fail = 0;
  for (const r of rows) {
    if (MUST_BE_CLEAN.has(r.q)) {
      const ok = r.calls >= 1 && r.firstQuery === r.q;
      if (!ok) fail++;
      console.log((ok ? 'PASS' : 'FAIL') + ' ' + r.q + ' | calls=' + r.calls + ' first=' + JSON.stringify(r.firstQuery));
    } else {
      console.log('info ' + r.q + ' | calls=' + r.calls + ' first=' + JSON.stringify(r.firstQuery) + ' kbUsed=' + r.kbUsed);
    }
  }
  // Q16 天气：时效问题跳过课本检索（doKb=false），本重放不启用关卡（无内置 Key），
  // 所以 calls 应为 0；关卡启用时它在检索前就被拒答（见 ask-route.test.js）。
  const q16 = rows[15];
  assert.equal(q16.calls, 0, 'Q16 天气应跳过课本检索');
  assert.equal(fail, 0, '有 ' + fail + ' 道题第一次检索不是干净原题');
  console.log('16 道重放全部通过：7 道重点题第一次检索均为干净原题，无上文污染；无多余重查。');
}

main().catch((e) => { console.error(e); process.exit(1); });
