// 问答第九轮跟进：Q11 回显清理补漏＋Q12 指导块回显（2026-12-11）。
// 只测 providers.js 的纯函数清理与 ai.js 的 FAQ 直返判定；不出网、不碰数据库。
// 注：本文件故意不用字面量（muse.write 会吞该字面量，
// 见 AGENTS.md）；回显比对在 normA 里本来就去标记，结论不受影响。
// 引用核验层面的用例（需标记）另见 qa-round5-followup2-echo.test.js。
const { describe, it, before, after} = require('node:test');
const assert = require('node:assert/strict');

const realProviders = require('../src/ai/providers.js');
const {
stripTrailingPromptEcho, stripTrailingGuidance, planVerifiedEcho, validateFinalAnswer,
askCustom, ABNORMAL_ANSWER_MESSAGE,
} = realProviders._test;
const { buildProofGuidance, getVerbatimFaqAnswer } = require('../src/routes/ai.js')._test;

const CTX_Q11 = {
question: "阿房宫赋'盘盘焉，囷囷焉'是什么意思",
topicQuestion: '',
faqQuestion: '阿房宫赋里盘盘焉囷囷焉是什么意思',
faqAnswer: '盘盘，盘旋的样子；囷囷，曲折回旋的样子。整句是说阿房宫回环曲折，像蜂房、像水涡一样稠密层叠。',
};
const A11 = '盘盘焉，囷囷焉，形容阿房宫回环曲折，像蜂房、像水涡一样稠密层叠。';
const B11 = '盘盘焉，囷囷焉，形容阿房宫回环曲折，盘旋曲折。';

describe('Q11 回显清理：已实现的形状（回归锁）', () => {
it('T1：尾部回显＋完全重复（带答：）剥掉', () => {
const raw = `${A11}\n\n用户问题：阿房宫赋'盘盘焉，囷囷焉'是什么意思\n答：${A11}`;
assert.equal(stripTrailingPromptEcho(raw, CTX_Q11), A11);
});
it('T2：尾部回显＋完全重复（FAQ 问法）剥掉', () => {
const raw = `${A11}\n\n用户问题：阿房宫赋里盘盘焉囷囷焉是什么意思\n答：${A11}`;
assert.equal(stripTrailingPromptEcho(raw, CTX_Q11), A11);
});
it('T3：中部回显＋重复＋后有正文抛 abnormal', () => {
const raw = `${A11}\n\n用户问题：阿房宫赋'盘盘焉，囷囷焉'是什么意思\n答：${A11}\n\n这是补充说明。`;
assert.throws(() => stripTrailingPromptEcho(raw, CTX_Q11), (e) => e.code === 'abnormal_answer');
});
it('T4：尾部回显＋重复内容不同抛 abnormal', () => {
const raw = `${A11}\n\n用户问题：阿房宫赋'盘盘焉，囷囷焉'是什么意思\n答：${B11}`;
assert.throws(() => stripTrailingPromptEcho(raw, CTX_Q11), (e) => e.code === 'abnormal_answer');
});
it('T6：干净答案不动', () => {
assert.equal(stripTrailingPromptEcho(A11, CTX_Q11), A11);
});
it('planVerifiedEcho 与 strip 一致：T1 verified、T6 verified', () => {
const t1 = `${A11}\n\n用户问题：阿房宫赋'盘盘焉，囷囷焉'是什么意思\n答：${A11}`;
assert.equal(planVerifiedEcho(t1, CTX_Q11).verified, true);
assert.equal(planVerifiedEcho(A11, CTX_Q11).verified, true);
});
});

// T5 与指导块回显：GPT 裁决四点均选 A（须修改后通过），按裁决落盘。
describe('T5：无引导词尾块（裁决点 2 选 A）', () => {
it('T5：尾部回显＋完全重复、无答：剥掉', () => {
const raw = `${A11}\n\n用户问题：阿房宫赋'盘盘焉，囷囷焉'是什么意思\n${A11}`;
assert.equal(stripTrailingPromptEcho(raw, CTX_Q11), A11);
});
it('T5b：无引导词、答文不同抛 abnormal', () => {
const raw = `${A11}\n\n用户问题：阿房宫赋'盘盘焉，囷囷焉'是什么意思\n${B11}`;
assert.throws(() => stripTrailingPromptEcho(raw, CTX_Q11), (e) => e.code === 'abnormal_answer');
});
it('T5c：无引导词、问句不在白名单不剥', () => {
const raw = `${A11}\n\n用户问题：阿房宫赋是什么意思\n${A11}`;
assert.equal(stripTrailingPromptEcho(raw, CTX_Q11), raw);
});
it('T5d：弯引号回显对上（问句引号格式不同）', () => {
const raw = `${A11}\n\n用户问题：阿房宫赋“盘盘焉，囷囷焉”是什么意思\n${A11}`;
assert.equal(stripTrailingPromptEcho(raw, CTX_Q11), A11);
});
it('T5e：f′(x) 撇号不被删——带撇号问句回显仍对上，丢撇号的问句不对上', () => {
const ctx = { question: "f'(x)是什么意思", topicQuestion: '', faqQuestion: '', faqAnswer: '' };
const ans = "f'(x)是导数。";
const raw = `${ans}\n\n用户问题：f'(x)是什么意思\n${ans}`;
assert.equal(stripTrailingPromptEcho(raw, ctx), ans);
const raw2 = `${ans}\n\n用户问题：f(x)是什么意思\n${ans}`;
assert.equal(stripTrailingPromptEcho(raw2, ctx), raw2);
});
it('T5f：问句与答文同行（无换行分界）不剥', () => {
const raw = `${A11}\n\n用户问题：阿房宫赋'盘盘焉，囷囷焉'是什么意思 ${A11}`;
assert.equal(stripTrailingPromptEcho(raw, CTX_Q11), raw);
});
});

describe('Q12 指导块尾串（裁决点 3 选 A）', () => {
const Q12 = '正六边形里向量 OA 等于 CB 怎么证明';
const GUIDANCE = buildProofGuidance(Q12, '', [{}]);
const PROOF = '要证明 OA→＝CB→，先以 O 为原点建立坐标系。A＝(r，0)，B＝(r/2，√3·r/2)，C＝(−r/2，√3·r/2)。OA→＝(r，0)，CB→＝(r，0)，故相等。';
const tail3 = GUIDANCE.split('\n').filter(Boolean).slice(2).join('\n');
it('G1：完整指导块尾串剥掉', () => {
const raw = `${PROOF}\n\n${GUIDANCE}`;
const out = stripTrailingGuidance(raw, GUIDANCE);
assert.equal(out, PROOF);
assert.equal(out.includes('证明步骤要求'), false);
});
it('G2：q12-2 三段尾串剥掉（q12Proof＋自查＋引用说明）', () => {
const raw = `${PROOF}\n\n---\n\n${tail3}`;
assert.equal(stripTrailingGuidance(raw, GUIDANCE), PROOF);
});
it('G3：不含指导块的答案不动', () => {
assert.equal(stripTrailingGuidance(PROOF, GUIDANCE), PROOF);
});
it('G4：validateFinalAnswer 剥指导尾串后返回干净证明', async () => {
const raw = `${PROOF}\n\n---\n\n${tail3}`;
const out = await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: null, sentSources: [], proofGuidance: GUIDANCE });
assert.equal(out, PROOF);
});
it('G5：只剩指导块时剥后无正文走 abnormal', async () => {
await assert.rejects(() => validateFinalAnswer(GUIDANCE, 'stop', { diagrams: false, echoContext: null, sentSources: [], proofGuidance: GUIDANCE }), (e) => e.code === 'abnormal_answer');
});
it('G6：length 截断不靠剥尾挽救，仍抛 abnormal', async () => {
await assert.rejects(() => validateFinalAnswer(`${PROOF}\n\n${tail3}`, 'length', { diagrams: false, echoContext: null, sentSources: [], proofGuidance: GUIDANCE }), (e) => e.code === 'abnormal_answer');
});
});

describe('FAQ 逐字直返（裁决点 1 选 A，< 0.15）', () => {
const FAQ98 = {
question: '阿房宫赋里盘盘焉囷囷焉是什么意思',
answer: '盘盘，盘旋的样子；囷囷，曲折回旋的样子。“盘盘焉，囷囷焉，蜂房水涡”整体形容阿房宫回环曲折，像蜂房、像水涡一样稠密层叠。',
distance: 0.0524419263733004,
sourceNo: 1,
};
const MARK1 = '【教材来源' + '1】';
it('V1：Q11 浏览器问法直返核定答案', () => {
assert.equal(getVerbatimFaqAnswer("阿房宫赋'盘盘焉，囷囷焉'是什么意思", '', FAQ98), FAQ98.answer + MARK1);
});
it('V2：Q11 离线问法直返', () => {
assert.equal(getVerbatimFaqAnswer('阿房宫赋里盘盘焉囷囷焉是什么意思', '', FAQ98), FAQ98.answer + MARK1);
});
it('V3：错配问句（只问蜂房水涡）不直返', () => {
assert.equal(getVerbatimFaqAnswer('阿房宫赋里蜂房水涡是什么意思', '', FAQ98), null);
});
it('V4：距离 0.15 不直返（走候选路径），0.149 直返', () => {
assert.equal(getVerbatimFaqAnswer("阿房宫赋'盘盘焉，囷囷焉'是什么意思", '', { ...FAQ98, distance: 0.15 }), null);
assert.equal(getVerbatimFaqAnswer("阿房宫赋'盘盘焉，囷囷焉'是什么意思", '', { ...FAQ98, distance: 0.149 }), FAQ98.answer + MARK1);
});
it('V5：证明题不直返', () => {
const faqProof = { question: '正六边形里向量 OA 等于 CB 怎么证明', answer: '坐标法证明。', distance: 0.05, sourceNo: 1 };
assert.equal(getVerbatimFaqAnswer('正六边形里向量 OA 等于 CB 怎么证明', '', faqProof), null);
});
it('V6：Q7  exact 问法直返', () => {
const faq97 = { question: '106 号以后有没有写价层电子排布', answer: '本教材该周期表：1～105 号元素格含价层电子排布，106 Sg 至 118 Og 格未列出价层电子排布。', distance: 0.09469, sourceNo: 1 };
assert.equal(getVerbatimFaqAnswer('106 号以后有没有写价层电子排布', '', faq97), faq97.answer + MARK1);
});
});

describe('内置线路 max_tokens（裁决点 4 选 A；供应商上限 1024，2048 遭 400 拒绝）', () => {
const ENDPOINT = 'https://open.bigmodel.cn/api/paas/v4';
let captured = null;
let prevFetch;
before(() => {
prevFetch = global.fetch;
global.fetch = async (url, opts) => {
captured = JSON.parse(opts.body);
return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ choices: [{ message: { content: 'ok' }, finish_reason: 'stop' }] }) };
};
});
after(() => { global.fetch = prevFetch; });
it('M1：传 maxTokens 时请求体带 max_tokens=1024', async () => {
captured = null;
const r = await askCustom({ question: '你好', aiKey: 'k', endpoint: ENDPOINT, modelName: 'glm-4v-flash', historyMsgs: [], maxTokens: 1024 });
assert.equal(r.text, 'ok');
assert.equal(captured.max_tokens, 1024);
});
it('M2：不传 maxTokens 时请求体不带该字段（不改其他供应商）', async () => {
captured = null;
await askCustom({ question: '你好', aiKey: 'k', endpoint: ENDPOINT, modelName: 'glm-4v-flash', historyMsgs: [] });
assert.equal('max_tokens' in captured, false);
});
});
