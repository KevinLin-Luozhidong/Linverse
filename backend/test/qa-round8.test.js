// 问答第八轮后端实施（2026-12-11，GPT 裁决 A＋C＋D）：
// - A 比较槽位与整题核验（正确数字＋反向结论、主体数值交换、“分别”顺序、相等值、
//   仅有结论、双相反结论、独立认领不得绕过比较失败）；
// - C 确定性目录（全库精确匹配＋书册提示＋去重、提示词正反向、正文输出门）；
// - D 引用核验倒挂修复（句首标记附着、覆盖取代重叠、多源判歧义、元句补验）。
// 只改 backend/src/**；全部桩掉外部接口与数据库，不出网。
// 注意：本文件含教材来源标记字面量（第六轮教训：muse.write 会吞该字面量，
// 本文件经 Python 写入并逐条核对；以后改动含该字面量的行须同样核对）。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const aiTest = require('../src/routes/ai.js')._test;
const {
  verifyCitations, parseQuestionSlots, analyzeQuestion, checkComparisonAnswer,
  attachMarkers, splitAnswerUnits, pageRangeCovers, resolveLessonEvidence,
  checkLessonAnswer, buildFinalQuestion, Q10_LESSON_NOTE, applyAnswerGates,
  needsAnswerGateBuffer,
} = aiTest;
const realKb = require('../src/routes/kb.js');
const { queryDirectoryForLesson, extractBookHint } = realKb;

const CIT = (n) => '【教材来源' + n + '】';
const REF = (sourceNo, book, page_start = 1, page_end = 1) => ({ sourceNo, book, page_start, page_end });
const SS = (sourceNo, headerText, bodyParts) => ({ sourceNo, headerText, bodyParts });

// ---------- A：比较核验反例 ----------
describe('Round8 A：比较核验反例', () => {
  const q6n = '细胞色素 c 表里，猕猴和狗与人的氨基酸差异各是多少，哪个更接近人类';
  const qi6 = analyzeQuestion(q6n, '');
  const slots6 = parseQuestionSlots(q6n, '');
  const ss6 = [SS(1, '头', ['（猕猴 1、狗 11 个）'])];
  const refs6 = [REF(1, '人教版高中生物必修第二册', 107, 107)];
  const gate = (ans, ss = ss6) => checkComparisonAnswer(ans, { question: q6n, topicQuestion: '', qInfo: qi6, slots: slots6, sentSources: ss });
  const correctSentence = '根据教材，猕猴与人的氨基酸差异是1，狗与人的氨基酸差异是11，因此猕猴更接近人。' + CIT(1);

  it('正确数字＋反向结论：核验失败，走确定性比较句', () => {
    const r = gate('猕猴与人的氨基酸差异为1个，狗与人的氨基酸差异为11个，狗更接近人类。');
    assert.equal(r.ok, false);
    assert.equal(r.reason, 'wrong-conclusion');
    assert.equal(r.answer, correctSentence);
  });
  it('主体数值交换：配对不在来源里，核验失败', () => {
    const r = gate('猕猴与人的氨基酸差异为11个，狗与人的氨基酸差异为1个，猕猴更接近人类。');
    assert.equal(r.ok, false);
    assert.equal(r.reason, 'pair-not-in-source');
    assert.equal(r.answer, correctSentence);
  });
  it('“分别”顺序变化：按顺序配对后值错位，核验失败', () => {
    const r = gate('猕猴和狗与人的氨基酸差异分别是11个和1个，猕猴更接近人类。');
    assert.equal(r.ok, false);
    assert.equal(r.reason, 'pair-not-in-source');
  });
  it('相等值：同样接近通过；相等值下“更接近”不通过', () => {
    const ss5 = [SS(1, '头', ['（猕猴 5、狗 5 个）'])];
    const ok = gate('猕猴与人的氨基酸差异为5个，狗与人的氨基酸差异为5个，二者同样接近人类。', ss5);
    assert.equal(ok.ok, true);
    const bad = gate('猕猴与人的氨基酸差异为5个，狗与人的氨基酸差异为5个，猕猴更接近人类。', ss5);
    assert.equal(bad.ok, false);
    assert.equal(bad.reason, 'equal-not-closer');
  });
  it('仅有结论：错的失败、走确定性句；对的从来源补值后通过', () => {
    const bad = gate('狗更接近人类。');
    assert.equal(bad.ok, false);
    assert.equal(bad.reason, 'wrong-conclusion');
    assert.equal(bad.answer, correctSentence);
    const ok = gate('猕猴更接近人类。');
    assert.equal(ok.ok, true);
  });
  it('同题两个相反结论：不能取其一通过', () => {
    const r = gate('猕猴更接近人类，狗更接近人类。');
    assert.equal(r.ok, false);
    assert.equal(r.reason, 'wrong-conclusion');
  });
  it('正确数字＋反向结论：无标记答案也不得经独立认领／格式 5 拿卡', () => {
    const r = verifyCitations('猕猴与人的氨基酸差异为1个，狗与人的氨基酸差异为11个，狗更接近人类。', refs6, { question: q6n, sentSources: ss6 });
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('正确数字＋正确结论：无标记答案可认领', () => {
    const r = verifyCitations('猕猴与人的氨基酸差异为1个，狗与人的氨基酸差异为11个，猕猴更接近人类。', refs6, { question: q6n, sentSources: ss6 });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
});

// ---------- C：确定性目录 ----------
describe('Round8 C：确定性目录', () => {
  const dirText = (entries) => ['目录', '第一单元', ...entries].join('\n');
  const rowA = { book: '人教版高中语文必修上册', chapter: '', section: '', page_start: -1, page_end: -1, text: dirText(['1 沁园春·长沙', '2 立在地球边上放号', '3 百合花']) };
  const rowB = { book: '人教版高中语文必修下册', chapter: '', section: '', page_start: -1, page_end: -1, text: dirText(['1 子路、曾皙、冉有、公西华侍坐', '2 报任安书', '16 阿房宫赋']) };
  const rowB2 = { book: '人教版高中语文必修下册', chapter: '', section: '', page_start: -2, page_end: -2, text: dirText(['1 子路、曾皙、冉有、公西华侍坐', '2 报任安书', '8 阿房宫赋']) };
  const rowC = { book: '人教版高中语文选修上册', chapter: '', section: '', page_start: -1, page_end: -1, text: dirText(['1 百合花', '2 哦，香雪']) };

  it('全库精确匹配：唯一／多书同名／同书冲突／无命中', () => {
    const unique = queryDirectoryForLesson([rowA, rowB], '百合花', '');
    assert.equal(unique.status, 'unique');
    assert.equal(unique.lessonNo, 3);
    assert.equal(unique.book, '人教版高中语文必修上册');
    const multi = queryDirectoryForLesson([rowA, rowB, rowC], '百合花', '');
    assert.equal(multi.status, 'multiBook');
    assert.deepEqual(multi.books.map((b) => b.book), ['人教版高中语文必修上册', '人教版高中语文选修上册']);
    assert.deepEqual(multi.books.map((b) => b.lessonNo), [3, 1]);
    const conflict = queryDirectoryForLesson([rowB, rowB2], '阿房宫赋', '');
    assert.equal(conflict.status, 'conflict');
    assert.deepEqual(conflict.books.map((b) => b.lessonNo).sort((a, b) => a - b), [8, 16]);
    assert.equal(queryDirectoryForLesson([rowA, rowB], '荷花淀', '').status, 'none');
  });
  it('书册提示：只看提示的书；同书重复目录块去重为一本', () => {
    const hinted = queryDirectoryForLesson([rowA, rowB, rowC], '百合花', '人教版高中语文必修上册');
    assert.equal(hinted.status, 'unique');
    assert.equal(hinted.lessonNo, 3);
    const dup = queryDirectoryForLesson([rowA, { ...rowA, page_start: -2, page_end: -2 }], '百合花', '');
    assert.equal(dup.status, 'unique');
  });
  it('书册提示只认像书名的《》：课名本身带《》不算书', () => {
    assert.equal(extractBookHint('《人教版高中语文必修上册》里百合花是哪一课'), '人教版高中语文必修上册');
    assert.equal(extractBookHint('《沁园春·长沙》是哪一课'), '');
    assert.equal(extractBookHint('百合花是哪一课', '人教版高中语文必修上册'), '');
  });
  it('证据解析：目录唯一／非目录正文唯一／无证据', () => {
    const q10 = '百合花是哪一课';
    const dirEv = { status: 'unique', lessonNo: 3, book: '人教版高中语文必修上册', sourceNo: 1, lessonDisplay: '百合花' };
    const fromDir = resolveLessonEvidence(q10, '', [], [], dirEv);
    assert.equal(fromDir.status, 'unique');
    assert.equal(fromDir.lessonNo, 3);
    assert.equal(fromDir.sourceNo, 1);
    const fromBody = resolveLessonEvidence(q10, '', [SS(1, '头', ['百合花是第3课。'])], [], null);
    assert.equal(fromBody.status, 'unique');
    assert.equal(fromBody.lessonNo, 3);
    assert.equal(resolveLessonEvidence(q10, '', [], [], null).status, 'none');
  });
  it('正文输出门：与证据不一致改确定句；无证据断言改固定无法确认说明', () => {
    const q10 = '百合花是哪一课';
    const slots = parseQuestionSlots(q10, '');
    const dirEv = { status: 'unique', lessonNo: 3, book: '人教版高中语文必修上册', sourceNo: 1, lessonDisplay: '百合花' };
    const wrong = checkLessonAnswer('百合花是第4课。', { question: q10, topicQuestion: '', slots, lessonEvidence: dirEv });
    assert.equal(wrong.ok, false);
    assert.equal(wrong.answer, '百合花是第3课' + CIT(1) + '。');
    assert.equal(checkLessonAnswer('百合花是第3课。', { question: q10, topicQuestion: '', slots, lessonEvidence: dirEv }).ok, true);
    const noEv = checkLessonAnswer('百合花是第4课。', { question: q10, topicQuestion: '', slots, lessonEvidence: { status: 'none' } });
    assert.equal(noEv.ok, false);
    assert.equal(noEv.answer, '现有教材材料不足以确认该课的课次。');
    assert.equal(checkLessonAnswer('我不知道百合花是第几课。', { question: q10, topicQuestion: '', slots, lessonEvidence: { status: 'none' } }).ok, true);
  });
  it('正文输出门：多书同名时须按书限定，否则改固定无法确认说明', () => {
    const q10 = '百合花是哪一课';
    const slots = parseQuestionSlots(q10, '');
    const ev = { status: 'multiBook', books: [{ book: '人教版高中语文必修上册', lessonNo: 3 }, { book: '人教版高中语文选修上册', lessonNo: 1 }] };
    assert.equal(checkLessonAnswer('《人教版高中语文必修上册》里百合花是第3课。', { question: q10, topicQuestion: '', slots, lessonEvidence: ev }).ok, true);
    const bare = checkLessonAnswer('百合花是第3课。', { question: q10, topicQuestion: '', slots, lessonEvidence: ev });
    assert.equal(bare.ok, false);
    assert.equal(bare.answer, '现有教材材料不足以确认该课的课次。');
  });
  it('提示词：唯一证据给正向、反向提示互斥，多书／冲突给对应变体', () => {
    const q10 = '百合花是哪一课';
    const dirEv = { status: 'unique', lessonNo: 3, book: '人教版高中语文必修上册', sourceNo: 1, lessonDisplay: '百合花' };
    const unique = buildFinalQuestion(q10, null, '目录材料', { lessonEvidence: dirEv });
    assert.ok(unique.includes(Q10_LESSON_NOTE));
    // 目录来源编号写死：模型不再猜【教材来源N】的 N。
    assert.ok(unique.includes('本轮目录在【教材来源1】'));
    assert.ok(!unique.includes('现有教材材料不足以确认该课的课次'));
    const none = buildFinalQuestion(q10, null, '目录材料', { lessonEvidence: { status: 'none' } });
    assert.ok(none.includes('现有教材材料不足以确认该课的课次'));
    assert.ok(!none.includes(Q10_LESSON_NOTE));
    assert.ok(buildFinalQuestion(q10, null, '目录材料', { lessonEvidence: { status: 'multiBook' } }).includes('多本书的目录中都出现'));
    assert.ok(buildFinalQuestion(q10, null, '目录材料', { lessonEvidence: { status: 'conflict' } }).includes('证据冲突'));
  });
  it('输出门总入口：比较与课次两道门都生效；非比较／非课次问题不暂存', () => {
    const q6n = '细胞色素 c 表里，猕猴和狗与人的氨基酸差异各是多少，哪个更接近人类';
    const ss6 = [SS(1, '头', ['（猕猴 1、狗 11 个）'])];
    const refs6 = [REF(1, '人教版高中生物必修第二册', 107, 107)];
    const gatedA = applyAnswerGates('猕猴与人的氨基酸差异为1个，狗与人的氨基酸差异为11个，狗更接近人类。', { question: q6n, topicQuestion: '', sentSources: ss6, refs: refs6, lessonEvidence: null, directoryEvidence: null });
    assert.equal(gatedA, '根据教材，猕猴与人的氨基酸差异是1，狗与人的氨基酸差异是11，因此猕猴更接近人。' + CIT(1));
    const q10 = '百合花是哪一课';
    const dirEv = { status: 'unique', lessonNo: 3, book: '人教版高中语文必修上册', sourceNo: 1, lessonDisplay: '百合花' };
    const gatedC = applyAnswerGates('百合花是第4课。', { question: q10, topicQuestion: '', sentSources: [], refs: [], lessonEvidence: dirEv, directoryEvidence: null });
    assert.equal(gatedC, '百合花是第3课' + CIT(1) + '。');
    assert.equal(needsAnswerGateBuffer(q6n, ''), true);
    assert.equal(needsAnswerGateBuffer(q10, ''), true);
    assert.equal(needsAnswerGateBuffer('这道题怎么做', ''), false);
  });
});

// ---------- D：引用核验倒挂修复 ----------
describe('Round8 D：引用核验倒挂修复', () => {
  it('答案首标记／新行首标记／连续标记组归属', () => {
    let text = CIT(1) + '答案是44.955912。';
    let units = splitAnswerUnits(text);
    assert.equal(attachMarkers(text, units)[0].unitIdx, 0);
    text = '第一句。\n' + CIT(1) + '第二句是答案。';
    units = splitAnswerUnits(text);
    assert.equal(attachMarkers(text, units)[0].unitIdx, 1);
    text = CIT(1) + CIT(2) + '答案是44.955912。';
    units = splitAnswerUnits(text);
    const marks = attachMarkers(text, units);
    assert.deepEqual(marks.map((m) => m.unitIdx), [0, 0]);
  });
  it('覆盖取代重叠：完整覆盖才认领', () => {
    assert.equal(pageRangeCovers({ page_start: 31, page_end: 32 }, 31, 32), true);
    assert.equal(pageRangeCovers({ page_start: 31, page_end: 32 }, 32, 33), false);
    assert.equal(pageRangeCovers({ page_start: 33, page_end: 33 }, 33, 34), false);
    assert.equal(pageRangeCovers({ page_start: 33, page_end: 34 }, 33, 34), true);
    assert.equal(pageRangeCovers({ page_start: 32, page_end: 33 }, 33, 33), true);
    assert.equal(pageRangeCovers({ page_start: 0, page_end: 0 }, 1, 1), false);
  });
  it('同书多源完整覆盖：页码路径不登记；唯一覆盖才登记', () => {
    const book = '人教版高中化学必修第一册';
    const two = [
      REF(1, book, 32, 33),
      REF(2, book, 33, 34),
    ];
    const amb = verifyCitations('详见《人教版高中化学必修第一册》第33页。', two, { question: '这道题怎么做', sentSources: [] });
    assert.equal(amb.status, 'unverified');
    assert.deepEqual(amb.verified, []);
    const one = [REF(1, book, 32, 33)];
    const single = verifyCitations('详见《人教版高中化学必修第一册》第33页。', one, { question: '这道题怎么做', sentSources: [SS(1, '头', ['无关内容。'])] });
    assert.equal(single.status, 'verified');
    assert.deepEqual(single.verified.map((v) => v.sourceNo), [1]);
  });
  it('元句补验：另句公式可为元句引用补验；空整题事实不能通过', () => {
    const q8 = '葡萄糖缓慢氧化的化学方程式是什么';
    const refs = [REF(1, '人教版高中化学必修第一册', 31, 32)];
    const ss = [SS(1, '头', ['葡萄糖缓慢氧化：C₆H₁₂O₆+6O₂→6CO₂+6H₂O。'])];
    const meta = verifyCitations('在第31页找到。' + CIT(1) + '葡萄糖缓慢氧化的化学方程式是 C₆H₁₂O₆+6O₂→6CO₂+6H₂O。', refs, { question: q8, sentSources: ss });
    assert.equal(meta.status, 'verified');
    assert.deepEqual(meta.verified.map((v) => v.sourceNo), [1]);
    const empty = verifyCitations('见第31页。' + CIT(1), refs, { question: q8, sentSources: ss });
    assert.equal(empty.status, 'unverified');
    assert.deepEqual(empty.verified, []);
  });
  it('局部解析失败：元句补验时有未解析断言不得过滤后通过', () => {
    const q7 = '元素周期表里 106 号以后的格子有没有写价层电子排布';
    const refs = [
      REF(1, '人教版高中化学必修第二册', 133, 133),
      REF(2, '人教版高中化学必修第一册', 133, 133),
    ];
    const ss = [
      SS(1, '头', ['106 Sg 至 118 Og 格的价层电子排布见附表。']),
      SS(2, '头', ['元素周期表：按原子序数排列的 118 种元素，1～105 号元素格含价层电子排布（106 Sg 至 118 Og 格未列出价层电子排布）。']),
    ];
    const bad = verifyCitations('在第133页找到。' + CIT(2) + '106 号以后的格子没有写价层电子排布，107 号以后的格子可能也没有写。', refs, { question: q7, sentSources: ss });
    assert.equal(bad.status, 'unverified');
    assert.deepEqual(bad.verified, []);
    const good = verifyCitations('在第133页找到。' + CIT(2) + '106 号以后的格子没有写价层电子排布。', refs, { question: q7, sentSources: ss });
    assert.equal(good.status, 'verified');
    assert.deepEqual(good.verified.map((v) => v.sourceNo), [2]);
  });
  it('Q14 固定句式：句首标记＋另句引页，真来源登记、错来源不登记', () => {
    const q8 = '葡萄糖缓慢氧化的化学方程式是什么';
    const book = '人教版高中化学必修第一册';
    const refs = [
      REF(1, book, 31, 32),
      REF(2, book, 32, 33),
      REF(3, book, 33, 34),
      REF(4, book, 33, 33),
      REF(5, book, 34, 35),
    ];
    const ss = [
      SS(1, '头', ['葡萄糖缓慢氧化：C₆H₁₂O₆+6O₂→6CO₂+6H₂O。']),
      SS(2, '头', ['无关内容。']),
      SS(3, '头', ['无关内容。']),
      SS(4, '头', ['无关内容。']),
      SS(5, '头', ['无关内容。']),
    ];
    const ans = CIT(1) + '葡萄糖缓慢氧化的化学方程式是 C₆H₁₂O₆+6O₂→6CO₂+6H₂O。详见《人教版高中化学必修第一册》第32页。';
    const r = verifyCitations(ans, refs, { question: q8, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
});
