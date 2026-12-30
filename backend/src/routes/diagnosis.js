// 知识点诊断（2026-12-18 新增，纯新增层，不碰问答/检索/护栏流程）
// GET  /api/diagnosis/subjects  学科×书 点数/题数
// POST /api/diagnosis/start     {subject, book?} 随机抽 12 题（同点最多 1 题，不泄答案）
// POST /api/diagnosis/submit    {subject, book?, answers:[{questionId, answer}]} 服务端判分+写记录
// GET  /api/diagnosis/history   当前账号最近 10 条记录摘要
// 鉴权走 app.js 全局站点门+账号中间件，账号 ID 在 req.profileId。
const express = require('express');
const dao = require('../db/dao');
const { ah, need } = require('./helpers');
const { compareSubjects } = require('../subjectOrder');

const router = express.Router();

const QUIZ_SIZE = 12;
const MAIN_DIFFICULTIES = ['basic', 'standard'];

// ---------- 判分小工具（纯函数，测试直接验） ----------

// 全角转半角：０-９Ａ-Ｚａ-ｚ．－＋／％：；，（）等统一到半角，
// 全角空格变普通空格；数学负号 −、乘号 × 归一。
function toHalfWidth(s) {
  return String(s == null ? '' : s)
    .replace(/[\uFF01-\uFF5E]/g, (ch) => String.fromCharCode(ch.charCodeAt(0) - 0xFEE0))
    .replace(/\u3000/g, ' ')
    .replace(/\u2212/g, '-')
    .replace(/\u00D7/g, 'x');
}

// 文本规范化：半角、去所有空白、去掉结尾句号。保留大小写——
// 数学/化学里 x 与 X、CO 与 Co 是不同答案，不能统一小写（GPT 审稿 P2）。
function normalizeText(s) {
  return toHalfWidth(s).replace(/\s+/g, '').replace(/[。.]+$/, '');
}

// 把一串答案解析成数值：支持整数/小数/科学计数/分数 a/b/百分数 50%。
// 解析不了返回 null（调用方回退到文本比对）。
function parseNumeric(s) {
  let t = toHalfWidth(s).replace(/\s+/g, '');
  if (!t) return null;
  let scale = 1;
  if (t.endsWith('%')) { scale = 0.01; t = t.slice(0, -1); }
  const frac = t.match(/^([+-]?\d+(?:\.\d+)?)\/([+-]?\d+(?:\.\d+)?)$/);
  if (frac) {
    const num = Number(frac[1]);
    const den = Number(frac[2]);
    // 超长数字会溢出成 Infinity，必须挡掉，否则 Infinity<=Infinity 把错答判对（GPT 审稿 P2）
    if (!Number.isFinite(num) || !Number.isFinite(den) || den === 0) return null;
    const v = (num / den) * scale;
    return Number.isFinite(v) ? v : null;
  }
  if (!/^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/.test(t)) return null;
  const n = Number(t);
  return Number.isFinite(n) ? n * scale : null;
}

function numericEqual(a, b) {
  const na = parseNumeric(a);
  const nb = parseNumeric(b);
  if (na === null || nb === null) return null; // 有一边不是纯数值，交给文本比对
  if (!Number.isFinite(na) || !Number.isFinite(nb)) return false;
  return Math.abs(na - nb) <= 1e-9 * Math.max(1, Math.abs(na), Math.abs(nb));
}

// numeric 题判分：先按分隔符拆多值（如 "1;2"、"1、2"），逐个比，顺序不敏感；
// 数值等价（3.0=3、1/2=0.5、50%=0.5）算对，非数值回退规范化文本比对。
function judgeNumeric(given, expected) {
  const split = (s) => toHalfWidth(s).split(/[;；,，、]/).map((x) => x.trim()).filter(Boolean);
  const g = split(given);
  const e = split(expected);
  if (!g.length || g.length !== e.length) return false;
  const used = new Array(e.length).fill(false);
  for (const gv of g) {
    let hit = -1;
    for (let i = 0; i < e.length; i++) {
      if (used[i]) continue;
      const ne = numericEqual(gv, e[i]);
      if (ne === true || (ne === null && normalizeText(gv) === normalizeText(e[i]))) { hit = i; break; }
    }
    if (hit < 0) return false;
    used[hit] = true;
  }
  return true;
}

// choices jsonb 归一成 [{key, text}]：兼容 [{key,text}] / ["选项…"] / {A:"…"} 三种存法
function normalizeChoices(choices) {
  if (!choices) return null;
  if (Array.isArray(choices)) {
    return choices.map((c, i) => {
      if (c && typeof c === 'object') {
        return { key: String(c.key || c.label || String.fromCharCode(65 + i)), text: String(c.text ?? c.content ?? c.value ?? '') };
      }
      return { key: String.fromCharCode(65 + i), text: String(c) };
    });
  }
  if (typeof choices === 'object') {
    return Object.entries(choices).map(([key, text]) => ({ key: String(key), text: String(text) }));
  }
  return null;
}

// choice 题判分：前端传选项 key（A/B/C…）。
// 标准答案可能是 key，也可能是选项原文——两种都认。
// key 比较大小写不敏感；选项原文比较保留大小写（x 与 X 是不同选项，GPT 审稿 P2）。
function judgeChoice(given, expected, choices) {
  const g = normalizeText(given);
  const e = normalizeText(expected);
  if (!g || !e) return false;
  const list = normalizeChoices(choices) || [];
  const byKey = (v) => list.find((c) => normalizeText(c.key).toUpperCase() === v.toUpperCase());
  const gHit = byKey(g);
  const eHit = byKey(e);
  if (gHit && eHit) {
    return normalizeText(gHit.key).toUpperCase() === normalizeText(eHit.key).toUpperCase();
  }
  if (gHit) return normalizeText(gHit.text) === e; // 标准答案存的是选项原文
  if (eHit) return g === normalizeText(eHit.text); // 作答传的是选项原文
  // 无选项表时，单字母按 key 比（大小写不敏感），其余按原文比
  if (/^[A-Za-z]$/.test(g) && /^[A-Za-z]$/.test(e)) return g.toUpperCase() === e.toUpperCase();
  return g === e;
}

function judgeAnswer(type, given, expected, choices) {
  if (given == null || String(given).trim() === '') return false;
  return type === 'choice'
    ? judgeChoice(given, expected, choices)
    : judgeNumeric(given, expected);
}

// ---------- 路由 ----------

router.get('/subjects', ah(async (req, res) => {
  const rows = await dao.diagSubjectStats();
  const bySubject = new Map();
  for (const r of rows) {
    if (!bySubject.has(r.subject)) bySubject.set(r.subject, { subject: r.subject, books: [] });
    bySubject.get(r.subject).books.push({ book: r.book, points: r.points, questions: r.questions });
  }
  // 全站统一学科顺序（语文、数学、英语、物理、化学、生物…），
  // 不按数据库 ORDER BY subject 的码点/拼音序返回。
  res.json([...bySubject.values()].sort((a, b) => compareSubjects(a.subject, b.subject)));
}));

router.post('/start', ah(async (req, res) => {
  const subject = String((req.body && req.body.subject) || '').trim();
  const book = req.body && req.body.book ? String(req.body.book).trim() : null;
  if (need(res, subject, 'subject 必填')) return;
  // 先从 basic/standard 抽满 12 个不同知识点，不够再用其他难度补齐（仍同点最多 1 题）
  let picked = await dao.diagPickQuestions(subject, book, QUIZ_SIZE, MAIN_DIFFICULTIES);
  if (picked.length < QUIZ_SIZE) {
    const seenPoints = new Set(picked.map((q) => q.point_id));
    const extra = await dao.diagPickQuestions(subject, book, QUIZ_SIZE, null);
    for (const q of extra) {
      if (picked.length >= QUIZ_SIZE) break;
      if (seenPoints.has(q.point_id)) continue;
      seenPoints.add(q.point_id);
      picked.push(q);
    }
  }
  if (!picked.length) return res.status(404).json({ error: '该学科暂无诊断题' });
  res.json({
    subject,
    book,
    questions: picked.map((q) => ({
      questionId: q.question_id,
      pointId: q.point_id,
      pointName: q.point_name,
      type: q.type,
      prompt: q.prompt,
      choices: normalizeChoices(q.choices),
    })),
  });
}));

router.post('/submit', ah(async (req, res) => {
  const subject = String((req.body && req.body.subject) || '').trim();
  const book = req.body && req.body.book ? String(req.body.book).trim() : null;
  const answers = req.body && req.body.answers;
  if (need(res, subject, 'subject 必填')) return;
  if (need(res, Array.isArray(answers) && answers.length > 0, 'answers 必填')) return;
  if (answers.length > 50) return res.status(400).json({ error: '一次诊断最多提交 50 题' });

  // 同一题重复提交只认第一次；没答的（空答案）也算答错，照常判
  const givenById = new Map();
  for (const a of answers) {
    if (!a || a.questionId == null) continue;
    const id = String(a.questionId);
    if (!givenById.has(id)) givenById.set(id, a.answer == null ? '' : String(a.answer));
  }
  if (!givenById.size) return res.status(400).json({ error: 'answers 必填' });

  const rows = await dao.diagQuestionsByIds([...givenById.keys()]);
  // 题目必须全部存在且属于所选学科/范围，否则整次拒绝、不写记录
  // （防把别科题目记成本科诊断、不存在的题静默缩分母，GPT 审稿 P2）
  if (rows.length !== givenById.size) {
    return res.status(400).json({ error: '题目不存在，请重新开始诊断' });
  }
  if (rows.some((r) => r.subject !== subject || (book && r.book !== book))) {
    return res.status(400).json({ error: '题目与所选学科/范围不一致，请重新开始诊断' });
  }
  const rowById = new Map(rows.map((r) => [String(r.question_id), r]));

  const results = [];
  const weakByPoint = new Map();
  let correct = 0;
  for (const [questionId, given] of givenById) {
    const q = rowById.get(questionId);
    if (!q) continue; // 查不到的题不计入总数
    const ok = judgeAnswer(q.type, given, q.answer, q.choices);
    if (ok) correct += 1;
    results.push({
      questionId: q.question_id,
      correct: ok,
      correctAnswer: q.answer,
      explanation: q.explanation || '',
      pointId: q.point_id,
      pointName: q.point_name,
    });
    if (!ok && !weakByPoint.has(q.point_id)) {
      weakByPoint.set(q.point_id, {
        pointId: q.point_id,
        name: q.point_name,
        book: q.book,
        chapter: q.chapter,
        page: q.page == null ? null : q.page,
        prerequisites: [],
      });
    }
  }

  // 薄弱点先修追溯一层
  if (weakByPoint.size) {
    const prereqs = await dao.diagPrerequisites([...weakByPoint.keys()]);
    for (const p of prereqs) {
      const weak = weakByPoint.get(p.point_id);
      if (weak) {
        weak.prerequisites.push({
          pointId: p.prerequisite_id,
          name: p.name,
          book: p.book,
          page: p.page == null ? null : p.page,
        });
      }
    }
  }
  const weakPoints = [...weakByPoint.values()];
  const total = results.length;

  await dao.diagInsertRecord({
    accountId: Number(req.profileId),
    subject,
    book,
    total,
    correct,
    detail: results,
    weakPoints,
  });

  res.json({ total, correct, results, weakPoints });
}));

router.get('/history', ah(async (req, res) => {
  const rows = await dao.diagHistory(Number(req.profileId), 10);
  res.json(rows.map((r) => ({
    id: r.id,
    subject: r.subject,
    book: r.book,
    total: r.total,
    correct: r.correct,
    weakPointNames: Array.isArray(r.weak_points)
      ? r.weak_points.map((w) => w && w.name).filter(Boolean)
      : [],
    createdAt: r.created_at,
  })));
}));

module.exports = router;
// 纯函数挂出来给测试直接验（照 siteAuth 的 _test 惯例）
module.exports._test = { toHalfWidth, normalizeText, parseNumeric, judgeNumeric, judgeChoice, judgeAnswer, normalizeChoices };
