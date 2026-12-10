// RAG 知识库接口
// GET /api/kb/status —— 知识库块数（验证入库用）
// POST /api/kb/ingest —— 批量入库 body: { chunks: [...], clear?: true}
// POST /api/kb/search —— 向量检索 body: { question, topK?}，返回最相关的块
//
// 安全：所有接口都需要账号级凭证；如果设置了全站访问密码，还需要 x-site-token。
// 入库、FAQ 入库和删除整本书属于管理员操作，还必须带 30 分钟有效的 x-owner-token。
// 入库的向量必须和检索用同一个 embedding 模型（智谱 embedding-3，2048 维），
// 否则"问题向量"和"库里向量"不在同一个坐标系，相似度毫无意义。
const express = require('express');
const dao = require('../db/dao');
const { ah, need} = require('./helpers');

const router = express.Router();
const EMBED_MODEL = 'embedding-3';
const EMBED_DIM = 2048;

// 把问题转成向量：调智谱 embedding 接口。
// Key 走服务端环境变量 ZHIPU_API_KEY（Vercel 后台配置），不经过前端、不进数据库。
async function embedQuery(text) {
const key = process.env.ZHIPU_API_KEY;
if (!key) {
throw new Error('服务端未配置 ZHIPU_API_KEY（Vercel 环境变量），知识库检索不可用');
}
const res = await fetch('https://open.bigmodel.cn/api/paas/v4/embeddings', {
method: 'POST',
headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${key}`},
body: JSON.stringify({ model: EMBED_MODEL, input: text}),
// 以前这里没有超时：上游挂起会拖住整条 /ask（前端要 120 秒才放弃）；与问答主链路同档，60 秒放弃
signal: AbortSignal.timeout(60000),
});
if (!res.ok) {
throw new Error(`embedding 请求失败：HTTP ${res.status}`);
}
const data = await res.json();
return data.data[0].embedding;
}

// RRF 融合键：同一页的文字块和插图块可共存（类型不同算两条），同页同类型
// 的两块合并成一条（只留 RRF 分数高的那块）。关键词门槛复用同一把 key，
// 判断"只来自关键词路"时与融合侧口径一致。
function rrfKeyOf(r) {
  return r.book + '|' + r.page_start + '-' + r.page_end + '|' +
    ((r.text || '').startsWith('【教材插图】') ? 'fig' : 'txt');
}
function rrfFuse(vecRows, kwRows, k = 60) {
  const map = new Map();
  const add = (rows) => rows.forEach((r, i) => {
    const key = rrfKeyOf(r);
    const e = map.get(key) || { row: r, score: 0 };
    e.score += 1 / (k + i + 1);
    map.set(key, e);
  });
  add(vecRows); add(kwRows);
  return [...map.values()].sort((a, b) => b.score - a.score).map((e) => e.row);
}

// 通用 2-gram：问题里常见、课本里到处都有的词，单靠它们匹配到的块不可信。
// 注意 gram 是 2 字切片，"是什么"的碎片（是什/么是）也要算通用。
const GENERIC_GRAMS = new Set([
  '什么', '怎么', '多少', '公式', '定理', '哪些', '没有', '可以',
  '的是', '是什', '么是', '意思', '解释', '求出', '下列', '已知',
  '一个', '这个', '那个', '如何', '请问', '一下', '如果', '我们',
  '是谁', '在哪', '时候', '这样', '那样', '为什', '有没', '不能',
]);
// 某块正文命中了问题里的哪些 gram（纯函数，可离线测）：与 dao.kbKeywordSearch
// 的 ILIKE %gram% 等价（gram 只含中英数，无 LIKE 通配符；大小写不敏感）。
function matchedGrams(text, grams) {
  const t = String(text || '').toLowerCase();
  return (grams || []).filter((g) => t.includes(String(g).toLowerCase()));
}
// 关键词独占块设门槛（纯函数，可离线测，2026-12-10 验收 Q2/Q3 引用杂根因修法）：
// 只来自关键词路的块（向量路按距离把它筛掉了，等于向量已判不相关），要求命中
// gram 数 ≥ 4 且至少含 1 个非通用 gram；达不到就丢弃，由向量路下一名补位。
// 两路都有的块不受影响（向量距离已把过关）。通用 gram 块被清掉后，真正的精确
// 术语匹配（card(A)、韦恩图、钪这种稀有 gram）不受影响——那正是关键词通道存在的意义。
function filterKeywordOnlyBlocks(fused, vecRows, grams) {
  const vecKeys = new Set((vecRows || []).map((r) => rrfKeyOf(r)));
  return (fused || []).filter((r) => {
    if (vecKeys.has(rrfKeyOf(r))) return true;
    const matched = matchedGrams(r.text, grams);
    if (matched.length < 4) return false;
    return matched.some((g) => !GENERIC_GRAMS.has(g));
  });
}

// 给 ai.js 用的内部检索：返回拼好的上下文 + 引用信息（书名/章节/页码）+ 标准问答命中
// 混合检索：向量（懂同义）+ 关键词（保精确术语）RRF 融合；
// 高频问答优先：问题向量与某道标准问答足够像（余弦距离 < 0.3）就直接采用标准答案；
// 任一失败都不炸，另一路照常工作，全失败才返回空（上层降级为普通问答）。
// 余弦距离阈值：低于此值视为高置信度命中，直接采用标准答案。
// 检索 query 带上文（M2 跑题根因修法 P0）：追问里常有“它/那/这个”这种指代，
// 单看本轮问题不知道指什么，检索就会按字面去别的主題——第二轮“那它的表示方法
// 有哪些”就是这么检出函数那章的。只用用户问题、不用 assistant 回答（上一轮回
// 答本身可能已跑题）；最近两条用户问题都带上（第 3 轮“举一个具体的例子”也要能
// 找回第 1 轮的“集合”）。本轮问题本身已有明确主题时，不带上文，避免旧主题污
// 染新问题。纯函数，可离线测。
const ANAPHORIC_RE = /[它他她这那其此]|还|另外|再/;
function needsRetrievalContext(question) {
  const q = (question || '').trim();
  if (!q) return false;
  return ANAPHORIC_RE.test(q) || q.length <= 12;
}
// 指代词检测（纯函数，2026-12-10 关卡 V2 用）：问题里含 这/那/其/此/它/他/她/
// 还/另外/再 这类回指词时，单看本题判不了它在问什么（“那它的表示方法有哪些”）；
// 关卡用它决定要不要给分类器拼上文消歧（有上文就拼，无上文就直接澄清），
// 不是无条件放行。注意不含长度判断——“今天天气怎么样”短但无指代词，仍要过分类器。
function isAnaphoricQuestion(question) {
  return ANAPHORIC_RE.test((question || '').trim());
}
function buildRetrievalQuery(question, historyMsgs) {
  const q = (question || '').trim();
  if (!q) return q;
  if (!needsRetrievalContext(q)) return q;
  const hist = Array.isArray(historyMsgs) ? historyMsgs : [];
  const users = hist
    .filter((m) => m && m.role === 'user' && typeof m.content === 'string' && m.content.trim() && m.content.trim() !== q)
    .map((m) => m.content.trim());
  if (!users.length) return q;
  return [...users.slice(-2), q].join(' ');
}
// 纯寒暄/闲聊判定（纯函数，可离线测）：整条消息只有打招呼、感谢、告别、
// 应答、问候身份这类话时，ai.js 直接跳过课本检索。
// 根因（2026-12-07 实测）：“你好”这种 2–4 字短文本的向量落在向量空间
// 中央，离最近的教材块只有 0.54–0.65，全在 0.65 门槛内，isOffTopic
// 拦不住（它只在全部向量行都被滤掉时才生效），于是打招呼也附了 4 条
// 无关来源。真题 top1 在 0.40–0.52，但和寒暄的 0.54 只差一点，收紧
// 门槛会弄坏真题（生物图片题的相关块在 0.607–0.632），所以用确定性
// 的整句匹配，不动距离逻辑。
// 只认整句：带了实质内容的不算（“你好，我想问集合的定义”照常检索）；
// 带图的不算（图片本身是题目，见 ai.js 的 imageUrl 守卫）。
const SMALL_TALK_TRIM_RE = /^[\s!！?？.。,.，、~～；;：:·…—\-\u{1F300}-\u{1F5FF}\u{1F600}-\u{1F64F}\u{1F680}-\u{1F6FF}\u{1F900}-\u{1F9FF}\u{2600}-\u{27BF}\u{FE0F}\u{200D}]+|[\s!！?？.。,.，、~～；;：:·…—\-\u{1F300}-\u{1F5FF}\u{1F600}-\u{1F64F}\u{1F680}-\u{1F6FF}\u{1F900}-\u{1F9FF}\u{2600}-\u{27BF}\u{FE0F}\u{200D}]+$/gu;
const SMALL_TALK_CORE_RE = /^(你好呀|您好呀|你好|您好|嗨呀|嗨|hello|hey|hi|早上好|中午好|下午好|晚上好|早安|晚安|午安|早|谢谢你|谢谢|多谢|感谢你|感谢|再见|拜拜|拜|回见|明天见|好的|好|嗯|哦|收到|知道了|明白了|没事|没问题|可以|行|okay|ok|在吗|在么|在不在|你是谁|你叫什么名字|你叫什么|你是ai吗|你是机器人吗|你是真人吗|你真厉害|你好厉害|你真棒|太棒了|厉害|哈哈哈|哈哈|呵呵|嘿嘿|我饿了|我累了|我困了|我渴了|我冷了|我热了|辛苦了|加油)$/i;
function isSmallTalk(text) {
  const t = (text || '').trim();
  if (!t) return false;
  const core = t.replace(SMALL_TALK_TRIM_RE, '');
  return SMALL_TALK_CORE_RE.test(core);
}
const FAQ_DISTANCE_THRESHOLD = parseFloat(process.env.FAQ_THRESHOLD) || 0.3;
// P1 相关性门槛（2026-11-28 标定，2026-12-05 由 0.6 放宽到 0.65）：向量检索的块按余弦距离过滤，距离超过此值视为不相关、不进 RRF。
// 标定数据（21 个问题 × top9，见 /tmp/kb_calib_results.json）：课内问题 top1 距离 0.32–0.52、
// 相关块最大 0.581；题外问题（天气/红烧肉/世界杯）top1 距离 0.71–0.75。阈值 0.6 取在两者
// 之间的空隙（0.58–0.71），既保住课内检索、又拦住明显跑题的块。注意：余弦距离不能
// 区分“题目在另一本没入库的书里”的情况（如点到直线距离公式在必修第二册），那类仍
// 会返回库内最接近的块，属已知局限。
// 2026-12-05 放宽原因：图片题 OCR 后的生物题（寄生虫致下肢水肿），真正相关的生物
// 块（第4章 细胞的物质输入和输出）距离在 0.607–0.632，全被 0.6 拦掉、整轮变无引用。
// 0.65 仍在空隙内（0.58–0.71），题外问题（≥0.71）照样拦得住。
const CHUNK_DISTANCE_THRESHOLD = parseFloat(process.env.KB_CHUNK_THRESHOLD) || 0.65;
// P1 相关性门槛（纯函数，可离线测）：向量块按余弦距离过滤，超过阈值的块不进 RRF。
function filterByDistance(rows, threshold = CHUNK_DISTANCE_THRESHOLD) {
  return (rows || []).filter((r) => typeof r.distance === 'number' && r.distance < threshold);
}
// P1 门槛第二道关（纯函数，可离线测）：向量检索成功且返回了原始结果、但全被门槛
// 滤掉、且无标准问答命中时，判定为题外问题。向量检索本身失败（vec 为空）时不判定，
// 保留纯关键词兜底。
function isOffTopic(vec, vecRowsRaw, vecRows, faq) {
  return !!(vec && (vecRowsRaw || []).length > 0 && (vecRows || []).length === 0 && !faq);
}
async function searchKbContext(question, topK = 5, profileId) {
// 向量链和关键词链互不依赖，并行跑（以前是串行等三段）；标准问答复用向量，拿到向量后再跑
const vecChain = (async () => {
try {
const vec = await embedQuery(question);
const vecRows = await dao.kbSearch(vec, topK + 4, profileId);
return { vec, vecRows };
} catch (e) {
console.warn('[rag] 向量检索失败，降级为纯关键词检索：', e.message);
return { vec: null, vecRows: [] };
}
})();
const kwChain = (async () => {
try {
return await dao.kbKeywordSearch(question, topK + 4, profileId);
} catch (e) {
console.warn('[rag] 关键词检索失败：', e.message);
return [];
}
})();
const [{ vec, vecRows: vecRowsRaw }, kwRows] = await Promise.all([vecChain, kwChain]);
// P1 相关性门槛：向量块按余弦距离过滤，超过阈值的块不进 RRF。
const vecRows = filterByDistance(vecRowsRaw);
// 头名距离：向量原始结果第一名的余弦距离（过滤前），供上层判断"干净查"的结果
// 是否够弱、要不要拼上文重查（2026-12-10 验收根因修法）；向量失败时为 null。
const topDistance = (vecRowsRaw.length && typeof vecRowsRaw[0].distance === 'number')
  ? vecRowsRaw[0].distance : null;
// 标准问答匹配：复用问题向量，不额外花钱再调一次 embedding
let faq = null;
if (vec) {
try {
const frows = await dao.kbFaqSearch(vec, profileId);
if (frows.length && frows[0].distance < FAQ_DISTANCE_THRESHOLD) faq = frows[0];
} catch (e) {
console.warn('[rag] 问答库检索失败：', e.message);
}
}
// P1 门槛的第二道关（2026-11-28 实测补漏）：只滤向量链不够。题外问题里“今天/天气”
// 这类常用词在课本里到处出现，关键词链照样能捞回一堆无关块，RRF 融合后照样进引用。
// 所以向量检索成功（vec 非空）且返回了原始结果、但全被门槛滤掉、且无标准问答命中时，
// 判定为题外问题，整轮不拼课本上下文（关键词链的结果也一并丢弃），上层降级为普通问答。
// 向量检索本身失败（vec 为空）时不走这条，仍保留纯关键词兜底。
if (isOffTopic(vec, vecRowsRaw, vecRows, faq)) {
return { context: '', refs: [], faq: null, topDistance };
}
// 命中标准问答时只留 2 块教材佐证（2026-10-22 优化）：标准答案已人工校准，
// 全量 5 块拼进去只是白烧 token、拖慢回答；没命中时保持 topK 不变
// 前言/导引块（page_start <= 0，无书页码）不进引用：那是写书的话（讲这本书怎么编），
// 不是知识点；混进来只会让回答去引一本"前言"、还占掉正经知识块的位置。
// 只有当所有命中块都是前言时才保留（免得整轮查课本落空）。
// 关键词独占块设门槛（2026-12-10 验收 Q2/Q3 引用杂根因修法）：通用词匹配的
// 无关块在这里被清掉，由向量路下一名补位；再进前言过滤和 topK 截断。
const fused = filterKeywordOnlyBlocks(rrfFuse(vecRows, kwRows), vecRows, dao.extractKeywordGrams(question));
const nonPreface = fused.filter((r) => r.page_start > 0);
const uniq = (nonPreface.length ? nonPreface : fused).slice(0, faq ? 2 : topK);
if (!uniq.length && !faq) return { context: '', refs: [], faq: null, topDistance };
const fmtPage = (r) => {
if (r.page_start <= 0) return '前言'; // 前言/导引块（PDF 前 7 页，无书页码）
return r.page_start === r.page_end? `第${r.page_start}页`: `第${r.page_start}-${r.page_end}页`;
};
// 每块正文前都带上真实出处标签，让 AI 引用时直接照抄真实书名和页码，不许自己编
const context = uniq
.map((r, i) => {
const where = [r.book, r.chapter, r.section].filter(Boolean).join('｜');
return `【教材来源${i + 1}】《${r.book}》${where}，${fmtPage(r)}：\n${r.text}`;
})
.join('\n\n');
const refs = uniq.map((r) => ({
book: r.book,
chapter: r.chapter,
section: r.section,
page_start: r.page_start,
page_end: r.page_end,
}));
return { context, refs, faq, topDistance };
}

router.get('/status', ah(async (req, res) => {
res.json({ count: await dao.kbCount(), model: EMBED_MODEL, dim: EMBED_DIM});
}));

// 知识库管理页：按书统计（书名/总块数/图片块数/首次入库/最近入库）
router.get('/books', ah(async (req, res) => {
const books = await dao.kbBookStats();
res.json({ books: books.map((b) => ({
book: b.book,
chunks: b.chunks,
fig_chunks: b.fig_chunks,
text_chunks: b.text_chunks,
first_ingest: b.first_ingest,
last_ingest: b.last_ingest,
}))});
}));

// 知识库管理页：点书名展开，按书分页列块（章节/节/页码/正文摘要）。
// book 走路径参数（前端 encodeURIComponent），limit 1..100 默认 20，offset >= 0 默认 0。
router.get('/books/:book/chunks', ah(async (req, res) => {
const book = (req.params.book || '').trim();
if (need(res, book, 'book 必填')) return;
const limit = Math.min(100, Math.max(1, parseInt(req.query.limit, 10) || 20));
const offset = Math.max(0, parseInt(req.query.offset, 10) || 0);
const r = await dao.kbBookChunks(book, limit, offset);
res.json({ book, total: r.total, chunks: r.chunks });
}));

// 知识库管理页：删除整本书。危险操作，前端必须二次确认。
// book 走 query（给前端 del helper 用），也兼容 body。
router.delete('/books', ah(async (req, res) => {
const book = (req.query.book || (req.body || {}).book || '').trim();
if (need(res, book, 'book 必填')) return;
const n = await dao.kbDeleteBook(book);
res.json({ deleted: n, book});
}));

router.post('/ingest', ah(async (req, res) => {
const { chunks, clear} = req.body || {};

// 先完整校验请求，再执行清空等有副作用的操作。
// 否则 clear=true 配合空 chunks 或无效 embedding 会导致知识库被清空后才返回 400。
if (need(res, Array.isArray(chunks) && chunks.length, 'chunks 不能为空')) return;
if (chunks.length > 100) {
return res.status(400).json({ error: '单次最多 100 块，请分批入库'});
}
for (const c of chunks) {
if (!c || typeof c.text !== 'string' || !c.text.trim() ||
!Array.isArray(c.embedding) || c.embedding.length !== EMBED_DIM ||
!c.embedding.every((v) => Number.isFinite(v))) {
return res.status(400).json({ error: '某块缺少有效 text，或 embedding 不是 2048 维有限数值数组'});
}
}
// clear=true 时，删除旧库和写入新块作为一个事务；插入失败会回滚，不会留下空库。
const n = clear === true
  ? await dao.kbReplaceBatch(chunks)
  : await dao.kbInsertBatch(chunks);
res.json({ inserted: n, total: await dao.kbCount()});
}));

// 高频问答入库：POST /api/kb/faq/ingest body: { items: [{book, chapter, question, answer, page_start, page_end, embedding}] }
// 问答是人工校准的，一次只加几条；去重靠人工，接口只做追加。
router.post('/faq/ingest', ah(async (req, res) => {
const { items } = req.body;
if (need(res, Array.isArray(items) && items.length, 'items 不能为空')) return;
if (items.length > 50) {
return res.status(400).json({ error: '单次最多 50 条，请分批入库'});
}
for (const c of items) {
if (!c.question || !c.answer ||!Array.isArray(c.embedding) || c.embedding.length!== EMBED_DIM) {
return res.status(400).json({ error: '某条缺少 question/answer，或 embedding 维度不是 2048'});
}
}
const n = await dao.kbFaqInsertBatch(items);
res.json({ inserted: n });
}));

router.post('/search', ah(async (req, res) => {
const { question, topK, profileId} = req.body;
if (need(res, question && question.trim(), 'question 不能为空')) return;
const vec = await embedQuery(question.trim());
const rows = await dao.kbSearch(vec, Math.min(topK || 5, 10), profileId);
res.json({
chunks: rows.map((r) => ({
book: r.book,
chapter: r.chapter,
section: r.section,
page_start: r.page_start,
page_end: r.page_end,
text: r.text,
distance: r.distance,
})),
});
}));

module.exports = router;
module.exports.searchKbContext = searchKbContext;
module.exports.buildRetrievalQuery = buildRetrievalQuery;
module.exports.needsRetrievalContext = needsRetrievalContext;
module.exports.isAnaphoricQuestion = isAnaphoricQuestion;
module.exports.filterByDistance = filterByDistance;
module.exports.isOffTopic = isOffTopic;
module.exports.isSmallTalk = isSmallTalk;
module.exports.rrfFuse = rrfFuse;
module.exports.rrfKeyOf = rrfKeyOf;
module.exports.matchedGrams = matchedGrams;
module.exports.filterKeywordOnlyBlocks = filterKeywordOnlyBlocks;
module.exports.GENERIC_GRAMS = GENERIC_GRAMS;
module.exports.CHUNK_DISTANCE_THRESHOLD = CHUNK_DISTANCE_THRESHOLD;
