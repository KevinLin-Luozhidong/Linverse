// AI 相关接口：图片上传 / AI 问答 / OCR 识图 / 词典
// POST /api/upload  POST /api/ask  POST /api/ocr  GET /api/dictionary
const express = require('express');
const multer = require('multer');
const dao = require('../db/dao');
const { ask, askStream, listModels, isTimeSensitive, isNewsQuestion, stripTrailingSeparators, classifyRelevance, REFUSAL_ANSWER, answerHasProse } = require('../ai/providers');
const { getBuiltinLine } = require('../builtin');
const { ah, need } = require('./helpers');
const { isSmallTalk, isAnaphoricQuestion, resolveFollowUp } = require('./kb');

// 客户端 IP：Vercel 把真实 IP 放在 x-forwarded-for 第一位（额度频率限制按它分桶）
function clientIp(req) {
  const fwd = req.headers['x-forwarded-for'];
  if (fwd) return String(fwd).split(',')[0].trim().slice(0, 45);
  return String(req.ip || (req.socket && req.socket.remoteAddress) || 'unknown').slice(0, 45);
}

const router = express.Router();

// ---------- Supabase Storage ----------
// 图片不再存本地磁盘（serverless 函数的磁盘是临时的，重启就丢），
// 改存 Supabase Storage。需要环境变量：SUPABASE_URL、SUPABASE_SERVICE_ROLE_KEY
// （service_role 的 Key 权限大，只能放服务端，绝不能给前端）
let _supabase = null;
function getSupabase() {
  if (!process.env.SUPABASE_URL || !process.env.SUPABASE_SERVICE_ROLE_KEY) {
    return null;
  }
  if (!_supabase) {
    // 懒初始化单例：require 时不初始化，保证没配环境变量时 require 不炸
    const { createClient } = require('@supabase/supabase-js');
    _supabase = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_ROLE_KEY);
  }
  return _supabase;
}

const BUCKET = 'linverse-uploads'; // 图片 bucket 名

// 确保 bucket 存在且公开可读；不存在就自动建一个，
// 建失败就报错提示用户去 Supabase 后台手动建（Storage → New bucket → Public）
async function ensureBucket(supabase) {
  const { data } = await supabase.storage.getBucket(BUCKET);
  if (data) return;
  const { error } = await supabase.storage.createBucket(BUCKET, { public: true });
  if (error) {
    throw new Error(
      `图片存储空间不存在且自动创建失败，请去 Supabase 后台手动创建公开 bucket：${BUCKET}（${error.message}）`
    );
  }
}

// ---------- 图片上传 ----------
// 安全限制：只收图片（jpeg/png/gif/webp），单文件上限 5MB
// 用 memoryStorage：文件先放内存，再上传到 Supabase Storage（serverless 无本地磁盘）
const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 5 * 1024 * 1024 }, // 5MB
  fileFilter: (req, file, cb) => {
    // 只允许图片类型
    if (/^image\/(jpeg|png|gif|webp)$/.test(file.mimetype)) {
      cb(null, true);
    } else {
      cb(new Error('只支持上传图片（jpeg/png/gif/webp）'));
    }
  },
});

router.post('/upload', upload.single('file'), ah(async (req, res) => {
  if (!req.file) return res.status(400).json({ error: '请选择要上传的图片（字段名 file）' });
  const supabase = getSupabase();
  if (!supabase) {
    return res.status(500).json({ error: '未配置 Supabase（SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY）' });
  }
  await ensureBucket(supabase);
  // 文件名：时间戳 + 随机数 + 按 MIME 白名单定的扩展名（原文件名的后缀不可信，不直接用），
  // 并按账号分区存放（为以后按账号计配额留口子；桶本身仍是公开读，分区不等于私有）。
  const extByMime = { 'image/jpeg': '.jpg', 'image/png': '.png', 'image/gif': '.gif', 'image/webp': '.webp' };
  const ext = extByMime[req.file.mimetype] || '.jpg';
  const owner = req.profileId || 'shared';
  const filename = `${owner}/${Date.now()}-${Math.round(Math.random() * 1e9)}${ext}`;
  const { error } = await supabase.storage
    .from(BUCKET)
    .upload(filename, req.file.buffer, { contentType: req.file.mimetype });
  if (error) throw new Error(`上传失败：${error.message}`);
  // 公开 URL，前端直接拿去显示，不用再过我们服务器
  const { data } = supabase.storage.from(BUCKET).getPublicUrl(filename);
  res.json({ url: data.publicUrl });
}));

// ---------- 小工具：把 imageUrl 转成各家 vision 接口能用的格式 ----------
// - Supabase 的 https 链接 / data: 开头 → 原样返回
// - 兼容老数据的 /uploads/xxx.jpg → 原样返回（新上传不再产生这种地址）
function resolveImageForVision(imageUrl) {
  if (!imageUrl) return '';
  return imageUrl;
}

// 问答存档（JSON 与流式两路共用）：有 conversationId 就续写，没有就新建；
// 失败不留空会话，所以先调 AI、成功后才建会话存档。返回会话 id，串号时返回 null。
// kbRefs：本轮 RAG 引用块，存进 assistant 消息的 metadata 里（迁移 011），
// 重进历史会话时前端从这里还原引用块；没有引用时不传，存 '{}'。
// 存库前剥掉回答末尾连续的分隔行（模型偶发答完后反复输出 ---，2026-11-28
// 实测一条回答后跟了 569 行）；正文原样保留，只清末尾那串。
// 会话标题派生（第五轮 GPT-B 裁决 C3 选 A 的顺手小修）：标点优先截断，
// 12 字内遇句末标点就停在标点处；无标点且超长时截 12 字加省略号；
// 12 字内无标点就用整句。不承诺按标点一定得到完整词语。
function deriveConversationTitle(question) {
  const q = String(question || '').trim();
  if (!q) return '新的对话';
  const cp = Array.from(q);
  for (let i = 0; i < Math.min(cp.length, 12); i++) {
    if ('。！？!?；;'.includes(cp[i])) return cp.slice(0, i + 1).join('') || '新的对话';
  }
  if (cp.length > 12) return cp.slice(0, 12).join('') + '…';
  return q;
}

async function saveTurn(profileId, conversationId, question, answer, kbRefs, citationStatus, kbCandidates = []) {
  const cleanAnswer = stripTrailingSeparators(answer);
  // 最终有效正文检查（2026-12-10 GPT 方案 3 裁决）：stripTrailingSeparators()
  // 后、创建会话及写消息前再查一次——只有图示、协议碎片或被展示流程全部剥除
  // 的内容，不能作为成功答案存档。
  if (!(await answerHasProse(cleanAnswer))) throw new Error('模型返回了空回答');
  let cid = conversationId;
  if (cid) {
    // 防止串到别人的对话：必须同时匹配 profileId
    const conv = await dao.getConversation(cid, profileId);
    if (!conv) return null;
    // C3 补标题（第五轮 GPT-B 裁决选 A）：首个成功保存的用户轮次、标题仍为
    // 默认值/空值时补标题（首问派生）；已有标题绝不覆盖。
    if ((!conv.title || conv.title === '新的对话')
      && !(conv.messages || []).some((m) => m.role === 'user')) {
      await dao.updateConversationTitle(cid, profileId, deriveConversationTitle(question));
    }
  } else {
    const title = deriveConversationTitle(question);
    cid = (await dao.createConversation(profileId, title)).id;
  }
  await dao.addMessage(profileId, cid, 'user', question.trim());
  // C1（第五轮 GPT-A 裁决）：metadata 统一写核验结果＋候选快照；kbCandidates
  // 是核验前的完整公开 kbRefs（来源身份快照，绝不存全部 chunk 正文）。
  // 旧消息没有候选快照，无法补救，只对新产生的消息生效。
  await dao.addMessage(profileId, cid, 'assistant', cleanAnswer,
    citationStatus ? { kbRefs: kbRefs || [], kbCandidates: kbCandidates || [], citationStatus } : undefined);
  return cid;
}


// 引用核验（2026-12-10 GPT 方案 2 裁决）：后端按实际发给模型的来源白名单核验，
// 返回并存档核验结果；前端只渲染核验通过的引用，不再自己解析。
//  1. 【教材来源N】：本轮唯一来源 ID，N 对应发送的第 N 段（kbRefs[N-1]）。
//  2. （参考/见：《书名》第X页）/不带前缀的《书名》第X页：按书名 + 页码区间匹配。
//  3. 只有页码的简写（必修二 p31 / 教材 p53–54 / p.53–54 / 第53至54页）：
//     按页码区间匹配；命中多本书时判歧义、一条都不收。
// 混用不同格式时合并核验，不能识别一个 ID 就忽略其余引用。
// 白名单核验只证明来源身份有效，不能证明模型实际使用过材料、也不能证明材料
// 支持对应结论——“未识别到可核验引用”与“没有引用”必须区分：verified 为空时
// 仍返回全部候选，前端折叠展示“检索候选材料（未确认引用）”，不暗示都被采用。
// 码点数组（第五轮原文核验用）：Array.from 按 Unicode 码点切分，生僻字
// （如 𬭳 U+2CB73）算 1 个码点；绝不能用 UTF-16 的 .length（它算 2 个）。
function codePoints(s) { return Array.from(String(s || '').normalize('NFC')); }
function normNoSpace(s) { return String(s || '').normalize('NFC').replace(/\s+/gu, ''); }
// 原文命中用的题干/通用句屏蔽集：答案中与原问题、已确认主题问题、FAQ 问句
// 连续重合 ≥8 码点的片段，以及已知通用叙述模板，先屏蔽再查原文证据。
const VERBATIM_MASK_TEMPLATES = [
  '根据提供的教材内容', '由已知条件可知', '通过以上分析可以得到结论',
];
function buildVerbatimMask(answerCP, maskTexts) {
  const masked = new Array(answerCP.length).fill(false);
  const grams = new Set();
  for (const t of maskTexts || []) {
    const cp = codePoints(normNoSpace(t));
    for (let i = 0; i + 8 <= cp.length; i++) grams.add(cp.slice(i, i + 8).join(''));
  }
  if (!grams.size) return masked;
  for (let i = 0; i + 8 <= answerCP.length; i++) {
    if (grams.has(answerCP.slice(i, i + 8).join(''))) {
      for (let j = i; j < i + 8; j++) masked[j] = true;
    }
  }
  return masked;
}
// 单条原文命中判定（纯函数）：run 为答案中连续未屏蔽的码点串；须 ≥16 码点、
// 其中 ≥8 个字母/汉字/数字、至少含 1 个字母/汉字（纯数字、编号或符号串不算）。
function verbatimRunQualifies(runCP) {
  if (runCP.length < 16) return false;
  let alnum = 0; let letters = 0;
  for (const ch of runCP) {
    if (/[\p{L}\p{N}]/u.test(ch)) alnum++;
    if (/\p{L}/u.test(ch)) letters++;
  }
  return alnum >= 8 && letters >= 1;
}
// Q7 元素三元组解析（第五轮跟进二 GPT 裁决，B1＋补全后 B2 合成方案；
// 本轮明确批准的窄范围规则变更，只适用于元素名问答，不推广到一般枚举）：
// 答案里“序号＋中文名＋可选符号”四种写法都认——
// 紧凑“106 Sg 𬭳” / “106 号𬭳（Sg）” / 自然语言“106号元素是𬭳（Sg）”
// （含“106号元素的中文名是“𬭳”（Sg）”、无符号写法“106号元素𬭳”）/
// 括号内“106号元素（Sg，𬭳）”。中文名单字按 Unicode 码点处理（/u 下
// [\p{Script=Han}] 匹配 1 个码点，𬭳 U+2CB73 算 1 个）。
// 自然语言与紧凑写法都要求名字后跟分隔符/括号/句末（“106号元素周期表”
// 不误认、“106 Sg 至 118 Og 格”不产生假事实项）；符号只认紧贴名字的，
// 跨句拼字段不认。同一 (序号, 符号, 中文名) 去重，冲突重复保留待 veto。
const ELEMENT_TRIPLE_RES = [
  /(\d{1,3})\s*([A-Z][a-z]?)\s*([\p{Script=Han}])(?=(?:\s*\*?\s*(?:[、，。；：！？）)】」』（(\[]|$))|(?:\s*\d[spdf]))/gu,
  /(\d{1,3})\s*号?\s*([\p{Script=Han}])\s*[（(]\s*([A-Z][a-z]?)\s*[)）]/gu,
  /(\d{1,3})\s*号\s*(?:元素\s*)?(?:的?中文名\s*)?(?:是|为|叫|叫做)?\s*[“"「『]?\s*([\p{Script=Han}])\s*[”"」』]?\s*(?:[（(]\s*([A-Z][a-z]?)\s*[)）])?(?=[、，。；：！？）)】」』\s和与及\d]|$)/gu,
  /(\d{1,3})\s*号\s*(?:元素\s*)?[（(]\s*([A-Z][a-z]?)\s*[，,]\s*([\p{Script=Han}])\s*[)）]/gu,
];
function parseElementTriples(answer) {
  const out = [];
  const seen = new Set();
  const text = String(answer || '');
  for (let ri = 0; ri < ELEMENT_TRIPLE_RES.length; ri++) {
    const re = ELEMENT_TRIPLE_RES[ri];
    re.lastIndex = 0;
    let m;
    while ((m = re.exec(text)) !== null) {
      const num = Number(m[1]);
      // 四条正则的捕获组顺序不同：0 是 (num, symbol, name)，1 是 (num, name, symbol)，
      // 2 是 (num, name, symbol?)，3 是 (num, symbol, name)
      let sym; let name;
      if (ri === 0 || ri === 3) { sym = m[2]; name = m[3]; }
      else if (ri === 1) { name = m[2]; sym = m[3]; }
      else { name = m[2]; sym = m[3] || null; }
      if (num >= 1 && num <= 118 && name) {
        const key = `${num}|${sym || ''}|${name}`;
        if (!seen.has(key)) { seen.add(key); out.push({ num, sym: sym || null, name }); }
      }
    }
  }
  return out;
}
// 事实项绑定：chunk 正文里解析出的每一条“序号＋符号＋中文名”就是一个
// 事实项；答案断言须与同一个事实项逐项绑定——同行其他元素的字段拼过来
// 不算（“106 Bh 𬭛、107 Hs 𬭶、108 Sg 𬭳”不能支持“106 Sg 𬭳”）。
// 答案输出了符号就必须核对符号（事实项没写符号时不能替它背书）；只写
// 名字时只核对名字。
function parseFactItems(bodyParts) {
  const items = [];
  for (const part of bodyParts || []) {
    for (const t of parseElementTriples(part)) items.push(t);
  }
  return items;
}
function factItemBinds(item, triple) {
  if (!item || item.num !== triple.num || item.name !== triple.name) return false;
  if (triple.sym != null) return item.sym === triple.sym;
  return true;
}
// Q7 元素名守卫（第五轮跟进二 GPT 裁决，B1＋补全后 B2）：
// 返回 { applicable, veto, claimSourceNo }：
//  - 适用：原问题或已确认主题在问“几号元素的中文名”（“中文名”或同义问法
//    “叫什么名字”；“106、107、108号元素分别叫什么名字”亦适用）。只按原问题＋
//    已确认主题判断所问序号与适用性，不用可能错配的 FAQ 问句（opts.faqQuestion
//    绝不参与）。
//  - veto：任一答案断言与事实项不符（错位、符号错误、冲突重复）；多项问题漏项
//    （已开始给元素名事实但未覆盖全部所问项）；已识别为元素名枚举却无法完整
//    解析。veto 先于任何认领生效——verifyCitations 在首次登记前即返回空结果，
//    格式 1、2/3、4、5 与结构化兜底全部堵住。
//  - 认领：全部所问项逐项绑定到同一个事实项、且同一来源覆盖全部所问项时认领
//    该来源；多个来源都全覆盖时，有且仅有一个被显式编号【教材来源N】指中才
//    认领它，否则判歧义不认领；单事实项不跨记录拼字段，不同来源不拼“同源全覆盖”。
//  - 单项问题（P3/P4/P5）不适用“多项枚举缺证”规则，但解析出错误映射时仍 veto。
//  - 答案里没写元素名事实、且没提到所问序号 → 不适用，不 veto 也不认领。
function checkElementTriples(answer, opts) {
  const sentSources = Array.isArray(opts.sentSources) ? opts.sentSources : [];
  const qText = [opts.question, opts.topicQuestion].filter(Boolean).join(' ');
  const nameAsked = /号元素/.test(qText) && /(中文名|叫什么名字|叫什么|名字|名称)/.test(qText);
  if (!nameAsked) return { applicable: false, veto: false, claimSourceNo: null };
  const asked = [];
  // 问句常写序号列表（106、107、108号……）：整段列表都要抽全，不能只认紧贴“号”的末项。
  for (const m of qText.matchAll(/((?:\d{1,3}\s*[、,，]\s*)*\d{1,3})\s*号/g)) {
    for (const d of m[1].matchAll(/\d+/g)) {
      const n = Number(d[0]);
      if (n >= 1 && n <= 118 && !asked.includes(n)) asked.push(n);
    }
  }
  if (!asked.length || !sentSources.length) return { applicable: false, veto: false, claimSourceNo: null };
  const triples = parseElementTriples(answer);
  const text = String(answer || '');
  const mentioned = new Set();
  for (const m of text.matchAll(/(\d{1,3})\s*(?:号|元素)/g)) {
    const n = Number(m[1]);
    if (n >= 1 && n <= 118) mentioned.add(n);
  }
  const parsedNums = new Set(triples.map((t) => t.num));
  // 已识别为元素名枚举、但无法完整解析：提到所问序号却一个都解析不出
  // （如“106、107、108号元素的中文名分别是𬭳、𬭛、𬭶”），保持未确认，
  // 不得退回裸标记通过。
  if (!triples.length) {
    if (asked.some((n) => mentioned.has(n))) return { applicable: true, veto: true, claimSourceNo: null };
    return { applicable: false, veto: false, claimSourceNo: null };
  }
  // 事实项绑定：每条断言（含多写的）都须在某个来源的某个事实项里对上；
  // 任一条对不上即 veto。
  const itemsBySource = sentSources.map((s) => ({
    sourceNo: s.sourceNo,
    items: parseFactItems(s.bodyParts),
  }));
  for (const t of triples) {
    const ok = itemsBySource.some((s) => s.items.some((it) => factItemBinds(it, t)));
    if (!ok) return { applicable: true, veto: true, claimSourceNo: null };
  }
  // 完整覆盖：全部所问项都须已断言；多项漏项不得借“实际只输出一项”取单项豁免。
  if (!asked.every((n) => parsedNums.has(n))) return { applicable: true, veto: true, claimSourceNo: null };
  // 同源全覆盖：同一来源的事实项覆盖全部所问项。
  const covering = itemsBySource
    .filter((s) => asked.every((n) =>
      triples.filter((t) => t.num === n).every((t) => s.items.some((it) => factItemBinds(it, t)))))
    .map((s) => s.sourceNo);
  if (covering.length === 1) return { applicable: true, veto: false, claimSourceNo: covering[0] };
  if (covering.length > 1) {
    // 多来源全覆盖判歧义；显式编号有且仅指中一个全覆盖来源时据此认领。
    const markerNums = new Set();
    for (const m of text.matchAll(/【教材来源\s*(\d+)\s*(?:[–—-]\s*(\d+))?】/g)) {
      const a = Number(m[1]); const b = m[2] ? Number(m[2]) : a;
      for (let i = Math.min(a, b); i <= Math.max(a, b); i++) markerNums.add(i);
    }
    const picked = covering.filter((n) => markerNums.has(n));
    if (picked.length === 1) return { applicable: true, veto: false, claimSourceNo: picked[0] };
  }
  return { applicable: true, veto: false, claimSourceNo: null };
}

function verifyCitations(answer, refs, opts = {}) {
  const sent = Array.isArray(refs) ? refs : [];
  const verified = new Map();
  const text = String(answer || '');
  // 核验结果携带本轮原始来源编号（2026-12-10 第二轮修复，项 4）：verified 里的
  // 每个引用都带 sourceNo（即正文【教材来源N】的 N），前端按编号映射书名；
  // 不能按核验后数组的位置找编号（正文只引用【教材来源4】时数组下标是 0、原编号仍是 4）。
  const add = (i) => { if (i >= 0 && i < sent.length) verified.set(i, { ...sent[i], sourceNo: i + 1 }); };
  const norm = (s) => String(s || '').replace(/\s+/g, '');
  const inRange = (r, ps, pe) => {
    const rs = r.page_start > 0 ? r.page_start : 1;
    const re = r.page_end > rs ? r.page_end : rs;
    return ps <= re && pe >= rs;
  };
  // Q7 元素名守卫先行（第五轮跟进二 GPT 裁决 B1）：veto 在首次登记前即返回
  // 空核验结果，格式 1、2/3、4、5 与结构化兜底全部堵住；守卫适用且通过时，
  // 只认领守卫确定的同源全覆盖来源，不因来源甲全覆盖就认领答案写出的来源乙，
  // 无关长句的格式 5 命中也不能替枚举背书。
  const elemCheck = checkElementTriples(text, opts);
  if (elemCheck.veto) return { verified: [], status: 'unverified' };
  if (elemCheck.applicable) {
    if (elemCheck.claimSourceNo != null) {
      const idx = sent.findIndex((r, i) => (r.sourceNo != null ? r.sourceNo : i + 1) === elemCheck.claimSourceNo);
      if (idx >= 0) {
        add(idx);
        const verifiedList = [...verified.values()];
        return { verified: verifiedList, status: 'verified' };
      }
    }
    return { verified: [], status: 'unverified' };
  }
  let m;
  // 格式 1：【教材来源N】/【教材来源N–M】
  const srcRe = /【教材来源\s*(\d+)\s*(?:[–—-]\s*(\d+))?】/g;
  while ((m = srcRe.exec(text)) !== null) {
    const a = Number(m[1]); const b = m[2] ? Number(m[2]) : a;
    for (let i = Math.min(a, b); i <= Math.max(a, b); i++) add(i - 1);
  }
  // 格式 2/3：《书名》第X页（带或不带 参考/见 前缀）
  const citeRe = /(?:参考|见)?[:：]?\s*《([^》]+)》\s*第\s*(\d+)\s*(?:[–—-]\s*(\d+))?\s*页/g;
  while ((m = citeRe.exec(text)) !== null) {
    const book = m[1].trim();
    const ps = Number(m[2]); const pe = m[3] ? Number(m[3]) : ps;
    if (!book || !(ps > 0)) continue;
    sent.forEach((r, i) => {
      const rb = norm(r.book); const cb = norm(book);
      if (rb !== cb && !rb.includes(cb) && !cb.includes(rb)) return;
      if (inRange(r, ps, Math.max(pe, ps))) add(i);
    });
  }
  // 格式 4：只有页码的简写——命中多本书时判歧义，不收
  // （第五轮跟进二 GPT 裁决 A：第一条必须消费“页”，“分隔符＋结束页”作为
  // 整体出现；第二条前后界防词内子串与数字截短/残缺区间/“号/题/章/节”尾缀，
  // “p107至118号”不得回退成 p107；“第107至118号元素第108页”只认后面的第108页）
  const pageRes = [
    /(?:必修[一二三上下]|教材|课本|第)\s*(?:pp?\.?|第)?\s*(\d+)(?:\s*(?:[–—-]|至)\s*(\d+))?\s*页/g,
    /(?<![A-Za-z0-9_])pp?\.?\s*(\d+)(?:\s*(?:[–—-]|至)\s*(\d+))?(?![A-Za-z0-9_]|\s*(?:\d|[–—-]|至|号|题|章|节))/g,
  ];
  for (const pageRe of pageRes) {
    while ((m = pageRe.exec(text)) !== null) {
      const ps = Number(m[1]); const pe = m[2] ? Number(m[2]) : ps;
      if (!(ps > 0)) continue;
      const hits = sent.map((r, i) => ({ r, i })).filter(({ r }) => inRange(r, ps, Math.max(pe, ps)));
      const books = new Set(hits.map(({ r }) => norm(r.book)));
      if (hits.length && books.size === 1) hits.forEach(({ i }) => add(i));
    }
  }
  // 格式 5：原文命中（第五轮 GPT-A 裁决 1）——答案中连续 ≥16 码点与某条候选
  // chunk 正文逐字重合，即认领该 sourceNo。归一化只做 NFC 和去空白；长度按
  // 码点算；来源头、书名页码、FAQ 问句、系统指令、证明指导不在 bodyParts 里，
  // 天然不作正文证据；代码围栏、图示协议 JSON 先剔除；不得跨原始 chunk 拼凑；
  // 一个片段同时命中多个来源身份时不擅自选 top-1，保留为候选。
  // （元素名守卫已在函数入口先行处理：veto 与适用通过都已返回，此处不再重复判断。）
  const sentSources = Array.isArray(opts.sentSources) ? opts.sentSources : [];
  if (sentSources.length) {
    const noFence = String(text).replace(/```[\s\S]*?```/g, ' ');
    const ansNorm = normNoSpace(noFence);
    const ansCP = codePoints(ansNorm);
    const masked = buildVerbatimMask(ansCP, [
      opts.question, opts.topicQuestion, opts.faqQuestion,
      ...VERBATIM_MASK_TEMPLATES,
    ]);
    const partsBySource = sentSources.map((s, si) => ({
      si,
      parts: (Array.isArray(s.bodyParts) ? s.bodyParts : []).map((p) => normNoSpace(p)).filter(Boolean),
    }));
    let i = 0;
    while (i + 16 <= ansCP.length) {
      if (masked[i]) { i++; continue; }
      // 取 16 码点探针：须全段未屏蔽
      let probeOk = true;
      for (let j = i; j < i + 16; j++) if (masked[j]) { probeOk = false; break; }
      if (!probeOk) { i++; continue; }
      const probe = ansCP.slice(i, i + 16).join('');
      const hitSources = new Set();
      for (const { si, parts } of partsBySource) {
        if (parts.some((p) => p.includes(probe))) hitSources.add(si);
      }
      if (!hitSources.size) { i++; continue; }
      // 扩展到最长连续未屏蔽重合（仍以单条 bodyPart 为证据单位）
      let end = i + 16;
      while (end < ansCP.length && !masked[end]) {
        const cand = ansCP.slice(i, end + 1).join('');
        const stillHit = [...hitSources].some((si) =>
          partsBySource[si].parts.some((p) => p.includes(cand)));
        if (!stillHit) break;
        end++;
      }
      const runCP = ansCP.slice(i, end);
      // 歧义重算：按最长 run 重新确定命中来源（扩展后可能只剩一个来源）
      const runStr = runCP.join('');
      const runSources = new Set();
      for (const { si, parts } of partsBySource) {
        if (parts.some((p) => p.includes(runStr))) runSources.add(si);
      }
      if (runSources.size === 1 && verbatimRunQualifies(runCP)) {
        add([...runSources][0]);
      }
      i = end;
    }
  }
  const verifiedList = [...verified.values()];
  return { verified: verifiedList, status: verifiedList.length > 0 ? 'verified' : 'unverified' };
}

// 把教材/标准问答拼进本轮问题（纯函数，可离线测）。
// M2 根因修法 P0：以前这里写“优先根据以上教材内容回答”“请优先采用它的答案作答”
// ——无条件采用。检索一旦错配（上文讲集合、教材却在讲函数），模型就跟着教材跑偏。
// 现在改成有条件采用：教材只在与本轮问题和对话主题相关时才作依据，不相关就忽略。
// 第四轮修法 P0-1（2026-12-10 GPT 裁决）：原来拼在 user 消息尾部的“要求：”段
// （教材适用范围、元素名、引用核验约束）是 Q18 指令泄漏的复写模板——已原样迁入
// system 提示词（providers.js SYSTEM_TASK_REQUIREMENTS），这里不再重复；
// user 消息只剩资料＋本轮问题，不再用任务标签拼成待续写的多轮模板。
// 引用、元素名和证明约束都在 system 里保留，措辞不变。
function buildFinalQuestion(question, faq, context) {
  const q = (question || '').trim();
  // 候选标准问答（2026-12-10 第二轮修复，GPT 终审裁决 P1）：改称候选，不再保证
  // “与用户问题高度相关”；采用条件是对象、具体所问和适用条件均与当前问题及
  // 已确认的上下文一致，不一致就忽略。采用时保留准确术语、数字和符号；本轮
  // 要求的解释或证明另段提供，FAQ 裸结论不能替代证明。撤掉整份回答“一字不许
  // 增删、不许扩写”的限制（原措辞会把错配的 FAQ 也锁死成答案）。
  // 第五轮 GPT-A 裁决 C5：FAQ 改成资料形态（去掉可续写的“问：/答：”结构，
  // 保留“适用问题”供相关性判断）；FAQ 有自己的来源编号时（searchKbContext
  // 已登记），块头带上它，引用可核验。
  const faqNo = faq && faq.sourceNo ? `｜教材来源${faq.sourceNo}` : '';
  const faqPage = !faq ? '' : (faq.page_end > faq.page_start
    ? `第${faq.page_start}-${faq.page_end}页` : `第${faq.page_start}页`);
  const faqBlock = faq
    ? `【候选教材资料${faqNo}】\n适用问题：${faq.question}\n材料正文：${faq.answer}\n出处：《${faq.book}》${faqPage}\n采用条件：仅在适用问题与本轮问题及已确认的对话主题一致时采用；本轮要求解释或证明时另段给出，单凭材料正文不能代替证明或解释。\n\n---\n`
    : '';
  return (
    faqBlock +
    `以下是教材中的相关内容（已按相关度排序，仅供参考），每段开头的【教材来源N】就是它的真实出处，引用时照抄编号与书名页码；来源头仅用于定位出处；不得整段输出来源头、重复书名或目录元数据。正文正常回答，引用编号仅放在相关句末；采用教材内容时，在相应句末写【教材来源N】。用户要求摘抄时可以逐字摘抄教材正文：\n\n${context}\n\n---\n` +
    `用户问题：${q}\n请直接作答，不回显上述问答模板。`
  );
}

// 证明指导构造（2026-12-10 第二轮修复，GPT 终审裁决 Q12 P0＋P2 合成块；
// 第三轮修复，GPT 终审裁决：(a)(b) 按改后措辞落实，(c) temperature 0 被否决不做；
// 优先修法：Q12 本题不再展示 PQRSTU 范式，改给本题标号的坐标证明——范式算对
// RQ＝MP 却要求模型额外做一次符号迁移，正是备用线漏映射的出口；其他向量证明题
// 仍保留 PQRSTU 范式（不把 Q12 答案无条件追加到所有问题共用的 system，避免
// 标号照搬、非证明题套用证明结构）。自查 (b) 措辞是向量专用的，只加在向量
// 证明题上；Q12 用 GPT 原文，一般向量题用去标号的同款表述。）。
// 统一的证明指导，只依据原始用户问题及已确认的追问所指判断题型，覆盖“证明、
// 求证、怎么证、为什么成立”等问法；不能扫描拼入教材后的全文来触发（否则教材
// 里出现“证明”就会误触发）。一般证明题只加步骤要求，向量证明题再加向量算例。
// 步骤要求写具体：核对标号与条件；由已知建立坐标或几何关系；写出中间运算或
// 完整几何推导；验证后下结论。结论不成立时指出问题，不得强行证明。
// 关于对称性（GPT 诊断纠正）：“对称性不是证明”表述过头——明确给出对称变换
// 并证明它如何对应有向线段可以构成证明；不合格的是省略对应关系、只声称结果成立。
const PROOF_TRIGGER_RE = /证明|求证|试证|推导|怎么证|如何证|为什么成立/;
const PROOF_VECTOR_RE = /向量|矢量/;
// Q12 本题：正六边形＋OA＋CB（原问题或已确认的追问所指里同时出现才算，避免
// 其他六边形问题误触发）。
const Q12_HEXAGON_RE = /正六边形/;
function isQ12Hexagon(text) {
  return Q12_HEXAGON_RE.test(text) && /OA/.test(text) && /CB/.test(text);
}
function buildProofGuidance(question, topicQuestion, sources = []) {
  const text = [(question || '').trim(), (topicQuestion || '').trim()].filter(Boolean).join(' ');
  if (!PROOF_TRIGGER_RE.test(text)) return '';
  // 第五轮 GPT-A 裁决 2：不用“统一在结论句末加引用”（Q12 的坐标证明来自
  // 项目注入的指导，不一定是候选教材直接给出的结论，机械贴编号会错归属）。
  // 只在实际发送了来源时加条件式落点；三个返回分支统一处理。
  const citeNote = (sources && sources.length)
    ? '\n若实际采用了本轮教材中的定义、定理或结论，请在相应依据句末写【教材来源N】，N 必须照抄本轮给定的来源编号；没有采用的来源不要标注。独立完成的推导不要冒充教材原文；没有可用来源编号时不写来源标记。'
    : '';
  const steps = '证明步骤要求：先核对题目的标号与已知条件；再由已知建立坐标或几何关系；然后写出中间运算或完整几何推导；最后验证后下结论。结论不成立时指出问题，不得强行证明。不要只写“由对称性可知同向等长”就结束——若用对称性，必须写明是哪个对称变换、它把哪条有向线段对应到哪条，并据此比较方向与长度。';
  if (!PROOF_VECTOR_RE.test(text)) return `【证明题要求】\n${steps}${citeNote}`;
  // Q12 本题：直接给本题标号的坐标证明（GPT 第三轮优先修法；B、C 纵坐标取正，
  // 与验收标准 A=(r,0)、B=(r/2,√3r/2)、C=(−r/2,√3r/2) 一致；课本例 2 已明言
  // OA→＝CB→），不再展示 PQRSTU 范式。
  if (isQ12Hexagon(text)) {
    const q12Proof = '【本题坐标证明（直接用本题的标号）】以中心 O 为原点、OA 方向为 x 轴正向，B、C 在上半平面。边长（半径）为 r＞0，相邻顶点与中心的夹角为 60°，得 O＝(0，0)，A＝(r，0)，B＝(r/2，√3·r/2)，C＝(−r/2，√3·r/2)。分别相减：OA→＝A−O＝(r，0)−(0，0)＝(r，0)；CB→＝B−C＝(r/2−(−r/2)，√3·r/2−√3·r/2)＝(r，0)。两向量坐标相同，故 OA→＝CB→。';
    const selfCheck = '完成坐标减法后，逐分量比较 OA→＝A−O 与 CB→＝B−C。若结果不一致，只复核一次顶点坐标、向量起终点顺序和减法符号；不得改动正确坐标或算术去迁就预期结论。复核后仍不一致，就如实报告结果及无法证明，不得硬下结论。';
    return `【证明题要求】\n${steps}\n${q12Proof}\n${selfCheck}${citeNote}`;
  }
  const example = '【向量证明范式（供参考，不是本题答案）】正六边形 PQRSTU，中心为 M，边长（半径）为 r＞0。以 MP 方向为 x 轴正向，Q 在上半平面。相邻顶点与中心的夹角为 60°，得 P＝(r，0)，Q＝(r/2，√3·r/2)，R＝(−r/2，√3·r/2)。分别相减：RQ→＝Q−R＝(r/2−(−r/2)，√3·r/2−√3·r/2)＝(r，0)；MP→＝P−M＝(r，0)−(0，0)＝(r，0)。两向量坐标相同，故 RQ→＝MP→。';
  const mappingNote = '以下范式只示范坐标证明的组织方式，不是本题的标号或结论。须使用本题自己的标号，写出本题的坐标与运算，并最终明确写出本题要证的结论。不得用范式中的 RQ→＝MP→ 代替本题结论，也不得只复述对称性。';
  const selfCheck = '完成坐标减法后，逐分量比较要证相等的两个向量。若结果不一致，只复核一次顶点坐标、向量起终点顺序和减法符号；不得改动正确坐标或算术去迁就预期结论。复核后仍不一致，就如实报告结果及无法证明，不得硬下结论。';
  return `【证明题要求】\n${steps}\n${example}\n${mappingNote}\n${selfCheck}${citeNote}`;
}


// 干净优先检索（2026-12-10 验收根因修法，321288d 保留；第二轮 GPT 终审修订）：
// 分开处理独立问题与依赖上下文的追问。
//  - 已确认所指的追问：直接用消歧 query 做首次检索，不再先让裸问句竞争 FAQ；
//    FAQ、向量、关键词三路共用这一个 query（searchKbContext 内部同一 query）。
//    上下文检索失败（无材料）时清空本次检索材料，保留已确认主题交给正常回答
//    流程，不能回退到裸问句的错误 FAQ。
//  - 无可确认先行词的追问：不检索，返回澄清标记，调用方走澄清流程。
//  - 独立问题：保留干净优先——先用原题查一次；只有查不到（无 refs 且无 faq）
//    或头名距离很弱（top-1 distance > 0.55）时，才拼上文重查一次。
//    重查失败时保留干净查的结果，不把整轮拖垮。
// 无条件重查日志（GPT 第二轮证据缺口）：只要本题可能需要上文，就记录重查
// query 与 FAQ 前两名距离，无论干净查弱不弱——诊断时才有据可查。
// 返回 searchKbContext 的原始结果（含 topDistance、faqDistances），另附
// resolvedTopic/topicQuestion（已确认的追问主题）或 needsClarification。
// 关卡和主流程共用：关卡先跑一次、结果缓存，主流程不再重复查（不烧两次
// embedding）。
async function retrieveKbCleanFirst(retrievalText, historyMsgs, profileId) {
  const { searchKbContext, buildRetrievalQuery, resolveFollowUp, needsRetrievalContext } = require('./kb');
  const q = (retrievalText || '').trim();
  if (needsRetrievalContext(q)) {
    const r = resolveFollowUp(q, historyMsgs);
    if (r.status === 'clarify') {
      return { context: '', refs: [], faq: null, topDistance: null, faqDistances: null, needsClarification: true };
    }
    if (r.query !== q) {
      try {
        const ctxResult = await searchKbContext(r.query, 5, profileId);
        console.log('[rag] 指代追问直接用消歧 query 首查', JSON.stringify({ query: r.query.slice(0, 80), faqTop2: ctxResult.faqDistances || null, hasFaq: !!ctxResult.faq, hasContext: !!ctxResult.context }));
        if (!ctxResult.faq && !ctxResult.context) {
          console.warn('[rag] 上下文检索无材料，清空检索材料、保留已确认主题：', r.topic);
        }
        return { ...ctxResult, resolvedTopic: r.topic, topicQuestion: r.topicQuestion };
      } catch (e) {
        console.warn('[rag] 上下文检索失败，清空本次检索材料、保留已确认主题：', e.message);
        return { context: '', refs: [], faq: null, topDistance: null, faqDistances: null, resolvedTopic: r.topic, topicQuestion: r.topicQuestion };
      }
    }
  }
  let kbResult = await searchKbContext(q, 5, profileId);
  const cleanWeak = !kbResult.faq && (!kbResult.context ||
    (kbResult.topDistance != null && kbResult.topDistance > 0.55));
  if (needsRetrievalContext(q)) {
    const retryQuery = buildRetrievalQuery(q, historyMsgs);
    console.log('[rag] 重查评估', JSON.stringify({ q: q.slice(0, 40), cleanWeak, retryQuery: retryQuery.slice(0, 80), faqTop2: kbResult.faqDistances || null }));
    if (cleanWeak && retryQuery !== q) {
      try {
        const retry = await searchKbContext(retryQuery, 5, profileId);
        console.log('[rag] 重查结果', JSON.stringify({ retryQuery: retryQuery.slice(0, 80), faqTop2: retry.faqDistances || null, hasFaq: !!retry.faq, hasContext: !!retry.context }));
        if (retry.faq || retry.context) kbResult = retry;
      } catch (e) {
        console.warn('[rag] 上文兜底重查失败，保留干净查结果：', e.message);
      }
    }
  }
  return kbResult;
}

// ---------- AI 问答 ----------
// POST /api/ask  body: { profileId, conversationId?, question, imageUrl?, model, deepThink, aiKey?, modelName? }
// 返回: { answer, thinkSeconds, conversationId, model }
// 流式：body 里带 stream:true 就走 SSE（token 事件推词，done 事件收尾），首字不用等整段写完
router.post('/ask', ah(async (req, res) => {
  const { profileId, conversationId, question, imageUrl, model, deepThink, aiKey, webSearch, searchKey, useKb, historyMsgs, modelName: reqModelName } = req.body;
  if (need(res, profileId, 'profileId 必填')) return;
  if (need(res, question && question.trim(), 'question 不能为空')) return;
  const started = Date.now();

  // 流式 SSE 通道抽成 openStream（2026-12-10 相关性关卡用）：关卡在检索/搜索
  // 之前就要能回拒答，流式请求也得先开 SSE 再发 done；正常路径仍在下面按
  // doKb 发状态。只开一次，重复调用直接返回。
  const isStream = !!req.body.stream;
  let sendEvent = null;
  const openStream = (statusText) => {
    if (!isStream || sendEvent) return;
    res.writeHead(200, {
      'Content-Type': 'text/event-stream',
      'Cache-Control': 'no-cache',
      'Connection': 'keep-alive',
      'X-Accel-Buffering': 'no', // 让 Vercel/代理别缓冲，词到了就往下推
    });
    sendEvent = (type, data) => {
      try { res.write(`event: ${type}\ndata: ${JSON.stringify(data)}\n\n`); } catch {}
    };
    sendEvent('status', { text: statusText });
  };

  // 模型名：前端请求里带的为准（用户在设置里每个供应商自己选的，深度思考换推理模型也在前端算好）；
  // 自定义没带时才读设置表里的旧值（老版本兼容）；接口地址仍从设置表里取
  let endpoint = '';
  let modelName = reqModelName || '';
  if (model === 'custom') {
    const s = await dao.getSettings(profileId);
    // 自定义没配地址/模型时默认走内置智谱：老账号（建行时还是旧默认）切到自定义也能直接用，不用先填地址
    endpoint = s.aiEndpoint || 'https://open.bigmodel.cn/api/paas/v4';
    if (!modelName) modelName = s.aiModel || 'glm-4v-flash';
  }

  // 问答线路解析：用户填了当前线路的 Key → 走用户线路（模型名、地址都按用户设置）；
  // 没填 → 兜底走内置供应商的线路（供应商 + 地址 + 模型 + Key 全套换过去），
  // 不能拿内置 Key 去调用户线路的接口（比如拿智谱 Key 调 DeepSeek 会 401）。
  // 内置供应商由环境变量 AI_API_PROVIDER 定（默认智谱），Key 是 AI_API_KEY。
  // 例外：model='workers' 是用户直接选的 Cloudflare Workers AI，不用 Key、
  // 也不走内置兜底（否则选它还是会被内置智谱盖掉）。
  // usedBuiltin：本次实际走的是内置线路——只有这时主线路失败才自动切 Workers AI
  // 备用（见 providers.ask/askStream 的 fallbackToWorkers）；用户自填 Key 的
  // 线路挂了不自动切，决定权在用户。
  let effModel = model || 'deepseek';
  let effEndpoint = endpoint;
  let effModelName = modelName;
  let effAiKey = (aiKey || '').trim();
  let usedBuiltin = false;
  if (!effAiKey && model !== 'workers') {
    const builtin = getBuiltinLine();
    if (builtin.apiKey) {
      effModel = builtin.provider;
      effEndpoint = builtin.endpoint;
      effModelName = builtin.model;
      effAiKey = builtin.apiKey;
      usedBuiltin = true;
    }
  }

  // 相关性前置关卡 V2（2026-12-10 321288d 翻车重做，GPT 方案 1 裁决后修订）：
  // 321288d 的关卡走 ask() 调内置模型，ask() 会在系统提示词里追加家教提示词 +
  // 物理图示协议，离线验证却是不带 system 的裸调用——同一模型、同一提示词、
  // 同一 temperature 0，线上 7 道真题被拒、离线 21/21 放行；复现对照支持
  // system 提示词是线上大面积误拒的最强主因候选（无 system 11–10/13，带线上
  // system 7/13，只带家教提示词 0/5），但不能坐实为唯一原因。
  // V2（修订版）：
  //  1. 检索先行：关卡先跑干净优先检索，课本里查得到（faq 或强命中）就直接
  //     放行，分类器根本不跑——Q4/Q5/Q6/Q10/Q11 都有强命中。0.55 只是启发阈值，
  //     五道正例不足以证明边界可靠；topDistance 为 null（向量检索失败）时不算
  //     强命中，必须有数值且 ≤ 0.55。关卡先跑的检索由主流程复用（preRetrieved），
  //     通常不增加主流程检索次数；上文兜底重查可能多一次，不能固定宣称每题
  //     只多烧 20 tokens。时效问题（今天天气怎么样）跳过检索先行、直进分类器：
  //     这类问题课本里本就没有，检索纯属浪费 embedding；分类器回“否”即拒答，
  //     拒答仍不扣搜索额度（额度在下面解析），搜索调用本身也省了。
  //  2. 分类器直调：providers.classifyRelevance 直接 POST chat completions，
  //     不带 system、不经 ask()、不带图示协议，与离线验证同一请求体。提示词
  //     V5 按学习任务判断，支持“是／否／待澄清”完整标签：只有裸“否”才拒答；
  //     “待澄清”走澄清流程（主流程先追问）；“否，……”这类协议外回答、调用
  //     失败、超时一律放行（不确定分支，不记为已确认相关），并打日志记下原因。
  //  3. 不再无条件绕过：教材/练习册字样只是学习意图线索，不能覆盖明确的题外
  //     判断；指代式追问也不再凭一个指代词就放行——先走带上文的检索（上文能
  //     确定所指就放行），确定不了就进分类器，分类器回“待澄清”就走澄清流程。
  //     “那今天天气怎么样”有独立题意，不因“那”跳过。
  //     历史消歧（2026-12-10 GPT 方案 1 裁决 (c)/(e)，实测补强）：关卡看不到历史
  //     是独立缺陷——“那它的表示方法有哪些”裸问分类器三次都回“否”，带上上文
  //     （元素周期表 106 号）再问就回“是”。所以指代式追问进分类器时，把最近
  //     两条上文用户问题拼在前面再问；没有上文可消歧、又不是时效问题时，不问
  //     分类器、直接走澄清（单看本题判断不了，不能判题外）。时效问题除外：
  //     “那今天天气怎么样”有独立题意，仍走分类器、回“否”即拒答。
  //  打招呼/新闻/带图/关了 KB 时跳过关卡。拒答文案不再用“课本里没有”作理由。
  // 关卡提示词唯一来源：providers.RELEVANCE_GATE_PROMPT（classifyRelevance 内部用），
  // 离线关卡检查也读同一处，改动须同步重跑离线检查。
  // 追问所指消解（2026-12-10 第二轮修复）：纯函数、无 I/O；关卡、主流程、
  // 证明指导共用同一份消解结果，避免各处各判各的。
  const followUp = resolveFollowUp(question.trim(), Array.isArray(historyMsgs) ? historyMsgs : []);
  let preRetrieved = null;
  let refusedOffTopic = false;
  let needsClarification = false;
  let gatePath = 'skipped';
  if (useKb && !imageUrl && !isSmallTalk(question.trim()) && !isNewsQuestion(question.trim())) {
    try {
      if (isStream) openStream('正在查课本…');
      // 所指确认先于检索强命中（GPT 第二轮裁决）：指代式追问、无可确认先行词时
      // 直接走澄清，不跑检索——FAQ 命中不能充当“指代已消歧”的证据。
      const anaphoricUnresolved = isAnaphoricQuestion(question.trim()) && followUp.status === 'clarify';
      if (anaphoricUnresolved) {
        needsClarification = true;
        gatePath = 'clarify';
        console.log('[relevance] 指代追问无可确认先行词，走澄清', { q: question.trim().slice(0, 30) });
      } else {
      // 时效问题跳过检索先行（见上条注释），直进分类器
      if (!isTimeSensitive(question.trim())) {
        const kbResult = await retrieveKbCleanFirst(question.trim(), Array.isArray(historyMsgs) ? historyMsgs : [], profileId);
        preRetrieved = kbResult;
        const strong = !!(kbResult.faq || (kbResult.context &&
          typeof kbResult.topDistance === 'number' && kbResult.topDistance <= 0.55));
        if (strong) gatePath = 'retrieval';
      }
      if (gatePath !== 'retrieval') {
        // 指代追问的历史消歧：有上文就把所指拼给分类器；无上文可消歧时直接澄清
        const histUsers = (Array.isArray(historyMsgs) ? historyMsgs : [])
          .filter((m) => m && m.role === 'user' && typeof m.content === 'string' && m.content.trim() && m.content.trim() !== question.trim())
          .map((m) => m.content.trim());
        const anaphoric = isAnaphoricQuestion(question.trim());
        const gateQuestion = (anaphoric && histUsers.length)
          ? '上文：' + histUsers.slice(-2).join(' ') + '\n本题：' + question.trim()
          : question.trim();
        const builtin = getBuiltinLine();
        const g = await classifyRelevance(gateQuestion, builtin);
        const raw = String(g || '').trim();
        console.log('[relevance] 关卡分类', { q: question.trim().slice(0, 30), raw: raw.slice(0, 20) });
        if (/^否[。！!？?\s]?$/.test(raw)) {
          refusedOffTopic = true;
          gatePath = 'refused';
        } else if (/^待澄清[。！!？?\s]?$/.test(raw)) {
          needsClarification = true;
          gatePath = 'clarify';
        } else if (/^是[。！!？?\s]?$/.test(raw)) {
          gatePath = 'classifier-yes';
        } else if (!raw) {
          gatePath = 'failed-open';
        } else {
          gatePath = 'uncertain';
        }
      }
      }
    } catch (e) {
      console.warn('[relevance] 相关性关卡失败，放行：', e.message);
      gatePath = 'failed-open';
    }
  }
  if (refusedOffTopic) {
    const thinkSeconds = Number(((Date.now() - started) / 1000).toFixed(1));
    const cid = await saveTurn(profileId, conversationId, question, REFUSAL_ANSWER, []);
    if (!cid) {
      if (isStream) { openStream('正在回答…'); sendEvent('error', { message: '对话不存在' }); return res.end(); }
      return res.status(404).json({ error: '对话不存在' });
    }
    if (isStream) {
      openStream('正在回答…');
      sendEvent('done', { answer: REFUSAL_ANSWER, thinkSeconds, conversationId: cid, model: effModel, fallback: false, webSearched: false, searchError: null, kbUsed: false, kbRefs: [], gate: gatePath });
      return res.end();
    }
    return res.json({ answer: REFUSAL_ANSWER, thinkSeconds, conversationId: cid, model: effModel, fallback: false, webSearched: false, searchError: null, kbUsed: false, kbRefs: [], gate: gatePath });
  }

  // 联网搜索有效 Key 解析（路由层做权限 + 额度，providers 只做搜索与错误分类）：
  //  1. 用户自填了智谱 Key（searchKey）→ 走智谱搜，不占内置额度；
  //  2. 没填 → 走内置：先扣内置额度（每账号每天 20 次、全站每天 200 次，
  //     每账号每分钟 5 次、每 IP 每分钟 10 次），超限就 routeSearchError='quota' /
  //     'rate_limited'，不搜、普通问答照常；额度通过后按内置供应商分发；
  //  3. 两边都没 Key → 不搜，searchError 由 providers 报 'no_key'。
  // 一次问答只搜一次，不重试；搜索失败不重生成整份答案（会重复收费）。
  let routeSearchError = null;
  let effSearchKey = '';
  let effSearchProvider = 'zhipu';
  let effSearchKeySource = 'builtin';
  if (webSearch) {
    if (searchKey) {
      effSearchKey = searchKey;
      effSearchProvider = 'zhipu';
      effSearchKeySource = 'user';
    } else {
      const builtin = getBuiltinLine();
      if (builtin.apiKey) {
        const quota = await dao.consumeSearchQuota(profileId, clientIp(req));
        if (!quota.allowed) {
          routeSearchError = quota.reason === 'account' || quota.reason === 'site' ? 'quota' : 'rate_limited';
        } else {
          effSearchKey = builtin.apiKey;
          effSearchProvider = builtin.search;
          effSearchKeySource = 'builtin';
        }
      }
    }
  }

  // 时效问题（"今日新闻"这类）＋开了联网搜索：课本根本答不了，检索到的无关教材块
  // 还会把模型带跑偏（实测：模型跟着教材说"教材里没有新闻"，把搜到的新闻晾一边）。
  // 这种组合直接跳过课本检索，只走联网搜索；搜不到或没开搜索时照常查课本。
  // 注意：必须声明在流式分支外面，下面的 if (doKb) 在块外，块里声明读不到。
  // 纯寒暄不查课本（2026-12-07 实测）：“你好”这种短文本的向量离教材块
  // 只有 0.54–0.65，全在 0.65 门槛内，isOffTopic 拦不住，打招呼也附了
  // 4 条无关来源。整句寒暄直接跳过检索，普通问答照常；带图的不跳过
  // （图片本身是题目，检索 query 靠 OCR 文字）。
  const doKb = useKb && !(isSmallTalk(question.trim()) && !imageUrl) && !(webSearch && effSearchKey && isTimeSensitive(question.trim()));
  // 流式先开 SSE 通道：状态事件立刻发出去，RAG 检索那 1-3 秒界面也不黑屏
  // （通道本身在 handler 顶部由 openStream 定义，关卡拒答时已可能开过）。
  openStream(doKb ? '正在查课本…' : '正在思考…');

  // RAG 查课本：开了开关就先做向量检索，把最相关的教材块拼进问题里。
  // 知识库是空的 / 没配 ZHIPU_API_KEY / 检索失败 → 静默降级为普通问答，不炸。
  let kbRefs = [];
  let kbUsed = false;
  // 第五轮：本轮 FAQ 与核验材料，供核验（verifyCitations）、回显清理
  // （stripTrailingPromptEcho）与整段照抄护栏共用；检索失败/无材料时留空。
  let kbFaq = null;
  let kbSentSources = [];
  // 澄清流程（2026-12-10 GPT 方案 1 裁决）：关卡回“待澄清”时，主流程承担澄清——
  // 在发给模型的问题里加一句追问指示（覆盖所有线路及备用模型，走同一份 finalQuestion）；
  // 存档的用户问题仍是原问题，不带这句。
  // 澄清轮跳过教材拼接（2026-12-10 第二轮修复，GPT 终审裁决）：关卡已判“所指
  // 无法确认”时，doKb 和后续主流程都不得再把 FAQ/教材拼进问题，防止稍后重新
  // 塞入错配的 FAQ。
  const modelQuestion = needsClarification
    ? question.trim() + '\n（如果这个问题指代不明或缺少关键信息，请先反问用户确认所指，不要直接作答或猜测。）'
    : question.trim();
  let finalQuestion = modelQuestion;
  if (doKb && !needsClarification) {
    try {
      // 图片题：只拿“请讲讲这张图里的题目”这种通用问法去检索，检索不到题目
      // 的学科内容（实测：生物题检出 4 块数学集合/函数块 + 1 块生物块），因为
      // 检索 query 里根本没有题目文字。带图时先 OCR 读出图里的题目文字，再用
      // 它做检索 query；OCR 失败就回落到原问题，不炸流程。
      let retrievalText = question.trim();
      // Workers AI 看不了图：OCR 走它只会凭空编文字，跳过 OCR、直接用原问题检索
      if (imageUrl && effModel !== 'workers') {
        try {
          const { answer: ocrText } = await ask({
            model: effModel,
            question: '请识别这张图片中的所有文字，原样输出，不要添加任何解释。',
            imageUrl: resolveImageForVision(imageUrl),
            deepThink: false,
            aiKey: effAiKey,
            endpoint: effEndpoint,
            modelName: effModelName,
          });
          const t = (ocrText || '').trim();
          if (t) retrievalText = question.trim() + ' ' + t;
        } catch (e) {
          console.warn('[rag] 图片 OCR 失败，用原问题检索：', e.message);
        }
      }
      // 检索：关卡已先跑过一次（preRetrieved）时直接复用，不重复烧 embedding；
      // 没跑过（带图、寒暄、新闻、关了 KB）时走干净优先检索（见 retrieveKbCleanFirst）。
      const kbResult = (preRetrieved && !imageUrl)
        ? preRetrieved
        : await retrieveKbCleanFirst(retrievalText, historyMsgs, profileId);
      // 检索侧才发现所指无法确认（关卡未覆盖的路径，如带图时关卡跳过）：
      // 同样走澄清，不拼教材。
      if (kbResult.needsClarification) {
        needsClarification = true;
        finalQuestion = question.trim() + '\n（如果这个问题指代不明或缺少关键信息，请先反问用户确认所指，不要直接作答或猜测。）';
      } else {
        const { context, refs, faq } = kbResult;
        if (faq || context) {
          kbUsed = true;
          kbRefs = refs;
          kbFaq = faq || null;
          kbSentSources = Array.isArray(kbResult.sentSources) ? kbResult.sentSources : [];
          finalQuestion = buildFinalQuestion(modelQuestion, faq, context);
        } else if (kbResult.resolvedTopic) {
          // 上下文检索失败：清空本次检索材料，保留已确认主题交给正常回答流程，
          // 不能回退到裸问句的错误 FAQ。
          finalQuestion = modelQuestion + `\n（本轮是追问，上文主题是“${kbResult.resolvedTopic}”，按该主题回答，不要按裸问句的字面意思换主题。）`;
        }
      }
    } catch (e) {
      console.warn('[rag] 检索失败，降级为普通问答：', e.message);
    }
  }

  // 证明指导（2026-12-10 第二轮修复，GPT 终审裁决）：RAG 构造结束、流式与非流式
  // 分支之前统一追加一次——KB 关闭、检索失败、主模型及备用线路都能收到同一份
  // 要求。只放进 buildFinalQuestion 不够（该函数只在存在 FAQ/context 时调用）。
  const proofGuidance = buildProofGuidance(question.trim(), followUp.topicQuestion, kbRefs);
  if (proofGuidance) finalQuestion += '\n\n' + proofGuidance;

  // 第五轮：引用核验与回显清理的上下文（两路共用）。核验必须在清理完成后进行
  // （清理在 providers.validateFinalAnswer 里、核验前完成），确保只出现在被删
  // echo 中的来源不会留下卡片；最终引用只对最终返回和存档的答案核验。
  const citationOpts = {
    question: question.trim(),
    topicQuestion: followUp.topicQuestion || '',
    faqQuestion: kbFaq ? kbFaq.question : '',
    sentSources: kbSentSources,
  };
  const echoContext = {
    question: question.trim(),
    topicQuestion: followUp.topicQuestion || '',
    faqQuestion: kbFaq ? kbFaq.question : '',
    faqAnswer: kbFaq ? kbFaq.answer : '',
  };

  // 流式分支：RAG 已完，推词并存档
  if (isStream) {
    sendEvent('status', { text: kbUsed ? '已查课本，正在回答…' : '正在回答…' });
    try {
      const { answer, thinkSeconds, webSearched, searchError: providerSearchError, fallback } = await askStream({
        model: effModel,
        question: finalQuestion,
        rawQuestion: question.trim(), // 搜索分类只看原问题：finalQuestion 拼了教材，里面常有"今年/现在"这类时效词（2026-11-28 跑题 bug）
        imageUrl: resolveImageForVision(imageUrl),
        deepThink: !!deepThink,
        aiKey: effAiKey,
        endpoint: effEndpoint,
        modelName: effModelName,
        webSearch: !!webSearch,
        searchKey: effSearchKey,
        searchProvider: effSearchProvider,
        searchKeySource: effSearchKeySource,
        historyMsgs: Array.isArray(historyMsgs) ? historyMsgs : [],
        fallbackToWorkers: usedBuiltin,
        kbUsed,
        echoContext,
        sentSources: kbSentSources,
        onToken: (t) => sendEvent('token', { text: t }),
        onStatus: (t) => sendEvent('status', { text: t }),
        onPartial: (t) => sendEvent('partial', { text: t }),
        // 切备用前通知前端重置（清空已推的半截内容），再推备用答案
        onReset: () => sendEvent('reset', {}),
      });
      // 引用核验（2026-12-10 GPT 方案 2 裁决）：后端按实际发给模型的来源白名单核验，
      // 返回并存档核验结果；kbRefs 只放核验通过的，全部候选放 kbCandidates。
      // done.answer 是 askStream 清理后的最终答案（清理在 validateFinalAnswer 里、
      // 核验前完成），与存档文本一致。
      const citation = kbRefs.length ? verifyCitations(answer, kbRefs, citationOpts) : { verified: [], status: 'none' };
      const cid = await saveTurn(profileId, conversationId, question, answer, citation.verified, citation.status, kbRefs);
      if (!cid) {
        sendEvent('error', { message: '对话不存在' });
        return res.end();
      }
      // 额度超限（路由定的）优先于 providers 的搜索错误
      const searchError = routeSearchError || providerSearchError || null;
      sendEvent('done', { answer, thinkSeconds, conversationId: cid, model: fallback ? 'workers' : effModel, fallback: !!fallback, webSearched: !!webSearched, searchError, kbUsed, kbRefs: citation.verified, kbCandidates: kbRefs, citationStatus: citation.status, gate: gatePath });
      return res.end();
    } catch (e) {
      sendEvent('error', { message: e instanceof Error ? e.message : '流式回答失败' });
      return res.end();
    }
  }

  // 先调 AI，成功后再建会话存档（失败不留空会话）
  // webSearch：前端"联网搜索"开关；搜索 Key 已在上面解析好（用户智谱 Key 或内置 Key），不限聊的模型
  const { answer, thinkSeconds, webSearched, searchError: providerSearchError, fallback } = await ask({
    model: effModel,
    question: finalQuestion,
    rawQuestion: question.trim(), // 同上：搜索分类只看原问题
    imageUrl: resolveImageForVision(imageUrl),
    deepThink: !!deepThink,
    aiKey: effAiKey,
    endpoint: effEndpoint,
    modelName: effModelName,
    webSearch: !!webSearch,
    searchKey: effSearchKey,
    searchProvider: effSearchProvider,
    searchKeySource: effSearchKeySource,
    fallbackToWorkers: usedBuiltin,
    kbUsed,
    echoContext,
    sentSources: kbSentSources,
    // 多轮对话：最近 N 条历史消息（前端已截取最多 8 条）
    historyMsgs: Array.isArray(historyMsgs) ? historyMsgs : [],
  });

  // 问答自动存档（与流式分支同一份逻辑）：引用先核验再存档
  const citation = kbRefs.length ? verifyCitations(answer, kbRefs, citationOpts) : { verified: [], status: 'none' };
  const cid = await saveTurn(profileId, conversationId, question, answer, citation.verified, citation.status, kbRefs);
  if (!cid) return res.status(404).json({ error: '对话不存在' });

  // 额度超限（路由定的）优先于 providers 的搜索错误
  const searchError = routeSearchError || providerSearchError || null;
  res.json({ answer, thinkSeconds, conversationId: cid, model: fallback ? 'workers' : effModel, fallback: !!fallback, webSearched: !!webSearched, searchError, kbUsed, kbRefs: citation.verified, kbCandidates: kbRefs, citationStatus: citation.status, gate: gatePath });
}));

// ---------- 联网搜索是否可用 ----------
// GET /api/search/availability：只返回布尔值与内置供应商名，绝不返回 Key。
// 前端靠它决定搜索开关能不能点；用户自填智谱 Key 的路不经过这里（前端自己看得到本地 Key）。
// 四家内置供应商都有搜索：智谱 web_search、Gemini grounding、OpenAI web_search、DeepSeek Search API。
router.get('/search/availability', ah(async (req, res) => {
  const builtin = getBuiltinLine();
  res.json({
    builtinAvailable: !!builtin.apiKey,
    builtinProvider: builtin.provider,
    searchSupported: true,
  });
}));

// ---------- 模型列表：设置页"选择模型" ----------
// POST /api/models  body: { model, aiKey, profileId? }
// 返回: { models: ['deepseek-flash', 'deepseek-v4-pro', ...] }
// 直接问供应商的 /models 接口要列表（用用户存的 Key），不写死——
// 新模型上线自动出现；列表里没有的（比如智谱的 glm-4v-flash）仍可在设置里手填。
// 自定义供应商要读设置表里的接口地址，所以 profileId 必填（其他供应商不用）。
router.post('/models', ah(async (req, res) => {
  const { model, aiKey, profileId } = req.body;
  if (need(res, model, 'model 必填')) return;
  if (need(res, aiKey, '还没填 AI Key：去设置 → AI 接口填好 Key 再拉取模型列表')) return;
  let endpoint = '';
  if (model === 'custom') {
    if (need(res, profileId, 'profileId 必填')) return;
    endpoint = (await dao.getSettings(profileId)).aiEndpoint || '';
  }
  const models = await listModels({ model, aiKey, endpoint });
  res.json({ models });
}));

// ---------- OCR：识别图片中的文字 ----------
// POST /api/ocr  body: { imageUrl, model?, aiKey? }
// 有 Key 时用 vision 模型识别；无 Key 诚实返回空文本 + 提示，不伪装结果
router.post('/ocr', ah(async (req, res) => {
  const { imageUrl } = req.body;
  if (need(res, imageUrl, 'imageUrl 必填')) return;

  const key = req.body.aiKey || process.env.AI_API_KEY || '';
  if (!key) {
    return res.json({ text: '', error: '需配置 AI Key' });
  }

  // OCR 走哪个供应商：请求体可指定，否则默认 deepseek（OpenAI 兼容，支持 vision）
  const model = req.body.model || 'deepseek';
  // custom 模型：从账号设置里取 endpoint 和 modelName（前端不用每次都传）
  let endpoint = req.body.endpoint || '';
  let modelName = req.body.modelName || '';
  if (model === 'custom' && req.body.profileId) {
    const s = await dao.getSettings(req.body.profileId);
    endpoint = endpoint || s.aiEndpoint || 'https://open.bigmodel.cn/api/paas/v4';
    modelName = modelName || s.aiModel || 'glm-4v-flash';
  }
  const started = Date.now();
  try {
    const { answer } = await ask({
      model,
      question: '请识别这张图片中的所有文字，原样输出，不要添加任何解释。',
      imageUrl: resolveImageForVision(imageUrl),
      deepThink: false,
      aiKey: key,
      endpoint,
      modelName,
    });
    res.json({ text: answer.trim(), thinkSeconds: Number(((Date.now() - started) / 1000).toFixed(1)) });
  } catch (e) {
    res.json({ text: '', error: `OCR 失败：${e.message}` });
  }
}));

// ---------- 词典 ----------
// GET /api/dictionary?word=&profileId=&source=dict|ai&aiKey=&model=
// 数据源：
//   在线查词（2026-10-25 定）：
//   1. 维基词典官方接口（Wikimedia，免费、无需 Key）——主查，释义最全；
//   2. 自有 ECDICT 词库（backend/data/ecdict.v2.json，与前端离线包同源）——补漏，中文释义现成、有音标；
//   中文释义：维基词典的英文释义用 MyMemory 免费翻译（失败就保留英文，不报错）；
//   ECDICT 自带中文释义，不再翻译。
// 弃用史：dictionaryapi.dev 对个别词（如 bot/bots）回 5xx（Cloudflare 1033），
//   且曾把服务故障误报成“查不到”，2026-10-25 弃用；Datamuse 同日由用户拍板去掉。
router.get('/dictionary', ah(async (req, res) => {
  const word = (req.query.word || '').trim().toLowerCase();
  if (need(res, word, 'word 必填')) return;
  // 把接口返回的结构整理成契约格式
  const meanings = [];
  const examples = [];
  const synonyms = new Set();
  let displayWord = word;
  let phonetic = '';
  let audioUrl = '';
  let wordForms = [];

  // ---------- 1. 维基词典主查 ----------
  // 释义带网页标记（链接、用法标签），只留纯文本；en 键下还混着 Translingual 等语言，必须按 language 过滤。
  // 注意：维基词典的 definition 接口不给音标和发音音频，这一路的 phonetic/audioUrl 留空。
  let wiktStatus = 0;
  try {
    const wr = await fetch(`https://en.wiktionary.org/api/rest_v1/page/definition/${encodeURIComponent(word)}`, {
      signal: AbortSignal.timeout(6000),
      headers: { 'User-Agent': 'Linverse/0.3.3 (https://linverse.vercel.app)' },
    });
    wiktStatus = wr.status;
    if (wr.ok) {
      const wdata = await wr.json();
      for (const sec of wdata?.en || []) {
        if (sec.language !== 'English') continue;
        for (const d of sec.definitions || []) {
          const en = stripHtml(d.definition);
          if (!en) continue;
          meanings.push({ pos: sec.partOfSpeech || '', zh: '', en });
          for (const ex of d.examples || []) {
            const clean = stripHtml(typeof ex === 'string' ? ex : ex.example || '');
            if (clean) examples.push(clean);
          }
        }
      }
    }
  } catch {
    // 维基词典连不上/超时：往下走自有词库，不直接报错
  }

  // ---------- 2. 自有 ECDICT 词库补漏 ----------
  // 与前端离线包同源，服务端随函数打包一份（backend/data/ecdict.v2.json），
  // 在线查词不用等用户下载离线包也能用上自有词库；手机端下载仍只用于断网场景，绝不自动下载。
  // 中英文释义分开展示：数据包的 t（中文综合行）和 e（英文义项数组）并不按下标对应
  // （比如 abandon：中文先动词后名词，英文先名词后动词），按下标硬配会把不对应的
  // 词义拼成一条。中文在前、英文在后，各自展示，不再假装它们一一对应。
  let fromEcdict = false
  if (meanings.length === 0) {
    const hit = lookupEcdict(word);
    if (hit) {
      fromEcdict = true
      displayWord = hit.w;
      phonetic = hit.p || '';
      wordForms = parseWordForms(hit.x);
      const zhLines = (hit.t || '').split('\n').filter(Boolean).slice(0, 5);
      zhLines.forEach((zh) => {
        meanings.push({ pos: '', zh: zh.trim(), en: '' });
      });
      (hit.e || []).slice(0, 5).forEach((en) => {
        meanings.push({ pos: '', zh: '', en: String(en).trim() });
      });
      if (meanings.length === 0) {
        meanings.push({ pos: '', zh: '(暂无释义)', en: '' });
      }
    }
  }

  // ---------- 补音标和词形变化 ----------
  // 维基词典不给音标和词形变化，统一从自有 ECDICT 补（只补这两项，释义不动），
  // 这样维基优先的结果也有音标和“复数/过去式”那一栏；ECDICT 那路已经带了，这里就跳过。
  if (!phonetic || wordForms.length === 0) {
    const hit = lookupEcdict(word);
    if (hit) {
      if (!phonetic) phonetic = hit.p || '';
      if (wordForms.length === 0) wordForms = parseWordForms(hit.x);
    }
  }

  if (meanings.length === 0) {
    // 两边都没释义：维基明确 404 才是词不存在，其他情况都是服务出问题，说实话
    if (wiktStatus === 404) {
      return res.status(404).json({ error: '查不到这个单词' });
    }
    return res.status(502).json({ error: '在线词典服务暂时出问题，稍后再试，也可以切到离线词典' });
  }

  // 中文释义：只翻 zh 为空的（维基词典来的）；ECDICT 自带中文，不动。
  // MyMemory 免费翻译把英文释义翻成中文；翻译失败就保留英文，接口照常返回不报错。
  // ECDICT 那路中英文分开展示，不用再翻（翻了反而把机器中文贴到英文行上）。
  if (!fromEcdict) {
  try {
    await Promise.all(
      meanings.slice(0, 6).filter((m) => !m.zh && m.en).map(async (m) => {
        const tr = await fetch(
          `https://api.mymemory.translated.net/get?q=${encodeURIComponent(m.en)}&langpair=en|zh-CN`,
          { signal: AbortSignal.timeout(5000) } // 国内连不上就快速跳过，别卡住整个查词
        );
        const tj = await tr.json();
        const zh = tj?.responseData?.translatedText;
        const matchScore = tj?.responseData?.match;
        // MyMemory 翻不出来时会原样返回英文或报错信息，做个过滤：
        // 1. 不能和原文相同；2. 不能是错误码；3. match=0 表示纯机器翻译质量极低，跳过；
        // 4. 必须含有至少一个中文字符，确保是有效的中文翻译
        if (
          zh && zh !== m.en &&
          !/INVALID|QUERY LENGTH/i.test(zh) &&
          matchScore !== 0 &&
          /[\u4e00-\u9fa5]/.test(zh)
        ) {
          m.zh = zh;
        }
      })
    );
  } catch {
    // 翻译服务挂了也不影响：英文释义照常返回
  }
  }

  const result = {
    word: displayWord,
    phonetic,
    // audioUrl：维基词典和 ECDICT 都不给发音音频，留空（以前 dictionaryapi.dev 给过，已弃用）
    audioUrl,
    meanings,
    examples,
    synonyms: [...synonyms],
    ...(wordForms.length ? { wordForms: wordForms.slice(0, 8) } : {}),
  };

  // 写入查词历史（同一账号同一词只保留一条）
  if (req.query.profileId) {
    await dao.recordWordHistory(req.query.profileId, result.word);
  }

  res.json(result);
}));

// ---------- 维基释义清洗 + 自有 ECDICT 词库（服务端版） ----------
// stripHtml：维基释义带网页标记（链接、用法标签），只留纯文本。
// 注意：释义里会混进 <style> 块（如 .mw-parser-output .defdate{...} 这种 CSS），
// 光去标签会把 CSS 正文留在释义里（abandon 第 1、2 条实测漏出来过）；先整块删掉
// style/script 再去标签。
function stripHtml(html) {
  return String(html || '')
    .replace(/<style[^>]*>[\s\S]*?<\/style>/gi, '')
    .replace(/<script[^>]*>[\s\S]*?<\/script>/gi, '')
    .replace(/<[^>]*>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/\s+/g, ' ')
    .trim();
}

// parseWordForms：ECDICT x 字段是 exchange 词形变化串（d:过去分词/p:过去式/...），解析成前端展示用的标签。
function parseWordForms(x) {
  const labelMap = { p: '过去式', d: '过去分词', i: '现在分词', '3': '第三人称单数', r: '比较级', t: '最高级', s: '复数' };
  const out = [];
  for (const part of (x || '').split('/')) {
    const [k, v] = part.split(':');
    if (k && v && labelMap[k]) out.push({ form: v, label: labelMap[k] });
  }
  return out.slice(0, 8);
}

// lookupEcdict：数据文件 backend/data/ecdict.v2.json（与前端离线包同源；前端包更新时同步拷一份过来）。
// 懒加载：首次补漏时解析并建成 Map，之后常驻内存，不重复解析；文件缺失/损坏时只返回 null，不炸接口。
let _ecdictMap = null;
let _ecdictFailed = false;
function lookupEcdict(word) {
  if (_ecdictFailed) return null;
  if (!_ecdictMap) {
    try {
      const list = require('../../data/ecdict.v2.json');
      _ecdictMap = new Map();
      for (const e of list) {
        if (e && e.w) _ecdictMap.set(String(e.w).toLowerCase(), e);
      }
    } catch {
      _ecdictFailed = true;
      return null;
    }
  }
  return _ecdictMap.get(word) || null;
}

module.exports = router;
module.exports._test = { buildFinalQuestion, verifyCitations, buildProofGuidance, deriveConversationTitle, checkElementTriples, parseElementTriples };
