// 问答第五轮跟进二回归（2026-12-10，GPT 裁决：B1＋补全后 B2 合成方案）：
// 改动 A：格式 4 页码正则收窄（必须消费“页”，“分隔符＋结束页”整体出现；
// p/pp 前后界防词内子串与回退）；改动 B：格式 1 元素名枚举守卫
// （veto 先于全部登记入口、P1 同义问法、序号＋中文名＋可选符号解析、
// 事实项绑定与完整覆盖、枚举判定、多来源歧义与证据来源对应）。
// 只改 backend/src/routes/ai.js；全部桩掉外部接口与数据库，不出网。
// N1/N5/P1/P2 用真实验收 fixture（backend/test/fixtures/
// round5-followup2-citation.json，源自 textbook-screening/
// q7-faq-acceptance/retrieval.json + validated.json）。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const realProviders = require('../src/ai/providers.js');

function stubModule(resolvedPath, exportsObj) {
require.cache[resolvedPath] = {
id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
};
}
stubModule(require.resolve('../src/db/dao.js'), {
getSettings: async () => ({}),
getConversation: async () => ({ id: 1, title: '新的对话', messages: []}),
createConversation: async () => ({ id: 99}),
addMessage: async () => ({}),
updateConversationTitle: async () => ({ id: 1}),
});
stubModule(require.resolve('../src/ai/providers.js'), {
ask: async () => ({ answer: '桩回答', thinkSeconds: 0, webSearched: false}),
askStream: async () => ({ answer: '桩回答', thinkSeconds: 0, webServed: false}),
listModels: async () => [],
isTimeSensitive: realProviders.isTimeSensitive,
isNewsQuestion: realProviders.isNewsQuestion,
stripTrailingSeparators: realProviders.stripTrailingSeparators,
classifyRelevance: async () => '',
answerHasProse: realProviders.answerHasProse,
MAINLINE_RETRY_CONFIG: realProviders.MAINLINE_RETRY_CONFIG,
REFUSAL_ANSWER: realProviders.REFUSAL_ANSWER,
});
const kbReal = require('../src/routes/kb.js');
stubModule(require.resolve('../src/routes/kb.js'), {
searchKbContext: async () => ({ context: '教材块', refs: [], faq: null, sentSources: []}),
buildRetrievalQuery: (q) => q,
isSmallTalk: kbReal.isSmallTalk,
isAnaphoricQuestion: kbReal.isAnaphoricQuestion,
resolveFollowUp: kbReal.resolveFollowUp,
needsRetrievalContext: kbReal.needsRetrievalContext,
});
const router = require('../src/routes/ai.js');
const { verifyCitations, checkElementTriples, parseElementTriples} = router._test;

const FIX = JSON.parse(fs.readFileSync(
path.join(__dirname, 'fixtures', 'round5-followup2-citation.json'), 'utf-8'));
// 生产调用点（ai.js:854/:894）原样：question＋topicQuestion＋faqQuestion＋sentSources。
const replayOpts = (fixKey) => ({
question: FIX[fixKey].question,
topicQuestion: '',
faqQuestion: FIX[fixKey].faqQuestion || '',
sentSources: FIX[fixKey].sentSources,
});
const noOf = (r) => r.verified.map((v) => v.sourceNo);
// 显式编号标记：用码点拼（避免字面量 【教材来源N】 在文件写入时被剥离）。
const M = (n) => String.fromCodePoint(0x3010) + '教材来源' + n + String.fromCodePoint(0x3011);

// ---------- 真实 fixture：N1/N5/P1/P2 全量重放 ----------
describe('N1/N5 真实原答全量重放（裁决第 4 节第 1 项）', () => {
it('N1 原问题无“出”字；原答 status unverified、verified []', () => {
assert.equal(FIX.N1.question, '106 号以后有没有写价层电子排布');
const r = verifyCitations(FIX.N1.zhipuValidated[0], FIX.N1.refs, replayOpts('N1'));
assert.equal(r.status, 'unverified');
assert.deepEqual(r.verified, []);
});
it('N5 原答序号/名称/符号关系全错；status unverified、verified []', () => {
assert.equal(FIX.N5.question, '109、110 号元素的中文名分别是什么');
// N5 原答：109 𬭸（Ds）、110 𬭮（Rg）；本轮来源 3 只有 106–108
assert.ok(FIX.N5.zhipuValidated[0].includes('109号元素的中文名是𬭸（Ds）'));
const r = verifyCitations(FIX.N5.zhipuValidated[0], FIX.N5.refs, replayOpts('N5'));
assert.equal(r.status, 'unverified');
assert.deepEqual(r.verified, []);
});
it('N5 守卫不用 FAQ 问句定所问序号：FAQ 问的是 106–108，N5 问的是 109/110', () => {
assert.equal(FIX.N5.faqQuestion, '106、107、108 号元素的中文名分别是什么');
const c = checkElementTriples(FIX.N5.zhipuValidated[0], replayOpts('N5'));
assert.equal(c.applicable, true);
assert.equal(c.veto, true);
});
});

describe('P1/P2 正确枚举各三份共六份保持 [3]（裁决第 4 节第 2 项）', () => {
it('P1 三份智谱原答均保持 [3]（同义问法“分别叫什么名字”适用守卫）', () => {
assert.equal(FIX.P1.question, '106、107、108号元素分别叫什么名字');
for (const ans of FIX.P1.zhipuValidated) {
const r = verifyCitations(ans, FIX.P1.refs, replayOpts('P1'));
assert.deepEqual(noOf(r), [3]);
assert.equal(r.status, 'verified');
}
});
it('P2 三份智谱原答均保持 [3]（含引号写法与半角括号写法）', () => {
for (const ans of FIX.P2.zhipuValidated) {
const r = verifyCitations(ans, FIX.P2.refs, replayOpts('P2'));
assert.deepEqual(noOf(r), [3]);
}
});
it('去标记后同源完整覆盖仍能结构化认领 [3]', () => {
for (const key of ['P1', 'P2']) {
for (const ans of FIX[key].zhipuValidated) {
const bare = ans.replace(new RegExp('【教材来源\\d+】', 'g'), '');
assert.ok(!bare.includes('教材来源'), '标记应已去掉');
const r = verifyCitations(bare, FIX[key].refs, replayOpts(key));
assert.deepEqual(noOf(r), [3], `${key} 去标记后应结构化认领`);
}
}
});
it('守卫不用 FAQ 问句：P1 原问题配错配 FAQ 问句仍认领 [3]', () => {
const r = verifyCitations(FIX.P1.zhipuValidated[0], FIX.P1.refs, {
question: FIX.P1.question,
topicQuestion: '',
faqQuestion: '109、110号元素的中文名分别是什么',
sentSources: FIX.P1.sentSources,
});
assert.deepEqual(noOf(r), [3]);
});
});

// ---------- 改动 A：格式 4 正则 ----------
describe('改动 A：格式 4 页码正则收窄', () => {
const refs5354 = [{ book: '数学必修一', chapter: '第一章', section: '', page_start: 53, page_end: 54}];
const refs31 = [{ book: '数学必修二', chapter: '第六章', section: '', page_start: 31, page_end: 31}];
const refs107 = [{ book: '化学必修一', chapter: '附录', section: '', page_start: 107, page_end: 107}];
const refs108 = [{ book: '化学必修一', chapter: '第四章', section: '', page_start: 108, page_end: 108}];
const Q = '这道题怎么做';
it('不收（第七轮跟进 GPT 裁决包 1）：裸页码简写无书名一律不认领', () => {
assert.deepEqual(noOf(verifyCitations('见第53至54页。', refs5354, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见教材 p53–54。', refs5354, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见必修二 p31。', refs31, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见 p.53–54。', refs5354, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见 pp.53–54。', refs5354, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见教材p53–54。', refs5354, { question: Q})), []);
});
it('不收：第107至118号 / 第106号元素 / 第53 / 第53 54页', () => {
assert.deepEqual(noOf(verifyCitations('第107至118号元素', refs108, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('第106号元素', refs108, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见第53。', refs5354, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见第53 54页。', refs5354, { question: Q})), []);
});
it('回溯边界：p107至118号不得回退成 p107；app108 不收；单写 p107 也不收（无书名）', () => {
assert.deepEqual(noOf(verifyCitations('见 p107至118号。', refs107, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见 app108。', refs108, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见 p107。', refs107, { question: Q})), []);
});
it('第107至118号元素第108页：后面第108页无书名也不认领', () => {
const r = verifyCitations('第107至118号元素第108页', refs108, { question: Q});
assert.deepEqual(noOf(r), []);
});
it('命中多本书仍判歧义、不收', () => {
const r = verifyCitations('见第53至54页。', [
{ book: '数学必修一', page_start: 53, page_end: 54},
{ book: '物理必修一', page_start: 53, page_end: 54},
], { question: Q});
assert.deepEqual(noOf(r), []);
});
});

// ---------- 改动 B：解析 ----------
describe('改动 B：自然语言解析（序号＋中文名＋可选符号）', () => {
it('紧凑写法 106 Sg 𬭳', () => {
assert.deepEqual(parseElementTriples('106 Sg 𬭳'), [{ num: 106, sym: 'Sg', name: '𬭳'}]);
});
it('106号元素是𬭳（Sg）', () => {
assert.deepEqual(parseElementTriples('106号元素是𬭳（Sg）'), [{ num: 106, sym: 'Sg', name: '𬭳'}]);
});
it('106号元素的中文名是“𬭳”（Sg）：含引号、空白及中英文括号', () => {
assert.deepEqual(
parseElementTriples('106 号元素的中文名是 “𬭳” (Sg)'),
[{ num: 106, sym: 'Sg', name: '𬭳'}],
);
assert.deepEqual(
parseElementTriples('106号元素的中文名是“𬭳”（Sg）'),
[{ num: 106, sym: 'Sg', name: '𬭳'}],
);
});
it('无符号写法：106号元素𬭳 / 106号元素的中文名是𬭳', () => {
assert.deepEqual(parseElementTriples('106号元素𬭳'), [{ num: 106, sym: null, name: '𬭳'}]);
assert.deepEqual(parseElementTriples('106号元素的中文名是𬭳'), [{ num: 106, sym: null, name: '𬭳'}]);
});
it('括号内符号在前：106号元素（Sg，𬭳）', () => {
assert.deepEqual(parseElementTriples('106号元素（Sg，𬭳）'), [{ num: 106, sym: 'Sg', name: '𬭳'}]);
});
it('不误认：106号元素周期表 / 106 Sg 至 118 Og 格', () => {
assert.deepEqual(parseElementTriples('106号元素周期表中的位置'), []);
assert.deepEqual(parseElementTriples('106 Sg 至 118 Og 格未列出价层电子排布'), []);
});
it('中文名单字按码点处理：𬭳（U+2CB73）算 1 个码点', () => {
assert.equal(Array.from('𬭳').length, 1);
assert.equal(parseElementTriples('106号元素是𬭳（Sg）')[0].name, '𬭳');
});
});

// ---------- 改动 B：守卫（veto / 完整覆盖 / 事实项绑定 / 来源绑定） ----------
describe('改动 B：元素名守卫', () => {
const Q7 = '106、107、108号元素的中文名分别是什么';
const ROWS = '104 Rf 𬬻* (6d²7s²) [265]\n105 Db 𬭊* (6d³7s²) [268]\n106 Sg 𬭳* [271]\n107 Bh 𬭛* [270]\n108 Hs 𬭶* [277]\n109 Mt 鿏* [276]\n110 Ds 𫟼* [281]\n111 Rg 𬬭* [280]';
const refs = [
{ sourceNo: 1, book: '化学必修一', chapter: '附录', section: '', page_start: 129, page_end: 129},
{ sourceNo: 2, book: '化学必修一', chapter: '附录', section: '', page_start: 133, page_end: 133},
];
const FAQ_LINE = '106 号𬭳（Sg）、107 号𬭛（Bh）、108 号𬭶（Hs）';
const sent = (parts1, parts2) => ([
{ sourceNo: 1, headerText: '《化学必修一》附录，第129页', bodyParts: parts1},
{ sourceNo: 2, headerText: '《化学必修一》附录，第133页', bodyParts: parts2 || []},
]);
const opts = (s) => ({ question: Q7, sentSources: s});

it('veto 堵住全部登记入口：错位枚举＋裸标记／书名页码／简写页码／长句原文命中均不认领', () => {
const wrong = '106 号𬬻（Sg）、107 号𬭊（Bh）、108 号𬭳（Hs）。';
const quote = '一般地把集合的所有元素一一列举出来并用花括号括起来表示集合的方法叫做列举法。';
const cases = [
`${wrong}${M(2)}`,
`${wrong}见《化学必修一》第133页。`,
`${wrong}见第133页。`,
`${wrong}见教材 p133。`,
`${wrong}另外，教材写道：${quote}`,
wrong,
];
for (const ans of cases) {
const r = verifyCitations(ans, refs, opts(sent([quote], [ROWS])));
assert.deepEqual(noOf(r), [], `veto 应堵住：${ans.slice(0, 30)}`);
assert.equal(r.status, 'unverified');
}
});
it('补缺项：只答 106 一项＋裸标记，不得借单项豁免认领', () => {
const r = verifyCitations('106号元素是𬭳（Sg）。' + M(2), refs, opts(sent(['相对原子质量表。'], [ROWS])));
assert.deepEqual(noOf(r), []);
});
it('冲突重复：先写正确 106、再写错误 106，不得通过', () => {
const r = verifyCitations('106号元素是𬭳（Sg），107号元素是𬭛（Bh），108号元素是𬭶（Hs），106号元素是𬬻（Sg）。', refs, opts(sent(['x'], [ROWS])));
assert.deepEqual(noOf(r), []);
assert.equal(checkElementTriples('106号元素是𬭳（Sg），106号元素是𬬻（Sg）。', opts(sent(['x'], [ROWS]))).veto, true);
});
it('同行字段交叉配对：单行轮换 106 Bh 𬭛、107 Hs 𬭶、108 Sg 𬭳 不能支持正确映射', () => {
const rotated = '106 Bh 𬭛、107 Hs 𬭶、108 Sg 𬭳';
const c = checkElementTriples('106号元素是𬭳（Sg），107号元素是𬭛（Bh），108号元素是𬭶（Hs）。', opts(sent(['x'], [rotated])));
assert.equal(c.veto, true);
assert.equal(c.claimSourceNo, null);
const r = verifyCitations('106号元素是𬭳（Sg），107号元素是𬭛（Bh），108号元素是𬭶（Hs）。', refs, opts(sent(['x'], [rotated])));
assert.deepEqual(noOf(r), []);
});
it('名称正确但符号错误：106 𬭳配 Bh 即错位', () => {
const r = verifyCitations('106号元素是𬭳（Bh），107号元素是𬭛（Bh），108号元素是𬭶（Hs）。', refs, opts(sent(['x'], [ROWS])));
assert.deepEqual(noOf(r), []);
});
it('只有名称：三项名对、无符号、无标记，仍可结构化认领 [2]', () => {
const r = verifyCitations('106号元素的中文名是𬭳，107号元素的中文名是𬭛，108号元素的中文名是𬭶。', refs, opts(sent(['x'], [ROWS])));
assert.deepEqual(noOf(r), [2]);
});
it('错误来源编号：正确枚举＋来源1标记，不认领来源 1，只认领全覆盖的来源 2', () => {
const r = verifyCitations('106号元素是𬭳（Sg），107号元素是𬭛（Bh），108号元素是𬭶（Hs）。' + M(1), refs, opts(sent(['相对原子质量表。'], [ROWS])));
assert.deepEqual(noOf(r), [2]);
});
it('多来源歧义：两来源都全覆盖、无编号不认领；编号指中一个才认领它', () => {
const both = sent([FAQ_LINE], [FAQ_LINE]);
const bare = '106号元素是𬭳（Sg），107号元素是𬭛（Bh），108号元素是𬭶（Hs）。';
assert.deepEqual(noOf(verifyCitations(bare, refs, opts(both))), []);
assert.deepEqual(noOf(verifyCitations(`${bare}${M(1)}`, refs, opts(both))), [1]);
assert.deepEqual(noOf(verifyCitations(`${bare}${M(2)}`, refs, opts(both))), [2]);
});
it('无法完整解析的枚举保持未确认：序号与名字分列、无逐项编号，不得退回裸标记通过', () => {
const r = verifyCitations('106、107、108号元素的中文名分别是𬭳、𬭛、𬭶。' + M(2), refs, opts(sent(['x'], [ROWS])));
assert.deepEqual(noOf(r), []);
assert.equal(checkElementTriples('106、107、108号元素的中文名分别是𬭳、𬭛、𬭶。' + M(2), opts(sent(['x'], [ROWS]))).veto, true);
});
it('单项问题不适用多项缺证规则，但错误映射仍 veto：P3 答错名＋标记 → []', () => {
const p3 = { question: '106号元素的中文名是什么', sentSources: sent(['x'], [ROWS])};
const wrong = verifyCitations('106号元素的中文名是𬭛。' + M(2), refs, p3);
assert.deepEqual(noOf(wrong), []);
const right = verifyCitations('106号元素的中文名是𬭳。', refs, p3);
assert.deepEqual(noOf(right), [2]);
});
it('P1 同义问法适用守卫：checkElementTriples 对“分别叫什么名字”返回 applicable', () => {
const c = checkElementTriples(FIX.P1.zhipuValidated[0], replayOpts('P1'));
assert.equal(c.applicable, true);
assert.equal(c.veto, false);
assert.equal(c.claimSourceNo, 3);
});
it('N1 问题不适用守卫：问价层电子排布，无元素名意图', () => {
const c = checkElementTriples(FIX.N1.zhipuValidated[0], replayOpts('N1'));
assert.equal(c.applicable, false);
assert.equal(c.veto, false);
});
});

// ---------- 基线不退步：demand 格式 5、普通句末标记 ----------
describe('基线不退步：demand 格式 5 与普通非枚举句末标记', () => {
it('demand 正确音标串格式 5 认领 [2]（真实回归）', () => {
const refs = [
{ book: '数学必修一', chapter: '第一章', section: '', page_start: 3, page_end: 4},
{ book: '英语必修一', chapter: 'UNIT 5', section: '', page_start: 69, page_end: 69},
];
const body = 'demand 的音标是 /dɪˈmɑːnd/，意思是要求与需求。';
const sentSources = [
{ sourceNo: 1, headerText: '', bodyParts: []},
{ sourceNo: 2, headerText: '', bodyParts: [body]},
];
for (let i = 0; i < 3; i++) {
const r = verifyCitations('demand 的音标是 /dɪˈmɑːnd/，意思是要求与需求。', refs, {
question: 'demand 的音标是什么', sentSources,
});
assert.deepEqual(noOf(r), [2], `第 ${i + 1} 次回归应认领来源 2`);
}
});
it('普通非枚举句末标记保持现有行为：纯指路回答见来源2标记', () => {
const refs = [
{ sourceNo: 1, book: '化学必修一', chapter: '附录', section: '', page_start: 129, page_end: 129},
{ sourceNo: 2, book: '化学必修一', chapter: '附录', section: '', page_start: 133, page_end: 133},
];
const r = verifyCitations('见' + M(2) + '。', refs, {
question: '106、107、108号元素的中文名分别是什么',
sentSources: [
{ sourceNo: 1, headerText: '', bodyParts: ['相对原子质量表。']},
{ sourceNo: 2, headerText: '', bodyParts: ['106 号𬭳（Sg）、107 号𬭛（Bh）、108 号𬭶（Hs）']},
],
});
assert.deepEqual(noOf(r), [2]);
});
});
