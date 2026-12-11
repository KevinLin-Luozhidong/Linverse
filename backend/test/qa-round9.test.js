// 问答第九轮小修后端测试（2026-12-11，父级直接定，不送 GPT）：
// - Q6 比较提示词补结论定式（结论须写成“因此 X 更接近 Y”的完整句）；
// - 通用找词提示词加列词上限 7 个；
// - 离线 Q6 题面改回用户原话（验收 harness 改动，见 round9-followup/acceptance）。
// 大改（比较槽位检测／门禁失效模式／表格配对／headerRef／找词截断改拒答）等 GPT 裁决
// 后另补测试；本文件只锁定小修行为。
// 只改 backend/src/**；全部桩掉外部接口与数据库，不出网。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');

const aiTest = require('../src/routes/ai.js')._test;
const {
parseQuestionSlots, analyzeQuestion, buildFinalQuestion, Q6_COMPARISON_NOTE,
} = aiTest;

describe('Round9 小修：Q6 比较提示词结论定式', () => {
it('Q6_COMPARISON_NOTE 要求结论写成完整句，不能只列数字', () => {
assert.match(Q6_COMPARISON_NOTE, /因此 X 更接近 Y/);
assert.match(Q6_COMPARISON_NOTE, /不能只列数字/);
});

it('问比较时 buildFinalQuestion 追加结论定式，不问比较时不追加', () => {
const withNote = buildFinalQuestion('细胞色素 c 猕猴和狗的差异', null, '\u3010\u6559\u6750\u6765\u6e901\u3011正文', {});
assert.match(withNote, /因此 X 更接近 Y/);
const withoutNote = buildFinalQuestion('牛顿第一定律是什么', null, '\u3010\u6559\u6750\u6765\u6e901\u3011正文', {});
assert.doesNotMatch(withoutNote, /因此 X 更接近 Y/);
});
});

describe('Round9 小修：通用找词提示词列词上限', () => {
it('含图片材料的 context 追加找词上限 7 个', () => {
const q = buildFinalQuestion('练习册上找单词', null, '\u3010\u6559\u6750\u63d2\u56fe\u3011某页单词矩阵', {});
assert.match(q, /一次最多列 7 个/);
assert.match(q, /不得跨多册多页连续枚举/);
});

it('不含图片材料的 context 不追加图片材料说明', () => {
const q = buildFinalQuestion('练习册上找单词', null, '纯文字材料', {});
assert.doesNotMatch(q, /一次最多列 7 个/);
});
});

describe('Round9 诊断复现：浏览器原题当前行为', () => {
it('浏览器原题建不出比较槽位（门禁不适用；槽位推断等 GPT 裁决点 1）', () => {
const q = '细胞色素 c 猕猴和狗的差异';
const slots = parseQuestionSlots(q, q);
assert.equal(slots.some((s) => s.kind === 'comparison'), false);
});

it('显式比较问法仍建得出比较槽位（第八轮路径不变）', () => {
const q = '细胞色素 c 表里，猕猴和狗与人的氨基酸差异各是多少，哪个更接近人类';
const slots = parseQuestionSlots(q, q);
const slot = slots.find((s) => s.kind === 'comparison');
assert.ok(slot);
assert.deepEqual(slot.subjects, ['猕猴', '狗']);
assert.equal(slot.reference, '人');
assert.equal(slot.indicator, '氨基酸差异');
});
});
