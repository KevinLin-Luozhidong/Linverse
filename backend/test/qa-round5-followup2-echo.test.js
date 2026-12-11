// 问答第五轮第二跟进：尾部回显清理 Form B 受限扩展（2026-12-10 GPT 裁决，
// 分支 fix/qa-rework）。只测 providers.js 的清理、异常处理及其调用链；
// 不出网、不碰数据库、不登录任何网站。真实 P0/P2/P3/P4 原文取自
// textbook-screening/q7-faq-acceptance/validated.json（完整原文，未改问句、
// 未删来源标记），上下文取自同目录 retrieval.json（与 validate.cjs 一致）。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const realProviders = require('../src/ai/providers.js');
const {
stripTrailingPromptEcho, validateFinalAnswer, stripTrailingSeparators,
planVerifiedEcho, hasInstructionLeak, FORM_B_TAIL_SENTENCE,
stripHeaderDumpLines, ABNORMAL_ANSWER_MESSAGE,
} = realProviders._test;

const FIXDIR = path.join(__dirname, '..', '..', 'textbook-screening', 'q7-faq-acceptance');
const validatedPath = path.join(FIXDIR, 'validated.json');
const retrievalPath = path.join(FIXDIR, 'retrieval.json');
// 验收数据只在本地有、没进仓库：CI 干净检出时缺数据，相关用例跳过，不让加载崩掉整个 CI。
const hasRealData = fs.existsSync(validatedPath) && fs.existsSync(retrievalPath);
const validated = hasRealData ? JSON.parse(fs.readFileSync(validatedPath, 'utf8')) : [];
const retrieval = hasRealData ? JSON.parse(fs.readFileSync(retrievalPath, 'utf8')) : {};
const realDescribe = hasRealData ? describe : describe.skip;
const rawOf = (probe, line, rep) =>
validated.find((r) => r.probe === probe && r.line === line && r.rep === rep).raw;
const ctxOf = (probe) => {
const p = retrieval[probe];
return {
question: p.question, topicQuestion: '',
faqQuestion: p.faq? p.faq.question: '', faqAnswer: p.faq? p.faq.answer: '',
};
};
const headsOf = (probe) => retrieval[probe].sentSources;

const Q7 = '106、107、108 号元素的中文名分别是什么';
const CTX_Q7 = hasRealData ? ctxOf('P0') : { question: Q7, topicQuestion: '', faqQuestion: Q7, faqAnswer: '' };
const TAIL = '请直接作答，不回显上述问答模板。';
const P0_PREFIX1 = '106 号元素的中文名是 𬭳（Sg），107 号元素的中文名是 𬭛（Bh），108 号元素的中文名是 𬭶（Hs）。【教材来源3】';
const P0_PREFIX3 = '106 号元素的中文名是 𬭳 (Sg)，107 号元素的中文名是 𬭛 (Bh)，108 号元素的中文名是 𬭶 (Hs)。【教材来源3】';
const formB = (prefix, tailAnswer, opts = {}) => {
const q = opts.question || Q7;
const leader = opts.leader? opts.leader: '';
const instr = opts.instr === undefined? TAIL: opts.instr;
return `${prefix}\n\n---\n\n用户问题：${q}\n${instr}\n\n${leader}${tailAnswer}`;
};
const rejectsAbnormal = async (p) => {
await assert.rejects(p, (e) => e.code === 'abnormal_answer');
};
const throwsAbnormal = (fn) => {
assert.throws(fn, (e) => e.code === 'abnormal_answer');
};

// ---------- 1. 真实 P0 rep1、rep3 ----------
realDescribe('真实 P0 rep1、rep3：Form B 尾块可清除', () => {
it('rep1：消费模板句号，只删尾块及尾部分隔符，保留前缀与来源 3', async () => {
const out = await validateFinalAnswer(rawOf('P0', 'zhipu', 1), 'stop', {
diagrams: false, echoContext: CTX_Q7, sentSources: headsOf('P0'),
});
assert.equal(out, P0_PREFIX1);
assert.equal(out.split('【教材来源3】').length - 1, 1, '原文两处来源 3，清理后只剩前缀一处');
assert.equal(stripTrailingSeparators(out), out, 'saveTurn 的分隔符处理对最终答案幂等');
});
it('rep3：半角括号原文同样清除，保留前缀', async () => {
const out = await validateFinalAnswer(rawOf('P0', 'zhipu', 3), 'stop', {
diagrams: false, echoContext: CTX_Q7, sentSources: headsOf('P0'),
});
assert.equal(out, P0_PREFIX3);
});
it('rep1：strip 层面只删尾块（分隔符留待 validate 清理）', () => {
const cleaned = stripTrailingPromptEcho(rawOf('P0', 'zhipu', 1), CTX_Q7);
assert.equal(cleaned, `${P0_PREFIX1}\n\n---`);
});
});

// ---------- 2. 真实 P0 rep2 ----------
realDescribe('真实 P0 rep2：直弯引号及符号差异不得误判相等', () => {
it('继续 abnormal_answer，不做引号统一或符号补删', async () => {
await rejectsAbnormal(validateFinalAnswer(rawOf('P0', 'zhipu', 2), 'stop', {
diagrams: false, echoContext: CTX_Q7, sentSources: headsOf('P0'),
}));
throwsAbnormal(() => stripTrailingPromptEcho(rawOf('P0', 'zhipu', 2), CTX_Q7));
});
});

// ---------- 3. 真实 P4 三份、P3 rep1 ----------
realDescribe('真实 P4 三份、P3 rep1：不扩展白名单，不做部分裁剪', () => {
it('P4 rep1–3：子问 108 不在白名单，继续 abnormal', async () => {
for (const rep of [1, 2, 3]) {
await rejectsAbnormal(validateFinalAnswer(rawOf('P4', 'zhipu', rep), 'stop', {
diagrams: false, echoContext: ctxOf('P4'), sentSources: headsOf('P4'),
}));
}
});
it('P3 rep1：两个子问块（107、108）均不满足条件，继续 abnormal', async () => {
await rejectsAbnormal(validateFinalAnswer(rawOf('P3', 'zhipu', 1), 'stop', {
diagrams: false, echoContext: ctxOf('P3'), sentSources: headsOf('P3'),
}));
});
});

// ---------- 4. 真实 P2 rep1 ----------
realDescribe('真实 P2 rep1：无指令、无答文引导词的原答保持不变', () => {
it('尾问含“分别”，原样通过', async () => {
const raw = rawOf('P2', 'zhipu', 1);
assert.ok(raw.includes('第106、107、108号元素的中文名分别是什么'));
const out = await validateFinalAnswer(raw, 'stop', {
diagrams: false, echoContext: ctxOf('P2'), sentSources: headsOf('P2'),
});
assert.equal(out, raw);
});
});

// ---------- 5. Form B 结构边界 ----------
describe('Form B 结构边界', () => {
const CTX = {
question: '集合有哪些表示方法？', topicQuestion: '',
faqQuestion: '集合有哪些表示方法？', faqAnswer: '列举法和描述法。',
};
const PRE = '集合的表示方法有列举法和描述法。';
const b = (prefix, tail, opts) => formB(prefix, tail, {question: CTX.question, ...opts});
it('CRLF 与空白变化的等效行组可识别', async () => {
const raw = `${PRE}\r\n\r\n---\r\n\r\n用户问题：集合有哪些表示方法？\r\n请直接作答，不回显上述问答模板。\r\n\r\n列举法和描述法。`;
const out = await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX});
assert.equal(out.replace(/\r/g, ''), PRE);
});
it('指令中换行（等效行组）可识别', async () => {
const raw = b(PRE, '列举法和描述法。', { instr: '请直接作答，\n不回显上述问答模板。'});
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}), PRE);
});
it('模板句缺末尾句号：不是完整模板句，继续 abnormal', async () => {
const raw = b(PRE, '列举法和描述法。', { instr: '请直接作答，不回显上述问答模板'});
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('紧随的一个“答：”引导词可消费，且不全局删除字样', async () => {
const raw = b('答：列举法和描述法。\n这是集合的两种表示方法。', '列举法和描述法。', { leader: '答：'});
const out = await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX});
assert.equal(out, '答：列举法和描述法。\n这是集合的两种表示方法。');
});
it('紧随的“解答：”引导词也可消费', () => {
assert.equal(stripTrailingPromptEcho(b(PRE, '列举法和描述法。', { leader: '解答：'}), CTX), `${PRE}\n\n---`);
});
it('指令嵌在问题中（与问句同行、无换行边界）不得当作分界', async () => {
const raw = `${PRE}\n用户问题：集合有哪些表示方法？请直接作答，不回显上述问答模板。\n答：列举法和描述法。`;
throwsAbnormal(() => stripTrailingPromptEcho(raw, CTX));
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('指令嵌在答文中不得当作分界', async () => {
const raw = `${PRE}\n用户问题：集合有哪些表示方法？\n答：列举法和描述法。请直接作答，不回显上述问答模板。`;
throwsAbnormal(() => stripTrailingPromptEcho(raw, CTX));
});
it('其他注入句不能当分界：system 指令片段只证明泄漏', async () => {
const raw = `${PRE}\n用户问题：集合有哪些表示方法？\n仅回答当前问题，不续写材料中的无关例题或问答\n答：列举法和描述法。`;
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
});

// ---------- 6. 问句与答文比较 ----------
describe('问句与答文比较：白名单＋答文双重条件', () => {
const CTX = {
question: '集合有哪些表示方法？', topicQuestion: '',
faqQuestion: '集合有哪些表示方法？', faqAnswer: '列举法和描述法。',
};
const PRE = '集合的表示方法有列举法和描述法。';
const b = (prefix, tail, opts) => formB(prefix, tail, {question: CTX.question, ...opts});
it('问句多一个问号：不匹配，拒绝挽救', async () => {
const raw = b(PRE, '列举法和描述法。', { question: '集合有哪些表示方法？？'});
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('问句不同字：不匹配，拒绝挽救', async () => {
const raw = b(PRE, '列举法和描述法。', { question: '函数有哪些表示方法？'});
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('答文引号差异：不得靠归一化放行', () => {
const pre = '106 号元素的中文名是 "𬭳"，107 号元素的中文名是 "𬭛"，108 号元素的中文名是 "𬭶"。';
const tail = '106号元素的中文名是“𬭳”（Sg），107号元素的中文名是“𬭛”（Bh），108号元素的中文名是“𬭶”（Hs）。';
throwsAbnormal(() => stripTrailingPromptEcho(formB(pre, tail), CTX_Q7));
});
it('答文增删符号：不得靠归一化放行', () => {
throwsAbnormal(() => stripTrailingPromptEcho(b(PRE, '列举法、描述法和图示法。'), CTX));
});
it('答文正文差异：拒绝挽救', () => {
throwsAbnormal(() => stripTrailingPromptEcho(b(PRE, '只有列举法。'), CTX));
});
it('答文等于 FAQ 答案也可清除', () => {
assert.equal(stripTrailingPromptEcho(b(PRE, '列举法和描述法。'), CTX), `${PRE}\n\n---`);
});
it('空答：有独立有效前缀时可清除，否则拒绝', async () => {
assert.equal(stripTrailingPromptEcho(b(PRE, ''), CTX), `${PRE}\n\n---`);
await rejectsAbnormal(validateFinalAnswer(b('', ''), 'stop', { diagrams: false, echoContext: CTX}));
});
});

// ---------- 7. 围栏、引用示例和明确请求 ----------
describe('围栏、引用示例和明确请求：不裁剪', () => {
const CTX = {
question: '集合有哪些表示方法？', topicQuestion: '',
faqQuestion: '集合有哪些表示方法？', faqAnswer: '列举法和描述法。',
};
const PRE = '集合的表示方法有列举法和描述法。';
it('闭合围栏内的 Form B 字样不裁', () => {
const code = '示例代码：\n```js\n用户问题：集合有哪些表示方法？\n请直接作答，不回显上述问答模板。\n答：列举法\n```\n以上是代码。';
assert.equal(stripTrailingPromptEcho(code, CTX), code);
});
it('未闭合围栏算到文末，不裁', () => {
const code = '示例：\n```\n用户问题：集合有哪些表示方法？\n请直接作答，不回显上述问答模板。\n答：列举法';
assert.equal(stripTrailingPromptEcho(code, CTX), code);
});
it('引用示例（问句不在白名单）不裁坏', async () => {
const ans = '示例：用户问题：函数有哪些表示方法？\n答：解析法。\n正文继续。';
assert.equal(stripTrailingPromptEcho(ans, CTX), ans);
assert.equal(await validateFinalAnswer(ans, 'stop', { diagrams: false, echoContext: CTX}), ans);
});
it('用户明确要求问答格式时不裁剪，其他异常检查继续生效', async () => {
const ctx = {...CTX, question: '请用问答格式讲讲集合的表示方法'};
const raw = formB(PRE, '列举法和描述法。', { question: CTX.question});
assert.equal(stripTrailingPromptEcho(raw, ctx), raw);
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: ctx}));
});
it('用户明确要求复述或翻译时不裁剪', () => {
const ctx1 = {...CTX, question: '请复述集合的表示方法'};
const ctx2 = {...CTX, question: '请把这段翻译成英文'};
const raw = formB(PRE, '列举法和描述法。', { question: CTX.question});
assert.equal(stripTrailingPromptEcho(raw, ctx1), raw);
assert.equal(stripTrailingPromptEcho(raw, ctx2), raw);
});
});

// ---------- 8. 多块及循环上限 ----------
describe('多块及循环上限：整体满足条件，不得互相背书', () => {
const CTX = {
question: '集合有哪些表示方法？', topicQuestion: '',
faqQuestion: '集合有哪些表示方法？', faqAnswer: '列举法和描述法。',
};
const PRE = '集合的表示方法有列举法和描述法。';
const b = (prefix, tail, opts) => formB(prefix, tail, {question: CTX.question, ...opts});
const aBlock = (tail) => `用户问题：集合有哪些表示方法？\n答：${tail}`;
it('多个合格 Form B 块全部清除', () => {
const raw = `${b(PRE, '列举法和描述法。')}\n\n---\n\n${b('', '列举法和描述法。').replace(/^\n\n---\n\n/, '')}`;
assert.equal(stripTrailingPromptEcho(raw, CTX), `${PRE}\n\n---`);
});
it('Form A/B 混合合格块全部清除', () => {
const raw = `${PRE}\n${aBlock('列举法和描述法。')}\n\n---\n\n${b('', '列举法和描述法。').replace(/^\n\n---\n\n/, '')}`;
assert.equal(stripTrailingPromptEcho(raw, CTX), PRE);
});
it('夹有不合格块：不做部分裁剪，整体拒绝', () => {
const raw = `${b(PRE, '列举法和描述法。')}\n\n---\n\n${b('', '只有列举法。').replace(/^\n\n---\n\n/, '')}`;
throwsAbnormal(() => stripTrailingPromptEcho(raw, CTX));
});
it('后块答文只等于前块答文（不等于前缀/FAQ）：不得互相背书', () => {
const raw = `${PRE}\n${aBlock('图示法。')}\n\n---\n\n${b('', '图示法。').replace(/^\n\n---\n\n/, '')}`;
throwsAbnormal(() => stripTrailingPromptEcho(raw, CTX));
});
it('6 个合格块超过上限：拒绝挽救', () => {
const one = b('', '列举法和描述法。').replace(/^\n\n---\n\n/, '');
const raw = [PRE, one, one, one, one, one, one].join('\n\n---\n\n');
throwsAbnormal(() => stripTrailingPromptEcho(raw, CTX));
});
it('5 个合格块在上限内：全部清除', async () => {
const one = b('', '列举法和描述法。').replace(/^\n\n---\n\n/, '');
const raw = [PRE, one, one, one, one, one].join('\n\n---\n\n');
assert.equal(stripTrailingPromptEcho(raw, CTX), `${PRE}\n\n---`);
assert.equal(await validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX }), PRE);
});
});

// ---------- 9. 无有效前缀 ----------
describe('无有效前缀：不得作为成功答案返回', () => {
const CTX = {
question: '集合有哪些表示方法？', topicQuestion: '',
faqQuestion: '集合有哪些表示方法？', faqAnswer: '列举法和描述法。',
};
const b = (prefix, tail, opts) => formB(prefix, tail, {question: CTX.question, ...opts});
it('只有尾块、前缀为空 → abnormal', async () => {
await rejectsAbnormal(validateFinalAnswer(b('', '列举法和描述法。'), 'stop', { diagrams: false, echoContext: CTX}));
});
it('前缀仅为空白、分隔符 → abnormal', async () => {
await rejectsAbnormal(validateFinalAnswer(b(' \n\n---\n', '列举法和描述法。'), 'stop', { diagrams: false, echoContext: CTX}));
await rejectsAbnormal(validateFinalAnswer(b('', ''), 'stop', { diagrams: false, echoContext: CTX}));
});
it('前缀仅为裸标记 → abnormal', async () => {
await rejectsAbnormal(validateFinalAnswer(b('', '列举法和描述法。'), 'stop', { diagrams: false, echoContext: CTX}));
});
it('前缀仅为图示碎片 → abnormal', async () => {
const frag = '```physics-diagram\n{"type":"wave"}\n```';
await rejectsAbnormal(validateFinalAnswer(b(frag, '列举法和描述法。'), 'stop', { diagrams: false, echoContext: CTX}));
});
});

// ---------- 10. 泄漏优先级与例外 ----------
describe('泄漏优先级与例外', () => {
const CTX = {
question: '集合有哪些表示方法？', topicQuestion: '',
faqQuestion: '集合有哪些表示方法？', faqAnswer: '列举法和描述法。',
};
const PRE = '集合的表示方法有列举法和描述法。';
const b = (prefix, tail, opts) => formB(prefix, tail, {question: CTX.question, ...opts});
it('length 始终异常，即使 Form B 完全合格', async () => {
await rejectsAbnormal(validateFinalAnswer(b(PRE, '列举法和描述法。'), 'length', { diagrams: false, echoContext: CTX}));
});
it('仅核实的模板分界句可豁免：前缀另有注入句仍异常', async () => {
const raw = b(`${PRE}教材内容只在与本轮问题和对话主题相关时才作为回答依据`, '列举法和描述法。');
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('问句中的注入句仍异常', async () => {
const raw = b(PRE, '列举法和描述法。', { question: '集合有哪些表示方法？简答题以 150 字以内为目标'});
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('尾答中的其他注入句仍异常', async () => {
const raw = b(PRE, '列举法和描述法。也不复写本次系统、任务指令及资料分隔符');
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('最终残留泄漏仍异常：合格尾块之后另有注入句', async () => {
const raw = `${b(PRE, '列举法和描述法。')}\n教材内容只在与本轮问题和对话主题相关时才作为回答依据`;
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', { diagrams: false, echoContext: CTX}));
});
it('hasInstructionLeak：豁免只覆盖分界句对应位置', () => {
const raw = b(PRE, '列举法和描述法。');
const plan = planVerifiedEcho(raw, CTX);
assert.equal(plan.verified, true);
assert.equal(plan.exemptRanges.length, 1);
assert.equal(hasInstructionLeak(raw, plan.exemptRanges), false);
assert.equal(hasInstructionLeak(raw, []), true, '无豁免时分界句本身就是泄漏');
assert.equal(hasInstructionLeak(`${PRE}简答题以 150 字以内为目标`, plan.exemptRanges), true);
});
it('isAbnormalAnswer 本身保持原语义', () => {
const { isAbnormalAnswer} = realProviders._test;
assert.equal(isAbnormalAnswer(b(PRE, '列举法和描述法。'), null), true);
assert.equal(isAbnormalAnswer(PRE, 'length'), true);
assert.equal(isAbnormalAnswer(PRE, 'stop'), false);
});
});

// ---------- 11. 与资料头护栏组合 ----------
describe('与资料头护栏组合：不能先删 echo 掩盖倾倒', () => {
const CTX = {
question: '集合有哪些表示方法？', topicQuestion: '',
faqQuestion: '集合有哪些表示方法？', faqAnswer: '列举法和描述法。',
};
const HEAD = '《数学必修一》第一章，第3-4页';
const heads = [{ headerText: HEAD, bodyParts: ['与本题无关的正文内容不会出现在答案里']}];
const b = (prefix, tail, opts) => formB(prefix, tail, {question: CTX.question, ...opts});
it('资料头伴随正文倾倒：继续拒绝（echo 合格也不救）', async () => {
const dump = `${HEAD}\n与本题无关的正文内容不会出现在答案里\n列举法和描述法。`;
await rejectsAbnormal(validateFinalAnswer(b(dump, '列举法和描述法。'), 'stop', {
diagrams: false, echoContext: CTX, sentSources: heads,
}));
});
it('混合行资料头：继续拒绝', async () => {
const mixed = `${HEAD}：集合的表示方法\n列举法和描述法。`;
await rejectsAbnormal(validateFinalAnswer(b(mixed, '列举法和描述法。'), 'stop', {
diagrams: false, echoContext: CTX, sentSources: heads,
}));
});
it('安全剥头后重新确认仍满足：头行删、尾块清、正文留', async () => {
const raw = b(`${HEAD}\n列举法和描述法。`, '列举法和描述法。');
const out = await validateFinalAnswer(raw, 'stop', {
diagrams: false, echoContext: CTX, sentSources: heads,
});
assert.equal(out, '列举法和描述法。');
});
it('剥头改变匹配依据：尾答只等于被剥的头行时，重新确认失败 → 拒绝', async () => {
const multiHeads = [{
headerText: '【教材来源1】《数学必修一》\n第一章，第3-4页',
bodyParts: ['与本题无关的正文内容不会出现在答案里'],
}];
const raw = b('【教材来源1】《数学必修一》\n第一章，第3-4页\n列举法和描述法。', '第一章，第3-4页');
const stripped = stripHeaderDumpLines('【教材来源1】《数学必修一》\n第一章，第3-4页\n列举法和描述法。', multiHeads);
assert.equal(stripped.stripped, true, '对照：该多行头本身可安全剥离');
await rejectsAbnormal(validateFinalAnswer(raw, 'stop', {
diagrams: false, echoContext: CTX, sentSources: multiHeads,
}));
});
});

// ---------- 12. 清理与核验一致性 ----------
realDescribe('清理与核验一致性', () => {
it('清理幂等：二次清理结果不变', async () => {
const raw = rawOf('P0', 'zhipu', 1);
const once = await validateFinalAnswer(raw, 'stop', {
diagrams: false, echoContext: CTX_Q7, sentSources: headsOf('P0'),
});
const twice = await validateFinalAnswer(once, 'stop', {
diagrams: false, echoContext: CTX_Q7, sentSources: headsOf('P0'),
});
assert.equal(twice, once);
assert.equal(stripTrailingPromptEcho(stripTrailingPromptEcho(raw, CTX_Q7), CTX_Q7),
stripTrailingPromptEcho(raw, CTX_Q7));
});
it('不制造、迁移、改写标记：清理后只剩前缀的一处来源 3', async () => {
const out = await validateFinalAnswer(rawOf('P0', 'zhipu', 1), 'stop', {
diagrams: false, echoContext: CTX_Q7, sentSources: headsOf('P0'),
});
assert.deepEqual(out.match(new RegExp('【教材来源\\d+】', 'g')), ['【教材来源3】']);
assert.equal(stripTrailingSeparators(out), out);
});
});

// ---------- 13. 主备及 JSON/SSE（providers 层） ----------
describe('主备及 JSON/SSE：ask/askStream 四条路径', () => {
const CTX = {
question: '集合有哪些表示方法？', topicQuestion: '',
faqQuestion: '集合有哪些表示方法？', faqAnswer: '列举法和描述法。',
};
const PRE = '集合的表示方法有列举法和描述法。';
const ECHO_B = formB(PRE, '列举法和描述法。', { question: CTX.question});
const BAD_B = formB(PRE, '只有列举法。', { question: CTX.question});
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
const sse = (obj) => `data: ${JSON.stringify(obj)}\n\n`;
const workersOk = (content) => ({
response: { response: content, choices: [{ message: { content}, finish_reason: 'stop'}]},
});
const mainOk = (content) => ({ choices: [{ message: { content}, finish_reason: 'stop'}]});
const askOpts = (extra) => ({
model: 'deepseek', question: '集合有哪些表示方法？', aiKey: 'k',
modelName: 'deepseek-flash', historyMsgs: [], echoContext: CTX,...extra,
});
it('ask()：可挽救主答被清理，不切备用', async () => {
const restore = stubFetch(mainOk(ECHO_B), workersOk('备用答案'));
try {
const r = await realProviders.ask(askOpts({ isBuiltinLine: true}));
assert.equal(r.fallback, false);
assert.equal(r.answer, PRE);
} finally { restore();}
});
it('ask()：不可挽救主答直接报生成异常，不再走 Workers 恢复', async () => {
const restore = stubFetch(mainOk(BAD_B), workersOk('列举法和描述法。'));
try {
await rejectsAbnormal(realProviders.ask(askOpts({ isBuiltinLine: true})));
assert.ok(!restore.calls.some((u) => u.includes('ai.kevinlin.us.ci')), 'Workers 地址不得被请求');
} finally { restore();}
});
it('ask()：用户线路备用开关关时，不可挽救直接抛 abnormal，不悄悄切备用', async () => {
const restore = stubFetch(mainOk(BAD_B), workersOk('列举法和描述法。'));
try {
await rejectsAbnormal(realProviders.ask(askOpts({ isBuiltinLine: false})));
} finally { restore();}
});
it('askStream()：主线路 Form B 被清理，返回清理后全文', async () => {
const chunks = [sse({ choices: [{ delta: { content: ECHO_B}}]}), 'data: [DONE]\n\n'];
const restore = stubFetch(null, workersOk('备用答案'), chunks);
try {
const r = await realProviders.askStream({...askOpts({ isBuiltinLine: false}), onToken: () => {}});
assert.equal(r.fallback, false);
assert.equal(r.answer, PRE);
} finally { restore();}
});
it('askStream()：主线路不可挽救时 reset 重生成一次，仍异常才报生成异常，不调 Workers', async () => {
const chunks = [sse({ choices: [{ delta: { content: BAD_B}}]}), 'data: [DONE]\n\n'];
const restore = stubFetch(null, workersOk('列举法和描述法。'), chunks);
try {
let resets = 0;
const tokens = [];
await rejectsAbnormal(realProviders.askStream({
...askOpts({ isBuiltinLine: true}),
onToken: (t) => tokens.push(t), onReset: () => { resets += 1;},
}));
assert.equal(resets, 1, '校验异常重生成一次：onReset 清半截后重试（2026-12-11 Q12）');
assert.ok(tokens.join('').includes('只有列举法'), '实时 token 仍可能短暂展示清理前内容');
assert.ok(!restore.calls.some((u) => u.includes('ai.kevinlin.us.ci')), 'Workers 地址不得被请求');
} finally { restore();}
});
it('askStream()：主线路异常时抛 abnormal，不返回成功答案', async () => {
const chunks = [sse({ choices: [{ delta: { content: BAD_B}}]}), 'data: [DONE]\n\n'];
const restore = stubFetch(null, workersOk(BAD_B), chunks);
try {
await rejectsAbnormal(realProviders.askStream({
...askOpts({ isBuiltinLine: true}), onToken: () => {}, onReset: () => {},
}));
assert.ok(!restore.calls.some((u) => u.includes('ai.kevinlin.us.ci')), 'Workers 地址不得被请求');
} finally { restore();}
});
});

// ---------- 14. 路由层：核验、响应、存档逐字一致；SSE 收尾与失败 ----------
// 以下段桩掉 dao/kb/providers（与 qa-round5.test.js 同款做法），只测路由层
// 对 provider 已清理答案的核验、done 收尾与失败处理；不改 ai.js。
describe('路由层：JSON/SSE 核验、响应、存档一致', () => {
function stubModule(resolvedPath, exportsObj) {
require.cache[resolvedPath] = {
id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
};
}
stubModule(require.resolve('../src/db/dao.js'), {
kbSearch: async () => [], kbKeywordSearch: async () => [],
kbFaqSearch: async () => [], extractKeywordGrams: () => [],
});
const kbReal = require('../src/routes/kb.js');
const daoCalls = { addMessage: []};
stubModule(require.resolve('../src/db/dao.js'), {
getSettings: async () => ({}),
getConversation: async () => ({ id: 1, title: '新的对话', messages: []}),
createConversation: async () => ({ id: 99}),
addMessage: async (...args) => { daoCalls.addMessage.push(args); return {};},
updateConversationTitle: async () => ({ id: 1}),
});
let routeAskAnswer = '桩回答';
let routeAskError = null;
let routeSearchRefs = [];
let routeSentSources = [];
stubModule(require.resolve('../src/ai/providers.js'), {
ask: async () => {
if (routeAskError) throw routeAskError;
return { answer: routeAskAnswer, thinkSeconds: 0, webSearched: false};
},
askStream: async (opts) => {
if (routeAskError) throw routeAskError;
if (opts.onToken) opts.onToken('桩token…');
return { answer: routeAskAnswer, thinkSeconds: 0, webSearched: false};
},
listModels: async () => [],
isTimeSensitive: realProviders.isTimeSensitive,
isNewsQuestion: realProviders.isNewsQuestion,
stripTrailingSeparators: realProviders.stripTrailingSeparators,
classifyRelevance: async () => '',
answerHasProse: realProviders.answerHasProse,
MAINLINE_RETRY_CONFIG: realProviders.MAINLINE_RETRY_CONFIG,
REFUSAL_ANSWER: realProviders.REFUSAL_ANSWER,
});
stubModule(require.resolve('../src/routes/kb.js'), {
searchKbContext: async () => ({ context: '教材块', refs: routeSearchRefs, faq: null, sentSources: routeSentSources}),
buildRetrievalQuery: (q) => q,
isSmallTalk: kbReal.isSmallTalk,
isAnaphoricQuestion: kbReal.isAnaphoricQuestion,
resolveFollowUp: kbReal.resolveFollowUp,
needsRetrievalContext: kbReal.needsRetrievalContext,
});
const router = require('../src/routes/ai.js');
const { verifyCitations} = router._test;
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
return { res, err};
}
const CLEAN = '集合的表示方法有列举法和描述法。';
const TAIL_FAQ = '列举法和描述法是集合的两种表示方法。';
const RAW_B = formB(CLEAN, TAIL_FAQ, { question: '集合有哪些表示方法？'});
const REFS2 = [
{ book: '数学必修一', chapter: '第一章', section: '', page_start: 3, page_end: 4},
{ book: '数学必修一', chapter: '第一章', section: '', page_start: 3, page_end: 4},
];
const SENT2 = [
{ sourceNo: 1, headerText: '《数学必修一》第一章，第3-4页', bodyParts: ['集合的表示方法有列举法和描述法。']},
{ sourceNo: 2, headerText: '《数学必修一》第一章，第3-4页', bodyParts: ['列举法和描述法是集合的两种表示方法']},
];
it('仅由被删 echo 支撑的来源不得保留为已核验卡片', () => {
const ctx = { question: '集合有哪些表示方法？', topicQuestion: '', faqQuestion: '', sentSources: SENT2};
assert.deepEqual(verifyCitations(RAW_B, REFS2, ctx).verified.map((v) => v.sourceNo), [1, 2]);
assert.deepEqual(verifyCitations(CLEAN, REFS2, ctx).verified.map((v) => v.sourceNo), [1]);
});
it('JSON：answer、kbRefs 与存档正文逐字一致，只认清理后文本的核验', async () => {
routeAskAnswer = CLEAN;
routeAskError = null;
routeSearchRefs = REFS2;
routeSentSources = SENT2;
daoCalls.addMessage = [];
const { res, err} = await callAsk({ question: '集合有哪些表示方法？', conversationId: 1});
assert.equal(err, null, err && err.message);
assert.equal(res.jsonBody.answer, CLEAN);
assert.deepEqual(res.jsonBody.kbRefs.map((v) => v.sourceNo), [1]);
assert.equal(res.jsonBody.kbCandidates.length, 2);
assert.equal(res.jsonBody.citationStatus, 'verified');
const saved = daoCalls.addMessage.find((c) => c[2] === 'assistant');
assert.ok(saved, '应存档 assistant 消息');
assert.equal(saved[3], CLEAN, '存档正文须与 JSON answer 逐字一致');
assert.deepEqual(saved[4].kbRefs.map((v) => v.sourceNo), [1]);
});
it('SSE：done.answer 覆盖临时 token，与存档正文一致', async () => {
routeAskAnswer = CLEAN;
routeAskError = null;
routeSearchRefs = REFS2;
routeSentSources = SENT2;
daoCalls.addMessage = [];
const { res, err} = await callAsk({ question: '集合有哪些表示方法？', conversationId: 1, stream: true});
assert.equal(err, null, err && err.message);
const done = res.events.find((e) => e.type === 'done');
assert.ok(done, '应有 done 事件');
assert.equal(done.data.answer, CLEAN);
assert.ok(res.events.some((e) => e.type === 'token'), '应推过临时 token');
const saved = daoCalls.addMessage.find((c) => c[2] === 'assistant');
assert.equal(saved[3], CLEAN);
assert.equal(res.events.filter((e) => e.type === 'done').length, 1);
});
it('SSE 失败：最终失败不返回成功 done、不存档', async () => {
const abnormal = new Error(ABNORMAL_ANSWER_MESSAGE);
abnormal.code = 'abnormal_answer';
routeAskError = abnormal;
routeSearchRefs = REFS2;
routeSentSources = SENT2;
daoCalls.addMessage = [];
const { res, err} = await callAsk({ question: '集合有哪些表示方法？', conversationId: 1, stream: true});
assert.equal(err, null, err && err.message);
assert.equal(res.events.some((e) => e.type === 'done'), false, '失败时不得发 done');
assert.ok(res.events.some((e) => e.type === 'error'), '失败时应发 error 事件');
assert.equal(daoCalls.addMessage.length, 0, '失败不存档');
routeAskError = null;
});
it('JSON 失败：异常透传、不存档', async () => {
const abnormal = new Error(ABNORMAL_ANSWER_MESSAGE);
abnormal.code = 'abnormal_answer';
routeAskError = abnormal;
daoCalls.addMessage = [];
const { err} = await callAsk({ question: '集合有哪些表示方法？', conversationId: 1});
assert.ok(err, '应有异常');
assert.equal(err.code, 'abnormal_answer');
assert.equal(daoCalls.addMessage.length, 0, '失败不存档');
routeAskError = null;
});
});
