// Round-6: Workers fallback for reps whose main line went abnormal.
// Rebuilds the same finalQuestion (real retrieval + real prompt builders),
// calls askWorkersAI, then production-faithful validate + verify.
const { spawnSync } = require('node:child_process');
process.env.ZHIPU_API_KEY = 'diag-stub-via-connector';
const PROBES = {
  q5: 'read 的过去式和过去分词是什么',
  q7: '元素周期表里 106 号以后的格子有没有写价层电子排布',
  q9: '硫酸钡溶于水吗',
  q10: '沁园春长沙是哪一课',
};
const probeKey = process.argv[2];
const question = PROBES[probeKey];
if (!question) { console.error('unknown probe', probeKey); process.exit(2); }
function sbQuery(sql) {
  const r = spawnSync('python3', ['/home/hatch/workspace/custom-connectors/custom.supabase/bin/supabase-api.py', 'query', '--ref', 'clkkyhcrinquyqczedqf'],
    { input: sql, encoding: 'utf-8', maxBuffer: 64 * 1024 * 1024 });
  if (r.status !== 0) throw new Error('supabase query failed: ' + (r.stderr || r.stdout || '').slice(0, 300));
  return JSON.parse(r.stdout.split('\n').slice(1).join('\n'));
}
const qlit = (s) => "'" + String(s).replace(/'/g, "''") + "'";
const stubDaoPath = require.resolve('/home/hatch/workspace/linverse/backend/src/db/dao.js');
function extractKeywordGrams(q) {
  const t = String(q || '').replace(/[^\u4e00-\u9fa5a-zA-Z0-9]/g, '');
  const grams = []; const seen = new Set();
  for (let i = 0; i + 1 < t.length && grams.length < 20; i++) {
    const g = t.slice(i, i + 2);
    if (!seen.has(g)) { seen.add(g); grams.push(g); }
  }
  return grams;
}
require.cache[stubDaoPath] = { id: stubDaoPath, filename: stubDaoPath, loaded: true,
  exports: { extractKeywordGrams,
    kbSearch: async (embedding, topK = 5) => {
      const vec = '[' + embedding.join(',') + ']';
      return sbQuery(`SELECT book, chapter, section, page_start, page_end, text, (embedding <=> '${vec}'::vector) AS distance FROM kb_chunks ORDER BY distance ASC LIMIT ${Math.min(topK, 20)}`);
    },
    kbKeywordSearch: async (q, limit = 9) => {
      const grams = extractKeywordGrams(q);
      if (!grams.length) return [];
      const where = grams.map((g) => `text ILIKE ${qlit('%' + g + '%')}`).join(' OR ');
      const score = grams.map((g) => `(CASE WHEN text ILIKE ${qlit('%' + g + '%')} THEN 1 ELSE 0 END)`).join(' + ');
      return sbQuery(`SELECT book, chapter, section, page_start, page_end, text, (${score}) AS hits FROM kb_chunks WHERE (${where}) ORDER BY hits DESC, id ASC LIMIT ${Math.min(Math.max(limit, 1), 20)}`);
    },
    kbFaqSearch: async (embedding, _pid, limit = 1) => {
      const vec = '[' + embedding.join(',') + ']';
      const n = Number.isInteger(limit) && limit > 0 ? Math.min(limit, 5) : 1;
      return sbQuery(`SELECT book, chapter, question, answer, page_start, page_end, (embedding <=> '${vec}'::vector) AS distance FROM kb_faq ORDER BY distance ASC LIMIT ${n}`);
    },
  },
};
const origFetch = global.fetch;
global.fetch = async (url, opts) => {
  const u = String(url);
  if (u.includes('open.bigmodel.cn/api/paas/v4/embeddings')) {
    const body = JSON.parse(opts.body);
    const r = spawnSync('python3', ['/tmp/diag5-zhipu.py'], { input: JSON.stringify({ kind: 'embed', input: body.input }), encoding: 'utf-8', maxBuffer: 64 * 1024 * 1024 });
    const j = JSON.parse(r.stdout);
    if (!j.ok) throw new Error('embedding failed: ' + JSON.stringify(j).slice(0, 300));
    return { ok: true, status: 200, json: async () => ({ data: [{ embedding: j.embedding }] }) };
  }
  return origFetch(url, opts);
};
const kb = require('/home/hatch/workspace/linverse/backend/src/routes/kb.js');
const { buildFinalQuestion, verifyCitations, buildProofGuidance } = require('/home/hatch/workspace/linverse/backend/src/routes/ai')._test;
const { _test } = require('/home/hatch/workspace/linverse/backend/src/ai/providers.js');
(async () => {
  const kbResult = await kb.searchKbContext(question, 5, null);
  const finalQ = buildFinalQuestion(question, kbResult.faq, kbResult.context);
  const proof = buildProofGuidance(question, '', kbResult.refs);
  const userMsg = finalQ + (proof ? '\n\n' + proof : '');
  console.log(JSON.stringify({ probe: probeKey, question, topDistance: kbResult.topDistance,
    refs: kbResult.refs.map((r) => ({ sourceNo: r.sourceNo, book: r.book, pages: `${r.page_start}-${r.page_end}` })) }));
  const w = await _test.askWorkersAI({ question: userMsg, historyMsgs: [], diagrams: _test.shouldInjectDiagramProtocol(question, []) });
  console.log('--- WORKERS RAW ---');
  console.log(w.text);
  console.log('--- END WORKERS RAW ---');
  const echoContext = { question, topicQuestion: '', faqQuestion: kbResult.faq ? kbResult.faq.question : '', faqAnswer: kbResult.faq ? kbResult.faq.answer : '' };
  let finalAnswer = w.text; let abnormal = false;
  try {
    finalAnswer = await _test.validateFinalAnswer(w.text, w.finishReason, { echoContext, sentSources: kbResult.sentSources });
  } catch (e) { abnormal = true; console.log(JSON.stringify({ workersAbnormal: true, error: String(e && e.message || e) })); }
  if (!abnormal) {
    const cit = verifyCitations(finalAnswer, kbResult.refs, { question, sentSources: kbResult.sentSources });
    console.log(JSON.stringify({ workersAbnormal: false, finalChars: finalAnswer.length,
      hasMarker: /【教材来源/.test(finalAnswer),
      verifiedSourceNos: cit.verified.map((v) => v.sourceNo), status: cit.status }, null, 1));
    console.log('--- WORKERS FINAL ---');
    console.log(finalAnswer);
  }
})().catch((e) => { console.error('FALLBACK ERROR:', e); process.exit(1); });
