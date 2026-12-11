// 问答第七轮跟进回归（2026-12-10，星驰 GPT 最小送审三包裁决落地）：
// 包 1：格式 4 页码简写须同句带书名（方案 A）；包 2：课次证据门禁（登记前 veto）；
// 包 3：Q13 找词硬门（validateFinalAnswer 之后、返回之前＋流式暂存）。
// 只改 backend/src/routes/ai.js 与 backend/src/ai/providers.js；全部桩掉外部接口与数据库，不出网。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');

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
const { verifyCitations, splitSentenceUnits, parseQuestionSlots} = router._test;
const { isWordFindQuestion, extractLetterMatrices, locateWordInMatrix, extractClaimedWords, checkWordFindAnswer} = realProviders._test;

const noOf = (r) => r.verified.map((v) => v.sourceNo);
// 显式编号标记：用码点拼（避免字面量在文件写入时被剥离）。
const M = (n) => String.fromCodePoint(0x3010) + '教材来源' + n + String.fromCodePoint(0x3011);

// ---------- 包 1：格式 4 同句带书名 ----------
describe('包 1：格式 4 页码简写须同句带书名（方案 A）', () => {
const refs5354 = [{ book: '数学必修一', chapter: '第一章', section: '', page_start: 53, page_end: 54}];
const refs31 = [{ book: '数学必修二', chapter: '第六章', section: '', page_start: 31, page_end: 31}];
const Q = '这道题怎么做';
it('同句带书名认领：逗号/括号不断句', () => {
assert.deepEqual(noOf(verifyCitations('见第53至54页，《数学必修一》。', refs5354, { question: Q})), [1]);
assert.deepEqual(noOf(verifyCitations('见（第53至54页，《数学必修一》）。', refs5354, { question: Q})), [1]);
});
it('分号断句：页码与书名不在同一句不认领', () => {
assert.deepEqual(noOf(verifyCitations('见第53至54页；《数学必修一》。', refs5354, { question: Q})), []);
});
it('p. 缩写不切句：《书》p.53–54 认领', () => {
assert.deepEqual(noOf(verifyCitations('见《数学必修一》p.53–54。', refs5354, { question: Q})), [1]);
});
it('页码区间须完整覆盖：53–55 页来源只有 53–54 页不认领', () => {
assert.deepEqual(noOf(verifyCitations('见第53至55页，《数学必修一》。', refs5354, { question: Q})), []);
});
it('裸页码无书名不认领', () => {
assert.deepEqual(noOf(verifyCitations('见第53至54页。', refs5354, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见 p.53–54。', refs5354, { question: Q})), []);
assert.deepEqual(noOf(verifyCitations('见第31页。', refs31, { question: Q})), []);
});
it('同句两本书都覆盖判歧义不认领', () => {
const refs = [
{ book: '数学必修一', page_start: 53, page_end: 54},
{ book: '物理必修一', page_start: 53, page_end: 54},
];
assert.deepEqual(noOf(verifyCitations('见第53至54页，《数学必修一》《物理必修一》。', refs, { question: Q})), []);
});
it('格式 2/3 不受影响：《书名》第 X 页仍认领；显式编号不受影响', () => {
assert.deepEqual(noOf(verifyCitations('见《数学必修一》第53至54页。', refs5354, { question: Q})), [1]);
assert.deepEqual(noOf(verifyCitations('答案。' + M(1), refs5354, { question: Q})), [1]);
});
it('句单元切分：句号断句，p. 与小数不切句', () => {
const units = splitSentenceUnits('见《书》p.53。3.14 是圆周率。第85页，《书》。');
assert.equal(units.length, 3);
assert.ok(units[0].text.includes('p.53'));
assert.ok(units[1].text.includes('3.14'));
});
});

// ---------- 包 2：课次证据门禁 ----------
describe('包 2：课次证据门禁（登记前 veto）', () => {
const dirText = [
'前言',
'目录',
'第一单元',
'1 沁园春·长沙/毛泽东',
'2 立在地球边上放号/郭沫若',
'3 百合花/茹志鹃',
'第四单元',
'16 阿房宫赋/杜牧',
].join('\n');
const refs = [
{ book: '人教版高中语文必修上册', chapter: '第一单元', page_start: 3, page_end: 4, sourceNo: 1},
{ book: '人教版高中语文必修上册', chapter: '第一单元', page_start: 5, page_end: 6, sourceNo: 2},
{ book: '人教版高中语文必修下册', chapter: '目录', page_start: -3, page_end: -3, sourceNo: 3},
];
const sources = [
{ sourceNo: 1, bodyParts: ['沁园春·长沙 毛泽东 独立寒秋，湘江北去，橘子洲头。']},
{ sourceNo: 2, bodyParts: ['立在地球边上放号 郭沫若 无数的白云正在徘徊。']},
{ sourceNo: 3, bodyParts: [dirText]},
];
const opts = { question: '阿房宫赋是哪一课', sentSources: sources};
it('错课次引目录来源不认领（离线复现例 B）', () => {
const r = verifyCitations('阿房宫赋是第 1 课' + M(3) + '。', refs, opts);
assert.equal(r.status, 'unverified');
assert.deepEqual(noOf(r), []);
});
it('正确课次引目录来源认领', () => {
const r = verifyCitations('阿房宫赋是第 16 课' + M(3) + '。', refs, opts);
assert.equal(r.status, 'verified');
assert.deepEqual(noOf(r), [3]);
});
it('课名不翻倍：topicQuestion 与问题相同时只取一次（第七轮跟进收尾回归）', () => {
const slots = parseQuestionSlots('沁园春长沙是哪一课', '沁园春长沙是哪一课');
assert.equal(slots.length, 1);
assert.equal(slots[0].kind, 'lesson');
assert.equal(slots[0].lesson, '沁园春长沙');
});
it('live 条件复现：topicQuestion 与问题相同时，正确课次引目录仍认领', () => {
const r = verifyCitations('沁园春·长沙是第 1 课' + M(3) + '。', refs, { question: '沁园春·长沙是哪一课', topicQuestion: '沁园春·长沙是哪一课', sentSources: sources});
assert.equal(r.status, 'verified');
assert.deepEqual(noOf(r), [3]);
});
it('非目录来源无显式“课名＋第 N 课”记录不认领', () => {
const r = verifyCitations('阿房宫赋是第 16 课' + M(1) + '。', refs, opts);
assert.deepEqual(noOf(r), []);
});
it('未写出任何课次断言：不得仅凭显式编号认领', () => {
const r = verifyCitations('阿房宫赋在必修下册' + M(3) + '。', refs, opts);
assert.deepEqual(noOf(r), []);
});
it('同一引用单元出现不同数字不认领', () => {
const r = verifyCitations('阿房宫赋是第 16 课，沁园春·长沙是第 1 课' + M(3) + M(1) + '。', refs, opts);
assert.deepEqual(noOf(r), []);
});
it('目录中没有所问课名：该来源不应登记', () => {
const noEntry = [
{ sourceNo: 1, bodyParts: ['沁园春·长沙 毛泽东 独立寒秋。']},
{ sourceNo: 2, bodyParts: ['立在地球边上放号 郭沫若 无数的白云正在徘徊。']},
{ sourceNo: 3, bodyParts: ['前言\n目录\n第一单元\n1 沁园春·长沙/毛泽东\n2 立在地球边上放号/郭沫若']},
];
const r = verifyCitations('阿房宫赋是第 16 课' + M(3) + '。', refs, { question: '阿房宫赋是哪一课', sentSources: noEntry});
assert.deepEqual(noOf(r), []);
});
it('课名须精确匹配：“沁园春”不得匹配“沁园春·长沙”', () => {
const r = verifyCitations('沁园春是第 1 课' + M(3) + '。', refs, { question: '沁园春是哪一课', sentSources: sources});
assert.deepEqual(noOf(r), []);
});
it('非课次问题不受课次门禁影响', () => {
const r = verifyCitations('沁园春·长沙写了秋景' + M(1) + '。', refs, { question: '沁园春·长沙写了什么', sentSources: sources});
assert.deepEqual(noOf(r), [1]);
});
});

// ---------- 包 3：Q13 找词硬门 ----------
describe('包 3：Q13 找词硬门（纯函数）', () => {
const P89 = '人教版高中英语必修第一册\nWORKBOOK\n第89页其他：这是一张英语单词搜索游戏（Word Search）的插图，用于练习词汇查找。\n标注：O U P C H F M O B G J N L；R U A R B M C R A C K Z U；E L B A W T F S P H X W R；S E N S I W A S M V D S E；C Y M H T N S U R V I V E；U I S M O L H F I S Y D G；E E V A E H O F W T R A P；T S U P P L Y E T C E C A；S T R I K E A R K K H H P';
const PHONICS = '标注：ck；ch；tch；ph；sh；th；th；wh；wh；ng；qu；gu；igh；kn；mb；wr；c；c；g；g；x；x；ck：ticket、pack；ch：search、check';
const SS89 = [{ sourceNo: 1, headerText: 'h1', bodyParts: [P89]}];
const Q13 = '练习册上找单词';
const REFUSAL_NO_IMAGE = '我没有收到对应图片，现有材料只有图片描述，不能确认图片中的词。请告诉我是哪个册次、哪一页，或上传对应图片，我再帮你逐字定位。';
const REFUSAL = '这道找词题我没能在所引教材矩阵中确认这些词。请告诉我是哪个册次、哪一页，或上传对应图片，我再帮你逐字定位。';

it('找词意图识别：找词/圈词触发，列举单词不触发', () => {
assert.equal(isWordFindQuestion('练习册上找单词'), true);
assert.equal(isWordFindQuestion('在字母矩阵中找单词'), true);
assert.equal(isWordFindQuestion('圈出谜题中的动词'), true);
assert.equal(isWordFindQuestion('列出五个动词'), false);
assert.equal(isWordFindQuestion('demand 的音标是什么'), false);
});
it('矩阵提取：p89 九行网格；语音标注不是矩阵', () => {
const mx = extractLetterMatrices(SS89, null);
assert.equal(mx.length, 1);
assert.equal(mx[0].rows.length, 9);
assert.equal(mx[0].rows[0].length, 13);
assert.deepEqual(extractLetterMatrices([{ sourceNo: 2, headerText: 'h2', bodyParts: [PHONICS]}], null), []);
});
it('定位：横向正向/反向/纵向；找不到返回 null', () => {
const rows = extractLetterMatrices(SS89, null)[0].rows;
assert.deepEqual(locateWordInMatrix('CRACK', rows), { dir: 'h', row: 1, col: 6});
assert.deepEqual(locateWordInMatrix('KCARC', rows), { dir: 'hr', row: 1, col: 10});
assert.deepEqual(locateWordInMatrix('CRASH', rows), { dir: 'v', row: 0, col: 3});
assert.equal(locateWordInMatrix('TICKET', rows), null);
});
it('声称词提取：编号列表与顿号词表；去重', () => {
assert.deepEqual(extractClaimedWords('1. ticket\n2. pack\n3. ticket'), ['ticket', 'pack']);
assert.deepEqual(extractClaimedWords('可以定位到的动词有 crack、survive、trap、supply、strike。'), ['crack', 'survive', 'trap', 'supply', 'strike']);
});
it('全定位答案放行（DeepSeek 式 5/5）', () => {
const a = '根据教材给出的字母矩阵，可以逐字定位到的动词有 crack、survive、trap、supply、strike。';
const r = checkWordFindAnswer(a, { question: Q13, imageUrl: '', sentSources: SS89});
assert.equal(r.ok, true);
assert.equal(r.answer, a);
});
it('编造答案拦截：0 定位改无图拒答文案', () => {
const a = '根据提供的教材内容和图片描述，我们可以找到一些单词：\n\n1. ticket\n2. pack\n3. search\n4. check\n5. catch\n6. Dutch\n7. photo\n8. graph\n9. wish\n10. shock';
const r = checkWordFindAnswer(a, { question: Q13, imageUrl: '', sentSources: SS89});
assert.equal(r.ok, false);
assert.equal(r.answer, REFUSAL_NO_IMAGE);
});
it('编造答案拦截：有图时用标准拒答文案', () => {
const a = '1. ticket\n2. pack\n3. search';
const r = checkWordFindAnswer(a, { question: Q13, imageUrl: 'https://example.com/x.jpg', sentSources: SS89});
assert.equal(r.ok, false);
assert.equal(r.answer, REFUSAL);
});
it('视觉断言拦截：无图声称“根据提供的图片”即使词全定位也拒答', () => {
const a = '根据提供的图片，矩阵中有 crack、survive。';
const r = checkWordFindAnswer(a, { question: Q13, imageUrl: '', sentSources: SS89});
assert.equal(r.ok, false);
assert.equal(r.answer, REFUSAL_NO_IMAGE);
});
it('“图片描述”本身不算视觉断言：全定位放行', () => {
const a = '根据提供的教材内容和图片描述，矩阵中有 crack、survive。';
const r = checkWordFindAnswer(a, { question: Q13, imageUrl: '', sentSources: SS89});
assert.equal(r.ok, true);
});
it('无编号多矩阵要求澄清', () => {
const two = [
{ sourceNo: 1, headerText: 'h1', bodyParts: [P89]},
{ sourceNo: 3, headerText: 'h3', bodyParts: ['标注：E R U P T；P R E S S；S S E N O；B N O I T；S U I P R；K E E V A；F L A S C；H I P R O']},
];
const r = checkWordFindAnswer('矩阵中有 crack、survive。', { question: Q13, imageUrl: '', sentSources: two});
assert.equal(r.ok, false);
});
it('显式编号只查该编号矩阵', () => {
const two = [
{ sourceNo: 1, headerText: 'h1', bodyParts: [P89]},
{ sourceNo: 3, headerText: 'h3', bodyParts: ['标注：E R U P T；P R E S S；S S E N O；B N O I T；S U I P R；K E E V A；F L A S C；H I P R O']},
];
const a = '矩阵中有 crack、survive' + M(1) + '。';
const r = checkWordFindAnswer(a, { question: Q13, imageUrl: '', sentSources: two});
assert.equal(r.ok, true);
});
it('过半定位：未定位词删除重编号后放行', () => {
const a = '在矩阵中找到的词：\n1. crack\n2. survive\n3. ticket\n4. pack';
const r = checkWordFindAnswer(a, { question: Q13, imageUrl: '', sentSources: SS89});
assert.equal(r.ok, true);
assert.ok(r.answer.includes('1. crack'));
assert.ok(r.answer.includes('2. survive'));
assert.ok(!r.answer.includes('ticket'));
assert.ok(!r.answer.includes('pack'));
assert.ok(r.answer.includes('已略去'));
});
it('过半定位但无法安全改写（非编号列表）改拒答', () => {
const a = '矩阵中有 crack、survive、ticket、pack。';
const r = checkWordFindAnswer(a, { question: Q13, imageUrl: '', sentSources: SS89});
assert.equal(r.ok, false);
});
it('非找词问题直接放行', () => {
const a = '1. ticket\n2. pack\n3. search';
const r = checkWordFindAnswer(a, { question: 'demand 的音标是什么', imageUrl: '', sentSources: SS89});
assert.equal(r.ok, true);
});
it('找词题但未声称任何词（澄清式回答）放行', () => {
const a = '请告诉我是哪一册哪一页，我再帮你找。';
const r = checkWordFindAnswer(a, { question: Q13, imageUrl: '', sentSources: SS89});
assert.equal(r.ok, true);
});
});
