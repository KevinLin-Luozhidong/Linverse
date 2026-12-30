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
// 问题核心词规范化与 dao 关键词 gram 共用同一份（见 questionCore.js 头注释）
const { normalizeQuestionCore, coreGrams } = require('../questionCore');
const { ah, need} = require('./helpers');
const { createKbPdfHandler } = require('../kbPdfProxy');
const { KB_PDFS } = require('../kbPdfs');
const { bookSubjectRank } = require('../subjectOrder');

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
    const e = map.get(key) || { row: r, score: 0, texts: [] };
    e.score += 1 / (k + i + 1);
    // 代表文本必须承载全部命中内容的正文（2026-12-10 第四轮 GPT 裁决 P0-2）：
    // 同页合并只留一行时，把各行正文都拼进代表文本，分数不再挂到只含其中
    // 一行正文的条目上——否则 2626 的列举法定义正文会被 2627 挤掉、2646 的
    // 关键词命中会被记到只含 2644 正文的条目上。相同正文去重，顺序按命中先后。
    // bodyParts 保留合并前的正文边界（第五轮原文核验用：命中不得跨原始 chunk 拼凑）。
    const t = String(r.text || '');
    if (t && !e.texts.includes(t)) e.texts.push(t);
    map.set(key, e);
  });
  add(vecRows); add(kwRows);
  return [...map.values()].sort((a, b) => b.score - a.score).map((e) => (
    { ...e.row, text: e.texts.join('\n'), bodyParts: e.texts.slice() }
  ));
}

// 展示身份（第五轮 GPT-A 裁决 C2）：book/chapter/section/pageStart/pageEnd。
// 字符串做 NFC、空白规范化；页码转数值，缺失结束页按起始页处理；保留版本和
// 册次，不做书名模糊合并。JSON.stringify 后的字符串即身份键。
function identityKeyOf(r) {
  const s = (v) => String(v ?? '').normalize('NFC').replace(/\s+/g, '');
  const ps = Number(r && r.page_start);
  const pe = Number(r && r.page_end);
  const start = Number.isFinite(ps) ? ps : 0;
  const end = Number.isFinite(pe) ? pe : start;
  return JSON.stringify([s(r && r.book), s(r && r.chapter), s(r && r.section), start, end]);
}

// 在 topK 截断前按展示身份归并（第五轮 GPT-A 裁决 C2 根治层）：同身份的
// fig/txt、同页不同命中行合成一条，保留全部正文片段与片段边界（bodyParts），
// 不得只留第一块正文。[24,24] 与 [24,25] 是不同范围，不能仅因同起页合并。
// 返回归并后的行数组（顺序按首次出现）。
function mergeSourcesByIdentity(rows) {
  const map = new Map();
  for (const r of rows || []) {
    const key = identityKeyOf(r);
    const parts = Array.isArray(r.bodyParts) && r.bodyParts.length
      ? r.bodyParts.map((t) => String(t || '')).filter(Boolean)
      : (String(r.text || '') ? [String(r.text)] : []);
    const e = map.get(key);
    if (!e) {
      map.set(key, { row: r, texts: parts.slice() });
    } else {
      for (const t of parts) if (!e.texts.includes(t)) e.texts.push(t);
    }
  }
  return [...map.values()].map(({ row, texts }) => ({
    ...row,
    text: texts.join('\n'),
    bodyParts: texts.slice(),
  }));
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
// gram 数达标且至少含 1 个非通用 gram；达不到就丢弃，由向量路下一名补位。
// 两路都有的块不受影响（向量距离已把过关）。通用 gram 块被清掉后，真正的精确
// 术语匹配（card(A)、韦恩图、钪这种稀有 gram）不受影响——那正是关键词通道存在的意义。
// 门槛随 gram 总数缩放（2026-12-11 盖斯定律修复，星驰 GPT 裁决 2）：剥套话后
// “盖斯定律”只剩 3 个 gram，固定 ≥4 会把定义块永远挡在关键词路外；改
// need=max(2,min(4,grams.length))——2 gram 须全中、3 gram 须全中、4 gram 起
// 封顶 4。0/1 gram 时信息量太低，关键词独占块全拒（保守，向量路照常）。
// “至少一个非通用 gram”护栏保留：全通用 gram 命中的块仍不可信。
function filterKeywordOnlyBlocks(fused, vecRows, grams) {
  const vecKeys = new Set((vecRows || []).map((r) => rrfKeyOf(r)));
  const gramList = grams || [];
  const need = Math.max(2, Math.min(4, gramList.length));
  return (fused || []).filter((r) => {
    if (vecKeys.has(rrfKeyOf(r))) return true;
    if (gramList.length < 2) return false;
    const matched = matchedGrams(r.text, gramList);
    if (matched.length < need) return false;
    return matched.some((g) => !GENERIC_GRAMS.has(g));
  });
}

// 给 ai.js 用的内部检索：返回拼好的上下文 + 引用信息（书名/章节/页码）+ 标准问答命中
// 混合检索：向量（懂同义）+ 关键词（保精确术语）RRF 融合；
// 高频问答优先：问题向量与某道标准问答足够像（余弦距离 < 0.3）就直接采用标准答案；
// 任一失败都不炸，另一路照常工作，全失败才返回空（上层降级为普通问答）。
// 余弦距离阈值：低于此值视为高置信度命中，直接采用标准答案。
// 检索 query 带上文（M2 跑题根因修法 P0，第二轮 GPT 终审修订）：追问里常有“它/那/这个”这种指代，
// 单看本轮问题不知道指什么，检索就会按字面去别的主題——第二轮“那它的表示方法
// 有哪些”就是这么检出函数那章的。只用用户问题、不用 assistant 回答（上一轮回
// 答本身可能已跑题）；不再无条件拼最近两条用户问题——resolveFollowUp 优先承接
// 最近明确的用户主题及必要追问链（确立主题的那轮原问题＋本轮），本轮明确换题
// 时用本轮，没有可确认先行词时不猜、走澄清。纯函数，可离线测。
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
// 显式主题抽取（纯函数，2026-12-10 第二轮修复，GPT 终审裁决）：
// 含“那／这／再”不等于题意缺失——“那函数的表示方法有哪些”已明确给出函数，
// 应以本轮主题为准；“那它的表示方法有哪些”只剩代词，才需要确认先行词。
// 做法：去掉代词与提问套话（表示方法/定义/是什么/有哪些/怎么……）后，
// 还剩实质字词的算有显式主题，返回剩下的主题词；只剩套话的返回 ''。
// 注意：这只是“有没有明确主题”的判定，不做语义理解；真正含糊的短句
// （如“举一个具体的例子”）仍走上文承接或澄清。
const TOPIC_SCAFFOLD_RES = [
  /举一个具体的例子/g, /具体的例子/g, /表示方法/g, /表示法/g,
  /怎么证|如何证|求证|试证/g, /为什么成立/g, /是什么/g, /有哪些/g,
  /是多少/g, /定义/g, /证明/g, /推导/g, /怎么|如何|为什么|为何/g,
  /意思|解释/g, /举例|例子/g, /请|讲讲|说说|谈谈|介绍|列举|列出/g,
  /详细|具体|一个|一下|一遍/g, /有没有/g,
];
const TOPIC_GENERIC_CHARS = new Set([...'的是吗呢啊吧呀个么什怎哪谁几多还再这那它他她其此请上在有与和及等找讲说谈']);
function extractTopicNoun(question) {
  let s = (question || '').trim();
  if (!s) return '';
  for (const re of TOPIC_SCAFFOLD_RES) s = s.replace(re, '');
  s = s.replace(/[\s？?。!！，、；：:·…—\-~～()（）《》"“”‘’]/g, '');
  let topic = '';
  for (const ch of s) if (!TOPIC_GENERIC_CHARS.has(ch)) topic += ch;
  return topic;
}
// 追问所指消解（纯函数，2026-12-10 第二轮修复，GPT 终审裁决）：
// 保留只使用用户历史的原则，优先承接最近明确的用户主题及必要追问链，
// 不再无条件拼最近两条用户问题。返回：
//  - resolved：所指已确认。topic 为主题词；topicQuestion 为确立该主题的那轮
//    用户原问题（本轮明确换题时就是本轮）；query 为首次检索用的 query。
//  - clarify：没有可确认的先行词（无历史、只有 assistant 历史、历史只有
//    含糊追问），须进入澄清，不能凭 FAQ 猜主题。
function resolveFollowUp(question, historyMsgs) {
  const q = (question || '').trim();
  const currentTopic = extractTopicNoun(q);
  if (currentTopic) return { status: 'resolved', topic: currentTopic, topicQuestion: q, query: q };
  const hist = Array.isArray(historyMsgs) ? historyMsgs : [];
  const users = hist
    .filter((m) => m && m.role === 'user' && typeof m.content === 'string' && m.content.trim() && m.content.trim() !== q)
    .map((m) => m.content.trim());
  for (let i = users.length - 1; i >= 0; i--) {
    const t = extractTopicNoun(users[i]);
    if (t) return { status: 'resolved', topic: t, topicQuestion: users[i], query: users[i] + ' ' + q };
  }
  return { status: 'clarify', topic: '', topicQuestion: '', query: q };
}
function buildRetrievalQuery(question, historyMsgs) {
  const q = (question || '').trim();
  if (!q) return q;
  if (!needsRetrievalContext(q)) return q;
  return resolveFollowUp(q, historyMsgs).query;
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
// 探针 C 门禁（第六轮 GPT-B 裁决 4，候选 1）：元素名类问题须类型一致且原子序数
// 集合完整一致；子集／超集／部分重合均拒绝。第 1 名被拒后本轮置 faq=null，
// 不顺手挑第 2 名；拒绝原因另记（faqGate），不得伪装成“距离未达阈值”。
// 本轮禁止再为单个元素名邻题追加 FAQ，也不批准全表 FAQ 绕行。
function isElementNameQuestion(text) {
  const t = String(text || '');
  return /元素/.test(t) && /(中文名|名称|名字|叫什么)/.test(t);
}
// 从元素序号表达中识别原子序数（带“号”的序号表达，如 106、107、108 号、
// 106 号、101–103 号）；页码、质量数、年份不算。区间只能在能可靠展开时
// 比较（两端都是数字的闭区间才展开）；不支持、含糊或开放范围写法
// （如“106 号以后”）一律返回 null（不可靠 → 不采用）。
function extractElementNumbers(text) {
  let t = String(text || '').normalize('NFC')
    .replace(/[０-９]/g, (ch) => String.fromCharCode(ch.charCodeAt(0) - 0xFEE0))
    .replace(/\s+/g, '');
  if (/\d{1,3}号(?:以后|以前|以上|以下|之后|之前)/.test(t)) return null;
  const nums = new Set();
  let found = false;
  for (const m of t.matchAll(/(\d{1,3})[至\-–—～~](\d{1,3})号/g)) {
    const a = Number(m[1]); const b = Number(m[2]);
    if (a > b || b - a > 20) return null;
    for (let n = a; n <= b; n++) nums.add(n);
    found = true;
  }
  for (const m of t.matchAll(/(\d{1,3}(?:[、,，]\d{1,3})*)号/g)) {
    for (const part of m[1].split(/[、,，]/)) nums.add(Number(part));
    found = true;
  }
  if (!found) return null;
  return [...nums].sort((a, b) => a - b);
}
function checkFaqElementGate(question, faqQuestion) {
  const qIsName = isElementNameQuestion(question);
  const fIsName = isElementNameQuestion(faqQuestion);
  if (!qIsName && !fIsName) return { allowed: true, reason: null };
  if (qIsName !== fIsName) return { allowed: false, reason: 'element-name-type-mismatch' };
  const qNums = extractElementNumbers(question);
  const fNums = extractElementNumbers(faqQuestion);
  if (qNums === null || fNums === null) return { allowed: false, reason: 'element-numbers-unparseable' };
  if (qNums.length !== fNums.length || !qNums.every((n) => fNums.includes(n))) {
    return { allowed: false, reason: 'element-numbers-mismatch' };
  }
  return { allowed: true, reason: null };
}
// FAQ 主题一致性门（纯函数，2026-12-11 盖斯定律修复，星驰 GPT 裁决 1 修正版）：
// 距离 < 0.3 只说明问句长得像，不说明问的是同一件事——“盖斯定律的内容是
// 什么？”与 FAQ“分离定律的内容是什么？”共享套话尾缀，距离 0.2518 被误
// 采用，教材名额 5→2 把真正的盖斯块砍掉。采用前再核主题：
//  1. 两边问题都剥问句套话尾缀取核心词（与 dao 关键词 gram 共用
//     normalizeQuestionCore）；任一核心为空 → 拒绝（防 includes('') 恒真）。
//  2. 关键限定冲突否决：对立限定词组里两边出现的集合必须完全一致，一方有
//     一方无、或不同（如有丝/无丝、热力学第一/第二、必修/选修）→ 拒绝。
//     这一步排在相似度之前：“有丝分裂的过程”与“无丝分裂的过程”2-gram
//     Jaccard 恰好 0.5，只看相似度会误放行。
//  3. 核心词一方包含另一方（如“孟德尔分离定律”⊃“分离定律”），或 2-gram
//     Jaccard ≥ 0.5，才算同一主题。
// 不动 0.3 距离阈值、不动 FAQ 数据；拒绝后不挑第 2 名（见 decideFaqAdoption）。
const FAQ_QUALIFIER_GROUPS = [
  ['有丝', '无丝'],
  ['第一', '第二', '第三', '第四'],
  // “选择性必修”含“必修”子串，匹配时先认长词并挖掉，再认必修/选修，
  // 否则选择性必修会被误读成同时带“必修”。
  ['选择性必修', '必修', '选修'],
  ['有氧', '无氧'],
  ['主动', '被动'],
  ['显性', '隐性'],
  ['原核', '真核'],
  ['上册', '下册'],
  ['酸性', '碱性'],
  ['氧化', '还原'],
  ['吸热', '放热'],
  ['增大', '减小'],
  ['升高', '降低'],
];
function qualifierSetOf(core, group) {
  let rest = String(core || '');
  const found = new Set();
  // 长词优先：先匹配并挖掉长限定词，短词才不会在长词内部重复命中
  for (const q of [...group].sort((a, b) => b.length - a.length)) {
    if (rest.includes(q)) {
      found.add(q);
      rest = rest.split(q).join('');
    }
  }
  return found;
}
function checkFaqTopicGate(question, faqQuestion) {
  const qCore = normalizeQuestionCore(question);
  const fCore = normalizeQuestionCore(faqQuestion);
  if (!qCore || !fCore) return { allowed: false, reason: 'faq-topic-empty-core' };
  for (const group of FAQ_QUALIFIER_GROUPS) {
    const qs = qualifierSetOf(qCore, group);
    const fs = qualifierSetOf(fCore, group);
    if (qs.size !== fs.size || [...qs].some((q) => !fs.has(q))) {
      return { allowed: false, reason: 'faq-topic-qualifier-conflict' };
    }
  }
  // 语序改述兜底（2026-12-11 离线重跑实测）：「集合的表示方法有哪些」与 FAQ
  // 「集合有哪些表示方法？」距离仅 0.038，却因「的/有哪些」位置不同被误拒。
  // 比较前挖掉这类虚词再比包含/Jaccard；限定词冲突已在上面先判，不受影响。
  const stripFiller = (s) => s.replace(/有哪些|的/g, '');
  const qCmp = stripFiller(qCore);
  const fCmp = stripFiller(fCore);
  if (!qCmp || !fCmp) return { allowed: false, reason: 'faq-topic-empty-core' };
  if (qCmp.includes(fCmp) || fCmp.includes(qCmp)) return { allowed: true, reason: null };
  const qGrams = coreGrams(qCmp);
  const fGrams = coreGrams(fCmp);
  let inter = 0;
  for (const g of qGrams) if (fGrams.has(g)) inter += 1;
  const union = qGrams.size + fGrams.size - inter;
  if (union > 0 && inter / union >= 0.5) return { allowed: true, reason: null };
  return { allowed: false, reason: 'faq-topic-mismatch' };
}
// FAQ 采用决策（纯函数）：距离 < 0.3 才候选；候选须过探针 C 元素门禁与
// 主题一致性门；第 1 名被拒后本轮不采用，不顺手挑第 2 名，拒绝原因记 faqGate。
function decideFaqAdoption(question, frows) {
  if (!Array.isArray(frows) || !frows.length) return { faq: null, faqGate: null };
  if (!(typeof frows[0].distance === 'number' && frows[0].distance < FAQ_DISTANCE_THRESHOLD)) {
    return { faq: null, faqGate: null };
  }
  const gate = checkFaqElementGate(question, frows[0].question);
  if (!gate.allowed) return { faq: null, faqGate: gate.reason };
  const topic = checkFaqTopicGate(question, frows[0].question);
  if (!topic.allowed) return { faq: null, faqGate: topic.reason };
  return { faq: frows[0], faqGate: null };
}
// Q10 目录豁免（第六轮 GPT-B 裁决 2）：仅限课次意图（“哪一课／第几课／课次”）
// ＋目录结构（独立“目录”标题行＋单元标题＋至少两条不同编号课名条目）＋
// 课名对应三重限定；目录占现有 1 个来源名额，不另开名额；不把“第 1 课”
// 写成“第 1 页”，也不把负页码冒充印刷页码（fmtPage 已对 page_start<=0 返回“前言”）。
function isLessonQuestion(text) {
  return /哪一课|第几课|课次/.test(String(text || ''));
}
function normalizeLessonName(s) {
  return String(s || '').replace(/[\s·•・]/g, '').replace(/[《》]/g, '');
}
function extractLessonName(question) {
  const name = String(question || '')
    .replace(/哪一课|第几课|课次|是|请问|[？?。]/g, '')
    .replace(/[《》]/g, '').trim();
  return normalizeLessonName(name);
}
// 目录块判定：page_start<=0；有独立“目录”标题行（去空白后即“目录”，
// 如“目\u2003录”）；有单元标题（第一单元等）；至少两条不同编号的课名条目
// （行首“数字＋课名”，名部取“/”之前；纯数字行是页码噪声，不算条目）。
function parseDirectoryBlock(row) {
  if (!row || !(row.page_start <= 0)) return null;
  const lines = String(row.text || '').split('\n').map((l) => l.trim()).filter(Boolean);
  const hasTitle = lines.some((l) => l.replace(/\s+/g, '') === '目录');
  if (!hasTitle) return null;
  const hasUnit = lines.some((l) => /第[一二三四五六七八九十百]+单元/.test(l));
  if (!hasUnit) return null;
  const entries = [];
  for (const l of lines) {
    const m = l.match(/^(\d+)\s+(.+)$/);
    if (!m) continue;
    const name = m[2].split('/')[0].trim();
    if (!name || /^\d+$/.test(name)) continue;
    entries.push({ num: Number(m[1]), name });
  }
  const distinctNums = new Set(entries.map((e) => e.num));
  if (entries.length < 2 || distinctNums.size < 2) return null;
  return { entries };
}
function directoryLessonMatch(dir, lessonName) {
  const target = normalizeLessonName(lessonName);
  if (!target) return null;
  for (const e of dir.entries) {
    if (normalizeLessonName(e.name) === target) return e.num;
  }
  return null;
}
// 课次问题的书册提示（第八轮 GPT 裁决 C-A）：取本轮问题或已确认对话主题里的
// 《…》书名。课名本身也常带《》号（《沁园春·长沙》是哪一课），只认像书名的那
// 个——须含“必修／选修／册”等书册字样；没有像书名的《》时返回 ''（无提示）。
function extractBookHint(question, topicQuestion) {
  const text = [question, topicQuestion].filter(Boolean).join('\n');
  for (const m of String(text).matchAll(/《([^》]{2,40})》/g)) {
    const t = m[1].trim();
    if (/必修|选修|册/.test(t)) return t;
  }
  return '';
}
// 全库目录精确匹配＋书册提示过滤＋去重（第八轮 GPT 裁决 C-A）：
// - unique：唯一书册、唯一课次，含 row（该书目录行）、lessonNo、book。
// - multiBook：多本书同名，books 列各书 {book, lessonNo, row}——不按相关度选一本。
// - conflict：同一本书内同课名对应多个不同课次，books 列各课次。
// - none：无精确命中。
// 同书重复目录块（同一本书、同一课次）去重为一本；书册提示只看提示的书。
function queryDirectoryForLesson(dirRows, lessonName, bookHint) {
  const target = normalizeLessonName(lessonName);
  if (!target) return { status: 'none' };
  const normBook = (s) => String(s || '').replace(/\s+/g, '');
  const hint = bookHint ? normBook(bookHint) : '';
  const byBook = new Map(); // book -> Map<lessonNo, row>
  for (const row of dirRows || []) {
    const dir = parseDirectoryBlock(row);
    if (!dir) continue;
    if (hint) {
      const nb = normBook(row.book);
      if (!(nb === hint || nb.includes(hint) || hint.includes(nb))) continue;
    }
    const num = directoryLessonMatch(dir, target);
    if (num == null) continue;
    if (!byBook.has(row.book)) byBook.set(row.book, new Map());
    const m = byBook.get(row.book);
    if (!m.has(num)) m.set(num, row);
  }
  if (!byBook.size) return { status: 'none' };
  if (byBook.size === 1) {
    const [book, m] = [...byBook.entries()][0];
    const nums = [...m.keys()];
    if (nums.length === 1) {
      const lessonNo = nums[0];
      return { status: 'unique', lessonNo, book, row: m.get(lessonNo), lessonDisplay: lessonName };
    }
    return { status: 'conflict', books: nums.map((n) => ({ book, lessonNo: n, row: m.get(n) })) };
  }
  const books = [];
  byBook.forEach((m, book) => {
    [...m.keys()].forEach((n) => books.push({ book, lessonNo: n, row: m.get(n) }));
  });
  return { status: 'multiBook', books };
}
// Q13 同页图文绑定（第六轮 GPT-B 裁决 3A）：选中来源含图片描述片段时，批量补取
// 其同身份文字块（同书同册同章同节同起止页、仅单页 [p,p]、不增名额、不重排
// 编号；context 与 sentSources 同步补入）。多个同身份文字块去重后全部保留，
// 各自维持原始 bodyParts 边界（不把跨块拼接后的内容当作一段原文命中）。
// 不补相邻页、其他册、整章或整书；纯文字来源没有该补取动作。
// 补取失败时 warn 后继续，不炸检索。返回补入统计（块数、输入增量）。
async function supplementSamePageText(uniq, profileId) {
  const stats = { supplementedSources: 0, supplementedBlocks: 0, addedChars: 0 };
  const normNoSpace = (s) => String(s || '').normalize('NFC').replace(/\s+/g, '');
  for (const r of uniq) {
    const parts = Array.isArray(r.bodyParts) && r.bodyParts.length
      ? r.bodyParts.slice()
      : (String(r.text || '') ? [String(r.text)] : []);
    const hasFig = parts.some((p) => String(p).startsWith('【教材插图】'));
    if (!hasFig) continue;
    if (r.page_start !== r.page_end) continue;
    let rows;
    try {
      rows = await dao.kbChunksByIdentity({ book: r.book, chapter: r.chapter, section: r.section, page_start: r.page_start, page_end: r.page_end, profileId });
    } catch (e) {
      console.warn('[rag] 同页文字补取失败，跳过该来源：', e.message);
      continue;
    }
    const existing = new Set(parts.map(normNoSpace));
    const added = [];
    for (const row of rows || []) {
      const t = String(row.text || '');
      if (!t.trim()) continue;
      if (existing.has(normNoSpace(t))) continue;
      existing.add(normNoSpace(t));
      added.push(t);
    }
    if (!added.length) continue;
    if (!Array.isArray(r.bodyParts)) r.bodyParts = parts;
    for (const t of added) r.bodyParts.push(t);
    r.text = [String(r.text || ''), ...added].filter(Boolean).join('\n');
    stats.supplementedSources += 1;
    stats.supplementedBlocks += added.length;
    stats.addedChars += added.reduce((a, t) => a + t.length, 0);
  }
  return stats;
}
// 第七轮跟进（2026-12-10，父级直接定，提示词侧小修）：FAQ 已采用时，发给模型的
// context 里图片块正文只留开头 300 码点（表格身份＋样例格），全文略去。根因：Q7
// 的两块周期表图片全文约 9.8k 字，FAQ 答案（id=97 校准行）本身就是完整回答；
// 巨表全文进提示词后小模型（glm-4v-flash）被带偏，先答对一句再整段倾倒至 1024
// token 截断、或直接回显提示词尾巴，判 abnormal 掉备用线。只动发给模型的 context
// 字符串；sentSources（核验用）与 refs（引用候选）不动；无 FAQ 时不截——Q13 找
// 词要靠矩阵全文。300 码点内含表名、每格字段说明与若干样例格，足够模型认出这张表。
const FAQ_IMAGE_HEAD_CP = 300;
function trimImageBlockForFaq(text) {
  const t = String(text || '');
  if (!t.includes('【教材插图】')) return t;
  const cp = Array.from(t);
  if (cp.length <= FAQ_IMAGE_HEAD_CP) return t;
  return cp.slice(0, FAQ_IMAGE_HEAD_CP).join('') + '……（表格全文略）';
}
async function searchKbContext(question, topK = 5, profileId, opts = {}) {
const topicQuestion = opts && opts.topicQuestion ? String(opts.topicQuestion) : '';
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
// 目录链（第八轮 GPT 裁决 C-A）：课次问题时与向量／关键词链并行跑全库目录精确
// 匹配，书册提示来自本轮问题或已确认对话主题；目录机会须在 isOffTopic 提前
// 返回之前获得执行机会。失败时降级为无目录证据，不炸检索。
const dirChain = isLessonQuestion(question) ? (async () => {
try {
const lessonName = extractLessonName(question);
const bookHint = extractBookHint(question, topicQuestion);
const rows = await dao.kbDirectoryBlocks(profileId);
return { lessonName, bookHint, rows };
} catch (e) {
console.warn('[rag] 目录块取回失败，目录证据降级：', e.message);
return null;
}
})() : null;
const [{ vec, vecRows: vecRowsRaw }, kwRows, dirData] = await Promise.all([vecChain, kwChain, dirChain || Promise.resolve(null)]);
// 目录证据（检索侧已做全库精确歧义检查）：供提示词（buildFinalQuestion）与
// 路由层正文输出门（resolveLessonEvidence）共用；所有返回路径都带上它。
let directoryEvidence = null;
if (dirData && dirData.lessonName) {
  directoryEvidence = queryDirectoryForLesson(dirData.rows, dirData.lessonName, dirData.bookHint);
}
// P1 相关性门槛：向量块按余弦距离过滤，超过阈值的块不进 RRF。
const vecRows = filterByDistance(vecRowsRaw);
// 头名距离：向量原始结果第一名的余弦距离（过滤前），供上层判断"干净查"的结果
// 是否够弱、要不要拼上文重查（2026-12-10 验收根因修法）；向量失败时为 null。
const topDistance = (vecRowsRaw.length && typeof vecRowsRaw[0].distance === 'number')
  ? vecRowsRaw[0].distance : null;
// 标准问答匹配：复用问题向量，不额外花钱再调一次 embedding
// 前两名距离一并取回（dao.kbFaqSearch limit=2）：只作重查日志/诊断用，
// 采用判定仍只看第 1 名 < 0.3，不动阈值（GPT 第二轮证据缺口）。
let faq = null;
let supplementStats = null;
let faqDistances = null;
let faqGate = null;
if (vec) {
try {
const frows = await dao.kbFaqSearch(vec, profileId, 2);
if (frows.length) faqDistances = frows.slice(0, 2).map((r) => r.distance);
const adopted = decideFaqAdoption(question, frows);
faq = adopted.faq;
faqGate = adopted.faqGate;
if (faqGate) console.log('[rag] FAQ 采用门禁拒绝', JSON.stringify({ reason: faqGate, question: question.slice(0, 60), faqQuestion: (frows[0].question || '').slice(0, 60), distance: frows[0].distance }));
} catch (e) {
console.warn('[rag] 问答库检索失败：', e.message);
}
}
// P1 门槛的第二道关（2026-11-28 实测补漏）：只滤向量链不够。题外问题里“今天/天气”
// 这类常用词在课本里到处出现，关键词链照样能捞回一堆无关块，RRF 融合后照样进引用。
// 所以向量检索成功（vec 非空）且返回了原始结果、但全被门槛滤掉、且无标准问答命中时，
// 判定为题外问题，整轮不拼课本上下文（关键词链的结果也一并丢弃），上层降级为普通问答。
// 向量检索本身失败（vec 为空）时不走这条，仍保留纯关键词兜底。
if (isOffTopic(vec, vecRowsRaw, vecRows, faq) && !(directoryEvidence && directoryEvidence.status !== 'none')) {
return { context: '', refs: [], faq: null, topDistance, faqDistances, faqGate, supplementStats, sentSources: [], directoryEvidence };
}
// 命中标准问答时只留 2 块教材佐证（2026-10-22 优化）：标准答案已人工校准，
// 全量 5 块拼进去只是白烧 token、拖慢回答；没命中时保持 topK 不变
// 前言/导引块（page_start <= 0，无书页码）不进引用：那是写书的话（讲这本书怎么编），
// 不是知识点；混进来只会让回答去引一本"前言"、还占掉正经知识块的位置。
// 只有当所有命中块都是前言时才保留（免得整轮查课本落空）。
// 关键词独占块设门槛（2026-12-10 验收 Q2/Q3 引用杂根因修法）：通用词匹配的
// 无关块在这里被清掉，由向量路下一名补位；再进前言过滤和 topK 截断。
const fused = filterKeywordOnlyBlocks(rrfFuse(vecRows, kwRows), vecRows, dao.extractKeywordGrams(question));
// Q10 目录豁免（第六轮 GPT-B 裁决 2；第八轮 GPT 裁决 C-A 补书册提示过滤）：
// 仅限课次意图；目录块须通过既有检索门槛（已在 fused 里），按融合原序混入候选、
// 占现有 1 个来源名额。有书册提示时只认提示的书（不能拿融合第一名当用户指定）。
let directoryLessonNo = null;
let directoryRow = null;
if (isLessonQuestion(question)) {
  const lessonName = extractLessonName(question);
  const bookHint = extractBookHint(question, topicQuestion);
  const normBook = (s) => String(s || '').replace(/\s+/g, '');
  const hint = bookHint ? normBook(bookHint) : '';
  if (lessonName) {
    for (const r of fused) {
      const dir = parseDirectoryBlock(r);
      if (!dir) continue;
      if (hint) {
        const nb = normBook(r.book);
        if (!(nb === hint || nb.includes(hint) || hint.includes(nb))) continue;
      }
      const num = directoryLessonMatch(dir, lessonName);
      if (num != null) {
        directoryRow = r; directoryLessonNo = num;
        console.log('[rag] 目录豁免命中', JSON.stringify({ lesson: lessonName, lessonNo: num, book: r.book, pages: `${r.page_start}-${r.page_end}` }));
        break;
      }
    }
  }
}
const nonPreface = fused.filter((r) => r.page_start > 0 || r === directoryRow);
// 第五轮 GPT-A 裁决 C2：展示身份归并发生在 topK 截断前，避免重复身份占名额；
// 合并保留全部正文片段（bodyParts），fig/txt 同身份合成一条。
const merged = mergeSourcesByIdentity(nonPreface.length ? nonPreface : fused);
const uniq = merged.slice(0, faq ? 2 : topK);
// 第八轮 GPT 裁决 C-A：目录证据行在既有名额内占位——目录块可能不进融合 top-9
// （检索侧旧豁免只“救”不“捞”），命中行须替换最低优先级普通候选；总名额不
// 增加，FAQ 存在时也遵守（名额仍为 faq ? 2 : topK）。
if (directoryEvidence && directoryEvidence.status !== 'none') {
  let rowsToSlot = [];
  if (directoryEvidence.status === 'unique' && directoryEvidence.row) rowsToSlot = [directoryEvidence.row];
  else if ((directoryEvidence.status === 'multiBook' || directoryEvidence.status === 'conflict') && Array.isArray(directoryEvidence.books)) rowsToSlot = directoryEvidence.books.map((b) => b.row).filter(Boolean);
  const quota = faq ? 2 : topK;
  const uniqKeys = new Set(uniq.map((r) => identityKeyOf(r)));
  for (const r of rowsToSlot) {
    if (uniqKeys.has(identityKeyOf(r))) continue;
    if (uniq.length < quota) uniq.push(r);
    else uniq[uniq.length - 1] = r; // 替换最低优先级普通候选
    uniqKeys.add(identityKeyOf(r));
  }
  // 目录证据的 sourceNo 在最终 uniq 确定后回填（与 context 编号一致）；
  // 行没进最终材料时不算可用证据（unique 降级为 none）。
  if (directoryEvidence.status === 'unique' && directoryEvidence.row) {
    const idx = uniq.findIndex((r) => identityKeyOf(r) === identityKeyOf(directoryEvidence.row));
    if (idx >= 0) directoryEvidence.sourceNo = idx + 1;
    else { directoryEvidence = { status: 'none' }; }
  }
}
// Q13 同页图文绑定（第六轮 GPT-B 裁决 3A）：选中来源含图片描述片段时，批量补取
// 其同身份文字块；补取失败 warn 后继续，不炸检索。
try {
  supplementStats = await supplementSamePageText(uniq, profileId);
} catch (e) {
  console.warn('[rag] 同页图文补取失败，继续用原检索结果：', e.message);
  supplementStats = null;
}
if (!uniq.length && !faq) return { context: '', refs: [], faq: null, topDistance, faqDistances, faqGate, supplementStats, sentSources: [], directoryEvidence };
const fmtPage = (r) => {
if (r.page_start <= 0) return '前言'; // 前言/导引块（PDF 前 7 页，无书页码）
return r.page_start === r.page_end? `第${r.page_start}页`: `第${r.page_start}-${r.page_end}页`;
};
// 每块正文前都带上真实出处标签，让 AI 引用时直接照抄真实书名和页码，不许自己编
// sentSources（第五轮 GPT-A 裁决 1）：实际发送给模型的核验材料——来源编号、
// 来源头（不带正文分隔符）、保留 RRF 合并前正文边界的 bodyParts。公开引用信息
// （refs）和存档候选仍用不带正文的 refs；FAQ 答案也作为其来源的一块正文证据。
const context = uniq
.map((r, i) => {
const where = [r.book, r.chapter, r.section].filter(Boolean).join('｜');
// FAQ 已采用时图片块正文只留开头（第七轮跟进，见 trimImageBlockForFaq）；
// sentSources 与 refs 不动，核验与引用照旧。
const body = faq ? trimImageBlockForFaq(r.text) : r.text;
return `【教材来源${i + 1}】《${r.book}》${where}，${fmtPage(r)}：\n${body}`;
})
.join('\n\n');
const refs = uniq.map((r, i) => ({
book: r.book,
chapter: r.chapter,
section: r.section,
page_start: r.page_start,
page_end: r.page_end,
sourceNo: i + 1, // 本轮原始来源编号：与 context 里【教材来源N】的 N 一致，核验与前端映射都靠它
}));
const sentSources = uniq.map((r, i) => {
const where = [r.book, r.chapter, r.section].filter(Boolean).join('｜');
const parts = Array.isArray(r.bodyParts) && r.bodyParts.length
  ? r.bodyParts.slice()
  : (String(r.text || '') ? [String(r.text)] : []);
return {
  sourceNo: i + 1,
  headerText: `【教材来源${i + 1}】《${r.book}》${where}，${fmtPage(r)}`,
  bodyParts: parts,
  extraHeaderTexts: [],
};
});
// FAQ 进同一来源登记表（2026-12-10 第二轮修复，GPT 终审裁决）：FAQ 有书名页码，
// 却一直没进返回的 refs 白名单，引用它时无法核验、存档。给它分配同套
// 【教材来源N】编号（排在教材块之后）并加入来源表；教材候选不能冒充 FAQ 的出处。
// 第五轮 GPT-A 裁决 C2：FAQ 与教材身份一致时共用一个 sourceNo，同步 faq.sourceNo；
// 章节或节为空时，仅在同书同范围存在唯一兼容条目时补齐归并；两个不同的非空章节不能强合。
if (faq) {
  const faqPage = (r) => {
    if (r.page_start <= 0) return '前言';
    return r.page_start === r.page_end ? `第${r.page_start}页` : `第${r.page_start}-${r.page_end}页`;
  };
  const faqHeader = (no) => `【候选教材资料｜教材来源${no}】\n出处：《${faq.book}》${faqPage(faq)}`;
  // 兼容条目：同书、同页码范围；章节/节任一为空时不强求该字段相等（FAQ 的
  // section 恒为空），但两个不同的非空章节/节不能强合。仅当唯一兼容时归并。
  const normStr = (v) => String(v ?? '').normalize('NFC').replace(/\s+/g, '');
  const normPage = (r, which) => {
    const v = Number(r[which]);
    return Number.isFinite(v) ? v : Number(r.page_start);
  };
  const compatible = (r) => {
    if (normStr(r.book) !== normStr(faq.book)) return false;
    if (normPage(r, 'page_start') !== normPage(faq, 'page_start')) return false;
    if (normPage(r, 'page_end') !== normPage(faq, 'page_end')) return false;
    for (const f of ['chapter', 'section']) {
      const a = normStr(r[f]);
      const b = normStr(faq[f]);
      if (a && b && a !== b) return false;
    }
    return true;
  };
  const cands = [];
  uniq.forEach((r, i) => { if (compatible(r)) cands.push(i); });
  const targetIdx = cands.length === 1 ? cands[0] : -1;
  if (targetIdx >= 0) {
    faq.sourceNo = refs[targetIdx].sourceNo;
    refs[targetIdx].faq = true;
    sentSources[targetIdx].bodyParts.push(String(faq.answer || ''));
    sentSources[targetIdx].extraHeaderTexts.push(faqHeader(faq.sourceNo));
  } else {
    faq.sourceNo = refs.length + 1;
    refs.push({
      book: faq.book,
      chapter: faq.chapter || '',
      section: '',
      page_start: faq.page_start,
      page_end: faq.page_end,
      sourceNo: faq.sourceNo,
      faq: true,
    });
    sentSources.push({
      sourceNo: faq.sourceNo,
      headerText: faqHeader(faq.sourceNo),
      bodyParts: [String(faq.answer || '')],
      extraHeaderTexts: [],
    });
  }
}
return { context, refs, faq, topDistance, faqDistances, faqGate, supplementStats, sentSources, directoryEvidence };
}

// 原书 PDF：GET /api/kb/pdf?book=<精确书名>。全局中间件先校验站点门与账号；
// handler 只按 33 本白名单映射私有 bucket object，并透传 Range 分段加载。
router.get('/pdf', createKbPdfHandler({ quotaFn: dao.consumePdfDownloadQuota }));

router.get('/status', ah(async (req, res) => {
res.json({ count: await dao.kbCount(), model: EMBED_MODEL, dim: EMBED_DIM});
}));

// 知识库管理页：按书统计（书名/总块数/图片块数/首次入库/最近入库）
router.get('/books', ah(async (req, res) => {
const rows = await dao.kbBookStats();
// 全站统一学科顺序（语文、数学、英语、物理、化学、生物…）排书单，
// 同科按白名单目录序（必修→选择性必修）；目录外书排最后、保持入库序。
const catalogIndex = new Map(KB_PDFS.map((entry, i) => [entry.book, i]));
const books = rows
  .map((b, i) => ({ b, i }))
  .sort((x, y) =>
    bookSubjectRank(x.b.book) - bookSubjectRank(y.b.book) ||
    (catalogIndex.get(x.b.book) ?? KB_PDFS.length) -
      (catalogIndex.get(y.b.book) ?? KB_PDFS.length) ||
    x.i - y.i)
  .map(({ b }) => b);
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
module.exports.trimImageBlockForFaq = trimImageBlockForFaq;
module.exports.isElementNameQuestion = isElementNameQuestion;
module.exports.extractElementNumbers = extractElementNumbers;
module.exports.checkFaqElementGate = checkFaqElementGate;
module.exports.checkFaqTopicGate = checkFaqTopicGate;
module.exports.decideFaqAdoption = decideFaqAdoption;
module.exports.isLessonQuestion = isLessonQuestion;
module.exports.extractLessonName = extractLessonName;
module.exports.extractBookHint = extractBookHint;
module.exports.queryDirectoryForLesson = queryDirectoryForLesson;
module.exports.parseDirectoryBlock = parseDirectoryBlock;
module.exports.directoryLessonMatch = directoryLessonMatch;
module.exports.supplementSamePageText = supplementSamePageText;
module.exports.buildRetrievalQuery = buildRetrievalQuery;
module.exports.needsRetrievalContext = needsRetrievalContext;
module.exports.isAnaphoricQuestion = isAnaphoricQuestion;
module.exports.extractTopicNoun = extractTopicNoun;
module.exports.resolveFollowUp = resolveFollowUp;
module.exports.filterByDistance = filterByDistance;
module.exports.isOffTopic = isOffTopic;
module.exports.isSmallTalk = isSmallTalk;
module.exports.rrfFuse = rrfFuse;
module.exports.rrfKeyOf = rrfKeyOf;
module.exports.identityKeyOf = identityKeyOf;
module.exports.mergeSourcesByIdentity = mergeSourcesByIdentity;
module.exports.matchedGrams = matchedGrams;
module.exports.filterKeywordOnlyBlocks = filterKeywordOnlyBlocks;
module.exports.GENERIC_GRAMS = GENERIC_GRAMS;
module.exports.CHUNK_DISTANCE_THRESHOLD = CHUNK_DISTANCE_THRESHOLD;
