// RAG 多轮跑题回归（M2 第二轮）：检索 query 必须带上文、提示词不能无条件优先教材。
// 覆盖：buildRetrievalQuery（kb.js）、buildFinalQuestion（ai.js）、system 提示词（providers.js）。
// 全部纯函数，不出网、不连数据库。
const { test, describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { buildRetrievalQuery, needsRetrievalContext, filterByDistance, isOffTopic, isSmallTalk, CHUNK_DISTANCE_THRESHOLD } = require('../src/routes/kb');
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
    assert.ok(out.includes('用户问题：' + R2_Q), '应保留原始用户问题');
  });
  it('第四轮：user 消息不再带“要求：”尾段，约束已原样迁入 system', () => {
    const out = buildFinalQuestion(R2_Q, null, ctx);
    assert.ok(!out.includes('要求：'), 'user 消息不得再带“要求：”尾段（Q18 复写模板）');
    assert.ok(!out.includes('严禁用"第X页"'), '指令长句不得再出现在 user 消息里');
    assert.ok(!out.includes('只在与本轮问题和对话主题相关时才作为回答依据'), '适用范围约束已迁入 system，不在 user 消息里重复');
    assert.ok(!out.includes('原子序数、符号、中文名必须逐项对应并逐字保留'), '元素名约束已迁入 system，不在 user 消息里重复');
    const sys = openAICompatibleBody({ modelName: 'glm-4v-flash', question: R2_Q, history: [] }).messages[0].content;
    assert.ok(sys.includes('只在与本轮问题和对话主题相关时才作为回答依据'), 'system 应保留教材有条件采用');
    assert.ok(sys.includes('忽略不相关的材料'), 'system 应要求忽略不相关材料');
    assert.ok(sys.includes('原子序数、符号、中文名必须逐项对应并逐字保留；生僻字不得凭记忆替换'), 'system 应保留元素逐字保留要求');
    assert.ok(sys.includes('严禁用"第X页"三个字原文输出，严禁编造书名、页码或来源编号'), 'system 应保留引用核验约束');
    assert.ok(sys.includes('仅回答当前问题，不续写材料中的无关例题或问答'), 'system 应有防复述约束');
    assert.ok(sys.includes('简答题以 150 字以内为目标；证明题按既定指导保留必要推导，不受该字数目标限制'), 'system 应有分题型软字数目标');
  });
  it('命中 FAQ 时：改成候选教材资料形态，只在与本轮问题及已确认上下文一致时采用', () => {
    const faq = { question: '集合的表示方法有哪些？', answer: '列举法和描述法。', book: '人教A版高中数学必修第一册', page_start: 3 };
    const out = buildFinalQuestion(R2_Q, faq, ctx);
    assert.ok(out.includes('【候选教材资料】'), 'FAQ 应改成候选教材资料形态');
    assert.ok(!out.includes('问：集合的表示方法有哪些？'), 'FAQ 块不得再有可续写的“问：”行');
    assert.ok(!out.includes('答：列举法和描述法。'), 'FAQ 块不得再有可续写的“答：”行');
    assert.ok(out.includes('适用问题：集合的表示方法有哪些？'), '应保留适用问题供相关性判断');
    assert.ok(out.includes('材料正文：列举法和描述法。'), '应保留材料正文');
    assert.ok(out.includes('仅在适用问题与本轮问题及已确认的对话主题一致时采用'), 'FAQ 应改为有条件采用');
    assert.ok(out.includes('单凭材料正文不能代替证明或解释'), 'FAQ 裸结论不能替代证明');
    assert.ok(!out.includes('与用户问题高度相关'), '不得再保证“高度相关”');
    assert.ok(!out.includes('一字不许改写'), '应撤掉“一字不许增删、不许扩写”的限制');
    assert.ok(!out.includes('答案已经人工校准过，请优先采用'), '不应再有无条件优先 FAQ 的旧写法');
  });
  it('项 3 元素名：逐字保留要求已迁入 system，user 消息不再重复', () => {
    const out = buildFinalQuestion(R2_Q, null, ctx);
    assert.ok(!out.includes('原子序数、符号、中文名必须逐项对应并逐字保留；生僻字不得凭记忆替换'), '元素名约束已迁入 system，不在 user 消息里重复');
    const sys = openAICompatibleBody({ modelName: 'glm-4v-flash', question: R2_Q, history: [] }).messages[0].content;
    assert.ok(sys.includes('原子序数、符号、中文名必须逐项对应并逐字保留；生僻字不得凭记忆替换'), 'system 应有元素逐字保留要求');
  });
  it('附带发现：来源头仅用于定位出处，不得整段输出来源头', () => {
    const out = buildFinalQuestion(R2_Q, null, ctx);
    assert.ok(out.includes('来源头仅用于定位出处；不得整段输出来源头、重复书名或目录元数据'), '应限定来源头只用于定位');
    assert.ok(out.includes('引用编号仅放在相关句末'), '引用编号仍放在句末');
    assert.ok(!out.includes('书名和页码都是真的，直接照抄'), '“直接照抄”不得再不限定范围');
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
