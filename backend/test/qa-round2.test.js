// 问答第二轮修复回归（2026-12-10，GPT 终审裁决，分支 fix/qa-rework）：
// Q12 条件化证明指导（P0＋P2 合成块）、Q18 先确认所指再检索（P0＋P1）、
// FAQ 进同一来源登记表、重查无条件日志。
// 全部桩掉 DB/模型与外部接口，不出网、不连数据库。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');

const realProviders = require('../src/ai/providers.js');
const realKb = require('../src/routes/kb.js');
const { extractTopicNoun, resolveFollowUp, buildRetrievalQuery} = realKb;

// ---------- 一、Q12 证明指导 ----------

describe('buildProofGuidance（GPT 终审 Q12 P0＋P2）', () => {
const Q12 = '正六边形里向量 OA 等于 CB 怎么证明';
it('Q12 本题：直接给本题标号的坐标证明，不再展示 PQRSTU 范式（第三轮 GPT 终审优先修法，改了第二轮行为）', () => {
const g = buildProofGuidance(Q12, '');
assert.ok(!g.includes('PQRSTU'), 'Q12 不再展示 PQRSTU 范式，避免模型照抄后漏映射');
assert.ok(!g.includes('RQ→＝MP→'), 'Q12 不得出现范式结论 RQ＝MP');
assert.ok(g.includes('A＝(r，0)'), '须实际写出 A 坐标');
assert.ok(g.includes('B＝(r/2'), '须实际写出 B 坐标');
assert.ok(g.includes('C＝(−r/2'), '须实际写出 C 坐标');
assert.ok(g.includes('OA→＝A−O'), '须实际写出 OA＝A−O 的减法');
assert.ok(g.includes('CB→＝B−C'), '须实际写出 CB＝B−C 的减法');
assert.ok(g.includes('故 OA→＝CB→'), '须比较坐标后下本题结论');
assert.ok(g.includes('只复核一次顶点坐标'), '须加有限自查（GPT 第三轮 (b) 改后措辞）');
assert.ok(g.includes('不得改动正确坐标或算术去迁就预期结论'), '自查不得改数字硬凑');
});
it('步骤要求写具体，结论不成立时不得强行证明', () => {
const g = buildProofGuidance(Q12, '');
assert.ok(g.includes('先核对题目的标号与已知条件'), '须要求核对标号与条件');
assert.ok(g.includes('写出中间运算或完整几何推导'), '须要求写出中间运算或推导');
assert.ok(g.includes('结论不成立时指出问题，不得强行证明'), '错误命题不得强行证明');
});
it('禁止只用“对称性／显然同向等长”结束论证；对称性须写明对应关系', () => {
const g = buildProofGuidance(Q12, '');
assert.ok(g.includes('不要只写“由对称性可知同向等长”就结束'), '须禁止只复述对称性');
assert.ok(g.includes('必须写明是哪个对称变换'), '对称性可用，但须写明变换与对应关系');
});
it('一般证明题只加步骤要求，不加向量算例', () => {
const g = buildProofGuidance('请证明勾股定理', '');
assert.ok(g.length > 0, '证明题应有指导');
assert.ok(!g.includes('PQRSTU'), '非向量证明题不得注入向量算例');
assert.ok(g.includes('证明步骤要求'), '应有步骤要求');
});
it('非证明题不注入指导', () => {
assert.equal(buildProofGuidance('牛顿第一定律是什么', ''), '');
assert.equal(buildProofGuidance('集合的表示方法有哪些', ''), '');
assert.equal(buildProofGuidance('', ''), '');
});
it('追问“那它怎么证明”：结合已确认的追问所指判断题型', () => {
const g = buildProofGuidance('那它怎么证明', '正六边形里向量 OA 等于 CB');
assert.ok(g.includes('故 OA→＝CB→'), '追问所指是 Q12，应注入本题标号的坐标证明');
assert.ok(!g.includes('PQRSTU'), 'Q12 追问也不展示 PQRSTU 范式');
assert.equal(buildProofGuidance('那它怎么证明', '集合的表示方法有哪些'), buildProofGuidance('那它怎么证明', '集合的表示方法有哪些'));
const g2 = buildProofGuidance('那它怎么证明', '集合的表示方法有哪些');
assert.ok(!g2.includes('PQRSTU'), '追问所指不是向量题，不得注入向量算例');
});
it('触发只看原始用户问题及已确认所指，不扫描教材全文', () => {
// 教材正文里出现“证明”也不得触发：指导函数只收问题文本
assert.equal(buildProofGuidance('余弦定理公式是什么', ''), '');
});
});

// ---------- 二、Q18 指代消解 ----------

describe('extractTopicNoun / resolveFollowUp（GPT 终审 Q18 P0）', () => {
it('“那函数的表示方法有哪些”已明确给出函数，以本轮主题为准', () => {
assert.equal(extractTopicNoun('那函数的表示方法有哪些'), '函数');
const r = resolveFollowUp('那函数的表示方法有哪些', [{ role: 'user', content: '集合的表示方法有哪些'}]);
assert.equal(r.status, 'resolved');
assert.equal(r.topic, '函数');
assert.equal(r.query, '那函数的表示方法有哪些');
});
it('“那它的表示方法有哪些”才需要确认先行词', () => {
assert.equal(extractTopicNoun('那它的表示方法有哪些'), '');
const r = resolveFollowUp('那它的表示方法有哪些', [{ role: 'user', content: '集合的表示方法有哪些'}]);
assert.equal(r.status, 'resolved');
assert.equal(r.topic, '集合');
assert.equal(r.query, '集合的表示方法有哪些 那它的表示方法有哪些');
});
it('集合→函数→追问承接函数（最近明确主题）', () => {
const hist = [
{ role: 'user', content: '集合的表示方法有哪些'},
{ role: 'assistant', content: '列举法和描述法。'},
{ role: 'user', content: '函数的表示方法有哪些'},
{ role: 'assistant', content: '解析法、列表法、图象法。'},
];
const r = resolveFollowUp('那它的表示方法有哪些', hist);
assert.equal(r.status, 'resolved');
assert.equal(r.topic, '函数');
assert.ok(r.query.startsWith('函数的表示方法有哪些'), '应承接最近明确主题函数：' + r.query);
});
it('本轮明确换题时使用本轮', () => {
const r = resolveFollowUp('那函数的表示方法有哪些', [{ role: 'user', content: '集合的表示方法有哪些'}]);
assert.equal(r.query, '那函数的表示方法有哪些');
});
it('无历史 → 澄清', () => {
assert.equal(resolveFollowUp('那它的表示方法有哪些', []).status, 'clarify');
assert.equal(resolveFollowUp('那它的表示方法有哪些', null).status, 'clarify');
});
it('只有 assistant 历史 → 澄清（只用用户历史）', () => {
const r = resolveFollowUp('那它的表示方法有哪些', [{ role: 'assistant', content: '函数的表示方法有解析法。'}]);
assert.equal(r.status, 'clarify');
});
it('历史只有含糊追问 → 澄清，不能凭 FAQ 猜主题', () => {
const r = resolveFollowUp('那它的表示方法有哪些', [{ role: 'user', content: '举一个具体的例子'}]);
assert.equal(r.status, 'clarify');
});
it('“那今天天气怎么样”有独立题意，以本轮为准', () => {
assert.ok(extractTopicNoun('那今天天气怎么样').length > 0, '天气是明确主题');
const r = resolveFollowUp('那今天天气怎么样', [{ role: 'user', content: '集合的表示方法有哪些'}]);
assert.equal(r.query, '那今天天气怎么样');
});
it('buildRetrievalQuery 不再无条件拼最近两条用户问题', () => {
const hist = [
{ role: 'user', content: '集合的表示方法有哪些'},
{ role: 'assistant', content: '列举法和描述法。'},
{ role: 'user', content: '函数的表示方法有哪些'},
];
// 追问承接最近明确主题（函数），不把集合那轮也拼进来
const q = buildRetrievalQuery('那它的表示方法有哪些', hist);
assert.ok(q.startsWith('函数的表示方法有哪些'), q);
assert.ok(!q.includes('集合的表示方法有哪些'), '不得无条件拼最近两条：' + q);
});
});

// ---------- 三、路由：检索与关卡 ----------
// 桩掉 dao / providers / kb：路由 require 时拿到的是这些桩（须在 require ai.js 之前装好）
function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = { id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj };
}
let lastAskQuestion = '';
let searchCalls = [];
let searchBehavior = 'ok'; // ok | empty | throw
stubModule(require.resolve('../src/db/dao.js'), {
  getSettings: async () => ({}),
  getConversation: async () => ({ id: 1 }),
  createConversation: async () => ({ id: 99 }),
  addMessage: async () => ({}),
});
stubModule(require.resolve('../src/ai/providers.js'), {
  ask: async (opts) => { lastAskQuestion = opts.question; return { answer: '桩回答【教材来源1】', thinkSeconds: 0, webSearched: false }; },
  askStream: async () => ({ answer: '桩回答', thinkSeconds: 0, webSearched: false }),
  listModels: async () => [],
  isTimeSensitive: realProviders.isTimeSensitive,
  isNewsQuestion: realProviders.isNewsQuestion,
  stripTrailingSeparators: realProviders.stripTrailingSeparators,
  classifyRelevance: async () => '是',
  answerHasProse: realProviders.answerHasProse,
  MAINLINE_RETRY_CONFIG: realProviders.MAINLINE_RETRY_CONFIG,
  REFUSAL_ANSWER: realProviders.REFUSAL_ANSWER,
});
stubModule(require.resolve('../src/routes/kb.js'), {
  searchKbContext: async (q) => {
    searchCalls.push(q);
    if (searchBehavior === 'throw') throw new Error('检索挂了');
    if (searchBehavior === 'empty') return { context: '', refs: [], faq: null, topDistance: 0.9, faqDistances: [0.4, 0.5] };
    // 消歧 query 命中集合 FAQ；裸问句命中函数 FAQ（复现 Q18 诊断数字关系）
    if (String(q).includes('集合')) {
      return { context: '【教材来源1】集合教材块', refs: [{ book: '数学必修一', chapter: '第一章', section: '', page_start: 3, page_end: 4, sourceNo: 1 }], faq: { question: '集合有哪些表示方法？', answer: '列举法和描述法。', book: '数学必修一', page_start: 3, sourceNo: 2 }, topDistance: 0.419, faqDistances: [0.101, 0.288] };
    }
    return { context: '【教材来源1】函数教材块', refs: [{ book: '数学必修一', chapter: '第三章', section: '', page_start: 61, page_end: 62, sourceNo: 1 }], faq: { question: '函数有哪些表示法？', answer: '解析法、列表法、图象法。', book: '数学必修一', page_start: 61, sourceNo: 2 }, topDistance: 0.481, faqDistances: [0.196, 0.199] };
  },
  buildRetrievalQuery: realKb.buildRetrievalQuery,
  isSmallTalk: realKb.isSmallTalk,
  isAnaphoricQuestion: realKb.isAnaphoricQuestion,
  resolveFollowUp: realKb.resolveFollowUp,
  needsRetrievalContext: realKb.needsRetrievalContext,
});

const router = require('../src/routes/ai.js');
const { buildFinalQuestion, buildProofGuidance, verifyCitations } = router._test;
function findAskHandler() {
const layer = router.stack.find((l) => l.route && l.route.path === '/ask');
assert.ok(layer, '找不到 /ask 路由');
return layer.route.stack[0].handle;
}
function mockRes() {
return {
statusCode: 200, jsonBody: null, events: [],
status(c) { this.statusCode = c; return this;},
json(b) { this.jsonBody = b; return this;},
writeHead() {},
write(chunk) {
const m = /^event: (\S+)\ndata: (.*)\n\n$/s.exec(String(chunk));
if (m) this.events.push({ type: m[1], data: JSON.parse(m[2])});
},
end() {},
};
}
async function callAsk(body) {
const handle = findAskHandler();
const req = { body: { profileId: '3', useKb: true, historyMsgs: [],...body}};
const res = mockRes();
let err = null;
await handle(req, res, (e) => { err = e;});
assert.equal(err, null, err && err.message);
return res;
}
const Q17 = '集合的表示方法有哪些';
const Q18 = '那它的表示方法有哪些';
const histQ17 = [{ role: 'user', content: Q17}, { role: 'assistant', content: '列举法和描述法。'}];

describe('Q18 路由：先确认所指，再检索', () => {
it('集合→追问：首次检索即带集合主题，FAQ 用集合不用函数', async () => {
searchCalls = []; searchBehavior = 'ok';
const res = await callAsk({ question: Q18, historyMsgs: histQ17});
assert.equal(searchCalls.length, 1, '只应检索一次：' + JSON.stringify(searchCalls));
assert.ok(searchCalls[0].includes('集合'), '首次检索 query 须带集合主题：' + searchCalls[0]);
assert.ok(lastAskQuestion.includes('集合有哪些表示方法'), '发给模型的 FAQ 应是集合');
assert.ok(!lastAskQuestion.includes('函数有哪些表示法'), '不得再拼函数 FAQ');
});
it('函数→同一句追问：回答函数表示方法', async () => {
searchCalls = []; searchBehavior = 'ok';
const histFn = [{ role: 'user', content: '函数的表示方法有哪些'}, { role: 'assistant', content: '解析法。'}];
await callAsk({ question: Q18, historyMsgs: histFn});
assert.ok(searchCalls[0].includes('函数'), '应承接函数主题：' + searchCalls[0]);
assert.ok(lastAskQuestion.includes('函数有哪些表示法'), 'FAQ 应是函数');
});
it('上下文检索失败：不恢复裸问句 FAQ，保留已确认主题交给正常回答', async () => {
searchCalls = []; searchBehavior = 'throw';
const res = await callAsk({ question: Q18, historyMsgs: histQ17});
assert.ok(!lastAskQuestion.includes('函数有哪些表示法'), '失败时不得回退到裸问句的函数 FAQ');
assert.ok(lastAskQuestion.includes('上文主题是“集合”'), '应保留已确认主题：' + lastAskQuestion.slice(0, 200));
assert.equal(res.jsonBody.kbUsed, false);
});
it('上下文检索无材料：同样不恢复裸问句 FAQ', async () => {
searchCalls = []; searchBehavior = 'empty';
await callAsk({ question: Q18, historyMsgs: histQ17});
assert.ok(!lastAskQuestion.includes('函数有哪些表示法'), '无材料时不得回退到裸问句 FAQ');
assert.ok(lastAskQuestion.includes('上文主题是“集合”'), '应保留已确认主题');
});
it('无法确认所指：直接澄清，不跑检索，FAQ 命中不能充当消歧证据', async () => {
searchCalls = []; searchBehavior = 'ok';
const res = await callAsk({ question: Q18, historyMsgs: []});
assert.equal(searchCalls.length, 0, '澄清轮不得跑检索（FAQ 命中也不行）');
assert.equal(res.jsonBody.gate, 'clarify');
assert.match(lastAskQuestion, /反问用户确认/);
assert.ok(!lastAskQuestion.includes('函数有哪些表示法'), '澄清轮不得拼入 FAQ');
assert.ok(!lastAskQuestion.includes('教材来源'), '澄清轮不得拼入教材');
});
it('只有 assistant 历史：澄清，不跑检索', async () => {
searchCalls = []; searchBehavior = 'ok';
const res = await callAsk({ question: Q18, historyMsgs: [{ role: 'assistant', content: '函数的表示方法有解析法。'}]});
assert.equal(searchCalls.length, 0);
assert.equal(res.jsonBody.gate, 'clarify');
});
it('Q12 证明题：证明指导统一追加进发给模型的问题（KB 关闭时也有）', async () => {
searchCalls = []; searchBehavior = 'ok';
await callAsk({ question: '正六边形里向量 OA 等于 CB 怎么证明', useKb: false});
assert.ok(lastAskQuestion.includes('【本题坐标证明'), '证明指导须追加，即使 KB 关闭（第三轮：Q12 给本题标号证明）');
assert.ok(lastAskQuestion.includes('OA→＝A−O'), '须含本题 OA 减法');
assert.ok(lastAskQuestion.includes('CB→＝B−C'), '须含本题 CB 减法');
});
it('Q12 证明题：检索失败降级为普通问答时，证明指导仍在', async () => {
searchCalls = []; searchBehavior = 'throw';
await callAsk({ question: '正六边形里向量 OA 等于 CB 怎么证明'});
assert.ok(lastAskQuestion.includes('【本题坐标证明'), '检索失败也不能丢证明指导（第三轮：Q12 给本题标号证明）');
});
it('非证明题：不注入证明指导', async () => {
searchCalls = []; searchBehavior = 'ok';
await callAsk({ question: '牛顿第一定律是什么'});
assert.ok(!lastAskQuestion.includes('PQRSTU'), '非证明题不得出现向量算例');
});
});

// ---------- 四、FAQ 来源登记与核验编号 ----------

describe('verifyCitations 携带原始来源编号（项 4）', () => {
const refs = [
{ book: '数学必修二', chapter: '第六章', section: '6.1', page_start: 24, page_end: 24},
{ book: '英语必修一', chapter: 'UNIT 5', section: '5.1', page_start: 69, page_end: 69},
];
it('正文只引用时，verified 带 sourceNo=2 而非数组下标', () => {
const r = verifyCitations('答案见【教材来源2】。', refs);
assert.equal(r.verified[0].sourceNo, 2);
});
it('区间 N–M 逐号核验，各带各的编号', () => {
const r = verifyCitations('见【教材来源1–2】。', refs);
assert.deepEqual(r.verified.map((v) => v.sourceNo), [1, 2]);
});
it('FAQ 引用也能核验：FAQ 来源登记为', () => {
const refsWithFaq = [...refs, { book: '数学必修一', chapter: '第一章', section: '', page_start: 3, page_end: 3, faq: true, sourceNo: 3}];
const r = verifyCitations('见【教材来源3】。', refsWithFaq);
assert.equal(r.verified.length, 1);
assert.equal(r.verified[0].sourceNo, 3);
assert.equal(r.verified[0].faq, true);
});
});

describe('buildFinalQuestion：FAQ 块带来源编号', () => {
it('FAQ 有 sourceNo 时块头带上编号', () => {
const faq = { question: '集合有哪些表示方法？', answer: '列举法和描述法。', book: '数学必修一', page_start: 3, sourceNo: 3};
const out = buildFinalQuestion('那它的表示方法有哪些', faq, '……');
assert.ok(out.includes('【候选教材资料｜教材来源3】'), 'FAQ 块头应带来源编号');
});
it('FAQ 无 sourceNo 时不写编号，不编造', () => {
const faq = { question: '集合有哪些表示方法？', answer: '列举法和描述法。', book: '数学必修一', page_start: 3};
const out = buildFinalQuestion('那它的表示方法有哪些', faq, '……');
assert.ok(out.includes('【候选教材资料】'), '无编号时只写候选教材资料');
assert.ok(!out.includes('｜教材来源'), 'FAQ 块头不得编造编号');
});
});
