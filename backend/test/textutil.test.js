const assert = require('node:assert');
const { describe, test} = require('node:test');
const providers = require('../src/ai/providers');
const { stripTrailingSeparators} = providers._test;

// 存库前剥回答末尾连续分隔行：模型偶发答完后反复输出 ---，
// 2026-11-28 实测一条回答后跟了 569 行 ---。只剥末尾那串，正文不动。
describe('stripTrailingSeparators（剥回答末尾的分隔行）', () => {
test('末尾一串 --- 剥掉，正文保留', () => {
assert.equal(
stripTrailingSeparators('答案正文\n\n---\n\n---\n\n---\n'),
'答案正文',
);
});
test('中间的 --- 不动，只动末尾', () => {
assert.equal(
stripTrailingSeparators('第一段\n\n---\n\n第二段'),
'第一段\n\n---\n\n第二段',
);
});
test('单个末尾 --- 也剥掉', () => {
assert.equal(stripTrailingSeparators('答案\n\n---'), '答案');
});
test('*** 与 ___ 同样剥', () => {
assert.equal(
stripTrailingSeparators('答案\n\n***\n\n___\n'),
'答案',
);
});
test('没有分隔行：原样返回', () => {
assert.equal(
stripTrailingSeparators('答案正文\n\n第二段'),
'答案正文\n\n第二段',
);
});
test('末尾带正文的分隔行不剥（不是纯分隔尾巴）', () => {
assert.equal(
stripTrailingSeparators('答案\n\n---\n\n某某书第 21 页'),
'答案\n\n---\n\n某某书第 21 页',
);
});
test('空串与全是分隔行不炸', () => {
assert.equal(stripTrailingSeparators(''), '');
assert.equal(stripTrailingSeparators('---\n\n---\n'), '');
});
});
