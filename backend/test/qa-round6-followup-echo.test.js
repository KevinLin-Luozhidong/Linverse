// 问答第六轮跟进：伪造对话记录尾块清理 Form C（2026-12-10 小修，
// 父级直接定，不送 GPT 审；分支 fix/qa-rework）。只测 providers.js 的清理、
// 异常处理及其调用链；不出网、不碰数据库、不登录任何网站。真实 N1 原文取自
// textbook-screening/vector-exec-20261210/round6-acceptance/results.json
//（q7x-2，done.answer 完整原文，未改问句、未删来源标记），上下文取自同目录
// acc-run.log 的 FAQ 行与 kb_faq（question/answer 逐字一致）。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const realProviders = require('../src/ai/providers.js');
const {
stripTrailingPromptEcho, validateFinalAnswer, stripTrailingSeparators,
planVerifiedEcho,
} = realProviders._test;

const resultsPath = path.join(__dirname, '..', '..', 'textbook-screening', 'vector-exec-20261210', 'round6-acceptance', 'results.json');
// 验收数据只在本地有、没进仓库：CI 干净检出时缺数据，相关用例跳过，不让加载崩掉整个 CI。
const hasRealData = fs.existsSync(resultsPath);
const RESULTS = hasRealData ? JSON.parse(fs.readFileSync(resultsPath, 'utf8')) : [];
const realDescribe = hasRealData ? describe : describe.skip;
const N1 = hasRealData ? RESULTS.find((r) => r.key === 'q7x-2') : undefined;
const N1_RAW = N1 ? N1.answer : '';
const N1_Q = '106 号以后有没有写价层电子排布';
const N1_FAQ_A = '本教材该周期表：1～105 号元素格含价层电子排布，106 Sg 至 118 Og 格未列出价层电子排布。';
const CTX_N1 = { question: N1_Q, topicQuestion: '', faqQuestion: N1_Q, faqAnswer: N1_FAQ_A};
const N1_PREFIX = '根据提供的教材内容，106号以后的元素（即Sg至Og）的价层电子排布并未列出。【教材来源2】';
// sentSources：results.json 的 retrievals 只存 bodyParts，headerText 按
// routes/kb.js:515/530 格式还原（来源 1 为普通来源头，来源 2 为 FAQ 头）。
const N1_HEADS = N1 ? [
{ headerText: '【教材来源1】《人教版高中化学必修第二册》人教版高中化学必修第二册｜附录，第133页', bodyParts: N1.retrievals[N1.retrievals.length - 1].sentSources[0].bodyParts},
{ headerText: '【候选教材资料｜教材来源2】\n出处：《人教版高中化学必修第一册》第133页', bodyParts: N1.retrievals[N1.retrievals.length - 1].sentSources[1].bodyParts},
] : [];

const CTX = {
question: '集合有哪些表示方法？', topicQuestion: '',
faqQuestion: '集合有哪些表示方法？', faqAnswer: '列举法和描述法。',
};
const PRE = '集合的表示方法有列举法和描述法。';
const Q = '集合有哪些表示方法？';
const u = (t, role) => `**${role || '用户'}**: ${t}`;
const ai = (t, role) => `**${role || 'AI'}**: ${t}`;
const dlg = (prefix, turns, opts = {}) => {
const head = opts.header === undefined? '**以下是对话记录：**': opts.header;
const sep = opts.sep === undefined? '\n\n---\n\n': opts.sep;
return `${prefix}${sep}${head}\n\n${turns.join('\n\n')}`;
};
const repeatPair = () => [u(Q), ai('列举法和描述法。')];
const thanksPair = () => [u('谢谢！'), ai('不客气！如果有其他问题，欢迎随时问我。希望我的回答对你有帮助！')];
const rejectsAbnormal = async (p) => {
await assert.rejects(p, (e) => e.code === 'abnormal_answer');
};
const throwsAbnormal = (fn) => {
assert.throws(fn, (e) => e.code === 'abnormal_answer');
};

// ---------- 1. 真实 N1 样本 q7x-2 ----------
realDescribe('真实 N1 样本 q7x-2：伪造对话记录尾块可清除', () => {
it('原文确含对话记录尾巴（fixture 自检）', () => {
assert.ok(N1_RAW.includes('**以下是对话记录：**'));
assert.ok(N1_RAW.includes('**用户**: 106 号以后有没有写价层电子排布？'));
assert.ok(N1_RAW.includes('**AI**: 根据提供的教材内容，106号以后的元素（即Sg至Og）的价层电子排布并未列出。'));
assert.ok(N1_RAW.includes('**用户**: 谢谢！'));
assert.ok(N1_RAW.includes('**AI**: 不客气！如果有其他问题，欢迎随时问我。希望我的回答对你有帮助！'));
});
it('strip 层面只删尾块（分隔符留待 validate 清理），保留前缀与来源 2', () => {
const cleaned = stripTrailingPromptEcho(N1_RAW, CTX_N1);
assert.equal(cleaned, `${N1_PREFIX}\n\n---`);
assert.equal(cleaned.includes('对话记录'), false);
assert.equal(cleaned.includes('不客气'), false);
});
it('validate：尾块清、来源 2 只剩前缀一处', async () => {
const out = await validateFinalAnswer(N1_RAW, 'stop', {
diagrams: false, echoContext: CTX_N1, sentSources: N1_HEADS,
});
assert.equal(out, N1_PREFIX);
assert.deepEqual(out.match(/【教材来源\d+】/g), ['【教材来源2】']);
assert.equal(stripTrailingSeparators(out), out, 'saveTurn 的分隔符处理对最终答案幂等');
});
it('预识别 Form C 已核实、无指令豁免（尾块不含注入句）', () => {
const plan = planVerifiedEcho(N1_RAW, CTX_N1);
assert.equal(plan.verified, true);
assert.deepEqual(plan.exemptRanges, []);
});
it('清理幂等：二次清理结果不变', async () => {
const once = await validateFinalAnswer(N1_RAW, 'stop', {
diagrams: false, echoContext: CTX_N1, sentSources: N1_HEADS,
});
const twice = await validateFinalAnswer(once, 'stop', {
diagrams: false, echoContext: CTX_N1, sentSources: N1_HEADS,
});
assert.equal(twice, once);
assert.equal(stripTrailingPromptEcho(stripTrailingPromptEcho(N1_RAW, CTX_N1), CTX_N1),
stripTrailingPromptEcho(N1_RAW, CTX_N1));
});
});

// ---------- 2. Form C 结构变体 ----------
describe('Form C 结构变体：头行/角色/分隔符写法变化仍可清除', () => {
it('无加粗头行＋半角冒号轮次', async () => {
const raw = dlg(PRE, ['用户: 集合有哪些表示方法？', 'AI: 列举法和描述法。'], { header: '以下是对话记录：'});
assert.equal(stripTrailingPromptEcho(raw, CTX), `${PRE}\n\n---`);
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}), PRE);
});
it('“以下是本次对话记录：”＋助手角色', async () => {
const raw = dlg(PRE, repeatPair().map((t) => t.replace('**AI**', '**助手**')), { header: '**以下是本次对话记录：**'});
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}), PRE);
});
it('无 --- 分隔符也可清除', async () => {
const raw = dlg(PRE, repeatPair(), { sep: '\n\n'});
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}), PRE);
});
it('裸头行“对话记录：”＋ User/Assistant', async () => {
const raw = dlg(PRE, ['User: 集合有哪些表示方法？', 'Assistant: 列举法和描述法。'], { header: '对话记录：'});
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}), PRE);
});
it('只有致谢对（无复述对）也可清除', async () => {
const raw = dlg(PRE, thanksPair());
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}), PRE);
});
it('续写对：复述对＋致谢对＋续写的新问答，整块清除', async () => {
const raw = dlg(PRE, [...repeatPair(),...thanksPair(),
u('那函数有哪些表示方法？'), ai('函数有解析法、列表法和图象法。')]);
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}), PRE);
});
it('CRLF 与空白变化可识别', async () => {
const raw = dlg(PRE, repeatPair()).replace(/\n/g, '\r\n');
const out = await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX});
assert.equal(out.replace(/\r/g, ''), PRE);
});
});

// ---------- 3. 不误删反例 ----------
describe('不误删：不是完整尾块、或用户明确要求对话/问答格式时不裁剪', () => {
it('只有问句没有回答的尾块：不裁剪', async () => {
const raw = dlg(PRE, [u(Q)]);
assert.equal(stripTrailingPromptEcho(raw, CTX), raw);
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}), raw);
});
it('只有头行、后面是普通正文：不裁剪', () => {
const raw = `${PRE}\n\n---\n\n**以下是对话记录：**\n\n这段对话很有意思。`;
assert.equal(stripTrailingPromptEcho(raw, CTX), raw);
});
it('首轮是 AI（非用户开场）：不是对话记录结构，不裁剪', () => {
const raw = dlg(PRE, [ai('列举法和描述法。'), u('谢谢！')]);
assert.equal(stripTrailingPromptEcho(raw, CTX), raw);
});
it('轮次不交替（两轮用户连着）：不裁剪', () => {
const raw = dlg(PRE, [u(Q), u('谢谢！'), ai('不客气！')]);
assert.equal(stripTrailingPromptEcho(raw, CTX), raw);
});
it('用户明确要求问答格式时不裁剪', () => {
const ctx = {...CTX, question: '请用问答格式讲讲集合的表示方法'};
const raw = dlg(PRE, repeatPair());
assert.equal(stripTrailingPromptEcho(raw, ctx), raw);
});
it('用户明确要求对话记录时不裁剪', () => {
const ctx = {...CTX, question: '请把对话记录整理发我'};
const raw = dlg(PRE, repeatPair());
assert.equal(stripTrailingPromptEcho(raw, ctx), raw);
});
it('用户明确要求复述时不裁剪', () => {
const ctx = {...CTX, question: '请复述集合的表示方法'};
const raw = dlg(PRE, repeatPair());
assert.equal(stripTrailingPromptEcho(raw, ctx), raw);
});
it('正文内对话引用（无对话记录头行）：不裁剪', async () => {
const raw = `${PRE}\n例如：\n用户：集合有哪些表示方法？\nAI：列举法和描述法。\n以上是举例。`;
assert.equal(stripTrailingPromptEcho(raw, CTX), raw);
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}), raw);
});
it('围栏内的伪造对话记录不裁剪', () => {
const code = '示例代码：\n```\n**以下是对话记录：**\n\n**用户**: 集合有哪些表示方法？\n\n**AI**: 列举法和描述法。\n```\n以上是代码。';
assert.equal(stripTrailingPromptEcho(code, CTX), code);
});
});

// ---------- 4. 核实失败：结构已认、内容不符时拒绝挽救 ----------
describe('核实失败：AI 轮答文与前缀/FAQ 不符时抛 abnormal，不做部分裁剪', () => {
it('AI 轮紧跟本轮问题但答文不同：拒绝挽救', async () => {
const raw = dlg(PRE, [u(Q), ai('只有列举法。')]);
throwsAbnormal(() => stripTrailingPromptEcho(raw, CTX));
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('AI 轮紧跟致谢轮但含新主张：拒绝挽救', async () => {
const raw = dlg(PRE, [u('谢谢！'), ai('不客气！另外，集合还有图示法。')]);
throwsAbnormal(() => stripTrailingPromptEcho(raw, CTX));
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('length 始终异常，即使 Form C 完全合格', async () => {
await rejectsAbnormal(validateFinalAnswer(dlg(PRE, repeatPair()), 'length', { diagrams: false, echoContext: CTX}));
});
});

// ---------- 5. 无有效前缀 ----------
describe('无有效前缀：不得作为成功答案返回', () => {
it('只有尾块、前缀为空 → abnormal', async () => {
const raw = dlg('', repeatPair());
assert.equal(stripTrailingPromptEcho(raw, CTX), '\n\n---');
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
});
