// 问答第九轮后端测试（2026-12-11）：
// - 小修（父级直接定，不送 GPT）：Q6 比较提示词结论定式、通用找词提示词列词上限 7 个、
//   离线 Q6 题面改回用户原话；
// - 大改（GPT 裁决五点）：比较槽位严格来源侧推断、门禁失效模式澄清、Markdown 表格按列
//   配对、headerRef 同块候选、找词题 length 截断直接拒答。
// 只改 backend/src/**；全部桩掉外部接口与数据库，不出网。
// 注意：本文件用 CIT() 拼教材来源标记（muse.write 会吞【教材来源N】字面量，
// 含该字面量的断言须用拼接写法并逐条核对）。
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
it('浏览器原题在 parseQuestionSlots 层建不出比较槽位（推断在门禁入口做，见点 1）', () => {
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

// ---------- 第九轮大改（GPT 裁决五点）：点 1–4 比较门禁 ----------
const {
  checkComparisonAnswer, extractSourceComparisonValues, parseMarkdownTables,
  extractTableComparisonPairs, inferComparisonSlot, assessComparisonEvidence,
  comparisonFallback, COMPARISON_UNKNOWN_ANSWER, COMPARISON_CLARIFY_TABLE_ANSWER,
} = aiTest;
const CIT = (n) => '【教材来源' + n + '】';
const SS = (sourceNo, headerText, bodyParts) => ({ sourceNo, headerText, bodyParts });

// p103 真实形态（生物必修二 p107 细胞色素 c 表）：表头行＋分隔行＋数值行，
// 引导句在表头之上；DNA 讨论句在同一 part 里，是 headerRef 陷阱。
const P103_PART = '3．细胞色素c是细胞中普遍含有的一种蛋白质，约有104个氨基酸，据测算，它的氨基酸序列每2 000万年才发生1%的改变。不同生物与人的细胞色素c氨基酸序列的差异如下表所示。\n\n| 生物名称 | 黑猩猩 | 猕猴 | 狗 | 鸡 |\n|---|---:|---:|---:|---:|\n| 氨基酸差异/个 | 0 | 1 | 11 | 13 |';
const DNA_PART = '2．人与猕猴和长臂猿的某段同源DNA的差异分别为2.4%、5.3%。人与黑猩猩基因组的差异只有3%。';
const P103_FULL_PART = DNA_PART + '\n\n' + P103_PART;
const IMG_PART = '【教材插图】人教版高中生物学必修2 遗传与进化\n第6章 生物的进化\n第107页表格：细胞色素 c 表中部：不同生物与人的细胞色素 c 氨基酸序列差异（猕猴 1、狗 11 个）。\n标注：猕猴：1；狗：11';
const Q_OFF = '细胞色素 c 表里，猕猴和狗与人的氨基酸差异各是多少，哪个更接近人类';
const Q_BRO = '细胞色素 c 猕猴和狗的差异';
const Q_NOREF = '猕猴和狗的氨基酸差异各是多少';
const qiOff = analyzeQuestion(Q_OFF, '');
const slotsOff = parseQuestionSlots(Q_OFF, '');
const slotOff = slotsOff.find((s) => s.kind === 'comparison');
const qiBro = analyzeQuestion(Q_BRO, '');
const slotsBro = parseQuestionSlots(Q_BRO, '');
const GOOD_ANS = '猕猴与人的氨基酸差异是1个，狗与人的氨基酸差异是11个，因此猕猴更接近人。';
const BAD_CONC_ANS = '猕猴与人的氨基酸差异是1个，狗与人的氨基酸差异是11个，因此狗更接近人。';
const DETERMINISTIC = '根据教材，猕猴与人的氨基酸差异是1，狗与人的氨基酸差异是11，因此猕猴更接近人。';

describe('Round9 点 3：Markdown 表格按列配对', () => {
  it('表头＋分隔行＋数据行识别，引导句算表块一部分', () => {
    const tables = parseMarkdownTables(P103_PART);
    assert.equal(tables.length, 1);
    assert.deepEqual(tables[0].header, ['生物名称', '黑猩猩', '猕猴', '狗', '鸡']);
    assert.equal(tables[0].rows.length, 1);
    assert.match(tables[0].leadIn, /如下表所示/);
  });
  it('无分隔行不是表；列数不一致的数据行丢弃', () => {
    assert.equal(parseMarkdownTables('| A | B |\n| x | y |\n| 1 | 2 |').length, 0);
    const bad = parseMarkdownTables('| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 氨基酸差异/个 | 1 |\n| 氨基酸差异/个 | 1 | 11 |');
    assert.equal(bad.length, 1);
    assert.equal(bad[0].rows.length, 1);
  });
  it('按列配对：单位后缀匹配，值对齐列', () => {
    const tables = parseMarkdownTables(P103_PART);
    const { pairs, indicator } = extractTableComparisonPairs(tables[0], slotOff);
    assert.equal(indicator, '氨基酸差异');
    assert.deepEqual(pairs, [{ subject: '猕猴', value: 1 }, { subject: '狗', value: 11 }]);
  });
  it('indicator 为空：唯一数值行才认指标，多行判歧义不猜', () => {
    const tables = parseMarkdownTables(P103_PART);
    const probe = { subjects: ['猕猴', '狗'], indicator: null };
    const one = extractTableComparisonPairs(tables[0], probe);
    assert.equal(one.indicator, '氨基酸差异');
    assert.equal(one.pairs.length, 2);
    const twoRows = parseMarkdownTables('| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 氨基酸差异/个 | 1 | 11 |\n| 分子量/道尔顿 | 100 | 200 |')[0];
    const two = extractTableComparisonPairs(twoRows, probe);
    assert.equal(two.indicator, null);
    assert.deepEqual(two.pairs, []);
  });
  it('转置表（主体作行）不支持：不静默配对', () => {
    const t = parseMarkdownTables('| 指标 | 数值 |\n|---|---:|\n| 猕猴 | 1 |\n| 狗 | 11 |')[0];
    assert.deepEqual(extractTableComparisonPairs(t, slotOff).pairs, []);
  });
  it('区间／多数字单元格不认', () => {
    const t = parseMarkdownTables('| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 氨基酸差异/个 | 2～4 | 11 |')[0];
    assert.deepEqual(extractTableComparisonPairs(t, slotOff).pairs, [{ subject: '狗', value: 11 }]);
    const t2 = parseMarkdownTables('| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 氨基酸差异/个 | 1、2 | 11 |')[0];
    assert.deepEqual(extractTableComparisonPairs(t2, slotOff).pairs, [{ subject: '狗', value: 11 }]);
  });
  it('p103-only 来源取值闭合：值＋参考对象＋指标', () => {
    const ss = [SS(3, '头', [P103_FULL_PART])];
    const src = extractSourceComparisonValues(slotOff, ss, qiOff);
    assert.equal(src.values.get('猕猴').value, 1);
    assert.equal(src.values.get('猕猴').sourceNo, 3);
    assert.equal(src.values.get('狗').value, 11);
    assert.equal(src.headerRef, '人');
    assert.deepEqual([...src.indicators], ['氨基酸差异']);
  });
  it('p103-only 全路径：正确答案通过，错误结论走确定性比较句', () => {
    const ss = [SS(3, '头', [P103_FULL_PART])];
    const ctx = { question: Q_OFF, topicQuestion: '', qInfo: qiOff, slots: slotsOff, sentSources: ss };
    assert.equal(checkComparisonAnswer(GOOD_ANS, ctx).ok, true);
    const bad = checkComparisonAnswer(BAD_CONC_ANS, ctx);
    assert.equal(bad.ok, false);
    assert.equal(bad.reason, 'wrong-conclusion');
    assert.equal(bad.answer, DETERMINISTIC + CIT(3));
  });
});

describe('Round9 点 4：headerRef 只取同块表头／标注', () => {
  const full = [SS(1, '头', [IMG_PART]), SS(3, '头', [P103_FULL_PART])];
  it('DNA 讨论句不再当参考对象：取到“人”，不是陷阱串', () => {
    const qiNoRef = analyzeQuestion(Q_NOREF, '');
    const slotsNoRef = parseQuestionSlots(Q_NOREF, '');
    const slotNoRef = slotsNoRef.find((s) => s.kind === 'comparison');
    const src = extractSourceComparisonValues(slotNoRef, full, qiNoRef);
    assert.equal(src.headerRef, '人');
    assert.equal(comparisonFallback(slotNoRef, full, qiNoRef), DETERMINISTIC + CIT(1));
  });
  it('多候选参考对象冲突 → headerRef=null', () => {
    const annHuman = '第107页表格：不同生物与人的细胞色素 c 氨基酸序列差异（猕猴 1、狗 11 个）。\n标注：猕猴：1；狗：11';
    const annGibbon = '第108页表格：不同生物与长臂猿的细胞色素 c 氨基酸序列差异（猕猴 1、狗 11 个）。\n标注：猕猴：1；狗：11';
    const src = extractSourceComparisonValues(slotOff, [SS(1, '头', [annHuman]), SS(2, '头', [annGibbon])], qiOff);
    assert.equal(src.headerRef, null);
  });
  it('“人类”规范化为“人”', () => {
    const ann = '第107页表格：不同生物与人类的细胞色素 c 氨基酸序列差异（猕猴 1、狗 11 个）。\n标注：猕猴：1；狗：11';
    const src = extractSourceComparisonValues(slotOff, [SS(1, '头', [ann])], qiOff);
    assert.equal(src.headerRef, '人');
  });
  it('题干已有显式参考对象时优先用题干的', () => {
    const annGibbon = '第108页表格：不同生物与长臂猿的细胞色素 c 氨基酸序列差异（猕猴 1、狗 11 个）。\n标注：猕猴：1；狗：11';
    const fb = comparisonFallback(slotOff, [SS(2, '头', [annGibbon])], qiOff);
    assert.match(fb, /猕猴与人的氨基酸差异是1/);
    assert.doesNotMatch(fb, /长臂猿/);
  });
});

describe('Round9 点 1：比较槽位严格来源侧推断', () => {
  const full = [SS(1, '头', [IMG_PART]), SS(3, '头', [P103_FULL_PART])];
  const gateBro = (ans, ss = full) => checkComparisonAnswer(ans, { question: Q_BRO, topicQuestion: '', qInfo: qiBro, slots: slotsBro, sentSources: ss });
  it('浏览器原题：来源有唯一数值表时补建槽位', () => {
    const slot = inferComparisonSlot(Q_BRO, '', qiBro, full);
    assert.ok(slot);
    assert.deepEqual(slot.subjects, ['猕猴', '狗']);
    assert.equal(slot.reference, '人');
    assert.equal(slot.indicator, '氨基酸差异');
  });
  it('浏览器原题：p103-only 也能推断', () => {
    const slot = inferComparisonSlot(Q_BRO, '', qiBro, [SS(3, '头', [P103_FULL_PART])]);
    assert.ok(slot);
    assert.equal(slot.reference, '人');
    assert.equal(slot.indicator, '氨基酸差异');
  });
  it('浏览器原题：门禁对正确答案放行、对错误结论拦截', () => {
    assert.equal(gateBro(GOOD_ANS).ok, true);
    const bad = gateBro(BAD_CONC_ANS);
    assert.equal(bad.ok, false);
    assert.equal(bad.reason, 'wrong-conclusion');
  });
  it('非数值比较不建槽位：来源无同一指标数值配对', () => {
    const q = '比较植物细胞和动物细胞的差异';
    assert.equal(inferComparisonSlot(q, '', analyzeQuestion(q, ''), full), null);
  });
  it('无比较触发词不推断', () => {
    const q = '猕猴和狗各是多少';
    assert.equal(inferComparisonSlot(q, '', analyzeQuestion(q, ''), full), null);
  });
  it('多指标冲突不建槽位', () => {
    const tblA = '不同生物与人的氨基酸差异如下表所示。\n\n| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 氨基酸差异/个 | 1 | 11 |';
    const tblB = '不同生物与人的分子量如下表所示。\n\n| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 分子量/道尔顿 | 1 | 11 |';
    assert.equal(inferComparisonSlot(Q_BRO, '', qiBro, [SS(1, '头', [tblA]), SS(2, '头', [tblB])]), null);
  });
  it('同一主体多值冲突不建槽位', () => {
    const tblA = '不同生物与人的氨基酸差异如下表所示。\n\n| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 氨基酸差异/个 | 1 | 11 |';
    const tblC = '不同生物与人的氨基酸差异如下表所示。\n\n| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 氨基酸差异/个 | 2 | 11 |';
    assert.equal(inferComparisonSlot(Q_BRO, '', qiBro, [SS(1, '头', [tblA]), SS(2, '头', [tblC])]), null);
  });
  it('确认不了参考对象不建槽位', () => {
    const tbl = '| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 氨基酸差异/个 | 1 | 11 |';
    assert.equal(inferComparisonSlot(Q_BRO, '', qiBro, [SS(1, '头', [tbl])]), null);
  });
});

describe('Round9 点 2：门禁失效模式——解析失败澄清，材料缺失／冲突仍拒答', () => {
  const broken = [SS(3, '头', ['不同生物与人的细胞色素c氨基酸序列的差异如下表所示。\n\n| 生物名称 | 猕猴 | 狗 |\n|---|---:|---:|\n| 氨基酸差异/个 | 1、2 | 11 |'])];
  it('相关表格存在但配不上 → 澄清，不谎称材料不足', () => {
    assert.deepEqual(assessComparisonEvidence(slotOff, broken, qiOff), { state: 'parse-failed', hasTable: true });
    assert.equal(comparisonFallback(slotOff, broken, qiOff), COMPARISON_CLARIFY_TABLE_ANSWER);
    const r = checkComparisonAnswer('猕猴更接近人类。', { question: Q_OFF, topicQuestion: '', qInfo: qiOff, slots: slotsOff, sentSources: broken });
    assert.equal(r.ok, false);
    assert.equal(r.reason, 'missing-values');
    assert.equal(r.answer, COMPARISON_CLARIFY_TABLE_ANSWER);
  });
  it('材料真缺 → 保留无法确认拒答', () => {
    const none = [SS(9, '头', ['无关内容，没有表格。'])];
    assert.deepEqual(assessComparisonEvidence(slotOff, none, qiOff), { state: 'missing', hasTable: false });
    assert.equal(comparisonFallback(slotOff, none, qiOff), COMPARISON_UNKNOWN_ANSWER);
  });
  it('同一主体多值冲突 → 无法确认，不澄清也不取第一条', () => {
    const conflict = [SS(1, '头', ['（猕猴 1、狗 11 个）']), SS(2, '头', ['（猕猴 2、狗 11 个）'])];
    assert.deepEqual(assessComparisonEvidence(slotOff, conflict, qiOff), { state: 'conflict', hasTable: false });
    assert.equal(comparisonFallback(slotOff, conflict, qiOff), COMPARISON_UNKNOWN_ANSWER);
  });
  it('只有一个主体在表里 → 材料缺失，不澄清', () => {
    const one = [SS(3, '头', ['不同生物与人的细胞色素c氨基酸序列的差异如下表所示。\n\n| 生物名称 | 猕猴 |\n|---|---:|\n| 氨基酸差异/个 | 1 |'])];
    assert.deepEqual(assessComparisonEvidence(slotOff, one, qiOff), { state: 'missing', hasTable: false });
    assert.equal(comparisonFallback(slotOff, one, qiOff), COMPARISON_UNKNOWN_ANSWER);
  });
});

// ---------- 第九轮大改（GPT 裁决五点）：点 5 找词题 length 截断 ----------
const { ask, askStream, _test: provTest } = require('../src/ai/providers.js');
const {
  isWordFindQuestion, validateFinalAnswer, sanitizeHistory,
  WORD_FIND_REFUSAL, WORD_FIND_REFUSAL_NO_IMAGE,
} = provTest;

describe('Round9 点 5：找词题意图识别', () => {
  it('真实 Q13 通用问法命中', () => {
    assert.equal(isWordFindQuestion('请从英语练习册的单词矩阵中找出单词，列出你找到的单词'), true);
    assert.equal(isWordFindQuestion('请从单词矩阵中列出你找到的单词'), true);
    assert.equal(isWordFindQuestion('练习册上找单词'), true);
  });
  it('单纯列词不得命中', () => {
    assert.equal(isWordFindQuestion('列出五个单词'), false);
    assert.equal(isWordFindQuestion('列举动词'), false);
    assert.equal(isWordFindQuestion('demand 的音标是什么'), false);
  });
});

describe('Round9 点 5：异常原因机器可读', () => {
  it('length 截断带 reason=length；指令复写带 reason=instruction-leak', async () => {
    await assert.rejects(
      validateFinalAnswer('半截答案……', 'length', { sentSources: [] }),
      (e) => e.code === 'abnormal_answer' && e.reason === 'length',
    );
    await assert.rejects(
      validateFinalAnswer('本题答案是牛顿第一定律。简答题以150字以内为目标。', 'stop', { sentSources: [] }),
      (e) => e.code === 'abnormal_answer' && e.reason === 'instruction-leak',
    );
  });
  it('历史卫生：两条找词拒答不进发给模型的历史', () => {
    const h = sanitizeHistory([
      { role: 'user', content: '练习册上找单词' },
      { role: 'assistant', content: WORD_FIND_REFUSAL },
      { role: 'user', content: '牛顿第一定律是什么' },
      { role: 'assistant', content: WORD_FIND_REFUSAL_NO_IMAGE },
      { role: 'assistant', content: '牛顿第一定律是惯性定律。' },
    ]);
    assert.deepEqual(h.map((m) => m.content), ['练习册上找单词', '牛顿第一定律是什么', '牛顿第一定律是惯性定律。']);
  });
});

describe('Round9 点 5：找词题 length 截断直接拒答（不走 Workers）', () => {
  const Q13 = '请从英语练习册的单词矩阵中找出单词，列出你找到的单词';
  // 恰好一个字母矩阵（找词硬门对无词声称的答案放行，见 checkWordFindAnswer）。
  const MATRIX_SS = [{ sourceNo: 1, headerText: '头', bodyParts: ['A B C D E\nF G H I J'] }];
  const origFetch = global.fetch;
  const dsJson = (content, finish) => ({ ok: true, status: 200, headers: { get: () => null }, json: async () => ({ choices: [{ message: { content }, finish_reason: finish }] }) });
  const wkJson = (content, finish) => ({ ok: true, status: 200, headers: { get: () => null }, json: async () => ({ response: { choices: [{ message: { content }, finish_reason: finish }] } }) });
  const sseRes = (chunks) => {
    const enc = new TextEncoder();
    const queue = chunks.map((c) => enc.encode(c));
    return {
      ok: true, status: 200, headers: { get: () => null },
      body: { getReader() { let i = 0; return { async read() { if (i >= queue.length) return { done: true, value: undefined }; return { done: false, value: queue[i++] }; }, releaseLock() {} }; } },
    };
  };
  const routeFetch = (calls, ds, wk) => {
    global.fetch = async (url) => {
      const u = String(url);
      calls.push(u);
      if (u.includes('deepseek')) return ds;
      if (u.includes('kevinlin.us.ci')) return wk;
      throw new Error('unexpected fetch: ' + u);
    };
  };
  const workersCalls = (calls) => calls.filter((u) => u.includes('kevinlin.us.ci')).length;

  it('ask：找词题主线 length → 直接拒答，不请求 Workers', async () => {
    const calls = [];
    routeFetch(calls, dsJson('单词一、单词二、单词三、', 'length'), wkJson('备用答案。', 'stop'));
    try {
      const r = await ask({ model: 'deepseek', question: Q13, rawQuestion: Q13, aiKey: 'k', sentSources: MATRIX_SS });
      assert.equal(r.answer, WORD_FIND_REFUSAL_NO_IMAGE);
      assert.equal(r.fallback, false);
      assert.equal(workersCalls(calls), 0);
    } finally { global.fetch = origFetch; }
  });
  it('ask：找词题主线 length＋有图 → 有图拒答', async () => {
    const calls = [];
    routeFetch(calls, dsJson('单词一、单词二、', 'length'), wkJson('备用答案。', 'stop'));
    try {
      const r = await ask({ model: 'deepseek', question: Q13, rawQuestion: Q13, imageUrl: 'https://example.com/matrix.jpg', aiKey: 'k', sentSources: MATRIX_SS });
      assert.equal(r.answer, WORD_FIND_REFUSAL);
      assert.equal(r.fallback, false);
      assert.equal(workersCalls(calls), 0);
    } finally { global.fetch = origFetch; }
  });
  it('ask：主线失败不再走备用线，直接生成异常（不请求 Workers）', async () => {
    // 2026-12-11 备用链路拆掉后对账：原断言「备用线 length 同样拒答」作废——
    // 主线非 length 失败不再有备用线接，直接统一成生成异常。
    const calls = [];
    global.fetch = async (url) => {
      const u = String(url);
      calls.push(u);
      if (u.includes('deepseek')) throw new Error('deepseek down');
      if (u.includes('kevinlin.us.ci')) return wkJson('备用半截……', 'length');
      throw new Error('unexpected fetch: ' + u);
    };
    try {
      await assert.rejects(
        ask({ model: 'deepseek', question: Q13, rawQuestion: Q13, aiKey: 'k', sentSources: MATRIX_SS }),
        (e) => e.code === 'abnormal_answer',
      );
      assert.equal(workersCalls(calls), 0);
    } finally { global.fetch = origFetch; }
  });
  it('ask：直接走 Workers 线 length → 同样拒答', async () => {
    global.fetch = async (url) => {
      if (String(url).includes('kevinlin.us.ci')) return wkJson('半截……', 'length');
      throw new Error('unexpected fetch: ' + String(url));
    };
    try {
      const r = await ask({ model: 'workers', question: Q13, rawQuestion: Q13, sentSources: MATRIX_SS });
      assert.equal(r.answer, WORD_FIND_REFUSAL_NO_IMAGE);
      assert.equal(r.fallback, false);
    } finally { global.fetch = origFetch; }
  });
  it('ask：非找词题 length 不再走 Workers，直接生成异常', async () => {
    // 2026-12-11 备用链路拆掉后对账：原断言「仍走 Workers 备用」作废。
    const calls = [];
    routeFetch(calls, dsJson('半截……', 'length'), wkJson('备用完整答案。', 'stop'));
    try {
      await assert.rejects(
        ask({ model: 'deepseek', question: '牛顿第一定律是什么', rawQuestion: '牛顿第一定律是什么', aiKey: 'k', sentSources: [] }),
        (e) => e.code === 'abnormal_answer',
      );
      assert.equal(workersCalls(calls), 0);
    } finally { global.fetch = origFetch; }
  });
  it('ask：找词题指令泄漏（非 length）不分流、不走 Workers，直接生成异常', async () => {
    // 2026-12-11 备用链路拆掉后对账：原断言「不分流，仍走 Workers」作废。
    const calls = [];
    routeFetch(calls, dsJson('本题答案是牛顿第一定律。简答题以150字以内为目标。', 'stop'), wkJson('备用完整答案。', 'stop'));
    try {
      await assert.rejects(
        ask({ model: 'deepseek', question: Q13, rawQuestion: Q13, aiKey: 'k', sentSources: MATRIX_SS }),
        (e) => e.code === 'abnormal_answer',
      );
      assert.equal(workersCalls(calls), 0);
    } finally { global.fetch = origFetch; }
  });
  it('askStream：找词题主线 length → 直接拒答，不推词、不发 reset、不请求 Workers', async () => {
    const calls = [];
    const sseLength = sseRes([
      'data: {"choices":[{"delta":{"content":"单词一"}}]}\n\n',
      'data: {"choices":[{"delta":{},"finish_reason":"length"}]}\n\n',
      'data: [DONE]\n\n',
    ]);
    global.fetch = async (url) => {
      const u = String(url);
      calls.push(u);
      if (u.includes('deepseek')) return sseLength;
      if (u.includes('kevinlin.us.ci')) return wkJson('备用答案。', 'stop');
      throw new Error('unexpected fetch: ' + u);
    };
    try {
      const tokens = [];
      let resets = 0;
      const r = await askStream({ model: 'deepseek', question: Q13, rawQuestion: Q13, aiKey: 'k', sentSources: MATRIX_SS, onToken: (t) => tokens.push(t), onReset: () => resets++ });
      assert.equal(r.answer, WORD_FIND_REFUSAL_NO_IMAGE);
      assert.equal(r.fallback, false);
      assert.deepEqual(tokens, []);
      assert.equal(resets, 0);
      assert.equal(workersCalls(calls), 0);
    } finally { global.fetch = origFetch; }
  });
  it('askStream：非找词题 length 不再走 Workers，直接生成异常（不发 reset）', async () => {
    // 2026-12-11 备用链路拆掉后对账：原断言「仍走 Workers 备用（先 reset）」作废。
    const calls = [];
    const sseLength = sseRes([
      'data: {"choices":[{"delta":{"content":"半截"}}]}\n\n',
      'data: {"choices":[{"delta":{},"finish_reason":"length"}]}\n\n',
      'data: [DONE]\n\n',
    ]);
    global.fetch = async (url) => {
      const u = String(url);
      calls.push(u);
      if (u.includes('deepseek')) return sseLength;
      if (u.includes('kevinlin.us.ci')) return wkJson('备用完整答案。', 'stop');
      throw new Error('unexpected fetch: ' + u);
    };
    try {
      const tokens = [];
      let resets = 0;
      await assert.rejects(
        askStream({ model: 'deepseek', question: '牛顿第一定律是什么', rawQuestion: '牛顿第一定律是什么', aiKey: 'k', sentSources: [], onToken: (t) => tokens.push(t), onReset: () => resets++ }),
        (e) => e.code === 'abnormal_answer',
      );
      assert.equal(resets, 0);
      assert.equal(workersCalls(calls), 0);
    } finally { global.fetch = origFetch; }
  });
});
