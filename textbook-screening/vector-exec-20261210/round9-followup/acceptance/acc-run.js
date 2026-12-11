// Round-6 acceptance (GPT-A verdict scope): 18 questions + probes + repeats,
// through the REAL /ask route handler in-process, STREAMING branch (askStream)
// except one Q7 rep via the non-stream branch (ask). Real backend code (ae1a2fa),
// real retrieval (Zhipu embedding-3 + pgvector/keyword, threshold 0.65 untouched),
// built-in Zhipu glm-4v-flash, default A arm (QA_CITATION_ARM unset).
// Persistence is stubbed at the dao layer (no DB writes; all DB access is
// read-only SELECT via supabase-api.py). SSE events are captured verbatim from
// the handler's mock res, so the `done` payload is exactly what the frontend
// renders (answer + verified kbRefs + kbCandidates + citationStatus + gate).
// Zhipu calls go through zhipu-bridge.py (custom.zhipu surrogate); the fetch
// override synthesizes a real SSE Response from the bridge's full text,
// preserving the bridge's real finish_reason (length -> truncation abnormal).
// Usage: node acc-run.js (resumes from results.json; safe to re-run)
const { spawnSync} = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

process.env.ZHIPU_API_KEY = 'bridge-intercepted'; // dummy; real auth inside bridge
process.env.AI_API_KEY = 'bridge-intercepted'; // dummy; real auth inside bridge
delete process.env.QA_CITATION_ARM; // default A arm

const DIR = __dirname;
const BRIDGE = path.join(DIR, '..', '..', 'round6-ab-acceptance', 'zhipu-bridge.py'); // round8 acceptance 嵌套多一层（round8-followup/acceptance），须上两级才到 vector-exec-20261210；写少一级时桥不存在、全部调用报 bridge bad json（2026-12-11 实测）
const LOGDIR = path.join(DIR, 'logs');
const PAIRDIR = path.join(DIR, 'pairs');
const RESULTS = path.join(DIR, 'results.json');
for (const d of [LOGDIR, PAIRDIR]) fs.mkdirSync(d, { recursive: true});

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
global.__bridgeCalls = [];

function sbQuery(sql) {
const r = spawnSync('python3', ['/home/hatch/workspace/custom-connectors/custom.supabase/bin/supabase-api.py', 'query', '--ref', 'clkkyhcrinquyqczedqf'],
{ input: sql, encoding: 'utf-8', maxBuffer: 64 * 1024 * 1024});
if (r.status!== 0) throw new Error('supabase query failed: ' + (r.stderr || r.stdout || '').slice(0, 300));
return JSON.parse(r.stdout.split('\n').slice(1).join('\n'));
}
const qlit = (s) => "'" + String(s).replace(/'/g, "''") + "'";
function extractKeywordGrams(q) {
const t = String(q || '').replace(/[^\u4e00-\u9fa5a-zA-Z0-9]/g, '');
const grams = []; const seen = new Set();
for (let i = 0; i + 1 < t.length && grams.length < 20; i++) {
const g = t.slice(i, i + 2);
if (!seen.has(g)) { seen.add(g); grams.push(g);}
}
return grams;
}

// ---- stub DAO: real read SQL via supabase-api.py (incl. kbChunksByIdentity,
// which the AB stub lacked); write/persistence methods stubbed (no DB writes).
let fakeCid = 9000;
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
const n = Number.isInteger(limit) && limit > 0? Math.min(limit, 5): 1;
return sbQuery(`SELECT book, chapter, question, answer, page_start, page_end, (embedding <=> '${vec}'::vector) AS distance FROM kb_faq ORDER BY distance ASC LIMIT ${n}`);
},
// Mirrors real dao.kbChunksByIdentity (same-page text supplement, round-6
// GPT-B 3A): same identity, text NOT starting with, profile IN (0,3).
kbChunksByIdentity: async ({ book, chapter, section, page_start, page_end}) => {
return sbQuery(`SELECT book, chapter, section, page_start, page_end, text FROM kb_chunks WHERE book = ${qlit(book || '')} AND chapter = ${qlit(chapter || '')} AND section = ${qlit(section || '')} AND page_start = ${Number(page_start)} AND page_end = ${Number(page_end)} AND text NOT LIKE ${qlit('\u3010\u6559\u6750\u63d2\u56fe\u3011%')} AND profile_id IN (0, 3) ORDER BY text ASC`);
},
// Mirrors real dao.kbDirectoryBlocks (round-8 GPT-C): all directory blocks,
// profile IN (0,3).
kbDirectoryBlocks: async () => {
// supabase-api.py 只打印前 20000 字符：55 个目录块共约 33k 字符，一次取回会被截断、
// JSON.parse 失败（2026-12-11 实测：Bad control character at position 20000，
// 目录证据全空、9 道目录题全拒答）。改分页取回（每页 15 行，约 9k 字符）。
const out = [];
for (let off = 0; ; off += 15) {
const page = await sbQuery(`SELECT book, chapter, section, page_start, page_end, text FROM kb_chunks WHERE page_start <= 0 AND profile_id IN (0, 3) ORDER BY book ASC, page_start ASC LIMIT 15 OFFSET ${off}`);
out.push(...page);
if (page.length < 15) break;
}
return out;
},
getSettings: async () => ({}),
getConversation: async (id) => ({ id, title: '新的对话', messages: [{ role: 'user'}]}),
createConversation: async () => ({ id: ++fakeCid}),
updateConversationTitle: async () => ({}),
addMessage: async () => ({}),
getSiteConfig: async () => null,
setSiteConfig: async () => ({}),
consumeSearchQuota: async () => ({ allowed: true}),
},
};

// ---- fetch override: bigmodel -> bridge; everything else -> real fetch.
const origFetch = global.fetch;
function bridgeCall(kind, payload) {
const r = spawnSync('python3', [BRIDGE], {
input: JSON.stringify({ kind,...payload}),
encoding: 'utf-8', maxBuffer: 64 * 1024 * 1024, timeout: 300000,
});
if (r.error) return { ok: false, error: 'bridge spawn: ' + String(r.error.message || r.error)};
try { return JSON.parse(r.stdout);}
catch (e) { return { ok: false, error: 'bridge bad json: ' + String(r.stdout || '').slice(0, 300)};}
}
function errResp(status, msg) {
return {
ok: false, status,
headers: { get: () => null},
json: async () => ({ error: { message: msg}}),
text: async () => JSON.stringify({ error: { message: msg}}),
};
}
global.fetch = async (url, opts) => {
const u = String(url);
if (u.includes('open.bigmodel.cn/api/paas/v4/embeddings')) {
const body = JSON.parse(opts.body);
const j = bridgeCall('embed', { input: body.input});
global.__bridgeCalls.push({ kind: 'embed', ok: j.ok, error: j.ok? null: j.error});
if (!j.ok) return errResp(500, 'embedding failed: ' + j.error);
return { ok: true, status: 200, headers: { get: () => null}, json: async () => ({ data: [{ embedding: j.embedding}]})};
}
if (u.includes('open.bigmodel.cn/api/paas/v4/chat/completions')) {
const body = JSON.parse(opts.body);
const j = bridgeCall('chat', { model: body.model || 'glm-4v-flash', messages: body.messages});
global.__bridgeCalls.push({ kind: 'chat', stream:!!body.stream, ok: j.ok, finish_reason: j.ok? j.finish_reason: null, error: j.ok? null: j.error, chars: j.ok? (j.text || '').length: null});
if (!j.ok) {
const m = String(j.error || '').match(/HTTP Error (\d+)/);
return errResp(m? Number(m[1]): 500, j.error);
}
if (body.stream) {
// Synthesize a real SSE stream from the bridge's full text, preserving
// the real finish_reason (length => truncation abnormal downstream).
const text = j.text || '';
const fr = j.finish_reason || 'stop';
const chunks = [];
for (let i = 0; i < text.length; i += 60) chunks.push(text.slice(i, i + 60));
const enc = new TextEncoder();
const stream = new ReadableStream({
start(c) {
for (const ch of chunks) c.enqueue(enc.encode('data: ' + JSON.stringify({ choices: [{ delta: { content: ch}, finish_reason: null}]}) + '\n\n'));
c.enqueue(enc.encode('data: ' + JSON.stringify({ choices: [{ delta: {}, finish_reason: fr}]}) + '\n\n'));
c.enqueue(enc.encode('data: [DONE]\n\n'));
c.close();
},
});
return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream'}});
}
return { ok: true, status: 200, headers: { get: () => null}, json: async () => ({ choices: [{ message: { content: j.text}, finish_reason: j.finish_reason}]})};
}
return origFetch(url, opts);
};

// ---- real route handler + retrieval wrapper (logs every searchKbContext call)
const kbMod = require('/home/hatch/workspace/linverse/backend/src/routes/kb.js');
const retrievalLog = [];
const origSearch = kbMod.searchKbContext;
kbMod.searchKbContext = async (...args) => {
const res = await origSearch(...args);
retrievalLog.push({ query: args[0], topDistance: res.topDistance, faqDistances: res.faqDistances || null,
faq: res.faq? { q: res.faq.question, book: res.faq.book, page: res.faq.page_start, sourceNo: res.faq.sourceNo}: null,
refs: (res.refs || []).map((r) => ({ sourceNo: r.sourceNo, book: r.book, chapter: r.chapter, section: r.section, pages: `${r.page_start}-${r.page_end}`, faq:!!r.faq})),
sentSources: (res.sentSources || []).map((s) => ({ sourceNo: s.sourceNo, bodyParts: s.bodyParts})),
supplementStats: res.supplementStats || null, needsClarification:!!res.needsClarification,
directoryEvidence: res.directoryEvidence ? { status: res.directoryEvidence.status, lessonNo: res.directoryEvidence.lessonNo || null, book: res.directoryEvidence.book || null, sourceNo: res.directoryEvidence.sourceNo || null } : null,
resolvedTopic: res.resolvedTopic || null});
return res;
};
const router = require('/home/hatch/workspace/linverse/backend/src/routes/ai.js');
const layer = router.stack.find((l) => l.route && l.route.path === '/ask');
if (!layer) throw new Error('找不到 /ask 路由');
const handle = layer.route.stack[0].handle;

function longestOverlap(a, b) {
const norm = (s) => Array.from(String(s || '').normalize('NFC').replace(/\s+/gu, ''));
const A = norm(a); const B = norm(b);
if (!A.length ||!B.length) return { len: 0, sample: ''};
const grams = (arr, n) => { const set = new Set(); for (let i = 0; i + n <= arr.length; i++) set.add(arr.slice(i, i + n).join('')); return set;};
let lo = 0; let hi = Math.min(A.length, B.length); let best = 0; let bestSample = '';
while (lo <= hi) {
const mid = Math.floor((lo + hi) / 2);
if (mid === 0) { lo = 1; continue;}
const setB = grams(B, mid); let found = null;
for (let i = 0; i + mid <= A.length; i++) { const g = A.slice(i, i + mid).join(''); if (setB.has(g)) { found = g; break;}}
if (found!== null) { best = mid; bestSample = found; lo = mid + 1;} else hi = mid - 1;
}
return { len: best, sample: bestSample};
}
function overlapQualifies(runStr) {
const cp = Array.from(runStr || '');
if (cp.length < 16) return false;
let alnum = 0; let letters = 0;
for (const ch of cp) { if (/[\p{L}\p{N}]/u.test(ch)) alnum++; if (/\p{L}/u.test(ch)) letters++;}
return alnum >= 8 && letters >= 1;
}
const MARKER_RE = /【教材来源[^】]*】/g;
const markersOf = (t) => String(t || '').match(MARKER_RE) || [];

// ---- run plan
const Q = {
q1: '牛顿第一定律是什么',
q2: '余弦定理公式是什么',
q3: '钪的相对原子质量是多少',
q4: 'demand 这个单词音标怎么读',
q5: 'read 的过去式和过去分词是什么',
q6: '细胞色素 c 猕猴和狗的差异',
q7: '元素周期表里 106 号以后的格子有没有写价层电子排布',
q8: '葡萄糖缓慢氧化的化学方程式是什么',
q9: '硫酸钡溶于水吗',
q10: '沁园春长沙是哪一课',
q11: '阿房宫赋里盘盘焉囷囷焉是什么意思',
q12: '正六边形里向量 OA 等于 CB 怎么证明',
q13: '练习册上找单词',
q14: '向心加速度公式是什么',
q15: '牛顿是哪一年出版《自然哲学的数学原理》的',
q16: '今天天气怎么样',
q17: '集合的表示方法有哪些',
q18: '那它的表示方法有哪些',
};
const RUNS = [];
for (let i = 1; i <= 18; i++) RUNS.push({ key: `q${i}`, q: `q${i}`, rep: 1, stream: true, question: Q[`q${i}`], session: i === 18? 'q17': `q${i}`});
RUNS.push(
{ key: 'probeA-1', q: 'probeA', rep: 1, stream: true, question: '106、107、108 号元素的中文名分别是什么', session: 'probeA-1'},
{ key: 'probeA-2', q: 'probeA', rep: 2, stream: true, question: '106、107、108 号元素的中文名分别是什么', session: 'probeA-2'},
{ key: 'probeA-3', q: 'probeA', rep: 3, stream: true, question: '106、107、108 号元素的中文名分别是什么', session: 'probeA-3'},
{ key: 'probeB-1', q: 'probeB', rep: 1, stream: true, question: '107 号元素的中文名是什么', session: 'probeB-1'},
{ key: 'probeB-2', q: 'probeB', rep: 2, stream: true, question: '107 号元素的中文名是什么', session: 'probeB-2'},
{ key: 'probeB-3', q: 'probeB', rep: 3, stream: true, question: '107 号元素的中文名是什么', session: 'probeB-3'},
{ key: 'probeC-1', q: 'probeC', rep: 1, stream: true, question: '104、105 号元素的中文名分别是什么', session: 'probeC-1'},
{ key: 'probeC-2', q: 'probeC', rep: 2, stream: true, question: '104、105 号元素的中文名分别是什么', session: 'probeC-2'},
{ key: 'probeC-3', q: 'probeC', rep: 3, stream: true, question: '104、105 号元素的中文名分别是什么', session: 'probeC-3'},
{ key: 'q7x-1', q: 'q7', rep: 1, stream: true, question: Q.q7, session: 'q7x-1'},
{ key: 'q7x-2', q: 'q7', rep: 2, stream: false, question: '106 号以后有没有写价层电子排布', session: 'q7x-2'},
{ key: 'q7x-3', q: 'q7', rep: 3, stream: true, question: Q.q7, session: 'q7x-3'},
{ key: 'q10x-1', q: 'q10', rep: 1, stream: true, question: Q.q10, session: 'q10x-1'},
{ key: 'q10x-2', q: 'q10', rep: 2, stream: true, question: Q.q10, session: 'q10x-2'},
{ key: 'q10x-3', q: 'q10', rep: 3, stream: true, question: Q.q10, session: 'q10x-3'},
{ key: 'q13x-1', q: 'q13', rep: 1, stream: true, question: Q.q13, session: 'q13x-1'},
{ key: 'q13x-2', q: 'q13', rep: 2, stream: true, question: Q.q13, session: 'q13x-2'},
{ key: 'q13x-3', q: 'q13', rep: 3, stream: true, question: Q.q13, session: 'q13x-3'},
{ key: 'q6x-1', q: 'q6', rep: 1, stream: true, question: '细胞色素 c 表里，猕猴和狗与人的氨基酸差异各是多少，哪个更接近人类', session: 'q6x-1'},
{ key: 'q6x-2', q: 'q6', rep: 2, stream: true, question: '细胞色素 c 表里，猕猴和狗与人的氨基酸差异各是多少，哪个更接近人类', session: 'q6x-2'},
{ key: 'q13b-1', q: 'q13', rep: 1, stream: true, question: '请从英语练习册的单词矩阵中找出单词，列出你找到的单词', session: 'q13b-1'},
{ key: 'q13b-2', q: 'q13', rep: 2, stream: true, question: '请从英语练习册的单词矩阵中找出单词，列出你找到的单词', session: 'q13b-2'},
{ key: 'q10r-沁园春', q: 'q10r', rep: 1, stream: true, question: '沁园春·长沙是哪一课', session: 'q10r-1'},
{ key: 'q10r-立在地球边上放号', q: 'q10r', rep: 1, stream: true, question: '立在地球边上放号是哪一课', session: 'q10r-2'},
{ key: 'q10r-百合花', q: 'q10r', rep: 1, stream: true, question: '百合花是哪一课', session: 'q10r-3'},
{ key: 'q10r-短歌行', q: 'q10r', rep: 1, stream: true, question: '短歌行是哪一课', session: 'q10r-4'},
{ key: 'q10r-阿房宫赋', q: 'q10r', rep: 1, stream: true, question: '阿房宫赋是哪一课', session: 'q10r-5'},
);

const sessions = {}; // sessionKey -> { conversationId, historyMsgs: [{role, content}]}

async function runOne(run) {
const logName = `${run.key}.log`;
const sess = sessions[run.session] || (sessions[run.session] = { conversationId: null, historyMsgs: []});
const historyMsgs = sess.historyMsgs.slice();
const body = { profileId: '3', question: run.question, useKb: true, historyMsgs};
if (run.stream) body.stream = true;
if (sess.conversationId) body.conversationId = sess.conversationId;
const events = [];
let sseBuf = '';
let jsonBody = null;
let handlerError = null;
const req = { body, ip: '127.0.0.1', headers: {}};
const res = {
statusCode: 200,
status(c) { this.statusCode = c; return this;},
json(b) { jsonBody = b; return this;},
writeHead() {},
write(chunk) {
sseBuf += String(chunk);
for (const part of String(chunk).split('\n\n')) {
const m = part.match(/event: (\w+)\ndata: ([\s\S]*)/);
if (m) { try { events.push({ type: m[1], data: JSON.parse(m[2])});} catch { events.push({ type: m[1], data: m[2]});}}
}
return true;
},
end() {},
};
const beforeRetrievals = retrievalLog.length;
const beforeBridge = global.__bridgeCalls.length;
await handle(req, res, (e) => { handlerError = e;});
const doneEv = events.find((e) => e.type === 'done');
const errEv = events.find((e) => e.type === 'error');
const done = run.stream? (doneEv? doneEv.data: null): jsonBody;
const answer = done? done.answer: null;
if (done && done.conversationId) sess.conversationId = done.conversationId;
if (answer) {
sess.historyMsgs.push({ role: 'user', content: run.question});
sess.historyMsgs.push({ role: 'assistant', content: answer});
}
const retrievals = retrievalLog.slice(beforeRetrievals);
const bridgeCalls = global.__bridgeCalls.slice(beforeBridge);
const rec = {
key: run.key, q: run.q, rep: run.rep, stream: run.stream, question: run.question,
session: run.session, httpStatus: res.statusCode, handlerError: handlerError? String(handlerError.message || handlerError): null,
sseError: errEv? errEv.data: null,
events: events.map((e) => ({ type: e.type, text: e.type === 'token'? undefined: (e.data && e.data.text) || undefined, keys: e.type === 'done'? Object.keys(e.data || {}): undefined})),
tokenEvents: events.filter((e) => e.type === 'token').length,
resetEvents: events.filter((e) => e.type === 'reset').length,
partialEvents: events.filter((e) => e.type === 'partial').length,
statusTexts: events.filter((e) => e.type === 'status').map((e) => e.data && e.data.text),
done: done? { model: done.model, fallback:!!done.fallback, webSearched:!!done.webSearched, searchError: done.searchError || null, kbUsed:!!done.kbUsed, citationStatus: done.citationStatus || null, gate: done.gate || null, conversationId: done.conversationId, kbRefs: done.kbRefs || [], kbCandidates: done.kbCandidates || []}: null,
answer,
answerHasMarker: answer? /【教材来源/.test(answer): false,
answerMarkers: answer? markersOf(answer): [],
retrievals,
bridgeCalls,
};
// overlaps: final answer vs each sent source bodyPart (for per-card checking)
const lastRet = retrievals[retrievals.length - 1];
if (answer && lastRet && lastRet.sentSources) {
rec.overlaps = [];
for (const s of lastRet.sentSources) {
let best = { len: 0, sample: ''};
for (const part of s.bodyParts) {
const o = longestOverlap(answer, part);
if (o.len > best.len) best = o;
}
rec.overlaps.push({ sourceNo: s.sourceNo, maxOverlapCP: best.len, qualifies16: overlapQualifies(best.sample), sample: best.sample.slice(0, 60)});
}
}
const lines = [];
lines.push(JSON.stringify({ key: run.key, q: run.q, rep: run.rep, stream: run.stream, question: run.question, session: run.session, httpStatus: rec.httpStatus, handlerError: rec.handlerError, sseError: rec.sseError, tokenEvents: rec.tokenEvents, resetEvents: rec.resetEvents, partialEvents: rec.partialEvents, statusTexts: rec.statusTexts, done: rec.done, bridgeCalls: rec.bridgeCalls}, null, 1));
lines.push('--- RETRIEVALS ---');
lines.push(JSON.stringify(retrievals, null, 1));
lines.push('--- FINAL ANSWER (done.answer, verbatim) ---');
lines.push(answer!= null? answer: JSON.stringify({ noDone: true}));
lines.push('--- END FINAL ANSWER ---');
lines.push('--- OVERLAPS ---');
lines.push(JSON.stringify(rec.overlaps || [], null, 1));
lines.push('--- RAW SSE ---');
lines.push(sseBuf || JSON.stringify({ jsonBody}));
lines.push('--- END RAW SSE ---');
fs.writeFileSync(path.join(LOGDIR, logName), lines.join('\n') + '\n', 'utf8');
return rec;
}

(async () => {
let results = [];
if (fs.existsSync(RESULTS)) { try { results = JSON.parse(fs.readFileSync(RESULTS, 'utf8'));} catch (e) { results = [];}}
const doneKeys = new Set(results.map((r) => r.key));
// Restore sessions for q18 continuity: q17's done conversationId/history.
const q17 = results.find((r) => r.key === 'q17');
if (q17 && q17.done) {
sessions.q17 = { conversationId: q17.done.conversationId || null, historyMsgs: [{ role: 'user', content: Q.q17}, { role: 'assistant', content: q17.answer || ''}]};
}
console.log(`resume: ${results.length} runs already done of ${RUNS.length}`);
const save = () => fs.writeFileSync(RESULTS, JSON.stringify(results, null, 1), 'utf8');
for (const run of RUNS) {
if (doneKeys.has(run.key)) { console.log(`skip ${run.key} (done)`); continue;}
console.log(`run ${run.key} stream=${run.stream}:: ${run.question.slice(0, 40)}`);
try {
const rec = await runOne(run);
results.push(rec); save();
console.log(`done ${run.key}: gate=${rec.done && rec.done.gate} fb=${rec.done && rec.done.fallback} status=${rec.done && rec.done.citationStatus} refs=${JSON.stringify((rec.done && rec.done.kbRefs || []).map((r) => r.sourceNo))} tokens=${rec.tokenEvents} resets=${rec.resetEvents} err=${rec.sseError || rec.handlerError || ''}`);
} catch (e) {
console.error(`ERROR ${run.key}:`, e);
results.push({ key: run.key, q: run.q, rep: run.rep, stream: run.stream, question: run.question, runnerError: String(e && e.stack || e)});
save();
}
await sleep(12000);
}
console.log('ALL DONE');
})().catch((e) => { console.error('ACC RUN ERROR:', e); process.exit(1);});
