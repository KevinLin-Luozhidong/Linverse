// 问答第六轮跟进 Q10（2026-12-10，小修，父级直接定，不送 GPT 审）：
// 目录块已进上下文、模型仍不写课次——buildFinalQuestion 只在“问课次＋材料
// 含目录”时追加一句课次说明；无目录材料时不追加，不让模型编造课次。
// 只测 backend/src/routes/ai.js 的 buildFinalQuestion；全部纯函数，不出网。
// 注意：本文件不写字面量（第六轮教训：muse.write 会吞该字面量），
// 标记一律用 CIT(n) 拼接。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');

const { buildFinalQuestion, Q10_LESSON_NOTE, contextHasDirectoryBlock} = require('../src/routes/ai.js')._test;
const CIT = (n) => '';
const NOTE_KEY = '按目录中的课名条目直接给出课次';
const NO_FABRICATE = '不得编造课次';

const DIR_SHANG = '目\u2003录\n第一单元\n1 沁园春·长沙/毛泽东\n2 立在地球边上放号/郭沫若\n3 百合花/茹志鹃\n7 短歌行/曹操\n12\n34\n目录';
const DIR_XIA = '目\u2003录\n第四单元\n16 阿房宫赋/杜牧\n17 赤壁赋/苏轼\n目录';
// 贴近真实检索 context：目录块以“前言”头进场。
const CTX_DIR_SHANG = CIT(1) + '《人教版高中语文必修上册》第一单元，前言：\n' + DIR_SHANG;
const CTX_DIR_XIA = CIT(1) + '《人教版高中语文必修下册》第四单元，前言：\n' + DIR_XIA;
const CTX_NO_DIR = CIT(1) + '《人教版高中语文必修上册》第一单元，第1页：\n沁园春·长沙是毛泽东的一首词，写于 1925 年。';

describe('Round6 followup Q10：课次说明句存在', () => {
it('Q10_LESSON_NOTE 措辞：按目录给课次、句末写来源标记、目录无该课不得编造', () => {
assert.equal(typeof Q10_LESSON_NOTE, 'string');
assert.ok(Q10_LESSON_NOTE.includes(NOTE_KEY));
assert.ok(Q10_LESSON_NOTE.includes('第1课'));
assert.ok(Q10_LESSON_NOTE.includes('在该句末写' + CIT('N')));
assert.ok(Q10_LESSON_NOTE.includes(NO_FABRICATE));
assert.ok(Q10_LESSON_NOTE.includes('第几课'));
});
});

describe('Round6 followup Q10：目录结构判定（context 字符串版）', () => {
it('真目录块：全角空格标题＋单元＋多条目，页码噪声不算条目', () => {
assert.equal(contextHasDirectoryBlock(CTX_DIR_SHANG), true);
assert.equal(contextHasDirectoryBlock(CTX_DIR_XIA), true);
});
it('无目录正文不触发', () => {
assert.equal(contextHasDirectoryBlock(CTX_NO_DIR), false);
assert.equal(contextHasDirectoryBlock(''), false);
assert.equal(contextHasDirectoryBlock(null), false);
});
it('缺任一结构要素不触发：无“目录”标题行／无单元／只有一条目', () => {
assert.equal(contextHasDirectoryBlock('第一单元\n1 沁园春·长沙/毛泽东\n2 立在地球边上放号/郭沫若'), false);
assert.equal(contextHasDirectoryBlock('目\u2003录\n1 沁园春·长沙/毛泽东\n2 立在地球边上放号/郭沫若'), false);
assert.equal(contextHasDirectoryBlock('目\u2003录\n第一单元\n1 沁园春·长沙/毛泽东'), false);
assert.equal(contextHasDirectoryBlock('这本书的目录在前面。\n第一单元\n1 沁园春·长沙/毛泽东\n2 立在地球边上放号/郭沫若'), false);
});
});

describe('Round6 followup Q10：buildFinalQuestion 双条件触发', () => {
it('问“第几课”＋含目录材料：提示词含课次说明句', () => {
const p = buildFinalQuestion('沁园春·长沙是第几课', null, CTX_DIR_SHANG);
assert.ok(p.includes(NOTE_KEY), '应含课次说明句');
assert.ok(p.includes(NO_FABRICATE));
assert.ok(p.includes('在该句末写' + CIT('N')));
// 课次说明句落在资料说明之后、用户问题之前。
assert.ok(p.indexOf(NOTE_KEY) > p.indexOf('采用教材内容时，在相应句末写'));
assert.ok(p.indexOf(NOTE_KEY) < p.indexOf('用户问题：沁园春·长沙是第几课'));
});
it('问“第几课”＋无目录材料：提示词不含课次说明句（不得诱使编造）', () => {
const p = buildFinalQuestion('沁园春·长沙是第几课', null, CTX_NO_DIR);
assert.ok(!p.includes(NOTE_KEY));
assert.ok(!p.includes(NO_FABRICATE));
});
it('不问课次＋含目录材料：提示词不含课次说明句', () => {
const p = buildFinalQuestion('沁园春·长沙是什么意思', null, CTX_DIR_SHANG);
assert.ok(!p.includes(NOTE_KEY));
const p2 = buildFinalQuestion('这本书有多少课', null, CTX_DIR_SHANG);
assert.ok(!p2.includes(NOTE_KEY));
});
it('问法覆盖“哪一课／课次”；目录在但问的是别册的课：句仍在（句内“目录无该课不得编造”兜底）', () => {
const pWhich = buildFinalQuestion('阿房宫赋是哪一课', null, CTX_DIR_XIA);
assert.ok(pWhich.includes(NOTE_KEY));
const pOtherBook = buildFinalQuestion('阿房宫赋是第几课', null, CTX_DIR_SHANG);
assert.ok(pOtherBook.includes(NOTE_KEY), '上册目录问下册的课：句仍触发，靠句内禁编造兜底');
});
it('五道目录回归题的问法全触发', () => {
const cases = [
['沁园春·长沙是第几课', CTX_DIR_SHANG],
['立在地球边上放号是第几课', CTX_DIR_SHANG],
['百合花是第几课', CTX_DIR_SHANG],
['短歌行是第几课', CTX_DIR_SHANG],
['阿房宫赋是第几课', CTX_DIR_XIA],
];
for (const [q, ctx] of cases) {
assert.ok(buildFinalQuestion(q, null, ctx).includes(NOTE_KEY), q);
}
});
it('B 臂开启时课次说明句与 B 臂指令句共存，不互相顶掉', () => {
const p = buildFinalQuestion('沁园春·长沙是第几课', null, CTX_DIR_SHANG, { citationArm: 'B'});
assert.ok(p.includes(NOTE_KEY));
assert.ok(p.includes('若实际采用了本轮教材材料'));
});
it('FAQ 命中时课次说明句仍在（FAQ 块＋资料说明同在）', () => {
const faq = { question: '沁园春·长沙是哪一课', answer: '第一课。', book: '人教版高中语文必修上册', page_start: 1, page_end: 1, sourceNo: 2};
const p = buildFinalQuestion('沁园春·长沙是第几课', faq, CTX_DIR_SHANG);
assert.ok(p.includes(NOTE_KEY));
assert.ok(p.includes('候选教材资料'));
});
});
