// 2026-12-11 两处问答修复回归（星驰 GPT 裁决：A 采纳、B 修正、1 修正、2 采纳）：
//  A+B 关卡误拒答：提示词 V6（必修和选择性必修都算）＋分类器判否、题带《》、
//      检索被时效跳过时补查覆写（强命中＋材料确认标题一致才放行）。
//  1+2 盖斯定律检索：FAQ 主题一致性门（剥套话核心词＋限定冲突否决）＋
//      关键词 gram 剥套话、独占门槛随 gram 数缩放。
// 路由段用桩模块调真实 handler，不碰数据库、不调外部接口；纯函数段直接测
// 真实 kb/dao/questionCore 实现。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const realProviders = require('../src/ai/providers.js');
const realKb = require('../src/routes/kb.js');
const realDao = require('../src/db/dao.js');
const { normalizeQuestionCore } = require('../src/questionCore.js');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}
let classifyResult = '否';
let classifyCalls = 0;
let lastAskQuestion = '';
stubModule(require.resolve('../src/db/dao.js'), {
  getSettings: async () => ({}),
  getConversation: async () => ({ id: 1 }),
  updateConversationTitle: async () => ({ id: 1 }),
  createConversation: async () => ({ id: 99 }),
  addMessage: async () => ({}),
});
stubModule(require.resolve('../src/ai/providers.js'), {
  ask: async (opts) => { lastAskQuestion = opts.question; return { answer: '桩回答', thinkSeconds: 0, webSearched: false }; },
  askStream: async () => ({ answer: '桩回答', thinkSeconds: 0, webSearched: false }),
  listModels: async () => [],
  isTimeSensitive: realProviders.isTimeSensitive,
  isNewsQuestion: realProviders.isNewsQuestion,
  stripTrailingSeparators: realProviders.stripTrailingSeparators,
  classifyRelevance: async () => { classifyCalls += 1; return classifyResult; },
  answerHasProse: realProviders.answerHasProse,
  MAINLINE_RETRY_CONFIG: realProviders.MAINLINE_RETRY_CONFIG,
  REFUSAL_ANSWER: realProviders.REFUSAL_ANSWER,
});
let searchImpl = async () => ({ context: '', refs: [], faq: null, topDistance: 0.9 });
let searchCalls = 0;
stubModule(require.resolve('../src/routes/kb.js'), {
  searchKbContext: async (...args) => { searchCalls += 1; return searchImpl(...args); },
  buildRetrievalQuery: (q) => q,
  isSmallTalk: realKb.isSmallTalk,
  isAnaphoricQuestion: realKb.isAnaphoricQuestion,
  resolveFollowUp: realKb.resolveFollowUp,
  needsRetrievalContext: realKb.needsRetrievalContext,
});

const router = require('../src/routes/ai.js');

function findAskHandler() {
  const layer = router.stack.find((l) => l.route && l.route.path === '/ask');
  assert.ok(layer, '找不到 /ask 路由');
  return layer.route.stack[0].handle;
}
function mockRes() {
  return {
    statusCode: 200,
    jsonBody: null,
    status(c) { this.statusCode = c; return this; },
    json(b) { this.jsonBody = b; return this; },
    writeHead() {}, write() {}, end() {},
  };
}
async function callAsk(body) {
  classifyCalls = 0;
  searchCalls = 0;
  lastAskQuestion = '';
  const res = mockRes();
  let err = null;
  await findAskHandler()({ body: { profileId: '3', useKb: true, historyMsgs: [], ...body } }, res, (e) => { err = e; });
  assert.equal(err, null, err && err.message);
  return res;
}

const REF = { book: '语文选择性必修下册', chapter: '第三单元', section: '', page_start: 70, page_end: 72 };
const STRONG_TITLE = {
  context: '《陈情表》材料正文：臣以险衅，夙遭闵凶。祖母今年九十有六。',
  refs: [REF], faq: null, topDistance: 0.42,
};
const TIME_TITLE_Q = '今年《陈情表》里祖母今年多大了';

describe('修复 A：关卡提示词 V6', () => {
  it('删“选修内容不算”、明示选择性必修都算、带课文细节正例且不用原题', () => {
    const p = realProviders._test.RELEVANCE_GATE_PROMPT;
    assert.ok(!p.includes('选修内容不算'), 'V6 不得再写选修内容不算');
    assert.ok(p.includes('必修和选择性必修课本都算'));
    assert.ok(p.includes('《赤壁赋》里客人吹的是什么乐器？'));
    assert.ok(!p.includes('陈情表'), '正例不用被误拒的原题，避免过拟合');
  });
});

describe('修复 B：分类器判否后的补查覆写（路由）', () => {
  it('时效＋《》＋判否＋强命中且材料含标题 → 覆写放行，材料进主流程且只查一次', async () => {
    classifyResult = '否';
    searchImpl = async () => STRONG_TITLE;
    const res = await callAsk({ question: TIME_TITLE_Q });
    assert.equal(res.jsonBody.gate, 'retrieval-override');
    assert.notEqual(res.jsonBody.answer, realProviders.REFUSAL_ANSWER);
    assert.equal(res.jsonBody.kbUsed, true);
    assert.equal(searchCalls, 1, '补查一次、主流程复用缓存，不重复检索');
    assert.ok(lastAskQuestion.includes('陈情表'), '缓存材料须拼进主流程问题');
  });

  it('FAQ 命中且 FAQ 材料含标题（context 为空、距离 null）→ 覆写放行', async () => {
    classifyResult = '否';
    searchImpl = async () => ({
      context: '', refs: [], topDistance: null,
      faq: {
        question: '《陈情表》里祖母多大了', answer: '九十六岁。',
        book: '语文选择性必修下册', chapter: '第三单元', page_start: 70, page_end: 72,
        distance: 0.2, sourceNo: 1,
      },
    });
    const res = await callAsk({ question: TIME_TITLE_Q });
    assert.equal(res.jsonBody.gate, 'retrieval-override');
    assert.equal(res.jsonBody.kbUsed, true);
  });

  it('联网开启＋有搜索 Key 时覆写救回的材料仍进主流程（doKb 不跳过）', async () => {
    classifyResult = '否';
    searchImpl = async () => STRONG_TITLE;
    const res = await callAsk({ question: TIME_TITLE_Q, webSearch: true, searchKey: 'x' });
    assert.equal(res.jsonBody.gate, 'retrieval-override');
    assert.equal(res.jsonBody.kbUsed, true, '救回后缓存材料必须进入主流程');
    assert.ok(lastAskQuestion.includes('臣以险衅'));
    assert.equal(searchCalls, 1);
  });

  it('时效无《》＋判否 → 仍拒答且零次补查', async () => {
    classifyResult = '否';
    searchImpl = async () => STRONG_TITLE;
    const res = await callAsk({ question: '今年天气怎么样' });
    assert.equal(res.jsonBody.gate, 'refused');
    assert.equal(res.jsonBody.answer, realProviders.REFUSAL_ANSWER);
    assert.equal(searchCalls, 0, '无《》不补查');
  });

  it('弱命中（距离 0.7，材料含标题）→ 仍拒答', async () => {
    classifyResult = '否';
    searchImpl = async () => ({ ...STRONG_TITLE, topDistance: 0.7 });
    const res = await callAsk({ question: TIME_TITLE_Q });
    assert.equal(res.jsonBody.gate, 'refused');
    assert.equal(searchCalls, 1, '补查跑了但未达覆写条件');
  });

  it('空材料（context 空、无 FAQ、距离强）→ 仍拒答', async () => {
    classifyResult = '否';
    searchImpl = async () => ({ context: '', refs: [], faq: null, topDistance: 0.4 });
    const res = await callAsk({ question: TIME_TITLE_Q });
    assert.equal(res.jsonBody.gate, 'refused');
  });

  it('null 距离（材料含标题、无 FAQ）→ 仍拒答', async () => {
    classifyResult = '否';
    searchImpl = async () => ({ ...STRONG_TITLE, topDistance: null });
    const res = await callAsk({ question: TIME_TITLE_Q });
    assert.equal(res.jsonBody.gate, 'refused');
  });

  it('补查检索异常 → 维持拒答，不落 failed-open', async () => {
    classifyResult = '否';
    searchImpl = async () => { throw new Error('embedding 挂了'); };
    const res = await callAsk({ question: TIME_TITLE_Q });
    assert.equal(res.jsonBody.gate, 'refused');
    assert.equal(res.jsonBody.answer, realProviders.REFUSAL_ANSWER);
  });

  it('《三体》标题与材料不符但距离强 → 仍拒答', async () => {
    classifyResult = '否';
    searchImpl = async () => STRONG_TITLE;
    const res = await callAsk({ question: '今年《三体》里叶文洁今年多大了' });
    assert.equal(res.jsonBody.gate, 'refused');
    assert.equal(searchCalls, 1);
  });

  it('给天气题套《》→ 材料确认不了标题，仍拒答', async () => {
    classifyResult = '否';
    searchImpl = async () => ({ context: '集合的定义与表示方法。', refs: [REF], faq: null, topDistance: 0.4 });
    const res = await callAsk({ question: '今天《天气预报》怎么样' });
    assert.equal(res.jsonBody.gate, 'refused');
  });

  it('非时效题检索已先行、判否后不补查（只查首查一次）', async () => {
    classifyResult = '否';
    searchImpl = async () => ({ context: '', refs: [], faq: null, topDistance: 0.9 });
    const res = await callAsk({ question: '《三体》讲了什么故事' });
    assert.equal(res.jsonBody.gate, 'refused');
    assert.equal(searchCalls, 1, '检索没被时效跳过时不触发补查');
  });
});

describe('修复 1：FAQ 主题一致性门', () => {
  const { decideFaqAdoption, checkFaqTopicGate } = realKb;
  const row = (question, distance) => ({ question, answer: '标准答案。', distance });

  it('e14 盖斯定律对“分离定律”FAQ（距离 0.2518）拒绝，记主题不符', () => {
    const r = decideFaqAdoption('盖斯定律的内容是什么？', [row('分离定律的内容是什么？', 0.2518)]);
    assert.equal(r.faq, null);
    assert.equal(r.faqGate, 'faq-topic-mismatch');
  });

  it('孟德尔分离定律改述对“分离定律”FAQ 放行（核心词包含）', () => {
    const r = decideFaqAdoption('孟德尔分离定律是什么', [row('分离定律的内容是什么？', 0.2)]);
    assert.ok(r.faq);
    assert.equal(r.faqGate, null);
  });

  it('语序改述放行：集合的表示方法有哪些 ↔ 集合有哪些表示方法（离线实测距离 0.038）', () => {
    const r = decideFaqAdoption('集合的表示方法有哪些', [row('集合有哪些表示方法？', 0.0375)]);
    assert.ok(r.faq);
    assert.equal(r.faqGate, null);
  });

  it('逐字相同放行', () => {
    const r = decideFaqAdoption('分离定律的内容是什么？', [row('分离定律的内容是什么？', 0.01)]);
    assert.ok(r.faq);
  });

  it('核心词互不包含但 2-gram Jaccard ≥ 0.5 放行', () => {
    // 函数单调性 vs 函数单调区间：共享 函数/数单/单调，Jaccard=3/6=0.5
    assert.equal(checkFaqTopicGate('函数单调性', '函数单调区间').allowed, true);
  });

  it('空核心拒绝（防 includes 空串恒真），问题侧与 FAQ 侧都算', () => {
    assert.deepEqual(
      decideFaqAdoption('是什么？', [row('集合的定义是什么', 0.1)]),
      { faq: null, faqGate: 'faq-topic-empty-core' },
    );
    assert.equal(checkFaqTopicGate('集合的定义是什么', '是什么？').reason, 'faq-topic-empty-core');
  });

  it('有丝/无丝限定冲突拒绝（相似度恰 0.5 也不能放行）', () => {
    const r = decideFaqAdoption('有丝分裂的过程是什么', [row('无丝分裂的过程是什么', 0.1)]);
    assert.equal(r.faq, null);
    assert.equal(r.faqGate, 'faq-topic-qualifier-conflict');
  });

  it('热力学第一/第二定律限定冲突拒绝；限定一方有一方无也拒绝', () => {
    assert.equal(
      decideFaqAdoption('热力学第一定律的内容是什么', [row('热力学第二定律的内容是什么', 0.1)]).faqGate,
      'faq-topic-qualifier-conflict',
    );
    assert.equal(
      decideFaqAdoption('热力学定律的内容是什么', [row('热力学第一定律的内容是什么', 0.1)]).faqGate,
      'faq-topic-qualifier-conflict',
    );
  });

  it('必修/选修/选择性必修限定冲突拒绝（选择性必修不误读成必修）', () => {
    assert.equal(checkFaqTopicGate('语文必修上册的课文', '语文选修上册的课文').allowed, false);
    assert.equal(checkFaqTopicGate('语文选择性必修下册的课文', '语文必修下册的课文').allowed, false);
    assert.equal(checkFaqTopicGate('语文选择性必修下册的课文', '语文选择性必修下册的课文目录').allowed, true);
  });

  it('首名被主题门拒绝后不挑第 2 名', () => {
    const r = decideFaqAdoption('盖斯定律的内容是什么？', [
      row('分离定律的内容是什么？', 0.2518),
      row('盖斯定律的内容是什么？', 0.28),
    ]);
    assert.equal(r.faq, null);
    assert.equal(r.faqGate, 'faq-topic-mismatch');
  });
});

describe('修复 2：关键词 gram 剥套话＋独占门槛缩放', () => {
  const { filterKeywordOnlyBlocks } = realKb;
  const block = (text, page = 1) => ({ book: '化学选择性必修一', page_start: page, page_end: page, text });

  it('剥套话后盖斯定律只剩 3 个 gram（与 FAQ 门同一规范化）', () => {
    assert.equal(normalizeQuestionCore('盖斯定律的内容是什么？'), '盖斯定律');
    assert.deepEqual(realDao.extractKeywordGrams('盖斯定律的内容是什么？'), ['盖斯', '斯定', '定律']);
    assert.equal(normalizeQuestionCore('细胞膜怎么构成'), '细胞膜');
    assert.equal(normalizeQuestionCore('盖斯定律的内容是什么呢？'), '盖斯定律');
  });

  it('只剥句尾：句中的“是什么”不动', () => {
    assert.equal(normalizeQuestionCore('是什么原因导致盖斯定律成立'), '是什么原因导致盖斯定律成立');
  });

  it('0/1 gram：关键词独占块全拒，向量路块不受影响', () => {
    const vec = block('向量路块正文', 9);
    assert.deepEqual(filterKeywordOnlyBlocks([block('盖斯定律正文')], [], []), []);
    assert.deepEqual(filterKeywordOnlyBlocks([block('盖斯定律正文')], [], ['盖斯']), []);
    assert.deepEqual(filterKeywordOnlyBlocks([vec], [vec], []), [vec]);
  });

  it('2 gram 须全中、3 gram 须全中（盖斯定义块进得来）', () => {
    assert.equal(filterKeywordOnlyBlocks([block('细胞膜的结构')], [], ['细胞', '胞膜']).length, 1);
    assert.equal(filterKeywordOnlyBlocks([block('细胞的结构')], [], ['细胞', '胞膜']).length, 0);
    const grams = realDao.extractKeywordGrams('盖斯定律的内容是什么？');
    assert.equal(filterKeywordOnlyBlocks([block('盖斯定律：化学反应的反应热只与始态和终态有关')], [], grams).length, 1);
    assert.equal(filterKeywordOnlyBlocks([block('盖斯的生平与定律无关')], [], grams).length, 0, '只中 2/3 不放行');
  });

  it('4 gram 须中 4，5 gram 以上封顶中 4', () => {
    const g4 = ['盖斯', '斯定', '定律', '反应'];
    assert.equal(filterKeywordOnlyBlocks([block('盖斯定律与反应热')], [], g4).length, 1);
    assert.equal(filterKeywordOnlyBlocks([block('盖斯定律正文')], [], g4).length, 0);
    const g6 = [...g4, '应热', '热只'];
    assert.equal(filterKeywordOnlyBlocks([block('盖斯定律与反应')], [], g6).length, 1, '中 4/6 达封顶门槛');
  });

  it('全通用 gram 命中的块仍拒绝；混一个非通用 gram 才放行', () => {
    const generic = ['什么', '怎么', '多少', '公式'];
    assert.equal(filterKeywordOnlyBlocks([block('什么怎么多少公式都有')], [], generic).length, 0);
    assert.equal(filterKeywordOnlyBlocks([block('盖斯什么怎么多少')], [], ['盖斯', '什么', '怎么', '多少']).length, 1);
  });
});
