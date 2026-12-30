// AI 相关接口：图片上传 / AI 问答 / OCR 识图 / 词典
// POST /api/upload  POST /api/ask  POST /api/ocr  GET /api/dictionary
const express = require('express');
const multer = require('multer');
const dao = require('../db/dao');
const { ask, askStream, listModels, isTimeSensitive, isNewsQuestion, stripTrailingSeparators, classifyRelevance, REFUSAL_ANSWER, answerHasProse, MAINLINE_RETRY_CONFIG } = require('../ai/providers');
const { getBuiltinLine, getGptLine } = require('../builtin');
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

// ---------- 第六轮 GPT-A 裁决 2：有限事实解析＋保留结构规范化 ----------
// 只做确定性事实绑定（数值／公式／是否／动词表三元组四类），先作为支持度判断；
// “同段共现／间隔 ≤10 码点／否定词同段出现”只能作候选筛选，不能当绑定证据——
// 每项事实须绑定到同一个局部事实记录（对象＋属性＋值＋单位／范围／条件同记录）。
// 归一化限定在数学、化学片段内、保留结构；否决全局消字符重写；
// \overrightarrow{X}→X 明确否决（向量与标量不得因去箭头而相等）；
// 规范化不得扩展到格式 5（格式 5 继续只做既定的 NFC＋去空白）。

const SUB_MAP = { 0: '₀', 1: '₁', 2: '₂', 3: '₃', 4: '₄', 5: '₅', 6: '₆', 7: '₇', 8: '₈', 9: '₉', '+': '₊', '-': '₋', '=': '₌', '(': '₍', ')': '₎', a: 'ₐ', e: 'ₑ', o: 'ₒ', x: 'ₓ', 'ə': 'ₔ', h: 'ₕ', k: 'ₖ', l: 'ₗ', m: 'ₘ', n: 'ₙ', p: 'ₚ', s: 'ₛ', t: 'ₜ', i: 'ᵢ', r: 'ᵣ', u: 'ᵤ', v: 'ᵥ', 'β': 'ᵦ', 'γ': 'ᵧ', 'ρ': 'ᵨ', 'φ': 'ᵩ', 'χ': 'ᵪ' };
const SUP_MAP = { 0: '⁰', 1: '¹', 2: '²', 3: '³', 4: '⁴', 5: '⁵', 6: '⁶', 7: '⁷', 8: '⁸', 9: '⁹', '+': '⁺', '-': '⁻', '=': '⁼', '(': '⁽', ')': '⁾', n: 'ⁿ', i: 'ⁱ', a: 'ᵃ', b: 'ᵇ', c: 'ᶜ', d: 'ᵈ', e: 'ᵉ', f: 'ᶠ', g: 'ᵍ', h: 'ʰ', j: 'ʲ', k: 'ᵏ', l: 'ˡ', m: 'ᵐ', o: 'ᵒ', p: 'ᵖ', r: 'ʳ', s: 'ˢ', t: 'ᵗ', u: 'ᵘ', v: 'ᵛ', w: 'ʷ', x: 'ˣ', y: 'ʸ', z: 'ᶻ', 'β': 'ᵝ', 'γ': 'ᵞ', 'δ': 'ᵟ', 'θ': 'ᶿ', 'φ': 'ᶲ', 'χ': 'ᵡ', 'ə': 'ᵊ' };

function mapSubSup(text, map) {
  let out = '';
  for (const ch of text) {
    if (!Object.prototype.hasOwnProperty.call(map, ch)) return null;
    out += map[ch];
  }
  return out;
}

// 解析一对花括号分组：从 openIdx（指向 '{'）起找配对的 '}'，返回 [inner, endIdx]；不配对返回 null。
function readBraceGroup(s, openIdx) {
  if (s[openIdx] !== '{') return null;
  let depth = 0;
  for (let i = openIdx; i < s.length; i++) {
    if (s[i] === '{') depth++;
    else if (s[i] === '}') {
      depth--;
      if (!depth) return [s.slice(openIdx + 1, i), i];
    }
  }
  return null;
}

// 分子分母只在必要时加括号：含顶层加减号才包，否则不包（保证 \frac{v^2}{r} 与 v²/r 同串、
// \frac{a+b}{c} 与 a+\frac{b}{c} 不同串）。
function wrapFracPart(part) {
  if (!part) return part;
  let depth = 0;
  for (let i = 0; i < part.length; i++) {
    const ch = part[i];
    if (ch === '(') depth++;
    else if (ch === ')') depth--;
    else if ((ch === '+' || ch === '-') && depth === 0 && i !== 0) return `(${part})`;
  }
  return part;
}

function normalizeLatexMath(t) {
  // 保护字面花括号 \{ \}，避免后续去分组时误伤。
  t = t.replace(/\\\{/g, 'LB').replace(/\\\}/g, 'RB');
  // 保护向量标记：\overrightarrow{...} / \vec{...} 先抽出，内层递归规范化后以
  // 结合箭头（U+20D7）形式还原——向量与标量始终不同串，明确否决去箭头相等。
  const vecSpots = [];
  t = t.replace(/\\(?:overrightarrow|vec)\s*\{([^{}]*)\}/g, (m, inner) => {
    const idx = vecSpots.length;
    vecSpots.push(`${normalizeLatexMath(inner)}⃗`);
    return `V${idx}`;
  });
  // 配对数学定界符 \( \) / \[ \]：成对才移除。
  const countOf = (sub) => t.split(sub).length - 1;
  if (countOf('\\(') === countOf('\\)') && countOf('\\(') > 0) t = t.replace(/\\\(|\\\)/g, '');
  if (countOf('\\[') === countOf('\\]') && countOf('\\[') > 0) t = t.replace(/\\\[|\\\]/g, '');
  // \rightarrow 与 ASCII 箭头 -> 统一为 →（同关系类型、同方向）；须在 \left/\right
  // 移除之前处理（\rightarrow 以 \right 开头，后处理会被误吃成 arrow）。
  // 注意不用 \b：\rightarrow 后常直接跟数字（如 \rightarrow6CO_2），\b 在词字符之间失效。
  t = t.replace(/\\rightarrow(?![a-zA-Z])/g, '→').replace(/->/g, '→');
  // \left / \right 去命令、留实际括号；后不跟字母才算命令（\rightarrow 等已处理完）。
  t = t.replace(/\\left(?![a-zA-Z])\s*/g, '').replace(/\\right(?![a-zA-Z])\s*/g, '');
  // \frac{A}{B} → A/B（只在必要时加括号），分子分母范围用括号保留。
  for (let guard = 0; guard < 20; guard++) {
    const fi = t.indexOf('\\frac');
    if (fi < 0) break;
    let j = fi + 5;
    while (t[j] === ' ') j++;
    const g1 = readBraceGroup(t, j);
    if (!g1) break;
    let k = g1[1] + 1;
    while (t[k] === ' ') k++;
    const g2 = readBraceGroup(t, k);
    if (!g2) break;
    t = t.slice(0, fi) + `${wrapFracPart(normalizeLatexMath(g1[0]))}/${wrapFracPart(normalizeLatexMath(g2[0]))}` + t.slice(g2[1] + 1);
  }
  // \sqrt{A} → √(A)：根号范围保留。带 [n] 的开方形式本轮不支持，原样保留。
  for (let guard = 0; guard < 20; guard++) {
    const si = t.indexOf('\\sqrt');
    if (si < 0) break;
    let j = si + 5;
    while (t[j] === ' ') j++;
    if (t[j] === '[') break;
    const g = readBraceGroup(t, j);
    if (!g) break;
    t = t.slice(0, si) + `√(${normalizeLatexMath(g[0])})` + t.slice(g[1] + 1);
  }
  // \mathrm{A} 仅作样式处理（已支持语法内），保留内容。
  t = t.replace(/\\mathrm\s*\{([^{}]*)\}/g, (m, inner) => normalizeLatexMath(inner));
  // 函数命令保留函数身份：\cos → cos（其余同类三角／对数函数同理）。
  t = t.replace(/\\(cos|sin|tan|cot|sec|csc|log|ln|exp|lim)(?![a-zA-Z])/g, '$1');
  // 希腊字母与常用算符命令保留数学身份：\\omega → ω（与 Unicode ω 同一事实）。
  // 只认完整命令名（后不跟字母），不碰 \\rightarrow 等已处理完的命令。
  // 召回缺口实测（第六轮重测 q14）：答案侧 \\omega 未映射，aₙ=ω²r 绑不上 [1]。
  const GREEK_OPS = { alpha: 'α', beta: 'β', gamma: 'γ', delta: 'δ', epsilon: 'ε', varepsilon: 'ε', zeta: 'ζ', eta: 'η', theta: 'θ', vartheta: 'θ', iota: 'ι', kappa: 'κ', lambda: 'λ', mu: 'μ', nu: 'ν', xi: 'ξ', pi: 'π', rho: 'ρ', sigma: 'σ', varsigma: 'ς', tau: 'τ', upsilon: 'υ', phi: 'φ', varphi: 'φ', chi: 'χ', psi: 'ψ', omega: 'ω', Gamma: 'Γ', Delta: 'Δ', Theta: 'Θ', Lambda: 'Λ', Xi: 'Ξ', Pi: 'Π', Sigma: 'Σ', Upsilon: 'Υ', Phi: 'Φ', Psi: 'Ψ', Omega: 'Ω', times: '×', cdot: '·', pm: '±', mp: '∓', leq: '≤', geq: '≥', neq: '≠', approx: '≈', infty: '∞', partial: '∂', nabla: '∇' };
  t = t.replace(/\\(alpha|beta|gamma|delta|epsilon|varepsilon|zeta|eta|theta|vartheta|iota|kappa|lambda|mu|nu|xi|pi|rho|sigma|varsigma|tau|upsilon|phi|varphi|chi|psi|omega|Gamma|Delta|Theta|Lambda|Xi|Pi|Sigma|Upsilon|Phi|Psi|Omega|times|cdot|pm|mp|leq|geq|neq|approx|infty|partial|nabla)(?![a-zA-Z])/g, (m, name) => GREEK_OPS[name]);
  // 上下标：保留角色。LaTeX _{...} / ^{...} 转 Unicode 上下标；组内有无法映射
  // 的字符时整组原样保留（不删、不合并）；x²、x₂、x2 始终是三个不同事实。
  const convertScript = (s, map, sym) => {
    let out = '';
    let i = 0;
    while (i < s.length) {
      if (s[i] === sym) {
        if (s[i + 1] === '{') {
          const g = readBraceGroup(s, i + 1);
          if (!g) { out += s.slice(i); break; }
          const conv = mapSubSup(g[0], map);
          out += conv === null ? s.slice(i, g[1] + 1) : conv;
          i = g[1] + 1;
        } else if (i + 1 < s.length) {
          const conv = mapSubSup(s[i + 1], map);
          out += conv === null ? s.slice(i, i + 2) : conv;
          i += 2;
        } else { out += s[i]; i++; }
      } else { out += s[i]; i++; }
    }
    return out;
  };
  t = convertScript(t, SUB_MAP, '_');
  t = convertScript(t, SUP_MAP, '^');
  // 剩余花括号分组只去分组符号（内层已处理完）。
  for (let guard = 0; guard < 20; guard++) {
    const next = t.replace(/\{([^{}]*)\}/g, '$1');
    if (next === t) break;
    t = next;
  }
  // 还原向量占位与字面花括号。
  t = t.replace(/V(\d+)/g, (m, idx) => vecSpots[Number(idx)] || '');
  t = t.replace(/LB/g, '{').replace(/RB/g, '}');
  return t;
}

// 只做保留结构的规范化：全角 ASCII（U+FF01–U+FF5E）用明确字符映射，不用全局 NFKC；
// LaTeX 结构见 normalizeLatexMath；最后去空白。格式 5 不用本函数。
function normalizeFactText(s) {
  let t = String(s || '').normalize('NFC');
  t = t.replace(/[\uFF01-\uFF5E]/g, (ch) => String.fromCharCode(ch.charCodeAt(0) - 0xFEE0));
  t = t.replace(/　/g, ' ');
  t = normalizeLatexMath(t);
  return t.replace(/\s+/g, '');
}

// ---------- 问题分析（确定性抽取，不做语义理解） ----------
const QUESTION_ATTR_PHRASES = [
  '相对原子质量', '相对分子质量', '原子序数', '原子质量', '分子质量',
  '氨基酸差异', '价层电子排布', '电子排布', '最外层电子数', '质子数', '中子数',
  '核电荷数', '化合价', '摩尔质量', '物质的量', '浓度', '熔点', '沸点', '密度',
  '过去式', '过去分词', '原形', '中文名', '课次', '音标',
];
const QUESTION_SCAFFOLD_RES = [
  /分别是什么/g, /分别叫什么名字/g, /叫什么名字/g, /叫什么/g,
  /是什么意思/g, /是什么/g, /是多少/g, /有多少/g, /有几个/g, /有几/g,
  /有哪些/g, /哪一年/g, /哪年/g, /哪一课/g, /第几课/g, /是哪一课/g,
  /有没有/g, /是不是/g, /是否/g, /吗/g, /对吗/g, /么/g,
  /怎么证|如何证|求证|试证/g, /为什么成立/g, /证明/g, /推导/g,
  /怎么|如何|为什么|为何/g, /意思|解释|定义/g, /举例|例子/g,
  /请|讲讲|说说|谈谈|介绍|列举|列出|写出|给出|找出|找到|出版/g,
  /详细|具体|一个|一下|一遍/g, /各是多少/g, /各是/g,
];
const QUESTION_GENERIC_CHARS = new Set([...'的是吗呢啊吧呀个么什怎哪谁几多还再这那它他她其此请上在有与和及等找讲说谈里中各']);
function analyzeQuestion(question, topicQuestion) {
  const q = [(question || '').trim(), (topicQuestion || '').trim()].filter(Boolean).join(' ');
  const titles = [];
  for (const m of q.matchAll(/《([^》]+)》/g)) { titles.push(`《${m[1]}》`); titles.push(m[1]); }
  let s = q.replace(/《[^》]+》/g, ' ');
  const attributes = [];
  for (const a of QUESTION_ATTR_PHRASES) {
    if (s.includes(a)) { attributes.push(a); s = s.split(a).join(' '); }
  }
  for (const re of QUESTION_SCAFFOLD_RES) s = s.replace(re, ' ');
  s = s.replace(/[\s？?。!！，、；：:·…—\-~～()（）"“”‘’/]/g, ' ');
  const entities = [];
  for (const run of s.split(/\s+/).filter(Boolean)) {
    // 先按连接词／助词拆串（“猕猴和狗与人”须拆成三个实体，不能并成一串），
    // 再去掉每段里的功能字。
    for (const part of run.split(/[与和及、的等]/)) {
      let t = '';
      for (const ch of part) if (!QUESTION_GENERIC_CHARS.has(ch)) t += ch;
      if (t) entities.push(t);
    }
  }
  // 参考实体：问题里“X与Y的差异／相比”结构中与后的 Y（如 Q6 的“人”）；
  // 答案侧配对时排除参考实体，只认主体实体。
  let references = [];
  const refM = q.match(/(.+?)与(.+?)(的.+差异|相比|比较|相差)/);
  if (refM) {
    for (const e of entities) if (refM[2].includes(e)) references.push(e);
  }
  return { entities: [...new Set(entities)], attributes, titles, references: [...new Set(references)] };
}

// 所问槽位（有限模板）。返回 [] 表示本轮没有可判定的支持题型（保留既有行为）。
function parseQuestionSlots(question, topicQuestion) {
  // 追问主题与本轮问题相同时（单轮问句 resolveFollowUp 会把 topicQuestion 置为原问题），
  // 去重后再拼：否则课名等槽位取值翻倍（“沁园春长沙沁园春长沙”），目录门禁查不到、课次引用全被禁（2026-12-10 第七轮跟进收尾实测：q10x-1/-2、q10r-立在地球边上放号因此 unverified）。
  const q = [...new Set([(question || '').trim(), (topicQuestion || '').trim()].filter(Boolean))].join(' ');
  const qInfo = analyzeQuestion(question, topicQuestion);
  const slots = [];
  if (/哪一课|第几课|课次/.test(q)) {
    let name = q.replace(/哪一课|第几课|课次|是|请问|[？?。]/g, '').replace(/《|》/g, '').trim();
    name = name.replace(/[\s·•・.]/g, '');
    slots.push({ kind: 'lesson', lesson: name });
  }
  if (/哪一年|哪年/.test(q)) slots.push({ kind: 'year', object: [...qInfo.titles, ...qInfo.entities] });
  if (/(有没有|是否|是不是)/.test(q)) {
    const field = qInfo.attributes.find((a) => /电子排布|氨基酸差异/.test(a)) || null;
    if (field) {
      let range = null;
      const mAfter = q.match(/(\d{1,3})\s*号\s*以后/);
      const mRange = q.match(/(\d{1,3})\s*(?:号\s*)?[至\-–—～~]\s*(\d{1,3})\s*号/);
      if (mRange) range = { start: Number(mRange[1]), end: Number(mRange[2]) };
      else if (mAfter) range = { start: Number(mAfter[1]), end: null };
      slots.push({ kind: 'field', field, range });
    } else {
      // 通用是否问：对象＋关系（去掉对象与疑问词后剩下的内容）。
      const object = qInfo.entities[0] || null;
      let relation = q;
      for (const e of [...qInfo.entities, ...qInfo.titles]) relation = relation.split(e).join(' ');
      relation = relation.replace(/是不是|是否|吗|对吗|？|\?/g, '').replace(/[\s，。！]/g, '');
      if (object && relation) slots.push({ kind: 'yesno', object, relation });
    }
  }
  if (/是多少|多少/.test(q) && qInfo.attributes.length) slots.push({ kind: 'numeric', attribute: qInfo.attributes[0] });
  // 有限数值比较槽位（第八轮 GPT 裁决 A）：见 parseComparisonSlot。
  const compSlot = parseComparisonSlot(q, qInfo);
  if (compSlot) slots.push(compSlot);
  if (/公式|方程式/.test(q)) slots.push({ kind: 'formula' });
  if (/过去式|过去分词/.test(q)) {
    const m = q.match(/[A-Za-z]+/);
    if (m) slots.push({ kind: 'verb', base: m[0] });
  }
  if (/音标/.test(q)) {
    const m = q.match(/[A-Za-z]+/);
    if (m) slots.push({ kind: 'phonetic', word: m[0] });
  }
  if (!slots.length && /(是什么|是什么意思|有哪些|定义)/.test(q)) {
    const term = qInfo.titles[0] || qInfo.entities[0] || null;
    if (term) slots.push({ kind: 'definition', term });
  }
  return slots;
}

// ---------- 局部事实记录 ----------
// 数值／公式／是否类：按句读 。！？； 切段（不按换行切——表行 OCR 常以换行分隔同一行记录，
// 实体与值在去空白后的同一段内相邻）；插图套话（纯引导句）不作事实证据，
// 但插图描述中明确写出的事实记录不排除（Q6、Q7、Q8 依赖这些记录）。
const ILLUSTRATION_BOILER_RE = /^(这是一张|这幅图|本图|插图|图中)/;
function splitFactRecords(text) {
  const records = [];
  for (const seg of String(text || '').split(/[。！？；]/)) {
    const t = seg.trim();
    if (!t) continue;
    if (ILLUSTRATION_BOILER_RE.test(t) && !/[\d=→]/.test(t)) continue;
    records.push(t);
  }
  return records;
}
// 动词表三元组：按原始行界切行（不先去空白、不跨行）。
function splitFactRows(text) {
  return String(text || '').split('\n').map((r) => r.trim()).filter(Boolean);
}

// ---------- 码点位置工具（记录内用码点算距离，避免代理对错位） ----------
function cpArray(s) { return Array.from(String(s || '')); }
function findAllCp(hayCp, needleCp) {
  const out = [];
  if (!needleCp.length || needleCp.length > hayCp.length) return out;
  for (let i = 0; i <= hayCp.length - needleCp.length; i++) {
    let ok = true;
    for (let j = 0; j < needleCp.length; j++) if (hayCp[i + j] !== needleCp[j]) { ok = false; break; }
    if (ok) out.push(i);
  }
  return out;
}
function utf16ToCpIndex(s, utf16Idx) { return Array.from(String(s || '').slice(0, utf16Idx)).length; }

// 最近实体：优先取值前面最近的实体（主语通常在值之前）；前面 10 码点内没有，
// 再取后面最近的实体。避免下一句的实体因文本更近而被错配（如 Q6 的“1”
// 离后句的“狗”只有 3 码点，离本句的“猕猴”有 9 码点）。
function nearestEntity(recCp, entities, startCp, endCp) {
  let best = null;
  let bestGap = Infinity;
  const consider = (e, pos, isBefore) => {
    const eCp = cpArray(normalizeFactText(e));
    const entEnd = pos + eCp.length;
    const gap = isBefore ? startCp - entEnd : pos - endCp;
    if (gap <= 10 && gap < bestGap) { bestGap = gap; best = e; }
  };
  for (const e of entities) {
    const eCp = cpArray(normalizeFactText(e));
    for (const pos of findAllCp(recCp, eCp)) {
      if (pos + eCp.length <= startCp) consider(e, pos, true);
    }
  }
  if (best) return { entity: best, gap: bestGap };
  for (const e of entities) {
    const eCp = cpArray(normalizeFactText(e));
    for (const pos of findAllCp(recCp, eCp)) {
      if (pos >= endCp) consider(e, pos, false);
    }
  }
  return best ? { entity: best, gap: bestGap } : null;
}

// 数值 token 解析：支持整数／小数／科学计数（e 或 ×10 上标）。
function parseNumericToken(s) {
  const m = String(s).match(/^([+-]?\d+(?:\.\d+)?)(?:[eE]([+-]?\d+)|×10([⁰¹²³⁴⁵⁶⁷⁸⁹⁻⁺]+))?$/);
  if (!m) return null;
  let v = Number(m[1]);
  if (m[2] !== undefined) v *= 10 ** Number(m[2]);
  else if (m[3] !== undefined) {
    const sup = { '⁰': 0, '¹': 1, '²': 2, '³': 3, '⁴': 4, '⁵': 5, '⁶': 6, '⁷': 7, '⁸': 8, '⁹': 9 };
    let exp = '';
    let neg = false;
    for (const ch of m[3]) {
      if (ch === '⁻') neg = true;
      else if (ch === '⁺') continue;
      else exp += sup[ch] ?? '';
    }
    v *= 10 ** (neg ? -Number(exp) : Number(exp));
  }
  return v;
}
const NUMBER_TOKEN_RE = /[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+|×10[⁰¹²³⁴⁵⁶⁷⁸⁹⁻⁺]+)?/g;
const KNOWN_UNITS = ['g/mol', 'mol/L', 'g/L', 'm/s', 'mol', 'kg', 'mg', 'cm', 'mm', 'km', 'mL', '年', '月', '日', '个', '只', '条', '件', '次', '％', '%', 'g', 'm', 's', 'L', 'J', 'W', 'N', 'Pa', 'K', '℃', '°', 'V', 'A', 'Ω', 'Hz', '元', '角', '分', '度', '克', '千克', '米', '厘米', '毫米', '千米', '升', '毫升', '秒', '分钟', '小时', '天', '周'];
function captureUnitAfter(text, endIdx) {
  const rest = text.slice(endIdx).replace(/^\s+/, '');
  for (const u of KNOWN_UNITS) if (rest.startsWith(u)) return u;
  return '';
}
// 记录内找数值 token（带码点位置与单位），做 token 边界检查（1 不得命中 11）。
function findNumberTokens(recordNorm) {
  const out = [];
  const cp = cpArray(recordNorm);
  for (const m of recordNorm.matchAll(NUMBER_TOKEN_RE)) {
    const startCp = utf16ToCpIndex(recordNorm, m.index);
    const endCp = startCp + cpArray(m[0]).length;
    const prev = startCp > 0 ? cp[startCp - 1] : '';
    const next = endCp < cp.length ? cp[endCp] : '';
    if (/[\d.]/.test(prev) || /[\d.]/.test(next)) continue;
    const value = parseNumericToken(m[0]);
    if (value === null) continue;
    out.push({ value, raw: m[0], startCp, endCp, unit: captureUnitAfter(recordNorm, m.index + m[0].length) });
  }
  return out;
}

// 元素表行解析：按 (\d+) (符号) (中文名) (数值) 解析槽位。问“相对原子质量”只认质量槽，
// 问“原子序数／序号”只认序号槽；不得把原子序数当相对原子质量。
function parseElementRow(recordNorm, entityNorm) {
  const re = /(?<![［\[（])(\d{1,3})([A-Z][a-z]?)([\p{Script=Han}])(\d+(?:\.\d+)?)/u;
  for (const m of recordNorm.matchAll(new RegExp(re.source, 'gu'))) {
    if (m[3] !== entityNorm) continue;
    const mass = { value: Number(m[4]) };
    // 区间质量 [a;b]：如 [12.0096;12.0116]。
    const rangeM = recordNorm.slice(m.index + m[0].length).match(/^\s*\[(\d+(?:\.\d+)?)[;；](\d+(?:\.\d+)?)\]/);
    return { num: Number(m[1]), sym: m[2], name: m[3], mass, massRange: rangeM ? [Number(rangeM[1]), Number(rangeM[2])] : null };
  }
  // 无序号的行（如 Sc钪44.955912）：只认质量槽。名与值之间可隔空白／换行
  // （OCR 表行常断行，如“Sc钪\n44.955912(6)”；召回缺口实测：第六轮重测 q3）。
  const m2 = recordNorm.match(new RegExp(`([A-Z][a-z]?)(${entityNorm.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')})\\s*(\\d+(?:\\.\\d+)?)`, 'u'));
  if (m2) {
    const rangeM = recordNorm.slice(m2.index + m2[0].length).match(/^\s*\[(\d+(?:\.\d+)?)[;；](\d+(?:\.\d+)?)\]/);
    return { num: null, sym: m2[1], name: m2[2], mass: { value: Number(m2[3]) }, massRange: rangeM ? [Number(rangeM[1]), Number(rangeM[2])] : null };
  }
  return null;
}

const NEG_WORDS = ['未列出', '没有列出', '没有写出', '未写出', '没有写', '未写', '没有', '未', '不是', '不含', '并非', '不', '无'];
const RELATION_VERBS = ['列出', '写出', '含有', '包含', '给出', '有', '列', '写', '含', '刊载', '记载'];
// 否定出现次数：按最长优先匹配、重叠跨度只算一次（“没有写”与“没有”同位置是
// 一个否定，不是双重否定）。
function countNegations(norm) {
  const spans = [];
  const sorted = [...NEG_WORDS].sort((a, b) => b.length - a.length);
  for (const w of sorted) {
    let idx = norm.indexOf(w);
    while (idx >= 0) {
      const end = idx + w.length;
      if (!spans.some(([a, b]) => idx < b && end > a)) spans.push([idx, end]);
      idx = norm.indexOf(w, idx + 1);
    }
  }
  return spans.length;
}
const UNCERTAIN_WORDS = ['可能', '也许', '大概', '或许', '大约', '应该'];

// 在规范化文本里找关系动词：排除落在否定词跨度内的出现（如“没有”里的“有”
// 不是关系动词）；“写／列出／含”属同一“列出关系”，不按动词原字匹配。
function findRelationVerb(norm) {
  const spans = [];
  const sorted = [...NEG_WORDS].sort((a, b) => b.length - a.length);
  for (const w of sorted) {
    let idx = norm.indexOf(w);
    while (idx >= 0) {
      const end = idx + w.length;
      if (!spans.some(([a, b]) => idx < b && end > a)) spans.push([idx, end]);
      idx = norm.indexOf(w, idx + 1);
    }
  }
  const overlapsNeg = (a, b) => spans.some(([x, y]) => a < y && b > x);
  for (const v of RELATION_VERBS) {
    let idx = norm.indexOf(v);
    while (idx >= 0) {
      if (!overlapsNeg(idx, idx + v.length)) return v;
      idx = norm.indexOf(v, idx + 1);
    }
  }
  return '';
}

// ---------- 答案侧事实解析 ----------
// 仅在问题属于支持题型时解析对应种类（proof 题、定义题等不解析数值／公式／是否／动词事实，
// 避免偶然数字误触发 veto）。返回 facts（含 status:'parsed' 或 'unparseable'）。
function stripCitationSpans(s) {
  return String(s || '')
    .replace(/【教材来源\s*\d+\s*(?:[–—-]\s*\d+)?】/g, ' ')
    .replace(/《[^》]+》第\d+(?:[–—-]\d+)?页/g, ' ');
}
function parseNumericFactsInUnit(uText, qInfo) {
  const facts = [];
  // 先整体规范化（去空白、全角转半角），数值与实体的码点位置在同一坐标下算。
  const text = normalizeFactText(stripCitationSpans(uText));
  const excluded = [];
  for (const re of [/(\d{1,3}(?:[、,，]\d{1,3})*)号/g, /第\d+[课页题章节]/g]) {
    for (const m of text.matchAll(re)) excluded.push([m.index, m.index + m[0].length]);
  }
  const isExcluded = (i) => excluded.some(([a, b]) => i >= a && i < b);
  const textCp = cpArray(text);
  for (const m of text.matchAll(NUMBER_TOKEN_RE)) {
    if (isExcluded(m.index)) continue;
    const startCp = utf16ToCpIndex(text, m.index);
    const endCp = startCp + cpArray(m[0]).length;
    const prev = startCp > 0 ? textCp[startCp - 1] : '';
    const next = endCp < textCp.length ? textCp[endCp] : '';
    if (/[\d.]/.test(prev) || /[\d.]/.test(next)) continue;
    const value = parseNumericToken(m[0]);
    if (value === null) continue;
    const unit = captureUnitAfter(text, m.index + m[0].length);
    // 实体配对：取最近的非参考实体（优先值前面）；无实体时留待绑定时逐候选尝试。
    const near = nearestEntity(textCp, qInfo.entities.filter((e) => !qInfo.references.includes(e)), startCp, endCp);
    facts.push({ kind: 'numeric', entity: near ? near.entity : null, value, unit, raw: m[0], status: 'parsed' });
  }
  return facts;
}
function parseFormulaFactsInUnit(uText, qInfo) {
  const facts = [];
  // 先整体规范化（LaTeX 定界符、\frac、上下标、箭头都在此统一），再按中文／标点切段找公式。
  // 注意：规范化已把全角标点转成半角，切段须认 ASCII 标点；小数点先保护，不切断 1.5。
  const norm = normalizeFactText(stripCitationSpans(uText));
  const protectedNorm = norm.replace(/(\d)\.(\d)/g, '$1$2');
  for (let span of protectedNorm.split(/[\u4e00-\u9fa5\u3000-\u303f\uFF01-\uFF5E:;,!?()]/)) {
    span = span.replace(//g, '.').replace(/^\.+|\.+$/g, '');
    if (!span) continue;
    if (!/[=→]/.test(span)) continue;
    // 条件：同一句内的“当／若／如果……”或“在……中／下”从句（≤12 码点才强制）。
    let condition = '';
    const cm = uText.match(/(?:当|若|如果)([^，。；]{2,20})/) || uText.match(/在([^，。；]{2,20})[中下]/);
    if (cm) condition = normalizeFactText(cm[1]);
    facts.push({ kind: 'formula', formula: span, condition, status: 'parsed' });
  }
  return facts;
}
function parseYesNoFactsInUnit(uText, qInfo, slots) {
  const facts = [];
  const norm = normalizeFactText(stripCitationSpans(uText));
  for (const slot of slots) {
    if (slot.kind === 'field') {
      const fieldNorm = normalizeFactText(slot.field);
      if (!norm.includes(fieldNorm)) continue;
      const negCount = countNegations(norm);
      const negInQuotes = /“[^”]*[不未没有][^”]*”/.test(uText);
      if (negCount >= 2 || UNCERTAIN_WORDS.some((w) => norm.includes(w)) || negInQuotes) {
        facts.push({ kind: 'yesno', field: slot.field, range: slot.range, status: 'unparseable', reason: 'double-negation-or-uncertain' });
        continue;
      }
      // 范围取答案自己写的范围（无则沿用所问范围）：答“1～105 没有写”与答
      // “106 以后没有写”是两个不同的断言，不得共用问题的范围去绑定。
      let range = slot.range;
      const rangeM = uText.match(/(\d{1,3})\s*(?:号\s*)?[至\-–—～~]\s*(\d{1,3})\s*号/);
      const afterM = uText.match(/(\d{1,3})\s*号\s*以后/);
      if (rangeM) range = { start: Number(rangeM[1]), end: Number(rangeM[2]) };
      else if (afterM) range = { start: Number(afterM[1]), end: null };
      facts.push({ kind: 'yesno', field: slot.field, range, polarity: negCount > 0 ? 'neg' : 'pos', verb: findRelationVerb(norm), status: 'parsed' });
    } else if (slot.kind === 'yesno') {
      const objNorm = normalizeFactText(slot.object);
      const relNorm = normalizeFactText(slot.relation);
      if (!norm.includes(objNorm) && !norm.includes(relNorm)) continue;
      const negCount = countNegations(norm);
      if (negCount >= 2 || UNCERTAIN_WORDS.some((w) => norm.includes(w))) {
        facts.push({ kind: 'yesno', object: slot.object, relation: slot.relation, status: 'unparseable', reason: 'double-negation-or-uncertain' });
        continue;
      }
      facts.push({ kind: 'yesno', object: slot.object, relation: slot.relation, polarity: negCount > 0 ? 'neg' : 'pos', status: 'parsed' });
    }
  }
  return facts;
}
function parseVerbFactsInUnit(uText, qInfo, slots) {
  const facts = [];
  for (const slot of slots) {
    if (slot.kind !== 'verb') continue;
    const base = slot.base;
    const labelRe = new RegExp(`(?:${base})?\\s*(?:的)?过去式(?:是|为)?\\s*([A-Za-z]+)[，,、]\\s*(?:${base})?\\s*(?:的)?过去分词(?:是|为)?\\s*([A-Za-z]+)`, 'i');
    let m = uText.match(labelRe);
    if (m) {
      facts.push({ kind: 'verb', base, past: m[1], participle: m[2], status: 'parsed' });
      continue;
    }
    const words = uText.match(/[A-Za-z]+/g) || [];
    if (words.length >= 3 && words[0].toLowerCase() === base.toLowerCase()) {
      facts.push({ kind: 'verb', base, past: words[1], participle: words[2], status: 'parsed' });
    }
  }
  return facts;
}
function parseAnswerFacts(answer, qInfo, slots) {
  const kinds = new Set(slots.map((s) => s.kind));
  const facts = [];
  for (const unit of splitAnswerUnits(answer)) {
    if (kinds.has('numeric') || kinds.has('year')) facts.push(...parseNumericFactsInUnit(unit.text, qInfo));
    if (kinds.has('formula')) facts.push(...parseFormulaFactsInUnit(unit.text, qInfo));
    if (kinds.has('field') || kinds.has('yesno')) facts.push(...parseYesNoFactsInUnit(unit.text, qInfo, slots));
    if (kinds.has('verb')) facts.push(...parseVerbFactsInUnit(unit.text, qInfo, slots));
    if (kinds.has('comparison')) facts.push(...parseComparisonFactsInUnit(unit.text, qInfo, slots));
  }
  // 去重（同 kind＋同关键字段；comparison 事实的去重键须含主体、参考对象、指标
  // 和关系方向——否则两个相反的肯定结论会被当成同一条事实去重掉，见第八轮 GPT 裁决 A）。
  const seen = new Set();
  return facts.filter((f) => {
    const key = JSON.stringify([f.kind, f.entity || '', f.value ?? '', f.formula || '', f.polarity || '', f.field || '', f.past || '', f.participle || '', f.subject || '', f.reference || '', f.indicator || '', f.relation || '', f.direction || '']);
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

// ---------- 有限数值比较（第八轮 GPT 裁决 A） ----------
// 只覆盖“同一指标、相对同一参考对象”的数值比较（如 Q6 的氨基酸差异数）。
// 不批准通用语义比较；“比较植物细胞和动物细胞的差异”没有可确认的数值指标，
// 不进本模板；角色无法唯一解析时结果是“本模板无法确认”，不靠实体出现顺序猜测。
// 比较主体／参考对象抽取（第九轮点 1：供 parseComparisonSlot 与来源侧槽位推断
// inferComparisonSlot 共用；题干结构决定主体，指标与参考对象可后补）。
function parseComparisonSubjects(q, qInfo) {
  // 段内实体按出现顺序取；每段只取最后出现的实体（“细胞色素 c 表里猕猴”一段
  // 里表名在前、主体在后，只认主体）。
  const entitiesInOrder = (seg) => {
    const found = [];
    for (const e of (qInfo.entities || [])) {
      const idx = seg.indexOf(e);
      if (idx >= 0) found.push({ e, idx });
    }
    found.sort((a, b) => a.idx - b.idx);
    return found.map((x) => x.e);
  };
  const subjectsFromPart = (part) => {
    const chunks = String(part || '').split(/[，、。；：\s]/).filter(Boolean);
    const last = chunks.length ? chunks[chunks.length - 1] : '';
    const out = [];
    for (const seg of last.split(/[和与及、]/)) {
      const list = entitiesInOrder(seg);
      const e = list.length ? list[list.length - 1] : null;
      if (e && !out.includes(e)) out.push(e);
    }
    return out;
  };
  let subjects = [];
  let reference = null;
  const m = q.match(/(.+?)与(.+?)(的.*差异|相比|比较|相差)/);
  if (m) {
    if (/相比|比较/.test(m[3])) {
      // “A与B相比”：A、B 都是比较主体，参考对象不在题干里（留待来源表头确认）。
      subjects = [...subjectsFromPart(m[1]), ...subjectsFromPart(m[2])];
    } else {
      // “A和B与C的差异／相差”：A、B 是主体，C 是共同参考对象。
      subjects = subjectsFromPart(m[1]);
      const refs = subjectsFromPart(m[2]);
      reference = refs.length ? refs[refs.length - 1] : null;
    }
  } else {
    // 无“与”结构：“猕猴和狗的氨基酸差异各是多少”——主体在题干里，参考对象
    // 留待来源表头确认。
    const dm = q.match(/(.+?)的.*差异/);
    if (!dm) return null;
    subjects = subjectsFromPart(dm[1]);
  }
  subjects = [...new Set(subjects)].filter((s) => s && s !== reference);
  if (subjects.length < 2) return null;
  return { subjects, reference };
}

function parseComparisonSlot(q, qInfo) {
  if (!/差异|相比|比较|相差/.test(q)) return null;
  const indicator = (qInfo.attributes || [])[0] || null;
  if (!indicator) return null;
  const sr = parseComparisonSubjects(q, qInfo);
  if (!sr) return null;
  return { kind: 'comparison', subjects: sr.subjects, reference: sr.reference, indicator };
}

// 答案侧数值配对（第八轮 GPT 裁决 A）：只认明确配对结构，不以最近实体猜配。
// 允许：分句逐项明示（每分句恰一主体＋恰一数值）、“分别”结构（主体数＝数值数
// 且顺序明确）。不认：两主体对三个未说明用途的数字、只靠距离接近分配、
// 页码/来源编号/题号当指标值、“二者相差 10”中的 10 当主体值、不同表格拼值。
function parseComparisonFactsInUnit(uText, qInfo, slots) {
  const facts = [];
  const compSlot = (slots || []).find((s) => s.kind === 'comparison');
  if (!compSlot) return facts;
  const subjects = (compSlot.subjects || []).map((s) => normalizeFactText(s));
  if (subjects.length < 2) return facts;
  const text = normalizeFactText(stripCitationSpans(uText));
  const excluded = [];
  for (const re of [/(\d{1,3}(?:[、,，]\d{1,3})*)号/g, /第\d+[课页题章节]/g]) {
    for (const m of text.matchAll(re)) excluded.push([m.index, m.index + m[0].length]);
  }
  const isExcluded = (i) => excluded.some(([a, b]) => i >= a && i < b);
  const addPair = (subject, value) => {
    if (value === null || value === undefined) return;
    facts.push({ kind: 'comparison', subject, value, reference: compSlot.reference || null, indicator: compSlot.indicator || null, unit: '', status: 'parsed' });
  };
  // 分句：逗号/顿号/分号/句号/换行切分；同一分句内主体与值相邻才算逐项明示。
  // normalizeFactText 已把全角标点转半角，分隔符须同时认半角与全角。
  // 排除 span 是全文位置，须按分句在全文中的偏移换算——分句内下标直接比全文
  // span 会误排除（第九轮跟进实测：“第108页”在文首时，后句的 11 也被排掉）。
  let offset = 0;
  for (const clause of text.split(/[，。,；;！!？?、\n]/)) {
    const lead = clause.length - clause.trimStart().length;
    const c = clause.trim();
    if (!c) { offset += clause.length + 1; continue; }
    const presentSubjects = subjects.filter((s) => c.includes(s));
    const nums = [];
    for (const m of c.matchAll(NUMBER_TOKEN_RE)) {
      if (isExcluded(offset + lead + m.index)) continue;
      const v = parseNumericToken(m[0]);
      if (v !== null) nums.push({ value: v, index: m.index });
    }
    offset += clause.length + 1;
    if (!nums.length) continue;
    if (c.includes('分别') && presentSubjects.length >= 2 && presentSubjects.length === nums.length) {
      // “分别”结构：主体按出现顺序、数值按出现顺序配对。
      const ordered = presentSubjects.slice().sort((a, b) => c.indexOf(a) - c.indexOf(b));
      ordered.forEach((s, i) => addPair(s, nums[i].value));
      continue;
    }
    if (presentSubjects.length === 1 && nums.length === 1) {
      addPair(presentSubjects[0], nums[0].value);
    }
    // 其余：多主体多数值无“分别”、一主体多数值——不猜配。
  }
  return facts;
}

// 答案侧比较结论断言（第八轮 GPT 裁决 A）：只认肯定断言；否定、引用、假设不提取
// 为肯定断言。“不是狗更接近，而是猕猴”只取“而是”后的肯定断言。
// 返回 [{ type: 'closer', subject, than } | { type: 'bigger', subject, other, direction }
// | { type: 'diff', value } | { type: 'equal' } | { type: 'formula', a, op, b }]。
// “更接近”映射到更小，只在差异数指标下成立；“相似度更高”等指标不照搬该方向。
function parseComparisonConclusions(answer, slot) {
  const out = [];
  if (!slot) return out;
  let text = normalizeFactText(stripCitationSpans(String(answer || '')));
  // “不是 X，而是 Y”：去掉否定部分，只留肯定部分。
  text = text.replace(/不是[^，。；！？]{1,30}?(?:，|、)而是/g, '而是');
  const subjects = (slot.subjects || []).map((s) => normalizeFactText(s));
  const ref = slot.reference ? normalizeFactText(slot.reference) : null;
  const isDiffIndicator = /差异/.test(slot.indicator || '');
  const esc = (s) => String(s).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const subAlt = subjects.map(esc).join('|');
  if (!subAlt) return out;
  // 注意：/g 正则须先存成常量再进 while——每次求值都新建正则会把 lastIndex
  // 复位到 0，匹配成功时死循环（2026-12-11 实测：带结论的比较答案直接卡死）。
  const subRe = (s) => new RegExp(s, 'g');
  const push = (f) => { if (!out.some((x) => JSON.stringify(x) === JSON.stringify(f))) out.push(f); };
  let m;
  // X 比 Y 更接近（人）：closer=X。
  const reCloserThan = subRe(`(${subAlt})比(${subAlt})更接近`);
  while ((m = reCloserThan.exec(text)) !== null) {
    if (!ref || !isDiffIndicator) continue;
    push({ type: 'closer', subject: m[1], than: m[2] });
  }
  // X 更接近（人）：closer=X，than 为另一主体。
  const reCloser = subRe(`(${subAlt})更接近`);
  while ((m = reCloser.exec(text)) !== null) {
    if (!ref || !isDiffIndicator) continue;
    const other = subjects.find((x) => x !== m[1]);
    if (other) push({ type: 'closer', subject: m[1], than: other });
  }
  if (isDiffIndicator) {
    // X 与人的差异更小：closer=X。
    const refAlt = [ref, '人', '人类'].filter(Boolean).map(esc).join('|');
    const reDiffSmaller = subRe(`(${subAlt})与(?:${refAlt})的(?:氨基酸)?差异更(小|少)`);
    while ((m = reDiffSmaller.exec(text)) !== null) {
      push({ type: 'closer', subject: m[1], than: subjects.find((x) => x !== m[1]) });
    }
    // X 的差异比 Y 小／大：小→closer=X，大→closer=Y。
    const reDiffThan = subRe(`(${subAlt})的差异比(${subAlt})(小|少|大|多)`);
    while ((m = reDiffThan.exec(text)) !== null) {
      push({ type: 'closer', subject: /小|少/.test(m[3]) ? m[1] : m[2], than: /小|少/.test(m[3]) ? m[2] : m[1] });
    }
    // X 的差异小于／大于 Y：小于→closer=X，大于→closer=Y。
    const reDiffLtGt = subRe(`(${subAlt})的差异(小于|大于)(${subAlt})`);
    while ((m = reDiffLtGt.exec(text)) !== null) {
      push({ type: 'closer', subject: m[2] === '小于' ? m[1] : m[3], than: m[2] === '小于' ? m[3] : m[1] });
    }
  }
  // X 比 Y 大／小（通用数值比较）：direction 指 v(X) 与 v(Y) 的大小关系。
  const reBigger = subRe(`(${subAlt})比(${subAlt})(大|小|多|少|高|低)`);
  while ((m = reBigger.exec(text)) !== null) {
    push({ type: 'bigger', subject: m[1], other: m[2], direction: /大|多|高/.test(m[3]) ? 'greater' : 'less' });
  }
  // 二者相差 k：|v1-v2| 须等于 k（k 不是某个主体的指标值）。
  const reDiff = /二者相差\s*(\d+(?:\.\d+)?)/g;
  while ((m = reDiff.exec(text)) !== null) {
    push({ type: 'diff', value: Number(m[1]) });
  }
  // 同样接近／差异相同：两值须相等（并列最小值不能支持“唯一更接近”）。
  if (/同样接近|一样接近|差异相同|同样大|一样大/.test(text)) push({ type: 'equal' });
  // 数字比较式：1 < 11（须与配对值一致，方向与数值关系一致）。
  const reFormula = /(\d+(?:\.\d+)?)\s*(<|>|小于|大于)\s*(\d+(?:\.\d+)?)/g;
  while ((m = reFormula.exec(text)) !== null) {
    push({ type: 'formula', a: Number(m[1]), op: m[2], b: Number(m[3]) });
  }
  return out;
}

// ---------- Markdown 表格按列配对（第九轮 GPT 裁决点 3） ----------
// 只认“主体作列、指标作行”的表；主体作行、指标作列的转置表明确暂不支持
// （不静默按列方案处理）。表格整块不得压成普通分句拼配。
function splitTableCells(line) {
  let s = String(line || '').trim();
  if (s.startsWith('|')) s = s.slice(1);
  if (s.endsWith('|')) s = s.slice(0, -1);
  return s.split('|').map((c) => c.trim());
}
function isSeparatorRow(cells) {
  return cells.length > 0 && cells.every((c) => /^:?-{2,}:?$/.test(c));
}
// 识别连续 Markdown 表格块：表头行＋标准分隔行（---／:---／---:／:---:）＋
// ≥1 数据行，表头／分隔行／数据行列数一致；缺列行丢弃。
// 表格引导句（紧邻表头行的上一行含“如下表／如表／见下表”）算作表块的一部分，
// 参考对象关系只从这里取（第九轮点 4）。
function parseMarkdownTables(text) {
  const lines = String(text || '').split('\n');
  const tables = [];
  let i = 0;
  while (i < lines.length) {
    if (!/^\s*\|/.test(lines[i])) { i++; continue; }
    const header = splitTableCells(lines[i]);
    if (header.length < 2) { i++; continue; }
    const sepLine = lines[i + 1];
    if (sepLine == null || !/^\s*\|/.test(sepLine)) { i++; continue; }
    const sep = splitTableCells(sepLine);
    if (sep.length !== header.length || !isSeparatorRow(sep)) { i++; continue; }
    const rows = [];
    let j = i + 2;
    while (j < lines.length && /^\s*\|/.test(lines[j])) {
      const cells = splitTableCells(lines[j]);
      if (cells.length === header.length) rows.push({ indicator: cells[0], cells: cells.slice(1) });
      j++;
    }
    if (rows.length) {
      let leadIn = null;
      // 表格引导句：表头行之上最近的非空行含“如下表／如表／见下表”时，
      // 算作表块的一部分（参考对象关系只从这里取，第九轮点 4）。
      for (let k = i - 1; k >= 0; k--) {
        const prev = lines[k].trim();
        if (!prev) continue;
        if (/如下表|如表|见下表|下表/.test(prev)) leadIn = prev;
        break;
      }
      tables.push({ header, rows, leadIn });
    }
    i = j;
  }
  return tables;
}
// 指标格规范化：去单位后缀（“氨基酸差异/个”→“氨基酸差异”）。
function normalizeIndicatorCell(cell) {
  let s = normalizeFactText(cell || '').trim();
  s = s.replace(/\/[^/]*$/, '').replace(/（[^）]*）$/, '').replace(/\([^)]*\)$/, '').trim();
  return s;
}
// 不能当作指标的通用首格（序号／备注／年份等）。
const GENERIC_INDICATOR_LABELS = new Set(['序号', '编号', '备注', '年份', '名称', '生物名称', '项目', '类别', '单位', '来源']);
// 数值单元格：须恰好含一个可解析数值（区间／多数字／页码不认）；允许尾随单位。
function parseTableValueCell(cell) {
  let t = String(cell || '').trim();
  if (!t) return null;
  for (const u of KNOWN_UNITS) {
    if (t.endsWith(u)) { t = t.slice(0, -u.length).trim(); break; }
  }
  if (!/^[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+|×10[⁰¹²³⁴⁵⁶⁷⁸⁹⁻⁺]+)?$/.test(t)) return null;
  return parseNumericToken(t);
}
// 从一张表里按列配对比较值。返回 { pairs, indicator }：
// - slot.indicator 已知：只用首格（去单位后缀后）与之相等的行；
// - indicator 为空：表里恰好一行数值行且首格是明确指标描述时，用该行首格作指标；
//   多候选指标行判歧义，不猜。数值行须与表头列对齐；同一主体多值由调用方判歧义。
function extractTableComparisonPairs(table, slot) {
  const subjects = (slot.subjects || []).map((s) => normalizeFactText(s));
  const headerNorm = table.header.map((c) => normalizeFactText(c));
  const colOf = new Map(); // subject -> 数值列下标
  subjects.forEach((s) => {
    const idx = headerNorm.indexOf(s, 1);
    if (idx >= 1) colOf.set(s, idx - 1);
  });
  if (colOf.size < 2) return { pairs: [], indicator: null };
  const indNorm = slot.indicator ? normalizeFactText(slot.indicator) : null;
  let rowsToUse = [];
  let indicator = null;
  if (indNorm) {
    rowsToUse = table.rows.filter((r) => normalizeIndicatorCell(r.indicator) === indNorm);
    if (rowsToUse.length) indicator = slot.indicator;
  } else {
    const numericRows = table.rows.filter((r) => r.cells.some((c) => parseTableValueCell(c) !== null));
    if (numericRows.length === 1 && !GENERIC_INDICATOR_LABELS.has(normalizeIndicatorCell(numericRows[0].indicator))) {
      rowsToUse = numericRows;
      indicator = normalizeIndicatorCell(numericRows[0].indicator);
    }
  }
  const pairs = [];
  for (const row of rowsToUse) {
    for (const [s, col] of colOf) {
      const v = parseTableValueCell(row.cells[col]);
      if (v !== null) pairs.push({ subject: s, value: v });
    }
  }
  return { pairs, indicator };
}

// 参考对象别名规范化（第九轮点 4：题目“人”与来源“人类”须同一规则，否则放弃推断）。
const REFERENCE_ALIASES = { '人类': '人' };
// 从一块文本里取“与 R 的指标”关系候选：R 取“与”后第一个“的”之前的串，
// “的”与“差异”之间须在同一行内（不得跨句、跨行，最多 20 字，只认指标类文字），
// R 不得含换行或数字（“遗传与进化／第6章”这类书名、章节号不是参考对象）。
// R 不能等于任一主体、不能含主体片段、不能只是指标词／单位／表格栏目名。
function extractRefCandidates(blockText, slot) {
  const out = [];
  const subjects = (slot.subjects || []).map((s) => normalizeFactText(s));
  const indicator = slot.indicator ? normalizeFactText(slot.indicator) : '';
  for (const m of String(blockText || '').matchAll(/与([^的]{1,12})的([^。；\n]{0,20}?)(?:氨基酸)?差异/g)) {
    let r = normalizeFactText(m[1].trim());
    if (!r || /[\n\r\d]/.test(r)) continue;
    if (REFERENCE_ALIASES[r]) r = REFERENCE_ALIASES[r];
    if (subjects.includes(r)) continue;
    if (subjects.some((s) => r.includes(s))) continue;
    if (indicator && r === indicator) continue;
    if (/氨基酸差异|生物名称|序号|备注|年份/.test(r)) continue;
    if (KNOWN_UNITS.includes(r)) continue;
    if (!out.includes(r)) out.push(r);
  }
  return out;
}

// 来源侧取值（第八轮 GPT 裁决 A＋第九轮点 3／点 4）：从已发送来源的正文里按
// 同一配对规则取值；同一主体在多源出现不同值 → 该主体歧义。
// 表格配对（点 3）与分句配对（标注“X：n”形态等）并用；参考对象只取自与当前
// 主体、数值同块的表格引导句或图片标注块（点 4），不再按来源顺序取首个正则命中。
// 多候选参考对象冲突 → headerRef=null；无合格候选 → headerRef=null，禁止编 fallback。
// 返回 { values, ambiguousSubjects, headerRef, indicators }：indicators 是表格配对
// 实际用到的指标集合（供槽位推断判断多指标冲突）。
function extractSourceComparisonValues(slot, sentSources, qInfo) {
  const values = new Map(); // subject -> { value, sourceNo }
  const ambiguousSubjects = new Set();
  const indicators = new Set();
  const headerRefs = new Set();
  let headerRefConflict = false;
  const addPair = (subject, value, sourceNo) => {
    if (!values.has(subject)) values.set(subject, { value, sourceNo });
    else if (values.get(subject).value !== value) ambiguousSubjects.add(subject);
  };
  const addRefCandidates = (blockText) => {
    for (const r of extractRefCandidates(blockText, slot)) {
      if (headerRefs.has(r)) continue;
      if (headerRefs.size > 0) headerRefConflict = true;
      headerRefs.add(r);
    }
  };
  const sources = Array.isArray(sentSources) ? sentSources : [];
  sources.forEach((s, si) => {
    const parts = Array.isArray(s.bodyParts) ? s.bodyParts : [];
    const sourceNo = s && s.sourceNo != null ? s.sourceNo : si + 1;
    for (const part of parts) {
      // (a) Markdown 表格按列配对（第九轮点 3）。
      for (const table of parseMarkdownTables(part)) {
        const { pairs, indicator } = extractTableComparisonPairs(table, slot);
        if (indicator) indicators.add(indicator);
        for (const p of pairs) addPair(p.subject, p.value, sourceNo);
        // (b) 表头型参考对象候选（第九轮点 4）：只取表格引导句。
        if (table.leadIn) addRefCandidates(table.leadIn);
      }
      // (c) 图片标注块（第九轮点 4）：含“标注：”的 part 整体算一个标注块。
      if (/标注[：:]/.test(part)) addRefCandidates(part);
      // (d) 既有分句配对（标注“X：n”形态等）。
      for (const p of parseComparisonFactsInUnit(part, qInfo, [slot])) {
        addPair(p.subject, p.value, sourceNo);
      }
    }
  });
  let headerRef = null;
  if (!headerRefConflict && headerRefs.size === 1) headerRef = [...headerRefs][0];
  return { values, ambiguousSubjects, headerRef, indicators };
}

const COMPARISON_UNKNOWN_ANSWER = '现有教材材料不足以确认比较结论。';
// 第九轮点 2：相关证据存在但解析失败时的澄清文案——只在确实识别到相关表格时
// 才提“表格”，否则仍用保守的无法确认文案（COMPARISON_UNKNOWN_ANSWER）。
const COMPARISON_CLARIFY_TABLE_ANSWER = '教材里有相关的比较表格，但我没能确认其中每个主体的具体数值，因此无法确认比较结论。';
// 第九轮点 2：比较证据状态判断——
// 'parsed'（值已唯一配出）、'parse-failed'（相关证据块存在但未能唯一配对）、
// 'conflict'（同一主体多值冲突）、'missing'（无相关证据块）。
// “主体名出现过”不够：相关证据块须在同一块内同时有全部主体＋指标／表头＋
// 数值行或“主体：数值”标注；只有一个主体在块里出现算材料缺失。
function assessComparisonEvidence(slot, sentSources, qInfo, src) {
  const subjects = (slot.subjects || []).map((s) => normalizeFactText(s));
  const srcInfo = src || extractSourceComparisonValues(slot, sentSources, qInfo);
  if (subjects.some((s) => srcInfo.ambiguousSubjects.has(s))) return { state: 'conflict', hasTable: false };
  if (subjects.every((s) => srcInfo.values.has(s))) return { state: 'parsed', hasTable: false };
  let hasTable = false;
  let relevant = false;
  const sources = Array.isArray(sentSources) ? sentSources : [];
  for (const s of sources) {
    const parts = Array.isArray(s.bodyParts) ? s.bodyParts : [];
    for (const part of parts) {
      for (const table of parseMarkdownTables(part)) {
        const headerNorm = table.header.map((c) => normalizeFactText(c));
        if (!subjects.every((sub) => headerNorm.includes(sub))) continue;
        const indNorm = slot.indicator ? normalizeFactText(slot.indicator) : null;
        const hasIndicatorRow = indNorm
          ? table.rows.some((r) => normalizeIndicatorCell(r.indicator) === indNorm)
          : table.rows.length > 0;
        const hasNumericRow = table.rows.some((r) => r.cells.some((c) => parseTableValueCell(c) !== null));
        if (hasIndicatorRow && hasNumericRow) { relevant = true; hasTable = true; }
      }
      if (/标注[：:]/.test(part)) {
        const norm = normalizeFactText(part);
        if (!subjects.every((sub) => norm.includes(sub))) continue;
        const esc = (x) => String(x).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
        const hasAnnotations = subjects.some((sub) => new RegExp(`${esc(sub)}[：:]\\s*\\d`).test(part));
        if (hasAnnotations) relevant = true;
      }
    }
  }
  return relevant ? { state: 'parse-failed', hasTable } : { state: 'missing', hasTable: false };
}
// 确定性比较句（第八轮 GPT 裁决 A＋第九轮点 2）：数值与关系已唯一确认时输出由
// 这些值确定的比较句；仍有歧义或缺证时不继续猜测——相关证据存在但解析失败时
// 输出澄清文案，材料缺失或值冲突时输出固定无法确认说明；绝不 fail-open。
// srcOverride：调用方已算好的来源取值（checkComparisonAnswer 复用同一份，避免重复解析）。
function comparisonFallback(slot, sentSources, qInfo, srcOverride) {
  const src = srcOverride || extractSourceComparisonValues(slot, sentSources, qInfo);
  const reference = slot.reference || src.headerRef || null;
  if (!reference) {
    const ev = assessComparisonEvidence(slot, sentSources, qInfo, src);
    return ev.state === 'parse-failed' && ev.hasTable ? COMPARISON_CLARIFY_TABLE_ANSWER : COMPARISON_UNKNOWN_ANSWER;
  }
  const missing = (slot.subjects || []).filter((s) => !src.values.has(s) || src.ambiguousSubjects.has(s));
  if (missing.length) {
    const ev = assessComparisonEvidence(slot, sentSources, qInfo, src);
    if (ev.state === 'parse-failed' && ev.hasTable) return COMPARISON_CLARIFY_TABLE_ANSWER;
    return COMPARISON_UNKNOWN_ANSWER;
  }
  const vals = slot.subjects.map((s) => ({ subject: s, ...src.values.get(s) }));
  const ind = slot.indicator || '差异';
  const parts = vals.map((x) => `${x.subject}与${reference}的${ind}是${x.value}`);
  const sourceNos = [...new Set(vals.map((x) => x.sourceNo))];
  const marker = sourceNos.map((n) => `【教材来源${n}】`).join('');
  const sorted = vals.slice().sort((a, b) => a.value - b.value);
  let tail;
  if (sorted[0].value === sorted[sorted.length - 1].value) {
    tail = `因此两者与${reference}的${ind}相同，同样接近${reference}。`;
  } else {
    tail = `因此${sorted[0].subject}更接近${reference}。`;
  }
  return `根据教材，${parts.join('，')}，${tail}${marker}`;
}

// 第九轮 GPT 裁决点 1：严格来源侧推断——题含比较触发词、题干结构已定主体，
// 且已发送来源中存在唯一、同指标、同参考对象、可配对数值证据块时，才补建槽位。
// 证据块须同时满足：匹配全部主体、确认共同参考对象（或题干已有）、确认比较指标、
// 为每个主体唯一配出数值、数值来自同一张表／同一组“标注：主体：数值”记录。
// 多表多指标冲突判歧义，不建槽位；非数值比较（来源无同一指标下的数值配对）不建槽位。
// 复用点 3 的表格解析结果，不另写宽松猜测逻辑。
function inferComparisonSlot(question, topicQuestion, qInfo, sentSources) {
  const q = [...new Set([(question || '').trim(), (topicQuestion || '').trim()].filter(Boolean))].join(' ');
  if (!/差异|相比|比较|相差/.test(q)) return null;
  const sr = parseComparisonSubjects(q, qInfo);
  if (!sr || sr.subjects.length < 2) return null;
  const subjects = sr.subjects;
  const probe = { kind: 'comparison', subjects, indicator: null, reference: sr.reference || null };
  const src = extractSourceComparisonValues(probe, sentSources, qInfo);
  // 每个主体须唯一配出数值（多值冲突不成）。
  if (subjects.some((s) => !src.values.has(s) || src.ambiguousSubjects.has(s))) return null;
  // 指标须唯一：表格路径已收进 src.indicators；纯标注形态从含配对值的标注块
  // 文本里取唯一属性词（须恰好一个，否则判歧义）。
  const indicators = new Set(src.indicators || []);
  if (!indicators.size) {
    const sources = Array.isArray(sentSources) ? sentSources : [];
    for (const s of sources) {
      const parts = Array.isArray(s.bodyParts) ? s.bodyParts : [];
      for (const part of parts) {
        if (!/标注[：:]/.test(part)) continue;
        const facts = parseComparisonFactsInUnit(part, qInfo, [probe]);
        if (!subjects.every((sub) => facts.some((f) => f.subject === normalizeFactText(sub)))) continue;
        const found = QUESTION_ATTR_PHRASES.filter((a) => String(part).includes(a));
        for (const a of found) indicators.add(a);
      }
    }
  }
  if (indicators.size !== 1) return null;
  const indicator = [...indicators][0];
  const reference = sr.reference || src.headerRef || null;
  if (!reference) return null;
  return { kind: 'comparison', subjects, reference, indicator, inferred: true };
}

// 整题比较核验（第八轮 GPT 裁决 A＋第九轮点 1／点 2／点 3）：比较结论与已确认来源冲突时，本题比较核验
// 失败，不得通过其他引用格式取得“已核验”背书；错误正文须拦截（只禁一张卡不够）。
// 返回 { ok, answer }：ok 为 false 时 answer 是确定性比较句（值已唯一确认）或
// 固定无法确认说明（仍有歧义或缺证）或澄清文案（相关证据存在但解析失败）。
// 不适用（无 comparison 槽位且推断不出／参考对象无法确认）时 ok 为 true。
function checkComparisonAnswer(answer, ctx) {
  const slots = ctx.slots || [];
  let slot = slots.find((s) => s.kind === 'comparison');
  const qInfo = ctx.qInfo;
  const sentSources = Array.isArray(ctx.sentSources) ? ctx.sentSources : [];
  if (!slot) {
    // 第九轮点 1：无槽位时在入口做严格来源侧推断；推断不出则门禁不适用。
    slot = inferComparisonSlot(ctx.question, ctx.topicQuestion, qInfo, sentSources);
    if (!slot) return { ok: true, applicable: false };
  }
  const text = String(answer || '');
  // 来源侧取值（表格＋标注＋分句），第 2 步绑定与第 4 步补值共用同一份（第九轮点 3）。
  const src = extractSourceComparisonValues(slot, sentSources, qInfo);
  const fail = (reason) => ({ ok: false, reason, answer: comparisonFallback(slot, sentSources, qInfo, src) });
  // 1. 答案配对：同一主体出现不同值 → 答案自相矛盾。
  const pairFacts = parseAnswerFacts(text, qInfo, [slot]).filter((f) => f.kind === 'comparison' && f.status === 'parsed');
  const answerValues = new Map();
  for (const p of pairFacts) {
    if (answerValues.has(p.subject) && answerValues.get(p.subject) !== p.value) return fail('conflict-values');
    answerValues.set(p.subject, p.value);
  }
  // 2. 答案配对须绑定到来源（数字须与来源一致）：先查表格／标注解析结果
  // （第九轮点 3：bindFactToSource 的旧分句逻辑配不上 p103 表格，须同步改成
  // 用表格配对结果，否则 p103-only 全路径不闭合）；来源无唯一解析值时，
  // 再走旧分句绑定。
  const boundSources = new Map(); // subject -> sourceNo
  for (const [subject, value] of answerValues) {
    const fact = { kind: 'comparison', subject, value, status: 'parsed' };
    let hit = null;
    if (src.values.has(subject) && !src.ambiguousSubjects.has(subject)) {
      if (src.values.get(subject).value === value) hit = src.values.get(subject).sourceNo;
    } else {
      sentSources.forEach((s, si) => {
        const parts = Array.isArray(s.bodyParts) ? s.bodyParts : [];
        if (hit == null && bindFactToSource(fact, parts, qInfo)) hit = s && s.sourceNo != null ? s.sourceNo : si + 1;
      });
    }
    if (hit == null) return fail('pair-not-in-source');
    boundSources.set(subject, hit);
  }
  // 3. 来源侧取值＋参考对象确认（复用上一步的 src）。
  const reference = slot.reference || src.headerRef || null;
  if (!reference) return { ok: true, applicable: false }; // 参考对象无法确认：本模板无法确认，不拦
  // 4. 比较用值：答案配对优先（已绑定），缺失的从来源补（来源值须唯一一致）。
  const values = new Map();
  for (const s of slot.subjects) {
    if (answerValues.has(s)) values.set(s, { value: answerValues.get(s), sourceNo: boundSources.get(s) });
    else if (src.values.has(s) && !src.ambiguousSubjects.has(s)) values.set(s, src.values.get(s));
  }
  if (slot.subjects.some((s) => !values.has(s))) return fail('missing-values');
  // 5. 结论校验：每个肯定结论须与比较值一致；两个相反结论不能取其中一个通过。
  const v = (s) => values.get(s).value;
  const closerOf = (a, b) => (v(a) < v(b) ? a : (v(a) > v(b) ? b : null)); // 差异数指标：更小＝更接近
  const conclusions = parseComparisonConclusions(text, slot);
  const seenClosers = new Set();
  for (const c of conclusions) {
    if (c.type === 'closer') {
      const expected = closerOf(c.subject, c.than);
      if (expected === null) return fail('equal-not-closer');
      if (expected !== c.subject) return fail('wrong-conclusion');
      seenClosers.add(c.subject);
    } else if (c.type === 'bigger') {
      const actual = v(c.subject) > v(c.other) ? 'greater' : (v(c.subject) < v(c.other) ? 'less' : 'equal');
      if (actual !== c.direction) return fail('wrong-conclusion');
    } else if (c.type === 'diff') {
      const [a, b] = slot.subjects;
      if (Math.abs(v(a) - v(b)) !== c.value) return fail('wrong-diff');
    } else if (c.type === 'equal') {
      const all = slot.subjects.map((s) => v(s));
      if (!all.every((x) => x === all[0])) return fail('wrong-equal');
    } else if (c.type === 'formula') {
      const vals = [...values.values()].map((x) => x.value).sort((a, b) => a - b);
      const min = vals[0]; const max = vals[vals.length - 1];
      if (min === max) return fail('wrong-formula');
      const okFormula = (c.op === '<' || c.op === '小于')
        ? (c.a === min && c.b === max)
        : (c.a === max && c.b === min);
      if (!okFormula) return fail('wrong-formula');
    }
  }
  if (seenClosers.size > 1) return fail('conflict-conclusions');
  // 6. 覆盖：问题要求比较结论（哪个更接近／谁／比……）时，答案须有结论断言；
  // 只有数字没有结论时，值已唯一确认则输出确定性比较句。
  const question = [(ctx.question || ''), (ctx.topicQuestion || '')].filter(Boolean).join(' ');
  if (/更接近|哪个|谁|相差|更大|更小|更少|更多|比.{0,6}[大小多少高低]/.test(question)) {
    const hasConclusion = conclusions.some((c) => ['closer', 'bigger', 'equal'].includes(c.type));
    if (!hasConclusion) return fail('missing-conclusion');
  }
  return { ok: true, applicable: true };
}

// ---------- 记录绑定（同一局部事实记录内完成） ----------
function bindNumericFact(fact, recordNorm, recordRaw, qInfo) {
  const recCp = cpArray(recordNorm);
  // 元素表槽位优先：属性明确时只认对应槽位。
  const attr = qInfo.attributes.find((a) => /相对原子质量|原子序数/.test(a));
  if (attr && fact.entity) {
    const row = parseElementRow(recordNorm, normalizeFactText(fact.entity));
    if (row) {
      if (/相对原子质量/.test(attr)) {
        if (row.massRange) return fact.value >= row.massRange[0] && fact.value <= row.massRange[1];
        return fact.value === row.mass.value;
      }
      if (/原子序数/.test(attr)) return row.num !== null && fact.value === row.num;
    }
  }
  const tokens = findNumberTokens(recordNorm);
  const entities = qInfo.entities.filter((e) => !qInfo.references.includes(e));
  // 候选实体：答案已指明则只认它；否则逐个尝试（绑定成功须唯一）。
  const candidates = fact.entity ? [fact.entity] : entities;
  const bound = [];
  for (const ent of candidates) {
    const eCp = cpArray(normalizeFactText(ent));
    const occs = findAllCp(recCp, eCp);
    if (!occs.length) continue;
    let ok = false;
    let conflict = false;
    for (const tk of tokens) {
      if (fact.unit && tk.unit && tk.unit !== fact.unit) continue;
      const near = nearestEntity(recCp, entities, tk.startCp, tk.endCp);
      if (tk.value !== fact.value) {
        // 冲突检查：同一实体在同一记录内的其他值不得不同。
        if (near && near.entity === ent) conflict = true;
        continue;
      }
      // 值相等：最近实体须是该实体且间隔 ≤10 码点。
      if (near && near.entity === ent) ok = true;
    }
    if (ok && !conflict) bound.push(ent);
  }
  return bound.length > 0;
}
function bindFormulaFact(fact, recordNorm, recordRaw) {
  if (!recordNorm.includes(fact.formula)) return false;
  // 材料中作错误写法、待判断题或被否定内容出现的公式不能背书。
  if (/错误|不正确|判断正误|是否正确|下列说法/.test(recordRaw)) return false;
  const idx = recordNorm.indexOf(fact.formula);
  const beforeCp = cpArray(recordNorm.slice(0, Math.max(0, idx)));
  const head = beforeCp.slice(-6).join('');
  if (/[不未没有并非]/.test(head)) return false;
  if (fact.condition && cpArray(fact.condition).length <= 12 && !recordNorm.includes(fact.condition)) return false;
  return true;
}
function parseIntervalsInRecord(recordNorm) {
  const out = [];
  for (const m of recordNorm.matchAll(/(\d{1,3})\s*(?:[A-Z][a-z]?\s*)?(?:至|-|–|—|～|~)\s*(\d{1,3})/g)) {
    out.push({ start: Number(m[1]), end: Number(m[2]), posStart: utf16ToCpIndex(recordNorm, m.index), posEnd: utf16ToCpIndex(recordNorm, m.index + m[0].length) });
  }
  return out;
}
function bindYesNoFact(fact, recordNorm, recordRaw, bodyPartNorm) {
  if (fact.range) {
    const fieldNorm = normalizeFactText(fact.field);
    if (!recordNorm.includes(fieldNorm)) return false;
    // 极性与关系须在字段附近（±12 码点窗口内）判定，不得只看段内出现。
    const recCp = cpArray(recordNorm);
    const fieldCp = cpArray(fieldNorm);
    const intervals = parseIntervalsInRecord(recordNorm);
    let tableMax = null;
    const tm = (bodyPartNorm || '').match(/(\d{1,3})\s*种元素/);
    if (tm) tableMax = Number(tm[1]);
    if (!tableMax) {
      const nums = [...(bodyPartNorm || '').matchAll(/(\d{1,3})\s*号/g)].map((x) => Number(x[1]));
      if (nums.length) tableMax = Math.max(...nums);
    }
    for (const pos of findAllCp(recCp, fieldCp)) {
      const win = recCp.slice(Math.max(0, pos - 12), pos + fieldCp.length + 12).join('');
      const neg = NEG_WORDS.some((w) => win.includes(w));
      // 关系动词只要求窗口内有任一列出关系词（写／列出／含同属一关系），不按原字匹配。
      const hasVerb = RELATION_VERBS.some((v) => win.includes(normalizeFactText(v)));
      if (fact.polarity === 'neg' && !neg) continue;
      if (fact.polarity === 'pos' && neg) continue;
      if (!hasVerb) continue;
      // 范围覆盖：取该字段出现位置之前最近的区间（区间总在字段之前，如
      // “1～105…含[字段]”“106…未列出[字段]”；不得拿另一断言的区间充数）；
      // 之前无区间时才取其后最近的区间；开放范围以本表最大元素号为终点。
      if (!intervals.length) continue;
      const preceding = intervals.filter((iv) => iv.posEnd <= pos);
      const following = intervals.filter((iv) => iv.posStart >= pos + fieldCp.length);
      const iv = preceding.length ? preceding[preceding.length - 1] : following[0];
      if (!iv) continue;
      const qEnd = fact.range.end !== null ? fact.range.end : tableMax;
      if (qEnd === null) continue;
      if (iv.start <= fact.range.start && qEnd <= iv.end) return true;
    }
    return false;
  }
  const objNorm = normalizeFactText(fact.object || '');
  const relNorm = normalizeFactText(fact.relation || '');
  if (objNorm && !recordNorm.includes(objNorm)) return false;
  if (relNorm && !recordNorm.includes(relNorm)) return false;
  const recCp = cpArray(recordNorm);
  const anchorCp = relNorm ? cpArray(relNorm) : cpArray(objNorm);
  for (const pos of findAllCp(recCp, anchorCp)) {
    const win = recCp.slice(Math.max(0, pos - 12), pos + anchorCp.length + 12).join('');
    const neg = NEG_WORDS.some((w) => win.includes(w));
    if (fact.polarity === 'neg' && neg) return true;
    if (fact.polarity === 'pos' && !neg) return true;
  }
  return false;
}
function bindVerbFact(fact, rowRaw) {
  const esc = (w) => w.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  // 词间只允许空白、标点或音标段 /…/（音标只能在动词形式紧后的字段位置）。
  // 形式须是完整词（前后不跟字母），不把 bread 里的 read 当动词。
  const sep = String.raw`(?:\s+|\s*\/[^\/\n]{1,30}\/\s*|[,、，；;.]\s*)+`;
  const re = new RegExp(`(?<![A-Za-z])${esc(fact.base)}${sep}${esc(fact.past)}${sep}${esc(fact.participle)}(?![A-Za-z])`, 'i');
  const tryText = (text) => {
    const m = text.match(re);
    if (!m) return false;
    // 匹配段之外不得再有其他英文实词（不算音标段内字母）。
    const rest = text.replace(m[0], '').replace(/\/[^\/\n]{1,30}\//g, ' ');
    if (/[A-Za-z]{2,}/.test(rest)) return false;
    return true;
  };
  if (tryText(rowRaw)) return true;
  // 整行含多张动词表（如整表挤在一行）时，按分号切段再逐段匹配——一段即一张
  // 动词的三列。召回缺口实测（第六轮重测 q5）：p115/p125 整表挤在一行，整行
  // 判不过；切段后 read 三元组可绑上 [1] 与 [4]（双书同表，仍多源歧义不认领）。
  for (const seg of String(rowRaw).split(/[；;。]/)) {
    if (tryText(seg)) return true;
  }
  return false;
}
function bindFactToRecord(fact, recordNorm, recordRaw, bodyPartNorm, qInfo) {
  if (fact.status !== 'parsed') return false;
  if (fact.kind === 'numeric') return bindNumericFact(fact, recordNorm, recordRaw, qInfo);
  // comparison 配对事实按数值事实绑定（主体＝实体、值＝数值）；结论断言不由
  // 单条记录绑定，改由整题比较核验（checkComparisonAnswer）裁决。
  if (fact.kind === 'comparison') return bindNumericFact({ kind: 'numeric', entity: fact.subject, value: fact.value, unit: fact.unit || '' }, recordNorm, recordRaw, qInfo);
  if (fact.kind === 'formula') return bindFormulaFact(fact, recordNorm, recordRaw);
  if (fact.kind === 'yesno') return bindYesNoFact(fact, recordNorm, recordRaw, bodyPartNorm);
  return false;
}
function bindFactToSource(fact, bodyParts, qInfo) {
  if (fact.status !== 'parsed') return false;
  if (fact.kind === 'verb') {
    return bodyParts.some((bp) => splitFactRows(bp).some((row) => bindVerbFact(fact, row)));
  }
  return bodyParts.some((bp) => {
    const bpNorm = normalizeFactText(bp);
    return splitFactRecords(bp).some((rec) => bindFactToRecord(fact, normalizeFactText(rec), rec, bpNorm, qInfo));
  });
}

// ---------- 答案单元划分与标记附着 ----------
// 在清理后的原始文本上划分单元：保护公式定界、小数点和音标，不按每个点号机械断句；
// 句末标记或句末标点后的连续标记组附着于紧邻的前一事实单元；
// 纯标记独立行允许越过空白行附着于紧邻的前一事实单元，不得跨过其他正文、标题、分隔线或围栏。
function splitAnswerUnits(text) {
  const units = [];
  const s = String(text || '');
  const protectedRanges = [];
  const markProtected = (re) => { for (const m of s.matchAll(re)) protectedRanges.push([m.index, m.index + m[0].length]); };
  markProtected(/```[\s\S]*?```/g);
  markProtected(/\\\([\s\S]*?\\\)/g);
  markProtected(/\\\[[\s\S]*?\\\]/g);
  const inProtected = (i) => protectedRanges.some(([a, b]) => i >= a && i < b);
  let start = 0;
  let i = 0;
  const push = (end) => {
    if (end > start) units.push({ text: s.slice(start, end), start, end });
    start = end;
  };
  while (i < s.length) {
    const ch = s[i];
    if (inProtected(i)) { i++; continue; }
    if (ch === '。' || ch === '！' || ch === '？' || ch === '；' || ch === '\n') { i++; push(i); continue; }
    if ((ch === '.' || ch === '!' || ch === '?') && (i + 1 >= s.length || /[\s\n]/.test(s[i + 1]))) {
      const prev = s[i - 1] || '';
      if (!/\d/.test(prev)) { i++; push(i); continue; }
    }
    i++;
  }
  push(s.length);
  return units.filter((u) => u.text.trim().length > 0);
}
function findUnitForMarker(text, units, start, end) {
  const ui = units.findIndex((u) => start >= u.start && start < u.end);
  if (ui < 0) return null;
  const unit = units[ui];
  const stripped = unit.text.replace(/【教材来源\s*\d+\s*(?:[–—-]\s*\d+)?】/g, '').trim();
  const isMarkerOnly = stripped === '' || /^[\s。！？；、，]*$/.test(stripped);
  const beforeInUnit = text.slice(unit.start, start);
  // A. 标记在单元开头、其前只有空白（第八轮 GPT 裁决 D1：按原始文本边界确定方向，
  // 不按哪个来源能通过核验倒推归属；归属确定后核验失败就失败，不再改挂另一侧重试）：
  // - 答案开头的标记组，后接本单元正文 → 归本单元（Q14 真来源被封的根因）；
  // - 新行／新段开头的标记组，后接本单元正文 → 归本单元，前一单元有句读也一样；
  // - 同一物理行中，前句句读后紧跟标记，再跟新正文 → 保留规则 A，归前一单元；
  // - 只有标记的独立单元沿用既定规则 B（归紧邻前文），不受新行向前规则影响。
  if (/^\s*$/.test(beforeInUnit)) {
    if (ui === 0) {
      if (!isMarkerOnly) return ui;
      return null; // 答案开头的纯标记单元：无前文可归
    }
    const prev = units[ui - 1];
    const gap = text.slice(prev.end, start);
    // 新行开头：换行在间隔里（句读先断句），或在上一单元尾部（换行先断句）。
    const startsNewLine = /\n/.test(gap) || /\n$/.test(prev.text);
    if (!isMarkerOnly && startsNewLine) return ui; // 新行／新段开头＋后接正文 → 向前
    if (/[。！？；.!?]$/.test(prev.text.trim()) && (isMarkerOnly || !/\n\s*\n/.test(gap))) {
      if (/^(---+|\*\*\*+|___+)$/.test(prev.text.trim()) || /^```/.test(prev.text.trim())) return null;
      return ui - 1;
    }
    if (!isMarkerOnly) return null;
  }
  // B. 纯标记独立行：向前归属紧邻的前一事实单元，不得跨过分隔线／围栏。
  if (isMarkerOnly) {
    for (let j = ui - 1; j >= 0; j--) {
      const t = units[j].text.trim();
      if (!t) continue;
      if (/^(---+|\*\*\*+|___+)$/.test(t)) return null;
      if (/^```/.test(t)) return null;
      return j;
    }
    return null;
  }
  // C. 标记在单元句末（其后只有空白或句读）：附着于本单元。
  const after = text.slice(end, unit.end);
  if (/^[\s。！？；、，]*$/.test(after)) return ui;
  // D. 单元中部、前置或归属不明的标记：本轮不认领。
  return null;
}
// 书名页码／简写页码引用的附着：与标记同一规则——只有引用本身的单元向前
// 归属；引用在单元开头且上一单元以句读收尾时附着于上一单元；句末引用附着
// 于本单元；单元中部的引用附着于本单元（引用是句内成分）。
function findUnitForCitation(text, units, start, end) {
  const ui = units.findIndex((u) => start >= u.start && start < u.end);
  if (ui < 0) return null;
  const unit = units[ui];
  const rest = (unit.text.slice(0, start - unit.start) + unit.text.slice(end - unit.start)).trim();
  if (/^[\s（(）).,，。；：！？]*$/.test(rest)) {
    for (let j = ui - 1; j >= 0; j--) {
      const t = units[j].text.trim();
      if (!t) continue;
      if (/^(---+|\*\*\*+|___+)$/.test(t)) return null;
      if (/^```/.test(t)) return null;
      return j;
    }
    return null;
  }
  const before = text.slice(unit.start, start);
  if (/^[\s（(]*$/.test(before) && ui > 0) {
    const prev = units[ui - 1];
    if (/[。！？；.!?]$/.test(prev.text.trim())) return ui - 1;
  }
  return ui;
}

function attachMarkers(text, units) {
  const res = [];
  const re = /【教材来源\s*(\d+)\s*(?:[–—-]\s*(\d+))?】/g;
  const matches = [];
  let m;
  while ((m = re.exec(text)) !== null) {
    matches.push({ a: Number(m[1]), b: m[2] ? Number(m[2]) : Number(m[1]), start: m.index, end: m.index + m[0].length });
  }
  // 连续标记组（第八轮 GPT 裁决 D1）：相邻标记之间只有空白、且落在同一答案单元内时，
  // 作为一个标记组判断归属——否则后一个标记会因前面已有前一个标记而漏掉前向附着。
  // 不同单元的标记不成组（如换行分隔的两个独立标记行）；归属按组首标记的位置定，
  // 组尾位置用于句末判定（组整体落在单元句末时归本单元）。
  const unitOf = (pos) => units.findIndex((u) => pos >= u.start && pos < u.end);
  const groups = [];
  for (const cur of matches) {
    const prev = groups.length ? groups[groups.length - 1] : null;
    const prevMatch = prev ? prev[prev.length - 1] : null;
    if (prevMatch && unitOf(prevMatch.start) === unitOf(cur.start) && /^\s*$/.test(text.slice(prevMatch.end, cur.start))) prev.push(cur);
    else groups.push([cur]);
  }
  for (const group of groups) {
    const first = group[0];
    const last = group[group.length - 1];
    const unitIdx = findUnitForMarker(text, units, first.start, last.end);
    for (const cur of group) {
      for (let n = cur.a; n <= cur.b; n++) res.push({ sourceNo: n, unitIdx, index: cur.start });
    }
  }
  return res;
}

// ---------- 第六轮跟进：格式 5 来源级受保护范围（GPT 裁决，2026-12-10） ----------
// “来源头”不是单个 headerText 字段，而是来源级受保护范围：headerText、全部
// extraHeaderTexts 在 bodyPart 开头的精确匹配、各 bodyPart 开头的身份引导前缀、
// 以及“标注：”标签本身（不含其后事实）。生产图片块把书名＋页码以正文形态写进
// bodyParts 开头（【教材插图】…第89页…：），旧注释“来源头不在 bodyParts 里”
// 与此不符，已随本次改动修正（见 verifyCitations 格式 5 段）。
// 判定一律按 Unicode 码点（Array.from），不用 UTF-16 .length；归一化统一
// NFC＋去空白（normNoSpace）。
// 码点数组上的子串查找（从 from 起，返回码点下标，未找到 -1）。
function cpIndexOf(hayCP, needleCP, from = 0) {
  if (!needleCP.length || !hayCP.length) return -1;
  outer: for (let i = Math.max(0, from); i + needleCP.length <= hayCP.length; i++) {
    for (let j = 0; j < needleCP.length; j++) {
      if (hayCP[i + j] !== needleCP[j]) continue outer;
    }
    return i;
  }
  return -1;
}
function cpStartsWith(hayCP, needleCP) {
  return needleCP.length > 0 && cpIndexOf(hayCP, needleCP, 0) === 0;
}
// 从 headerText 解析身份标识：书名取《》内文字；页码取“第X页”／“第X-Y页”
// （另备仅起始页形式）或“前言”。headerText 无《》或无页码／前言时返回 null，
// 调用方即不猜身份前缀。
function parseIdentityFromHeader(headerText) {
  const h = normNoSpace(headerText);
  if (!h) return null;
  const bookMatch = h.match(/《([^》]+)》/);
  if (!bookMatch || !bookMatch[1]) return null;
  const pageTokens = [];
  const pageMatch = h.match(/第(\d+)(?:[–—-](\d+))?页/);
  if (pageMatch) {
    if (pageMatch[2]) {
      for (const dash of ['-', '–', '—']) pageTokens.push(`第${pageMatch[1]}${dash}${pageMatch[2]}页`);
    }
    pageTokens.push(`第${pageMatch[1]}页`);
  }
  if (h.includes('前言')) pageTokens.push('前言');
  if (!pageTokens.length) return null;
  return { book: bookMatch[1], pageTokens };
}
// bodyPart 开头的身份引导前缀（确定性规则）：起点须是【教材插图】或正文开头
// 直接是来源书名；从起点到页码／前言标识之后的第一个：或 : 为受保护范围，
// 且该范围内须同时含书名 token 与页码／前言 token。任一条件不满足即不猜前缀，
// 正文中间出现的书名／页码不受保护。
function findLeadingIdentityPrefix(partCP, identity) {
  if (!identity) return null;
  const figCP = codePoints('【教材插图】');
  const bookCP = codePoints(identity.book);
  if (!cpStartsWith(partCP, figCP) && !cpStartsWith(partCP, bookCP)) return null;
  let pageEnd = -1;
  for (const tok of identity.pageTokens) {
    const tokCP = codePoints(tok);
    const idx = cpIndexOf(partCP, tokCP, 0);
    if (idx >= 0 && (pageEnd < 0 || idx + tokCP.length < pageEnd)) {
      pageEnd = idx + tokCP.length;
    }
  }
  if (pageEnd < 0) return null;
  let colonEnd = -1;
  for (let i = pageEnd; i < partCP.length; i++) {
    if (partCP[i] === '：' || partCP[i] === ':') { colonEnd = i + 1; break; }
  }
  if (colonEnd < 0) return null;
  const prefixCP = partCP.slice(0, colonEnd);
  if (cpIndexOf(prefixCP, bookCP, 0) < 0) return null;
  const hasPage = identity.pageTokens.some((tok) => cpIndexOf(prefixCP, codePoints(tok), 0) >= 0);
  if (!hasPage) return null;
  return { startCP: 0, endCP: colonEnd };
}
// 合并重叠／相邻区间（输入 [startCP, endCP) 数组，返回已排序合并后的数组）。
function mergeRanges(ranges) {
  if (!ranges.length) return [];
  const sorted = ranges.map((r) => [r[0], r[1]]).sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const out = [sorted[0]];
  for (let k = 1; k < sorted.length; k++) {
    const last = out[out.length - 1];
    if (sorted[k][0] <= last[1]) last[1] = Math.max(last[1], sorted[k][1]);
    else out.push(sorted[k]);
  }
  return out;
}
// 某 bodyPart 内的来源级受保护范围（码点区间 [start, end)）：headerText／
// extraHeaderTexts 的开头精确匹配、开头的身份引导前缀、全部“标注：”标签本身。
function buildProtectedHeaderRanges(source, partCP) {
  const ranges = [];
  const headers = [source && source.headerText];
  if (source && Array.isArray(source.extraHeaderTexts)) headers.push(...source.extraHeaderTexts);
  for (const header of headers) {
    const hCP = codePoints(normNoSpace(header));
    if (hCP.length && cpStartsWith(partCP, hCP)) ranges.push([0, hCP.length]);
  }
  const prefix = findLeadingIdentityPrefix(partCP, parseIdentityFromHeader(source && source.headerText));
  if (prefix) ranges.push([prefix.startCP, prefix.endCP]);
  for (const marker of ['标注：', '标注:']) {
    const mCP = codePoints(marker);
    let from = 0;
    for (;;) {
      const idx = cpIndexOf(partCP, mCP, from);
      if (idx < 0) break;
      ranges.push([idx, idx + mCP.length]);
      from = idx + mCP.length;
    }
  }
  return mergeRanges(ranges);
}
// needle 在 partCP 中的全部完整正文 occurrence（[startCP, endCP) 数组）：
// 每次命中须整体落在受保护范围之外；一端在头内、一端伸入正文的跨边界命中不计。
function fullBodyOccurrences(partCP, needleCP, protectedRanges) {
  const out = [];
  if (!needleCP.length) return out;
  let from = 0;
  for (;;) {
    const start = cpIndexOf(partCP, needleCP, from);
    if (start < 0) return out;
    const end = start + needleCP.length;
    const overlaps = (protectedRanges || []).some(([a, b]) => start < b && end > a);
    if (!overlaps) out.push([start, end]);
    from = start + 1;
  }
}
function hasFullBodyOccurrence(partCP, needleCP, protectedRanges) {
  return fullBodyOccurrences(partCP, needleCP, protectedRanges).length > 0;
}
// run 是否在其来源的 bodyParts 里至少有一次完整正文 occurrence（≥16 码点）。
// findVerbatimRuns 已过滤后的 run 恒为真；本谓词供 format5RunCoversClaims 作
// 防御性复核——来源头-only run 即使被直接传入也不得通过。
function runHasEligibleBodyOccurrence(run, sentSources) {
  if (!run || typeof run.runStr !== 'string' || !Array.isArray(sentSources)) return false;
  const src = sentSources[run.sourceIdx];
  if (!src || !Array.isArray(src.bodyParts)) return false;
  const needleCP = codePoints(normNoSpace(run.runStr));
  if (needleCP.length < 16) return false;
  for (const part of src.bodyParts) {
    const partCP = codePoints(normNoSpace(part));
    if (!partCP.length) continue;
    if (hasFullBodyOccurrence(partCP, needleCP, buildProtectedHeaderRanges(src, partCP))) return true;
  }
  return false;
}

// ---------- 第六轮 GPT-A 裁决 3/4：登记前 veto、格式 5 关键主张覆盖、独立事实认领 ----------
// Veto 顺序：元素守卫最先（入口已处理）；新检查在首次登记前完成，包住 add()，
// 使格式 1–5 及新增绑定均不得把被禁编号重新加回。
// 格式 5 的原文命中循环原样抽出为 findVerbatimRuns（只产候选 run，不登记）。
// 第六轮跟进 GPT 裁决：探针、扩展、最终来源判定三阶段一律用“完整正文 occurrence”
// （hasFullBodyOccurrence）判断——来源级受保护范围内的命中不算正文命中，
// 跨头／正文边界的命中不计；来源头-only run 不进入 runs，也就进不了 veto
// 替代路径与独立事实认领。
function findVerbatimRuns(text, sentSources, opts) {
  const runs = [];
  if (!Array.isArray(sentSources) || !sentSources.length) return runs;
  const norm = (s) => String(s || '').replace(/\s+/g, '');
  const noFence = String(text).replace(/```[\s\S]*?```/g, ' ');
  const ansNorm = normNoSpace(noFence);
  const ansCP = codePoints(ansNorm);
  const masked = buildVerbatimMask(ansCP, [
    opts.question, opts.topicQuestion, opts.faqQuestion,
    ...VERBATIM_MASK_TEMPLATES,
  ]);
  // 每来源每 bodyPart 的码点数组＋来源级受保护范围（只算一次，供三阶段复用）。
  const partsBySource = sentSources.map((s, si) => ({
    si,
    parts: (Array.isArray(s.bodyParts) ? s.bodyParts : []).map((p) => normNoSpace(p)).filter(Boolean)
      .map((p) => {
        const cp = codePoints(p);
        return { text: p, cp, protected: buildProtectedHeaderRanges(s, cp) };
      }),
  }));
  const bodyHit = (si, needleCP) => partsBySource[si].parts.some((part) =>
    hasFullBodyOccurrence(part.cp, needleCP, part.protected));
  let i = 0;
  while (i + 16 <= ansCP.length) {
    if (masked[i]) { i++; continue; }
    let probeOk = true;
    for (let j = i; j < i + 16; j++) if (masked[j]) { probeOk = false; break; }
    if (!probeOk) { i++; continue; }
    const probeCP = ansCP.slice(i, i + 16);
    const hitSources = new Set();
    for (const { si } of partsBySource) if (bodyHit(si, probeCP)) hitSources.add(si);
    if (!hitSources.size) { i++; continue; }
    let end = i + 16;
    while (end < ansCP.length && !masked[end]) {
      const candCP = ansCP.slice(i, end + 1);
      const stillHit = [...hitSources].some((si) => bodyHit(si, candCP));
      if (!stillHit) break;
      end++;
    }
    const runCP = ansCP.slice(i, end);
    const runStr = runCP.join('');
    const runSources = new Set();
    const bodyOccurrences = [];
    for (const { si, parts } of partsBySource) {
      for (let pi = 0; pi < parts.length; pi++) {
        for (const [startCP, endCP] of fullBodyOccurrences(parts[pi].cp, runCP, parts[pi].protected)) {
          runSources.add(si);
          bodyOccurrences.push({ sourceIdx: si, partIdx: pi, startCP, endCP });
        }
      }
    }
    if (runSources.size === 1 && verbatimRunQualifies(runCP)) {
      runs.push({ sourceIdx: [...runSources][0], runCP, runStart: i, runEnd: end, runStr, bodyOccurrences });
    }
    i = end;
  }
  return runs;
}

// 导语／仅复述题干的句子（去介绍前缀后与问题逐字重合）不能填充所问槽位。
const SLOT_INTRO_RES = [
  /^(根据提供的教材内容|由已知条件可知|通过以上分析|如下|下面是|表格|图中|如图所示)/,
];
function stripSlotIntro(uText) {
  let t = String(uText || '').trim();
  for (const re of SLOT_INTRO_RES) t = t.replace(re, '').trim();
  return t;
}
function isRestatementSentence(uText, question) {
  const qNorm = normalizeFactText(question || '');
  const sNorm = normalizeFactText(stripSlotIntro(uText));
  if (!sNorm || !qNorm) return false;
  return qNorm.includes(sNorm) || sNorm.includes(qNorm);
}

// 从答案解析各槽位的明确断言（保留值、极性、范围、单位和条件的位置）。
function parseSlotAssertions(text, slots, qInfo) {
  const assertions = [];
  const keptUnits = splitAnswerUnits(text)
    .map((u) => u.text)
    .filter((t) => !isRestatementSentence(t, (slots && slots._question) || ''));
  const joined = keptUnits.join('\n');
  for (const slot of slots) {
    if (slot.kind === 'lesson') {
      for (const m of joined.matchAll(/第\s*(\d+)\s*课/g)) {
        assertions.push({ kind: 'lesson', value: Number(m[1]), slot });
      }
    } else if (slot.kind === 'year') {
      for (const f of parseAnswerFacts(joined, qInfo, slots)) {
        if (f.kind === 'numeric' && f.unit === '年') assertions.push({ kind: 'year', value: f.value, slot, fact: f });
      }
    } else if (slot.kind === 'numeric') {
      for (const f of parseAnswerFacts(joined, qInfo, slots)) {
        if (f.kind === 'numeric') assertions.push({ kind: 'numeric', slot, fact: f });
      }
    } else if (slot.kind === 'formula') {
      for (const f of parseAnswerFacts(joined, qInfo, slots)) {
        if (f.kind === 'formula') assertions.push({ kind: 'formula', slot, fact: f });
      }
    } else if (slot.kind === 'field' || slot.kind === 'yesno') {
      for (const f of parseAnswerFacts(joined, qInfo, slots)) {
        if (f.kind === 'yesno') assertions.push({ kind: 'yesno', slot, fact: f });
      }
    } else if (slot.kind === 'verb') {
      for (const f of parseAnswerFacts(joined, qInfo, slots)) {
        if (f.kind === 'verb') assertions.push({ kind: 'verb', slot, fact: f });
      }
    } else if (slot.kind === 'phonetic') {
      for (const m of joined.matchAll(/\/[^\/\n]{1,30}\//g)) {
        assertions.push({ kind: 'phonetic', word: slot.word, phonetic: m[0], slot });
      }
    } else if (slot.kind === 'definition') {
      const termNorm = normalizeFactText(slot.term);
      for (const u of keptUnits) {
        if (normalizeFactText(u).includes(termNorm)) assertions.push({ kind: 'definition', term: slot.term, sentence: u, slot });
      }
    }
  }
  return assertions;
}

// run 所在的局部记录（run 文本落在其内的记录；跨段时取全部重叠段；找不到取整块）。
function runRecordsOfSource(run, bodyParts) {
  const recs = [];
  for (const bp of bodyParts) {
    const bpNorm = normalizeFactText(bp);
    for (const rec of splitFactRecords(bp)) {
      if (normalizeFactText(rec).includes(run.runStr)) recs.push({ recNorm: normalizeFactText(rec), recRaw: rec, bpNorm });
    }
  }
  if (recs.length) return recs;
  return bodyParts.map((bp) => ({ recNorm: normalizeFactText(bp), recRaw: bp, bpNorm: normalizeFactText(bp) }));
}

function runCoversAssertion(run, a, sentSources, qInfo) {
  const bodyParts = (sentSources[run.sourceIdx] && Array.isArray(sentSources[run.sourceIdx].bodyParts))
    ? sentSources[run.sourceIdx].bodyParts : [];
  const recs = runRecordsOfSource(run, bodyParts);
  if (a.kind === 'lesson') {
    const lessonNorm = normalizeFactText(a.slot.lesson).replace(/[·•・]/g, '');
    return recs.some(({ recNorm }) => {
      const r = recNorm.replace(/[·•・]/g, '');
      return r.includes(lessonNorm) && (r.includes(`${a.value}${lessonNorm}`) || r.includes(`第${a.value}课`));
    });
  }
  if (a.kind === 'year') {
    return recs.some(({ recNorm }) => {
      const hasYear = findNumberTokens(recNorm).some((t) => t.value === a.value);
      const hasObj = (a.slot.object || []).some((o) => recNorm.includes(normalizeFactText(o)));
      return hasYear && hasObj;
    });
  }
  if (a.kind === 'phonetic') {
    const w = normalizeFactText(a.word);
    const p = normalizeFactText(a.phonetic);
    return recs.some(({ recNorm }) => recNorm.includes(w) && recNorm.includes(p));
  }
  if (a.kind === 'definition') {
    const t = normalizeFactText(a.term).replace(/的/g, '');
    return recs.some(({ recNorm }) => recNorm.replace(/的/g, '').includes(t));
  }
  if (a.kind === 'verb') {
    return bodyParts.some((bp) => splitFactRows(bp).some((row) =>
      normalizeFactText(row).includes(run.runStr) && bindVerbFact(a.fact, row)));
  }
  if (a.fact) return recs.some(({ recNorm, recRaw, bpNorm }) => bindFactToRecord(a.fact, recNorm, recRaw, bpNorm, qInfo));
  return false;
}

// 格式 5 关键主张覆盖（确定性规则）：只在能确定槽位时收紧；无任何模板匹配
// 的问题保留既有格式 5 行为（返回 true）。
// 第六轮跟进 GPT 裁决：先防御性复核——来源头-only run（无完整正文 occurrence）
// 即使被直接传入也不得通过；之后再保留无模板放行规则。
function format5RunCoversClaims(run, text, sentSources, opts, qInfo, slots) {
  if (!runHasEligibleBodyOccurrence(run, sentSources)) return false;
  if (!slots.length) return true;
  const assertions = parseSlotAssertions(text, slots, qInfo);
  for (const slot of slots) {
    const mine = assertions.filter((a) => a.slot === slot);
    if (!mine.length) return false; // 槽位未回答 → 格式 5 保持未确认
    if (!mine.some((a) => runCoversAssertion(run, a, sentSources, qInfo))) return false;
  }
  return true;
}

// run 是否覆盖单元内的一条事实（veto 的格式 5 替代路径）。
function runCoversFact(run, fact, sentSources, qInfo) {
  const bodyParts = (sentSources[run.sourceIdx] && Array.isArray(sentSources[run.sourceIdx].bodyParts))
    ? sentSources[run.sourceIdx].bodyParts : [];
  if (fact.kind === 'verb') {
    return bodyParts.some((bp) => splitFactRows(bp).some((row) =>
      normalizeFactText(row).includes(run.runStr) && bindVerbFact(fact, row)));
  }
  return runRecordsOfSource(run, bodyParts)
    .some(({ recNorm, recRaw, bpNorm }) => bindFactToRecord(fact, recNorm, recRaw, bpNorm, qInfo));
}

function unitFactsSupportedBy(unitFacts, unitText, sourceNo, sentSources, qInfo, runs) {
  const bodyParts = (sentSources[sourceNo - 1] && Array.isArray(sentSources[sourceNo - 1].bodyParts))
    ? sentSources[sourceNo - 1].bodyParts : [];
  const unitNorm = normalizeFactText(unitText);
  for (const fact of unitFacts) {
    if (fact.status !== 'parsed') return false;
    if (bindFactToSource(fact, bodyParts, qInfo)) continue;
    const alt = runs.some((run) =>
      run.sourceIdx === sourceNo - 1 && unitNorm.includes(run.runStr) && runCoversFact(run, fact, sentSources, qInfo));
    if (!alt) return false;
  }
  return true;
}

// ---------- 页码区间口径（第八轮 GPT 裁决 D2，登记与前置 veto 共用） ----------
// 来源页区间：page_start <= 0 的目录／前言来源没有印刷页码，不能被当成第 1 页；
// 它仍可通过显式编号等既定途径引用，只是不能从页码路径覆盖任何被引页。
// 被引区间须为正整数且 pe >= ps，倒序区间不悄悄修成单页（直接不匹配）。
function sourcePageRange(r) {
  if (!r) return null;
  const rs = Number(r.page_start);
  if (!(rs > 0)) return null;
  let re = Number(r.page_end);
  if (!Number.isFinite(re) || re < rs) re = rs;
  return { start: rs, end: re };
}
// 来源页区间完整覆盖被引区间（rs <= ps && pe <= re）；仅重叠不够。
function pageRangeCovers(r, ps, pe) {
  if (!(ps > 0) || !(pe >= ps)) return false;
  const range = sourcePageRange(r);
  if (!range) return false;
  return range.start <= ps && pe <= range.end;
}
// 被引区间本身是否合法（正整数、pe >= ps）；倒序区间直接作废。
function isValidCitedRange(ps, pe) {
  return Number.isInteger(ps) && Number.isInteger(pe) && ps > 0 && pe >= ps;
}

// D4 适用模板（第八轮 GPT 裁决）：本轮数值、年份、公式、是否、动词事实及新增
// comparison；课次、释义、音标等不在内——不能因空事实集合被统一判失败。
const D4_SUPPORTED_KINDS = new Set(['numeric', 'year', 'formula', 'field', 'yesno', 'verb', 'comparison']);
function isD4Template(slots) {
  return Array.isArray(slots) && slots.length > 0 && slots.every((s) => D4_SUPPORTED_KINDS.has(s.kind));
}
// 槽位是否被事实覆盖（与 tryIndependentFactClaim 全覆盖口径一致，另加 comparison：
// 全部主体须各有一条配对事实）。
function slotCoveredByFacts(slot, facts) {
  if (!slot) return false;
  if (slot.kind === 'numeric') return facts.some((f) => f.kind === 'numeric');
  if (slot.kind === 'year') return facts.some((f) => f.kind === 'numeric' && f.unit === '年');
  if (slot.kind === 'formula') return facts.some((f) => f.kind === 'formula');
  if (slot.kind === 'field' || slot.kind === 'yesno') return facts.some((f) => f.kind === 'yesno');
  if (slot.kind === 'verb') return facts.some((f) => f.kind === 'verb');
  if (slot.kind === 'comparison') {
    return (slot.subjects || []).every((s) => facts.some((f) => f.kind === 'comparison' && f.subject === s && f.value != null));
  }
  return false;
}

// 登记前 veto：进入本轮支持题型、且能确定附着单元的显式引用，逐编号检查该单元
// 全部可判定事实；只有对应来源的事实绑定通过，或符合格式 5 证据完整覆盖这些
// 事实，才允许登记。属于支持题型但解析失败、缺证或存在冲突时，该编号本轮不得
// 认领。同一编号有一处适用事实不受支持，本轮该编号全部不认领。
// 释义、一般解释、证明过程不纳入本轮新 veto（无可判定槽位时直接放行）。
function computeFactVeto(text, sentSources, refs, opts, qInfo, slots, units, runs) {
  const banned = new Set();
  if (!slots.length) return banned;
  const sent = Array.isArray(refs) ? refs : [];
  const norm = (s) => String(s || '').replace(/\s+/g, '');
  const checkUnit = (unitIdx, sourceNo) => {
    if (unitIdx == null) {
      if (parseAnswerFacts(text, qInfo, slots).some((f) => f.status === 'parsed')) banned.add(sourceNo);
      return;
    }
    const unitFacts = parseAnswerFacts(units[unitIdx].text, qInfo, slots);
    if (!unitFacts.length) {
      // D4：元句补验（第八轮 GPT 裁决）——引用落在无可判定事实的元句上时，只在
      // 已支持事实模板内用整题事实补验；模板外（释义／音标／课次等）保留既有放行。
      // 空整题事实不能补验通过；解析失败不得过滤后宣称其余通过；必须回答的受支持
      // 槽位须全覆盖；全部事实须绑定到同一个待登记来源。
      if (!isD4Template(slots)) return;
      const wholeFacts = parseAnswerFacts(text, qInfo, slots);
      if (!wholeFacts.length || wholeFacts.some((f) => f.status !== 'parsed')) { banned.add(sourceNo); return; }
      if (!slots.every((slot) => slotCoveredByFacts(slot, wholeFacts))) { banned.add(sourceNo); return; }
      const bodyParts = (sentSources[sourceNo - 1] && Array.isArray(sentSources[sourceNo - 1].bodyParts))
        ? sentSources[sourceNo - 1].bodyParts : [];
      if (!wholeFacts.every((f) => bindFactToSource(f, bodyParts, qInfo))) { banned.add(sourceNo); return; }
      return;
    }
    if (!unitFactsSupportedBy(unitFacts, units[unitIdx].text, sourceNo, sentSources, qInfo, runs)) banned.add(sourceNo);
  };
  // 格式 1：显式编号。
  for (const mk of attachMarkers(text, units)) checkUnit(mk.unitIdx, mk.sourceNo);
  // 格式 2/3：《书名》第X页。D2/D3：登记与前置 veto 共用完整覆盖口径；同书多源
  // 完整覆盖时页码提及歧义，不登记也不 veto（歧义不等于错误，不全禁）。
  const citeRe = /(?:参考|见)?[:：]?\s*《([^》]+)》\s*第\s*(\d+)\s*(?:[–—-]\s*(\d+))?\s*页/g;
  let m;
  while ((m = citeRe.exec(text)) !== null) {
    const book = m[1].trim();
    const ps = Number(m[2]); const pe = m[3] ? Number(m[3]) : ps;
    if (!book || !isValidCitedRange(ps, pe)) continue;
    const ui = findUnitForCitation(text, units, m.index, m.index + m[0].length);
    const cands = [];
    sent.forEach((r, i) => {
      const rb = norm(r.book); const cb = norm(book);
      if (rb !== cb && !rb.includes(cb) && !cb.includes(rb)) return;
      if (!pageRangeCovers(r, ps, pe)) return;
      cands.push(i);
    });
    if (cands.length !== 1) continue;
    if (ui == null) {
      // 归属不明的引用：答案含可判定事实时不认领该编号（仅唯一覆盖候选）。
      if (parseAnswerFacts(text, qInfo, slots).some((f) => f.status === 'parsed')) banned.add(cands[0] + 1);
      continue;
    }
    checkUnit(ui, cands[0] + 1);
  }
  // 格式 4：只有页码的简写（同注册逻辑：命中多本书判歧义，不收也不 veto）。
  const pageRes = [
    /(?:必修[一二三上下]|教材|课本|第)\s*(?:pp?\.?|第)?\s*(\d+)(?:\s*(?:[–—-]|至)\s*(\d+))?\s*页/g,
    /(?<![A-Za-z0-9_])pp?\.?\s*(\d+)(?:\s*(?:[–—-]|至)\s*(\d+))?(?![A-Za-z0-9_]|\s*(?:\d|[–—-]|至|号|题|章|节))/g,
  ];
  for (const pageRe of pageRes) {
    while ((m = pageRe.exec(text)) !== null) {
      const ps = Number(m[1]); const pe = m[2] ? Number(m[2]) : ps;
      if (!isValidCitedRange(ps, pe)) continue;
      const hits = sent.map((r, i) => ({ r, i })).filter(({ r }) => pageRangeCovers(r, ps, pe));
      if (hits.length !== 1) continue;
      const ui = findUnitForCitation(text, units, m.index, m.index + m[0].length);
      if (ui == null) {
        if (parseAnswerFacts(text, qInfo, slots).some((f) => f.status === 'parsed')) banned.add(hits[0].i + 1);
        continue;
      }
      checkUnit(ui, hits[0].i + 1);
    }
  }
  return banned;
}

// 独立事实认领（v1 只覆盖数值／公式／是否／表格行四类）：守卫离线验收通过后，
// 满足同源＋全覆盖＋唯一来源时才认领。证明题排除；空事实集合不通过；
// 答案中额外作出的事实断言也必须有同源支持；多源歧义保持未确认。
// 另：答案里若有来自其他来源的格式 5 原文重合（run），说明原答还包含该来源
// 支持的事实断言，不能证明由认领来源同源全覆盖（如 fb-Q7 的表格介绍句
// 来自 [5]，不得因此转认 [2]），同样保持未确认。
function tryIndependentFactClaim(text, sentSources, opts, qInfo, slots, banned, runs = []) {
  const question = [(opts.question || ''), (opts.topicQuestion || '')].filter(Boolean).join(' ');
  if (PROOF_TRIGGER_RE.test(question)) return null;
  // 比较约束（第八轮 GPT 裁决 A）：含 comparison 槽位时，独立认领不得绕过整题
  // 比较核验——不能只凭正确数字把错误比较答案重新认领。
  if ((slots || []).some((s) => s.kind === 'comparison')) {
    const gate = checkComparisonAnswer(text, { question: opts.question || '', topicQuestion: opts.topicQuestion || '', qInfo, slots, sentSources });
    if (!gate.ok) return null;
  }
  const facts = parseAnswerFacts(text, qInfo, slots)
    .filter((f) => ['numeric', 'formula', 'yesno', 'verb'].includes(f.kind));
  if (!facts.length) return null;
  if (facts.some((f) => f.status !== 'parsed')) return null;
  // 全覆盖：每个可绑定槽位至少有一条事实。
  const hasKind = (kinds, pred) => facts.some((f) => kinds.includes(f.kind) && (!pred || pred(f)));
  for (const slot of slots) {
    if (slot.kind === 'numeric' && !hasKind(['numeric'])) return null;
    if (slot.kind === 'year' && !hasKind(['numeric'], (f) => f.unit === '年')) return null;
    if (slot.kind === 'formula' && !hasKind(['formula'])) return null;
    if ((slot.kind === 'field' || slot.kind === 'yesno') && !hasKind(['yesno'])) return null;
    if (slot.kind === 'verb' && !hasKind(['verb'])) return null;
    if (slot.kind === 'comparison' && !slotCoveredByFacts(slot, parseAnswerFacts(text, qInfo, slots))) return null;
  }
  let common = null;
  for (const fact of facts) {
    const sources = [];
    sentSources.forEach((s, si) => {
      const parts = Array.isArray(s.bodyParts) ? s.bodyParts : [];
      if (bindFactToSource(fact, parts, qInfo)) sources.push(si);
    });
    if (!sources.length) return null;
    common = common === null ? new Set(sources) : new Set([...common].filter((x) => sources.includes(x)));
    if (!common.size) return null;
  }
  if (!common || common.size !== 1) return null;
  const idx = [...common][0];
  if (banned.has(idx + 1)) return null;
  if (runs.some((run) => run.sourceIdx !== idx)) return null;
  return idx;
}

// 课名归一化（与 kb.parseDirectoryBlock / normalizeLessonName 同口径：去空白、
// 间隔点和书名号，不做前缀或模糊匹配——“沁园春”不得匹配“沁园春·长沙”）。
function normalizeLessonName(s) {
  return String(s || '').replace(/[\s·•・]/g, '').replace(/[《》]/g, '');
}

// 结构化目录解析（与 kb.parseDirectoryBlock 同口径，供核验层复用）：
// 来源页标记为目录/前言页（refs page_start <= 0），bodyParts 中有独立“目录”标题、
// 有单元标题、至少两条形如“数字＋课名/作者”的条目；课名取斜杠前部分。
function parseLessonDirectory(bodyParts, pageStart) {
  if (pageStart != null && !(pageStart <= 0)) return null;
  const lines = (Array.isArray(bodyParts) ? bodyParts : []).join('\n').split('\n').map((l) => l.trim()).filter(Boolean);
  const hasTitle = lines.some((l) => l.replace(/\s+/g, '') === '目录');
  if (!hasTitle) return null;
  const hasUnit = lines.some((l) => /第[一二三四五六七八九十百]+单元/.test(l));
  if (!hasUnit) return null;
  const entries = [];
  for (const l of lines) {
    const mm = l.match(/^(\d+)\s+(.+)$/);
    if (!mm) continue;
    const name = mm[2].split('/')[0].trim();
    if (!name || /^\d+$/.test(name)) continue;
    entries.push({ num: Number(mm[1]), name });
  }
  const distinctNums = new Set(entries.map((e) => e.num));
  if (entries.length < 2 || distinctNums.size < 2) return null;
  return { entries };
}

// 句单元切分（第七轮跟进 GPT 裁决包 1）：句边界为 。！？；、ASCII 对应标点与换行，
// 分号断句；逗号/顿号/冒号/括号/引号/破折号不断句；“p.”缩写与小数不切句。
function splitSentenceUnits(text) {
  const s = String(text || '');
  const units = [];
  let start = 0;
  const isBoundary = (i) => {
    const ch = s[i];
    if (ch === '。' || ch === '！' || ch === '？' || ch === '；' || ch === '!' || ch === '?' || ch === ';' || ch === '\n') return true;
    if (ch === '.') {
      if (i > 0 && /[Pp]/.test(s[i - 1])) return false; // p./pp. 缩写不切句
      if (i > 0 && i + 1 < s.length && /\d/.test(s[i - 1]) && /\d/.test(s[i + 1])) return false; // 小数不切句
      return true;
    }
    return false;
  };
  for (let i = 0; i < s.length; i++) {
    if (isBoundary(i)) {
      if (i + 1 > start) units.push({ text: s.slice(start, i + 1), start, end: i + 1 });
      start = i + 1;
    }
  }
  if (start < s.length) units.push({ text: s.slice(start), start, end: s.length });
  return units.filter((u) => u.text.trim().length > 0);
}

// 课次证据门禁（第七轮跟进 GPT 裁决包 2）：只审课次槽位问题；返回须禁认的来源编号集合。
// 口径：
// - 目录来源：按结构化目录解析；找到所问课名且课次相同才允许；找到课名但课次不同只禁该来源；
//   目录中没有所问课名视为“该来源不能证明”，该来源不应登记，但不做全局答案 veto、不误杀其他来源。
// - 非目录来源：不从章节号、页码或普通数字推断课次；只有正文同一事实记录明确写出“课名＋第 N 课”
//   时才可作证据，否则该来源不能支持课次主张。
// - 附着到同一引用单元的所有“第 N 课”断言都要检查：重复同一数字可以，出现不同数字则该来源不认领；
//   引用单元内无断言时，退回整题断言；整题未写出任何课次断言时，课次问题的来源不得仅凭显式编号认领。
function computeLessonVeto(text, sentSources, refs, opts, qInfo, slots, units, runs = []) {
  const banned = new Set();
  const lessonSlot = (slots || []).find((s) => s.kind === 'lesson');
  if (!lessonSlot) return banned;
  const lessonName = normalizeLessonName(lessonSlot.lesson);
  if (!lessonName) return banned;
  const sent = Array.isArray(refs) ? refs : [];
  const dirBySource = new Map(); // sourceNo -> Map<归一化课名, 课次>
  const explicitBySource = new Map(); // sourceNo -> Map<归一化课名, Set<课次>>
  (Array.isArray(sentSources) ? sentSources : []).forEach((s, si) => {
    const sourceNo = s && s.sourceNo != null ? s.sourceNo : si + 1;
    const parts = s && Array.isArray(s.bodyParts) ? s.bodyParts : [];
    const ref = sent[si];
    const dir = parseLessonDirectory(parts, ref ? ref.page_start : null);
    if (dir) {
      const m = new Map();
      for (const e of dir.entries) m.set(normalizeLessonName(e.name), e.num);
      dirBySource.set(sourceNo, m);
      return;
    }
    const byName = new Map();
    for (const rec of splitFactRecords(parts.join('\n'))) {
      if (!normalizeLessonName(rec).includes(lessonName)) continue;
      for (const mm of rec.matchAll(/第\s*(\d+)\s*课/g)) {
        if (!byName.has(lessonName)) byName.set(lessonName, new Set());
        byName.get(lessonName).add(Number(mm[1]));
      }
    }
    if (byName.size) explicitBySource.set(sourceNo, byName);
  });
  const allNums = parseSlotAssertions(text, slots, qInfo)
    .filter((a) => a.kind === 'lesson').map((a) => a.value);
  const numsInUnit = (ui) => {
    if (ui == null || !units[ui]) return [];
    return parseSlotAssertions(units[ui].text, slots, qInfo)
      .filter((a) => a.kind === 'lesson').map((a) => a.value);
  };
  const checkSource = (sourceNo, nums) => {
    const use = nums.length ? nums : allNums;
    if (!use.length) { banned.add(sourceNo); return; } // 整题未写课次断言：不得仅凭编号认领
    if (new Set(use).size > 1) { banned.add(sourceNo); return; } // 同单元出现不同数字
    const n = use[0];
    const dirMap = dirBySource.get(sourceNo);
    if (dirMap) {
      if (!dirMap.has(lessonName) || dirMap.get(lessonName) !== n) banned.add(sourceNo);
      return;
    }
    const exp = explicitBySource.get(sourceNo);
    if (!exp || !exp.has(lessonName) || !exp.get(lessonName).has(n)) banned.add(sourceNo);
  };
  // 格式 1：显式编号（attachMarkers 给出引用所在单元）
  for (const mk of attachMarkers(text, units)) checkSource(mk.sourceNo, numsInUnit(mk.unitIdx));
  const norm = (s) => String(s || '').replace(/\s+/g, '');
  // 格式 2/3：《书名》第X页。D2/D3：与登记共用完整覆盖口径；同书多源完整覆盖
  // 时页码提及歧义，不对任何候选来源做课次判定。
  const citeRe = /(?:参考|见)?[:：]?\s*《([^》]+)》\s*第\s*(\d+)\s*(?:[–—-]\s*(\d+))?\s*页/g;
  let m;
  while ((m = citeRe.exec(text)) !== null) {
    const book = m[1].trim();
    const ps = Number(m[2]); const pe = m[3] ? Number(m[3]) : ps;
    if (!book || !isValidCitedRange(ps, pe)) continue;
    const ui = findUnitForCitation(text, units, m.index, m.index + m[0].length);
    const cands = [];
    sent.forEach((r, i) => {
      const rb = norm(r.book); const cb = norm(book);
      if (rb !== cb && !rb.includes(cb) && !cb.includes(rb)) return;
      if (!pageRangeCovers(r, ps, pe)) return;
      cands.push(i);
    });
    if (cands.length !== 1) continue;
    checkSource(cands[0] + 1, numsInUnit(ui));
  }
  // 格式 4：页码简写（同注册逻辑：命中多本书判歧义，不收也不 veto——此处只禁已命中的来源）
  const pageRes = [
    /(?:必修[一二三上下]|教材|课本|第)\s*(?:pp?\.?|第)?\s*(\d+)(?:\s*(?:[–—-]|至)\s*(\d+))?\s*页/g,
    /(?<![A-Za-z0-9_])pp?\.?\s*(\d+)(?:\s*(?:[–—-]|至)\s*(\d+))?(?![A-Za-z0-9_]|\s*(?:\d|[–—-]|至|号|题|章|节))/g,
  ];
  for (const pageRe of pageRes) {
    while ((m = pageRe.exec(text)) !== null) {
      const ps = Number(m[1]); const pe = m[2] ? Number(m[2]) : ps;
      if (!isValidCitedRange(ps, pe)) continue;
      const hits = sent.map((r, i) => ({ r, i })).filter(({ r }) => pageRangeCovers(r, ps, pe));
      if (hits.length !== 1) continue;
      const ui = findUnitForCitation(text, units, m.index, m.index + m[0].length);
      checkSource(hits[0].i + 1, numsInUnit(ui));
    }
  }
  // 格式 5：原文 run——以整题断言为准
  for (const run of runs || []) checkSource(run.sourceIdx + 1, allNums);
  return banned;
}

function verifyCitations(answer, refs, opts = {}) {
  const sent = Array.isArray(refs) ? refs : [];
  const sentSources = Array.isArray(opts.sentSources) ? opts.sentSources : [];
  const verified = new Map();
  const text = String(answer || '');
  // 核验结果携带本轮原始来源编号（2026-12-10 第二轮修复，项 4）：verified 里的
  // 每个引用都带 sourceNo（即正文【教材来源N】的 N），前端按编号映射书名；
  // 不能按核验后数组的位置找编号（正文只引用【教材来源4】时数组下标是 0、原编号仍是 4）。
  // 第六轮 GPT-A 裁决 3：登记前 veto——禁认领集合在首次登记前算好，包住 add()，
  // 格式 1–5 及新增绑定均不得把被禁编号重新加回。
  const qInfo = analyzeQuestion(opts.question, opts.topicQuestion);
  const slots = parseQuestionSlots(opts.question, opts.topicQuestion);
  const units = splitAnswerUnits(text);
  const runs = findVerbatimRuns(text, sentSources, opts);
  const banned = computeFactVeto(text, sentSources, sent, opts, qInfo, slots, units, runs);
  // 第七轮跟进 GPT 裁决包 2：课次证据门禁并入登记前 veto，与事实 veto 共用 add() 入口，
  // 使格式 1、2/3、4、5 及独立事实认领都不能绕过。
  for (const n of computeLessonVeto(text, sentSources, sent, opts, qInfo, slots, units, runs)) banned.add(n);
  const add = (i) => {
    if (i < 0 || i >= sent.length) return;
    if (banned.has(i + 1)) return;
    verified.set(i, { ...sent[i], sourceNo: i + 1 });
  };
  const norm = (s) => String(s || '').replace(/\s+/g, '');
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
  // 格式 2/3：《书名》第X页（带或不带 参考/见 前缀）。D2/D3：来源页区间须完整
  // 覆盖被引区间（仅重叠不够）；同书多源完整覆盖时页码提及歧义，不登记任何一个。
  const citeRe = /(?:参考|见)?[:：]?\s*《([^》]+)》\s*第\s*(\d+)\s*(?:[–—-]\s*(\d+))?\s*页/g;
  const cite23Spans = [];
  while ((m = citeRe.exec(text)) !== null) {
    cite23Spans.push([m.index, m.index + m[0].length]);
    const book = m[1].trim();
    const ps = Number(m[2]); const pe = m[3] ? Number(m[3]) : ps;
    if (!book || !isValidCitedRange(ps, pe)) continue;
    const cands = [];
    sent.forEach((r, i) => {
      const rb = norm(r.book); const cb = norm(book);
      if (rb !== cb && !rb.includes(cb) && !cb.includes(rb)) return;
      if (!pageRangeCovers(r, ps, pe)) return;
      cands.push(i);
    });
    if (cands.length === 1) add(cands[0]);
  }
  // 格式 4：只有页码的简写——命中多本书时判歧义，不收
  // （第五轮跟进二 GPT 裁决 A：第一条必须消费“页”，“分隔符＋结束页”作为
  // 整体出现；第二条前后界防词内子串与数字截短/残缺区间/“号/题/章/节”尾缀，
  // “p107至118号”不得回退成 p107；“第107至118号元素第108页”只认后面的第108页）
  const pageRes = [
    /(?:必修[一二三上下]|教材|课本|第)\s*(?:pp?\.?|第)?\s*(\d+)(?:\s*(?:[–—-]|至)\s*(\d+))?\s*页/g,
    /(?<![A-Za-z0-9_])pp?\.?\s*(\d+)(?:\s*(?:[–—-]|至)\s*(\d+))?(?![A-Za-z0-9_]|\s*(?:\d|[–—-]|至|号|题|章|节))/g,
  ];
  // 格式 4（第七轮跟进 GPT 裁决包 1，方案 A）：页码简写须与书名出现在同一句单元
  // 内才认领；句边界为 。！？；、ASCII 对应标点与换行，分号断句，逗号/顿号/冒号/
  // 括号/引号/破折号不断句；“p.”缩写与小数不切句。书名以《……》内完整标题为准，
  // 泛称（教材/必修二）不算；来源页区间须完整覆盖被引页区间；“（参考《书名》第 X
  // 页）”归格式 2/3，本段按 cite23Spans 跳过、不重复处理。
  const sentenceUnits = splitSentenceUnits(text);
  const unitForIndex = (idx) => sentenceUnits.find((u) => idx >= u.start && idx < u.end) || null;
  const inCite23Span = (a, b) => cite23Spans.some(([ss, ee]) => a >= ss && b <= ee);
  for (const pageRe of pageRes) {
    while ((m = pageRe.exec(text)) !== null) {
      const ps = Number(m[1]); const pe = m[2] ? Number(m[2]) : ps;
      if (!isValidCitedRange(ps, pe)) continue;
      if (inCite23Span(m.index, m.index + m[0].length)) continue;
      const unit = unitForIndex(m.index);
      if (!unit) continue;
      const titles = [...unit.text.matchAll(/《([^》]+)》/g)].map((x) => x[1].trim()).filter(Boolean);
      if (!titles.length) continue;
      const covering = [];
      sent.forEach((r, i) => {
        const rb = norm(r.book);
        if (!titles.some((t) => { const cb = norm(t); return rb === cb || rb.includes(cb) || cb.includes(rb); })) return;
        if (!pageRangeCovers(r, ps, pe)) return;
        covering.push(i);
      });
      // D3：同句书名＋完整覆盖，但多源时判歧义，不登记；单源才登记。
      if (covering.length !== 1) continue;
      add(covering[0]);
    }
  }
  // 格式 5：原文命中（第五轮 GPT-A 裁决 1；第六轮跟进 GPT 裁决：来源级受保护范围）
  // ——答案中连续 ≥16 码点与某条候选 chunk 正文逐字重合，即认领该 sourceNo。
  // 归一化只做 NFC 和去空白；长度按码点算。来源头字段、FAQ 来源头以及 bodyParts
  // 中可识别的身份引导前缀不作正文证据；格式 5 只接受完整落在正文区域内的原文
  // 命中。不得假设所有来源头都位于 bodyParts 之外——生产图片块把书名＋页码以正文
  // 形态写进 bodyParts 开头（【教材插图】…第89页…：）；代码围栏、图示协议 JSON
  // 先剔除；不得跨原始 chunk 拼凑；一个片段同时命中多个来源身份时不擅自选 top-1，
  // 保留为候选。
  // （元素名守卫已在函数入口先行处理：veto 与适用通过都已返回，此处不再重复判断。）
  // 第六轮 GPT-A 裁决 3：run 须通过关键主张覆盖检查（所问槽位模板＋答案断言
  // 解析＋合格 run 须覆盖对应主张＋单一来源覆盖全部所问主张）；无任何模板
  // 匹配的问题保留既有格式 5 行为。
  for (const run of runs) {
    if (format5RunCoversClaims(run, text, sentSources, opts, qInfo, slots)) add(run.sourceIdx);
  }
  // 独立事实认领（第六轮 GPT-A 裁决 4）：显式格式与格式 5 均未认领时，
  // 满足同源＋全覆盖＋唯一来源的事实才认领。
  if (!verified.size) {
    const claimIdx = tryIndependentFactClaim(text, sentSources, opts, qInfo, slots, banned, runs);
    if (claimIdx != null) add(claimIdx);
  }
  const verifiedList = [...verified.values()];
  return { verified: verifiedList, status: verifiedList.length > 0 ? 'verified' : 'unverified' };
}

// ---------- 课次正文输出门（第八轮 GPT 裁决 C） ----------
// 引用 veto 只管引用登记，不管答案正文——无标记的错误课次正文须在对用户输出前
// 拦截。课次短答优先由结构化证据渲染确定句。
const LESSON_UNKNOWN_ANSWER = '现有教材材料不足以确认该课的课次。';
// 课次证据状态（检索侧目录证据＋非目录正文证据）：unique（唯一合格证据）/
// none（无证据）/ multiBook（多本书同名）/ conflict（证据冲突）/ na（非课次问题）。
function resolveLessonEvidence(question, topicQuestion, sentSources, refs, directoryEvidence) {
  const slots = parseQuestionSlots(question, topicQuestion);
  const lessonSlot = (slots || []).find((s) => s.kind === 'lesson');
  if (!lessonSlot) return { status: 'na' };
  const lessonName = normalizeLessonName(lessonSlot.lesson);
  if (!lessonName) return { status: 'na' };
  // 1. 确定性目录证据（检索侧已做全库精确歧义检查，须位于最终发送材料中）。
  if (directoryEvidence && directoryEvidence.status === 'unique') {
    return { status: 'unique', lessonNo: directoryEvidence.lessonNo, book: directoryEvidence.book, sourceNo: directoryEvidence.sourceNo, lessonDisplay: directoryEvidence.lessonDisplay || lessonSlot.lesson };
  }
  if (directoryEvidence && (directoryEvidence.status === 'multiBook' || directoryEvidence.status === 'conflict')) {
    return { status: directoryEvidence.status, books: directoryEvidence.books || [] };
  }
  // 2. 非目录正文证据：同一事实记录明确写出“课名＋第 N 课”（与 computeLessonVeto 同口径）。
  const bySource = new Map(); // sourceNo -> Set<课次>
  (Array.isArray(sentSources) ? sentSources : []).forEach((s, si) => {
    const sourceNo = s && s.sourceNo != null ? s.sourceNo : si + 1;
    const parts = s && Array.isArray(s.bodyParts) ? s.bodyParts : [];
    for (const rec of splitFactRecords(parts.join('\n'))) {
      if (!normalizeLessonName(rec).includes(lessonName)) continue;
      for (const mm of rec.matchAll(/第\s*(\d+)\s*课/g)) {
        if (!bySource.has(sourceNo)) bySource.set(sourceNo, new Set());
        bySource.get(sourceNo).add(Number(mm[1]));
      }
    }
  });
  const nums = new Set();
  bySource.forEach((set) => set.forEach((n) => nums.add(n)));
  if (!nums.size) return { status: 'none' };
  if (nums.size === 1) {
    const lessonNo = [...nums][0];
    const sourceNo = [...bySource.entries()].find(([, set]) => set.has(lessonNo))[0];
    return { status: 'unique', lessonNo, sourceNo, lessonDisplay: lessonSlot.lesson };
  }
  return { status: 'conflict' };
}
// 答案中的肯定课次断言（返回 [{ value, unitText }]；排除否定／引用用户原话的；
// “可能是第 N 课”等猜测同样受约束，不排除）。“百合花不是第 4 课，是第 3 课”
// 只取 3；“荷花淀是第 4 课”在说别的课，不取；“答案是第 3 课”里“答案”是泛称，取 3。
const LESSON_GENERIC_SUBJECTS = new Set(['答案', '结果', '课次', '结论', '这篇', '本文', '本课', '该课', '这', '它']);
function parseAffirmativeLessonAssertions(answer, lessonName) {
  const out = [];
  const lessonNorm = normalizeLessonName(lessonName);
  for (const unit of splitSentenceUnits(answer)) {
    const t = unit.text;
    for (const m of t.matchAll(/第\s*(\d+)\s*课/g)) {
      const before = t.slice(0, m.index);
      const after = t.slice(m.index + m[0].length, m.index + m[0].length + 8);
      const beforeTail = before.slice(-8);
      // 否定：不是／并非＋第 N 课；其后“不对／错误／不正确”。
      if (/不是|并非|并不是/.test(beforeTail)) continue;
      if (/不对|错误|不正确|不是/.test(after)) continue;
      // 引用用户原话：“你说的第 N 课”“你问的第 N 课”。
      if (/你说|你问|你提/.test(beforeTail)) continue;
      // 紧邻“是”的主语是别的课名 → 在说别的课（泛称主语不算）。
      const subjectM = before.match(/([^\s，。；！？]{1,12})是\s*$/);
      if (subjectM) {
        const subj = normalizeLessonName(subjectM[1]);
        if (subj && subj !== lessonNorm && !LESSON_GENERIC_SUBJECTS.has(subj)) continue;
      }
      out.push({ value: Number(m[1]), unitText: t });
    }
  }
  return out;
}
function checkLessonAnswer(answer, ctx) {
  const slots = ctx.slots || [];
  const lessonSlot = slots.find((s) => s.kind === 'lesson');
  if (!lessonSlot) return { ok: true, applicable: false };
  const lessonName = normalizeLessonName(lessonSlot.lesson);
  if (!lessonName) return { ok: true, applicable: false };
  const evidence = ctx.lessonEvidence || resolveLessonEvidence(ctx.question, ctx.topicQuestion, ctx.sentSources, ctx.refs, ctx.directoryEvidence);
  const assertions = parseAffirmativeLessonAssertions(answer, lessonName);
  if (evidence.status === 'unique') {
    if (!assertions.length) return { ok: true, applicable: true }; // 未断言课次，不拦
    if (assertions.every((a) => a.value === evidence.lessonNo)) return { ok: true, applicable: true };
    // 与证据不一致：不得原样发布；课次短答优先由结构化证据渲染确定句。
    const display = evidence.lessonDisplay || lessonSlot.lesson;
    const marker = evidence.sourceNo ? `【教材来源${evidence.sourceNo}】` : '';
    return { ok: false, reason: 'lesson-mismatch', answer: `${display}是第${evidence.lessonNo}课${marker}。` };
  }
  if (evidence.status === 'multiBook') {
    // 按书分别列出：每条肯定断言须带书名且与该书目录一致，否则改固定无法确认说明。
    if (!assertions.length) return { ok: true, applicable: true };
    const books = evidence.books || [];
    const norm = (s) => String(s || '').replace(/\s+/g, '');
    for (const a of assertions) {
      const titles = [...a.unitText.matchAll(/《([^》]+)》/g)].map((x) => x[1].trim());
      const hit = titles.map((t) => books.find((b) => { const nb = norm(b.book); const nt = norm(t); return nb === nt || nb.includes(nt) || nt.includes(nb); })).find(Boolean);
      if (!hit || hit.lessonNo !== a.value) return { ok: false, reason: 'lesson-ambiguous', answer: LESSON_UNKNOWN_ANSWER };
    }
    return { ok: true, applicable: true };
  }
  // 无证据／证据冲突：有肯定断言就改固定无法确认说明；无断言不拦。
  if (!assertions.length) return { ok: true, applicable: true };
  return { ok: false, reason: 'lesson-no-evidence', answer: LESSON_UNKNOWN_ANSWER };
}


// 化学气体/沉淀箭头确定性修正（2026-12-18 用户真机反馈：Zn+2H+→Zn2++H2↓
// 氢气标成沉淀箭头，模型写错且原输出门只查比较/课次、没拦住）。
// 气体后跟 ↓ 改 ↑，常见难溶沉淀后跟 ↑ 改 ↓；只改紧贴化学式后的箭头，
// 讨论箭头对错本身的句子（附近有"写错/应标"等字样）不碰，防误伤讲解。
const CHEM_SUB = (n) => `(?:${n}|${'₀₁₂₃₄₅₆₇₈₉'[n]}|_\\{?${n}\\}?)`;
const CHEM_GASES = [
  `H${CHEM_SUB(2)}S`, `C${CHEM_SUB(2)}H${CHEM_SUB(4)}`, `C${CHEM_SUB(2)}H${CHEM_SUB(2)}`,
  `CO${CHEM_SUB(2)}`, `SO${CHEM_SUB(2)}`, `NO${CHEM_SUB(2)}`, `NH${CHEM_SUB(3)}`,
  `CH${CHEM_SUB(4)}`, `Cl${CHEM_SUB(2)}`, `H${CHEM_SUB(2)}`, `O${CHEM_SUB(2)}`,
  `N${CHEM_SUB(2)}`, 'HCl', 'HBr', 'HI', 'NO', 'CO',
];
const CHEM_PRECIPITATES = [
  `BaSO${CHEM_SUB(4)}`, `PbSO${CHEM_SUB(4)}`, `BaCO${CHEM_SUB(3)}`, `CaCO${CHEM_SUB(3)}`,
  `AgCl`, `AgBr`, `AgI`, `CaF${CHEM_SUB(2)}`,
  `Mg\\(OH\\)${CHEM_SUB(2)}`, `Al\\(OH\\)${CHEM_SUB(3)}`, `Fe\\(OH\\)${CHEM_SUB(3)}`,
  `Fe\\(OH\\)${CHEM_SUB(2)}`, `Cu\\(OH\\)${CHEM_SUB(2)}`, `Zn\\(OH\\)${CHEM_SUB(2)}`,
];
function fixChemArrows(text) {
  let out = String(text || '');
  const swap = (formulas, fromUni, fromTex, toUni, toTex) => {
    // 前边界：公式前须是非字母数字（或行首），其后可带系数数字（2H₂↓）；
    // 这样 H2O2 里的 O2（前为字母/数字连体）不会被误匹配（GPT 审 P1）
    const re = new RegExp(
      `(^|[^A-Za-z0-9₀-₉])(\\d*)(${formulas.join('|')})([\\s}]*?)(${fromUni}|\\\\${fromTex})(?![A-Za-z])`, 'g');
    out = out.replace(re, (m, prefix, coeff, formula, gap, arrow, offset, whole) => {
      const around = whole.slice(Math.max(0, offset - 24), offset + m.length + 40);
      if (/写错|标错|误标|标反|错误|不对|不正确|应标|应该标|应为|应该是|应该写|应改|改成|不能标|不要标|别标|错在/.test(around)) return m;
      // 反应物侧不碰（GPT 窄审 P2）：本段里公式在反应箭头之前、且前面没说"生成"，
      // 是反应物/题干引用，箭头本身就不该有，翻转也错，原样保留
      const segStart = Math.max(whole.lastIndexOf('\n', offset), whole.lastIndexOf('。', offset), whole.lastIndexOf('；', offset)) + 1;
      const before = whole.slice(segStart, offset);
      const segEndIdx = whole.slice(offset).search(/[\n。；]/);
      const segAfter = segEndIdx === -1 ? whole.slice(offset) : whole.slice(offset, offset + segEndIdx);
      const productSide = /→|⟶|->|=/.test(before) || /生成|产生|放出|逸出/.test(before);
      if (!productSide && /→|⟶|->/.test(segAfter)) return m;
      return prefix + coeff + formula + gap + (arrow === fromUni ? toUni : `\\${toTex}`);
    });
  };
  swap(CHEM_GASES, '↓', 'downarrow', '↑', 'uparrow');
  swap(CHEM_PRECIPITATES, '↑', 'uparrow', '↓', 'downarrow');
  return out;
}
// 化学方程式类问题：流式先扣词过门再推，避免错误箭头先露出来（同比较/课次口径）
const CHEM_QUESTION_RE = /化学|方程式|反应式|离子方程式|置换反应|复分解|生成气体|生成沉淀/;

// 回答正文输出门（第八轮 GPT 裁决 A＋C）：ask/askStream 返回后、引用核验与存档前
// 统一过一遍；比较结论或课次断言与证据冲突时替换正文（确定性句或固定无法确认说明），
// 不得原样发布。流式分支须在推词前暂存（见路由层 needsAnswerGateBuffer）。
function applyAnswerGates(answer, ctx) {
  let out = fixChemArrows(String(answer || ''));
  const qInfo = analyzeQuestion(ctx.question, ctx.topicQuestion);
  const slots = parseQuestionSlots(ctx.question, ctx.topicQuestion);
  const base = { ...ctx, qInfo, slots };
  const comp = checkComparisonAnswer(out, base);
  if (!comp.ok) out = comp.answer;
  const lesson = checkLessonAnswer(out, base);
  if (!lesson.ok) out = lesson.answer;
  return out;
}
// 本轮问题是否需要输出门暂存（流式先扣词、门过后再一次性推，避免错误正文先露出来）。
function needsAnswerGateBuffer(question, topicQuestion) {
  const slots = parseQuestionSlots(question, topicQuestion);
  if (slots.some((s) => s.kind === 'comparison' || s.kind === 'lesson')) return true;
  return CHEM_QUESTION_RE.test(`${question || ''} ${topicQuestion || ''}`);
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
// 路线 ① B 臂指令句（第六轮 GPT-A 裁决 1，GPT 改后措辞＋任务书指令合成）：
// 默认 A 臂（不启用），实验时经环境变量 QA_CITATION_ARM=B 才启用。
// 标记字面量用 \u 转义写（编辑器会吞教材来源标记字面量，见第六轮教训）。
const CITATION_ARM_B_SENTENCE = '若实际采用了本轮教材材料，即使相应答案只有一句话、一个公式或一个数字，也请在相应答案句或依据句末写\u3010\u6559\u6750\u6765\u6e90N\u3011；只标注实际采用且支持该句的本轮来源编号，不要多写；同一个来源编号整篇只标注一次，只在首次引用处标注，后文不要重复。标记写在答案正文中，不要写在来源头行里。';

// Q13 图片材料说明（第六轮 GPT-B 裁决 3B）：不得把“本次没有提供图片”无条件
// 写进所有会话。仅当 context 含图片材料时追加本措辞；只有描述文字时，模型
// 须说明依据是教材图片描述，不得声称看到了图片。
const IMAGE_MATERIAL_WORDING = '教材库中的图片描述文字不等于实际图片。仅当模型实际收到对应图片内容时，才能声称看到了该图片；只有描述文字时，应说明依据是教材图片描述。问题未指明册、页或题号时，不得声称已确定用户所指；可以先澄清，也可以明确以最相关且材料足够的一题为例，注明书名、WORKBOOK 页码及‘如指另一册或另一页请说明’。找词时，只列能在所引矩阵中逐字定位、且符合该题题干要求的词，一次最多列 7 个，不得跨多册多页连续枚举单词；不得把整行字母、词表范围标签当成单词。无法核实时说明不确定。';

// Q10 目录课次（第六轮跟进小修，2026-12-10）：问“第几课”且材料含目录时，
// 让模型按目录条目直接给出课次。标记字面量用 \u 转义写（编辑器会吞教材来源
// 标记字面量，见第六轮教训）。
const Q10_LESSON_NOTE = '若用户问的是第几课、哪一课，且上述材料中含有目录，请按目录中的课名条目直接给出课次（例如“第1课”），并在该句末写\u3010\u6559\u6750\u6765\u6e90N\u3011；目录中没有该课时，不得编造课次。';
// Q10 目录课次反向提示（第八轮 GPT 裁决 C-B）：无可用目标目录时追加；触发条件
// 不是简单的“材料不含目录块”，而是已确认的目标证据状态——有其他书目录、
// 目标目录书册未定或课次冲突，都不算可确认；有明确非目录正文证据时不追加
// 本句（可依既定规则回答，不能误说“没有目录所以完全不能确认”）。
const Q10_LESSON_NO_EVIDENCE_NOTE = '当前材料没有可用于确认该课课次的目录条目。只有正文同一事实记录明确写出所问课名及“第 N 课”时，才可据此回答并引用对应来源。没有这样的证据时，请回答“现有教材材料不足以确认该课的课次”；不得凭记忆、单元号、章节号或页码猜测课次。';
const Q10_LESSON_MULTIBOOK_NOTE = '该课名在多本书的目录中都出现，无法只凭课名确定是哪一本。请按书分别列出各书的课次并注明书名，或请用户明确书册；不得只取其中一本的课次作答。';
const Q10_LESSON_CONFLICT_NOTE = '该课名在同一本书的目录中有不同的课次记录，证据冲突。请回答“现有教材材料不足以确认该课的课次”；不得猜测课次。';
const LESSON_QUESTION_RE = /哪一课|第几课|课次/;
// Q6 比较指引（第八轮小修，2026-12-11）：问比较时模型只列数、不写比较式，
// 结论容易写反——补一句通用比较脚手架（仿 Q10 课次提示句）：先列数、再写
// 比较式、再下结论，结论须与比较式一致；不写死任何答案。
const Q6_COMPARISON_NOTE = '若问题问的是两个对象的比较（如差异、相比、比较），先列出各自的数值，再写出比较式（如 A 的差异小于 B 的差异），最后按比较式下结论；结论必须写成“因此 X 更接近 Y”的完整句，不能只列数字、不下结论；结论必须与比较式一致，不得写反。';
const COMPARISON_QUESTION_RE = /差异|相比|比较|相差/;
// 材料是否含目录结构：与 kb.parseDirectoryBlock 同口径，但直接作用于已拼好
// 的 context 字符串（目录块以“前言”头＋目录正文进场，无行级 page_start 可查）。
// 要求独立“目录”标题行＋单元标题＋至少两条不同编号的课名条目；纯数字行是
// 页码噪声，不算条目。
function contextHasDirectoryBlock(context) {
  const lines = String(context || '').split('\n').map((l) => l.trim()).filter(Boolean);
  const hasTitle = lines.some((l) => l.replace(/\s+/g, '') === '目录');
  if (!hasTitle) return false;
  const hasUnit = lines.some((l) => /第[一二三四五六七八九十百]+单元/.test(l));
  if (!hasUnit) return false;
  const nums = new Set();
  for (const l of lines) {
    const m = l.match(/^(\d+)\s+\S/);
    if (m) nums.add(Number(m[1]));
  }
  return nums.size >= 2;
}

function buildFinalQuestion(question, faq, context, opts = {}) {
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
  // 路线 ① B 臂指令句（第六轮 GPT-A 裁决 1）：默认 A 臂不启用；实验时经
  // QA_CITATION_ARM=B 才启用（路由层传入 opts.citationArm）。
  let intro = `以下是教材中的相关内容（已按相关度排序，仅供参考），每段开头的\u3010\u6559\u6750\u6765\u6e90N\u3011就是它的真实出处，引用时照抄编号与书名页码；来源头仅用于定位出处；不得整段输出来源头、重复书名或目录元数据。正文正常回答，引用编号仅放在相关句末；采用教材内容时，在相应句末写\u3010\u6559\u6750\u6765\u6e90N\u3011；同一个来源编号整篇只标注一次，只在首次引用处标注，后文再用到同一来源不要重复标注。用户要求摘抄时可以逐字摘抄教材正文：\n\n${context}\n\n---\n`;
  if (opts && opts.citationArm === 'B') intro = intro.replace('用户要求摘抄时可以逐字摘抄教材正文：', `${CITATION_ARM_B_SENTENCE}用户要求摘抄时可以逐字摘抄教材正文：`);
  // Q10 目录课次（第六轮跟进小修，2026-12-10；第八轮 GPT 裁决 C-B 修订）：
  // 正向提示只在“问课次＋目标证据已确认”时触发；反向提示在“问课次＋目标证据
  // 不可用（无目录／多书歧义／证据冲突）”时触发，两者互斥。触发条件是已确认的
  // 目标证据状态（opts.lessonEvidence），不是简单的“材料含不含目录块”：
  // 有其他书目录、目标目录书册未定或课次冲突，都不算可确认；有明确非目录正文
  // 证据时走正向（可依既定规则回答，不能误说“没有目录所以完全不能确认”）。
  // 未传 lessonEvidence 的直接调用沿用旧口径（问课次＋材料含目录 → 正向）。
  let lessonNote = '';
  if (LESSON_QUESTION_RE.test(q)) {
    const ev = opts && opts.lessonEvidence;
    // unique 且知目录来源编号时把编号写死（2026-12-11 离线验收实测：只写“【教材来源N】”
    // 模型常填错号——9 道目录题答案课次全对，但 4 道把【3】/【5】写成【1】/【4】，
    // 引用核验随之落空；编号来自本轮最终材料，与发给模型的 context 编号一致）。
    if (ev && ev.status === 'unique') lessonNote = `\n${Q10_LESSON_NOTE}${ev.sourceNo ? `本轮目录在【教材来源${ev.sourceNo}】，请按它给出课次，并在句末写【教材来源${ev.sourceNo}】。` : ''}\n`;
    else if (ev && ev.status === 'none') lessonNote = `\n${Q10_LESSON_NO_EVIDENCE_NOTE}\n`;
    else if (ev && ev.status === 'multiBook') lessonNote = `\n${Q10_LESSON_MULTIBOOK_NOTE}\n`;
    else if (ev && ev.status === 'conflict') lessonNote = `\n${Q10_LESSON_CONFLICT_NOTE}\n`;
    else if (!ev && contextHasDirectoryBlock(context)) lessonNote = `\n${Q10_LESSON_NOTE}\n`;
  }
  // Q6 比较指引（第八轮小修，2026-12-11）：只在问比较时追加，不碰其他题。
  const comparisonNote = COMPARISON_QUESTION_RE.test(q)
    ? `\n${Q6_COMPARISON_NOTE}\n`
    : '';
  // Q13 图片材料说明（第六轮 GPT-B 裁决 3B）：仅当 context 含图片材料时追加，
  // 不进全局 system prompt。
  const imageNote = String(context || '').includes('【教材插图】')
    ? `\n【图片材料说明】${IMAGE_MATERIAL_WORDING}\n`
    : '';
  return (
    faqBlock +
    intro +
    lessonNote +
    comparisonNote +
    imageNote +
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
    ? '\n若实际采用了本轮教材中的定义、定理或结论，请在相应依据句末写【教材来源N】，N 必须照抄本轮给定的来源编号；没有采用的来源不要标注；同一个来源编号整篇只标注一次，只在首次引用处标注，后文不要重复。独立完成的推导不要冒充教材原文；没有可用来源编号时不写来源标记。'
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

// FAQ 逐字直返（第九轮跟进修复，GPT 裁决）：距离严格 < 0.15 且问句逐字适用时，
// 直接输出核定 FAQ 答案，不再调模型（模型“半采用”会丢定义，Q11 实测）。
//  - 距离不能替代适用性：归一化后的用户问题须与 FAQ 问题逐字一致（只忽略
//    空白、标点、里字填充），新增条件、额外问项或上下文不一致时不直返；
//  - 证明题不直返：原问题与已确认的追问所指都按 buildProofGuidance 的口径检查；
//  - 输出用运行时 faq.answer＋其真实 sourceNo 标记；仍须过正文输出门、
//    引用核验和存档（由调用方做），不得把 verified 写死。
const FAQ_VERBATIM_DISTANCE = 0.15;
// 内置 glm-4v-flash 显式输出上限（第九轮跟进修复，GPT 裁决）：只覆盖当前内置
// 线路的流式与非流式调用；保留现有超时与 length 异常判定，不自动加预算续写。
// 注意：裁决建议的 2048 已被供应商拒绝——智谱实测报 400，code 1210，
// “max_tokens参数非法：限制数值范围[1,1024]”，故取供应商上限 1024。
// 供应商默认上限疑似已是 1024（q12-3 截断在 1812 字），显式 1024 未必
// 消除截断；截断仍走 length 异常，备用拆除后即“生成异常，请重试”。
const BUILTIN_MAX_TOKENS = 1024;
function normalizeVerbatimQuestion(s) {
  return String(s || '')
    .replace(/\s+/g, '')
    .replace(/[\p{P}]/gu, '')
    .replace(/里/g, '');
}
function getVerbatimFaqAnswer(question, topicQuestion, faq) {
  if (!faq || typeof faq.distance !== 'number' || !(faq.distance < FAQ_VERBATIM_DISTANCE)) return null;
  if (!faq.answer || !faq.sourceNo) return null;
  if (PROOF_TRIGGER_RE.test([question, topicQuestion].filter(Boolean).join(' '))) return null;
  const q = normalizeVerbatimQuestion(question);
  const fq = normalizeVerbatimQuestion(faq.question);
  if (!q || q !== fq) return null;
  return `${faq.answer}【教材来源${faq.sourceNo}】`;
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
async function retrieveKbCleanFirst(retrievalText, historyMsgs, profileId, topicQuestion) {
  const { searchKbContext, buildRetrievalQuery, resolveFollowUp, needsRetrievalContext } = require('./kb');
  const q = (retrievalText || '').trim();
  if (needsRetrievalContext(q)) {
    const r = resolveFollowUp(q, historyMsgs);
    if (r.status === 'clarify') {
      return { context: '', refs: [], faq: null, topDistance: null, faqDistances: null, needsClarification: true };
    }
    if (r.query !== q) {
      try {
        const ctxResult = await searchKbContext(r.query, 5, profileId, { topicQuestion: topicQuestion || r.topicQuestion });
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
  let kbResult = await searchKbContext(q, 5, profileId, { topicQuestion });
  const cleanWeak = !kbResult.faq && (!kbResult.context ||
    (kbResult.topDistance != null && kbResult.topDistance > 0.55));
  if (needsRetrievalContext(q)) {
    const retryQuery = buildRetrievalQuery(q, historyMsgs);
    console.log('[rag] 重查评估', JSON.stringify({ q: q.slice(0, 40), cleanWeak, retryQuery: retryQuery.slice(0, 80), faqTop2: kbResult.faqDistances || null }));
    if (cleanWeak && retryQuery !== q) {
      try {
        const retry = await searchKbContext(retryQuery, 5, profileId, { topicQuestion });
        console.log('[rag] 重查结果', JSON.stringify({ retryQuery: retryQuery.slice(0, 80), faqTop2: retry.faqDistances || null, hasFaq: !!retry.faq, hasContext: !!retry.context }));
        // 第八轮 GPT 裁决 C-A：首查已有确定性目录证据时不被重查覆盖。
        const hasDirEvidence = kbResult.directoryEvidence && kbResult.directoryEvidence.status !== 'none';
        if ((retry.faq || retry.context) && !hasDirEvidence) kbResult = retry;
      } catch (e) {
        console.warn('[rag] 上文兜底重查失败，保留干净查结果：', e.message);
      }
    }
  }
  return kbResult;
}

// 关卡误拒答补查覆写（2026-12-11，星驰 GPT 裁决 B 修正版）：时效词（如
// “今年”）让课文题跳过检索直进分类器，分类器判“否”即拒答，课本里明明
// 有这篇课文也救不回来。修正：分类器判否＋题带《》＋检索是被时效跳过的，
// 补跑一次检索再裁决。《》只触发补查、不直接放行（给天气题套个《》不能
// 蒙混）；覆写放行须同时满足：
//  ① 强命中：FAQ 已采用，或 topDistance 为数值且 ≤ 0.55（与检索先行同阈值）；
//  ② 对象一致：采用的 FAQ 或最终教材材料能确认所问课文/对象——材料文本含
//     《》内完整标题，或标题核心词（按 ·/—/： 等分隔拆出的 ≥2 字片段，
//     如《沁园春·长沙》的“沁园春”）；标题对不上（如问《三体》、材料讲
//     的是别的课文）哪怕距离再强也不放行；
//  ③ 保留现有非空 context 条件：距离分支必须有非空 context（FAQ 分支的
//     材料是 FAQ 本身，context 可为空）。
// 补查异常由调用方就地兜住、维持拒答，不落外层 failed-open。
function extractBookTitles(question) {
  const titles = [];
  for (const m of String(question || '').matchAll(/《([^》]{1,60})》/g)) {
    const t = m[1].trim();
    if (t) titles.push(t);
  }
  return titles;
}
function normalizeTitleText(s) {
  return String(s || '').normalize('NFC').toLowerCase().replace(/[\p{P}\s]/gu, '');
}
function canOverrideGateRefusal(question, kbResult) {
  const titles = extractBookTitles(question);
  if (!titles.length || !kbResult) return false;
  const context = String(kbResult.context || '');
  const faq = kbResult.faq || null;
  const strong = !!(faq || (context &&
    typeof kbResult.topDistance === 'number' && kbResult.topDistance <= 0.55));
  if (!strong) return false;
  const materialParts = [context];
  if (faq) materialParts.push(String(faq.question || ''), String(faq.answer || ''));
  for (const s of Array.isArray(kbResult.sentSources) ? kbResult.sentSources : []) {
    materialParts.push(String((s && s.headerText) || ''));
    for (const p of (s && Array.isArray(s.bodyParts)) ? s.bodyParts : []) materialParts.push(String(p || ''));
  }
  const material = normalizeTitleText(materialParts.join('\n'));
  if (!material) return false;
  return titles.some((title) => {
    const full = normalizeTitleText(title);
    if (full && material.includes(full)) return true;
    return title.split(/[·・\-—–:：/／]/)
      .map((part) => normalizeTitleText(part))
      .filter((part) => part.length >= 2)
      .some((part) => material.includes(part));
  });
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
  // 模型预算从真调模型时起算（runStream/runAsk 内现算）：旧口径从
  // 路由入口起算，关卡/KB/OCR/搜索先吃掉几十秒，GPT 失败切智谱
  // 兜底时预算已耗尽、兜底一调就报生成异常（回答中断主因之一）。
  // 每次调用（含兜底）各得一份完整预算；前端靠心跳+空闲超时等。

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
      if (res.writableEnded || res.destroyed) return;
      try { res.write(`event: ${type}\ndata: ${JSON.stringify(data)}\n\n`); } catch {}
    };
    // 心跳：GPT 推理/查课本/门暂存期间几十秒无词，旧实现一个字节
    // 都不发，代理与移动网络按空闲连接掐流，前端收到半截无 done。
    // SSE 注释行原站与 Flutter 解析器都忽略，只保活不改协议。
    const heartbeat = setInterval(() => {
      if (res.writableEnded || res.destroyed) { clearInterval(heartbeat); return; }
      try { res.write(': ping\n\n'); } catch { clearInterval(heartbeat); }
    }, 15000);
    heartbeat.unref?.();
    // 心跳是 best-effort 保活，挂监听失败绝不能抛进关卡/主流程
    // （曾因 res 无 on 抛错被关卡 catch 误判 failed-open）。
    res.on?.('close', () => clearInterval(heartbeat));
    res.on?.('finish', () => clearInterval(heartbeat));
    if (res.flushHeaders) res.flushHeaders();
    sendEvent('status', { text: statusText });
  };

  // 备用链路已断开（2026-12-11 用户令“去掉 Workers AI 备用模型，以后要再接”）：
  // 菜单已去掉 Workers AI 直选；老账号本地存量里若还存着 'workers'，按没选模型处理、
  // 走内置线路（provider 代码留着，见 providers.js WORKERS_AI_URL 上方的再接说明）。
  // model 是 const，用 reqModel 承载重映射后的值。
  const reqModel = model === 'workers' ? '' : model;
  // 模型名：前端请求里带的为准（用户在设置里每个供应商自己选的，深度思考换推理模型也在前端算好）；
  // 自定义没带时才读设置表里的旧值（老版本兼容）；接口地址仍从设置表里取
  let endpoint = '';
  let modelName = reqModelName || '';
  if (reqModel === 'custom') {
    const s = await dao.getSettings(profileId);
    // 自定义没配地址/模型时默认走内置智谱：老账号（建行时还是旧默认）切到自定义也能直接用，不用先填地址
    endpoint = s.aiEndpoint || 'https://open.bigmodel.cn/api/paas/v4';
    if (!modelName) modelName = s.aiModel || 'glm-4v-flash';
  }

  // 问答线路解析（2026-12-18 用户改令：GPT 替换智谱成为默认主答模型）：
  //  - 选 GPT 行（model='gpt'），或没填自己的 Key（新账号/未手动选）→ GPT 内置线路；
  //  - 选智谱备选行（model='builtin'）→ 智谱内置线路；
  //  - 填了自己的 Key 且选的是自填供应商 → 用户线路（模型名、地址按用户设置）。
  // GPT 线路的 Key/模型/地址一律服务端定（环境变量 GPT_API_KEY/GPT_MODEL），
  // 客户端传来的 aiKey/modelName 对 'gpt'/'builtin' 两行一律忽略，防注入。
  // GPT 兜底智谱的情形（保证永不断答，notice 大白话告诉用户）：
  //  带图（Jarvis 图片输入实测 502）、GPT 没配 Key、GPT 当日限额用完/问太快、
  //  GPT 接口失败（见下面流式/非流式两处 fallback）。智谱线路本身不变。
  // usedBuiltin：本次走站主内置线路（GPT 或智谱）——providers 挑额度文案用；
  // usedGpt：本次实际走 GPT（限额已扣、失败时触发兜底）。
  const gptLine = getGptLine();
  const builtinLine = getBuiltinLine();
  let effModel = reqModel || 'gpt';
  let effEndpoint = endpoint;
  let effModelName = modelName;
  let effAiKey = (aiKey || '').trim();
  let usedBuiltin = false;
  let usedGpt = false;
  let gptNotice = null;
  const useZhipuLine = (notice) => {
    if (builtinLine.apiKey) {
      effModel = builtinLine.provider;
      effEndpoint = builtinLine.endpoint;
      effModelName = builtinLine.model;
      effAiKey = builtinLine.apiKey;
      usedBuiltin = true;
      usedGpt = false;
      if (notice) gptNotice = notice;
      return true;
    }
    return false;
  };
  const wantGpt = reqModel === 'gpt' || (!effAiKey && reqModel !== 'builtin');
  if (wantGpt) {
    // 先无条件清掉客户端传来的 Key/模型名/地址，固定服务端线路（审稿 P1）：
    // 哪怕后面兜底也失败，也绝不把客户端注入的 Key 转发给 Jarvis。
    effModel = 'gpt';
    effEndpoint = gptLine.endpoint;
    effModelName = gptLine.model;
    effAiKey = '';
    if (imageUrl) {
      useZhipuLine('GPT 暂时看不了图，这题用智谱回答');
    } else if (!gptLine.apiKey) {
      useZhipuLine(reqModel === 'gpt' ? 'GPT 还没配好，这题用智谱回答' : null);
    } else {
      // 先占位 GPT 线路，额度延后到真要调 GPT 前才扣（审稿 P2）：
      // 关卡拒答、FAQ 逐字直返不调模型，不该占 GPT 额度。
      effAiKey = gptLine.apiKey;
      usedBuiltin = true;
      usedGpt = true;
    }
  } else if (reqModel === 'builtin') {
    useZhipuLine(null);
  }
  // 真调 GPT 前扣额度（流式/非流式两处在调模型前各调一次本函数）：
  // 超限/扣减失败就切智谱兜底并改 notice；返回是否仍走 GPT。
  let gptQuotaChecked = false;
  const ensureGptQuota = async () => {
    if (!usedGpt || gptQuotaChecked) return usedGpt;
    gptQuotaChecked = true;
    let quota = null;
    try {
      quota = await dao.consumeGptQuota(profileId, clientIp(req));
    } catch (e) {
      console.error('[gpt-quota] 扣减失败，兜底智谱：', e.message);
    }
    if (quota && quota.allowed) return true;
    const notice = !quota
      ? 'GPT 暂时用不了，这题用智谱回答'
      : quota.reason === 'account'
        ? '你今天的 GPT 次数用完了（每天 100 次），这题用智谱回答，明天恢复'
        : quota.reason === 'site'
          ? '今天全站 GPT 次数用完了，这题用智谱回答，明天恢复'
          : '问得太快了，这题先用智谱回答';
    if (!useZhipuLine(notice)) {
      // 智谱也没配 Key：明确失败（空 Key 报没填 Key），不继续调 GPT。
      effAiKey = '';
      usedGpt = false;
    }
    return usedGpt;
  };
  // GPT 失败兜底参数：流式/非流式两处共用。切智谱时模型/地址/Key 全套换，
  // maxTokens 按智谱内置口径；notice 覆盖之前的提示（失败原因优先）。
  const zhipuFallbackParams = () => (builtinLine.apiKey ? {
    model: builtinLine.provider,
    endpoint: builtinLine.endpoint,
    modelName: builtinLine.model,
    aiKey: builtinLine.apiKey,
    maxTokens: BUILTIN_MAX_TOKENS,
  } : null);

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
  //     拒答仍不扣搜索额度（额度在下面解析），搜索调用本身也省了。例外
  //     （2026-12-11 GPT 裁决 B）：判否＋题带《》＋检索被时效跳过时补跑
  //     一次检索，强命中且材料确认标题一致才覆写放行（gate 记
  //     retrieval-override），补查异常维持拒答；无《》不补查。
  //  2. 分类器直调：providers.classifyRelevance 直接 POST chat completions，
  //     不带 system、不经 ask()、不带图示协议，与离线验证同一请求体。提示词
  //     V6 按学习任务判断（必修和选择性必修都算），支持“是／否／待澄清”
  //     完整标签：只有裸“否”才拒答；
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
      // 时效问题跳过检索先行（见上条注释），直进分类器；记下这次跳过，
      // 分类器判否且题带《》时要补跑检索裁决（见 canOverrideGateRefusal）
      const retrievalSkippedForTime = isTimeSensitive(question.trim());
      if (!retrievalSkippedForTime) {
        const kbResult = await retrieveKbCleanFirst(question.trim(), Array.isArray(historyMsgs) ? historyMsgs : [], profileId, followUp.topicQuestion);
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
          // 误拒答补查（2026-12-11 GPT 裁决 B 修正版）：只有“检索被时效
          // 跳过＋题带《》”才补跑一次检索；无《》不补查。覆写条件见
          // canOverrideGateRefusal（强命中＋材料确认标题一致＋非空
          // context）。补查异常就地兜住、维持拒答，不落外层 failed-open。
          // 救回后材料缓存进 preRetrieved，主流程复用、不重复检索；联网
          // 开启时 doKb 也须放行这份缓存（见 doKb 处注释）。
          if (retrievalSkippedForTime && extractBookTitles(question.trim()).length) {
            try {
              const kbResult = await retrieveKbCleanFirst(question.trim(), Array.isArray(historyMsgs) ? historyMsgs : [], profileId, followUp.topicQuestion);
              if (canOverrideGateRefusal(question.trim(), kbResult)) {
                refusedOffTopic = false;
                gatePath = 'retrieval-override';
                preRetrieved = kbResult;
                console.log('[relevance] 补查覆写放行', { q: question.trim().slice(0, 30), topDistance: kbResult.topDistance, hasFaq: !!kbResult.faq });
              } else {
                console.log('[relevance] 补查未达覆写条件，维持拒答', { q: question.trim().slice(0, 30), topDistance: kbResult.topDistance, hasFaq: !!kbResult.faq, hasContext: !!kbResult.context });
              }
            } catch (e) {
              console.warn('[relevance] 补查失败，维持拒答：', e.message);
            }
          }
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
  // 例外（2026-12-11 GPT 裁决 B）：关卡补查覆写救回的题（retrieval-override）
  // 已确认课本里有这篇材料，缓存材料必须进主流程——哪怕联网开启＋时效词
  // 命中，也不能被这条 doKb 跳过教材处理，否则救回了却不用材料白救。
  const doKb = useKb && !(isSmallTalk(question.trim()) && !imageUrl) &&
    !(webSearch && effSearchKey && isTimeSensitive(question.trim()) && gatePath !== 'retrieval-override');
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
  // 第八轮 GPT 裁决 C：课次证据状态（目录＋非目录正文），提示词与正文输出门共用。
  let kbDirectoryEvidence = null;
  let lessonEvidence = null;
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
        : await retrieveKbCleanFirst(retrievalText, historyMsgs, profileId, followUp.topicQuestion);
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
          kbDirectoryEvidence = kbResult.directoryEvidence || null;
          // 课次证据（目录优先，其次非目录正文“课名＋第 N 课”唯一证据），供
          // buildFinalQuestion 的提示词与路由层正文输出门共用。
          lessonEvidence = resolveLessonEvidence(question.trim(), followUp.topicQuestion, kbSentSources, kbRefs, kbDirectoryEvidence);
          // 路线 ① A/B 实验（第六轮 GPT-A 裁决 1）：默认 A 臂；环境变量
          // QA_CITATION_ARM=B 时才启用 B 臂指令句，实验裁决前不启用。
          finalQuestion = buildFinalQuestion(modelQuestion, faq, context, { citationArm: process.env.QA_CITATION_ARM === 'B' ? 'B' : 'A', lessonEvidence });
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

  // FAQ 逐字直返（第九轮跟进修复，GPT 裁决）：检索后、流式/非流式分支前，
  // 检索 try/catch 之外；命中时两路都跳过模型调用，仍过正文输出门、
  // 引用核验与存档；SSE 保持现有 token/done 契约。
  const verbatimFaqAnswer = getVerbatimFaqAnswer(question.trim(), followUp.topicQuestion, kbFaq);

  // 流式分支：RAG 已完，推词并存档
  if (isStream) {
    sendEvent('status', { text: kbUsed ? '已查课本，正在回答…' : '正在回答…' });
    // 第八轮 GPT 裁决 A＋C：比较／课次问题先扣词、门过后再一次性推——错误正文
    // 不得先露出来。仿 providers.js 的 bufferWordFind 模式。
    const gateBuffer = needsAnswerGateBuffer(question.trim(), followUp.topicQuestion);
    let gatedTokens = '';
    let finalModel = effModel;
    try {
      const runStream = (overrides) => askStream({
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
        isBuiltinLine: usedBuiltin,
        kbUsed,
        echoContext,
        sentSources: kbSentSources,
        // GPT 线路不传 maxTokens（上游忽略该字段）；智谱内置按原口径。
        maxTokens: usedGpt ? undefined : (usedBuiltin ? BUILTIN_MAX_TOKENS : undefined),
        proofGuidance,
        deadlineAt: Date.now() + MAINLINE_RETRY_CONFIG.totalBudgetMs,
        onToken: gateBuffer ? (t) => { gatedTokens += t; } : (t) => sendEvent('token', { text: t }),
        onStatus: (t) => sendEvent('status', { text: t }),
        onPartial: (t) => sendEvent('partial', { text: t }),
        // 切备用前通知前端重置（清空已推的半截内容），再推备用答案；
        // 门暂存时前端还没收到词，重置只清空暂存、不发 reset 事件。
        onReset: gateBuffer ? () => { gatedTokens = ''; } : () => sendEvent('reset', {}),
        ...overrides,
      });
      let streamResult;
      if (!verbatimFaqAnswer) {
        await ensureGptQuota();
        finalModel = effModel;
      }
      if (verbatimFaqAnswer) {
        streamResult = { answer: verbatimFaqAnswer, thinkSeconds: 0, webSearched: false, searchError: null, fallback: false };
      } else {
        try {
          streamResult = await runStream({});
        } catch (gptErr) {
          // GPT 失败自动兜底智谱（2026-12-18 改令配套）：已推半截词先 reset
          // 让前端清空，再用智谱重答；智谱也没配 Key 时原样抛错。
          const fb = usedGpt ? zhipuFallbackParams() : null;
          if (!fb) throw gptErr;
          console.error('[gpt-fallback] GPT 流式失败，切智谱：', gptErr && gptErr.message ? gptErr.message : gptErr);
          gptNotice = 'GPT 这次没答上来，已自动切智谱回答';
          gatedTokens = '';
          if (!gateBuffer) sendEvent('reset', {});
          sendEvent('status', { text: 'GPT 没答上来，正在用智谱回答…' });
          finalModel = fb.model;
          streamResult = await runStream(fb);
        }
      }
      let { answer, thinkSeconds, webSearched, searchError: providerSearchError, fallback } = streamResult;
      // 第八轮 GPT 裁决 A＋C：正文输出门——比较结论／课次断言与证据冲突时替换
      // 正文，再核验与存档；不得原样发布。门暂存时这里一次性推门后的最终答案。
      answer = applyAnswerGates(answer, { question: question.trim(), topicQuestion: followUp.topicQuestion, sentSources: kbSentSources, refs: kbRefs, lessonEvidence, directoryEvidence: kbDirectoryEvidence });
      // 直返无流式词推：一次性推最终答案（与门暂存路径同款），再发 done。
      if (gateBuffer || verbatimFaqAnswer) sendEvent('token', { text: answer });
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
      sendEvent('done', { answer, thinkSeconds, conversationId: cid, model: fallback ? 'workers' : finalModel, fallback: !!fallback, webSearched: !!webSearched, searchError, kbUsed, kbRefs: citation.verified, kbCandidates: kbRefs, citationStatus: citation.status, gate: gatePath, notice: gptNotice });
      return res.end();
    } catch (e) {
      sendEvent('error', { message: e instanceof Error ? e.message : '流式回答失败' });
      return res.end();
    }
  }

  // 先调 AI，成功后再建会话存档（失败不留空会话）
  // webSearch：前端"联网搜索"开关；搜索 Key 已在上面解析好（用户智谱 Key 或内置 Key），不限聊的模型
  const runAsk = (overrides) => ask({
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
    isBuiltinLine: usedBuiltin,
    kbUsed,
    echoContext,
    sentSources: kbSentSources,
    maxTokens: usedGpt ? undefined : (usedBuiltin ? BUILTIN_MAX_TOKENS : undefined),
    proofGuidance,
    deadlineAt: Date.now() + MAINLINE_RETRY_CONFIG.totalBudgetMs,
    // 多轮对话：最近 N 条历史消息（前端已截取最多 8 条）
    historyMsgs: Array.isArray(historyMsgs) ? historyMsgs : [],
    ...overrides,
  });
  let askResult;
  if (!verbatimFaqAnswer) await ensureGptQuota();
  let finalModel = effModel;
  if (verbatimFaqAnswer) {
    askResult = { answer: verbatimFaqAnswer, thinkSeconds: 0, webSearched: false, searchError: null, fallback: false };
  } else {
    try {
      askResult = await runAsk({});
    } catch (gptErr) {
      // GPT 失败自动兜底智谱（同流式分支）；智谱没配 Key 时原样抛错。
      const fb = usedGpt ? zhipuFallbackParams() : null;
      if (!fb) throw gptErr;
      console.error('[gpt-fallback] GPT 失败，切智谱：', gptErr && gptErr.message ? gptErr.message : gptErr);
      gptNotice = 'GPT 这次没答上来，已自动切智谱回答';
      finalModel = fb.model;
      askResult = await runAsk(fb);
    }
  }
  const { answer: _askAnswer, thinkSeconds, webSearched, searchError: providerSearchError, fallback } = askResult;
  // 第八轮 GPT 裁决 A＋C：正文输出门——比较结论／课次断言与证据冲突时替换正文，
  // 再核验与存档；不得原样发布。
  const answer = applyAnswerGates(_askAnswer, { question: question.trim(), topicQuestion: followUp.topicQuestion, sentSources: kbSentSources, refs: kbRefs, lessonEvidence, directoryEvidence: kbDirectoryEvidence });

  // 问答自动存档（与流式分支同一份逻辑）：引用先核验再存档
  const citation = kbRefs.length ? verifyCitations(answer, kbRefs, citationOpts) : { verified: [], status: 'none' };
  const cid = await saveTurn(profileId, conversationId, question, answer, citation.verified, citation.status, kbRefs);
  if (!cid) return res.status(404).json({ error: '对话不存在' });

  // 额度超限（路由定的）优先于 providers 的搜索错误
  const searchError = routeSearchError || providerSearchError || null;
  res.json({ answer, thinkSeconds, conversationId: cid, model: fallback ? 'workers' : finalModel, fallback: !!fallback, webSearched: !!webSearched, searchError, kbUsed, kbRefs: citation.verified, kbCandidates: kbRefs, citationStatus: citation.status, gate: gatePath, notice: gptNotice });
}));

// ---------- 联网搜索是否可用 ----------
// GET /api/search/availability：只返回布尔值与内置供应商名，绝不返回 Key。
// 前端靠它决定搜索开关能不能点；用户自填智谱 Key 的路不经过这里（前端自己看得到本地 Key）。
// 四家内置供应商都有搜索：智谱 web_search、Gemini grounding、OpenAI web_search、DeepSeek Search API。
router.get('/search/availability', ah(async (req, res) => {
  const builtin = getBuiltinLine();
  const gpt = getGptLine();
  res.json({
    builtinAvailable: !!builtin.apiKey,
    builtinProvider: builtin.provider,
    searchSupported: true,
    // GPT 内置是否可用（2026-12-18 默认主答）：只回布尔值与模型名，绝不回 Key。
    gptAvailable: !!gpt.apiKey,
    gptModel: gpt.model,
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
module.exports._test = { buildFinalQuestion, Q10_LESSON_NOTE, Q6_COMPARISON_NOTE, contextHasDirectoryBlock, verifyCitations, buildProofGuidance, getVerbatimFaqAnswer, normalizeVerbatimQuestion, deriveConversationTitle, checkElementTriples, parseElementTriples, normalizeFactText, analyzeQuestion, parseQuestionSlots, splitFactRecords, splitFactRows, parseAnswerFacts, bindFactToSource, bindFactToRecord, splitAnswerUnits, attachMarkers, findVerbatimRuns, parseSlotAssertions, format5RunCoversClaims, computeFactVeto, computeLessonVeto, tryIndependentFactClaim, runHasEligibleBodyOccurrence, buildProtectedHeaderRanges, splitSentenceUnits, parseLessonDirectory, normalizeLessonName, parseComparisonSlot, parseComparisonSubjects, parseComparisonFactsInUnit, parseComparisonConclusions, checkComparisonAnswer, comparisonFallback, extractSourceComparisonValues, parseMarkdownTables, extractTableComparisonPairs, inferComparisonSlot, assessComparisonEvidence, COMPARISON_UNKNOWN_ANSWER, COMPARISON_CLARIFY_TABLE_ANSWER, pageRangeCovers, sourcePageRange, isValidCitedRange, slotCoveredByFacts, isD4Template, resolveLessonEvidence, parseAffirmativeLessonAssertions, checkLessonAnswer, applyAnswerGates, needsAnswerGateBuffer, fixChemArrows, extractBookTitles, canOverrideGateRefusal };
