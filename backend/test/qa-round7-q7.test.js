// 问答第七轮跟进 Q7（2026-12-10，小修，父级直接定，不送 GPT 审）：
// FAQ 已采用时，context 里图片块正文只留开头 300 码点（表格身份＋样例格），全文略去。
// 根因：Q7 两块周期表图片全文约 9.8k 字进提示词，小模型被带偏去照抄直至截断或回显
// 提示词尾巴，判 abnormal 掉备用线；FAQ 答案本身就是完整回答。只测
// backend/src/routes/kb.js 的 trimImageBlockForFaq；全部纯函数，不出网。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');

const { trimImageBlockForFaq} = require('../src/routes/kb.js');

const IMG_HEAD = '\u3010\u6559\u6750\u63d2\u56fe\u3011人教版高中化学必修第一册\n附录\n第133页表格 元素周期表：按原子序数排列的 118 种元素，每格含原子序数、符号、名称、价层电子排布和相对原子质量；附镧系、锕系及示例格说明。\n标注：';
const CELLS = Array.from({ length: 120}, (_, i) => `${i + 1} X 元素 ${i + 1}s¹ ${i + 1}.00；`).join('');

describe('Round7 Q7：FAQ 已采用时图片块正文只留开头', () => {
it('非图片正文原样返回', () => {
const t = '牛顿第一定律：一切物体总保持匀速直线运动状态或静止状态，直到有外力迫使它改变这种状态为止。';
assert.equal(trimImageBlockForFaq(t), t);
});
it('图片长块截到 300 码点＋全文略，头部身份与字段说明保留', () => {
const full = IMG_HEAD + CELLS;
assert.ok(Array.from(full).length > 300);
const out = trimImageBlockForFaq(full);
assert.equal(Array.from(out).length, 300 + '……（表格全文略）'.length);
assert.ok(out.startsWith(IMG_HEAD));
assert.ok(out.includes('价层电子排布'));
assert.ok(out.endsWith('……（表格全文略）'));
assert.ok(!out.includes('118 X 元素'));
});
it('图片短块（≤300 码点）不动', () => {
const t = '\u3010\u6559\u6750\u63d2\u56fe\u3011人教版高中化学必修第一册\n附录\n第133页表格 元素周期表：小表。';
assert.equal(trimImageBlockForFaq(t), t);
});
it('空串与缺失不炸', () => {
assert.equal(trimImageBlockForFaq(''), '');
assert.equal(trimImageBlockForFaq(null), '');
});
});
