// 问答第六轮后端实施（2026-12-10，GPT 裁决 A＋B）：
// - A7 validateFinalAnswer 入参统一为 sentSources（本文件 §1）；
// - A2 有限事实解析＋保留结构规范化（§2）；
// - A4 登记前 veto、A3 格式 5 关键主张覆盖（§3）；
// - A4 独立事实认领（§4）；
// - A1 路线 ① B 臂指令句（§5，默认 A 臂）；
// - B4 探针 C FAQ 采用门禁、B2 Q10 目录豁免、B3 Q13 同页图文绑定（§6）。
// 只改 backend/src/**；全部桩掉外部接口与数据库，不出网。
// 注意：本文件含【教材来源N】字面量（第六轮教训：muse.write 会吞该字面量，
// 本文件经 Python 逐条核对过字面量完整；以后改动含该字面量的行须同样核对）。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');

const realProviders = require('../src/ai/providers.js');
const { validateFinalAnswer, assertSentSourcesShape} = realProviders._test;

// ---------- §1 A7：validateFinalAnswer 契约澄清 ----------
describe('Round6 A7：validateFinalAnswer 入参统一为 sentSources', () => {
const good = [
{ sourceNo: 1, headerText: '【教材来源1】《人教版高中化学必修第一册》附录，第133页', bodyParts: ['106 Sg 至 118 Og 格未列出价层电子排布。'], extraHeaderTexts: []},
{ sourceNo: 2, headerText: '【教材来源2】《人教版高中化学必修第二册》附录，第133页', bodyParts: ['每格含原子序数、符号、名称、价层电子排布和相对原子质量。']},
];
it('合法对象数组通过形状检查并原样返回', () => {
assert.equal(assertSentSourcesShape(good), good);
assert.deepEqual(assertSentSourcesShape([]), []);
assert.deepEqual(assertSentSourcesShape(undefined), []);
assert.deepEqual(assertSentSourcesShape(null), []);
});
it('字符串数组明确报契约错误，不静默过滤', () => {
assert.throws(
() => assertSentSourcesShape(good.map((s) => s.headerText)),
(e) => e.code === 'validate_contract',
);
});
it('缺失 bodyParts / headerText 明确报契约错误', () => {
assert.throws(() => assertSentSourcesShape([{ sourceNo: 1, headerText: '头'}]),
(e) => e.code === 'validate_contract');
assert.throws(() => assertSentSourcesShape([{ sourceNo: 1, bodyParts: ['正文']}]),
(e) => e.code === 'validate_contract');
assert.throws(() => assertSentSourcesShape([{ sourceNo: 1, headerText: '头', bodyParts: '不是数组'}]),
(e) => e.code === 'validate_contract');
assert.throws(() => assertSentSourcesShape('不是数组'),
(e) => e.code === 'validate_contract');
assert.throws(() => assertSentSourcesShape([null]),
(e) => e.code === 'validate_contract');
});
it('旧 headerTexts 选项明确报契约错误，不静默忽略', async () => {
await assert.rejects(
validateFinalAnswer('钪的相对原子质量是44.955912。', 'stop', { diagrams: false, headerTexts: good}),
(e) => e.code === 'validate_contract',
);
await assert.rejects(
validateFinalAnswer('钪的相对原子质量是44.955912。', 'stop', { diagrams: false, sentSources: good, headerTexts: good}),
(e) => e.code === 'validate_contract',
);
});
it('字符串数组作 sentSources 明确报契约错误（第六轮诊断 Q12-1 的传参陷阱）', async () => {
await assert.rejects(
validateFinalAnswer('正文。', 'stop', { diagrams: false, sentSources: good.map((s) => s.headerText)}),
(e) => e.code === 'validate_contract',
);
});
it('合法空来源数组仍可接受；合法整行剥头仍可成功', async () => {
const out = await validateFinalAnswer('钪的相对原子质量是44.955912。', 'stop', { diagrams: false, sentSources: []});
assert.ok(out.includes('44.955912'));
const stripped = await validateFinalAnswer(
'【教材来源1】《人教版高中化学必修第一册》附录，第133页\n这是模型自己组织的回答正文。',
'stop', { diagrams: false, sentSources: good});
assert.ok(!stripped.includes('【教材来源1】《人教版高中化学必修第一册》'));
assert.ok(stripped.includes('这是模型自己组织的回答正文'));
});
it('头＋正文倾倒仍失败；无头的合法正文摘抄不被误杀', async () => {
await assert.rejects(
validateFinalAnswer('【教材来源1】《人教版高中化学必修第一册》附录，第133页\n106 Sg 至 118 Og 格未列出价层电子排布。', 'stop', { diagrams: false, sentSources: good}),
(e) => e.code === 'abnormal_answer',
);
const excerpt = '106 Sg 至 118 Og 格未列出价层电子排布。';
assert.equal(await validateFinalAnswer(excerpt, 'stop', { diagrams: false, sentSources: good}), excerpt);
});
});

// ---------- §2 A2：有限事实解析＋保留结构规范化 ----------
const aiTest = require('../src/routes/ai.js')._test;
const { normalizeFactText, analyzeQuestion, parseQuestionSlots, parseAnswerFacts, bindFactToSource, splitAnswerUnits, attachMarkers, verifyCitations, tryIndependentFactClaim } = aiTest;
const CIT = (n) => '【教材来源' + n + '】';
const REF = (sourceNo, book, page_start = 1, page_end = 1) => ({ sourceNo, book, page_start, page_end });
const SS = (sourceNo, headerText, bodyParts) => ({ sourceNo, headerText, bodyParts });

describe('Round6 A2：保留结构规范化', () => {
  it('全角 ASCII 明确映射，不用全局 NFKC', () => {
    assert.equal(normalizeFactText('ｃ²＝ａ²＋ｂ²－２ａｂｃｏｓＣ'), 'c²=a²+b²-2abcosC');
    assert.equal(normalizeFactText('全角空格　也去'), '全角空格也去');
  });
  it('LaTeX 定界符成对才移除；\\left/\\right 去命令留括号', () => {
    assert.equal(normalizeFactText('\\[ c^2 = a^2 + b^2 - 2ab \\cos C \\]'), 'c²=a²+b²-2abcosC');
    assert.equal(normalizeFactText('\\(a\\)+\\(b\\)'), 'a+b');
    assert.equal(normalizeFactText('\\left(\\frac{a}{b}\\right)'), '(a/b)');
    assert.equal(normalizeFactText('未配对\\(a'), '未配对\\(a');
  });
  it('\\frac 保留分子分母范围，不撞串', () => {
    assert.equal(normalizeFactText('a_n=\\frac{v^2}{r}'), 'aₙ=v²/r');
    assert.equal(normalizeFactText('\\frac{a+b}{c}'), '(a+b)/c');
    assert.equal(normalizeFactText('a+\\frac{b}{c}'), 'a+b/c');
    assert.notEqual(normalizeFactText('\\frac{a+b}{c}'), normalizeFactText('a+\\frac{b}{c}'));
    assert.equal(normalizeFactText('\\frac{a}{b+c}'), 'a/(b+c)');
  });
  it('\\sqrt 保留根号范围', () => {
    assert.equal(normalizeFactText('\\sqrt{x+1}'), '√(x+1)');
    assert.notEqual(normalizeFactText('\\sqrt{x+1}'), normalizeFactText('\\sqrt{x}+1'));
  });
  it('上下标角色保留：x²、x₂、x2 是三个不同事实', () => {
    assert.equal(normalizeFactText('x^2'), 'x²');
    assert.equal(normalizeFactText('x_2'), 'x₂');
    assert.equal(normalizeFactText('x2'), 'x2');
    assert.notEqual(normalizeFactText('x^2'), normalizeFactText('x_2'));
    assert.notEqual(normalizeFactText('x_2'), normalizeFactText('x2'));
    assert.equal(normalizeFactText('C_6H_{12}O_6+6O_2\\rightarrow6CO_2+6H_2O'), 'C₆H₁₂O₆+6O₂→6CO₂+6H₂O');
  });
  it('向量箭头保留：\\overrightarrow{X} 不得等于 X', () => {
    assert.equal(normalizeFactText('\\overrightarrow{OA}'), 'OA⃗');
    assert.equal(normalizeFactText('\\vec{v}'), 'v⃗');
    assert.notEqual(normalizeFactText('\\overrightarrow{OA}'), normalizeFactText('OA'));
    assert.notEqual(normalizeFactText('\\vec{v}'), normalizeFactText('v'));
  });
  it('\\mathrm 只作样式处理；\\cos 保留函数身份', () => {
    assert.equal(normalizeFactText('\\mathrm{H_2O}'), 'H₂O');
    assert.equal(normalizeFactText('2ab\\cos C'), '2abcosC');
  });
});

describe('Round6 A2：问题分析与槽位模板', () => {
  it('Q6：主体实体与参考实体分开，属性抽出', () => {
    const qi = analyzeQuestion('细胞色素c表里，猕猴和狗与人的氨基酸差异各是多少');
    assert.ok(qi.entities.includes('猕猴'));
    assert.ok(qi.entities.includes('狗'));
    assert.ok(qi.references.includes('人'));
    assert.ok(qi.attributes.includes('氨基酸差异'));
    const slots = parseQuestionSlots('细胞色素c表里，猕猴和狗与人的氨基酸差异各是多少');
    // 第八轮 GPT 裁决 A：问比较时除 numeric 槽位外另有 comparison 槽位。
    assert.equal(slots.length, 2);
    assert.equal(slots[0].kind, 'numeric');
    assert.equal(slots[1].kind, 'comparison');
    assert.deepEqual(slots[1].subjects, ['猕猴', '狗']);
    assert.equal(slots[1].reference, '人');
    assert.equal(slots[1].indicator, '氨基酸差异');
  });
  it('Q7：字段＋开放范围槽位', () => {
    const slots = parseQuestionSlots('元素周期表里 106 号以后的格子有没有写价层电子排布');
    assert.equal(slots.length, 1);
    assert.equal(slots[0].kind, 'field');
    assert.equal(slots[0].field, '价层电子排布');
    assert.deepEqual(slots[0].range, { start: 106, end: null });
  });
  it('Q15：年份槽位带书名对象', () => {
    const slots = parseQuestionSlots('牛顿是哪一年出版《自然哲学的数学原理》的');
    assert.equal(slots.length, 1);
    assert.equal(slots[0].kind, 'year');
    assert.ok(slots[0].object.some((o) => o.includes('自然哲学的数学原理')));
  });
  it('Q10：课次槽位', () => {
    const slots = parseQuestionSlots('沁园春·长沙是哪一课');
    assert.equal(slots.length, 1);
    assert.equal(slots[0].kind, 'lesson');
    assert.equal(slots[0].lesson, '沁园春长沙');
  });
  it('无模板的问题保留既有行为（槽位为空）；音标与定义有显式模板', () => {
    assert.deepEqual(parseQuestionSlots('这道题怎么做'), []);
    assert.deepEqual(parseQuestionSlots('demand 的音标是什么').map((s) => s.kind), ['phonetic']);
    assert.deepEqual(parseQuestionSlots('集合的表示方法有哪些').map((s) => s.kind), ['definition']);
  });
});

describe('Round6 A2：同一局部事实记录绑定', () => {
  const q6 = '细胞色素c表里，猕猴和狗与人的氨基酸差异各是多少';
  const q6Info = analyzeQuestion(q6);
  const q6Slots = parseQuestionSlots(q6);
  const q6Parts = ['（猕猴 1、狗 11 个）'];
  it('Q6：同记录内最近实体配对，1 不得命中 11', () => {
    const facts = parseAnswerFacts('根据提供的教材内容，猕猴与人的氨基酸差异为1个，而狗与人的氨基酸差异为11个。', q6Info, q6Slots);
    // 第八轮 GPT 裁决 A：numeric 事实之外另有 2 条 comparison 配对事实。
    assert.equal(facts.length, 4);
    assert.ok(facts.every((f) => bindFactToSource(f, q6Parts, q6Info)));
    const wrong = parseAnswerFacts('猕猴与人的氨基酸差异为11个。', q6Info, q6Slots);
    assert.equal(wrong.length, 2);
    assert.ok(wrong.every((f) => bindFactToSource(f, q6Parts, q6Info) === false));
  });
  it('Q3：元素表行按槽位解析，原子序数不得当相对原子质量', () => {
    const qMass = '钪的相对原子质量是多少';
    const qiMass = analyzeQuestion(qMass);
    const slotsMass = parseQuestionSlots(qMass);
    const parts = ['21 Sc 钪 44.955912(6)'];
    const ok = parseAnswerFacts('钪的相对原子质量是44.955912。', qiMass, slotsMass);
    assert.equal(ok.length, 1);
    assert.equal(bindFactToSource(ok[0], parts, qiMass), true);
    const wrong = parseAnswerFacts('钪的相对原子质量是21。', qiMass, slotsMass);
    assert.equal(bindFactToSource(wrong[0], parts, qiMass), false);
    const qNum = '钪的原子序数是多少';
    const qiNum = analyzeQuestion(qNum);
    const slotsNum = parseQuestionSlots(qNum);
    const okNum = parseAnswerFacts('钪的原子序数是21。', qiNum, slotsNum);
    assert.equal(bindFactToSource(okNum[0], parts, qiNum), true);
  });
  it('Q15：年份事实须同记录含书名对象', () => {
    const q = '牛顿是哪一年出版《自然哲学的数学原理》的';
    const qi = analyzeQuestion(q);
    const slots = parseQuestionSlots(q);
    const parts = ['牛顿于1687年出版了《自然哲学的数学原理》。'];
    const ok = parseAnswerFacts('牛顿于1687年出版了《自然哲学的数学原理》。', qi, slots);
    assert.equal(ok.length, 1);
    assert.equal(bindFactToSource(ok[0], parts, qi), true);
    const wrong = parseAnswerFacts('牛顿于1686年出版了《自然哲学的数学原理》。', qi, slots);
    assert.equal(bindFactToSource(wrong[0], parts, qi), false);
  });
  it('Q8：LaTeX 公式与教材记录同串才绑定；错误语境不背书', () => {
    const q = '葡萄糖缓慢氧化的化学方程式是什么';
    const qi = analyzeQuestion(q);
    const slots = parseQuestionSlots(q);
    const parts = ['葡萄糖缓慢氧化：C₆H₁₂O₆+6O₂→6CO₂+6H₂O。'];
    const ok = parseAnswerFacts('葡萄糖缓慢氧化的化学方程式是：\\[ C_6H_{12}O_6 + 6O_2 \\rightarrow 6CO_2 + 6H_2O \\]', qi, slots);
    assert.equal(ok.length, 1);
    assert.equal(bindFactToSource(ok[0], parts, qi), true);
    const wrong = parseAnswerFacts('葡萄糖缓慢氧化的化学方程式是：C₆H₁₂O₆+6O₂→5CO₂+6H₂O。', qi, slots);
    assert.equal(bindFactToSource(wrong[0], parts, qi), false);
    const errParts = ['下列方程式错误的是：C₆H₁₂O₆+6O₂→6CO₂+6H₂O。'];
    assert.equal(bindFactToSource(ok[0], errParts, qi), false);
  });
  it('Q7：字段否定须在字段附近，范围须覆盖所问范围', () => {
    const q = '元素周期表里 106 号以后的格子有没有写价层电子排布';
    const qi = analyzeQuestion(q);
    const slots = parseQuestionSlots(q);
    const parts = ['元素周期表：按原子序数排列的 118 种元素，每格含原子序数、符号、名称和相对原子质量，1～105 号元素格含价层电子排布（106 Sg 至 118 Og 格未列出价层电子排布）；附镧系、锕系及示例格说明。'];
    const ok = parseAnswerFacts('106 号以后的格子没有写价层电子排布。', qi, slots);
    assert.equal(ok.length, 1);
    assert.equal(bindFactToSource(ok[0], parts, qi), true);
    const pos = parseAnswerFacts('106 号以后的格子写了价层电子排布。', qi, slots);
    assert.equal(bindFactToSource(pos[0], parts, qi), false);
    const wrongRange = parseAnswerFacts('1～105 号元素格没有写价层电子排布。', qi, slots);
    assert.equal(bindFactToSource(wrongRange[0], parts, qi), false);
  });
  it('动词表三元组：同一原始行逐列匹配，音标只能在规定字段位置跳过', () => {
    const q = 'read 的过去式和过去分词分别是什么';
    const qi = analyzeQuestion(q);
    const slots = parseQuestionSlots(q);
    const parts = ['read /riːd/ read /red/ read /red/'];
    const ok = parseAnswerFacts('read 的过去式是 read，过去分词是 read。', qi, slots);
    assert.equal(ok.length, 1);
    assert.equal(bindFactToSource(ok[0], parts, qi), true);
    const wrong = parseAnswerFacts('read 的过去式是 read，过去分词是 readed。', qi, slots);
    assert.equal(bindFactToSource(wrong[0], parts, qi), false);
    const extra = ['read /riːd/ read /red/ read /red/ something'];
    assert.equal(bindFactToSource(ok[0], extra, qi), false);
  });
  it('动词表三元组：整表挤在一行时按分号切段再逐段匹配（第六轮重测 q5）', () => {
    const q = 'read 的过去式和过去分词分别是什么';
    const qi = analyzeQuestion(q);
    const slots = parseQuestionSlots(q);
    const crowded = ['标注：Verb Past tense Past participle；read /riːd/ read /red/ read /red/；ride rode ridden；ring rang rung'];
    const ok = parseAnswerFacts('read 的过去式是 read，过去分词是 read。', qi, slots);
    assert.equal(bindFactToSource(ok[0], crowded, qi), true);
    const ride = parseAnswerFacts('ride 的过去式是 rode，过去分词是 ridden。', analyzeQuestion('ride 的过去式和过去分词分别是什么'), parseQuestionSlots('ride 的过去式和过去分词分别是什么'));
    assert.equal(bindFactToSource(ride[0], crowded, qi), true);
    const noRead = ['标注：Verb Past tense Past participle；ride rode ridden；ring rang rung'];
    assert.equal(bindFactToSource(ok[0], noRead, qi), false);
    const bread = ['bread /bred/ bread /bred/ bread /bred/'];
    assert.equal(bindFactToSource(ok[0], bread, qi), false, 'bread 里的 read 不是动词');
  });
  it('希腊字母与算符命令保留数学身份：\\omega → ω（第六轮重测 q14）', () => {
    assert.equal(normalizeFactText('a_n = \\omega^2 r'), 'aₙ=ω²r');
    assert.equal(normalizeFactText('\\alpha + \\beta \\times \\gamma'), 'α+β×γ');
    assert.equal(normalizeFactText('\\rightarrow6CO_2'), '→6CO₂', '箭头处理不受新映射影响');
    const q = '向心加速度公式是什么';
    const qi = analyzeQuestion(q);
    const slots = parseQuestionSlots(q);
    const parts = ['向心加速度aₙ=v²/r或aₙ=ω²r'];
    const facts = parseAnswerFacts('向心加速度公式是：\\[ a_n = \\omega^2 r \\]', qi, slots);
    assert.equal(facts.length, 1);
    assert.equal(bindFactToSource(facts[0], parts, qi), true);
  });
  it('元素行：名与值之间可隔空白／换行，质量槽可认（第六轮重测 q3）', () => {
    const q = '钪的相对原子质量是多少';
    const qi = analyzeQuestion(q);
    const slots = parseQuestionSlots(q);
    const fact = parseAnswerFacts('钪的相对原子质量是44.955912。', qi, slots);
    assert.equal(fact.length, 1);
    const parts = ['［262］\nSc钪\n44.955912(6)\nC碳［12.0096;12.0116］'];
    assert.equal(bindFactToSource(fact[0], parts, qi), true);
    const splitParts = ['Sb锑\n121.760(1)\nBr溴\n79.904(1)\nLr铹\n［262］\nSc钪', '44.955912(6)\nC碳［12.0096;12.0116］'];
    assert.equal(bindFactToSource(fact[0], splitParts, qi), false, '名与值分属两块时不跨块绑定');
  });
});

describe('Round6 A2：答案单元划分与标记附着', () => {
  it('句末标记附着于本单元；独立行越过空白行向前归属', () => {
    let units = splitAnswerUnits('答案是44.955912。' + CIT(1));
    let marks = attachMarkers('答案是44.955912。' + CIT(1), units);
    assert.equal(marks[0].unitIdx, 0);
    units = splitAnswerUnits('答案是44.955912。\n' + CIT(1));
    marks = attachMarkers('答案是44.955912。\n' + CIT(1), units);
    assert.equal(marks[0].unitIdx, 0);
    units = splitAnswerUnits('答案是44.955912。\n\n' + CIT(1));
    marks = attachMarkers('答案是44.955912。\n\n' + CIT(1), units);
    assert.equal(marks[0].unitIdx, 0);
  });
  it('多句后只放一个标记，默认只附着最后一个明确单元', () => {
    const text = '第一句。第二句。' + CIT(1);
    const units = splitAnswerUnits(text);
    const marks = attachMarkers(text, units);
    assert.equal(marks[0].unitIdx, 1);
  });
  it('前置标记与单元中部标记归属不明，不认领', () => {
    let text = CIT(1) + '答案是44.955912。';
    let units = splitAnswerUnits(text);
    let marks = attachMarkers(text, units);
    // 第八轮 GPT 裁决 D1 改判：答案开头标记组后接本单元正文 → 归本单元。
    assert.equal(marks[0].unitIdx, 0);
    text = '答案是44.955912' + CIT(1) + '，还有后半句。';
    units = splitAnswerUnits(text);
    marks = attachMarkers(text, units);
    assert.equal(marks[0].unitIdx, null);
  });
  it('句末标点后的标记附着于紧邻的前一单元', () => {
    const text = '猕猴与人的氨基酸差异为1个。' + CIT(1) + '狗与人的氨基酸差异为11个。';
    const units = splitAnswerUnits(text);
    const marks = attachMarkers(text, units);
    assert.equal(marks[0].unitIdx, 0);
  });
  it('分隔线阻断独立行标记向前归属', () => {
    const text = '答案是44.955912。\n---\n' + CIT(1);
    const units = splitAnswerUnits(text);
    const marks = attachMarkers(text, units);
    assert.equal(marks[0].unitIdx, null);
  });
});

// ---------- §3 A4/A3：登记前 veto、格式 5 关键主张覆盖 ----------
describe('Round6 A3：登记前 veto', () => {
  const q6 = '细胞色素c表里，猕猴和狗与人的氨基酸差异各是多少';
  const q6Refs = [REF(1, '人教版高中生物必修第一册', 129, 129)];
  const q6SS = [SS(1, '头', ['（猕猴 1、狗 11 个）'])];
  const q6Opts = { question: q6, sentSources: q6SS };
  it('Q6 错配数值＋显式标记：禁认领', () => {
    const r = verifyCitations('猕猴与人的氨基酸差异为11个。' + CIT(1), q6Refs, q6Opts);
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('Q6 正确数值＋显式标记：保留认领', () => {
    const r = verifyCitations('猕猴与人的氨基酸差异为1个，狗与人的氨基酸差异为11个。' + CIT(1), q6Refs, q6Opts);
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
  it('Q7-1 显式标记 [2] 保留（回归锚点）', () => {
    const q7 = '元素周期表里 106 号以后的格子有没有写价层电子排布';
    const refs = [REF(1, '人教版高中化学必修第二册', 133, 133), REF(2, '人教版高中化学必修第一册', 133, 133)];
    const ss = [
      SS(1, '头', ['106 Sg 至 118 Og 格的价层电子排布见附表。']),
      SS(2, '头', ['元素周期表：按原子序数排列的 118 种元素，1～105 号元素格含价层电子排布（106 Sg 至 118 Og 格未列出价层电子排布）。']),
    ];
    const r = verifyCitations('106 号以后的格子没有写价层电子排布。' + CIT(2), refs, { question: q7, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [2]);
  });
  it('Q15 错年份＋显式标记：禁认领；格式 2 书名页码同样核验', () => {
    const q = '牛顿是哪一年出版《自然哲学的数学原理》的';
    const refs = [REF(1, '人教版高中物理必修第二册', 45, 45)];
    const ss = [SS(1, '头', ['牛顿于1687年出版了《自然哲学的数学原理》。'])];
    const opts = { question: q, sentSources: ss };
    const r1 = verifyCitations('牛顿于1686年出版了《自然哲学的数学原理》。' + CIT(1), refs, opts);
    assert.equal(r1.status, 'unverified');
    const r2 = verifyCitations('牛顿于1686年出版了《自然哲学的数学原理》。（参考《人教版高中物理必修第二册》第45页）', refs, opts);
    assert.equal(r2.status, 'unverified');
    const r3 = verifyCitations('牛顿于1687年出版了《自然哲学的数学原理》。' + CIT(1), refs, opts);
    assert.equal(r3.status, 'verified');
    assert.deepEqual(r3.verified.map((v) => v.sourceNo), [1]);
  });
  it('同号一处不通过则整号不认领', () => {
    const r = verifyCitations('猕猴与人的氨基酸差异为1个。' + CIT(1) + '狗与人的氨基酸差异为5个。' + CIT(1), q6Refs, q6Opts);
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('独立行标记向前归属后同样受 veto', () => {
    const r = verifyCitations('猕猴与人的氨基酸差异为11个。\n' + CIT(1), q6Refs, q6Opts);
    assert.equal(r.status, 'unverified');
  });
});

describe('Round6 A3：格式 5 关键主张覆盖', () => {
  it('fb-Q7：[5] 的重合只支持表格介绍，不支持结论；不得转认 [2]', () => {
    const q7 = '元素周期表里 106 号以后的格子有没有写价层电子排布';
    const refs = [
      REF(1, '人教版高中化学必修第二册', 133, 133),
      REF(2, '人教版高中化学必修第一册', 133, 133),
      REF(3, '人教版高中化学必修第一册', 105, 105),
      REF(4, '人教版高中化学必修第一册', 106, 106),
      REF(5, '人教版高中化学必修第一册', 107, 107),
    ];
    const ss = [
      SS(1, '头', ['106 Sg 至 118 Og 格的价层电子排布见附表。']),
      SS(2, '头', ['元素周期表：按原子序数排列的 118 种元素，每格含原子序数、符号、名称和相对原子质量，1～105 号元素格含价层电子排布（106 Sg 至 118 Og 格未列出价层电子排布）；附镧系、锕系及示例格说明。']),
      SS(3, '头', ['无关内容。']),
      SS(4, '头', ['无关内容。']),
      SS(5, '头', ['表 4-5 元素周期表：第一、第二周期的 1~10 号元素的原子序数、名称、符号、核外电子排布、原子半径和主要化合价。']),
    ];
    const ans = '根据提供的教材内容，表格 4-5 中第一、第二周期的 1~10 号元素的原子序数、名称、符号、核外电子排布、原子半径和主要化合价已经列出。但是，106 号以后的格子没有写价层电子排布。';
    const r = verifyCitations(ans, refs, { question: q7, sentSources: ss });
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('fb-Q10：没有回答课次槽位，单元导语再真也不能认领', () => {
    const q10 = '沁园春·长沙是哪一课';
    const refs = [REF(1, '人教版高中语文必修上册', 1, 1)];
    const ss = [SS(1, '头', ['沁园春·长沙是《人教版高中语文必修上册》第一单元的一篇课文。'])];
    const r = verifyCitations('沁园春·长沙是《人教版高中语文必修上册》第一单元的一篇课文。', refs, { question: q10, sentSources: ss });
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('demand 音标卡保留：音标槽位模板＋记录覆盖', () => {
    const q = 'demand 的音标是什么';
    const refs = [REF(1, '人教版高中英语必修第一册', 69, 69), REF(2, '人教版高中英语必修第一册', 69, 69)];
    const ss = [
      SS(1, '头', ['无关内容。']),
      SS(2, '头', ['demand 的音标是 /dɪˈmɑːnd/，意思是要求与需求。']),
    ];
    const r = verifyCitations('demand 的音标是 /dɪˈmɑːnd/，意思是要求与需求。', refs, { question: q, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [2]);
  });
  it('无模板问题保留既有格式 5 行为', () => {
    const refs = [REF(1, '人教版高中数学必修第一册', 20, 20)];
    const ss = [SS(1, '头', ['集合的表示方法有列举法和描述法两种。'])];
    const r = verifyCitations('集合的表示方法有列举法和描述法两种。', refs, { question: '这道题怎么做', sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
});

// ---------- §4 A4：独立事实认领 ----------
describe('Round6 A4：独立事实认领', () => {
  it('Q6 无标记：同源全覆盖唯一来源，认领 [1]', () => {
    const q6 = '细胞色素c表里，猕猴和狗与人的氨基酸差异各是多少';
    const refs = [REF(1, '人教版高中生物必修第一册', 129, 129)];
    const ss = [SS(1, '头', ['（猕猴 1、狗 11 个）'])];
    const r = verifyCitations('根据提供的教材内容，猕猴与人的氨基酸差异为1个，而狗与人的氨基酸差异为11个。', refs, { question: q6, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
  it('Q8 无标记：公式同源认领 [1]', () => {
    const q = '葡萄糖缓慢氧化的化学方程式是什么';
    const refs = [REF(1, '人教版高中化学必修第一册', 60, 60)];
    const ss = [SS(1, '头', ['葡萄糖缓慢氧化：C₆H₁₂O₆+6O₂→6CO₂+6H₂O。'])];
    const r = verifyCitations('葡萄糖缓慢氧化的化学方程式是：\\[ C_6H_{12}O_6 + 6O_2 \\rightarrow 6CO_2 + 6H_2O \\]', refs, { question: q, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
  it('Q3 无标记：数值同源认领 [1]', () => {
    const q = '钪的相对原子质量是多少';
    const refs = [REF(1, '人教版高中化学必修第一册', 129, 129)];
    const ss = [SS(1, '头', ['21 Sc 钪 44.955912(6)'])];
    const r = verifyCitations('钪的相对原子质量是44.955912。', refs, { question: q, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
  it('Q7 结论单句无标记：字段事实同源认领 [2]', () => {
    const q7 = '元素周期表里 106 号以后的格子有没有写价层电子排布';
    const refs = [REF(1, '人教版高中化学必修第二册', 133, 133), REF(2, '人教版高中化学必修第一册', 133, 133)];
    const ss = [
      SS(1, '头', ['106 Sg 至 118 Og 格的价层电子排布见附表。']),
      SS(2, '头', ['元素周期表：按原子序数排列的 118 种元素，1～105 号元素格含价层电子排布（106 Sg 至 118 Og 格未列出价层电子排布）。']),
    ];
    const r = verifyCitations('106 号以后的格子没有写价层电子排布。', refs, { question: q7, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [2]);
  });
  it('多源歧义：同一事实被两个来源完整支持，保持未确认', () => {
    const q6 = '细胞色素c表里，猕猴和狗与人的氨基酸差异各是多少';
    const refs = [REF(1, '人教版高中生物必修第一册', 129, 129), REF(2, '人教版高中生物必修第一册', 130, 130)];
    const ss = [SS(1, '头', ['（猕猴 1、狗 11 个）']), SS(2, '头', ['（猕猴 1、狗 11 个）'])];
    const r = verifyCitations('猕猴与人的氨基酸差异为1个，而狗与人的氨基酸差异为11个。', refs, { question: q6, sentSources: ss });
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('证明题排除：公式事实再对也不独立认领', () => {
    const q = '证明向心加速度公式 aₙ=v²/r';
    const refs = [REF(1, '人教版高中物理必修第二册', 30, 30)];
    const ss = [SS(1, '头', ['在匀速圆周运动中，向心加速度 aₙ=v²/r。'])];
    const qi = analyzeQuestion(q);
    const slots = parseQuestionSlots(q);
    assert.equal(tryIndependentFactClaim('在匀速圆周运动中，aₙ=v²/r。', ss, { question: q }, qi, slots, new Set(), []), null);
    const r = verifyCitations('在匀速圆周运动中，aₙ=v²/r。', refs, { question: q, sentSources: ss });
    assert.equal(r.status, 'unverified');
  });
  it('空事实集合不通过：定义题无可绑定事实，不认领', () => {
    const q = '集合的表示方法有哪些';
    const refs = [REF(1, '人教版高中数学必修第一册', 20, 20)];
    const ss = [SS(1, '头', ['集合的表示方法有列举法和描述法两种。'])];
    const r = verifyCitations('集合可以用列举法和描述法两种方法表示。', refs, { question: q, sentSources: ss });
    assert.equal(r.status, 'unverified');
  });
  it('Q14 公式＋条件同记录：认领 [1]', () => {
    const q = '匀速圆周运动的向心加速度公式是什么';
    const refs = [REF(1, '人教版高中物理必修第二册', 30, 30)];
    const ss = [SS(1, '头', ['在匀速圆周运动中，向心加速度 aₙ=v²/r。'])];
    const r = verifyCitations('在匀速圆周运动中，向心加速度公式是：\\[ a_n = \\frac{v^2}{r} \\]。', refs, { question: q, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
});

// ---------- §5 A1：路线 ① B 臂指令句（默认 A 臂） ----------
const { hasInstructionLeak, INJECTED_INSTRUCTION_SENTENCES, FORM_B_TAIL_SENTENCE } = realProviders._test;
const { buildFinalQuestion } = aiTest;
describe('Round6 A1：B 臂指令句默认不启用', () => {
  it('默认与 A 臂不含 B 臂指令句；B 臂时追加在资料说明之后', () => {
    const a = buildFinalQuestion('钪的相对原子质量是多少', null, '资料正文');
    const aExplicit = buildFinalQuestion('钪的相对原子质量是多少', null, '资料正文', { citationArm: 'A' });
    const b = buildFinalQuestion('钪的相对原子质量是多少', null, '资料正文', { citationArm: 'B' });
    assert.ok(!a.includes('若实际采用了本轮教材材料'));
    assert.ok(!aExplicit.includes('若实际采用了本轮教材材料'));
    assert.ok(b.includes('若实际采用了本轮教材材料，即使相应答案只有一句话、一个公式或一个数字，也请在相应答案句或依据句末写' + CIT('N')));
    assert.ok(b.includes('只标注实际采用且支持该句的本轮来源编号，不要多写'));
    assert.ok(b.includes('标记写在答案正文中，不要写在来源头行里'));
    assert.ok(b.indexOf('若实际采用了本轮教材材料') > b.indexOf('采用教材内容时，在相应句末写'));
    assert.ok(b.indexOf('若实际采用了本轮教材材料') < b.indexOf('用户要求摘抄时可以逐字摘抄教材正文'));
  });
  it('B 臂指令句已纳入泄漏检测清单（拆 3 句）；Form B 分界白名单未扩大', () => {
    assert.ok(INJECTED_INSTRUCTION_SENTENCES.some((s) => s.includes('若实际采用了本轮教材材料')));
    assert.ok(INJECTED_INSTRUCTION_SENTENCES.some((s) => s.includes('只标注实际采用且支持该句的本轮来源编号，不要多写')));
    assert.ok(INJECTED_INSTRUCTION_SENTENCES.some((s) => s.includes('标记写在答案正文中，不要写在来源头行里')));
    assert.ok(hasInstructionLeak('若实际采用了本轮教材材料，即使相应答案只有一句话、一个公式或一个数字，也请在相应答案句或依据句末写' + CIT('N') + '。'));
    assert.equal(FORM_B_TAIL_SENTENCE, '请直接作答，不回显上述问答模板。');
  });
});

// ---------- §6 B4：探针 C FAQ 采用门禁 ----------
const kb = require('../src/routes/kb');
const { isElementNameQuestion, extractElementNumbers, checkFaqElementGate, decideFaqAdoption, searchKbContext } = kb;
const dao = require('../src/db/dao');
const FAQ96 = { question: '106、107、108 号元素的中文名分别是什么', answer: '106 号元素是𬭳（Sg），107 号元素是𬭛（Bh），108 号元素是𬭶（Hs）。', book: '人教版高中化学必修第一册', chapter: '附录', section: '', page_start: 133, page_end: 133, distance: 0.0061 };
const FAQ_NEW_Q7 = { question: '106 号以后有没有写价层电子排布', answer: '本教材该周期表：1～105 号元素格含价层电子排布，106 Sg 至 118 Og 格未列出价层电子排布。', book: '人教版高中化学必修第一册', chapter: '附录', section: '', page_start: 133, page_end: 133, distance: 0.0830 };
describe('Round6 B4：探针 C 门禁（纯函数）', () => {
  it('元素名类问题识别：只认“元素＋中文名／名称／名字／叫什么”', () => {
    assert.equal(isElementNameQuestion('106、107、108 号元素的中文名分别是什么'), true);
    assert.equal(isElementNameQuestion('104 号元素的中文名是什么'), true);
    assert.equal(isElementNameQuestion('元素周期表里 106 号以后的格子有没有写价层电子排布'), false);
    assert.equal(isElementNameQuestion('集合的定义是什么'), false);
    assert.equal(isElementNameQuestion('这是什么元素'), false);
  });
  it('原子序数只从带“号”的表达识别；页码、质量数、年份不算；开放范围不可靠', () => {
    assert.deepEqual(extractElementNumbers('106、107、108 号元素的中文名分别是什么'), [106, 107, 108]);
    assert.deepEqual(extractElementNumbers('106 号元素的中文名是什么'), [106]);
    assert.deepEqual(extractElementNumbers('101–103 号元素的中文名分别是什么'), [101, 102, 103]);
    assert.deepEqual(extractElementNumbers('１０６号元素的中文名是什么'), [106]);
    assert.equal(extractElementNumbers('106 号以后有没有写价层电子排布'), null);
    assert.equal(extractElementNumbers('第 133 页'), null);
    assert.deepEqual(extractElementNumbers('106 号元素的中文名，见第 133 页'), [106]);
  });
  it('P0 对 id=96 保持可采用；N4/N5/F/G/单问均拒绝', () => {
    assert.deepEqual(checkFaqElementGate('106、107、108 号元素的中文名分别是什么', FAQ96.question), { allowed: true, reason: null });
    assert.equal(checkFaqElementGate('104、105 号元素的中文名分别是什么', FAQ96.question).allowed, false);
    assert.equal(checkFaqElementGate('109、110 号元素的中文名分别是什么', FAQ96.question).allowed, false);
    assert.equal(checkFaqElementGate('111、112 号元素的中文名分别是什么', FAQ96.question).allowed, false);
    assert.equal(checkFaqElementGate('101–103 号元素的中文名分别是什么', FAQ96.question).allowed, false);
    assert.equal(checkFaqElementGate('106 号元素的中文名是什么', FAQ96.question).allowed, false);
    assert.equal(checkFaqElementGate('107 号元素的中文名是什么', FAQ96.question).allowed, false);
    assert.equal(checkFaqElementGate('108 号元素的中文名是什么', FAQ96.question).allowed, false);
  });
  it('Q7 新行：类型不一致被拒（P0 问元素名，新行问价层电子排布）', () => {
    assert.equal(checkFaqElementGate('106、107、108 号元素的中文名分别是什么', FAQ_NEW_Q7.question).allowed, false);
    assert.deepEqual(checkFaqElementGate('106 号以后有没有写价层电子排布', FAQ_NEW_Q7.question), { allowed: true, reason: null });
  });
  it('decideFaqAdoption：距离未达阈值不采用；第 1 名被拒后不挑第 2 名', () => {
    assert.deepEqual(decideFaqAdoption('106、107、108 号元素的中文名分别是什么', []), { faq: null, faqGate: null });
    assert.deepEqual(decideFaqAdoption('106、107、108 号元素的中文名分别是什么', [{ ...FAQ96, distance: 0.31 }]), { faq: null, faqGate: null });
    const r1 = decideFaqAdoption('104、105 号元素的中文名分别是什么', [{ ...FAQ96, distance: 0.1006 }, { ...FAQ_NEW_Q7, distance: 0.2 }]);
    assert.equal(r1.faq, null);
    assert.equal(r1.faqGate, 'element-numbers-mismatch');
    const r2 = decideFaqAdoption('106、107、108 号元素的中文名分别是什么', [{ ...FAQ96, distance: 0.0061 }]);
    assert.equal(r2.faq.question, FAQ96.question);
    assert.equal(r2.faqGate, null);
  });
});
describe('Round6 B4：门禁集成（searchKbContext）', () => {
  const chunkRows = (n) => Array.from({ length: n }, (_, i) => ({
    book: '人教版高中化学必修第一册', chapter: '第1章', section: '', page_start: 10 + i, page_end: 10 + i, distance: 0.4 + i * 0.01, text: '相关教材正文第' + (i + 1) + '块，讲元素周期表的结构与规律。',
  }));
  async function withStubs(faqRows, fn) {
    const prevKey = process.env.ZHIPU_API_KEY;
    const prevFetch = global.fetch;
    const prevKbSearch = dao.kbSearch;
    const prevKbFaqSearch = dao.kbFaqSearch;
    const prevKbKeywordSearch = dao.kbKeywordSearch;
    process.env.ZHIPU_API_KEY = 'test-key';
    global.fetch = async () => ({ ok: true, json: async () => ({ data: [{ embedding: [0.1, 0.2] }] }) });
    dao.kbSearch = async () => chunkRows(6);
    dao.kbFaqSearch = async () => faqRows;
    dao.kbKeywordSearch = async () => [];
    try { return await fn(); } finally {
      if (prevKey === undefined) delete process.env.ZHIPU_API_KEY; else process.env.ZHIPU_API_KEY = prevKey;
      global.fetch = prevFetch;
      dao.kbSearch = prevKbSearch;
      dao.kbFaqSearch = prevKbFaqSearch;
      dao.kbKeywordSearch = prevKbKeywordSearch;
    }
  }
  it('N4 对 id=96 被拒：faq=null、记拒绝原因、恢复 5 块上下文', async () => {
    const r = await withStubs([{ ...FAQ96, distance: 0.1006 }], () => searchKbContext('104、105 号元素的中文名分别是什么', 5, 0));
    assert.equal(r.faq, null);
    assert.equal(r.faqGate, 'element-numbers-mismatch');
    assert.equal(r.refs.length, 5);
  });
  it('P0 对 id=96 保持采用：faq 命中、只留 2 块佐证', async () => {
    const r = await withStubs([{ ...FAQ96, distance: 0.0061 }], () => searchKbContext('106、107、108 号元素的中文名分别是什么', 5, 0));
    assert.ok(r.faq);
    assert.equal(r.faq.question, FAQ96.question);
    assert.equal(r.faqGate, null);
    assert.equal(r.refs.length, 3);
  });
});

// ---------- §6 B2：Q10 目录豁免 ----------
const { isLessonQuestion, extractLessonName, parseDirectoryBlock, directoryLessonMatch } = kb;
const DIR_TEXT_SHANG = '目\u2003录\n第一单元\n1 沁园春·长沙/毛泽东\n2 立在地球边上放号/郭沫若\n3 百合花/茹志鹃\n7 短歌行/曹操\n12\n34\n目录';
const DIR_TEXT_XIA = '目\u2003录\n第四单元\n16 阿房宫赋/杜牧\n17 赤壁赋/苏轼\n目录';
describe('Round6 B2：Q10 目录豁免（纯函数）', () => {
  it('课次意图识别', () => {
    assert.equal(isLessonQuestion('沁园春·长沙是哪一课'), true);
    assert.equal(isLessonQuestion('阿房宫赋是哪一课'), true);
    assert.equal(isLessonQuestion('这篇课文是第几课'), true);
    assert.equal(isLessonQuestion('沁园春·长沙是什么意思'), false);
    assert.equal(isLessonQuestion('这本书有多少课'), false);
  });
  it('课名抽取：去空白、间隔点、书名号', () => {
    assert.equal(extractLessonName('沁园春·长沙是哪一课'), '沁园春长沙');
    assert.equal(extractLessonName('《阿房宫赋》是哪一课'), '阿房宫赋');
  });
  it('目录块判定：三重结构＋页码噪声不算条目', () => {
    const dir = parseDirectoryBlock({ page_start: -3, page_end: -2, text: DIR_TEXT_SHANG });
    assert.ok(dir);
    assert.deepEqual(dir.entries.map((e) => e.num), [1, 2, 3, 7]);
    assert.equal(parseDirectoryBlock({ page_start: 5, page_end: 5, text: DIR_TEXT_SHANG }), null);
    assert.equal(parseDirectoryBlock({ page_start: -3, page_end: -2, text: '第一单元\n1 沁园春·长沙/毛泽东\n2 立在地球边上放号/郭沫若' }), null);
    assert.equal(parseDirectoryBlock({ page_start: -3, page_end: -2, text: '目\u2003录\n1 沁园春·长沙/毛泽东\n2 立在地球边上放号/郭沫若' }), null);
    assert.equal(parseDirectoryBlock({ page_start: -3, page_end: -2, text: '目\u2003录\n第一单元\n1 沁园春·长沙/毛泽东' }), null);
    assert.equal(parseDirectoryBlock({ page_start: -3, page_end: -2, text: '这本书的目录在前面。\n第一单元\n1 沁园春·长沙/毛泽东\n2 立在地球边上放号/郭沫若' }), null);
  });
  it('课名对应：归一化后精确匹配，不模糊', () => {
    const dir = parseDirectoryBlock({ page_start: -3, page_end: -2, text: DIR_TEXT_SHANG });
    assert.equal(directoryLessonMatch(dir, '沁园春长沙'), 1);
    assert.equal(directoryLessonMatch(dir, '立在地球边上放号'), 2);
    assert.equal(directoryLessonMatch(dir, '百合花'), 3);
    assert.equal(directoryLessonMatch(dir, '短歌行'), 7);
    assert.equal(directoryLessonMatch(dir, '阿房宫赋'), null);
    assert.equal(directoryLessonMatch(dir, '沁园春'), null);
  });
});
describe('Round6 B2：目录豁免集成（searchKbContext）', () => {
  const normalRows = [
    { book: '人教版高中语文必修上册', chapter: '第一单元', section: '', page_start: 1, page_end: 1, distance: 0.41, text: '沁园春·长沙是毛泽东的一首词，写于 1925 年。' },
    { book: '人教版高中语文必修上册', chapter: '第一单元', section: '', page_start: 2, page_end: 2, distance: 0.42, text: '立在地球边上放号是郭沫若的诗。' },
  ];
  const dirRowShang = { book: '人教版高中语文必修上册', chapter: '', section: '', page_start: -3, page_end: -2, distance: 0.4, text: DIR_TEXT_SHANG };
  const dirRowXia = { book: '人教版高中语文必修下册', chapter: '', section: '', page_start: -2, page_end: -1, distance: 0.4, text: DIR_TEXT_XIA };
  async function withStubs(kbRows, fn) {
    const prevKey = process.env.ZHIPU_API_KEY;
    const prevFetch = global.fetch;
    const prevKbSearch = dao.kbSearch;
    const prevKbFaqSearch = dao.kbFaqSearch;
    const prevKbKeywordSearch = dao.kbKeywordSearch;
    process.env.ZHIPU_API_KEY = 'test-key';
    global.fetch = async () => ({ ok: true, json: async () => ({ data: [{ embedding: [0.1, 0.2] }] }) });
    dao.kbSearch = async () => kbRows;
    dao.kbFaqSearch = async () => [];
    dao.kbKeywordSearch = async () => [];
    try { return await fn(); } finally {
      if (prevKey === undefined) delete process.env.ZHIPU_API_KEY; else process.env.ZHIPU_API_KEY = prevKey;
      global.fetch = prevFetch;
      dao.kbSearch = prevKbSearch;
      dao.kbFaqSearch = prevKbFaqSearch;
      dao.kbKeywordSearch = prevKbKeywordSearch;
    }
  }
  it('沁园春·长沙＝必修上册第 1 课：目录进 context，条目原文在列', async () => {
    const r = await withStubs([dirRowShang, ...normalRows], () => searchKbContext('沁园春·长沙是哪一课', 5, 0));
    assert.ok(r.context.includes('1 沁园春·长沙/毛泽东'), 'finalQuestion 须含目录条目原文：' + r.context.slice(0, 200));
    assert.ok(r.refs.some((x) => x.page_start === -3 && x.book === '人教版高中语文必修上册'));
    assert.ok(r.refs.length <= 5, '目录占现有 1 个名额，不另开');
  });
  it('立在地球边上放号＝第 2 课；短歌行＝第 7 课', async () => {
    const r2 = await withStubs([dirRowShang, ...normalRows], () => searchKbContext('立在地球边上放号是哪一课', 5, 0));
    assert.ok(r2.context.includes('2 立在地球边上放号/郭沫若'));
    const r7 = await withStubs([dirRowShang, ...normalRows], () => searchKbContext('短歌行是哪一课', 5, 0));
    assert.ok(r7.context.includes('7 短歌行/曹操'));
  });
  it('阿房宫赋＝必修下册第 16 课：上册目录不匹配不豁免，下册目录匹配才豁免', async () => {
    const rShang = await withStubs([dirRowShang, ...normalRows], () => searchKbContext('阿房宫赋是哪一课', 5, 0));
    assert.ok(!rShang.context.includes('沁园春·长沙/毛泽东'));
    const rXia = await withStubs([dirRowXia, ...normalRows], () => searchKbContext('阿房宫赋是哪一课', 5, 0));
    assert.ok(rXia.context.includes('16 阿房宫赋/杜牧'));
  });
  it('非课次意图不豁免目录', async () => {
    const r = await withStubs([dirRowShang, ...normalRows], () => searchKbContext('沁园春·长沙是什么意思', 5, 0));
    assert.ok(!r.context.includes('1 沁园春·长沙/毛泽东'));
  });
});

// ---------- §7 B3：Q13 同页图文绑定＋图片措辞 ----------
const { supplementSamePageText } = kb;
const FIG_P89 = '【教材插图】人教版高中英语必修第一册 / WORKBOOK / 第89页其他：这是一张英语单词搜索游戏（Word Search）的插图，用于练习词汇查找。';
const TEXT_P89_A = 'NATURAL DISASTERS / Using Words and Expressions / 1\t Match each word with its definition.';
const TEXT_P89_B = 'heating, machines, etc. / 2\t Circle the verbs in the puzzle. Then complete the sentences with the correct form of the verbs.';
describe('Round6 B3：同页图文绑定（supplementSamePageText）', () => {
  it('含图片描述的选中来源：补入同身份文字块，各自维持 bodyParts 边界', async () => {
    const prev = dao.kbChunksByIdentity;
    dao.kbChunksByIdentity = async () => [
      { book: '人教版高中英语必修第一册', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 89, text: TEXT_P89_A },
      { book: '人教版高中英语必修第一册', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 89, text: TEXT_P89_B },
    ];
    try {
      const row = { book: '人教版高中英语必修第一册', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 89, text: FIG_P89, bodyParts: [FIG_P89] };
      const stats = await supplementSamePageText([row], 0);
      assert.equal(stats.supplementedSources, 1);
      assert.equal(stats.supplementedBlocks, 2);
      assert.ok(stats.addedChars > 0);
      assert.equal(row.bodyParts.length, 3, '图片块＋2 个文字块，各自独立');
      assert.ok(row.bodyParts.includes(TEXT_P89_B));
      assert.ok(row.text.includes('Circle the verbs'));
    } finally { dao.kbChunksByIdentity = prev; }
  });
  it('纯文字来源不补取；跨页 [p,p+1] 不补取；已在 bodyParts 内的块不重复补', async () => {
    let calls = 0;
    const prev = dao.kbChunksByIdentity;
    dao.kbChunksByIdentity = async () => { calls += 1; return [{ text: TEXT_P89_A }]; };
    try {
      const textRow = { book: 'B', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 89, text: TEXT_P89_A, bodyParts: [TEXT_P89_A] };
      const crossRow = { book: 'B', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 90, text: FIG_P89, bodyParts: [FIG_P89] };
      const dupRow = { book: 'B', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 89, text: FIG_P89, bodyParts: [FIG_P89, TEXT_P89_A] };
      const stats = await supplementSamePageText([textRow, crossRow, dupRow], 0);
      assert.equal(calls, 1, '只有单页图片来源触发一次补取');
      assert.equal(stats.supplementedSources, 0, '已在列的块不重复补');
      assert.equal(dupRow.bodyParts.length, 2);
    } finally { dao.kbChunksByIdentity = prev; }
  });
  it('补取失败不炸检索', async () => {
    const prev = dao.kbChunksByIdentity;
    dao.kbChunksByIdentity = async () => { throw new Error('db down'); };
    try {
      const row = { book: 'B', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 89, text: FIG_P89, bodyParts: [FIG_P89] };
      const stats = await supplementSamePageText([row], 0);
      assert.equal(stats.supplementedSources, 0);
      assert.equal(row.bodyParts.length, 1);
    } finally { dao.kbChunksByIdentity = prev; }
  });
});
describe('Round6 B3：同页图文绑定集成（searchKbContext）', () => {
  it('p89 最终资料同时保有矩阵描述和 Circle the verbs 题干，不增名额', async () => {
    const prevKey = process.env.ZHIPU_API_KEY;
    const prevFetch = global.fetch;
    const prevKbSearch = dao.kbSearch;
    const prevKbFaqSearch = dao.kbFaqSearch;
    const prevKbKeywordSearch = dao.kbKeywordSearch;
    const prevByIdentity = dao.kbChunksByIdentity;
    process.env.ZHIPU_API_KEY = 'test-key';
    global.fetch = async () => ({ ok: true, json: async () => ({ data: [{ embedding: [0.1, 0.2] }] }) });
    dao.kbSearch = async () => [
      { book: '人教版高中英语必修第一册', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 89, distance: 0.4, text: FIG_P89 },
      { book: '人教版高中英语必修第一册', chapter: 'WORKBOOK', section: '', page_start: 90, page_end: 90, distance: 0.41, text: 'Do you have any other ideas to make houses safer?' },
    ];
    dao.kbFaqSearch = async () => [];
    dao.kbKeywordSearch = async () => [];
    dao.kbChunksByIdentity = async () => [
      { book: '人教版高中英语必修第一册', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 89, text: TEXT_P89_A },
      { book: '人教版高中英语必修第一册', chapter: 'WORKBOOK', section: '', page_start: 89, page_end: 89, text: TEXT_P89_B },
    ];
    try {
      const r = await searchKbContext('练习册上找单词', 5, 0);
      assert.ok(r.context.includes('Circle the verbs'), 'context 须含补入题干');
      assert.ok(r.context.includes('Word Search'), 'context 须保留矩阵描述');
      assert.ok(r.refs.length <= 5, '不增来源名额');
      assert.equal(r.supplementStats.supplementedSources, 1);
      assert.equal(r.supplementStats.supplementedBlocks, 2);
      const figSource = r.sentSources.find((s) => (s.bodyParts || []).some((p) => String(p).includes('Word Search')));
      assert.ok(figSource, 'sentSources 与 context 同步补入');
      assert.ok(figSource.bodyParts.some((p) => String(p).includes('Circle the verbs')));
    } finally {
      if (prevKey === undefined) delete process.env.ZHIPU_API_KEY; else process.env.ZHIPU_API_KEY = prevKey;
      global.fetch = prevFetch;
      dao.kbSearch = prevKbSearch;
      dao.kbFaqSearch = prevKbFaqSearch;
      dao.kbKeywordSearch = prevKbKeywordSearch;
      dao.kbChunksByIdentity = prevByIdentity;
    }
  });
});
describe('Round6 B3：图片措辞条件式追加（buildFinalQuestion）', () => {
  it('含图片材料才追加措辞；不含图片材料的会话不追加；不出现“本次没有提供图片”', () => {
    const withFig = buildFinalQuestion('练习册上找单词', null, '【教材插图】Word Search 插图。\n2 Circle the verbs in the puzzle.');
    assert.ok(withFig.includes('教材库中的图片描述文字不等于实际图片'));
    assert.ok(withFig.includes('仅当模型实际收到对应图片内容时，才能声称看到了该图片'));
    assert.ok(withFig.includes('找词时，只列能在所引矩阵中逐字定位、且符合该题题干要求的词'));
    const withoutFig = buildFinalQuestion('沁园春·长沙是哪一课', null, '沁园春·长沙是毛泽东的一首词。');
    assert.ok(!withoutFig.includes('教材库中的图片描述文字不等于实际图片'));
    assert.ok(!withFig.includes('本次没有提供图片'));
    assert.ok(!withoutFig.includes('本次没有提供图片'));
  });
  it('图片措辞与 Q7 候选 B 均纳入泄漏检测', () => {
    assert.equal(hasInstructionLeak('教材库中的图片描述文字不等于实际图片。'), true);
    assert.equal(hasInstructionLeak('当用户询问某张教材表列出了什么时，保留原文的教材范围、表格范围和序号边界。'), true);
    assert.equal(hasInstructionLeak('资料写‘未列出’时，回答也用‘未列出’。'), true);
  });
});
