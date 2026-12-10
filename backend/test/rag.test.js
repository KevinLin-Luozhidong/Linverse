// RAG 多轮跑题回归（M2 第二轮）：检索 query 必须带上文、提示词不能无条件优先教材。
// 覆盖：buildRetrievalQuery（kb.js）、buildFinalQuestion（ai.js）、system 提示词（providers.js）。
// 全部纯函数，不出网、不连数据库。
const { test, describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { buildRetrievalQuery, needsRetrievalContext, filterByDistance, isOffTopic, isSmallTalk, CHUNK_DISTANCE_THRESHOLD, rrfFuse, matchedGrams, filterKeywordOnlyBlocks, GENERIC_GRAMS } = require('../src/routes/kb');
const { extractKeywordGrams } = require('../src/db/dao');
const { _test: aiTest } = require('../src/routes/ai');
const { buildFinalQuestion } = aiTest;
const { _test: provTest } = require('../src/ai/providers');
const { openAICompatibleBody } = provTest;

// M2 实测四轮的真实问题与历史（模型 glm-4v-flash，测试账号）
const R1_Q = '集合的定义是什么';
const R1_A = '集合的定义如下：一般地，我们把研究对象统称为元素，把一些元素组成的总体叫做集合。';
const R2_Q = '那它的表示方法有哪些';
const R3_Q = '举一个具体的例子';

describe('buildRetrievalQuery：检索 query 带上文', () => {
  it('M2 第 2 轮：指代式追问带上第 1 轮的“集合”', () => {
    const hist = [
      { role: 'user', content: R1_Q },
      { role: 'assistant', content: R1_A },
    ];
    const q = buildRetrievalQuery(R2_Q, hist);
    assert.ok(q.includes('集合的定义是什么'), '检索 query 应包含上轮主题：' + q);
    assert.ok(q.includes(R2_Q), '检索 query 应保留本轮问题');
  });
  it('M2 第 3 轮：短句追问能找回第 1 轮的主题', () => {
    const hist = [
      { role: 'user', content: R1_Q },
      { role: 'assistant', content: R1_A },
      { role: 'user', content: R2_Q },
      { role: 'assistant', content: '函数的表示方法有解析法、列表法、图象法。' },
    ];
    const q = buildRetrievalQuery(R3_Q, hist);
    assert.ok(q.includes('集合的定义是什么'), '检索 query 应找回第 1 轮主题：' + q);
  });
  it('没有历史时原样返回本轮问题', () => {
    assert.equal(buildRetrievalQuery(R2_Q, []), R2_Q);
    assert.equal(buildRetrievalQuery(R1_Q, null), R1_Q);
  });
  it('本轮已有明确新主题时不带上文（避免旧主题污染）', () => {
    const hist = [
      { role: 'user', content: R1_Q },
      { role: 'assistant', content: R1_A },
    ];
    const q = '请详细讲讲函数的单调性怎么判断';
    assert.equal(buildRetrievalQuery(q, hist), q);
  });
  it('只用用户问题：历史里只有 assistant 回答时不带上文', () => {
    const hist = [{ role: 'assistant', content: '函数的表示方法有解析法。' }];
    assert.equal(buildRetrievalQuery(R2_Q, hist), R2_Q);
  });
  it('本轮问题已在历史里时不重复拼', () => {
    const hist = [{ role: 'user', content: R2_Q }];
    assert.equal(buildRetrievalQuery(R2_Q, hist), R2_Q);
  });
  it('needsRetrievalContext：指代词或短句才需要上文', () => {
    assert.equal(needsRetrievalContext(R2_Q), true);
    assert.equal(needsRetrievalContext(R3_Q), true);
    assert.equal(needsRetrievalContext('请详细讲讲函数的单调性怎么判断'), false);
    assert.equal(needsRetrievalContext(''), false);
  });
});

describe('buildFinalQuestion：教材采用改为有条件', () => {
  const ctx = '【教材来源1】《人教A版高中数学必修第一册》第一章， 第2页：\n集合的定义……';
  it('不再无条件“优先根据以上教材内容回答”', () => {
    const out = buildFinalQuestion(R2_Q, null, ctx);
    assert.ok(!out.includes('优先根据以上教材内容回答'), '不应再有无条件优先教材的指令');
    assert.ok(out.includes('只在与本轮问题和对话主题相关时才作为回答依据'), '应改为有条件采用');
    assert.ok(out.includes('忽略不相关的材料'), '应要求忽略不相关材料');
    assert.ok(out.includes('用户问题：' + R2_Q), '应保留原始用户问题');
  });
  it('命中 FAQ 时：只在确实回答本轮问题时才逐字照抄', () => {
    const faq = { question: '集合的表示方法有哪些？', answer: '列举法和描述法。', book: '人教A版高中数学必修第一册', page_start: 3 };
    const out = buildFinalQuestion(R2_Q, faq, ctx);
    assert.ok(out.includes('如果它确实回答了本轮问题，必须逐字照抄'), 'FAQ 应改为有条件逐字照抄');
    assert.ok(out.includes('一字不许改写'), '应要求逐字照抄、不许改写');
    assert.ok(!out.includes('答案已经人工校准过，请优先采用'), '不应再有无条件优先 FAQ 的旧写法');
  });
  it('未命中 FAQ 时不出现标准问答块', () => {
    const out = buildFinalQuestion(R2_Q, null, ctx);
    assert.ok(!out.includes('【标准问答】'), '无 FAQ 时不应有标准问答块');
  });
});

describe('system 提示词：主题一致性规则', () => {
  it('OpenAI 兼容路径的 system 含主题一致性规则', () => {
    const body = openAICompatibleBody({ modelName: 'glm-4v-flash', question: R2_Q, history: [{ role: 'user', content: R1_Q }] });
    const sys = body.messages[0];
    assert.equal(sys.role, 'system');
    assert.ok(sys.content.includes('先结合对话历史确定本轮问题说的是什么'), 'system 应要求先结合历史确定主体');
    assert.ok(sys.content.includes('教材内容与本轮问题或对话主题不相关时，忽略它'), 'system 应要求忽略不相关教材');
  });
  it('system 含"不要默认在问上文"规则（2026-12-10 验收 Q13 根因修法）', () => {
    const body = openAICompatibleBody({ modelName: 'glm-4v-flash', question: R2_Q, history: [{ role: 'user', content: R1_Q }] });
    const sys = body.messages[0].content;
    assert.ok(sys.includes('与上文主题明显不同，不要默认它在问上文'), 'system 应要求主题不同时不默认问上文');
  });
});

// 关键词独占块设门槛（2026-12-10 验收 Q2/Q3 引用杂根因修法）：
// 只来自关键词路的块，要求命中 gram 数 ≥ 4 且至少含 1 个非通用 gram。
describe('filterKeywordOnlyBlocks：关键词独占块设门槛', () => {
  const q = '钪的相对原子质量是多少';
  const grams = extractKeywordGrams(q);
  const chemBlock = { book: '人教版高中化学必修第一册', chapter: '第四章', section: '', page_start: 129, page_end: 129, text: '钪的相对原子质量是 44.96，元素周期表第 21 号元素。' };
  const physBlock = { book: '人教版高中物理必修第一册', chapter: '第四章', section: '', page_start: 85, page_end: 85, text: '牛顿第一定律：一切物体总保持匀速直线运动状态或静止状态，直到有外力迫使它改变这种状态为止。相对质量的概念在惯性中讨论。' };
  it('extractKeywordGrams：与 dao 关键词检索同一口径', () => {
    assert.deepEqual(grams, ['钪的', '的相', '相对', '对原', '原子', '子质', '质量', '量是', '是多', '多少']);
    assert.ok(!GENERIC_GRAMS.has('钪的'), '钪的应为非通用 gram');
    assert.ok(GENERIC_GRAMS.has('相对') === false, '相对不在通用表里（它是问题特有词）');
    assert.ok(GENERIC_GRAMS.has('多少'), '多少应为通用 gram');
    assert.ok(GENERIC_GRAMS.has('什么'), '什么应为通用 gram');
  });
  it('关键词独占 + 含非通用 gram（钪的/原子）→ 保留', () => {
    const kept = filterKeywordOnlyBlocks([chemBlock], [], grams);
    assert.equal(kept.length, 1);
  });
  it('Q3 钪问题：物理块只命中 2 个 gram（相对/质量）→ 丢弃', () => {
    assert.deepEqual(matchedGrams(physBlock.text, grams), ['相对', '质量']);
    const kept = filterKeywordOnlyBlocks([physBlock], [], grams);
    assert.equal(kept.length, 0, '只命中 2 个 gram 的物理块应被清掉');
  });
  it('命中数够 4 但全是通用 gram → 丢弃；含 1 个非通用 gram → 保留', () => {
    const genericGrams = ['什么', '怎么', '多少', '公式'];
    const genericBlock = { book: '数学', chapter: '', section: '', page_start: 1, page_end: 1, text: '公式是什么？多少？怎么算？什么公式？' };
    assert.equal(matchedGrams(genericBlock.text, genericGrams).length, 4);
    assert.equal(filterKeywordOnlyBlocks([genericBlock], [], genericGrams).length, 0);
    const mixedGrams = ['什么', '怎么', '多少', '公式', '钪的'];
    const mixedBlock = { book: '化学', chapter: '', section: '', page_start: 1, page_end: 1, text: '钪的公式是什么？多少？怎么算？' };
    assert.equal(matchedGrams(mixedBlock.text, mixedGrams).length, 5);
    assert.equal(filterKeywordOnlyBlocks([mixedBlock], [], mixedGrams).length, 1);
  });
  it('关键词独占 + 命中数 < 4 → 丢弃', () => {
    const thin = { book: '化学', chapter: '', section: '', page_start: 1, page_end: 1, text: '质量是' };
    assert.equal(matchedGrams(thin.text, grams).length, 2);
    assert.equal(filterKeywordOnlyBlocks([thin], [], grams).length, 0);
  });
  it('两路都有的块不受门槛影响（向量已把关）', () => {
    const kept = filterKeywordOnlyBlocks([physBlock], [physBlock], grams);
    assert.equal(kept.length, 1);
  });
  it('matchedGrams：大小写不敏感、只算问题里的 gram', () => {
    assert.deepEqual(matchedGrams('card(A) 韦恩图', ['ca', 'ar', '韦恩', '恩图']), ['ca', 'ar', '韦恩', '恩图']);
    assert.deepEqual(matchedGrams('没有匹配', ['钪的']), []);
  });
  it('rrfFuse：同页文字块与插图块可共存', () => {
    const txt = { book: '数学', chapter: '', section: '', page_start: 4, page_end: 4, text: '向量加法' };
    const fig = { book: '数学', chapter: '', section: '', page_start: 4, page_end: 4, text: '【教材插图】向量加法示意图' };
    const fused = rrfFuse([txt], [fig]);
    assert.equal(fused.length, 2);
  });
});

describe('filterByDistance：P1 相关性门槛', () => {
  const rows = [
    { text: '相关块A', distance: 0.317 },
    { text: '相关块B', distance: 0.581 },
    { text: '边界块', distance: 0.6 },
    { text: '跑题块', distance: 0.71 },
    { text: '无距离块' },
  ];
  it('默认阈值 0.65：保住课内块（最大 0.581）和生物题块（0.607–0.632），拦住题外块（0.71+）', () => {
    assert.equal(CHUNK_DISTANCE_THRESHOLD, 0.65);
    const kept = filterByDistance(rows);
    assert.deepEqual(kept.map((r) => r.text), ['相关块A', '相关块B', '边界块']);
  });
  it('边界值 0.65 本身不保留（严格小于）', () => {
    const kept = filterByDistance([{ text: 'x', distance: 0.65 }]);
    assert.equal(kept.length, 0);
  });
  it('无 distance 字段的块不保留', () => {
    const kept = filterByDistance([{ text: 'x' }, { text: 'y', distance: 0.5 }]);
    assert.deepEqual(kept.map((r) => r.text), ['y']);
  });
  it('空输入返回空数组', () => {
    assert.deepEqual(filterByDistance([]), []);
    assert.deepEqual(filterByDistance(null), []);
  });
});

describe('isOffTopic：P1 门槛第二道关', () => {
  const vec = [0.1, 0.2];
  const raw = [{ distance: 0.71 }, { distance: 0.73 }];
  it('向量成功、有原始结果、全被滤掉、无 FAQ → 题外', () => {
    assert.equal(isOffTopic(vec, raw, [], null), true);
  });
  it('向量成功、但有块通过门槛 → 不是题外', () => {
    assert.equal(isOffTopic(vec, raw, [{ distance: 0.5 }], null), false);
  });
  it('有 FAQ 命中 → 不是题外（标准问题优先）', () => {
    assert.equal(isOffTopic(vec, raw, [], { question: '什么是酶？' }), false);
  });
  it('向量检索失败（vec 为空）→ 不是题外，保留关键词兜底', () => {
    assert.equal(isOffTopic(null, raw, [], null), false);
    assert.equal(isOffTopic(null, [], [], null), false);
  });
  it('向量成功但原始结果为空 → 不是题外', () => {
    assert.equal(isOffTopic(vec, [], [], null), false);
  });
});

// isSmallTalk：纯寒暄跳过检索（2026-12-07 实测）
// “你好” top1 距离 0.564、“谢谢”0.543、“再见”0.560，全在 0.65 门槛内，
// isOffTopic 拦不住，打招呼也附了 4 条无关来源。整句寒暄直接跳过检索。
describe('isSmallTalk：纯寒暄跳过课本检索', () => {
  it('打招呼/感谢/告别/应答整句 → 是寒暄', () => {
    for (const q of ['你好', '您好', '你好呀', '嗨', 'hello', 'hi', '早上好', '晚安',
      '谢谢', '谢谢你', '多谢', '再见', '拜拜', '好的', '嗯', '哦', '收到', '知道了',
      '没问题', '在吗', '你是谁', '你真厉害', '哈哈', '你好！', '谢谢。', '再见~', '你好😊']) {
      assert.equal(isSmallTalk(q), true, q);
    }
  });
  it('带了实质内容 → 不是寒暄，照常检索', () => {
    for (const q of ['你好，我想问集合的定义', '谢谢，请讲讲函数的单调性', '集合是什么',
      '什么是函数的单调性', '那它的表示方法有哪些', '请讲讲这张图里的题目',
      '你好吗，最近学的怎么样', '在吗，我有个物理题不会']) {
      assert.equal(isSmallTalk(q), false, q);
    }
  });
  it('空/空白 → 不是寒暄（走正常空问题校验）', () => {
    assert.equal(isSmallTalk(''), false);
    assert.equal(isSmallTalk('   '), false);
    assert.equal(isSmallTalk(null), false);
  });
});
