// AI 相关接口：图片上传 / AI 问答 / OCR 识图 / 词典
// POST /api/upload  POST /api/ask  POST /api/ocr  GET /api/dictionary
const express = require('express');
const multer = require('multer');
const dao = require('../db/dao');
const { ask, askStream, listModels, isTimeSensitive, isNewsQuestion, stripTrailingSeparators } = require('../ai/providers');
const { getBuiltinLine } = require('../builtin');
const { ah, need } = require('./helpers');
const { isSmallTalk } = require('./kb');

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
async function saveTurn(profileId, conversationId, question, answer, kbRefs) {
  const cleanAnswer = stripTrailingSeparators(answer);
  let cid = conversationId;
  if (cid) {
    // 防止串到别人的对话：必须同时匹配 profileId
    const conv = await dao.getConversation(cid, profileId);
    if (!conv) return null;
  } else {
    const title = question.trim().slice(0, 12) || '新的对话';
    cid = (await dao.createConversation(profileId, title)).id;
  }
  await dao.addMessage(profileId, cid, 'user', question.trim());
  await dao.addMessage(profileId, cid, 'assistant', cleanAnswer, kbRefs && kbRefs.length ? { kbRefs } : undefined);
  return cid;
}

// 把教材/标准问答拼进本轮问题（纯函数，可离线测）。
// M2 根因修法 P0：以前这里写“优先根据以上教材内容回答”“请优先采用它的答案作答”
// ——无条件采用。检索一旦错配（上文讲集合、教材却在讲函数），模型就跟着教材跑偏。
// 现在改成有条件采用：教材只在与本轮问题和对话主题相关时才作依据，不相关就忽略。
function buildFinalQuestion(question, faq, context) {
  const q = (question || '').trim();
  // 标准问答命中：人工校准过的答案放最前面，优先级最高——但只在它确实回答了本轮问题时
  const faqBlock = faq
    ? `【标准问答】下面这道问答与用户问题高度相关，答案已经人工校准过（直接取自教材原文），如果它确实回答了本轮问题，必须逐字照抄它的答案作答，一字不许改写、不许换词、不许增删、不许扩写：数字、术语、符号、标点全部原文照抄（数学符号和公式尤其不许"翻译"成英文单词、不许改成 LaTeX；√、≤、∈、∪ 等一律保留原样）：\n问：${faq.question}\n答：${faq.answer}\n（参考：《${faq.book}》第${faq.page_start}页）\n\n---\n`
    : '';
  return (
    faqBlock +
    `以下是教材中的相关内容（已按相关度排序，仅供参考），每段开头的【教材来源N】就是它的真实出处（书名和页码都是真的，直接照抄）：\n\n${context}\n\n---\n` +
    `用户问题：${q}\n\n` +
    `要求：教材内容只在与本轮问题和对话主题相关时才作为回答依据；如果教材内容与对话主题不符（比如上文在讲集合、教材却在讲函数），忽略不相关的材料、按对话主题回答；如果教材内容不足以回答，就用你自己的知识补足，但要说明哪些部分超出了教材范围；` +
    `引用教材时，必须照抄【教材来源N】里的真实书名和真实页码数字，格式为"（参考：《书名》第X页）"（X 换成真实页码数字）；` +
    `严禁用"第X页"三个字原文输出，严禁编造书名或页码。`
  );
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

  // 相关性前置关卡（2026-12-10 验收 Q16 根因修法）：时效问题（"今天天气怎么样"）
  // 会跳过课本检索直接搜网，全站又没有任何"课本外要拒绝"的指令，模型只能把
  // 搜索结果列出来。关卡在检索/搜索之前（也在搜索额度扣除之前，拒答不烧额度），
  // 用内置模型对原问题做一次二分类；判"否"且不是新闻问题时直接拒答，不调 KB、
  // 不调联网搜索。失败放行：关卡调用失败、内置 Key 未配、答案不是明确的"否"
  // 时都照常走现有流程。打招呼跳过（isSmallTalk），带图跳过（图片本身是题目），
  // 新闻问题放行（isNewsQuestion，早报是独立功能）。
  // 关卡只看原问题（rawQuestion），不看拼了教材的 finalQuestion。
  // 提示词 V4（2026-12-10 探针结论）：V1 只问"是否能用课本知识回答"时模型
  // 几乎全回"能"，题外 21 道只拒 3 道；V2 问"是否属于知识点"时又全回"否"，
  // 真题 0/6 放行；V4 用 few-shot 锚定边界（课本里/教材人物年份→是，大学
  // 内容/选修/时事天气/订票→否）＋ temperature 0 去随机性，探针 16 问：
  // 真题 6/6 放行、题外 7/10 拒答。拒答匹配放宽到"不能/不可以"——模型回
  // "不能"也是明确拒绝，不能只认"否/不是"。
  const GATE_PROMPT = '判断下面的问题能不能用中国高中必修课本（语文、数学、英语、物理、化学、生物必修，14 本）里的知识回答。大学内容、选修内容、时事、天气、新闻、生活常识、购票订票都不算。只回一个字：是 或 否。\n\n例子：\n问题：牛顿第一定律的内容是什么？\n是\n问题：牛顿是哪一年出版《自然哲学的数学原理》的？\n是\n问题：课本里那台洗衣机的脱水转速是多少？\n是\n问题：今天天气怎么样？\n否\n问题：∫x²dx 等于多少？\n否\n问题：帮我订一张明天去北京的高铁票。\n否\n问题：什么是 SN2 反应机理？\n否\n问题：拉格朗日中值定理的内容是什么？\n否\n\n问题：';
  const REFUSAL_ANSWER = '这个问题课本里没有，我答不了课本外的事';
  let refusedOffTopic = false;
  if (!imageUrl && !isSmallTalk(question.trim()) && !isNewsQuestion(question.trim())) {
    try {
      const builtin = getBuiltinLine();
      if (builtin.apiKey) {
        const { answer: gateAnswer } = await ask({
          model: builtin.provider,
          question: GATE_PROMPT + question.trim(),
          aiKey: builtin.apiKey,
          endpoint: builtin.endpoint,
          modelName: builtin.model,
          fallbackToWorkers: false,
          temperature: 0,
        });
        const g = String(gateAnswer || '').trim();
        if (/^否/.test(g) || /^不是/.test(g) || /^不能/.test(g) || /^不可以/.test(g)) refusedOffTopic = true;
      }
    } catch (e) {
      console.warn('[relevance] 相关性关卡调用失败，放行：', e.message);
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
      sendEvent('done', { answer: REFUSAL_ANSWER, thinkSeconds, conversationId: cid, model: effModel, fallback: false, webSearched: false, searchError: null, kbUsed: false, kbRefs: [] });
      return res.end();
    }
    return res.json({ answer: REFUSAL_ANSWER, thinkSeconds, conversationId: cid, model: effModel, fallback: false, webSearched: false, searchError: null, kbUsed: false, kbRefs: [] });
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
  let finalQuestion = question.trim();
  if (doKb) {
    try {
      const { searchKbContext, buildRetrievalQuery } = require('./kb');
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
      // 检索先干净查、上文只作兜底（2026-12-10 验收根因修法）：以前 retrievalQuery
      // 直接拼上最近两条用户问题，中文提问几乎都 ≤12 字、几乎每道都被污染
      // （demand 音标查出化学/数学引用、硫酸钡与元素周期表拿到同一套引用）。
      // 现在先用原题查一次；只有查不到（无 refs 且无 faq）或头名距离很弱
      // （top-1 distance > 0.55）时，才拼上文重查一次——真正的指代追问
      // （M2 第二轮"那它的表示方法有哪些"）靠兜底找回主题。重查失败时
      // 保留干净查的结果，不把整轮拖垮。回答用的仍是原始问题。
      let kbResult = await searchKbContext(retrievalText, 5, profileId);
      const cleanWeak = !kbResult.faq && (!kbResult.context ||
        (kbResult.topDistance != null && kbResult.topDistance > 0.55));
      if (cleanWeak) {
        const retryQuery = buildRetrievalQuery(retrievalText, historyMsgs);
        if (retryQuery !== retrievalText) {
          try {
            const retry = await searchKbContext(retryQuery, 5, profileId);
            if (retry.faq || retry.context) kbResult = retry;
          } catch (e) {
            console.warn('[rag] 上文兜底重查失败，保留干净查结果：', e.message);
          }
        }
      }
      const { context, refs, faq } = kbResult;
      if (faq || context) {
        kbUsed = true;
        kbRefs = refs;
        finalQuestion = buildFinalQuestion(question.trim(), faq, context);
      }
    } catch (e) {
      console.warn('[rag] 检索失败，降级为普通问答：', e.message);
    }
  }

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
        onToken: (t) => sendEvent('token', { text: t }),
        onStatus: (t) => sendEvent('status', { text: t }),
        onPartial: (t) => sendEvent('partial', { text: t }),
      });
      const cid = await saveTurn(profileId, conversationId, question, answer, kbRefs);
      if (!cid) {
        sendEvent('error', { message: '对话不存在' });
        return res.end();
      }
      // 额度超限（路由定的）优先于 providers 的搜索错误
      const searchError = routeSearchError || providerSearchError || null;
      sendEvent('done', { answer, thinkSeconds, conversationId: cid, model: fallback ? 'workers' : effModel, fallback: !!fallback, webSearched: !!webSearched, searchError, kbUsed, kbRefs });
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
    // 多轮对话：最近 N 条历史消息（前端已截取最多 8 条）
    historyMsgs: Array.isArray(historyMsgs) ? historyMsgs : [],
  });

  // 问答自动存档（与流式分支同一份逻辑）
  const cid = await saveTurn(profileId, conversationId, question, answer, kbRefs);
  if (!cid) return res.status(404).json({ error: '对话不存在' });

  // 额度超限（路由定的）优先于 providers 的搜索错误
  const searchError = routeSearchError || providerSearchError || null;
  res.json({ answer, thinkSeconds, conversationId: cid, model: fallback ? 'workers' : effModel, fallback: !!fallback, webSearched: !!webSearched, searchError, kbUsed, kbRefs });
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
module.exports._test = { buildFinalQuestion };
