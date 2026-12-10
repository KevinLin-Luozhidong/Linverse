// Round-6 citation diagnosis (diagnostician A): live replay with REAL backend code (HEAD fb3c8cb).
// Usage: node /tmp/diag6-citA-replay.js <probeKey> <rep>
// probeKey: q2 q3 q5 q6 q7 q8 q9 q10 q11 q12 q13 q14 q15 (browser-retest numbering)
// q2 余弦定理公式是什么 / q3 钪的相对原子质量是多少 / q5 read 的过去式和过去分词是什么
// q6 细胞色素c表里，猕猴和狗与人的氨基酸差异各是多少
// q7 元素周期表里106号以后的格子有没有写价层电子排布
// q8 葡萄糖缓慢氧化的化学方程式是什么 / q9 硫酸钡溶于水吗
// q10 沁园春长沙是哪一课 / q11 阿房宫赋里盘盘焉囷囷焉是什么意思
// q12 正六边形里向量OA等于CB怎么证明 / q13 练习册上找单词
// q14 向心加速度公式是什么 / q15 牛顿是哪一年出版《自然哲学的数学原理》的
// Method: real retrieval (embedding-3 via connector surrogate + read-only SQL
// via Supabase connector), real buildFinalQuestion + buildProofGuidance,
// real glm-4v-flash (no thinking, no temperature), then real
// validateFinalAnswer (header-dump strip + Form B echo cleanup + abnormal
// detection) and verifyCitations on the FINAL text. Also computes the longest
// verbatim overlap (code points, NFC + whitespace-stripped) between the final
// answer and each sentSources bodyPart.
// NOTE: relevance gate / classifier is bypassed, same as round-5 replay.
// NOTE: q7 here is the browser-retest Q7 (N1 valence question), NOT the
// round-5-diag "Q7" (106/107/108 names question). Numbering collision recorded.
const { spawnSync} = require('node:child_process');

process.env.ZHIPU_API_KEY = 'diag-stub-via-connector'; // dummy, never sent
const PROBES = {
q2: '余弦定理公式是什么',
q3: '钪的相对原子质量是多少',
q5: 'read 的过去式和过去分词是什么',
q6: '细胞色素 c 表里，猕猴和狗与人的氨基酸差异各是多少',
q7: '元素周期表里 106 号以后的格子有没有写价层电子排布',
q8: '葡萄糖缓慢氧化的化学方程式是什么',
q9: '硫酸钡溶于水吗',
q10: '沁园春长沙是哪一课',
q11: '阿房宫赋里盘盘焉囷囷焉是什么意思',
q12: '正六边形里向量 OA 等于 CB 怎么证明',
q13: '练习册上找单词',
q14: '向心加速度公式是什么',
q15: '牛顿是哪一年出版《自然哲学的数学原理》的',
};
const probeKey = process.argv[2];
const rep = process.argv[3] || '1';
const question = PROBES[probeKey];
if (!question) { console.error('unknown probe', probeKey); process.exit(2);}

function sbQuery(sql) {
const r = spawnSync('python3', ['/home/hatch/workspace/custom-connectors/custom.supabase/bin/supabase-api.py', 'query', '--ref', 'clkkyhcrinquyqczedqf'],
{ input: sql, encoding: 'utf-8', maxBuffer: 64 * 1024 * 1024});
if (r.status!== 0) throw new Error('supabase query failed: ' + (r.stderr || r.stdout || '').slice(0, 300));
const lines = r.stdout.split('\n');
return JSON.parse(lines.slice(1).join('\n'));
}
const qlit = (s) => "'" + String(s).replace(/'/g, "''") + "'";

const stubDaoPath = require.resolve('/home/hatch/workspace/linverse/backend/src/db/dao.js');
function extractKeywordGrams(q) {
const t = String(q || '').replace(/[^\u4e00-\u9fa5a-zA-Z0-9]/g, '');
const grams = []; const seen = new Set();
for (let i = 0; i + 1 < t.length && grams.length < 20; i++) {
const g = t.slice(i, i + 2);
if (!seen.has(g)) { seen.add(g); grams.push(g);}
}
return grams;
}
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
},
};

const origFetch = global.fetch;
global.fetch = async (url, opts) => {
const u = String(url);
if (u.includes('open.bigmodel.cn/api/paas/v4/embeddings')) {
const body = JSON.parse(opts.body);
const r = spawnSync('python3', ['/tmp/diag5-zhipu.py'], { input: JSON.stringify({ kind: 'embed', input: body.input}), encoding: 'utf-8', maxBuffer: 64 * 1024 * 1024});
const j = JSON.parse(r.stdout);
if (!j.ok) throw new Error('embedding failed: ' + JSON.stringify(j).slice(0, 300));
return { ok: true, status: 200, json: async () => ({ data: [{ embedding: j.embedding}]})};
}
return origFetch(url, opts);
};

const kb = require('/home/hatch/workspace/linverse/backend/src/routes/kb.js');
const { buildFinalQuestion, verifyCitations, buildProofGuidance} = require('/home/hatch/workspace/linverse/backend/src/routes/ai')._test;
const { _test} = require('/home/hatch/workspace/linverse/backend/src/ai/providers.js');
const { openAICompatibleBody, shouldInjectDiagramProtocol, validateFinalAnswer} = _test;

// Longest common substring in code points between two normalized strings,
// via binary search on length + n-gram hash sets. Returns {len, sample}.
function longestOverlap(a, b) {
const norm = (s) => Array.from(String(s || '').normalize('NFC').replace(/\s+/gu, ''));
const A = norm(a); const B = norm(b);
if (!A.length ||!B.length) return { len: 0, sample: ''};
const grams = (arr, n) => {
const set = new Set();
for (let i = 0; i + n <= arr.length; i++) set.add(arr.slice(i, i + n).join(''));
return set;
};
let lo = 0; let hi = Math.min(A.length, B.length); let best = 0; let bestSample = '';
while (lo <= hi) {
const mid = Math.floor((lo + hi) / 2);
if (mid === 0) { lo = 1; continue;}
const setB = grams(B, mid);
let found = null;
for (let i = 0; i + mid <= A.length; i++) {
const g = A.slice(i, i + mid).join('');
if (setB.has(g)) { found = g; break;}
}
if (found!== null) { best = mid; bestSample = found; lo = mid + 1;}
else hi = mid - 1;
}
return { len: best, sample: bestSample};
}
function overlapQualifies(runStr) {
const cp = Array.from(runStr);
if (cp.length < 16) return false;
let alnum = 0; let letters = 0;
for (const ch of cp) {
if (/[\p{L}\p{N}]/u.test(ch)) alnum++;
if (/\p{L}/u.test(ch)) letters++;
}
return alnum >= 8 && letters >= 1;
}

(async () => {
const HIST = [];
const kbResult = await kb.searchKbContext(question, 5, null);
const finalQ = buildFinalQuestion(question, kbResult.faq, kbResult.context);
const proof = buildProofGuidance(question, '', kbResult.refs);
const userMsg = finalQ + (proof? '\n\n' + proof: '');
const diagrams = shouldInjectDiagramProtocol(question, []);
const msgs = openAICompatibleBody({ modelName: 'glm-4v-flash', question: userMsg, history: HIST, diagrams}).messages;

console.log(JSON.stringify({
probe: probeKey, rep, question,
topDistance: kbResult.topDistance,
faqDistances: kbResult.faqDistances,
faq: kbResult.faq? { q: kbResult.faq.question, dist: kbResult.faqDistances && kbResult.faqDistances[0], book: kbResult.faq.book, page: kbResult.faq.page_start, sourceNo: kbResult.faq.sourceNo}: null,
refs: kbResult.refs.map((r) => ({ sourceNo: r.sourceNo, book: r.book, chapter: r.chapter, section: r.section, pages: `${r.page_start}-${r.page_end}`, faq:!!r.faq})),
sentSources: kbResult.sentSources.map((s) => ({ sourceNo: s.sourceNo, bodyParts: s.bodyParts})),
diagrams, userChars: userMsg.length,
}, null, 1));

const r = spawnSync('python3', ['/tmp/diag5-zhipu.py'], { input: JSON.stringify({ kind: 'chat', model: 'glm-4v-flash', messages: msgs}), encoding: 'utf-8', maxBuffer: 64 * 1024 * 1024});
const out = JSON.parse(r.stdout);
if (!out.ok) { console.log(JSON.stringify({ modelError: out})); process.exit(1);}
console.log('--- RAW ANSWER (verbatim) ---');
console.log(out.text);
console.log('--- END RAW ANSWER ---');
console.log(JSON.stringify({ line: 'zhipu', finish_reason: out.finish_reason, rawChars: (out.text || '').length}));

const echoContext = {
question,
topicQuestion: '',
faqQuestion: kbResult.faq? kbResult.faq.question: '',
faqAnswer: kbResult.faq? kbResult.faq.answer: '',
};
let finalAnswer = out.text; let abnormal = false; let abnormalError = null;
try {
finalAnswer = await validateFinalAnswer(out.text, out.finish_reason, {
echoContext, sentSources: kbResult.sentSources,
});
} catch (e) {
abnormal = true; abnormalError = String(e && e.message || e);
}
if (!abnormal) {
console.log('--- FINAL ANSWER (after validateFinalAnswer) ---');
console.log(finalAnswer);
console.log('--- END FINAL ANSWER ---');
} else {
console.log(JSON.stringify({ abnormal: true, abnormalError}));
}

const textForVerify = abnormal? null: finalAnswer;
const cit = textForVerify!= null
? verifyCitations(textForVerify, kbResult.refs, { question, sentSources: kbResult.sentSources})
: { verified: [], status: 'abnormal-no-verify'};
const overlaps = [];
const overlapText = textForVerify!= null? textForVerify: out.text;
for (const s of kbResult.sentSources) {
let best = { len: 0, sample: ''};
for (const part of s.bodyParts) {
const o = longestOverlap(overlapText, part);
if (o.len > best.len) best = o;
}
overlaps.push({ sourceNo: s.sourceNo, maxOverlapCP: best.len, qualifies16: overlapQualifies(best.sample), sample: best.sample.slice(0, 60)});
}
const MARKER_RE = new RegExp('【教材来源\\s*(\\d+)\\s*(?:[\\u2013\\u2014-]\\s*(\\d+))?】', 'g');
console.log(JSON.stringify({
abnormal,
hasMarker: /【教材来源/.test(overlapText || ''),
markers: [...(overlapText || '').matchAll(MARKER_RE)].map((m) => m[0]),
verifiedSourceNos: cit.verified.map((v) => v.sourceNo),
citationStatus: cit.status,
finalChars: textForVerify!= null? textForVerify.length: null,
overlaps,
}, null, 1));
})().catch((e) => { console.error('REPLAY ERROR:', e); process.exit(1);});
