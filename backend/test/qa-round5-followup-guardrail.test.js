// 问答第五轮跟进修复回归（2026-12-10，GPT 跟进裁决：方案 (a) 受限 (a1)）：
// Q12 护栏命中时剥掉可独立删除的来源头行、保留其余正确答案，而不是整答作废；
// 引用核验仍在清理完成后对最终文本做。全部桩掉外部接口与数据库，不出网。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const realProviders = require('../src/ai/providers.js');

// ---- verifyCitations 段：先桩 dao / providers / kb 再引 ai.js（与 qa-round5.test.js 同款） ----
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
askStream: async () => ({ answer: '桩回答', thinkSeconds: 0, webSearched: false}),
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
const { verifyCitations} = router._test;
const { stripHeaderDumpLines, hasHeaderDump, validateFinalAnswer} = realProviders._test;

// ---- 真实 fixture：第五轮验收原答＋本轮实际 sentSources（见 fixture 文件头注） ----
const FIX = JSON.parse(fs.readFileSync(
path.join(__dirname, 'fixtures', 'round5-followup-guardrail.json'), 'utf-8'));
function refsWithPages(fixKey) {
return FIX[fixKey].refs.map((r) => {
const m = /^(\d+)-(\d+)$/.exec(String(r.pages || ''));
return {
...r,
page_start: m? Number(m[1]): r.page_start,
page_end: m? Number(m[2]): r.page_end,
};
});
}
const countMarkers = (s) => (String(s).match(/【教材来源\s*\d+/g) || []).length;

describe('stripHeaderDumpLines 有条件剥头（第五轮跟进 GPT 裁决：方案 (a) 受限 (a1)）', () => {
const q12 = FIX.q12;
const q12Refs = refsWithPages('q12');
const q12Heads = q12.sentSources;

it('Q12 第 1 份真实原答：只删登记头行，证明与结论保留、无标记残留', () => {
const ans = q12.answers[0];
assert.equal(hasHeaderDump(ans, q12Heads), true, '原答应触发护栏');
const r = stripHeaderDumpLines(ans, q12Heads);
assert.equal(r.stripped, true);
assert.ok(r.text!= null);
assert.equal(countMarkers(r.text), 0, '显式标记应剩 0 个');
assert.ok(!r.text.includes('《人教A版高中数学必修第二册》'), '来源头应被删净');
for (const frag of ['O = (0, 0)', 'A = (r, 0)', 'B = ', 'C = ', 'OA', 'CB', '已经证明']) {
assert.ok(r.text.includes(frag), `证明正文应保留：${frag}`);
}
// 清理后重新核验：无标记、无原文命中 → 不因被删头保留卡片
const cit = verifyCitations(r.text, q12Refs, { question: q12.question, sentSources: q12Heads});
assert.deepEqual(cit.verified.map((v) => v.sourceNo), []);
assert.equal(cit.status, 'unverified');
});

it('Q12 第 2 份真实原答：删头后末句独立标记保留，可核验来源 1', () => {
const ans = q12.answers[1];
assert.equal(countMarkers(ans), 2, '原答应有 2 个标记（照抄行＋末句）');
const r = stripHeaderDumpLines(ans, q12Heads);
assert.equal(r.stripped, true);
assert.equal(countMarkers(r.text), 1, '显式标记应剩 1 个');
assert.ok(!r.text.includes('《人教A版高中数学必修第二册》'), '来源头应被删净');
assert.ok(r.text.includes('向量减法和坐标比较方法'), '证明正文应保留');
const cit = verifyCitations(r.text, q12Refs, { question: q12.question, sentSources: q12Heads});
assert.deepEqual(cit.verified.map((v) => v.sourceNo), [1]);
});

it('Q12 第 3 份真实原答：只删登记头行，证明与结论保留、无标记残留', () => {
const ans = q12.answers[2];
const r = stripHeaderDumpLines(ans, q12Heads);
assert.equal(r.stripped, true);
assert.equal(countMarkers(r.text), 0);
assert.ok(r.text.includes('已经证明了'), '结论句应保留');
const cit = verifyCitations(r.text, q12Refs, { question: q12.question, sentSources: q12Heads});
assert.deepEqual(cit.verified.map((v) => v.sourceNo), []);
});

it('validateFinalAnswer：Q12 三份真实原答均不抛异常、不触发 Workers（可挽救主答）', async () => {
for (const ans of q12.answers) {
const out = await validateFinalAnswer(ans, 'stop', { diagrams: false, sentSources: q12Heads});
assert.ok(!out.includes('《人教A版高中数学必修第二册》'), '返回文本不应含来源头');
assert.ok(out.includes('OA'), '证明正文应保留');
}
});

it('只含头、剥后无正文 → abnormal_answer（单头／多头／头＋分隔线／头＋裸标记／头＋仅图示）', async () => {
const head1 = q12Heads[0].headerText;
const head2 = q12Heads[1].headerText;
const cases = [
head1,
`${head1}\n${head2}`,
`${head1}\n\n---\n`,
`${head1}\n`,
`${head1}\n\`\`\`physics-diagram\n{"version":1,"kind":"wave"}\n\`\`\`\n`,
];
for (const c of cases) {
await assert.rejects(
validateFinalAnswer(c, 'stop', { diagrams: false, sentSources: q12Heads}),
(e) => e.code === 'abnormal_answer',
`应走异常流程：${JSON.stringify(c).slice(0, 60)}`,
);
}
});

it('围栏内完整头：不局部删坏，也不因围栏放行 → abnormal_answer（闭合／未闭合）', async () => {
const head1 = q12Heads[0].headerText;
for (const c of [
`证明如下：\n\`\`\`\n${head1}\n\`\`\`\n`,
`证明如下：\n\`\`\`\n${head1}\n`,
]) {
assert.equal(stripHeaderDumpLines(c, q12Heads).text, null, '围栏内命中不可挽救');
await assert.rejects(
validateFinalAnswer(c, 'stop', { diagrams: false, sentSources: q12Heads}),
(e) => e.code === 'abnormal_answer',
);
}
});

it('普通引用与合法摘抄保持原有行为：句末标记、书名页码引用、无完整头的正文摘抄不动', async () => {
const heads = q12Heads;
const plain = 'demand 的音标是 /dɪˈmænd/。';
assert.equal(hasHeaderDump(plain, heads), false);
assert.equal(stripHeaderDumpLines(plain, heads).stripped, false);
assert.equal(await validateFinalAnswer(plain, 'stop', { diagrams: false, sentSources: heads}), plain);
const pageRef = '见《人教A版高中数学必修第二册》第24页。';
assert.equal(await validateFinalAnswer(pageRef, 'stop', { diagrams: false, sentSources: heads}), pageRef);
// 无完整头的教材正文摘抄：只含 bodyPart 片段，不触发护栏（末尾分隔符由既有流程清理）
const excerpt = q12Heads[0].bodyParts[0].slice(0, 120);
assert.equal(hasHeaderDump(excerpt, heads), false);
assert.equal(
await validateFinalAnswer(excerpt, 'stop', { diagrams: false, sentSources: heads}),
excerpt.replace(/\s+$/, ''),
);
});

it('demand 倾倒原答 ×3 必须拒绝（带冒号头行＋整块图片说明正文，不能只删头后成功）', async () => {
const d = FIX.demand;
const dHeads = d.sentSources;
for (const ans of d.answers) {
assert.equal(hasHeaderDump(ans, dHeads), true, 'demand 原答应触发护栏');
assert.equal(stripHeaderDumpLines(ans, dHeads).text, null, 'demand 倾倒不可挽救');
await assert.rejects(
validateFinalAnswer(ans, 'stop', { diagrams: false, sentSources: dHeads}),
(e) => e.code === 'abnormal_answer',
);
}
});

it('demand 倾倒变体：去冒号头＋正文另起多行、头在中间 → 仍拒绝', async () => {
const dHeads = FIX.demand.sentSources;
const head1 = dHeads[0].headerText;
const body = dHeads[0].bodyParts[1];
for (const c of [
`${head1}\n${body}`,
`demand 的音标是 /dɪˈmænd/。\n${head1}\n${body}\n以上是教材内容。`,
]) {
assert.equal(stripHeaderDumpLines(c, dHeads).text, null);
await assert.rejects(
validateFinalAnswer(c, 'stop', { diagrams: false, sentSources: dHeads}),
(e) => e.code === 'abnormal_answer',
);
}
});

it('混合与多头：正文＋头同行不得整行误删；多个安全头全部清除；安全头与危险命中混用仍异常', async () => {
const heads = q12Heads;
const head1 = heads[0].headerText;
const head2 = heads[1].headerText;
// 混合行：头后追加说明 → 不可挽救，且正文不得被误删
const mixed = `证明如下：${head1}（见上）\n向量 OA 等于 CB。`;
assert.equal(stripHeaderDumpLines(mixed, heads).text, null);
await assert.rejects(
validateFinalAnswer(mixed, 'stop', { diagrams: false, sentSources: heads}),
(e) => e.code === 'abnormal_answer',
);
// 多个安全头：全部清除
const multi = `证明如下。\n${head1}\n中间结论。\n${head2}\n证毕。`;
const r = stripHeaderDumpLines(multi, heads);
assert.equal(r.stripped, true);
assert.ok(!r.text.includes('《人教A版'), '两个头都应被清除');
assert.ok(r.text.includes('中间结论') && r.text.includes('证毕'), '正文应保留');
assert.equal(await validateFinalAnswer(multi, 'stop', { diagrams: false, sentSources: heads}), r.text);
// 安全头＋危险命中（头＋正文倾倒）混用 → 整答异常
const body = FIX.demand.sentSources[0].bodyParts[1];
const dHead = FIX.demand.sentSources[0].headerText;
const mixedDanger = `证明如下。\n${head1}\n${dHead}\n${body}`;
const both = [...heads,...FIX.demand.sentSources];
assert.equal(stripHeaderDumpLines(mixedDanger, both).text, null);
});

it('FAQ 与匹配边界：主头、归并 extraHeaderTexts、多行完整头、空白变化可删；短标签不误判', () => {
const faqHead = '\n出处：《人教版高中英语必修第一册》第69页';
const heads = [
{ sourceNo: 6, headerText: '《人教版高中英语必修第一册》第69页', bodyParts: ['列举法和描述法是集合的两种表示方法。'], extraHeaderTexts: [faqHead]},
];
// 多行完整头（两行、行内无其他内容）可删
const multi = `答案是列举法。\n${faqHead}\n证毕。`;
const r = stripHeaderDumpLines(multi, heads);
assert.equal(r.stripped, true);
assert.ok(!r.text.includes('候选教材资料'), 'FAQ 头两行都应被清除');
// 主头空白变化可删
const spaced = `答案是列举法。\n 《人教版高中英语必修第一册》 第 69 页\n证毕。`;
assert.equal(stripHeaderDumpLines(spaced, heads).stripped, true);
// 短标签（只有一行）不是完整头，不误判
const short = '答案是列举法。\n\n证毕。';
assert.equal(hasHeaderDump(short, heads), false);
assert.equal(stripHeaderDumpLines(short, heads).stripped, false);
// 不跨非空正文拼头：标签与出处之间夹正文 → 不可删
const gapped = `答案是列举法。\n\n适用问题：集合有哪些表示方法？\n出处：《人教版高中英语必修第一册》第69页\n证毕。`;
assert.equal(stripHeaderDumpLines(gapped, heads).stripped, false);
});

it('缺正文核对材料时保持原异常：只有头字符串、无 bodyParts 不可挽救', async () => {
const head1 = q12Heads[0].headerText;
const stringHeads = q12Heads.map((s) => s.headerText);
const ans = `证明如下。\n${head1}\n证毕。`;
assert.equal(stripHeaderDumpLines(ans, stringHeads).text, null);
// 第六轮 GPT-A 裁决 7：字符串数组作 sentSources 不再走 abnormal_answer，
// 而是明确的调诀调约错误（不静默过滤或跳过护栏）。
await assert.rejects(
validateFinalAnswer(ans, 'stop', { diagrams: false, sentSources: stringHeads}),
(e) => e.code === 'validate_contract',
);
});

it('异常优先级与幂等：可删头同时伴随 length 或指令泄漏仍异常；清理重复执行结果相同；不制造/迁移标记', async () => {
const head1 = q12Heads[0].headerText;
const withHead = `证明如下。\n${head1}\n证毕。`;
await assert.rejects(
validateFinalAnswer(withHead, 'length', { diagrams: false, sentSources: q12Heads}),
(e) => e.code === 'abnormal_answer',
'length 截断优先于剥头',
);
const leaked = `证明如下。\n${head1}\n直接回答本轮问题；不要在答案末尾再次回显本轮问题或候选资料的问答模板。`;
await assert.rejects(
validateFinalAnswer(leaked, 'stop', { diagrams: false, sentSources: q12Heads}),
(e) => e.code === 'abnormal_answer',
'指令泄漏优先于剥头',
);
const once = stripHeaderDumpLines(withHead, q12Heads);
const twice = stripHeaderDumpLines(once.text, q12Heads);
assert.equal(twice.text, once.text, '清理应幂等');
assert.equal(twice.stripped, false, '第二次不应再删');
});

it('skipHeaderGuard=true 时跳过检测与清理（length 与其他校验仍生效）', async () => {
const head1 = q12Heads[0].headerText;
const ans = `证明如下。\n${head1}\n证毕。`;
assert.equal(
await validateFinalAnswer(ans, 'stop', { diagrams: false, sentSources: q12Heads, skipHeaderGuard: true}),
ans,
'豁免时应原样返回、不删头',
);
await assert.rejects(
validateFinalAnswer(ans, 'length', { diagrams: false, sentSources: q12Heads, skipHeaderGuard: true}),
(e) => e.code === 'abnormal_answer',
'length 仍判异常',
);
});
});
