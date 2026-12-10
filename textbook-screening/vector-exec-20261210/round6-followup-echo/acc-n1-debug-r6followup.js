// Round-6 follow-up (Form C echo fix): N1 acceptance, 3 fresh sessions.
// Real /ask route handler in-process, NON-stream branch (same branch as the
// failing q7x-2 run), real retrieval (Zhipu embedding-3 + pgvector/keyword,
// threshold 0.65 untouched), built-in Zhipu glm-4v-flash. Persistence stubbed
// at the dao layer (no DB writes; reads via supabase-api.py only).
// Zhipu calls go through zhipu-bridge.py (custom.zhipu surrogate).
// Usage: node acc-n1-r6followup.js  (writes acc-n1-debug.json + logs/*.log)
// NOTE: the two env assignments are eval'ed from round6-acceptance/acc-run.js
// so no key value ever appears in this file or in logs.
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const ACC = path.join(__dirname, '..', 'round6-acceptance', 'acc-run.js');
const accSrc = fs.readFileSync(ACC, 'utf8');
for (const name of ['ZHIPU_API_KEY', 'AI_API_KEY']) {
  const line = accSrc.split('\n').find((l) => l.startsWith(`process.env.${name}`));
  if (!line) throw new Error(`env line not found: ${name}`);
  eval(line); // eslint-disable-line no-eval
}
delete process.env.QA_CITATION_ARM; // default A arm

const DIR = __dirname;
const BRIDGE = path.join(DIR, '..', 'round6-ab-acceptance', 'zhipu-bridge.py');
const LOGDIR = path.join(DIR, 'logs');
const RESULTS = path.join(DIR, 'acc-n1-debug.json');
fs.mkdirSync(LOGDIR, { recursive: true });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
global.__bridgeCalls = [];

function sbQuery(sql) {
  const r = spawnSync('python3', ['/home/hatch/workspace/custom-connectors/custom.supabase/bin/supabase-api.py', 'query', '--ref', 'clkkyhcrinquyqczedqf'],
    { input: sql, encoding: 'utf-8', maxBuffer: 64 * 1024 * 1024 });
  if (r.status !== 0) throw new Error('supabase query failed: ' + (r.stderr || r.stdout || '').slice(0, 300));
  return JSON.parse(r.stdout.split('\n').slice(1).join('\n'));
}
const qlit = (s) => "'" + String(s).replace(/'/g, "''") + "'";
function extractKeywordGrams(q) {
  const t = String(q || '').replace(/[^\u4e00-\u9fa5a-zA-Z0-9]/g, '');
  const grams = []; const seen = new Set();
  for (let i = 0; i + 1 < t.length && grams.length < 20; i++) {
    const g = t.slice(i, i + 2);
    if (!seen.has(g)) { seen.add(g); grams.push(g); }
  }
  return grams;
}

// ---- stub DAO (same as acc-run.js) ----
let fakeCid = 9100;
const stubDaoPath = require.resolve('/home/hatch/workspace/linverse/backend/src/db/dao.js');
require.cache[stubDaoPath] = {
  id: stubDaoPath, filename: stubDaoPath, loaded: true,
  exports: {
    extractKeywordGrams,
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
    kbChunksByIdentity: async ({ book, chapter, section, page_start, page_end }) => {
      return sbQuery(`SELECT book, chapter, section, page_start, page_end, text FROM kb_chunks WHERE book = ${qlit(book || '')} AND chapter = ${qlit(chapter || '')} AND section = ${qlit(section || '')} AND page_start = ${Number(page_start)} AND page_end = ${Number(page_end)} AND text NOT LIKE ${qlit('\\u3010\\u6559\\u6750\\u56fe\\u3011%')} AND profile_id IN (0, 3) ORDER BY text ASC`);
    },
    getSettings: async () => ({}),
    getConversation: async (id) => ({ id, title: '新的对话', messages: [{ role: 'user' }] }),
    createConversation: async () => ({ id: ++fakeCid }),
    updateConversationTitle: async () => ({}),
    addMessage: async () => ({}),
    getSiteConfig: async () => null,
    setSiteConfig: async () => ({}),
    consumeSearchQuota: async () => ({ allowed: true }),
  },
};

// ---- fetch override: bigmodel -> bridge; everything else -> real fetch ----
const origFetch = global.fetch;
function bridgeCall(kind, payload) {
  const r = spawnSync('python3', [BRIDGE], {
    input: JSON.stringify({ kind, ...payload }),
    encoding: 'utf-8', maxBuffer: 64 * 1024 * 1024, timeout: 300000,
  });
  if (r.error) return { ok: false, error: 'bridge spawn: ' + String(r.error.message || r.error) };
  try { return JSON.parse(r.stdout); }
  catch (e) { return { ok: false, error: 'bridge bad json: ' + String(r.stdout || '').slice(0, 300) }; }
}
function errResp(status, msg) {
  return {
    ok: false, status,
    headers: { get: () => null },
    json: async () => ({ error: { message: msg } }),
    text: async () => JSON.stringify({ error: { message: msg } }),
  };
}
global.fetch = async (url, opts) => {
  const u = String(url);
  if (u.includes('open.bigmodel.cn/api/paas/v4/embeddings')) {
    const body = JSON.parse(opts.body);
    const j = bridgeCall('embed', { input: body.input });
    global.__bridgeCalls.push({ kind: 'embed', ok: j.ok, error: j.ok ? null : j.error });
    if (!j.ok) return errResp(500, 'embedding failed: ' + j.error);
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ data: [{ embedding: j.embedding }] }) };
  }
  if (u.includes('open.bigmodel.cn/api/paas/v4/chat/completions')) {
    const body = JSON.parse(opts.body);
    const j = bridgeCall('chat', { model: body.model || 'glm-4v-flash', messages: body.messages });
    try { fs.writeFileSync(path.join(LOGDIR, 'debug-raw-chat-' + Date.now() + '-' + Math.floor(Math.random() * 1e6) + '.json'), JSON.stringify({ model: body.model || 'glm-4v-flash', finish_reason: j.ok ? j.finish_reason : null, text: j.ok ? j.text : null, error: j.ok ? null : j.error }, null, 1)); } catch (e) { console.log('debug-write-fail', e.message); }
    global.__bridgeCalls.push({ kind: 'chat', stream: !!body.stream, ok: j.ok, finish_reason: j.ok ? j.finish_reason : null, error: j.ok ? null : j.error, chars: j.ok ? (j.text || '').length : null });
    if (!j.ok) {
      const m = String(j.error || '').match(/HTTP Error (\d+)/);
      return errResp(m ? Number(m[1]) : 500, j.error);
    }
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ choices: [{ message: { content: j.text }, finish_reason: j.finish_reason }] }) };
  }
  return origFetch(url, opts);
};

// ---- real route handler + retrieval logging ----
const kbMod = require('/home/hatch/workspace/linverse/backend/src/routes/kb.js');
const retrievalLog = [];
const origSearch = kbMod.searchKbContext;
kbMod.searchKbContext = async (...args) => {
  const res = await origSearch(...args);
  retrievalLog.push({
    query: args[0], topDistance: res.topDistance, faqDistances: res.faqDistances || null,
    faq: res.faq ? { q: res.faq.question, book: res.faq.book, page: res.faq.page_start, sourceNo: res.faq.sourceNo } : null,
    refs: (res.refs || []).map((r) => ({ sourceNo: r.sourceNo, book: r.book, chapter: r.chapter, pages: `${r.page_start}-${r.page_end}`, faq: !!r.faq })),
  });
  return res;
};
const router = require('/home/hatch/workspace/linverse/backend/src/routes/ai.js');
const layer = router.stack.find((l) => l.route && l.route.path === '/ask');
if (!layer) throw new Error('找不到 /ask 路由');
const handle = layer.route.stack[0].handle;

// ---- run plan: N1 x3, fresh session each, non-stream ----
const RUNS = [
  { key: 'n1a2', question: '106 号以后有没有写价层电子排布', note: 'N1 原问重跑，抓主线路原文' },
];

const hasEchoTail = (a) => /对话记录/.test(a || '') || /(^|\n)\s*\*{0,2}用户\*{0,2}\s*[：:]/.test(a || '');
const hasLimitedWording = (a) => /未列出价层电子排布/.test(a || '');
const hasExpandedWording = (a) => {
  const t = String(a || '').replace(/未列出价层电子排布/g, '');
  return /没有价层电子排布/.test(t);
};

async function runOne(run) {
  const beforeRet = retrievalLog.length;
  const beforeBridge = global.__bridgeCalls.length;
  const req = { body: { profileId: '3', question: run.question, useKb: true, historyMsgs: [] }, ip: '127.0.0.1', headers: {} };
  const res = {
    statusCode: 200, jsonBody: null,
    status(c) { this.statusCode = c; return this; },
    json(b) { this.jsonBody = b; return this; },
    writeHead() {}, write() { return true; }, end() {},
  };
  let handlerError = null;
  await handle(req, res, (e) => { handlerError = e; });
  const done = res.jsonBody;
  const answer = done ? done.answer : null;
  const rec = {
    key: run.key, question: run.question, note: run.note, stream: false,
    httpStatus: res.statusCode, handlerError: handlerError ? String(handlerError.message || handlerError) : null,
    done: done ? { model: done.model, fallback: !!done.fallback, citationStatus: done.citationStatus || null, gate: done.gate || null, conversationId: done.conversationId, kbRefs: done.kbRefs || [], kbCandidates: done.kbCandidates || [] } : null,
    answer,
    hasEchoTail: answer ? hasEchoTail(answer) : null,
    hasLimitedWording: answer ? hasLimitedWording(answer) : null,
    hasExpandedWording: answer ? hasExpandedWording(answer) : null,
    retrievals: retrievalLog.slice(beforeRet),
    bridgeCalls: global.__bridgeCalls.slice(beforeBridge),
  };
  fs.writeFileSync(path.join(LOGDIR, `${run.key}.log`),
    JSON.stringify({ key: run.key, question: run.question, note: run.note, httpStatus: rec.httpStatus, handlerError: rec.handlerError, done: rec.done, bridgeCalls: rec.bridgeCalls }, null, 1)
    + '\n--- RETRIEVALS ---\n' + JSON.stringify(rec.retrievals, null, 1)
    + '\n--- FINAL ANSWER (done.answer, verbatim) ---\n' + (answer != null ? answer : JSON.stringify({ noDone: true }))
    + '\n--- END FINAL ANSWER ---\n', 'utf8');
  return rec;
}

(async () => {
  const results = [];
  for (const run of RUNS) {
    console.log(`run ${run.key}:: ${run.question}`);
    const rec = await runOne(run);
    results.push(rec);
    console.log(`done ${run.key}: http=${rec.httpStatus} fb=${rec.done ? rec.done.fallback : '?'} status=${rec.done ? rec.done.citationStatus : '?'} refs=${rec.done ? JSON.stringify(rec.done.kbRefs.map((r) => r.sourceNo)) : '?'} echoTail=${rec.hasEchoTail} limited=${rec.hasLimitedWording} expanded=${rec.hasExpandedWording} err=${rec.handlerError || ''}`);
    console.log(`answer ${run.key}: ${JSON.stringify(rec.answer)}`);
    await sleep(1000);
  }
  fs.writeFileSync(RESULTS, JSON.stringify(results, null, 1), 'utf8');
  console.log(`saved ${RESULTS}`);
})().catch((e) => { console.error('HARNESS-FAIL', e); process.exit(1); });
