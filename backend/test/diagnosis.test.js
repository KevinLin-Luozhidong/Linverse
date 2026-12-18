// 知识点诊断路由测试（2026-12-18 新增）：桩 dao 调真实 handler，不碰数据库。
// 覆盖：抽题不泄答案/同点最多 1 题/难度优先、choice 与 numeric 判分、
// 薄弱点+先修一层、记录写入账号、历史摘要。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}

// 桩题库：数学 15 个点各 1 题（p1..p15），前 10 题 basic/standard，后 5 题 advanced
const QUESTIONS = [];
for (let i = 1; i <= 15; i++) {
  QUESTIONS.push({
    question_id: `q${i}`,
    point_id: `p${i}`,
    point_name: `知识点${i}`,
    type: i % 2 ? 'choice' : 'numeric',
    prompt: `题面${i}`,
    choices: i % 2 ? [{ key: 'A', text: '甲' }, { key: 'B', text: '乙' }] : null,
    difficulty: i <= 10 ? (i % 2 ? 'basic' : 'standard') : 'advanced',
    answer: i % 2 ? 'B' : '3.0',
    explanation: `解析${i}`,
    subject: '数学',
    book: '人教A版高中数学必修第一册',
    chapter: '第一章 集合与常用逻辑用语',
    page: i === 3 ? null : i * 2, // p3 模拟待核点（页码为空）
  });
}

const inserted = [];
stubModule(require.resolve('../src/db/dao.js'), {
  diagSubjectStats: async () => [
    { subject: '数学', book: '人教A版高中数学必修第一册', points: 78, questions: 312 },
    { subject: '数学', book: '人教A版高中数学必修第二册', points: 60, questions: 240 },
    { subject: '物理', book: '人教版高中物理必修第一册', points: 40, questions: 160 },
  ],
  // 桩抽题：按难度过滤后顺序取（真实 SQL 是随机+同点去重，这里只验路由的补齐逻辑）
  diagPickQuestions: async (subject, book, limit, difficulties) =>
    QUESTIONS
      .filter((q) => !difficulties || difficulties.includes(q.difficulty))
      .slice(0, limit)
      .map(({ question_id, point_id, point_name, type, prompt, choices, difficulty }) =>
        ({ question_id, point_id, point_name, type, prompt, choices, difficulty })),
  diagQuestionsByIds: async (ids) => QUESTIONS.filter((q) => ids.includes(q.question_id)),
  diagPrerequisites: async (pointIds) =>
    pointIds.includes('p1')
      ? [{ point_id: 'p1', prerequisite_id: 'p0', name: '集合的概念', book: '人教A版高中数学必修第一册', page: 2 }]
      : [],
  diagInsertRecord: async (rec) => { inserted.push(rec); return { id: 1, created_at: '2026-12-18T00:00:00Z' }; },
  diagHistory: async (accountId, limit) => {
    assert.equal(accountId, 36);
    assert.equal(limit, 10);
    return [{
      id: 1, subject: '数学', book: null, total: 12, correct: 9,
      weak_points: [{ pointId: 'p1', name: '知识点1' }, { pointId: 'p3', name: '知识点3' }],
      created_at: '2026-12-18T00:00:00Z',
    }];
  },
});

const router = require('../src/routes/diagnosis.js');
const { judgeNumeric, judgeChoice, normalizeChoices } = router._test;

function handler(method, path) {
  const layer = router.stack.find((l) => l.route && l.route.path === path && l.route.methods[method]);
  assert.ok(layer, `找不到 ${method} ${path}`);
  return layer.route.stack[0].handle;
}
function mockRes() {
  return {
    statusCode: 200, jsonBody: null,
    status(c) { this.statusCode = c; return this; },
    json(b) { this.jsonBody = b; return this; },
  };
}
async function call(method, path, req) {
  const res = mockRes();
  let err = null;
  await handler(method, path)({ profileId: '36', body: {}, query: {}, ...req }, res, (e) => { err = e; });
  assert.equal(err, null, err && err.message);
  return res;
}

describe('诊断 subjects', () => {
  it('按学科分组、带每本书点数题数', async () => {
    const res = await call('get', '/subjects', {});
    assert.equal(res.jsonBody.length, 2);
    assert.equal(res.jsonBody[0].subject, '数学');
    assert.equal(res.jsonBody[0].books.length, 2);
    assert.equal(res.jsonBody[0].books[0].points, 78);
  });
});

describe('诊断 start 抽题', () => {
  it('抽满 12 题、同点最多 1 题、basic/standard 优先补齐、不泄答案解析', async () => {
    const res = await call('post', '/start', { body: { subject: '数学' } });
    const qs = res.jsonBody.questions;
    assert.equal(qs.length, 12);
    assert.equal(new Set(qs.map((q) => q.pointId)).size, 12);
    // 前 10 题是 basic/standard，补 2 题 advanced
    assert.deepEqual(qs.slice(0, 10).map((q) => q.questionId),
      ['q1', 'q2', 'q3', 'q4', 'q5', 'q6', 'q7', 'q8', 'q9', 'q10']);
    for (const q of qs) {
      assert.ok(!('answer' in q) && !('correctAnswer' in q) && !('explanation' in q), '抽题泄了答案');
      assert.ok(q.questionId && q.pointId && q.pointName && q.prompt);
    }
    assert.deepEqual(qs[0].choices, [{ key: 'A', text: '甲' }, { key: 'B', text: '乙' }]);
    assert.equal(qs[1].choices, null);
  });
  it('缺 subject 报 400', async () => {
    const res = await call('post', '/start', { body: {} });
    assert.equal(res.statusCode, 400);
  });
});

describe('诊断判分纯函数', () => {
  it('numeric：数值等价/全半角/空格/分数/百分数/多值', () => {
    assert.equal(judgeNumeric('3', '3.0'), true);
    assert.equal(judgeNumeric(' ３．０ ', '3'), true);
    assert.equal(judgeNumeric('1/2', '0.5'), true);
    assert.equal(judgeNumeric('50%', '0.5'), true);
    assert.equal(judgeNumeric('-2', '－２'), true);
    assert.equal(judgeNumeric('2;1', '1,2'), true);
    assert.equal(judgeNumeric('4', '3'), false);
    assert.equal(judgeNumeric('', '3'), false);
    assert.equal(judgeNumeric('x=3', 'x = 3'), true);
    // 超长数字溢出 Infinity 不能把错答判对（GPT 审稿 P2 反例）
    assert.equal(judgeNumeric('9'.repeat(309) + '/1', '3'), false);
    assert.equal(judgeNumeric('9'.repeat(309), '3'), false);
    // 文本回退保留大小写：CO 与 Co 不同
    assert.equal(judgeNumeric('CO', 'Co'), false);
  });
  it('choice：比 key 大小写不敏感，答案存原文也认', () => {
    const choices = [{ key: 'A', text: '甲' }, { key: 'B', text: '乙' }];
    assert.equal(judgeChoice('b', 'B', choices), true);
    assert.equal(judgeChoice('B', '乙', choices), true);
    assert.equal(judgeChoice('A', 'B', choices), false);
    assert.equal(judgeChoice('', 'B', choices), false);
    // 选项原文只差大小写时是不同选项，不能判对（GPT 审稿 P2 反例）
    const caseChoices = [{ key: 'A', text: 'x' }, { key: 'B', text: 'X' }];
    assert.equal(judgeChoice('A', 'B', caseChoices), false);
    assert.equal(judgeChoice('B', 'X', caseChoices), true);
    assert.equal(judgeChoice('A', 'X', caseChoices), false);
  });
  it('choices 三种存法归一', () => {
    assert.deepEqual(normalizeChoices(['甲', '乙']),
      [{ key: 'A', text: '甲' }, { key: 'B', text: '乙' }]);
    assert.deepEqual(normalizeChoices({ A: '甲' }), [{ key: 'A', text: '甲' }]);
    assert.equal(normalizeChoices(null), null);
  });
});

describe('诊断 submit 判分+薄弱点+记录', () => {
  it('判分、薄弱点带书/章/页+先修一层、记录写当前账号', async () => {
    inserted.length = 0;
    const res = await call('post', '/submit', {
      body: {
        subject: '数学',
        answers: [
          { questionId: 'q1', answer: 'A' },   // choice 答错 → 薄弱点 p1（有先修）
          { questionId: 'q2', answer: '3' },   // numeric 3 = 3.0 答对
          { questionId: 'q3', answer: 'B' },   // 答对
          { questionId: 'q4', answer: '' },    // 没答算错 → 薄弱点 p4
        ],
      },
    });
    const b = res.jsonBody;
    assert.equal(b.total, 4);
    assert.equal(b.correct, 2);
    const r1 = b.results.find((r) => r.questionId === 'q1');
    assert.equal(r1.correct, false);
    assert.equal(r1.correctAnswer, 'B');
    assert.equal(r1.explanation, '解析1');
    assert.equal(b.weakPoints.length, 2);
    const w1 = b.weakPoints.find((w) => w.pointId === 'p1');
    assert.equal(w1.name, '知识点1');
    assert.equal(w1.book, '人教A版高中数学必修第一册');
    assert.equal(w1.page, 2);
    assert.deepEqual(w1.prerequisites,
      [{ pointId: 'p0', name: '集合的概念', book: '人教A版高中数学必修第一册', page: 2 }]);
    // 记录写入：账号取登录账号、得分与薄弱点齐全
    assert.equal(inserted.length, 1);
    assert.equal(inserted[0].accountId, 36);
    assert.equal(inserted[0].total, 4);
    assert.equal(inserted[0].correct, 2);
    assert.equal(inserted[0].weakPoints.length, 2);
    assert.equal(inserted[0].detail.length, 4);
  });
  it('待核点页码为 null 原样返回（前端据此藏 PDF 按钮）', async () => {
    const res = await call('post', '/submit', {
      body: { subject: '数学', answers: [{ questionId: 'q3', answer: 'A' }] },
    });
    assert.equal(res.jsonBody.weakPoints[0].page, null);
  });
  it('answers 为空报 400', async () => {
    const res = await call('post', '/submit', { body: { subject: '数学', answers: [] } });
    assert.equal(res.statusCode, 400);
  });
  it('题目学科与请求不一致报 400 且不写记录（GPT 审稿 P2）', async () => {
    inserted.length = 0;
    const res = await call('post', '/submit', {
      body: { subject: '物理', answers: [{ questionId: 'q1', answer: 'B' }] },
    });
    assert.equal(res.statusCode, 400);
    assert.equal(inserted.length, 0);
  });
  it('混入不存在的题目报 400 且不写记录（GPT 审稿 P2）', async () => {
    inserted.length = 0;
    const res = await call('post', '/submit', {
      body: {
        subject: '数学',
        answers: [
          { questionId: 'q1', answer: 'B' },
          { questionId: 'nope', answer: 'B' },
        ],
      },
    });
    assert.equal(res.statusCode, 400);
    assert.equal(inserted.length, 0);
  });
});

describe('诊断 history', () => {
  it('最近记录摘要带薄弱点名', async () => {
    const res = await call('get', '/history', {});
    assert.equal(res.jsonBody.length, 1);
    assert.equal(res.jsonBody[0].correct, 9);
    assert.deepEqual(res.jsonBody[0].weakPointNames, ['知识点1', '知识点3']);
  });
});
