// 问答第三轮修复回归（2026-12-10，GPT 终审裁决，分支 fix/qa-rework）：
// 只修 Q12 一道题。(a)(b) 按 GPT 改后措辞落实，(c) temperature 0 被否决不做；
// 优先修法：Q12 本题直接给本题标号的坐标证明，不再展示 PQRSTU 范式；
// 其他向量证明题仍保留 PQRSTU 范式＋映射提示＋有限自查，避免把 Q12 答案
// 无条件追加到所有问题共用的 system。
// 全部桩掉 DB/模型与外部接口，不出网、不连数据库。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');

const realProviders = require('../src/ai/providers.js');
const realKb = require('../src/routes/kb.js');

function stubModule(resolvedPath, exportsObj) {
require.cache[resolvedPath] = {
id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
};
}
stubModule(require.resolve('../src/db/dao.js'), {
getSettings: async () => ({}),
getConversation: async () => ({ id: 1}),
createConversation: async () => ({ id: 99}),
addMessage: async () => ({}),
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
stubModule(require.resolve('../src/routes/kb.js'), {
searchKbContext: async () => ({ context: '', refs: [], faq: null, topDistance: 0.9}),
buildRetrievalQuery: (q) => q,
isSmallTalk: realKb.isSmallTalk,
isAnaphoricQuestion: realKb.isAnaphoricQuestion,
resolveFollowUp: realKb.resolveFollowUp,
needsRetrievalContext: realKb.needsRetrievalContext,
});

const router = require('../src/routes/ai.js');
const { buildProofGuidance } = router._test;

const Q12 = '正六边形里向量 OA 等于 CB 怎么证明';

describe('buildProofGuidance 第三轮（GPT 终审：Q12 本题标号证明＋(a)(b)改后措辞，(c)否决）', () => {
it('Q12 本题：给本题标号的坐标证明，不展示 PQRSTU 范式', () => {
const g = buildProofGuidance(Q12, '');
assert.ok(g.includes('【本题坐标证明'), 'Q12 应直接给本题标号的坐标证明');
assert.ok(!g.includes('PQRSTU'), 'Q12 不展示 PQRSTU 范式');
assert.ok(!g.includes('RQ→＝MP→'), 'Q12 不得出现范式结论 RQ＝MP');
assert.ok(!g.includes('以下范式只示范'), 'Q12 没有范式，不应出现范式映射提示');
assert.ok(g.includes('O＝(0，0)'), '须写出中心 O 坐标');
assert.ok(g.includes('A＝(r，0)'), '须写出 A 坐标');
assert.ok(g.includes('B＝(r/2，√3·r/2)'), '须写出 B 坐标（纵坐标取正）');
assert.ok(g.includes('C＝(−r/2，√3·r/2)'), '须写出 C 坐标（纵坐标取正）');
assert.ok(g.includes('OA→＝A−O＝(r，0)−(0，0)＝(r，0)'), '须算出 OA＝A−O');
assert.ok(g.includes('CB→＝B−C＝(r/2−(−r/2)，√3·r/2−√3·r/2)＝(r，0)'), '须算出 CB＝B−C');
assert.ok(g.includes('故 OA→＝CB→'), '须下本题结论 OA＝CB');
});
it('Q12 本题：自查用 GPT (b) 原文措辞，只复核一次、禁改数字硬凑', () => {
const g = buildProofGuidance(Q12, '');
assert.ok(g.includes('逐分量比较 OA→＝A−O 与 CB→＝B−C'), '自查须点名比较 OA 与 CB');
assert.ok(g.includes('只复核一次顶点坐标、向量起终点顺序和减法符号'), '复核只许一次、限定三项');
assert.ok(g.includes('不得改动正确坐标或算术去迁就预期结论'), '禁改数字硬凑');
assert.ok(g.includes('复核后仍不一致，就如实报告结果及无法证明，不得硬下结论'), '复核后仍不一致须如实报告');
});
it('Q12 换个问法仍命中本题证明（标号＋题型都在）', () => {
const g = buildProofGuidance('正六边形 ABCDEF 中心为 O，证明向量 OA＝CB', '');
assert.ok(g.includes('【本题坐标证明'), '同题换问法仍应给本题证明');
assert.ok(!g.includes('PQRSTU'), '同题换问法也不展示 PQRSTU 范式');
});
it('其他六边形向量证明题不误触发 Q12 本题证明', () => {
const g = buildProofGuidance('正六边形里向量 OB 等于 DC 怎么证明', '');
assert.ok(!g.includes('【本题坐标证明'), '非 Q12 的六边形题不得注入 Q12 答案');
assert.ok(g.includes('PQRSTU'), '非 Q12 的向量证明题仍走通用范式');
assert.ok(g.includes('故 RQ→＝MP→'), '通用范式须保留完整减法与结论');
});
it('通用向量证明题：范式＋映射提示＋有限自查（去标号版）', () => {
const g = buildProofGuidance('请用向量证明勾股定理', '');
assert.ok(g.includes('PQRSTU'), '通用向量证明题保留 PQRSTU 范式');
assert.ok(g.includes('以下范式只示范坐标证明的组织方式，不是本题的标号或结论'), '须加 GPT (a) 改后映射提示');
assert.ok(g.includes('须使用本题自己的标号'), '映射提示须要求用本题自己的标号');
assert.ok(g.includes('不得用范式中的 RQ→＝MP→ 代替本题结论'), '映射提示须禁拿范式结论代替本题结论');
assert.ok(g.includes('逐分量比较要证相等的两个向量'), '通用自查不写死 OA/CB 标号');
assert.ok(!g.includes('故 OA→＝CB→'), '通用范式不得下 Q12 的结论');
});
it('非向量证明题：只加步骤要求，不加向量算例与向量自查', () => {
const g = buildProofGuidance('请证明勾股定理', '');
assert.ok(g.includes('证明步骤要求'), '应有步骤要求');
assert.ok(!g.includes('PQRSTU'), '非向量证明题不得注入向量范式');
assert.ok(!g.includes('只复核一次顶点坐标'), '非向量证明题不加向量自查');
});
it('非证明题不注入指导；(c) temperature 0 未实现（GPT 否决）', () => {
assert.equal(buildProofGuidance('牛顿第一定律是什么', ''), '');
assert.equal(buildProofGuidance('集合的表示方法有哪些', ''), '');
// 证明指导是纯文本追加，不含任何 temperature 参数——(c) 本轮不做
assert.ok(!buildProofGuidance(Q12, '').includes('temperature'), '指导文本不得夹带 temperature 参数');
});
});
