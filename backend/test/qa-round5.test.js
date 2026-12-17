// 问答第五轮修复回归（2026-12-10，GPT-A/B 终审裁决，分支 fix/qa-rework）：
// 必修 1 原文命中核验（verifyCitations 格式 5＋Q7 结构化兜底）、证明指导条件式
// 引用落点、FAQ 资料形态＋尾部问答回显清理、整段照抄资料头护栏、
// C1 存档候选快照、 C2 展示身份归并、 C3 首轮补标题。
// 全部桩掉外部接口与数据库，不出网；只有 searchKbContext 集成段用桩 dao＋桩 fetch。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');

const realProviders = require('../src/ai/providers.js');

// ---- searchKbContext 集成段：先桩 dao 再引 kb.js（kb.js 在 require 时绑定 dao） ----
function stubModule(resolvedPath, exportsObj) {
require.cache[resolvedPath] = {
id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
};
}
const KB_VEC_ROWS = [
{ book: '数学必修一', chapter: '第一章', section: '', page_start: 3, page_end: 4, text: '集合韦恩图', distance: 0.40},
{ book: '数学必修一', chapter: '第一章', section: '', page_start: 3, page_end: 4, text: '列举法定义正文。', distance: 0.41},
{ book: '数学必修二', chapter: '第六章', section: '', page_start: 24, page_end: 24, text: '向量定义 p24。', distance: 0.42},
{ book: '数学必修二', chapter: '第六章', section: '', page_start: 24, page_end: 25, text: '向量定义 p24-25。', distance: 0.43},
];
const KB_FAQ_ROW = {
book: '数学必修一', chapter: '第一章', question: '集合有哪些表示方法？',
answer: '列举法和描述法。', page_start: 3, page_end: 4, distance: 0.10,
};
stubModule(require.resolve('../src/db/dao.js'), {
kbSearch: async () => KB_VEC_ROWS,
kbKeywordSearch: async () => [],
kbFaqSearch: async () => [KB_FAQ_ROW],
extractKeywordGrams: () => [],
});
const kbReal = require('../src/routes/kb.js');
const { mergeSourcesByIdentity, identityKeyOf, searchKbContext} = kbReal;

// ---- /ask 路由段：再桩 dao/kb/providers，拿真实 handler ----
stubModule(require.resolve('../src/db/dao.js'), {
getSettings: async () => ({}),
getConversation: async () => ({ id: 1, title: '新的对话', messages: []}),
createConversation: async () => ({ id: 99}),
addMessage: async () => ({}),
updateConversationTitle: async () => ({ id: 1}),
});
let routeAskAnswer = '桩回答【教材来源1】';
let routeClassify = async () => '';
let routeSearchRefs = [{ book: '数学', chapter: '第一章', section: '1.1', page_start: 1, page_end: 2}];
stubModule(require.resolve('../src/ai/providers.js'), {
ask: async () => ({ answer: routeAskAnswer, thinkSeconds: 0, webSearched: false}),
askStream: async (opts) => {
if (opts.onToken) opts.onToken('桩');
return { answer: routeAskAnswer, thinkSeconds: 0, webSearched: false};
},
listModels: async () => [],
isTimeSensitive: realProviders.isTimeSensitive,
isNewsQuestion: realProviders.isNewsQuestion,
stripTrailingSeparators: realProviders.stripTrailingSeparators,
classifyRelevance: async (...args) => routeClassify(...args),
answerHasProse: realProviders.answerHasProse,
MAINLINE_RETRY_CONFIG: realProviders.MAINLINE_RETRY_CONFIG,
REFUSAL_ANSWER: realProviders.REFUSAL_ANSWER,
});
stubModule(require.resolve('../src/routes/kb.js'), {
searchKbContext: async () => ({ context: '教材块', refs: routeSearchRefs, faq: null, sentSources: []}),
buildRetrievalQuery: (q) => q,
isSmallTalk: kbReal.isSmallTalk,
isAnaphoricQuestion: kbReal.isAnaphoricQuestion,
resolveFollowUp: kbReal.resolveFollowUp,
needsRetrievalContext: kbReal.needsRetrievalContext,
});
const router = require('../src/routes/ai.js');
const { buildFinalQuestion, verifyCitations, buildProofGuidance, deriveConversationTitle, checkElementTriples} = router._test;
const { stripTrailingPromptEcho, hasHeaderDump, validateFinalAnswer, ABNORMAL_ANSWER_MESSAGE, SYSTEM_TASK_REQUIREMENTS, INJECTED_INSTRUCTION_SENTENCES} = realProviders._test;

function findAskHandler() {
const layer = router.stack.find((l) => l.route && l.route.path === '/ask');
assert.ok(layer, '找不到 /ask 路由');
return layer.route.stack[0].handle;
}
function mockRes() {
const res = {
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
return res;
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

// ---------- 必修 1：原文命中（格式 5） ----------
describe('原文命中 verifyCitations 格式 5（GPT-A 裁决 1）', () => {
const refs = [
{ book: '数学必修一', chapter: '第一章', section: '', page_start: 3, page_end: 4},
{ book: '英语必修一', chapter: 'UNIT 5', section: '', page_start: 69, page_end: 69},
];
const sent = (parts1, parts2) => ([
{ sourceNo: 1, headerText: '【教材来源1】《数学必修一》第一章，第3-4页', bodyParts: parts1},
{ sourceNo: 2, headerText: '【教材来源2】《英语必修一》UNIT 5，第69页', bodyParts: parts2 || []},
]);
const BODY = '集合的表示方法有列举法和描述法两种';
it('15 码点不认领、16 码点认领（边界）', () => {
assert.equal(Array.from(BODY).length, 17);
const r15 = verifyCitations(`答：${BODY.slice(0, 15)}`, refs, { question: '这道题怎么做', sentSources: sent([BODY])});
assert.equal(r15.verified.length, 0, '15 码点不得认领');
assert.equal(r15.status, 'unverified');
const r16 = verifyCitations(`答：${BODY.slice(0, 16)}`, refs, { question: '这道题怎么做', sentSources: sent([BODY])});
assert.deepEqual(r16.verified.map((v) => v.sourceNo), [1]);
assert.equal(r16.status, 'verified');
});
it('补充平面汉字按 1 码点算：15 码点（含 1 个𬭳）不认领，16 码点认领', () => {
const frag15 = '一二三四五六七八九十甲乙丙丁𬭳'; // 14 BMP + 1 补充平面 = 15 码点，UTF-16.length 是 16
const frag16 = '一二三四五六七八九十甲乙丙丁戊𬭳'; // 15 BMP + 1 补充平面 = 16 码点
assert.equal(Array.from(frag15).length, 15);
assert.equal(frag15.length, 16, 'UTF-16 长度会多算 1，这个测试就是防它');
assert.equal(Array.from(frag16).length, 16);
const body = `元素对照：${frag16}。`;
const no = verifyCitations(`答：${frag15}`, refs, { question: '这道题怎么做', sentSources: sent([body])});
assert.equal(no.verified.length, 0, '按码点算只有 15，不得认领');
const yes = verifyCitations(`答：${frag16}`, refs, { question: '这道题怎么做', sentSources: sent([body])});
assert.deepEqual(yes.verified.map((v) => v.sourceNo), [1]);
});
it('空白变化不影响命中：换行/空格插入后仍认领', () => {
const r = verifyCitations('集合的表示方法\n有列举法和\n描述法两种。', refs, { question: '这道题怎么做', sentSources: sent([BODY])});
assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
});
it('demand 音标串：题干复述被屏蔽后，剩余音标串仍可认领', () => {
const body = 'demand 的音标是 /dɪˈmɑːnd/，意思是要求与需求。';
const r = verifyCitations('demand 的音标是 /dɪˈmɑːnd/，意思是要求与需求。', refs, {
question: 'demand 的音标是什么',
sentSources: sent([], [body]),
});
assert.deepEqual(r.verified.map((v) => v.sourceNo), [2]);
});
it('纯题干复述不能认领：答案只复述问题，无 chunk 正文', () => {
const r = verifyCitations('集合的表示方法有哪些', refs, {
question: '集合的表示方法有哪些',
sentSources: sent(['集合的表示方法有列举法和描述法。']),
});
assert.equal(r.verified.length, 0, '题干复述先屏蔽，剩下的不足 16 码点');
});
it('来源头不能作正文证据：答案只照抄来源头', () => {
// 来源头无页码数字：格式 1（无【】）、格式 2（无“第X页”）、格式 4（无数字）
// 都够不着；正文里也没有这段文字——若实现误把 headerText 当正文证据才会认领。
const r = verifyCitations('《人教版高中数学必修第一册》第一章集合与常用逻辑用语，前言', refs, {
question: '这道题怎么做',
sentSources: [{ sourceNo: 1, headerText: '【教材来源1】《人教版高中数学必修第一册》第一章集合与常用逻辑用语，前言', bodyParts: ['集合的表示方法有列举法和描述法两种'] }],
});
assert.equal(r.verified.length, 0);
});
it('通用叙述模板不能认领', () => {
const r = verifyCitations('通过以上分析可以得到结论。', refs, {
question: '这道题怎么做',
sentSources: sent(['通过以上分析可以得到结论：集合有两种表示方法。']),
});
assert.equal(r.verified.length, 0, '模板句被屏蔽，剩下的不足 16 码点');
});
it('证明指导原文不能认领：答案只复述指导句', () => {
const r = verifyCitations('证明步骤要求：先核对题目的标号与已知条件；再由已知建立坐标或几何关系。', refs, {
question: '正六边形里向量 OA 等于 CB 怎么证明',
sentSources: sent(['向量坐标相减可得相等。']),
});
assert.equal(r.verified.length, 0);
});
it('跨 chunk 不能凑长度：两段各 10 字拼成 20 字也不认领', () => {
const a = '甲乙丙丁戊己庚辛壬癸';
const b = '子丑寅卯辰巳午未申酉';
const r = verifyCitations(`答：${a}${b}`, refs, {
question: '这道题怎么做',
sentSources: sent([a, b]),
});
assert.equal(r.verified.length, 0, '命中不得跨原始 chunk 拼凑');
});
it('多来源歧义不乱选：同一长串在两条来源里都有', () => {
const r = verifyCitations(`答：${BODY}`, refs, {
question: '这道题怎么做',
sentSources: sent([BODY], [BODY]),
});
assert.equal(r.verified.length, 0, '歧义时不得擅自选 top-1');
assert.equal(r.status, 'unverified');
});
it('纯数字串不认领、纯符号串不认领', () => {
const digits = verifyCitations('答案是 1234567890123456。', refs, {
question: '这道题怎么做',
sentSources: sent(['某数 1234567890123456。']),
});
assert.equal(digits.verified.length, 0);
const syms = verifyCitations('，。；：、？！……—（）《》「」『』', refs, {
question: '这道题怎么做',
sentSources: sent(['，。；：、？！……—（）《》「」『』']),
});
assert.equal(syms.verified.length, 0);
});
it('显式编号与原文命中合并核验', () => {
const r = verifyCitations(`见【教材来源2】。${BODY}`, refs, {
question: '这道题怎么做',
sentSources: sent([BODY], ['英语课文正文。']),
});
assert.deepEqual(r.verified.map((v) => v.sourceNo).sort(), [1, 2]);
});
});

// ---------- Q7 结构化兜底 ----------
describe('Q7 结构化兜底（GPT-A 裁决 1，正确映射 106 𬭳 / 107 𬭛 / 108 𬭶）', () => {
const Q7 = '106、107、108号元素的中文名分别是什么';
const refs = [
{ sourceNo: 1, book: '化学必修一', chapter: '附录', section: '', page_start: 129, page_end: 129},
{ sourceNo: 2, book: '化学必修一', chapter: '附录', section: '', page_start: 133, page_end: 133},
];
const ROWS = '104 Rf 𬬻* (6d²7s²) [265]\n105 Db 𬭊* (6d³7s²) [268]\n106 Sg 𬭳* [271]\n107 Bh 𬭛* [270]\n108 Hs 𬭶* [277]\n109 Mt 鿏* [276]';
const sent = (parts1, parts2) => ([
{ sourceNo: 1, headerText: '【教材来源1】《化学必修一》附录，第129页', bodyParts: parts1},
{ sourceNo: 2, headerText: '【教材来源2】《化学必修一》附录，第133页', bodyParts: parts2 || []},
]);
it('三项全对、同一来源全覆盖 → 认领该来源', () => {
const r = verifyCitations('106 号𬭳（Sg）、107 号𬭛（Bh）、108 号𬭶（Hs）。', refs, {
question: Q7, sentSources: sent(['相对原子质量表。'], [ROWS]),
});
assert.deepEqual(r.verified.map((v) => v.sourceNo), [2]);
});
it('任一项错位 → 禁止自动认领（veto），即使另有长段原文重合', () => {
const quote = '一般地把集合的所有元素一一列举出来并用花括号括起来表示集合的方法叫做列举法。';
const r = verifyCitations(`106 号𬬻（Sg）、107 号𬭊（Bh）、108 号𬭳（Hs）。另外，教材写道：${quote}`, refs, {
question: Q7, sentSources: sent([quote], [ROWS]),
});
assert.equal(r.verified.length, 0, '错位中文名不能因其他文字重合而自动确认');
assert.equal(r.status, 'unverified');
});
it('两来源都覆盖全部所问项 → 歧义，不认领', () => {
const r = verifyCitations('106 号𬭳（Sg）、107 号𬭛（Bh）、108 号𬭶（Hs）。', refs, {
question: Q7, sentSources: sent([ROWS], [ROWS]),
});
assert.equal(r.verified.length, 0);
});
it('答案没写三元组 → 不适用，不认领也不 veto 掉显式编号', () => {
const r = verifyCitations('见【教材来源2】。', refs, {
question: Q7, sentSources: sent(['相对原子质量表。'], [ROWS]),
});
assert.deepEqual(r.verified.map((v) => v.sourceNo), [2]);
});
it('checkElementTriples：106 答成𬭊（105 Db 的名）即错位', () => {
const c = checkElementTriples('106 号𬭊（Sg）、107 号𬭛（Bh）、108 号𬭶（Hs）。', {
question: Q7, sentSources: sent(['x'], [ROWS]),
});
assert.equal(c.applicable, true);
assert.equal(c.veto, true);
assert.equal(c.claimSourceNo, null);
});
});

// ---------- 证明指导条件式引用落点 ----------
describe('buildProofGuidance 条件式引用落点（GPT-A 裁决 2）', () => {
const Q12 = '正六边形里向量 OA 等于 CB 怎么证明';
it('无来源时不加引用句；有来源时三分支都加条件式措辞', () => {
const noSrc = buildProofGuidance(Q12, '');
assert.ok(!noSrc.includes('【教材来源N】'), '无来源不得加引用提示');
const withSrc = buildProofGuidance(Q12, '', [{ sourceNo: 1}]);
assert.ok(withSrc.includes('若实际采用了本轮教材中的定义、定理或结论，请在相应依据句末写'), 'Q12 分支应有条件式落点');
assert.ok(withSrc.includes('独立完成的推导不要冒充教材原文'), '应有防冒充措辞');
assert.ok(withSrc.includes('没有可用来源编号时不写来源标记'), '应有无来源不写标记措辞');
assert.ok(!withSrc.includes('结论句末写'), '反对“统一在结论句末加引用”');
const plain = buildProofGuidance('请证明勾股定理', '', [{ sourceNo: 1}]);
assert.ok(plain.includes('若实际采用了本轮教材中的定义、定理或结论'), '普通证明分支也统一处理');
const vec = buildProofGuidance('请证明向量 AB 等于向量 CD', '', [{ sourceNo: 1}]);
assert.ok(vec.includes('若实际采用了本轮教材中的定义、定理或结论'), '一般向量证明分支也统一处理');
});
it('非证明题不加指导', () => {
assert.equal(buildProofGuidance('集合的定义是什么', '', [{ sourceNo: 1}]), '');
});
});

// ---------- buildFinalQuestion：FAQ 资料形态＋引用示例句 ----------
describe('buildFinalQuestion 第五轮形状（GPT-A 裁决 3、7）', () => {
const faq = { question: '集合有哪些表示方法？', answer: '列举法和描述法。', book: '人教A版高中数学必修第一册', page_start: 3, sourceNo: 3};
const ctx = '《人教A版高中数学必修第一册》第一章，第3页：\n列举法定义……';
it('FAQ 是资料形态：无“问：/答：”，有适用问题/材料正文/出处/采用条件', () => {
const out = buildFinalQuestion('那它的表示方法有哪些', faq, ctx);
assert.ok(out.includes('【候选教材资料｜教材来源3】'), '块头应为候选教材资料＋编号');
assert.ok(out.includes('适用问题：集合有哪些表示方法？'), '保留适用问题');
assert.ok(out.includes('材料正文：列举法和描述法。'), '保留材料正文');
assert.ok(out.includes('出处：《人教A版高中数学必修第一册》第3页'), '保留真实出处');
assert.ok(out.includes('仅在适用问题与本轮问题及已确认的对话主题一致时采用'), '保留采用条件');
assert.ok(!out.includes('问：集合有哪些表示方法？'), '不得有可续写的“问：”行');
assert.ok(!out.includes('答：列举法和描述法。'), '不得有可续写的“答：”行');
assert.ok(!out.includes('要求：'), '不恢复整段“要求：”尾部');
});
it('资料说明补精简示例句；user 尾部只有一句作答提示', () => {
const out = buildFinalQuestion('集合的定义是什么', null, ctx);
assert.ok(out.includes('采用教材内容时，在相应句末写【教材来源N】；同一个来源编号整篇只标注一次'), '应补精简示例句（含同源只标一次）');
assert.ok(out.includes('用户问题：集合的定义是什么\n请直接作答，不回显上述问答模板。'), 'user 尾部最多加一句作答提示');
});
it('system 精简句与注入句表同步', () => {
assert.ok(SYSTEM_TASK_REQUIREMENTS.includes('直接回答本轮问题；不要在答案末尾再次回显本轮问题或候选资料的问答模板'), 'system 应有精简禁令句');
assert.ok(INJECTED_INSTRUCTION_SENTENCES.includes('直接回答本轮问题；不要在答案末尾再次回显本轮问题或候选资料的问答模板'), '新增完整指令长句应纳入注入句表');
assert.ok(INJECTED_INSTRUCTION_SENTENCES.includes('请直接作答，不回显上述问答模板'), 'user 尾句也应纳入注入句表');
});
});

// ---------- 整段照抄资料头护栏 ----------
describe('hasHeaderDump 整段照抄护栏（GPT-A 裁决 4）', () => {
const heads = [
{ sourceNo: 1, headerText: '【教材来源1】《人教版高中英语必修第一册》Unit 5，第69页', bodyParts: [], extraHeaderTexts: []},
];
it('逐字复写完整来源头 → 命中', () => {
assert.equal(hasHeaderDump('demand 的音标是 /dɪˈmɑːnd/。【教材来源1】《人教版高中英语必修第一册》Unit 5，第69页', heads), true);
});
it('普通句末标记、正常书名页码引用不触发', () => {
assert.equal(hasHeaderDump('demand 的音标是 /dɪˈmɑːnd/。【教材来源1】', heads), false);
assert.equal(hasHeaderDump('见《人教版高中英语必修第一册》第69页。', heads), false);
assert.equal(hasHeaderDump('demand 的音标是 /dɪˈmɑːnd/。', heads), false);
});
it('validateFinalAnswer：倾倒答案走 abnormal_answer（备用线可恢复）', async () => {
await assert.rejects(
validateFinalAnswer('【教材来源1】《人教版高中英语必修第一册》Unit 5，第69页\n示意图文字……', 'stop', {
diagrams: false, sentSources: heads,
}),
(e) => e.code === 'abnormal_answer',
);
});
it('validateFinalAnswer：合法摘抄教材正文不触发护栏', async () => {
const out = await validateFinalAnswer('demand 的音标是 /dɪˈmɑːnd/。', 'stop', {
diagrams: false, sentSources: heads,
});
assert.ok(out.includes('/dɪˈmɑːnd/'));
});
});

// ---------- C5：尾部问答回显清理 ----------
describe('stripTrailingPromptEcho（GPT-A 裁决 7，纯函数）', () => {
const CTX = {
question: '集合有哪些表示方法？',
topicQuestion: '',
faqQuestion: '集合有哪些表示方法？',
faqAnswer: '列举法和描述法。',
};
it('精确尾部 echo 可清除：答文等于 FAQ 答案', () => {
const ans = '集合的表示方法有列举法和描述法。\n用户问题：集合有哪些表示方法？\n答：列举法和描述法。';
assert.equal(stripTrailingPromptEcho(ans, CTX), '集合的表示方法有列举法和描述法。');
});
it('答文等于前文已完成的答案段也可清除', () => {
const ans = '列举法和描述法。\n\n用户问题：集合有哪些表示方法？\n答：列举法和描述法。';
assert.equal(stripTrailingPromptEcho(ans, CTX), '列举法和描述法。');
});
it('末尾多个 echo 块逐个清除', () => {
const ans = '列举法和描述法。\n用户问题：集合有哪些表示方法？\n答：列举法和描述法。\n用户问题：集合有哪些表示方法？\n答：列举法和描述法。';
assert.equal(stripTrailingPromptEcho(ans, CTX), '列举法和描述法。');
});
it('不同问题不误删', () => {
const ans = '列举法和描述法。\n用户问题：函数有哪些表示方法？\n答：解析法、列表法、图象法。';
assert.equal(stripTrailingPromptEcho(ans, CTX), ans);
});
it('普通 FAQ 答案作正文不误删（不在尾部 echo 位置）', () => {
const ans = '答：列举法和描述法。\n这是集合的两种表示方法。';
assert.equal(stripTrailingPromptEcho(ans, CTX), ans);
});
it('合法引用、代码示例不误删', () => {
const withCite = '集合的表示方法有列举法和描述法。';
assert.equal(stripTrailingPromptEcho(withCite, CTX), withCite);
const code = '示例代码：\n```js\n用户问题：集合有哪些表示方法？\n答：列举法\n```\n以上是代码。';
assert.equal(stripTrailingPromptEcho(code, CTX), code);
});
it('精确命中本轮问句、答文不同 → 抛 abnormal_answer，不做模糊截断', () => {
const ans = '列举法和描述法。\n用户问题：集合有哪些表示方法？\n答：只有列举法。';
assert.throws(
() => stripTrailingPromptEcho(ans, CTX),
(e) => e.code === 'abnormal_answer',
);
});
it('问句只忽略空白和一个末尾问号：多一个问号就不匹配', () => {
const ans = '列举法和描述法。\n用户问题：集合有哪些表示方法？？\n答：列举法和描述法。';
assert.equal(stripTrailingPromptEcho(ans, CTX), ans, '两个问号与白名单不逐字对应');
});
it('用户明确要求问答格式时不裁剪', () => {
const ctx = {...CTX, question: '请用问答格式讲讲集合的表示方法'};
const ans = '列举法和描述法。\n用户问题：集合有哪些表示方法？\n答：列举法和描述法。';
assert.equal(stripTrailingPromptEcho(ans, ctx), ans);
});
it('validateFinalAnswer：只剩 echo 块、剪后无正文 → abnormal_answer', async () => {
await assert.rejects(
validateFinalAnswer('用户问题：集合有哪些表示方法？\n答：列举法和描述法。', 'stop', {
diagrams: false, echoContext: CTX,
}),
(e) => e.code === 'abnormal_answer',
);
});
it('validateFinalAnswer：清理后再跑分隔符处理和正文检查', async () => {
const out = await validateFinalAnswer('列举法和描述法。\n用户问题：集合有哪些表示方法？\n答：列举法和描述法。\n\n---\n', 'stop', {
diagrams: false, echoContext: CTX,
});
assert.equal(out, '列举法和描述法。');
});
});

// ---------- C1：存档候选快照（JSON / SSE） ----------
describe('C1 saveTurn 存档候选快照（GPT-A 裁决 5）', () => {
async function runCase({ answer, stream, conversationId}) {
const daoStub = require.cache[require.resolve('../src/db/dao.js')].exports;
const calls = [];
const origAdd = daoStub.addMessage;
const origGet = daoStub.getConversation;
const origTitle = daoStub.updateConversationTitle;
const titleCalls = [];
daoStub.addMessage = async (...args) => { calls.push(args); return {};};
daoStub.updateConversationTitle = async (...args) => { titleCalls.push(args); return { id: 1};};
routeAskAnswer = answer;
try {
const res = await callAsk({ question: '集合的定义是什么', conversationId, stream});
const assistantCall = calls.find((c) => c[2] === 'assistant');
return { res, calls, assistantCall, titleCalls};
} finally {
daoStub.addMessage = origAdd;
daoStub.getConversation = origGet;
daoStub.updateConversationTitle = origTitle;
}
}
it('JSON verified：metadata 同时写核验引用＋全部候选＋状态', async () => {
const { res, assistantCall} = await runCase({ answer: '桩回答【教材来源1】', conversationId: 1});
assert.ok(res.jsonBody, '应返回 JSON');
assert.deepEqual(res.jsonBody.kbRefs, [{...routeSearchRefs[0], sourceNo: 1}]);
assert.deepEqual(res.jsonBody.kbCandidates, [{...routeSearchRefs[0]}]);
assert.equal(res.jsonBody.citationStatus, 'verified');
assert.deepEqual(assistantCall[4], {
kbRefs: [{...routeSearchRefs[0], sourceNo: 1}],
kbCandidates: [{...routeSearchRefs[0]}],
citationStatus: 'verified',
});
});
it('JSON unverified：核验为空但候选仍存档', async () => {
const { assistantCall} = await runCase({ answer: '桩回答没有写标记', conversationId: 1});
assert.deepEqual(assistantCall[4], {
kbRefs: [],
kbCandidates: [{...routeSearchRefs[0]}],
citationStatus: 'unverified',
});
});
it('JSON none：无候选时 kbCandidates 为空数组', async () => {
const saved = routeSearchRefs;
routeSearchRefs = [];
try {
const { assistantCall, res} = await runCase({ answer: '桩回答【教材来源1】', conversationId: 1});
assert.equal(res.jsonBody.citationStatus, 'none');
assert.deepEqual(assistantCall[4], { kbRefs: [], kbCandidates: [], citationStatus: 'none'});
} finally {
routeSearchRefs = saved;
}
});
it('SSE verified：done 事件带清理后答案与候选，存档同 JSON', async () => {
const { res, assistantCall} = await runCase({ answer: '桩回答【教材来源1】', stream: true, conversationId: 1});
const done = res.events.find((e) => e.type === 'done');
assert.ok(done, '应有 done 事件');
assert.equal(done.data.answer, '桩回答【教材来源1】');
assert.deepEqual(done.data.kbRefs, [{...routeSearchRefs[0], sourceNo: 1}]);
assert.deepEqual(done.data.kbCandidates, [{...routeSearchRefs[0]}]);
assert.equal(done.data.citationStatus, 'verified');
assert.deepEqual(assistantCall[4].kbCandidates, [{...routeSearchRefs[0]}]);
});
it('SSE unverified：done 事件状态 unverified，候选仍在', async () => {
const { res, assistantCall} = await runCase({ answer: '桩回答没有写标记', stream: true, conversationId: 1});
const done = res.events.find((e) => e.type === 'done');
assert.equal(done.data.citationStatus, 'unverified');
assert.deepEqual(done.data.kbCandidates, [{...routeSearchRefs[0]}]);
assert.deepEqual(assistantCall[4].kbCandidates, [{...routeSearchRefs[0]}]);
});
it('旧消息缺候选兼容：拒答路径 saveTurn 只传 5 参，不炸、user 消息照常存', async () => {
const providersStub = require.cache[require.resolve('../src/ai/providers.js')].exports;
const daoStub = require.cache[require.resolve('../src/db/dao.js')].exports;
const calls = [];
const origAdd = daoStub.addMessage;
const origClassify = routeClassify;
daoStub.addMessage = async (...args) => { calls.push(args); return {}; };
routeClassify = async () => '否';
try {
const res = await callAsk({ question: '今天天气怎么样', conversationId: 1 });
assert.ok(res.jsonBody, '拒答应返回 JSON');
assert.equal(res.jsonBody.answer, realProviders.REFUSAL_ANSWER);
const assistantCall = calls.find((c) => c[2] === 'assistant');
assert.ok(assistantCall, '拒答也应存档');
assert.equal(assistantCall[4], undefined, '无引用状态时 metadata 未定义（旧形状）');
} finally {
daoStub.addMessage = origAdd;
routeClassify = origClassify;
}
});
});

// ---------- C2：展示身份归并 ----------
describe('C2 mergeSourcesByIdentity（GPT-A 裁决 6）', () => {
const row = (book, chapter, section, ps, pe, text) => ({ book, chapter, section, page_start: ps, page_end: pe, text});
it('fig/txt 同身份合成一条，正文片段全保留', () => {
const merged = mergeSourcesByIdentity([
row('数学必修一', '第一章', '', 3, 4, '集合韦恩图'),
row('数学必修一', '第一章', '', 3, 4, '列举法定义正文。'),
]);
assert.equal(merged.length, 1);
assert.ok(merged[0].text.includes('韦恩图'), '插图正文须保留');
assert.ok(merged[0].text.includes('列举法定义'), '文字正文须保留');
assert.deepEqual(merged[0].bodyParts, ['集合韦恩图', '列举法定义正文。']);
});
it('[24,24] 与 [24,25] 是不同范围，不得合并', () => {
const merged = mergeSourcesByIdentity([
row('数学必修二', '第六章', '', 24, 24, '向量定义 p24。'),
row('数学必修二', '第六章', '', 24, 25, '向量定义 p24-25。'),
]);
assert.equal(merged.length, 2);
});
it('缺失结束页按起始页；空白/书名不做模糊合并', () => {
const merged = mergeSourcesByIdentity([
row('数学必修一', '第一章', '', 3, undefined, '甲'),
row('数学必修一', '第一章', '', 3, 3, '乙'),
]);
assert.equal(merged.length, 1, '缺失结束页按起始页，应与 [3,3] 同身份');
const kept = mergeSourcesByIdentity([
row('数学必修一', '第一章', '', 3, 4, '甲'),
row('数学必修一（旧版）', '第一章', '', 3, 4, '乙'),
]);
assert.equal(kept.length, 2, '不同书名不得模糊合并');
});
it('searchKbContext 集成：归并在 topK 截断前，FAQ 同身份共用 sourceNo', async () => {
const origFetch = global.fetch;
const origKey = process.env.ZHIPU_API_KEY;
process.env.ZHIPU_API_KEY = 'dummy';
global.fetch = async () => ({
ok: true,
json: async () => ({ data: [{ embedding: [0.1, 0.2, 0.3]}]}),
});
try {
const r = await searchKbContext('集合有哪些表示方法？', 5, null);
// 4 行向量里 p3-4 fig/txt 应合成 1 条；p24-24 与 p24-25 各 1 条
assert.equal(r.refs.length, 2, 'FAQ 命中时应留 2 条教材来源');
assert.deepEqual(r.refs.map((x) => x.sourceNo), [1, 2], '编号连续');
const p34 = r.refs.find((x) => x.page_start === 3);
assert.equal(p34.sourceNo, 1);
assert.equal(p34.faq, true, 'FAQ 与 p3-4 教材块同身份，应共用来源 1');
const p24 = r.refs.find((x) => x.page_start === 24);
assert.ok(p24, '归并省出的名额应让 p24 进位');
assert.equal(p24.page_end, 24, 'p24-24 与 p24-25 不同范围，此处应为 p24-24');
assert.ok(r.context.includes('【教材来源1】'), 'context 编号与 refs 一致');
assert.ok(!r.context.includes('【教材来源3】'), 'FAQ 不得另占一个编号');
const s1 = r.sentSources.find((s) => s.sourceNo === 1);
assert.ok(s1.bodyParts.some((t) => t.includes('韦恩图')), '插图正文须在核验材料里');
assert.ok(s1.bodyParts.some((t) => t.includes('列举法定义')), '文字正文须在核验材料里');
assert.ok(s1.bodyParts.some((t) => t.includes('列举法和描述法')), 'FAQ 答案须在核验材料里');
assert.ok(!JSON.stringify(r.refs).includes('韦恩图'), '公开 refs 不得带正文');
} finally {
global.fetch = origFetch;
if (origKey === undefined) delete process.env.ZHIPU_API_KEY;
else process.env.ZHIPU_API_KEY = origKey;
}
});
});

// ---------- C3：首轮补标题 ----------
describe('C3 deriveConversationTitle 与首轮补标题（GPT-B 裁决 7 选 A）', () => {
it('标点优先：12 字内遇句末标点停在标点处', () => {
assert.equal(deriveConversationTitle('集合有哪些表示方法？还有吗'), '集合有哪些表示方法？');
assert.equal(deriveConversationTitle('牛顿第一定律的内容是什么？请讲讲'), '牛顿第一定律的内容是什么…');
});
it('无标点超长截 12 字加省略号；短句用整句；空用默认', () => {
assert.equal(deriveConversationTitle('正六边形里向量OA等于CB怎么证明'), '正六边形里向量OA等于C…');
assert.equal(deriveConversationTitle('集合的定义是什么'), '集合的定义是什么');
assert.equal(deriveConversationTitle(' '), '新的对话');
});
it('已有会话首轮、标题仍为默认值时补标题；已有标题不覆盖', async () => {
const daoStub = require.cache[require.resolve('../src/db/dao.js')].exports;
const titleCalls = [];
const origTitle = daoStub.updateConversationTitle;
const origGet = daoStub.getConversation;
daoStub.updateConversationTitle = async (...args) => { titleCalls.push(args); return { id: 1};};
try {
routeAskAnswer = '桩回答【教材来源1】';
daoStub.getConversation = async () => ({ id: 1, title: '新的对话', messages: []});
await callAsk({ question: '集合的定义是什么', conversationId: 1});
assert.equal(titleCalls.length, 1, '首轮默认标题应补一次');
assert.deepEqual(titleCalls[0], [1, '3', '集合的定义是什么']);
titleCalls.length = 0;
daoStub.getConversation = async () => ({ id: 1, title: '已有标题', messages: []});
await callAsk({ question: '集合的定义是什么', conversationId: 1});
assert.equal(titleCalls.length, 0, '已有标题绝不覆盖');
daoStub.getConversation = async () => ({
id: 1, title: '新的对话',
messages: [{ role: 'user', content: '上一问'}],
});
await callAsk({ question: '集合的定义是什么', conversationId: 1});
assert.equal(titleCalls.length, 0, '非首轮不补标题');
} finally {
daoStub.updateConversationTitle = origTitle;
daoStub.getConversation = origGet;
}
});
});

// ---------- ask/askStream：回显清理四路共用 ----------
describe('C5 ask/askStream 共用回显清理（GPT-A 裁决 7）', () => {
const CTX = {
question: '集合有哪些表示方法？',
topicQuestion: '',
faqQuestion: '集合有哪些表示方法？',
faqAnswer: '列举法和描述法。',
};
function stubFetch(mainJson, workersJson, streamChunks) {
const orig = global.fetch;
const calls = [];
global.fetch = async (url) => {
calls.push(String(url));
const u = String(url);
if (u.includes('ai.kevinlin.us.ci')) {
return { ok: true, status: 200, headers: { get: () => null}, json: async () => workersJson};
}
if (streamChunks) {
const enc = new TextEncoder();
const queue = streamChunks.map((c) => enc.encode(c));
return {
ok: true, status: 200, headers: { get: () => null},
body: {
getReader() {
let i = 0;
return {
async read() {
if (i >= queue.length) return { done: true, value: undefined};
return { done: false, value: queue[i++]};
},
releaseLock() {},
};
},
},
};
}
return { ok: true, status: 200, headers: { get: () => null}, json: async () => mainJson};
};
const restore = () => { global.fetch = orig;};
restore.calls = calls;
return restore;
}
const sse = (obj) => 'data: ' + JSON.stringify(obj) + '\n\n';
const workersOk = (content) => ({
response: {
response: content,
choices: [{ message: { content}, finish_reason: 'stop'}],
},
});
const ECHO_ANSWER = '列举法和描述法。【教材来源1】\n用户问题：集合有哪些表示方法？\n答：列举法和描述法。';
it('ask()：主线路尾部 echo 被清理后返回', async () => {
const restore = stubFetch(
{ choices: [{ message: { content: ECHO_ANSWER}, finish_reason: 'stop'}]},
workersOk('备用答案'),
);
try {
const r = await realProviders.ask({
model: 'deepseek', question: '集合有哪些表示方法？', aiKey: 'k', modelName: 'deepseek-flash',
historyMsgs: [], isBuiltinLine: false, echoContext: CTX,
});
assert.equal(r.fallback, false);
assert.equal(r.answer, '列举法和描述法。【教材来源1】');
} finally { restore();}
});
it('ask()：答文不同的 echo 触发 abnormal，不再走 Workers 恢复，直接报生成异常', async () => {
const bad = '列举法和描述法。\n用户问题：集合有哪些表示方法？\n答：只有列举法。';
const restore = stubFetch(
{ choices: [{ message: { content: bad}, finish_reason: 'stop'}]},
workersOk('列举法和描述法。'),
);
try {
await assert.rejects(
() => realProviders.ask({
model: 'deepseek', question: '集合有哪些表示方法？', aiKey: 'k', modelName: 'deepseek-flash',
historyMsgs: [], isBuiltinLine: true, echoContext: CTX,
}),
new RegExp(ABNORMAL_ANSWER_MESSAGE.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
);
assert.ok(!restore.calls.some((u) => u.includes('ai.kevinlin.us.ci')), 'Workers 地址不得被请求');
} finally { restore();}
});
it('askStream()：流式尾部 echo 被清理，done 答案即清理后文本', async () => {
const chunks = [
sse({ choices: [{ delta: { content: '列举法和描述法。\n用户问题：集合有哪些表示方法？\n答：列举法和描述法。'}}]}),
'data: [DONE]\n\n',
];
const restore = stubFetch(null, workersOk('备用答案'), chunks);
try {
const r = await realProviders.askStream({
model: 'deepseek', question: '集合有哪些表示方法？', aiKey: 'k', modelName: 'deepseek-flash',
historyMsgs: [], isBuiltinLine: false, echoContext: CTX,
onToken: () => {},
});
assert.equal(r.answer, '列举法和描述法。');
} finally { restore();}
});
});
