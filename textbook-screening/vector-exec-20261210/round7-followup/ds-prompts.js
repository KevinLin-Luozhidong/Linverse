// 第七轮跟进：抽出站内发给模型的真实提示词（system＋finalQuestion），供 DeepSeek
// Key 对比测试用。与智谱主线完全相同的检索与拼装，只换模型，测“模型弱还是管线问题”。
// 用法：node ds-prompts.js（写出 ds-prompts/<key>.json，含 messages 与检索事实）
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
delete process.env.QA_CITATION_ARM;

const DIR = __dirname;
const BRIDGE = path.join(DIR, '..', 'round6-ab-acceptance', 'zhipu-bridge.py');
const OUTDIR = path.join(DIR, 'ds-prompts');
fs.mkdirSync(OUTDIR, { recursive: true });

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

let fakeCid = 9200;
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
      return sbQuery(`SELECT book, chapter, section, page_start, page_end, text FROM kb_chunks WHERE book = ${qlit(book || '')} AND chapter = ${qlit(chapter || '')} AND section = ${qlit(section || '')} AND page_start = ${Number(page_start)} AND page_end = ${Number(page_end)} AND text NOT LIKE ${qlit('\\u3010\\u6559\\u6750\\u63d2\\u56fe\\u3011%')} AND profile_id IN (0, 3) ORDER BY text ASC`);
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

// fetch override：只接管 embedding（走 bridge），其余走真实 fetch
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
    if (!j.ok) return errResp(500, 'embedding failed: ' + j.error);
    return { ok: true, status: 200, headers: { get: () => null }, json: async () => ({ data: [{ embedding: j.embedding }] }) };
  }
  return origFetch(url, opts);
};

const kbMod = require('/home/hatch/workspace/linverse/backend/src/routes/kb.js');
const { buildFinalQuestion } = require('/home/hatch/workspace/linverse/backend/src/routes/ai.js')._test;
const { openAICompatibleBody } = require('/home/hatch/workspace/linverse/backend/src/ai/providers.js')._test;

const QS = {
  q7: '元素周期表里 106 号以后的格子有没有写价层电子排布',
  q13: '练习册上找单词',
  probeA: '106、107、108 号元素的中文名分别是什么',
  probeB: '107 号元素的中文名是什么',
  probeC: '104、105 号元素的中文名分别是什么',
};

(async () => {
  for (const [key, q] of Object.entries(QS)) {
    const ctx = await kbMod.searchKbContext(q, 5, 3);
    const finalQ = buildFinalQuestion(q, ctx.faq || null, ctx.context || '');
    const body = openAICompatibleBody({ modelName: 'deepseek-flash', question: finalQ, history: [] });
    const out = {
      key, question: q,
      retrieval: {
        topDistance: ctx.topDistance, faqDistances: ctx.faqDistances || null,
        faq: ctx.faq ? { q: ctx.faq.question, book: ctx.faq.book, page: ctx.faq.page_start, sourceNo: ctx.faq.sourceNo } : null,
        refs: (ctx.refs || []).map((r) => ({ sourceNo: r.sourceNo, book: r.book, chapter: r.chapter, pages: `${r.page_start}-${r.page_end}`, faq: !!r.faq })),
      },
      messages: body.messages,
    };
    fs.writeFileSync(path.join(OUTDIR, `${key}.json`), JSON.stringify(out, null, 1), 'utf8');
    console.log(`wrote ${key}: faq=${!!ctx.faq} refs=${(ctx.refs || []).length} sysChars=${body.messages[0].content.length} userChars=${finalQ.length}`);
  }
  console.log('ALL DONE');
})().catch((e) => { console.error('HARNESS-FAIL', e); process.exit(1); });
