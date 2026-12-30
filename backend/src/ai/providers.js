// ============================================================================
// AI Provider 抽象层：所有跟大模型打交道的地方都走 ask() 这一个入口。
// 上层路由不用管是 DeepSeek、Gemini 还是本地 Ollama，参数格式永远一样。
//
// ask({ model, question, imageUrl, deepThink, aiKey, endpoint, modelName})
// model: 'deepseek' | 'gemini' | 'openai' | 'custom'
// aiKey: 调用方（ai.js 路由层）解析好的有效 Key——用户填了当前线路的 Key 就走
//   用户线路，没填就兜底走内置供应商的线路；这里不再直接读环境变量 AI_API_KEY。
//   搜索另有自己的 Key（searchKey + searchProvider），绝不用问答的 Key 去搜。
// endpoint: 只有 model=custom 时用（从 settings 表的 aiEndpoint 取）
// 返回：{ answer, thinkSeconds, webSearched, searchError }
// ============================================================================

// 超时：AI 问答 60 秒、联网搜索 15 秒。注意：431171c 删演示时误删过这两行，
// 导致之后所有 ask 都报 FETCH_TIMEOUT_MS 未定义、线上问答全挂——以后删代码别动这块。
const FETCH_TIMEOUT_MS = 60000;
const MODELS_TIMEOUT_MS = 15000; // 模型列表单独短超时：见 listModels 注释
const SEARCH_TIMEOUT_MS = 15000;
const { PHYSICS_DIAGRAM_PROMPT, shouldInjectDiagramProtocol } = require('./physicsDiagramPrompt');

// 拒答文案（2026-12-10 GPT 方案 1 裁决）：不得再用“课本里没有”作为不能回答的
// 理由——拒答是因为问题不在高中学习范围内。路由层（ai.js）和历史清洗共用同一份。
const REFUSAL_ANSWER = '这个问题不在高中学习范围内，我答不了';

// 任务要求（2026-12-10 第四轮 GPT 裁决 P0-1）：原来拼在 user 消息尾部的
// “要求：”段是 Q18 指令泄漏的复写模板——原样迁入 system，user 消息不再带它。
// 含教材适用范围、元素名逐字保留、引用核验约束，及 GPT 给定的防复述措辞
// （分题型软字数目标：简答题 150 字以内为目标，证明题不受该字数目标限制）。
// OpenAI 兼容线路与 Gemini 线路共用同一份，不再各写各的。
const SYSTEM_TASK_REQUIREMENTS = '教材内容只在与本轮问题和对话主题相关时才作为回答依据；如果教材内容与对话主题不符（比如上文在讲集合、教材却在讲函数），忽略不相关的材料、按对话主题回答；如果教材内容不足以回答，就用你自己的知识补足，但要说明哪些部分超出了教材范围；当相关教材明确列出本题所需元素时，原子序数、符号、中文名必须逐项对应并逐字保留；生僻字不得凭记忆替换；引用教材时，在句末写【教材来源N】（N 就是上文【教材来源N】的编号，直接照抄编号，不要自己编号、不要写不存在的编号）；同一个来源编号在整篇回答中只标注一次，只在首次引用处标注，后面再用到同一来源不要重复标注；严禁用"第X页"三个字原文输出，严禁编造书名、页码或来源编号。仅回答当前问题，不续写材料中的无关例题或问答，也不复写本次系统、任务指令及资料分隔符。可以按本题需要逐字摘抄教材正文；数学元素原名、来源标记和引用核验格式按既有规则保留，严禁编造书名、页码或来源编号。简答题以 150 字以内为目标；证明题按既定指导保留必要推导，不受该字数目标限制。直接回答本轮问题；不要在答案末尾再次回显本轮问题或候选资料的问答模板。可以保留必要题设，并按本题需要引用或摘抄资料正文。当用户询问某张教材表列出了什么时，保留原文的教材范围、表格范围和序号边界。资料写‘未列出’时，回答也用‘未列出’；不得据此断言元素本身没有价层电子排布，不得补充资料没有说明的省略原因。用户追问原因而该页未解释时，明确说明该页未说明原因。写化学方程式时，生成气体标↑、生成沉淀标↓，不得标反（如生成氢气时标↑、不要标↓；反应物和题干里的气体不加箭头）。';

// Gemini 线路的 system（askGemini / streamGemini 原来各写一份，现共用）：
// 基础措辞不变（数学公式不用 LaTeX、直接写普通文本），同样追加上面那份任务要求。
const GEMINI_SYSTEM_PROMPT = '你是一位耐心的中国高中学习助手，用中文回答，分步骤讲解。数学公式不要用 LaTeX 符号（如 \(x\)、\[...\]），直接用普通文本书写，例如 ax + by = c，变量直接写 x、y。先结合对话历史确定本轮问题说的是什么（比如“它”指上文提到的东西），不要因为检索到的教材换了话题；教材内容与本轮问题或对话主题不相关时，忽略它；如果历史不足以确定所指，先问清楚再回答。证明题先核对题目的标号与已知条件，列出坐标或几何关系，再独立验证结论；不要把待证的结论当作已知来用，不要循环论证。' + SYSTEM_TASK_REQUIREMENTS;

// 本次注入的指令长句（第四轮 GPT 裁决 P0-3 输出端守卫＋P2 历史卫生）：
// 答案里逐字出现其中任何一句，即判定为复写本次指令。只认长句原文，
// 不凭“要求”“用户问题”或合法来源标记（如【教材来源N】）判错。
const INJECTED_INSTRUCTION_SENTENCES = [
  '教材内容只在与本轮问题和对话主题相关时才作为回答依据',
  '忽略不相关的材料、按对话主题回答',
  '原子序数、符号、中文名必须逐项对应并逐字保留',
  '严禁用"第X页"三个字原文输出，严禁编造书名、页码或来源编号',
  '仅回答当前问题，不续写材料中的无关例题或问答',
  '也不复写本次系统、任务指令及资料分隔符',
  '不要自己编号、不要写不存在的编号',
  '同一个来源编号在整篇回答中只标注一次',
  '简答题以 150 字以内为目标',
  '写化学方程式时，生成气体标↑、生成沉淀标↓，不得标反',
  // 第五轮 C5 新增的完整指令长句同步纳入（system 精简句＋user 尾句）：
  // 模型逐字复写它们即判指令泄漏；不能改成凭“用户问题”等标签判异常。
  '直接回答本轮问题；不要在答案末尾再次回显本轮问题或候选资料的问答模板',
  '请直接作答，不回显上述问答模板',
  // 第六轮 A1：B 臂指令句同步纳入（拆成 3 句；默认 A 臂不启用，复写即判泄漏）。
  '若实际采用了本轮教材材料，即使相应答案只有一句话、一个公式或一个数字，也请在相应答案句或依据句末写\u3010\u6559\u6750\u6765\u6e90N\u3011',
  '只标注实际采用且支持该句的本轮来源编号，不要多写',
  '标记写在答案正文中，不要写在来源头行里',
  // 第六轮 B3：Q13 图片材料措辞同步纳入（条件式追加，复写即判泄漏）。
  '教材库中的图片描述文字不等于实际图片',
  '仅当模型实际收到对应图片内容时，才能声称看到了该图片',
  '只有描述文字时，应说明依据是教材图片描述',
  '问题未指明册、页或题号时，不得声称已确定用户所指',
  '找词时，只列能在所引矩阵中逐字定位、且符合该题题干要求的词',
  '不得把整行字母、词表范围标签当成单词',
  '无法核实时说明不确定',
  // 第六轮 B1：Q7 辅助提示词候选 B 同步纳入（复写即判泄漏）。
  '当用户询问某张教材表列出了什么时，保留原文的教材范围、表格范围和序号边界',
  '资料写‘未列出’时，回答也用‘未列出’',
  '不得据此断言元素本身没有价层电子排布，不得补充资料没有说明的省略原因',
  '用户追问原因而该页未解释时，明确说明该页未说明原因',
];
// 生成异常文案：备用线也失败时，前后端统一显示这一句，不存档、不进历史。
const ABNORMAL_ANSWER_MESSAGE = '本次回答生成异常，请重试';
// 第九轮点 5：异常须带机器可读原因（reason），调用方据此分流——
// length 截断与指令泄漏／资料头倾倒／空回答是不同失效模式，不能只看统一的
// abnormal_answer 字符串。reason 只用于内部分流，不改变对外文案与 code。
// 额度用完文案（2026-12-11 备用链路拆掉后新增）：主线路报额度类错误时直接明说，
// 不再悄悄切备用。两句按线路分：内置线路（站主 Key）用完 → 让用户填自己的 Key；
// 用户自填 Key 的线路用完 → 让用户查自己 Key 的余额。前端就地显示、不重问、不存档，
// 与 ABNORMAL_ANSWER_MESSAGE 同款处理（见 frontend/src/api.ts）。
const BUILTIN_QUOTA_MESSAGE = '内置额度已用完，在设置里填自己的 Key 就可以继续提问';
const USER_QUOTA_MESSAGE = '你的 Key 额度已用完，请检查 Key 的余额或换一个 Key';
// 额度类错误判定（纯函数，可单测）：只认上游回包里的额度信号——402、或正文含
// 余额/额度/quota/insufficient 字样。401 不算（多半是 Key 错，不是额度用完）。
// 判定顺序（2026-12-11 GPT 审稿第 1 项）：明确计费码最先判——429 正文是泛化的
// "Too Many Requests"、code=insufficient_quota 时也是额度耗尽，不能被限流词
// 先排除掉；Gemini 每分钟配额（error.details 的 quotaId 含 PerMinute）是速率
// 限制不是额度耗尽，正文同样是泛化的 "You exceeded your current quota…"，
// 靠 details 区分。429 正文讲速率（每分钟请求数、RPM/TPM、rate limit）是
// 限流，不算额度用完——哪怕写了 "Quota exceeded: requests per minute"。
// 词序两种都认："quota exceeded" 与 "exceeded … quota"。
// providerError 把 status/providerCode/quotaIds 挂在错误对象上；没有字段时
// （旧调用方、测试桩）回落到 message 解析。
function isQuotaExhaustedError(err) {
  if (!err) return false;
  const m = String(err.message || '');
  const code = String(err.providerCode || '');
  if (/insufficient[_ ]quota|insufficient[_ ]balance/i.test(code) || /code=insufficient[_ ](quota|balance)/i.test(m)) return true;
  if (Array.isArray(err.quotaIds) && err.quotaIds.some((id) => /perminute/i.test(id))) return false;
  const status = err.status ?? Number((m.match(/请求失败：(\d{3})/) || [])[1]);
  if (status === 402) return true;
  if (status === 429 && /per minute|per-minute|\brpm\b|\btpm\b|rate limit|too many requests|请求过于频繁|请求次数过多/i.test(m)) return false;
  return /余额不足|余额耗尽|额度不足|额度已用完|insufficient[_ ]balance|insufficient[_ ]quota|quota[_ ]exceeded|exceeded.{0,24}quota|out of quota/i.test(m);
}
function abnormalAnswerError(reason) {
  const err = new Error(ABNORMAL_ANSWER_MESSAGE);
  err.code = 'abnormal_answer';
  if (reason) err.reason = reason;
  return err;
}
// 主线路重试（2026-12-11 用户令“等一会再让智谱答”）：主模型一时答不上来时
// 等一会再试一次，不要切备用模型。只重试一时性失败；额度、截断不重试。
// 总共最多试 2 次（初次＋重试 1 次，同错最多试两次的老规矩）；两次都不行再
// 按拆除分支现有设计报异常／额度文案。Workers 保持断开，一次也不请求。
// 退避：供应商给了 Retry-After 就按提示等，没给就固定 2 秒。
// 总预算（2026-12-11 GPT 审稿第 3 项）：两次尝试＋退避共享一个共同 deadline
// （默认从路由开始计时 115 秒，早于前端 120 秒总超时；每次尝试的超时取
// min(单次上限, 剩余预算)）。不共享的话流式两次各 120 秒会拖到 242 秒，
// 前端先超时还会回落整段 ask() 再发一次，绕过“一次提问最多试两次”。
// 预算耗尽直接按生成异常返回；等待超过剩余预算也结束，不再重试。
const MAINLINE_RETRY_CONFIG = { maxAttempts: 2, delayMs: 2000, totalBudgetMs: 115000 };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
// 一时性失败判定（纯函数，可单测）。顺序（2026-12-11 GPT 审稿第 1 项）：
// 校验错／主动取消／额度 → 已知 HTTP 状态 → 错误码链 → 有限文本兜底。
// 额度没了等几秒也没用，不重试；生成异常／契约错是校验结论不是上游失败。
const NETWORK_ERROR_CODES = new Set(['EAI_AGAIN', 'ECONNRESET', 'ECONNREFUSED', 'ETIMEDOUT', 'UND_ERR_SOCKET', 'UND_ERR_CONNECT_TIMEOUT', 'UND_ERR_HEADERS_TIMEOUT', 'UND_ERR_BODY_TIMEOUT']);
const CERT_ERROR_CODES = new Set(['CERT_HAS_EXPIRED', 'CERT_NOT_YET_VALID', 'DEPTH_ZERO_SELF_SIGNED_CERT', 'SELF_SIGNED_CERT_IN_CHAIN', 'UNABLE_TO_VERIFY_LEAF_SIGNATURE', 'ERR_TLS_CERT_ALTNAME_INVALID']);
function isTransientProviderError(err) {
  if (!err) return false;
  if (err.code === 'abnormal_answer' || err.code === 'validate_contract') return false;
  if (err.name === 'AbortError') return false; // 主动取消不再重试（超时是 TimeoutError，见下）
  if (isQuotaExhaustedError(err)) return false;
  const m = String(err.message || '');
  const status = err.status ?? Number((m.match(/请求失败：(\d{3})/) || [])[1]);
  if (Number.isFinite(status) && status > 0) {
    // 已知 HTTP 状态先判：408/429/5xx 可重试；其余（401/403/400…）是永久错，
    // 不再落到网络词兜底（401 正文含 "network error" 不是网络抖动）。
    return status === 408 || status === 429 || status >= 500;
  }
  const codes = [err.code, err.cause && err.cause.code].filter((c) => typeof c === 'string');
  if (codes.some((c) => CERT_ERROR_CODES.has(c))) return false; // 证书过期等永久配置错
  if (codes.some((c) => NETWORK_ERROR_CODES.has(c))) return true;
  if (err.name === 'TimeoutError') return true;
  // 文本兜底只认明确的网络形态；ENOTFOUND 不在内——错误域名也会报它，
  // 单独出现证明不了是抖动（DNS 临时失败是 EAI_AGAIN，上面已认）。
  return /fetch failed|socket hang up|network error|The operation was aborted/i.test(m);
}
// attemptFn(timeoutMs)：单次尝试，超时由调用方按剩余预算算好传进来。
async function callMainLineWithRetry(attemptFn, { deadlineAt, attemptCapMs } = {}) {
  const budgetEnd = deadlineAt ?? (Date.now() + MAINLINE_RETRY_CONFIG.totalBudgetMs);
  const cap = attemptCapMs ?? FETCH_TIMEOUT_MS;
  for (let attempt = 1; attempt <= MAINLINE_RETRY_CONFIG.maxAttempts; attempt++) {
    const remaining = budgetEnd - Date.now();
    if (remaining <= 0) throw abnormalAnswerError(); // 总预算耗尽：按生成异常返回
    const budgetCapped = remaining < cap; // 这次尝试的超时被总预算封顶
    try {
      return await attemptFn(Math.min(cap, remaining));
    } catch (err) {
      if (budgetCapped && err && err.name === 'TimeoutError') throw abnormalAnswerError();
      if (attempt >= MAINLINE_RETRY_CONFIG.maxAttempts || !isTransientProviderError(err)) throw err;
      const waitMs = err.retryAfterMs ?? MAINLINE_RETRY_CONFIG.delayMs;
      if (Date.now() + waitMs >= budgetEnd) throw abnormalAnswerError(); // 等待超过剩余预算就结束
      console.error(`[mainline-retry] 主线路一时性失败（第 ${attempt} 次），${waitMs}ms 后重试：`, err && err.message ? err.message : err);
      await sleep(waitMs);
    }
  }
}
// 输出端复写判定（纯函数，可单测）：finish_reason=length，或答案逐字复写了
// 本次注入的指令长句，判本次生成异常。空白去重后比对，模型中途换行不断句。
function isAbnormalAnswer(answer, finishReason) {
  if (finishReason === 'length') return true;
  const norm = String(answer || '').replace(/\s+/g, '');
  if (!norm) return false;
  return INJECTED_INSTRUCTION_SENTENCES.some((s) => norm.includes(s.replace(/\s+/g, '')));
}

// 只追加图示协议，不改变各线路原有的正文公式要求。inject=false 时不追加——
// 2026-12-10 GPT 方案 5 裁决：非物理题根本不注入协议（代码层分流），不确定默认无图。
function withPhysicsDiagrams(body, inject = true) {
  if (!inject) return body;
  if (body.messages) body.messages[0].content += PHYSICS_DIAGRAM_PROMPT;
  else body.systemInstruction.parts[0].text += PHYSICS_DIAGRAM_PROMPT;
  return body;
}

async function sanitizeDiagramAnswer(answer) {
  const { sanitizePhysicsDiagrams } = await import('../../../shared/physicsDiagram.mjs');
  return sanitizePhysicsDiagrams(answer);
}

// ---------- 真实供应商 ----------

// 多轮对话：历史只收 user/assistant 两类角色、内容只留字符串，最多 8 条
// （前端已截过，后端再卡一次，防坏数据进请求体）。路由传来的 historyMsgs
// 以前在 ask()/askStream() 入口就被丢掉了，多轮追问模型看不到上文（GPT 审查 M2）。
// 有效正文判定（同步纯函数，2026-12-10 GPT 方案 3 裁决）：按最终展示流程检查——
// 排除图示协议碎片、纯分隔行、只剩引用的内容；公式、数值、代码、结构化 JSON
// 都算正文，不能把所有 JSON 一概判空（结构化新闻先渲染再判断，见 ask/askStream）。
function hasProseText(text) {
  const cleaned = String(text || '')
    .replace(/【教材来源\d+(?:[–—-]\d+)?】/g, '')
    .replace(/（(?:参考|见)：[^）]*）/g, '')
    .replace(/^ *(?:`{3,}|~{3,}).*$/gm, '');
  return cleaned.split('\n').some((line) => /[\p{L}\p{N}√∈∪∩≤≥≠±×÷→∫∑∏∂∞]/u.test(line));
}

// 历史清洗（2026-12-10 GPT 方案 8 裁决）：后端在发给模型前排除失败、系统拒答、
// 纯图示的 assistant 内容，并清除历史里的图示协议——历史里的错误答案、无关图示、
// 拒答会作为 assistant 消息再次送入模型，延续串题或复述。用户消息原样保留
// （保留必要用户主题和澄清上下文），不能只依赖前端筛选。
const DIAGRAM_FENCE_RE = /```physics-diagram[\s\S]*?```/g;
function sanitizeHistory(history) {
  if (!Array.isArray(history)) return [];
  return history
    .filter((m) => m && (m.role === 'user' || m.role === 'assistant') && typeof m.content === 'string')
    .slice(-8)
    .map((m) => {
      if (m.role !== 'assistant') return { role: m.role, content: m.content };
      const cleaned = m.content.replace(DIAGRAM_FENCE_RE, '');
      const t = cleaned.trim();
      if (!t || t === REFUSAL_ANSWER || t.startsWith(REFUSAL_ANSWER)) return null;
      // 第九轮点 5：找词 length 截断拒答同样不进历史（与 REFUSAL_ANSWER 同款处理，
      // 避免后续模型把旧拒答当作事实或继续复述）。
      if (t === WORD_FIND_REFUSAL || t.startsWith(WORD_FIND_REFUSAL)
        || t === WORD_FIND_REFUSAL_NO_IMAGE || t.startsWith(WORD_FIND_REFUSAL_NO_IMAGE)) return null;
      // 生成异常／额度提示不是答案：后端就地显示、不存档、不进历史（2026-12-11
      // GPT 审稿第 3 项）。前端也已在拼 historyMsgs 时排除，这里是后端兜底——
      // 历史里一旦混进这三句，下一轮模型会把它当成上轮答案接着编。
      if (t === ABNORMAL_ANSWER_MESSAGE || t === BUILTIN_QUOTA_MESSAGE || t === USER_QUOTA_MESSAGE) return null;
      if (!hasProseText(cleaned)) return null;
      // P2 历史卫生（2026-12-10 第四轮 GPT 裁决）：构造送模历史时排除命中
      // 已确认泄漏模板的 assistant 消息（逐字复写了本次注入的指令长句）；
      // 不凭“要求：”等普通词过滤，不批量改写历史存档。
      if (isAbnormalAnswer(cleaned, null)) return null;
      return { role: 'assistant', content: cleaned };
    })
    .filter(Boolean);
}

// 构造 OpenAI 兼容格式的请求体（DeepSeek / OpenAI / custom 的 /chat/completions 都用它）
// 有 imageUrl 时按各家的多模态（vision）格式把图塞进 messages
// history：排在系统消息之后、本轮问题之前，模型才能接上文
// diagrams：是否注入图示协议（默认 true；ask/askStream 按原问题算好传进来，
// 非物理题不注入，见 physicsDiagramPrompt.shouldInjectDiagramProtocol）
function openAICompatibleBody({ modelName, question, imageUrl, thinking, history, diagrams = true }) {
let userContent;
if (imageUrl) {
// OpenAI vision 格式：content 是数组，文字 + 图片混排
userContent = [
{ type: 'text', text: question},
{ type: 'image_url', image_url: { url: imageUrl}},
];
} else {
userContent = question;
}
return withPhysicsDiagrams({
model: modelName,
messages: [
{ role: 'system', content: '你是一位耐心的中国高中学习助手，用中文回答，分步骤讲解，语言通俗易懂。数学、物理、化学公式一律用 LaTeX 写（不用 \\(...\\) 或 \\[...\\] 包起来，直接写命令，如 \\frac、\\sqrt），前端会用 KaTeX 专业排版：分数写 \\frac{分子}{分母}，根号写 \\sqrt{被开方数}，上下标写 x_1、x^2、v_0、t^2。物理矢量写 \\vec{v}、\\vec{F}（画箭头）；物理单位用正体并在数值后留细空格，如 5\\,\\mathrm{m\\,s^{-1}}、2\\,\\mathrm{kg\\cdot m\\,s^{-2}}；化学式与反应方程式写 \\ce{H2O}、\\ce{2H2 + O2 -> 2H2O}。先结合对话历史确定本轮问题说的是什么（比如“它”指上文提到的东西），不要因为检索到的教材换了话题；教材内容与本轮问题或对话主题不相关时，忽略它；如果历史不足以确定所指，先问清楚再回答。证明题先核对题目的标号与已知条件，列出坐标或几何关系，再独立验证结论；不要把待证的结论当作已知来用，不要循环论证；向量相等要通过坐标相减或几何定义验证方向与大小。' + SYSTEM_TASK_REQUIREMENTS},
...sanitizeHistory(history),
{ role: 'user', content: userContent},
],
// thinking：DeepSeek/智谱的思考开关（enabled/disabled）；不传就不加这个字段
...(thinking ? { thinking: { type: thinking } } : {}),
}, diagrams);
}

// ---------- Workers AI（Cloudflare，站主自建备用模型） ----------
// 人话：站主自己在 Cloudflare 上搭的免费备用模型（llama-3.2-3b-instruct，
// 3B 小模型），挂在自己的域名 https://ai.kevinlin.us.ci/ 上，不用 Key、
// 每天 1 万 Neurons 免费额度。智谱（内置）挂了或额度用完时自动顶上来，
// 平时不用它；用户也可以在模型菜单里直接选它。
// 注意：它只能看文字、看不了图；带图的问题只把图片链接当文字备注传过去。
// 实测回包（2026-12-09，VM Chrome 直调）：
//   {response: {choices:[{message:{content:"…"}}], response:"…", model:"@cf/meta/llama-3.2-3b-instruct-v2", ...}}
// 外层 response 里既有 choices 又有平铺的 response 字符串；两种都认，
// 优先取平铺的 response（和 choices 里的内容是一样的）。
// 【备用链路已断开】2026-12-11 用户令“去掉 Workers AI 备用模型，以后要再接”。
// 断开点（只断调用链路，Worker、provider、配置都留着）：
//   1. ask() / askStream() 的 catch 不再请求 askWorkersAI（原 fallbackToWorkers
//      参数已改名为 isBuiltinLine，只用于额度提示选文案）。
//   2. 路由层 ai.js：model='workers' 会被重映射到内置线路（见 usedBuiltin 处注释）。
//   3. 前端 Assistant.tsx 的 MODELS 菜单去掉 'workers' 直选入口；“备用模型回答”
//      角标与 fallback 字段保留（恒为 false），再接时不用补。
// 再接时改回（小改动）：
//   1. ask()/askStream() catch 里恢复“主线路失败 → askWorkersAI → validateFinalAnswer”
//      （恢复前先确认 Workers 地址 WORKERS_AI_URL 仍有效）；恢复“仅内置线路
//      允许备用”的条件（原 fallbackToWorkers 语义：只有 isBuiltinLine=true 才切，
//      用户自填 Key 的线路失败直接抛错）；
//   2. ai.js 恢复 model='workers' 直选（去掉重映射）；注意路由里“没填 Key 就兜底
//      走内置线路”的分支（if (!effAiKey)）必须跳过 model='workers'——Workers 不用
//      Key，也不能被内置线路覆盖，否则直选会被悄悄换成内置智谱；
//   3. 前端 MODELS 加回 { v: 'workers', label: 'Workers AI' }，并去掉 getCurrentModel
//      里把存量 'workers' 按 'custom' 处理的重映射；
//   4. 流式恢复 prepareFallback：先清空已累计的答案、调 onReset 让前端清掉已推
//      的半截内容，再推备用答案（不调 onReset 会导致备用答案接在半截异常内容后面）；
//   5. 补测试：主线路失败 → fallback=true 且答案为备用答案；已推半截内容后切备用
//      时 onReset 被调且最终答案只有备用内容；
//   6. 验证：主线路 500 / 截断 / 额度用完三路都走一次备用，确认提示与角标恢复。
// Worker 本体：Cloudflare 账号 polesmini1，Worker 名 shiny-sun-e1f4，模型
// @cf/meta/llama-3.2-3b-instruct，地址 https://ai.kevinlin.us.ci/（workers.dev 全坏，
// 报 1101，只能用自定义域名）。askWorkersAI / parseWorkersAIResponse 未动。
const WORKERS_AI_URL = (process.env.WORKERS_AI_URL || 'https://ai.kevinlin.us.ci/').replace(/\/+$/, '') || 'https://ai.kevinlin.us.ci';
function parseWorkersAIResponse(data) {
  const r = data && data.response;
  if (!r) return '';
  if (typeof r === 'string') return r;
  if (typeof r.response === 'string' && r.response) return r.response;
  const c = r.choices?.[0]?.message?.content;
  if (typeof c === 'string' && c) return c;
  const t = r.choices?.[0]?.text;
  if (typeof t === 'string' && t) return t;
  return '';
}

async function askWorkersAI({ question, imageUrl, historyMsgs, diagrams = true, timeoutMs = FETCH_TIMEOUT_MS }) {
  // 系统提示与智谱/DeepSeek 线路同款（分步骤、中文、LaTeX 公式），直接复用
  // openAICompatibleBody 的 messages[0]（system 消息），不另写一份。
  const systemMsg = openAICompatibleBody({ question: '', modelName: '', diagrams }).messages[0];
  let q = question;
  if (imageUrl) q = `${question}\n（附带图片：${imageUrl}，请结合图片回答——注意你看不到图片内容，只能按文字描述作答）`;
  const res = await fetchWithSafeRedirects(WORKERS_AI_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ messages: [systemMsg, ...sanitizeHistory(historyMsgs), { role: 'user', content: q }] }),
    signal: AbortSignal.timeout(timeoutMs),
  });
  if (!res.ok) throw await providerError(res, 'Workers AI');
  const data = await res.json();
  const fr = data && data.response && typeof data.response === 'object'
    ? data.response.choices?.[0]?.finish_reason || null
    : null;
  return { text: parseWorkersAIResponse(data), finishReason: fr };
}

// DeepSeek：OpenAI 兼容接口
// 中文注释：DeepSeek 的 API 完全兼容 OpenAI 格式，直接调 /chat/completions
// 把供应商错误回包解析成一个带结构化字段的 Error（2026-12-11 GPT 审稿第 1、4 项）：
// message 格式不变（人话＋状态码＋code=…，旧判定与日志都靠它）；另保留 status、
// providerCode、quotaIds（Gemini error.details 的配额 ID，分每分钟/每日）、
// retryAfterMs（Retry-After 头的秒数/HTTP 日期，或 Gemini RetryInfo 的 retryDelay），
// 分类与退避直接读字段，不再只靠 message 猜。Key 只在请求头里，报错里不带。
async function providerError(res, name) {
  let detail = '';
  let code = '';
  const quotaIds = [];
  let retryAfterMs = null;
  try {
    const body = await res.json();
    detail = body?.error?.message || body?.message || body?.error || '';
    if (typeof detail !== 'string') detail = '';
    // 结构化错误码也保留（比如 OpenAI 把 insufficient_quota 只放 error.code，
    // 正文却是 "You exceeded your current quota"）：isQuotaExhaustedError 靠它认额度错。
    // code 不是字符串时丢弃（Gemini 的 code 是数字 429，状态码里已有）。
    code = body?.error?.code || '';
    if (typeof code !== 'string') code = '';
    const details = Array.isArray(body?.error?.details) ? body.error.details : [];
    for (const d of details) {
      for (const v of (Array.isArray(d?.violations) ? d.violations : [])) {
        if (typeof v?.quotaId === 'string') quotaIds.push(v.quotaId);
      }
      if (typeof d?.retryDelay === 'string') {
        const m = d.retryDelay.match(/^([\d.]+)s$/);
        if (m) retryAfterMs = Math.round(Number(m[1]) * 1000);
      }
    }
  } catch {}
  if (retryAfterMs == null && res.headers && typeof res.headers.get === 'function') {
    const ra = res.headers.get('retry-after');
    if (ra != null) {
      const secs = Number(ra);
      if (Number.isFinite(secs) && secs >= 0) retryAfterMs = Math.round(secs * 1000);
      else {
        const when = Date.parse(ra);
        if (Number.isFinite(when)) retryAfterMs = Math.max(0, when - Date.now());
      }
    }
  }
  const parts = [detail, code ? `code=${code}` : ''].filter(Boolean);
  const err = new Error(parts.length ? `${name}请求失败：${res.status}（${parts.join('；')}）` : `${name}请求失败：${res.status}`);
  err.status = res.status;
  err.providerCode = code;
  err.quotaIds = quotaIds;
  err.retryAfterMs = retryAfterMs;
  return err;
}

async function askDeepSeek({ question, imageUrl, aiKey, modelName, deepThink, historyMsgs, diagrams = true, timeoutMs = FETCH_TIMEOUT_MS }) {
// DeepSeek 现在只有 deepseek-flash / deepseek-v4-pro 两个模型（deepseek-chat 已退役）；
// flash 能看图，是默认选择。深度思考是请求参数：开就 enabled，关就 disabled
//（不填时服务端默认开着，开关关了就必须显式关掉，否则开关等于没用）。
const res = await fetchWithSafeRedirects('https://api.deepseek.com/chat/completions', {
method: 'POST',
headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${aiKey}`},
body: JSON.stringify(
openAICompatibleBody({ modelName: modelName || 'deepseek-flash', question, imageUrl, thinking: deepThink ? 'enabled' : 'disabled', history: historyMsgs, diagrams })
),
signal: AbortSignal.timeout(timeoutMs),
});
if (!res.ok) throw await providerError(res, 'DeepSeek');
const data = await res.json();
const choice = data.choices?.[0] || {};
return { text: choice.message?.content || '', finishReason: choice.finish_reason || null };
}

// OpenAI：官方接口
// 中文注释：和 DeepSeek 一样走 OpenAI 兼容的 /chat/completions，只是地址和模型名不同
async function askOpenAI({ question, imageUrl, aiKey, modelName, historyMsgs, diagrams = true, timeoutMs = FETCH_TIMEOUT_MS }) {
const res = await fetchWithSafeRedirects('https://api.openai.com/v1/chat/completions', {
method: 'POST',
headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${aiKey}`},
body: JSON.stringify(
openAICompatibleBody({ modelName: modelName || 'gpt-4o-mini', question, imageUrl, history: historyMsgs, diagrams })
),
signal: AbortSignal.timeout(timeoutMs),
});
if (!res.ok) throw await providerError(res, 'OpenAI');
const data = await res.json();
const choice = data.choices?.[0] || {};
return { text: choice.message?.content || '', finishReason: choice.finish_reason || null };
}

// Gemini：Google 的 generateContent 接口，格式和 OpenAI 不一样
// 中文注释：Gemini 不用 messages 数组，而是 contents/parts 结构；图用 inlineData 传 base64 或 fileData 传 URL
// Gemini 的 contents 要求：第一条必须是 user 角色，且 user/model 必须交替出现。
// 历史按 user→user、assistant→model 映射；开头的非 user 条目丢掉；连续同角色合并，避免 API 报错。
function geminiContents(history, currentParts) {
  const items = sanitizeHistory(history).map((m) => ({
    role: m.role === 'assistant' ? 'model' : 'user',
    parts: [{ text: m.content }],
  }));
  while (items.length && items[0].role !== 'user') items.shift();
  for (let i = items.length - 1; i > 0; i--) {
    if (items[i].role === items[i - 1].role) {
      items[i - 1].parts.push(...items[i].parts);
      items.splice(i, 1);
    }
  }
  if (items.length && items[items.length - 1].role === 'user') {
    items[items.length - 1].parts.push(...currentParts);
  } else {
    items.push({ role: 'user', parts: currentParts });
  }
  return items;
}

async function askGemini({ question, imageUrl, aiKey, modelName, historyMsgs, diagrams = true, timeoutMs = FETCH_TIMEOUT_MS }) {
const model = modelName || 'gemini-2.0-flash';
const parts = [{ text: question}];
if (imageUrl) {
// 如果是 http(s) 链接，用 fileData 直接引用；base64 则用 inlineData
if (/^https?:\/\//.test(imageUrl)) {
parts.push({ fileData: { mimeType: 'image/jpeg', fileUri: imageUrl}});
} else if (/^data:image\/(\w+);base64,/.test(imageUrl)) {
const m = imageUrl.match(/^data:image\/(\w+);base64,(.+)$/);
parts.push({ inlineData: { mimeType: `image/${m[1]}`, data: m[2]}});
} else {
parts.push({ text: `（附带图片：${imageUrl}，请结合图片回答）`});
}
}
const res = await fetchWithSafeRedirects(
`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent?key=${aiKey}`,
{
method: 'POST',
headers: { 'Content-Type': 'application/json'},
body: JSON.stringify(withPhysicsDiagrams({
systemInstruction: { parts: [{ text: GEMINI_SYSTEM_PROMPT }] },
contents: geminiContents(historyMsgs, parts),
}, diagrams)),
signal: AbortSignal.timeout(timeoutMs),
}
);
if (!res.ok) throw await providerError(res, 'Gemini');
const data = await res.json();
const cand = data.candidates?.[0] || {};
const text = (cand.content?.parts || []).map((p) => p.text || '').join('');
return { text, finishReason: cand.finishReason || null };
}

// SSRF 防护：自定义接口地址只允许 http/https，并拦掉内网/云元数据目标。
// 注意：localhost 与字面量回环（127.0.0.1、::1）同等放行——Ollama 本地模型的文档写明用途，
// 测试也明确祝福 127.0.0.1:11434；域名解析到内网仍照拦（防 DNS 重绑定），两者分开。
// 残留局限：发请求时若 DNS 被重绑定到内网（检查时解析是公网、请求时变内网），仍可能绕过；
// 302 跳转已修：问答 fetch 走 fetchWithSafeRedirects，每跳都重验目标，不再跟去内网（GPT 审查 M7）。
// 本应用威胁模型下（持号者本人填地址）可接受。
const net = require('net');
const dns = require('dns');
function isBlockedIp(ip) {
  if (!ip) return false;
  let v = String(ip).toLowerCase().split('%')[0]; // 去掉 IPv6 zone id
  // IPv4-mapped IPv6（如 ::ffff:192.168.1.1）按内嵌的 IPv4 判断
  const mapped = v.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/);
  if (mapped) v = mapped[1];
  if (net.isIP(v) === 4) {
    const [a, b] = v.split('.').map(Number);
    if (a === 0 || a === 10 || a === 127) return true;
    if (a === 100 && b >= 64 && b <= 127) return true; // CGNAT
    if (a === 169 && b === 254) return true; // 链路本地（含云元数据 169.254.169.254）
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 192 && b === 168) return true;
    return false;
  }
  if (net.isIP(v) === 6) {
    if (v === '::1' || v === '::') return true;
    if (v.startsWith('fe8') || v.startsWith('fe9') || v.startsWith('fea') || v.startsWith('feb')) return true; // fe80::/10
    if (v.startsWith('fc') || v.startsWith('fd')) return true; // ULA
    return false;
  }
  return false;
}
async function assertSafeEndpoint(endpoint) {
  let u;
  try { u = new URL(String(endpoint)); }
  catch { throw new Error('自定义接口地址写得不对，检查一下'); }
  if (u.protocol !== 'http:' && u.protocol !== 'https:') {
    throw new Error('自定义接口地址只支持 http/https');
  }
  const host = u.hostname.toLowerCase();
  if (host === 'localhost' || host === '127.0.0.1' || host === '::1') return; // Ollama 本地：localhost 与字面量回环同等放行
  // 云元数据主机名
  if (host === 'metadata.google.internal' || host === 'metadata.google' || host === 'instance-data-compute-internal') {
    throw new Error('自定义接口地址不合法');
  }
  // 字面量 IP：直接判网段（WHATWG URL 解析已把 0x7f.0.0.1、2130706433 这类变形 IP 归一化成标准点分形式）
  if (net.isIP(host)) {
    if (isBlockedIp(host)) throw new Error('自定义接口地址不合法');
    return;
  }
  // 域名：解析后逐个判（防域名指向内网）；解析失败直接拒绝，不让请求带着未知目标发出去
  let addrs;
  try {
    addrs = await dns.promises.lookup(host, { all: true });
  } catch (lookupErr) {
    const e = new Error('自定义接口地址解析失败，检查一下地址');
    e.cause = lookupErr; // 保留原始 DNS 错：EAI_AGAIN 是抖动可重试，ENOTFOUND 多半是地址写错
    throw e;
  }
  if (addrs.some((a) => isBlockedIp(a.address))) {
    throw new Error('自定义接口地址不合法');
  }
}

// ---------- 安全重定向：问答 fetch 不跟随未校验的跳转 ----------
// 自定义地址只在初始 URL 做过 assertSafeEndpoint；302 能把请求带去内网地址（GPT 审查 M7，
// 代码里原来的注释也承认这个局限）。手动跟跳转：每跳都用 assertSafeEndpoint 重验目标，
// 合法跳转（http→https 升级、CDN）照走，内网目标直接拦。
// 301/302/303 时 POST 转 GET 并丢请求体；307/308 方法与请求体原样重发；跨源删 Authorization。
const MAX_REDIRECTS = 5;
async function fetchWithSafeRedirects(url, opts = {}) {
  let currentUrl = String(url);
  let method = (opts.method || 'GET').toUpperCase();
  let headers = { ...(opts.headers || {}) };
  let body = opts.body;
  for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
    const res = await fetch(currentUrl, { method, headers, body, signal: opts.signal, redirect: 'manual' });
    const status = res.status ?? 200; // 测试桩可能不带 status，按 200（非跳转）处理
    if (status < 300 || status >= 400) return res;
    if (hop === MAX_REDIRECTS) throw new Error(`请求重定向次数过多（超过 ${MAX_REDIRECTS} 次）`);
    const location = res.headers && typeof res.headers.get === 'function' ? res.headers.get('location') : null;
    if (!location) throw new Error('重定向缺少目标地址');
    let nextUrl;
    try { nextUrl = new URL(location, currentUrl); } catch { throw new Error('重定向目标地址不合法'); }
    // 每跳重验：协议、DNS、IP 网段（内网/云元数据直接拦）
    await assertSafeEndpoint(nextUrl.href);
    if (nextUrl.origin !== new URL(currentUrl).origin) {
      delete headers.Authorization;
      delete headers.authorization;
    }
    if ((status === 301 || status === 302 || status === 303) && method === 'POST') {
      method = 'GET';
      body = undefined;
      delete headers['Content-Type'];
      delete headers['content-type'];
    }
    currentUrl = nextUrl.href;
  }
  throw new Error(`请求重定向次数过多（超过 ${MAX_REDIRECTS} 次）`);
}

// 根据用户填的自定义地址，拼出真正的请求 URL，并判断是 OpenAI 格式还是 Ollama 格式
// 规则（按契约）：
// - 以 /v1 结尾 → 拼上 /chat/completions（OpenAI 兼容服务）
// - 只有根地址（如 http://localhost:11434）→ 走 Ollama 的 /api/chat
// - 已经是完整端点 → 原样使用
async function resolveCustomEndpoint(endpoint) {
const e = String(endpoint || '').replace(/\/+$/, ''); // 去掉末尾多余的斜杠
if (!e) throw new Error('未配置自定义 AI 接口地址');
await assertSafeEndpoint(endpoint);
// OpenAI 标准（/v1 结尾）和智谱（/v4 结尾）：自动拼上 /chat/completions
// 用户填 https://open.bigmodel.cn/api/paas/v4 就行，不用自己拼
if (e.endsWith('/v1') || e.endsWith('/v4')) {
return { url: e + '/chat/completions', format: 'openai'};
}
let pathname = '/';
try {
pathname = new URL(e).pathname;
} catch {
// 地址写得不规范就按完整端点原样用，让请求自己报错
}
if (pathname === '/' || pathname === '') {
return { url: e + '/api/chat', format: 'ollama'}; // Ollama 根地址
}
return { url: e, format: 'openai'}; // 完整端点原样用，按 OpenAI 格式发
}

// Ollama 看图要 base64：data: 链接直接拆出来；http(s) 链接先校验再下载转码
// （只认公网地址，内网目标直接拦，跟自定义接口地址同一套规则）；失败返回 null，调用方退回文字备注。
async function loadOllamaImage(imageUrl) {
  const dataMatch = String(imageUrl || '').match(/^data:image\/\w+;base64,(.+)$/);
  if (dataMatch) return dataMatch[1];
  if (!/^https?:\/\//.test(String(imageUrl || ''))) return null;
  try {
    await assertSafeEndpoint(imageUrl);
    const res = await fetchWithSafeRedirects(imageUrl, { signal: AbortSignal.timeout(SEARCH_TIMEOUT_MS) });
    if (!res.ok) return null;
    const buf = Buffer.from(await res.arrayBuffer());
    if (!buf.length || buf.length > 10 * 1024 * 1024) return null; // 空图或超过 10MB 不传
    return buf.toString('base64');
  } catch {
    return null;
  }
}

// Ollama 的消息列表：历史 + 本轮问题；有图时挂 images（base64），没图可传就退回文字备注
async function ollamaMessages({ question, imageUrl, historyMsgs, diagrams = true }) {
  const message = { role: 'user', content: question };
  if (imageUrl) {
    const b64 = await loadOllamaImage(imageUrl);
    if (b64) message.images = [b64];
    else message.content = `${question}\n（附带图片：${imageUrl}，请结合图片回答）`;
  }
  return [openAICompatibleBody({ question: '', diagrams }).messages[0], ...sanitizeHistory(historyMsgs), message];
}

// Custom：用户自己填的接口（兼容 Ollama 本地模型）
// 中文注释：Ollama 的 /api/chat 和 OpenAI 的 /chat/completions 请求/响应格式不同，这里分别处理
async function askCustom({ question, imageUrl, aiKey, endpoint, modelName, deepThink, historyMsgs, diagrams = true, maxTokens, timeoutMs = FETCH_TIMEOUT_MS }) {
const { url, format} = await resolveCustomEndpoint(endpoint);
const headers = { 'Content-Type': 'application/json'};
if (aiKey) headers.Authorization = `Bearer ${aiKey}`; // Ollama 本地一般不需要 Key，有就带上
let body;
let res;
if (format === 'ollama') {
// Ollama 格式：{ model, messages, stream:false}，返回 message.content
body = { model: modelName || 'llama3', messages: await ollamaMessages({ question, imageUrl, historyMsgs, diagrams }), stream: false};
res = await fetchWithSafeRedirects(url, { method: 'POST', headers, body: JSON.stringify(body), signal: AbortSignal.timeout(timeoutMs)});
if (!res.ok) throw await providerError(res, '自定义接口');
const data = await res.json();
return { text: data.message?.content || '', finishReason: data.done_reason || null };
}
// OpenAI 兼容格式
// 深度思考 + 智谱线路：加 thinking 开关（glm-4v-flash 实测接受，会多给分步推理过程）；
// 其他自定义接口不加——不是每家都认这个字段
const openAiBody = openAICompatibleBody({ modelName: modelName || 'custom', question, imageUrl, history: historyMsgs, diagrams });
if (deepThink && String(endpoint || '').includes('bigmodel.cn')) openAiBody.thinking = { type: 'enabled' };
// 第九轮跟进修复（GPT 裁决）：内置 glm-4v-flash 显式输出上限 2048 tokens，
// 只在调用方传 maxTokens 时加（路由只对内置线路传）；不改共享构造器，
// 不影响其他供应商；Ollama 分支不走这里。
if (typeof maxTokens === 'number' && maxTokens > 0) openAiBody.max_tokens = maxTokens;
res = await fetchWithSafeRedirects(url, {
method: 'POST',
headers,
body: JSON.stringify(openAiBody),
signal: AbortSignal.timeout(timeoutMs),
});
if (!res.ok) throw await providerError(res, '自定义接口');
const data = await res.json();
const choice = data.choices?.[0] || {};
return { text: choice.message?.content || '', finishReason: choice.finish_reason || null };
}

// ---------- GPT 内置线路（Jarvis 公益站 Responses 接口） ----------
// 2026-12-18 用户改令：GPT 替换智谱成为默认主答模型。实测（2026-12-18，VM 直连）：
//  - 只支持 Responses 接口且必须 stream=true；/chat/completions 直接 404。
//  - gpt-6.1-sol 与 gpt-6-astra 可用，gpt-6.3-astra 暂停供应（恢复后改
//    GPT_MODEL 环境变量即可切换，不用改代码）。
//  - 带 instructions 时用我们的系统提示；不带会塞约 3456 tokens 的
//    Codex 系统提示（又贵又跑题），所以 instructions 必带。
//  - 图片输入两种格式都 502：带图问题路由层直接走智谱兜底，这里不接图。
//  - max_output_tokens 实测被上游忽略，不传；长度靠系统提示里的字数目标。
// Key 由路由层从服务端环境变量 GPT_API_KEY 解析后传进来（专用 Key、带
// 额度上限），只放请求头，报错/日志绝不带 Key（providerError 同款）。
const GPT_RESPONSES_URL = 'https://jarvisai.to/v1/responses';
function gptResponsesBody({ modelName, question, historyMsgs, diagrams = true }) {
  // 系统提示与智谱/DeepSeek 线路同款（分步骤、中文、LaTeX 公式、引用规则），
  // 直接复用 openAICompatibleBody 的 messages[0]，不另写一份（同 Workers 做法）。
  const systemMsg = openAICompatibleBody({ question: '', modelName: '', diagrams }).messages[0];
  return {
    model: modelName || 'gpt-6.1-sol',
    instructions: systemMsg.content,
    input: [
      ...sanitizeHistory(historyMsgs),
      { role: 'user', content: question },
    ],
    stream: true,
  };
}
// Responses 流事件里抠正文增量（纯函数，可单测）；推理增量不进正文。
function extractResponsesDelta(d) {
  return d && d.type === 'response.output_text.delta' ? (d.delta || '') : '';
}
async function streamGpt({ question, aiKey, modelName, historyMsgs, onToken, diagrams = true, timeoutMs = 120000 }) {
  const res = await fetchWithSafeRedirects(GPT_RESPONSES_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Accept: 'text/event-stream', Authorization: `Bearer ${aiKey}` },
    body: JSON.stringify(gptResponsesBody({ modelName, question, historyMsgs, diagrams })),
    signal: AbortSignal.timeout(timeoutMs),
  });
  if (!res.ok) throw await providerError(res, 'GPT');
  return pumpSseStream(res, extractResponsesDelta, onToken);
}
// 非流式入口：上游只接受流式，这里把流收完拼成整段返回（路由非流式分支用）。
async function askGpt({ question, aiKey, modelName, historyMsgs, diagrams = true, timeoutMs = FETCH_TIMEOUT_MS }) {
  let text = '';
  const finishReason = await streamGpt({
    question, aiKey, modelName, historyMsgs, diagrams, timeoutMs,
    onToken: (t) => { text += t; },
  });
  return { text, finishReason };
}

// ---------- 智谱联网搜索 ----------
// 独立接口（不走 /chat/completions）：POST https://open.bigmodel.cn/api/paas/v4/web_search
// 只在"custom 供应商 + 地址是智谱 + 用户打开开关"时调用；失败不抛错，上层降级为普通问答
async function zhipuWebSearch(query, apiKey, recency) {
const res = await fetchWithSafeRedirects('https://open.bigmodel.cn/api/paas/v4/web_search', {
method: 'POST',
headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${apiKey}`},
body: JSON.stringify({
search_engine: 'search_std', // 标准版：约 ¥0.01/次，以智谱控制台账单为准
search_query: query,
count: 5, // 只取 5 条：控制延迟和 prompt 长度
search_recency_filter: recency || 'noLimit',
}),
signal: AbortSignal.timeout(SEARCH_TIMEOUT_MS),
});
if (!res.ok) throw await searchProviderError(res, '联网搜索');
const data = await res.json();
const items = data.search_result || [];
return items.slice(0, 5).map((it) => ({
title: it.title || '',
content: String(it.content || '').slice(0, 500), // 单条截断，防 prompt 爆炸
link: it.link || '',
publish_date: normalizePublishDate(it.publish_date),
})).filter((it) => it.title || it.content);
}

// ---------- 多供应商联网搜索 ----------
// 人话：以前搜索只会走智谱一家；现在按"搜索 Key 是谁的"分发——用户自填的
// 智谱 Key 走智谱；内置 Key 按内置供应商走（智谱 / Gemini / OpenAI / DeepSeek）。
// 四家返回都统一成智谱的形状 { title, content, link, publish_date }，
// 下游拼 prompt、新闻结构化的代码不用改。
// 搜索词只发给对应的供应商；Key 只放请求头里，报错、日志里绝不带 Key。
// 失败分类：401/403 = Key 无效（code 'invalid_key'），其他一律 'failed'；
// 调用方按 Key 来源决定怎么提示：用户自填的无效才报 invalid_key，
// 内置的无效只报 failed（不能让用户以为是自己填的 Key 坏了），
// 而且绝不悄悄切到另一把 Key 重试（不能偷偷花站主的钱）。

// 搜索失败分类：401/403 = Key 无效，其他 4xx/5xx/超时一律算失败，不猜原因。
async function searchProviderError(res, name) {
  const err = await providerError(res, name);
  if (res.status === 401 || res.status === 403) err.code = 'invalid_key';
  else err.code = 'failed';
  return err;
}

// Gemini：Google Search grounding。模型自己决定搜不搜：没搜（回包里没有
// groundingMetadata）就当没搜到，不假装搜过。grounding 的正文是模型按搜索
// 结果写的摘要，附在第一条来源上，其余来源只带标题和链接。
async function searchWithGemini(question, apiKey, modelName) {
  const model = modelName || 'gemini-2.0-flash';
  const res = await fetchWithSafeRedirects(
    `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}:generateContent?key=${encodeURIComponent(apiKey)}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        contents: [{ parts: [{ text: `请用 Google 搜索查找最新信息来回答这个问题，并给出依据来源：${buildSearchQuery(question)}` }] }],
        tools: [{ google_search: {} }],
      }),
      signal: AbortSignal.timeout(SEARCH_TIMEOUT_MS),
    }
  );
  if (!res.ok) throw await searchProviderError(res, 'Gemini 搜索');
  const data = await res.json();
  const cand = data.candidates?.[0] || {};
  const text = (cand.content?.parts || []).map((p) => p.text || '').join('');
  const grounding = cand.groundingMetadata;
  if (!grounding) return { results: [], timeSensitive: isTimeSensitive(question) };
  const chunks = (grounding.groundingChunks || []).map((c) => c.web || null).filter(Boolean);
  const results = chunks.slice(0, 5).map((w) => ({
    title: w.title || '',
    content: '',
    link: w.uri || '',
    publish_date: '',
  })).filter((it) => it.title || it.link);
  if (results.length && text) results[0].content = String(text).slice(0, 500);
  if (!results.length && text) {
    results.push({ title: 'Gemini 联网搜索结果', content: String(text).slice(0, 500), link: '', publish_date: '' });
  }
  return { results, timeSensitive: isTimeSensitive(question) };
}

// OpenAI：Responses API 的 web_search 工具。回包里有 web_search_call 这一项
// 才算真搜了；message 里是带引用标注的正文，url_citation 注释放来源。
// 不强制 tool_choice：只靠提示词让模型去搜，避免字段不被接受时整个搜索 400。
async function searchWithOpenAI(question, apiKey, modelName) {
  const model = modelName || 'gpt-4o-mini';
  const res = await fetchWithSafeRedirects('https://api.openai.com/v1/responses', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${apiKey}` },
    body: JSON.stringify({
      model,
      input: `请联网搜索最新信息来回答这个问题，并给出依据来源：${buildSearchQuery(question)}`,
      tools: [{ type: 'web_search' }],
    }),
    signal: AbortSignal.timeout(SEARCH_TIMEOUT_MS),
  });
  if (!res.ok) throw await searchProviderError(res, 'OpenAI 搜索');
  const data = await res.json();
  const items = data.output || [];
  const searched = items.some((it) => it.type === 'web_search_call');
  const msg = items.find((it) => it.type === 'message');
  const text = (msg?.content || []).map((c) => c.text || '').join('');
  const annotations = (msg?.content || []).flatMap((c) => c.annotations || []).filter((a) => a.type === 'url_citation');
  if (!searched || !text) return { results: [], timeSensitive: isTimeSensitive(question) };
  const results = annotations.slice(0, 5).map((a) => ({
    title: a.title || '',
    content: '',
    link: a.url || '',
    publish_date: '',
  })).filter((it) => it.title || it.link);
  if (results.length) results[0].content = String(text).slice(0, 500);
  else results.push({ title: 'OpenAI 联网搜索结果', content: String(text).slice(0, 500), link: '', publish_date: '' });
  return { results, timeSensitive: isTimeSensitive(question) };
}

// DeepSeek：独立 Search API（POST /v1/tools/search，官方文档 2026-10-17 上线）。
// 注意 query 最多 128 字，超了直接 400，所以先截断；ori_question 也同样截断。
// 计费按成功次数（$0.75/千次），空结果不计费；401 = Key 无效，402 = 余额不足。
async function searchWithDeepSeek(question, apiKey) {
  const q = buildSearchQuery(question).slice(0, 128);
  const res = await fetchWithSafeRedirects('https://api.deepseek.com/v1/tools/search', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${apiKey}` },
    body: JSON.stringify({ query: q, count: 5, ori_question: String(question || '').slice(0, 128) }),
    signal: AbortSignal.timeout(SEARCH_TIMEOUT_MS),
  });
  if (!res.ok) throw await searchProviderError(res, 'DeepSeek 搜索');
  const data = await res.json();
  const items = data.results || [];
  return {
    results: items.slice(0, 5).map((it) => ({
      title: it.title || '',
      content: String(it.summary || it.snippet || '').slice(0, 500),
      link: it.url || '',
      publish_date: normalizePublishDate(it.date),
    })).filter((it) => it.title || it.content),
    timeSensitive: isTimeSensitive(question),
  };
}

// 同时进行的搜索上限 3 个：再多就直接报忙（code 'busy'），不排队等——
// 等会把问答拖慢，也避免重试把费用放大。一次问答只搜一次，不重试。
let activeSearches = 0;
const MAX_CONCURRENT_SEARCHES = 3;
async function runSearch(question, { searchProvider, searchKey, modelName }) {
  if (activeSearches >= MAX_CONCURRENT_SEARCHES) {
    const err = new Error('搜索正忙');
    err.code = 'busy';
    throw err;
  }
  activeSearches++;
  try {
    switch (searchProvider) {
      case 'gemini': return await searchWithGemini(question, searchKey, modelName);
      case 'openai': return await searchWithOpenAI(question, searchKey, modelName);
      case 'deepseek': return await searchWithDeepSeek(question, searchKey);
      case 'zhipu':
      default: return await searchForQuestion(question, searchKey);
    }
  } finally {
    activeSearches--;
  }
}

// 搜索结果的发布日期归一化（GPT 评审 2026-11-28）：智谱 publish_date 是 string，
// 不承诺一定是 YYYY-MM-DD（可能带时间、可能为空）。只认白名单：开头是
// YYYY-MM-DD 的取前 10 位；其他非空原样保留（不猜、不换算时区）；空的返回 ''，
// 拼块时显示"未注明"。注意发布日期 ≠ 事件发生日，模型照抄即可。
function normalizePublishDate(v) {
  const s = String(v || '').trim();
  if (!s) return '';
  const m = s.match(/^(\d{4}-\d{2}-\d{2})/);
  return m ? m[1] : s;
}

// 把搜索结果拼成 prompt 前缀：要求模型注明来源，提醒时效性以来源为准
function buildSearchBlock(results) {
const lines = results.map((r, i) => {
let s = `${i + 1}. ${r.title}`;
s += `\n   发布日期：${r.publish_date || '未注明'}`;
if (r.content) s += `\n   ${r.content}`;
if (r.link) s += `\n   来源：${r.link}`;
return s;
});
return `【联网搜索结果（今天是 ${todayZh()}，仅供参考，时效性信息请以来源为准，回答时请注明信息来源；上面每条结果的"发布日期"字段就是该来源网页的发布日期，该日期不代表其中新闻自身的发布日期或事件发生日期，不得混用；如果搜索结果与问题无关、过时或只是泛泛而谈，直接说明没搜到相关内容，不要编造通用建议）】\n`
+ lines.join('\n')
+ '\n\n【用户问题】\n';
}

// 时效问题（新闻类）的回答要求：只在用户问题之后追加（GPT 评审 2026-11-28）。
// 教训：日期规则只放搜索块头部会被小模型无视——实测 36 条新闻 0 条带日期，
// 还附带重复、只有标题的条目、序号全是"1."、开头误称"对话历史"。
// 改法：头部只留短规则，完整要求放问题之后（离答案最近）；固定模板＋项目符号
// （规避编号问题）；每条必须带"来源发布"日期＋来源标题，不得把来源发布日期
// 说成事件发生日期；上限 10 条（不用 GPT 建议的 5 条：上次"10 条真新闻"是用户
// 认可的好答案，36 条才是要治的毛病）。
// 第三轮（2026-11-28）：模型跟了日期格式却无视"最多10条"（给了28条），条数一超
// 就截断、摘要也被挤掉；改法：每个来源最多取2条（5个来源正好10条），跨来源同一
// 事件只列一次——给模型一个机械分配，比"最多10条"好执行。
// 注意：只在时效问题追加；普通知识问题不加，别把"列出新闻"套到非新闻问题上。
const NEWS_OUTPUT_RULES = `\n\n【回答要求】\n请只依据上述联网搜索结果回答用户问题，直接列出最多10条不重复的新闻（每个来源最多取2条，5个来源正好10条），不写开场或结语。允许从同一合集提取多条，但每条必须对应所给内容中明确、独立的新闻事实；不得补充未提供的事实，不得将同一事件重复列出——不同来源里同一事件只列一次，留措辞最全的那个。每条固定格式为：\n- 【来源发布：日期】标题：一至两句事实摘要。（来源：对应来源标题）\n将格式中的"日期"替换为对应来源"发布日期"字段的原值；字段为"未注明"时，写"日期未注明"。每条都必须保留日期标注和来源，不得把来源发布日期称为事件发生日期。摘要只能复述所给内容支持的事实；信息不足时减少条数，不凑数，不输出只有标题的条目。\n`;

// ---------- 新闻结构化（用户 2026-11-28 拍板） ----------
// 背景：自由文本提示词调了三轮，条数/摘要/去重总有一项不听话（36 条 0 日期 →
// 28 条全带日期但重复截断 → 18 条格式全对但超 10 条、0 摘要），小模型一次吞不下
// 这么多约束。改成模型只出 JSON，后端校验、去重、限量、渲染成 Markdown，格式和
// 条数由后端保证，不靠模型自觉。用户原话：日期只放最前面一次，每条有时间就放
// 时间，来源别丢。
// 新闻类才走 JSON：光含"新闻"不够（"新闻联播是什么"是定义问题），须同时有时效词；
// "早报/简报"本身就是当日新闻，直接算；"今天发生了什么/有什么大事"这类没写"新闻"
// 二字、但明显是要当日要闻的，也算（GPT 评审 2026-11-28 指出原正则会漏）。
function isNewsQuestion(q) {
  const s = q || '';
  if (/早报|简报/.test(s)) return true;
  if (/(新闻|资讯|头条|热点)/.test(s) && /(今日|今天|最新|最近|昨晚|今早|今年|本周|本月|每日)/.test(s)) return true;
  return /(今天|今日).*(发生|大事|事件|要闻)/.test(s);
}
function todayISO() {
  return new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Shanghai' });
}
const NEWS_JSON_RULES = `\n\n【回答格式】\n只输出一个 JSON 对象，不要写任何其他文字（不要开场、不要结语、不要 Markdown 代码围栏外的文字）。格式如下：\n{"items": [{"title": "新闻标题", "time": "HH:MM 或空字符串", "summary": "一至两句事实摘要", "source": "来源标题", "date": "YYYY-MM-DD 或空字符串"}]}\n规则：\n- 最多 10 条，至少 5 条（内容实在不足时可以少，但不要只出 1–2 条就收尾）；每个来源最多取 2 条；不同来源里同一事件只列一次。\n- date 必须是该条来源"发布日期"字段的原值；没有日期的写 ""。\n- time 只有来源内容里明确写了具体时间时才填，照抄来源内容里的时间写法（如"08:30"、"上午9点"）；没有就不填（""），严禁编造。\n- source 必须逐字复制对应搜索结果的 title，不得改写或自拟来源名称。\n- summary 必须是一至两句独立摘要，只能复述来源内容支持的事实；内容不足以形成可靠摘要时不要输出该条。\n- 每条必须对应所给内容中明确、独立的新闻事实，不得补充未提供的事实。\n- 字符串里的双引号、反斜杠、换行必须用合法 JSON 转义；所有字段都是字符串，不要加未定义字段。\n`;
// 标题比对用的归一化：去空白标点、转小写（中英文标题都能比）
function normKey(s) {
  return String(s || '').replace(/[\s\p{P}]/gu, '').toLowerCase();
}
// 时间是否在来源内容里出现过（防模型编时间）：原文照抄优先；"08:30" 与
// "8:30"、"上午9点" 与 "9点" 这类写法差异放宽到数字比对
function timeInContent(time, content) {
  const t = String(time || '').trim();
  if (!t) return false;
  const c = String(content || '');
  if (c.includes(t)) return true;
  const digits = t.replace(/\D/g, '');
  if (digits.length >= 2 && c.replace(/\D/g, '').includes(digits)) return true;
  const hm = t.match(/(\d{1,2})点/);
  if (hm && c.includes(`${Number(hm[1])}点`)) return true;
  return false;
}
// 标题/摘要去不成对的引号：模型照抄来源内容时会带进不成对的引号
// （实测"国常会稳市”提振A股"多了一个右引号），成对的保留
const QUOTE_PAIRS = [['“', '”'], ['‘', '’'], ['「', '」'], ['『', '』'], ['《', '》'], ['"', '"']];
function stripUnbalancedQuotes(s) {
  let text = String(s || '');
  for (const [open, close] of QUOTE_PAIRS) {
    if (open === close) {
      // 对称引号（"）：奇数个就去掉最后一个
      if ((text.split(open).length - 1) % 2 === 1) {
        const i = text.lastIndexOf(open);
        text = text.slice(0, i) + text.slice(i + 1);
      }
      continue;
    }
    for (let guard = 0; guard < 5; guard++) {
      const opens = text.split(open).length - 1;
      const closes = text.split(close).length - 1;
      if (opens === closes) break;
      const ch = opens > closes ? open : close;
      const i = text.lastIndexOf(ch);
      if (i < 0) break;
      text = text.slice(0, i) + text.slice(i + 1);
    }
  }
  return text;
}
// 剥掉回答末尾连续的分隔行：模型偶发答完后反复输出 ---（2026-11-28 实测
// 一条回答后跟了 569 行 ---，存库原文里就是这样）。只剥末尾连续的一串
// （中间可隔空行），中间的分隔行、单个分隔行都不动；正文原样保留。
// 提示词里各段之间就用 --- 分隔，模型顺着提示词结构复读分隔符是成因之一。
function stripTrailingSeparators(s) {
  const lines = String(s || '').split('\n');
  let end = lines.length;
  while (end > 0) {
    const t = lines[end - 1].trim();
    if (t === '' || /^(---+|\*\*\*+|___+)$/.test(t)) end -= 1;
    else break;
  }
  return lines.slice(0, end).join('\n');
}
// 模型原文（JSON）＋搜索结果 → 渲染好的 Markdown。
// 校验：source 必须在搜索结果里找得到（对不上就丢条，防编造）；date 以来源的
// publish_date 为准（模型写错就纠正，没写就补上）；time 不在来源内容里就去掉；
// 标题去重；超 10 条截断。解析失败或校验后无条目时原样返回模型原文（降级，不 500）。
// 渲染：首行放一次今天日期；每条"标题（时间，来源：《X》）：摘要"，没有 time
// 就不写 time 位，没有 summary 就不写冒号；只有 date 与今天不同才在括号里加该条
// 日期（平日日期只放最前面一次）。
// 拆成三段供流式逐条渲染共用：解析（parseNewsJson）→ 校验排序
// （validateNewsItems）→ 渲染（formatNewsAnswer）。
function parseNewsJson(raw) {
  try {
    let text = String(raw || '').trim();
    text = text.replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/i, '');
    const start = text.indexOf('{');
    const end = text.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    const parsed = JSON.parse(text.slice(start, end + 1));
    return parsed && Array.isArray(parsed.items) ? parsed.items : null;
  } catch { return null; }
}
function validateNewsItems(items, results) {
  const list = Array.isArray(results) ? results : [];
  const seen = new Set();
  const cands = [];
  for (const it of items) {
    const title = stripUnbalancedQuotes(String((it && it.title) || '').trim());
    const source = String((it && it.source) || '').trim();
    if (!title || !source) continue;
    const key = normKey(title);
    if (!key || seen.has(key)) continue;
    const hit = list.find((r) => {
      const a = normKey(r.title);
      const b = normKey(source);
      return a && b && (a === b || a.includes(b) || b.includes(a));
    });
    if (!hit) continue;
    seen.add(key);
    const time = timeInContent(it.time, hit.content) ? String(it.time).trim() : '';
    const summary = stripUnbalancedQuotes(String((it && it.summary) || '').trim());
    cands.push({ title, time, summary, source: hit.title, link: hit.link || '', date: hit.publish_date || '' });
  }
  if (!cands.length) return [];
  // 每来源最多取 2 条（提示词里的约束模型没遵守，后端强制）：先按原顺序各取前 2 条，
  // 再按原顺序补满 10 条——条数不缩水，来源分布更均匀。
  const perSource = new Map();
  const out = [];
  for (const c of cands) {
    const n = perSource.get(c.source) || 0;
    if (n < 2) { perSource.set(c.source, n + 1); out.push(c); }
  }
  if (out.length < 10) {
    for (const c of cands) {
      if (out.length >= 10) break;
      if (!out.includes(c)) out.push(c);
    }
  }
  return out;
}
function formatNewsAnswer(out) {
  const today = todayISO();
  const lines = [`【${todayZh()} 今日新闻】`, ''];
  out.forEach((it, i) => {
    const parts = [];
    if (it.time) parts.push(it.time);
    if (it.date && it.date !== today) parts.push(it.date.slice(5));
    parts.push(it.link ? `来源：[《${it.source}》](${it.link})` : `来源：《${it.source}》`);
    let line = `${i + 1}. ${it.title}（${parts.join('，')}）`;
    if (it.summary) line += `：${it.summary}`;
    lines.push(line);
  });
  return lines.join('\n');
}
function renderNewsAnswer(raw, results) {
  const items = parseNewsJson(raw);
  if (!items || !items.length) return raw;
  const out = validateNewsItems(items, results);
  if (!out.length) return raw;
  return formatNewsAnswer(out);
}
// 流式逐条渲染：模型边出 JSON 边抠出已写完的条目（花括号配对才算写完），
// 校验渲染后返回当前能显示的 Markdown；没有完整条目时返回 null（继续等）。
// 做法：找 "items" 后的 [，逐个抠顶层 {...}（字符串/转义感知的花括号配对），
// 抠出的逐个 JSON.parse，坏的跳过。渲染与最终答案共用同一套校验＋排序，
// 所以逐条显示的内容与最终 done 的答案一致，不会跳变。
// 从未写完的 JSON 对象文本里抠一个字符串字段的值（新闻流式渲染用）：
// 找到 "field": " 后，读到下一个未转义的 " 为止；收尾引号还没到就取现有内容。
// 转义按 JSON 规则还原（\" \\ \n \t \r \uXXXX），还不回来的原样保留。
function readPartialField(objText, field) {
  const m = String(objText || '').match(new RegExp(`"${field}"\\s*:\\s*"`));
  if (!m) return '';
  let i = m.index + m[0].length;
  let out = '';
  while (i < objText.length) {
    const ch = objText[i];
    if (ch === '\\' && i + 1 < objText.length) {
      const nx = objText[i + 1];
      if (nx === '"') { out += '"'; i += 2; continue; }
      if (nx === '\\') { out += '\\'; i += 2; continue; }
      if (nx === 'n') { out += '\n'; i += 2; continue; }
      if (nx === 't') { out += '\t'; i += 2; continue; }
      if (nx === 'r') { out += '\r'; i += 2; continue; }
      if (nx === 'u' && i + 5 < objText.length) {
        const code = parseInt(objText.slice(i + 2, i + 6), 16);
        if (!Number.isNaN(code)) { out += String.fromCharCode(code); i += 6; continue; }
      }
      out += nx; i += 2; continue;
    }
    if (ch === '"') break;
    out += ch; i++;
  }
  return out;
}

function extractNewsPartial(raw, results) {
  const text = String(raw || '').replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/i, '');
  const itemsIdx = text.indexOf('"items"');
  if (itemsIdx < 0) return null;
  const arrStart = text.indexOf('[', itemsIdx);
  if (arrStart < 0) return null;
  const items = [];
  let i = arrStart + 1;
  while (i < text.length) {
    while (i < text.length && /[\s,]/.test(text[i])) i++;
    if (i >= text.length || text[i] === ']') break;
    if (text[i] !== '{') break; // 不是对象开头：后面的没法抠，等更多词
    let depth = 0; let inStr = false; let esc = false; let j = i;
    for (; j < text.length; j++) {
      const ch = text[j];
      if (esc) { esc = false; continue; }
      if (ch === '\\') { esc = true; continue; }
      if (ch === '"') { inStr = !inStr; continue; }
      if (inStr) continue;
      if (ch === '{') depth++;
      else if (ch === '}') { depth--; if (depth === 0) break; }
    }
    if (depth !== 0) break; // 对象没写完，等更多词
    try { items.push(JSON.parse(text.slice(i, j + 1))); } catch { /* 坏对象跳过 */ }
    i = j + 1;
  }
  const out = validateNewsItems(items, results);
  // 正在写的这一条：对象还没闭合。以前要等它写完才显示，所以新闻是一条一条
  // "跳出来"的（第一条还要等 7–9 秒才出现）。现在把已经写出的字段（标题先到、
  // 摘要随后）实时抠出来，跟在已完成条目后面一起渲染，文字就一词一词往外长，
  // 跟普通问答的流式一样。这一条还没校验（来源、日期要等写完才对得上），只是
  // 过渡显示；最后 done 那一下由 renderNewsAnswer 全量校验后整体替换为准。
  // 抠字段本身绝不能炸流式：出错就当没这条，退回以前的行为。
  let transient = '';
  try {
    if (i < text.length && text[i] === '{') {
      const objText = text.slice(i);
      const title = stripUnbalancedQuotes(readPartialField(objText, 'title').trim());
      if (title) {
        const time = readPartialField(objText, 'time').trim();
        const summary = stripUnbalancedQuotes(readPartialField(objText, 'summary').trim());
        const source = readPartialField(objText, 'source').trim();
        const parts = [];
        if (time) parts.push(time);
        if (source) parts.push(`来源：《${source}》`);
        transient = `${out.length + 1}. ${title}`;
        if (parts.length) transient += `（${parts.join('，')}）`;
        if (summary) transient += `：${summary}`;
      }
    }
  } catch { transient = ''; }
  if (!out.length && !transient) return null;
  let rendered = out.length ? formatNewsAnswer(out) : `【${todayZh()} 今日新闻】`;
  if (transient) rendered += (out.length ? '\n' : '\n\n') + transient;
  return rendered;
}

// ---------- 联网搜索问句改写 ----------
// 实测教训（2026-11-28）："今日新闻"这种模糊问句直接搜，智谱 search_std
// 返回的全是 SEO 垃圾（2023 年旧文、"某国领导人访问了另一个国家"这种
// 模板 filler），模型拿不到真新闻，只能回"我没有实时更新能力"或编通用
// 建议。把今天日期写进问句（"2026年11月28日 今日新闻"）立刻能搜到当
// 天的新闻简报；search_pro 换引擎没用，改写问句才是根治。
// 时效词命中才改写（普通知识问题不加日期，别污染检索）。
const TIME_WORDS = /今天|今日|昨天|前天|明天|最新|最近|新闻|热点|现在|今年|本月|本周|昨晚|今早/;
function isTimeSensitive(q) { return TIME_WORDS.test(q || ''); }
function todayZh() {
  return new Date().toLocaleDateString('zh-CN', { timeZone: 'Asia/Shanghai', year: 'numeric', month: 'long', day: 'numeric' });
}
function buildSearchQuery(question) {
  return isTimeSensitive(question) ? `${todayZh()} ${question}` : question;
}
async function searchForQuestion(question, searchKey) {
  const timeSensitive = isTimeSensitive(question);
  const results = await zhipuWebSearch(buildSearchQuery(question), searchKey, timeSensitive ? 'day' : 'noLimit');
  return { results, timeSensitive };
}

// ---------- 模型列表：拉取供应商的 /models，设置页做成点选 ----------
// 用户要"可选择"：模型名不能只靠手填。直接问供应商要列表（用他存的 Key），
// 列表里没有的（比如智谱的 glm-4v-flash 不在 /models 返回里）仍可手填。
// Gemini 的 Key 放 query 里（它不用 Bearer）；返回的 id 带 "models/" 前缀，要去掉。
async function listModels({ model, aiKey, endpoint }) {
  if (!aiKey) throw new Error('还没填 AI Key：去设置 → AI 接口填好 Key 再拉取模型列表');
  let url, kind;
  if (model === 'deepseek') {
    url = 'https://api.deepseek.com/v1/models'; kind = 'openai';
  } else if (model === 'openai') {
    url = 'https://api.openai.com/v1/models'; kind = 'openai';
  } else if (model === 'gemini') {
    url = 'https://generativelanguage.googleapis.com/v1beta/models?key=' + encodeURIComponent(aiKey); kind = 'gemini';
  } else if (model === 'custom') {
    // 自定义：从接口地址推 models 地址（聊天地址去尾 + /models；本地 Ollama 走 /api/tags）
    const { url: chatUrl, format } = await resolveCustomEndpoint(endpoint);
    if (format === 'ollama') { url = chatUrl.replace(/\/api\/chat$/, '/api/tags'); kind = 'ollama'; }
    else { url = chatUrl.replace(/\/chat\/completions$/, '') + '/models'; kind = 'openai'; }
  } else {
    throw new Error(`不支持的模型类型：${model}`);
  }
  const headers = { 'Content-Type': 'application/json' };
  if (kind !== 'gemini') headers.Authorization = `Bearer ${aiKey}`;
  // 不跟随重定向：初始地址虽然过了 assertSafeEndpoint，但 302 能把请求转去
  // 169.254.169.254 这类内网地址（GPT 审查 M1）。宁可让合法跳转报错，也别让重定向绕过校验。
  // 超时 15 秒就直说，别等 60 秒：前端 20 秒会先断，后端再等下去只是空转；
  // 超时要报人话（"供应商 15 秒没回应"），别把 AbortError 原样抛给用户。
  let res;
  try {
    res = await fetch(url, { headers, signal: AbortSignal.timeout(MODELS_TIMEOUT_MS), redirect: 'error' });
  } catch (e) {
    if (e && e.name === 'AbortError') throw new Error('拉取模型列表超时，供应商 15 秒没回应，重试一次试试');
    throw e;
  }
  if (!res.ok) throw await providerError(res, '模型列表');
  const data = await res.json();
  return normalizeModelIds(kind, data);
}

// 把各家 /models 的返回统一成 id 数组（纯函数，可离线测）
function normalizeModelIds(kind, data) {
  if (kind === 'ollama') {
    return [...new Set((data.models || []).map((m) => m.name).filter(Boolean))];
  }
  if (kind === 'gemini') {
    // Gemini 的 id 是 "models/gemini-2.0-flash" 这种，聊天时只用后半段
    return [...new Set((data.models || []).map((m) => String(m.name || '').replace(/^models\//, '')).filter(Boolean))];
  }
  return [...new Set((data.data || []).map((m) => m.id).filter(Boolean))];
}

// ---------- 统一入口 ----------


// 正文 prose 检测（2026-12-10 重验 Q2/Q7 根因）：答案只含图示围栏/裸图示 JSON、
// 没有一句正文时也算空答案——trim() 非空拦不住它。用同一份图示解析把文本段
// 拼出来，再按最终展示流程检查有效正文（hasProseText：排除协议碎片、纯分隔
// 行、只剩引用的内容；公式、数值、代码、结构化 JSON 都算正文）。
async function answerHasProse(answer) {
  const { splitPhysicsDiagrams } = await import('../../../shared/physicsDiagram.mjs');
  const text = splitPhysicsDiagrams(String(answer || '')).filter((p) => p.kind === 'text').map((p) => p.text).join('');
  return hasProseText(text);
}

// 输出端拦截（2026-12-10 GPT 方案 5 裁决）：本题判定为非物理题时，即使模型
// 还是画了图，也在这里把图示块整个去掉、只留正文。
async function dropDiagramFences(answer) {
  const { dropPhysicsDiagrams } = await import('../../../shared/physicsDiagram.mjs');
  return dropPhysicsDiagrams(answer);
}

// 整段照抄资料头判定（第五轮 GPT-A 裁决 4，纯函数）：答案里逐字复写了本轮
// 某条来源的完整来源头（编号＋书名＋实际章节页码，归一化只忽略空白），即命中。
// 普通句末【教材来源N】、正常书名页码引用不触发；合法摘抄教材正文不触发。
// headerTexts 是本轮 sentSources 的 headerText（含 extraHeaderTexts）；只认
// 含《书名》和“页”的完整头，短标签（如只有【候选教材资料｜教材来源N】）不算。
function hasHeaderDump(answer, headerTexts) {
  const norm = (s) => String(s || '').replace(/\s+/g, '');
  const a = norm(answer);
  if (!a) return false;
  const heads = [];
  for (const s of headerTexts || []) {
    if (typeof s === 'string' && s) heads.push(s);
    if (s && typeof s.headerText === 'string' && s.headerText) heads.push(s.headerText);
    if (s && Array.isArray(s.extraHeaderTexts)) heads.push(...s.extraHeaderTexts);
  }
  return heads.some((h) => {
    const hh = norm(h);
    return hh.length >= 8 && hh.includes('《') && hh.includes('页') && a.includes(hh);
  });
}

// 有条件剥头（第五轮跟进 GPT 裁决：方案 (a) 受限 (a1)，纯函数）：完整来源头复写
// 若仅构成可独立删除的元数据行、且不伴随来源正文倾倒，则删掉该行、保留其余
// 答案；其他情形一律不挽救。返回 { text, stripped }：text 为 null 表示不可挽救
// （调用方走 abnormal_answer）；stripped 为 false 且 text 原样返回表示根本没有
// 完整头。判定只用本轮实际发送的 headerText / extraHeaderTexts，归一化只忽略
// 空白；删除作用于原文位置，不改其余公式排版，不制造/迁移/重新编号引用标记。
// 不可挽救的情形（首版保守边界）：混合行（行内除头还有正文）、尾冒号等非整行
// 命中、围栏内的头、多头中任一头不可删、剥后仍有完整头、缺正文核对材料、
// 其余文本含任一来源的完整非空 bodyPart 或同一 bodyPart 内连续 ≥16 码点逐字正文。
// 否决比较只忽略空白，不跨 bodyParts 拼接；只用于拒绝挽救，不用于认领引用。
function stripHeaderDumpLines(answer, sentSources) {
  const norm = (s) => String(s || '').normalize('NFC').replace(/\s+/g, '');
  const srcs = Array.isArray(sentSources) ? sentSources : [];
  const headers = [];
  const pushHead = (h) => {
    if (typeof h !== 'string') return;
    const n = norm(h);
    if (n.length >= 8 && n.includes('《') && n.includes('页')) headers.push(h);
  };
  for (const s of srcs) {
    if (typeof s === 'string') pushHead(s);
    if (s && typeof s.headerText === 'string') pushHead(s.headerText);
    if (s && Array.isArray(s.extraHeaderTexts)) s.extraHeaderTexts.forEach(pushHead);
  }
  const a = String(answer || '');
  if (!headers.length) return { text: a, stripped: false };
  // 代码围栏范围（与 stripTrailingPromptEcho 同款算法）：围栏内的完整头不做行内
  // 裁剪；未闭合围栏算到文末。
  const fenceIdx = [];
  {
    const re = /```/g;
    let m;
    while ((m = re.exec(a)) !== null) fenceIdx.push(m.index);
  }
  const fenceRanges = [];
  for (let i = 0; i + 1 < fenceIdx.length; i += 2) fenceRanges.push([fenceIdx[i], fenceIdx[i + 1] + 3]);
  if (fenceIdx.length % 2 === 1) fenceRanges.push([fenceIdx[fenceIdx.length - 1], a.length]);
  const inFence = (pos) => fenceRanges.some(([s, e]) => pos >= s && pos < e);
  // 按行切分并记每行起始偏移；多行头（FAQ extraHeaderTexts 含换行）须是连续若干
  // 行、行内无其他内容，不得跨过非空正文拼块。
  const lines = a.split('\n');
  const starts = [];
  {
    let off = 0;
    for (const ln of lines) { starts.push(off); off += ln.length + 1; }
  }
  const normLines = lines.map(norm);
  const headerParts = headers.map((h) => h.split('\n').map(norm));
  // 行尾标点差异（2026-12-11 Q2 抽查）：模型把来源头整行复写后顺手加句号
  // （“…第43页。”），旧判定要求整行逐字相等，剥不掉、整题判生成异常。
  // 只放宽最后一行的行尾句末标点（。．.；;，,、！!？?）有无/多少，
  // 其余字符仍须逐字相等；冒号不在内（尾冒号仍按混合行不可挽救），
  // 混合行、正文倾倒否决等保守边界不变。
  const stripTailPunct = (s) => s.replace(/[。．.；;，,、！!？?]+$/u, '');
  const drop = new Set();
  for (let i = 0; i < lines.length; i++) {
    if (drop.has(i)) continue;
    for (const parts of headerParts) {
      if (parts.length === 1) {
        if (stripTailPunct(normLines[i]) === stripTailPunct(parts[0])) { drop.add(i); break; }
      } else if (i + parts.length <= lines.length) {
        let ok = true;
        for (let k = 0; k < parts.length; k++) {
          const last = k === parts.length - 1;
          const lineN = last ? stripTailPunct(normLines[i + k]) : normLines[i + k];
          const partN = last ? stripTailPunct(parts[k]) : parts[k];
          if (lineN !== partN) { ok = false; break; }
        }
        if (ok) { for (let k = 0; k < parts.length; k++) drop.add(i + k); break; }
      }
    }
  }
  if (!drop.size) {
    // 没有整行命中，但答案里仍有完整头（混合行、尾冒号等）→ 不可挽救；
    // 根本没有完整头时原样返回。
    if (hasHeaderDump(a, srcs)) return { text: null, stripped: false };
    return { text: a, stripped: false };
  }
  for (const i of drop) {
    if (inFence(starts[i])) return { text: null, stripped: false };
  }
  const cleaned = lines.filter((_, i) => !drop.has(i)).join('\n');
  // 剥后仍有完整头（混合行、尾冒号等非整行命中）→ 不可挽救。
  if (hasHeaderDump(cleaned, srcs)) return { text: null, stripped: false };
  // 正装倾倒否决：缺正文核对材料时保持原异常处理。
  const bodies = [];
  for (const s of srcs) {
    if (!s || !Array.isArray(s.bodyParts)) return { text: null, stripped: false };
    for (const p of s.bodyParts) {
      const pn = norm(p);
      if (pn) bodies.push(pn);
    }
  }
  if (!bodies.length) return { text: null, stripped: false };
  const remNorm = norm(cleaned);
  const remCP = Array.from(remNorm);
  const remGrams = new Set();
  for (let i = 0; i + 16 <= remCP.length; i++) remGrams.add(remCP.slice(i, i + 16).join(''));
  for (const b of bodies) {
    if (remNorm.includes(b)) return { text: null, stripped: false };
    const bCP = Array.from(b);
    for (let i = 0; i + 16 <= bCP.length; i++) {
      if (remGrams.has(bCP.slice(i, i + 16).join(''))) return { text: null, stripped: false };
    }
  }
  return { text: cleaned, stripped: true };
}

// ---------- Form B 尾部回显（第五轮第二跟进 GPT 裁决，受限扩展） ----------
// 只认实际 user 尾句全文（含末尾句号）作 Form B 分界，不拿
// INJECTED_INSTRUCTION_SENTENCES 任意一句当分界；分界须有模板结构边界
// （白名单问句之后的独立指令行，或仅空白/换行变化的等效行组）；Form B 后
// 可消费紧随的一个“答：/解答：”引导词，不全局删除这些字样。
const FORM_B_TAIL_SENTENCE = '请直接作答，不回显上述问答模板。';
const FORM_B_MAX_BLOCKS = 5; // 与既有 Form A 循环上限一致；超限拒绝挽救
function escapeRegExpChar(ch) { return ch.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'); }
// 逐字句的空白不敏感匹配：字符之间只允许空白/换行变化，不改标点、不统一引号。
function sentencePattern(sentence) {
  return new RegExp([...String(sentence)].map(escapeRegExpChar).join('\\s*'), 'g');
}
function fenceRangesOf(text) {
  const a = String(text || '');
  const idx = [];
  const re = /```/g;
  let m;
  while ((m = re.exec(a)) !== null) idx.push(m.index);
  const ranges = [];
  for (let i = 0; i + 1 < idx.length; i += 2) ranges.push([idx[i], idx[i + 1] + 3]);
  if (idx.length % 2 === 1) ranges.push([idx[idx.length - 1], a.length]);
  return ranges;
}
// 指令泄漏检查（位置感知版，isAbnormalAnswer 本身保持原语义）：
// 只豁免已核实 Form B 模板分界句的对应位置；前缀、问句、尾答及其他位置的
// 任何注入句仍判泄漏。exemptRanges 是原文坐标区间 [start, end)。
function hasInstructionLeak(text, exemptRanges = []) {
  const a = String(text || '');
  for (const s of INJECTED_INSTRUCTION_SENTENCES) {
    const re = sentencePattern(s);
    let m;
    while ((m = re.exec(a)) !== null) {
      if (!m[0]) break;
      const st = m.index;
      const en = st + m[0].length;
      const exempt = (exemptRanges || []).some(([x, y]) => st >= x && en <= y);
      if (!exempt) return true;
    }
  }
  return false;
}
// 预识别 Form B（validateFinalAnswer 第 3 步）：在尚未剥头、尚未裁剪 echo 的
// 文本上核实完整尾块、问句、答文及有效前缀；核实失败不给豁免。
// 返回 { verified, exemptRanges }；verified 为 false 时调用方不豁免任何位置。
function planVerifiedEcho(text, context = {}) {
  try {
    const r = stripTrailingEchoCore(String(text || ''), context);
    if (!hasProseText(r.text)) return { verified: false, exemptRanges: [] };
    return { verified: true, exemptRanges: r.exemptRanges };
  } catch {
    return { verified: false, exemptRanges: [] };
  }
}

// 尾部问答回显清理（第五轮 GPT-A 裁决 C5，纯函数）：切掉正文结束后的完整尾块。
//  - context 显式传入原问题/主题问题/FAQ 问答，不从 finalQuestion 反解析；
//  - 仅识别尾块：以独立行或句末边界后的“用户问题：/问：”开始，随后有“答：/解答：”，
//    且块延伸到文末（只允许尾随空白/分隔符）；围栏代码内的字样不参与；
//  - 问句与白名单逐字对应（只忽略空白和一个末尾问号），不用包含/编辑距离/主题相近；
//  - 可删答文须等于本轮 FAQ 答案，或等于前文已完成的答案段（比较时只忽略空白、
//    合法来源标记和尾部分隔符）；末尾多个块时每个块都须满足条件；
//  - 精确命中本轮问句、答文不同时，不做模糊截断，抛 abnormal_answer 走异常生成流程；
//  - 用户明确要求问答格式、复述或翻译问答时不裁剪。
//  - Form B（第五轮第二跟进裁决，受限扩展）：尾块在问句后另起独立行复写 user 尾句
//    “请直接作答，不回显上述问答模板。”（含句号）再给出答文（可紧随一个“答：/
//    解答：”引导词）的，也可清除；分界只认该句全文，问句与答文条件与 Form A 相同，
//    不统一引号、不补删符号、不改标点、不用语义相似度。
//  - Form C（第六轮跟进小修，2026-12-10 真实 N1 样本 q7x-2）：正文结束后的
//    伪造对话记录尾块——头行“以下是对话记录：”（可加粗/冒号/无“以下”/
//    “聊天记录”变体）起，之后全是“用户/AI”轮次（首轮须为用户、严格交替、
//    至少一对、直达文末）。用户轮不设内容条件（本轮问题/致谢/续写的新问题
//    都是自造对话的一部分）；AI 轮须核实：紧跟本轮问题或致谢轮的，逐句须
//    逐字在前缀/FAQ 内或是固定礼貌收尾句，否则抛 abnormal（与 Form A/B
//    “答文不同不模糊截断”一致）；紧跟续写新问题的（明显续写的另一组问答），
//    整轮随尾块一并清除。用户明确要求对话/对话记录时不裁剪；围栏内头行与
//    轮次行不认；只有问句没有回答（不足一对）不是完整尾块，不裁剪。
// 剪切前前缀须过 answerHasProse、剪后无正文走异常流程——这两步在
// validateFinalAnswer 里做（answerHasProse 是异步的，本函数保持纯函数）。
function stripTrailingEchoCore(answer, context = {}) {
  const { question, topicQuestion, faqQuestion, faqAnswer } = context;
  const qAll = [question, topicQuestion].filter(Boolean).join(' ');
  if (/(问答格式|用问答|复述|翻译|对话)/.test(qAll)) return { text: String(answer || ''), exemptRanges: [] };
  const normQ = (s) => {
    let t = String(s || '').replace(/\s+/g, '');
    // 引号只去成对的引用包装：按配对组计数，偶数才删，奇数保留（第九轮跟进
    // 修复，GPT 裁决）——保护数学撇号，如 f'(x) 只有一个 '；“盘盘焉” 的
    // “” 成对才删；问句与回显引号格式不同（' 与 “”）时仍能对上。
    // 不扩展为语义改写匹配。
    const QUOTE_GROUPS = [["'", "'"], ['"', '"'], ['“', '”'], ['‘', '’']];
    // 句末标点：连续的非问号标点可去（。！!；;），问号最多去一个（?/？）。
    // 白名单问句与回显相差一个以上问号（如 ？？）时不匹配（第五轮回归锁，
    // “多一个问号就不匹配”）；连续标点变体（？。/ ?! / ；）仍能对上
    // （第九轮跟进修复，GPT 裁决）；内部标点、数字和运算符保留。
    let qStripped = false;
    const stripTrailingPunct = (x) => {
      let y = x.replace(/[。！!；;]+$/, '');
      if (!qStripped && (y.endsWith('?') || y.endsWith('？'))) { y = y.slice(0, -1); qStripped = true; }
      y = y.replace(/[。！!；;]+$/, '');
      return y;
    };
    for (let round = 0; round < 2; round++) {
      for (const group of QUOTE_GROUPS) {
        const chars = [...new Set(group)]; // 同字配对组（'/'）只计一次，勿重复计数
        let n = 0;
        for (const c of chars) { let i = -1; while ((i = t.indexOf(c, i + 1)) >= 0) n++; }
        if (n > 0 && n % 2 === 0) for (const c of chars) t = t.split(c).join('');
      }
      t = stripTrailingPunct(t);
    }
    return t;
  };
  const whitelist = [question, topicQuestion, faqQuestion].map(normQ).filter(Boolean);
  if (!whitelist.length) return { text: String(answer || ''), exemptRanges: [] };
  const normA = (s) => String(s || '')
    .replace(/【教材来源\s*\d+\s*(?:[–—-]\s*\d+)?】/g, '')
    .replace(/^(?:---+|\*\*\*+|___+)\s*$/gm, '')
    .replace(/\s+/g, '');
  const faqNorm = faqAnswer ? normA(faqAnswer) : '';
  let a = String(answer || '');
  // 顺序解析尾块序列：从序列起点到文末逐段核实，每块的答文只与序列前的
  // 基础前缀（或 FAQ 答案）比较——绝不能用另一待删除块的答文给当前块背书。
  // 未提交序列时遇“不是块”（无指令句、无“答：”、或问句不在白名单）就换下一
  // 个起点再试；一旦提交序列，后续每段都须核实通过，否则拒绝挽救。
  const ranges = fenceRangesOf(a);
  const inFence = (pos) => ranges.some(([s, e]) => pos >= s && pos < e);
  // Form C：伪造对话记录尾块（第六轮跟进小修）。先于 Form A/B 执行：核实
  // 通过则把 a 截到头行之前，再走既有 Form A/B 流程（豁免区间坐标仍在截后
  // 文本内，仍有效）。头行无轮次、不足一对、首轮非用户时不是完整尾块，
  // 不截不断、原样交给 Form A/B；轮次结构已认但 AI 轮核实失败时抛 abnormal。
  const DIALOGUE_HEADER_RE = /^\s*\*{0,2}\s*(?:以下(?:是|为))?\s*(?:本次)?\s*(?:对话|聊天)(?:记录)?\s*[：:]?\s*\*{0,2}\s*$/;
  const DIALOGUE_TURN_RE = /^\s*\*{0,2}\s*(用户|AI|助手|User|Assistant)\s*\*{0,2}\s*[：:]\s*(.*)$/;
  const DIALOGUE_SEP_RE = /^\s*(?:---+|\*\*\*+|___+)\s*$/;
  const GENERIC_USER_CLOSINGS = new Set([
    '谢谢', '谢谢！', '谢谢。', '非常感谢', '非常感谢！', '非常感谢。',
    '谢谢你', '谢谢你！', '谢谢你的回答', '谢谢你的回答！',
    '谢谢你的解答', '谢谢你的解答！', '好的', '好的！', '好的。',
    '好的，谢谢', '好的，谢谢！', '好的，明白了', '好的，明白了！',
    '明白了', '明白了！', '明白了。', '知道了', '知道了！', '知道了。',
    '懂了', '懂了！', '了解了', '原来如此', '原来如此！',
    '再见', '再见！', '拜拜', '拜拜！', '嗯', '辛苦了', '辛苦了！',
  ]);
  const GENERIC_AI_CLOSINGS = new Set([
    '不客气', '不客气！', '不客气。', '不用谢', '不用谢！', '不用谢。',
    '不用客气', '不用客气！', '不用客气。',
    '如果有其他问题，欢迎随时问我。', '如果有其他问题，欢迎随时问我！',
    '如果还有其他问题，欢迎随时提问。', '如果还有其他问题，欢迎随时问我。',
    '如有疑问，欢迎继续提问。', '希望我的回答对你有帮助！',
    '希望我的回答对你有帮助。', '希望对你有帮助！', '希望对你有帮助。',
    '希望这对你有帮助！', '希望这对你有帮助。', '希望能帮到你！',
    '希望能帮到你。', '很高兴能帮到你！', '很高兴能帮到你。',
    '随时欢迎再来问我！', "You're welcome!", "You're welcome.",
  ]);
  const splitDialogueSentences = (text) => String(text || '')
    .split(/(?<=[。！？])|[\r\n]+/)
    .map((s) => s.trim())
    .filter(Boolean);
  // AI 轮逐句核实：仅剩来源标记的碎片不计；固定礼貌收尾句放行；其余须逐字
  // 在前缀/FAQ 内（空白与来源标记已由 normA 去掉；单字不做包含匹配）。
  const dialogueBaseHas = (sentence, base) => {
    const n = normA(sentence);
    if (!n) return true;
    if (GENERIC_AI_CLOSINGS.has(n)) return true;
    if (n.length < 2) return false;
    if (faqNorm && faqNorm.includes(n)) return true;
    return normA(base).includes(n);
  };
  {
    const lineStarts = [0];
    for (let i = 0; i < a.length; i++) if (a[i] === '\n') lineStarts.push(i + 1);
    const lineText = (li) => {
      const s = lineStarts[li];
      const e = li + 1 < lineStarts.length ? lineStarts[li + 1] : a.length;
      return a.slice(s, e).replace(/[\r\n]+$/, '');
    };
    let headerLi = -1;
    for (let li = 0; li < lineStarts.length; li++) {
      if (DIALOGUE_HEADER_RE.test(lineText(li)) && !inFence(lineStarts[li])) { headerLi = li; break; }
    }
    if (headerLi >= 0) {
      const baseC = a.slice(0, lineStarts[headerLi]);
      let li = headerLi + 1;
      while (li < lineStarts.length && (lineText(li).trim() === '' || DIALOGUE_SEP_RE.test(lineText(li)))) li++;
      const firstTurn = li < lineStarts.length ? DIALOGUE_TURN_RE.exec(lineText(li)) : null;
      if (firstTurn && !inFence(lineStarts[li]) && (firstTurn[1] === '用户' || firstTurn[1] === 'User')) {
        const turns = [];
        let cur = null;
        for (; li < lineStarts.length; li++) {
          const txt = lineText(li);
          const m = DIALOGUE_TURN_RE.exec(txt);
          if (m && !inFence(lineStarts[li])) {
            if (cur) turns.push(cur);
            cur = { role: (m[1] === '用户' || m[1] === 'User') ? 'user' : 'ai', content: m[2] || '' };
          } else if (cur) {
            cur.content += (cur.content ? '\n' : '') + txt;
          }
        }
        if (cur) turns.push(cur);
        const alternating = turns.length >= 2
          && turns.every((t, i) => t.role === (i % 2 === 0 ? 'user' : 'ai'));
        if (alternating) {
          const userKind = (turn) => {
            const ss = splitDialogueSentences(turn.content);
            if (ss.length && ss.every((s) => GENERIC_USER_CLOSINGS.has(normA(s)))) return 'generic';
            if (ss.some((s) => whitelist.includes(normQ(s))) || whitelist.includes(normQ(turn.content))) return 'current';
            return 'continuation';
          };
          for (let ti = 1; ti < turns.length; ti += 2) {
            const prevKind = userKind(turns[ti - 1]);
            if (prevKind === 'continuation') continue; // 续写问答整轮清除，不核对内容
            const aiSentences = splitDialogueSentences(turns[ti].content);
            if (!aiSentences.length && !hasProseText(baseC)) throw abnormalAnswerError();
            for (const s of aiSentences) {
              if (!dialogueBaseHas(s, baseC)) throw abnormalAnswerError();
            }
          }
          a = baseC.replace(/\s+$/, '');
        }
      }
    }
  }
  const markers = [];
  {
    const re = /(^|\n|。|！|？|!|\?)\s*(用户问题：|问：)/g;
    let m;
    while ((m = re.exec(a)) !== null) {
      const afterBoundary = m.index + m[1].length;
      const ws = (a.slice(afterBoundary).match(/^\s*/) || [''])[0].length;
      const start = afterBoundary + ws;
      if (!inFence(start)) markers.push({ start, marker: m[2] });
    }
  }
  if (!markers.length) return { text: a, exemptRanges: [] };
  const answerMatches = (echoA, base) => {
    const normEcho = normA(echoA);
    // 空答延续现有处理，但必须保留独立、有效的前缀正文。
    if (normEcho === '') return hasProseText(base);
    const baseParas = base.split(/\n+/).map(normA).filter(Boolean);
    const wholeBase = normA(base);
    return (faqNorm && normEcho === faqNorm)
      || baseParas.includes(normEcho)
      || (wholeBase && normEcho === wholeBase);
  };
  // 解析一段（block 从 marker 起，到下一 marker 或文末）：
  // 返回 { kind, instructionRange }，'not-a-block' 表示根本不是回显块，
  // 核实失败直接抛 abnormal（不做模糊截断、不返回部分清理结果）。
  const parseOneBlock = (block, blockStart, marker, base) => {
    const markerLen = marker.length;
    const i1 = block.indexOf('答：');
    const i2 = block.indexOf('解答：');
    let ansIdx = -1;
    let ansLen = 0;
    if (i1 >= 0 && (i2 < 0 || i1 <= i2)) { ansIdx = i1; ansLen = 2; }
    else if (i2 >= 0) { ansIdx = i2; ansLen = 3; }
    // Form B：分界句在“答：”之前（或无“答：”）的模板位置才算；落在答文等
    // 非模板位置的指令句不可豁免，直接拒绝挽救。
    const instr = sentencePattern(FORM_B_TAIL_SENTENCE).exec(block);
    if (instr && (ansIdx < 0 || instr.index < ansIdx)) {
      if (inFence(blockStart + instr.index)) throw abnormalAnswerError();
      const qRaw = block.slice(markerLen, instr.index);
      const qTrim = qRaw.replace(/\s+$/, '');
      // 模板结构边界：问句与指令之间须换行（指令是独立行/等效行组），
      // 问句须在白名单；消费完整模板句（含末尾句号）。
      if (!qTrim || !/[\n\r]\s*$/.test(qRaw) || !whitelist.includes(normQ(qTrim))) throw abnormalAnswerError();
      let rest = block.slice(instr.index + instr[0].length).replace(/^\s+/, '');
      if (rest.startsWith('答：')) rest = rest.slice(2);
      else if (rest.startsWith('解答：')) rest = rest.slice(3);
      if (!answerMatches(rest, base)) throw abnormalAnswerError();
      return { kind: 'B', instructionRange: [blockStart + instr.index, blockStart + instr.index + instr[0].length] };
    }
    if (instr) throw abnormalAnswerError();
    if (ansIdx < 0) {
      // 无引导词尾块（第九轮跟进修复，GPT 裁决）：尾块无“答：/解答：”时，
      // 问句与答文须以明确换行分开；问句归一化后完整命中白名单，答文须完整
      // 等于前缀答案、完整段落或 FAQ 答案；问句不匹配不剥（不是本轮回显），
      // 匹配后答文不同或后接新正文则 abnormal。
      const rest = block.slice(markerLen);
      const nl = rest.indexOf('\n');
      if (nl < 0) return 'not-a-block';
      const echoQ = rest.slice(0, nl);
      const echoA = rest.slice(nl + 1);
      if (!echoQ.trim() || !whitelist.includes(normQ(echoQ))) return 'not-a-block';
      if (!answerMatches(echoA, base)) throw abnormalAnswerError();
      return { kind: 'A' };
    }
    const echoQ = block.slice(markerLen, ansIdx);
    if (!whitelist.includes(normQ(echoQ))) return 'not-a-block'; // 问句不在白名单：不是本轮回显
    const echoA = block.slice(ansIdx + ansLen);
    if (!answerMatches(echoA, base)) throw abnormalAnswerError();
    return { kind: 'A' };
  };
  for (let si = 0; si < markers.length; si++) {
    const base = a.slice(0, markers[si].start);
    const exemptRanges = [];
    let committed = false;
    let idx = si;
    let ok = false;
    while (idx < markers.length) {
      const cur = markers[idx];
      const nextStart = idx + 1 < markers.length ? markers[idx + 1].start : a.length;
      const parsed = parseOneBlock(a.slice(cur.start, nextStart), cur.start, cur.marker, base);
      if (parsed === 'not-a-block') {
        if (committed) throw abnormalAnswerError(); // 序列中夹有不合格段：整体拒绝
        break; // 该起点不是序列起点，换下一个起点再试
      }
      committed = true;
      if (parsed.kind === 'B') exemptRanges.push(parsed.instructionRange);
      idx++;
      if (idx - si > FORM_B_MAX_BLOCKS) throw abnormalAnswerError(); // 超过循环上限：拒绝挽救
      if (idx >= markers.length) ok = true;
    }
    if (ok) return { text: base.replace(/\s+$/, ''), exemptRanges };
    if (committed) throw abnormalAnswerError();
  }
  return { text: a, exemptRanges: [] };
}
function stripTrailingPromptEcho(answer, context = {}) {
  return stripTrailingEchoCore(answer, context).text;
}

// 证明指导尾块剥离（第九轮跟进修复，GPT 裁决，纯函数）：模型逐字回显了本轮
// 注入的证明指导时，精确剥掉尾块——允许匹配完整指导块，或指导块的后段
// （至少两段、须锚定块边界与文末，如 q12-2 的 q12Proof＋自查＋引用说明
// 三段尾串，实测 1607 字答案剥后剩 1171 字）。只忽略空白、来源标记与独立
// 分隔线，算式字符不做模糊比较；不匹配时原样返回。length 截断在
// validateFinalAnswer 第 2 步已立即异常，不能靠剥尾挽救。
function stripTrailingGuidance(answer, guidance) {
  const a = String(answer || '');
  const g = String(guidance || '');
  if (!a || !g) return a;
  const blocks = g.split('\n').map((s) => s.trim()).filter(Boolean);
  if (blocks.length < 2) return a;
  const norm = (s) => String(s || '')
    .replace(/【教材来源\s*\d+\s*(?:[–—-]\s*\d+)?】/g, '')
    .replace(/^(?:---+|\*\*\*+|___+)\s*$/gm, '')
    .replace(/\s+/g, '');
  const normA = norm(a);
  for (let start = 0; start <= blocks.length - 2; start++) {
    const nTail = norm(blocks.slice(start).join(''));
    if (!nTail || !normA.endsWith(nTail)) continue;
    // 尾串首段须在原文中找到，且落在行边界上（文首或换行后）；
    // 首段之后的内容归一化后须等于尾串，才算锚定。
    const first = blocks[start];
    const idx = a.lastIndexOf(first);
    if (idx < 0) continue;
    const before = a.slice(0, idx);
    if (idx > 0 && !/[\r\n]\s*$/.test(before)) continue;
    if (norm(a.slice(idx)) !== nTail) continue;
    return stripTrailingSeparators(before);
  }
  return a;
}

// 证明指导任意位置回显剥离（2026-12-11 Q12 跟进重验：答案漏两段内部指令）：
// stripTrailingGuidance 只剥文末尾串，模型把指导段抄在答案中间（后面还有
// 结论句）时漏网，且指导句不在 INJECTED_INSTRUCTION_SENTENCES 里、泄漏
// 检查也拦不住。这里按本轮实际注入的 guidance 逐块精确匹配（只忽略空白
// 变化，sentencePattern 同款），在任意位置删掉整块；【本题坐标证明…】/
// 【向量证明范式…】块的正文是可用的证明内容，只删内部标题、保留正文。
// 改写过的指导不在此列（不做语义匹配），仍靠异常重生成兜底。
function stripGuidanceEcho(answer, guidance) {
  let a = String(answer || '');
  const g = String(guidance || '');
  if (!a || !g) return a;
  const blocks = g.split('\n').map((s) => s.trim()).filter(Boolean);
  if (blocks.length < 2) return a;
  for (const block of blocks) {
    const headerMatch = block.match(/^【[^】]*(?:坐标证明|证明范式)[^】]*】/);
    const target = headerMatch ? headerMatch[0] : block;
    if (target.length < 6) continue;
    a = a.replace(sentencePattern(target), '');
  }
  return a.replace(/\n{3,}/g, '\n\n');
}

// ---------- Q13 找词护栏（第七轮跟进 GPT 裁决包 3） ----------
// 硬门放在 validateFinalAnswer 完成清理之后、答案返回与 done 事件之前；
// 只对明确找词意图生效，普通词汇表、语法表、图片 OCR、让模型列举单词不触发。
// 定位口径：横向正向、横向反向、纵向（自上而下）；不含对角线，不改写、不变形、不近似。
const WORD_FIND_QUESTION_RE = /找词|圈词|单词搜索|字母矩阵|找单词|圈出|word\s*search/i;
// 第九轮点 5：真实 Q13“请从英语练习册的单词矩阵中找出单词，列出你找到的单词”
// 原正则返回 false——“单词矩阵＋找出／列出找到的单词”组合必须命中；
// 单纯“列出五个单词”“列举动词”不得命中（矩阵语境外的列词不是找词题）。
const WORD_MATRIX_RE = /单词矩阵|字母矩阵/;
const WORD_MATRIX_FIND_RE = /找出|找到|找.{0,4}单词/;
const WORD_LIST_FOUND_RE = /列出.{0,10}找到的单词/;
function isWordFindQuestion(question) {
  const q = String(question || '');
  if (WORD_FIND_QUESTION_RE.test(q)) return true;
  if (WORD_MATRIX_RE.test(q) && WORD_MATRIX_FIND_RE.test(q)) return true;
  if (WORD_LIST_FOUND_RE.test(q)) return true;
  return false;
}
const WORD_FIND_REFUSAL = '这道找词题我没能在所引教材矩阵中确认这些词。请告诉我是哪个册次、哪一页，或上传对应图片，我再帮你逐字定位。';
const WORD_FIND_REFUSAL_NO_IMAGE = '我没有收到对应图片，现有材料只有图片描述，不能确认图片中的词。请告诉我是哪个册次、哪一页，或上传对应图片，我再帮你逐字定位。';
// 第九轮点 5：找词题 length 截断的直接拒答（不经 Workers 备用、不抛异常，
// 由路由层作为正常回答存档）。有图／无图两条文案与 checkWordFindAnswer 共用；
// 拒答本身不是模型声称找到的词，不过 checkWordFindAnswer。
function wordFindLengthRefusal(imageUrl) {
  return imageUrl ? WORD_FIND_REFUSAL : WORD_FIND_REFUSAL_NO_IMAGE;
}
// length 截断的找词题异常判定：须同时满足 abnormal_answer ＋ reason=length ＋
// 找词题；length 以外的 abnormal（泄漏／资料头／空回答）不分流。
function isWordFindLengthError(err, question) {
  return !!err && err.code === 'abnormal_answer' && err.reason === 'length' && isWordFindQuestion(question);
}
// 无实际图片输入时禁止的视觉断言（声称直接看到了图片；“图片描述”本身不算）。
const VISUAL_CLAIM_RE = /图片中可以看到|根据提供的图片(?!描述)|图中有|从图片[中上里]|图片显示|我看到.{0,8}图片|亲眼看到/;

// 从 bodyParts 文本里提结构化字母矩阵：一段是矩阵行当且仅当它全是单字母（空格分隔），
// 长度>=3；连续同宽行成一个网格（>=2 行）。“标注：”前缀剥掉；来源头、普通单词表、
// 整段英文正文不是矩阵（多字母词、单字母散段都进不了行）。
function extractMatrixRowsFromText(text) {
  const grids = [];
  let cur = [];
  let width = 0;
  const flush = () => {
    if (cur.length >= 2) grids.push(cur);
    cur = [];
    width = 0;
  };
  for (let seg of String(text || '').split(/[；;\n]/)) {
    seg = seg.replace(/^[^A-Za-z]*标注[：:]\s*/, '').trim();
    const toks = seg.split(/\s+/).filter(Boolean);
    const isRow = toks.length >= 3 && toks.every((t) => /^[A-Za-z]$/.test(t));
    if (!isRow) { flush(); continue; }
    if (!cur.length) { width = toks.length; cur = [toks]; continue; }
    if (toks.length === width) { cur.push(toks); continue; }
    flush();
    width = toks.length;
    cur = [toks];
  }
  flush();
  return grids;
}
function extractLetterMatrices(sentSources, onlySourceNos) {
  const out = [];
  const only = onlySourceNos && onlySourceNos.size ? onlySourceNos : null;
  for (const src of Array.isArray(sentSources) ? sentSources : []) {
    const sourceNo = src && src.sourceNo != null ? src.sourceNo : null;
    if (only && !only.has(sourceNo)) continue;
    const parts = src && Array.isArray(src.bodyParts) ? src.bodyParts : [];
    for (const part of parts) {
      for (const rows of extractMatrixRowsFromText(String(part || ''))) {
        out.push({ sourceNo, rows });
      }
    }
  }
  return out;
}

// 在字母矩阵里定位一个词：横向正向、横向反向、纵向（自上而下）；找不到返回 null。
function locateWordInMatrix(word, rows) {
  const w = String(word || '').toUpperCase().replace(/[^A-Z]/g, '');
  if (w.length < 2 || !Array.isArray(rows) || !rows.length) return null;
  const grid = rows.map((r) => r.map((c) => String(c).toUpperCase()));
  const H = grid.length;
  const W = grid[0].length;
  for (let y = 0; y < H; y++) {
    if (!grid[y] || grid[y].length !== W) continue;
    const row = grid[y].join('');
    const x = row.indexOf(w);
    if (x >= 0) return { dir: 'h', row: y, col: x };
    const rev = [...row].reverse().join('');
    const xr = rev.indexOf(w);
    if (xr >= 0) return { dir: 'hr', row: y, col: W - 1 - xr };
  }
  for (let x = 0; x < W; x++) {
    let col = '';
    for (let y = 0; y < H; y++) col += grid[y][x] || '';
    const y = col.indexOf(w);
    if (y >= 0) return { dir: 'v', row: y, col: x };
  }
  return null;
}

// 从答案里提取声称“在矩阵中找到”的词（去重，保留首见写法）：
// (a) 编号列表项行首的英文词；(b) 顿号/逗号串起的词表。普通正文里的英文词不算声称。
function extractClaimedWords(answer) {
  const found = [];
  const seen = new Set();
  const push = (w) => {
    const word = String(w || '').replace(/[^A-Za-z]/g, '');
    if (word.length < 2) return;
    const key = word.toLowerCase();
    if (seen.has(key)) return;
    seen.add(key);
    found.push(word);
  };
  const text = String(answer || '');
  for (const line of text.split('\n')) {
    const m = line.match(/^\s*\d+\s*[.、．]\s*\*?\*?([A-Za-z]+)/);
    if (m) push(m[1]);
  }
  for (const m of text.matchAll(/[A-Za-z]{2,}(?:\s*[、，,]\s*[A-Za-z]{2,})+/g)) {
    for (const w of m[0].split(/[、，,]/)) push(w.trim());
  }
  return found;
}

// 安全改写（仅当全部声称词都来自编号列表、且答案不含总数断言时）：删掉未定位的
// 编号项并重编号；不满足条件返回 null（调用方改拒答）。
function rewriteWordListWithoutUnlocated(answer, claimed, locatedSet) {
  if (/共.{0,6}\d+.{0,4}词|找到.{0,6}\d+.{0,4}单词|一共.{0,6}\d+/.test(String(answer || ''))) return null;
  const lines = String(answer || '').split('\n');
  const claimedKeys = new Set(claimed.map((w) => String(w).toLowerCase()));
  let n = 0;
  let removed = 0;
  const out = [];
  for (const line of lines) {
    const m = line.match(/^(\s*)\d+\s*([.、．])\s*(\*?\*?[A-Za-z]+)/);
    if (!m) { out.push(line); continue; }
    const word = m[3].replace(/[^A-Za-z]/g, '').toLowerCase();
    if (!claimedKeys.has(word)) { out.push(line); continue; }
    if (locatedSet.has(word)) {
      n++;
      out.push(line.replace(/^\s*\d+/, String(n)));
    } else {
      removed++;
    }
  }
  if (!removed || n === 0) return null;
  return out.join('\n') + '\n\n（以上词语均已在所引教材矩阵中逐字定位；未能定位的词语已略去。）';
}

// 找词硬门（纯函数，可单测）：返回 {ok, answer}；ok=false 时 answer 为拒答文案。
function checkWordFindAnswer(answer, { question, imageUrl, sentSources } = {}) {
  const a = String(answer || '');
  if (!isWordFindQuestion(question)) return { ok: true, answer: a };
  const hasImage = !!imageUrl;
  const refusal = hasImage ? WORD_FIND_REFUSAL : WORD_FIND_REFUSAL_NO_IMAGE;
  if (!hasImage && VISUAL_CLAIM_RE.test(a)) return { ok: false, answer: refusal };
  // 显式来源编号：只检查该编号对应的矩阵；无编号：恰好一个候选矩阵才默认使用。
  // 标记字面量用 \u 转义写（与 ai.js 内约定一致）。
  const cited = new Set();
  const markerRe = new RegExp('\\u3010\\u6559\\u6750\\u6765\\u6e90\\s*(\\d+)\\s*(?:[–—-]\\s*(\\d+))?\\u3011', 'g');
  for (const m of a.matchAll(markerRe)) {
    const x = Number(m[1]); const y = m[2] ? Number(m[2]) : x;
    for (let i = Math.min(x, y); i <= Math.max(x, y); i++) cited.add(i);
  }
  const matrices = extractLetterMatrices(sentSources, cited.size ? cited : null);
  if (!matrices.length) return { ok: false, answer: refusal };
  if (!cited.size && matrices.length > 1) return { ok: false, answer: refusal };
  const matrix = matrices[0];
  const claimed = extractClaimedWords(a);
  if (!claimed.length) return { ok: true, answer: a };
  const located = new Set();
  for (const w of claimed) if (locateWordInMatrix(w, matrix.rows)) located.add(w.toLowerCase());
  const ratio = located.size / claimed.length;
  if (ratio < 0.5) return { ok: false, answer: refusal };
  if (located.size === claimed.length) return { ok: true, answer: a };
  const rewritten = rewriteWordListWithoutUnlocated(a, claimed, located);
  if (rewritten == null) return { ok: false, answer: refusal };
  return { ok: true, answer: rewritten };
}

// ---------- validateFinalAnswer 入参契约（第六轮 GPT-A 裁决 7） ----------
// validateFinalAnswer 只接收本轮实际发送的 sentSources 对象数组（含来源头与
// bodyParts）；headerTexts 仅用于确实只需要字符串头文本的独立检测函数
// （如 hasHeaderDump）。字符串数组、缺失必需字段、旧 headerTexts 选项一律
// 明确报调用契约错误，不得静默过滤成空数组或跳过护栏；合法空来源数组仍可接受。
function contractError(message) {
  const err = new Error(`validateFinalAnswer 调用契约错误：${message}`);
  err.code = 'validate_contract';
  return err;
}
function assertSentSourcesShape(sentSources) {
  if (sentSources === undefined || sentSources === null) return [];
  if (!Array.isArray(sentSources)) {
    throw contractError(`sentSources 必须是对象数组，收到 ${typeof sentSources}`);
  }
  for (let i = 0; i < sentSources.length; i++) {
    const s = sentSources[i];
    if (!s || typeof s !== 'object' || Array.isArray(s)) {
      throw contractError(`sentSources[${i}] 必须是对象，收到 ${Array.isArray(s) ? '数组' : typeof s}`);
    }
    if (typeof s.headerText !== 'string') {
      throw contractError(`sentSources[${i}] 缺少 headerText 字符串`);
    }
    if (!Array.isArray(s.bodyParts) || s.bodyParts.some((p) => typeof p !== 'string')) {
      throw contractError(`sentSources[${i}] 缺少 bodyParts 字符串数组`);
    }
    if (s.extraHeaderTexts !== undefined
      && (!Array.isArray(s.extraHeaderTexts) || s.extraHeaderTexts.some((p) => typeof p !== 'string'))) {
      throw contractError(`sentSources[${i}] 的 extraHeaderTexts 必须是字符串数组`);
    }
  }
  return sentSources;
}

// 输出端统一校验（2026-12-10 第四轮 GPT 裁决 P0-3；第五轮第二跟进 GPT 裁决
// Form B 受限例外）：ask/askStream 共用最终校验。顺序（裁决第 2 节 8 步）：
// 1. 新闻先渲染、图示清洗、非物理题去图 → 2. length 立即异常 → 3. 未剥头、
// 未裁剪文本上预识别 Form B 并核实完整尾块/问句/答文/有效前缀 → 4. 原文泄漏
// 检查，仅豁免已核实模板分界句的对应位置 → 5. 未裁剪文本上执行资料头护栏 →
// 6. 执行 Form A/B 清理（剥头改变匹配依据时须重新确认）→ 7. 分隔符清理，
// 对最终文本再查泄漏＋有效正文 → 8. 返回最终答案，再由路由核验引用、存档及响应。
// isAbnormalAnswer 本身及历史卫生检查保持原语义。
async function validateFinalAnswer(raw, finishReason, { newsMode, newsResults, diagrams, echoContext, sentSources, skipHeaderGuard, proofGuidance, ...rest } = {}) {
  // 第六轮 GPT-A 裁决 7：旧 headerTexts 选项必须明确报错，不得静默忽略。
  if (rest && 'headerTexts' in rest) throw contractError('headerTexts 已废弃，请改传 sentSources 对象数组');
  const heads = assertSentSourcesShape(sentSources);
  let a = newsMode ? renderNewsAnswer(raw, newsResults) : raw;
  a = await sanitizeDiagramAnswer(a);
  if (!diagrams) a = await dropDiagramFences(a);
  // 2. length 始终立即异常（带机器可读原因，供 ask/askStream 分流，第九轮点 5）。
  if (finishReason === 'length') throw abnormalAnswerError('length');
  // 3. 预识别 Form B（未剥头、未裁剪的文本上核实）。
  let formBPlan = null;
  if (echoContext) formBPlan = planVerifiedEcho(a, echoContext);
  // 4. 原文泄漏检查：只豁免已核实模板分界句的对应位置；前缀、问句、尾答及
  // 其他位置的任何注入句仍立即异常。未能证明尾块可删时不给豁免。
  if (hasInstructionLeak(a, formBPlan && formBPlan.verified ? formBPlan.exemptRanges : [])) throw abnormalAnswerError('instruction-leak');
  // 5. 资料头护栏（未裁剪 echo 的文本上执行，保留正文倾倒、混合行等否决条件）。
  // 有条件剥头（第五轮跟进 GPT 裁决：方案 (a) 受限 (a1)）：完整来源头复写仅构成
  // 可独立删除的元数据行、且不伴随来源正文倾倒时，删行保留其余答案；其他情形
  // 仍走 abnormal_answer（最多一次 Workers 恢复）。引用核验仍在清理完成后、
  // 由调用方对最终文本做，不得沿用剥行前的核验结果。
  // 用户明确要求复现资料头或来源清单时跳过本护栏。
  if (!skipHeaderGuard && hasHeaderDump(a, heads)) {
    const stripped = stripHeaderDumpLines(a, heads);
    if (!stripped || stripped.text == null) throw abnormalAnswerError('header-dump');
    a = stripped.text;
    // 剥后仍有完整来源头 → 异常拦截；剥后无正文 → 异常流程（备用线恢复）。
    if (hasHeaderDump(a, heads)) throw abnormalAnswerError('header-dump');
    if (!(await answerHasProse(a))) throw abnormalAnswerError('empty');
    // 6 前置：剥头若改变了匹配依据，必须重新确认尾块满足条件。
    if (formBPlan && formBPlan.verified && echoContext) {
      const replan = planVerifiedEcho(a, echoContext);
      if (!replan.verified) throw abnormalAnswerError('header-dump');
      formBPlan = replan;
    }
  }
  // 6. 执行 Form A／Form B 清理；剪后无正文走异常流程（备用线恢复）。
  if (echoContext) {
    const cleaned = stripTrailingPromptEcho(a, echoContext);
    if (cleaned !== a) {
      a = cleaned;
      if (!(await answerHasProse(a))) throw abnormalAnswerError('empty');
    }
  }
  // 6b. 证明指导尾块剥离（第九轮跟进修复，GPT 裁决）：模型逐字回显了本轮
  // 注入的证明指导时精确剥尾；剥后无正文走异常流程；随后重新核验引用
  // （调用方在 validateFinalAnswer 之后对最终文本核验）。
  if (proofGuidance) {
    const stripped = stripGuidanceEcho(stripTrailingGuidance(a, proofGuidance), proofGuidance);
    if (stripped !== a) {
      a = stripped;
      if (!(await answerHasProse(a))) throw abnormalAnswerError('empty');
    }
  }
  // 7. 分隔符清理；对最终文本再次检查指令泄漏和有效正文。
  a = stripTrailingSeparators(a);
  if (isAbnormalAnswer(a, null)) throw abnormalAnswerError('instruction-leak');
  if (!(await answerHasProse(a))) throw new Error('模型返回了空回答');
  return a;
}

async function ask({ model, question, rawQuestion, imageUrl, deepThink, aiKey, endpoint, modelName, webSearch, searchKey, searchProvider, searchKeySource, historyMsgs, isBuiltinLine, kbUsed, echoContext, sentSources, maxTokens, proofGuidance, deadlineAt }) {
// Key 由调用方（ai.js 路由层）解析好再传进来：用户填了当前线路的 Key 就走用户线路，
// 没填就兜底走内置供应商的线路（供应商 + Key + 模型全套换过去）。这里不再直接读
// 环境变量 AI_API_KEY——问答用的 Key 绝不能顺手拿去搜（搜索有自己的 Key 和额度）。
// 例外：model='workers'（Cloudflare Workers AI）不用 Key，见 askWorkersAI。
// isBuiltinLine：路由层只在"当前走的是内置线路"时才传 true——只用来挑额度用完的
// 文案（内置线路用 BUILTIN_QUOTA_MESSAGE，自填线路用 USER_QUOTA_MESSAGE）。
// 备用链路已断开（2026-12-11 用户令）：主线路失败不再请求 Workers AI，见本文件
// WORKERS_AI_URL 上方的再接说明。
const key = aiKey || '';
const started = Date.now();
// 共同 deadline（2026-12-11 GPT 审稿第 3 项）：路由从请求开始计时传进来，
// 覆盖检索/搜索等前置处理；没传就从这里起算。两次尝试＋退避共享这个预算。
const budgetEnd = deadlineAt ?? (started + MAINLINE_RETRY_CONFIG.totalBudgetMs);

// 没 Key 就直说：演示的假答案已删，没 Key 问不了，别给假回答糊弄人
// （workers 模型不用 Key，不走这条）
if (!key && model !== 'workers') {
  throw new Error('还没填 AI Key：去设置 → AI 接口填好 Key 再提问');
}

let finalQuestion = question; // 搜索前缀只加进 finalQuestion，不改写入参 question
// 联网搜索（用户手动开关）：按 searchProvider 分发——用户自填的智谱 Key 走智谱，
// 内置 Key 按内置供应商走（智谱 / Gemini / OpenAI / DeepSeek），跟当前聊的是
// 哪个模型没关系。searchKey 没传（两边都没 Key）就不搜，searchError='no_key'。
// 搜索失败不重生成答案：只记 searchError、打日志，普通问答照常走。
let webSearched = false;
let searchError = null;
let newsMode = false;
let newsResults = [];
// 搜索只看用户原问题，不看拼了教材的 question：教材正文常带"今年/现在"这类
// 时效词（实测：数学必修一第 2 页就有"今年"），拿拼好的长串去判会把普通知识
// 问题误判成时效问题，搜回当天热点、还贴上新闻列表规则，答案就跑题了。
// rawQuestion 由调用方（ai.js）传原始问题；老调用方不传就回落到 question。
const qForSearch = (rawQuestion || question || '').trim();
// 图示协议注入分流（2026-12-10 GPT 方案 5 裁决）：按原问题 + 历史判定本题是
// 不是物理题，非物理题不注入协议；输出端再按同一策略拦截（见下面的 drop）。
const diagrams = shouldInjectDiagramProtocol(qForSearch, historyMsgs);
  // 第五轮：最终校验的附加上下文——尾部问答回显清理用 echoContext、资料头
  // 护栏用本轮 sentSources 的 headerText；用户明确要求复现资料头或来源清单时跳过护栏。
  const finalCheckOpts = () => ({
    echoContext: echoContext || null,
    sentSources: Array.isArray(sentSources) ? sentSources : [],
    skipHeaderGuard: /(来源清单|出处清单|列出.*来源|来源列表|引用清单|复现.*(资料头|来源头))/.test(qForSearch),
    // 第九轮跟进修复：本轮注入的证明指导（供 validateFinalAnswer 剥尾块用）。
    proofGuidance: proofGuidance || '',
  });
if (webSearch) {
if (!searchKey) {
searchError = 'no_key';
} else {
try {
const { results, timeSensitive } = await runSearch(qForSearch, { searchProvider, searchKey, modelName });
if (results.length) {
newsMode = timeSensitive && isNewsQuestion(qForSearch);
newsResults = results;
finalQuestion = buildSearchBlock(results) + question + (newsMode ? NEWS_JSON_RULES : (timeSensitive ? NEWS_OUTPUT_RULES : ''));
webSearched = true;
}
// results 为空 = 没搜到相关内容：不算失败，前端按 webSearched=false 提示即可
} catch (err) {
// 用户自填 Key 无效 → 提示失败，绝不悄悄切到站主付费（内置 Key 不在这里重试）；
// 内置 Key 失效 / 超时 / 其他失败 → 同样只提示失败，普通问答照常。
if (err && err.code === 'busy') searchError = 'busy';
else if (err && err.code === 'invalid_key' && searchKeySource === 'user') searchError = 'invalid_key';
else searchError = 'failed';
console.error('[web_search] 搜索失败，降级为普通问答：', err && err.message ? err.message : err);
}
}
}

// 有 Key：按供应商分发（模型名是前端传来的有效名：用户选的，深度思考换推理模型也在前端算好）
// 主线路失败直接抛错，不再自动改走 Workers AI（备用链路已断开，见再接说明）。
// 主线路或答案被最终校验判为异常（复写指令/length 截断）时，
// 报“本次回答生成异常，请重试”，不把异常正文当答案返回。
// 额度用完时报额度文案（isQuotaExhaustedError 判定），明说额度用完。
let answer;
let finishReason = null;
let fallback = false; // 备用链路已断开：恒为 false，字段保留供再接时恢复
try {
  // 主线路一时性失败（429/5xx/网络抖动）等一会重试 1 次（callMainLineWithRetry，
  // 与退避共享 budgetEnd 总预算）；最终校验（length 截断／指令复写）不在重试里——
  // 截断重试只会再截断。
  const runProvider = async (timeoutMs) => {
    switch (model) {
      case 'deepseek':
        return askDeepSeek({ question: finalQuestion, imageUrl, aiKey: key, modelName, deepThink: !!deepThink, historyMsgs, diagrams, timeoutMs });
      case 'gemini':
        return askGemini({ question: finalQuestion, imageUrl, aiKey: key, modelName, historyMsgs, diagrams, timeoutMs });
      case 'openai':
        return askOpenAI({ question: finalQuestion, imageUrl, aiKey: key, modelName, historyMsgs, diagrams, timeoutMs });
      case 'custom':
        return askCustom({ question: finalQuestion, imageUrl, aiKey: key, endpoint, modelName, deepThink: !!deepThink, historyMsgs, diagrams, maxTokens, timeoutMs });
      case 'gpt':
        // GPT 内置线路不接图（上游图片输入 502）：带图由路由层改走智谱兜底。
        return askGpt({ question: finalQuestion, aiKey: key, modelName, historyMsgs, diagrams, timeoutMs });
      case 'workers':
        return askWorkersAI({ question: finalQuestion, imageUrl, historyMsgs, diagrams, timeoutMs });
      default:
        throw new Error(`不支持的模型类型：${model}`);
    }
  };
  // 异常重生成一次（2026-12-11 Q12 首次提问直接失败）：最终校验判异常
  // （指令泄漏/资料头/空回答，length 截断除外）时旧逻辑直接报生成异常、
  // 用户须手动重问；模型时对时错，重生成一次大概率能过。只重生成 1 次，
  // 与一时性重试共享 budgetEnd 总预算；length 不重生成（截断重试只会再截断，
  // Q3 口径不变），契约错/额度错不重生成。
  for (let genAttempt = 1; ; genAttempt++) {
    try {
      ({ text: answer, finishReason } = await callMainLineWithRetry(runProvider, { deadlineAt: budgetEnd, attemptCapMs: FETCH_TIMEOUT_MS }));
      // 最终校验（第四轮 GPT 裁决 P0-3）：复写/length/空回答都在这里判。
      answer = await validateFinalAnswer(answer, finishReason, { newsMode, newsResults, diagrams, ...finalCheckOpts() });
      break;
    } catch (genErr) {
      const retryable = genErr && genErr.code === 'abnormal_answer' && genErr.reason !== 'length';
      if (!retryable || genAttempt >= 2 || budgetEnd - Date.now() <= 5000) throw genErr;
      console.error(`[mainline-retry] 最终校验异常（${genErr.reason || 'abnormal'}），重生成一次`);
    }
  }
} catch (err) {
  // 第六轮 GPT-A 裁决 7：调用契约错误是程序错误，不得用备用线掩盖，直接抛出。
  if (err && err.code === 'validate_contract') throw err;
  // 第九轮点 5：找词题主线 length 截断 → 直接返回找词拒答，不请求 Workers，
  // fallback=false；length 以外的 abnormal（泄漏／资料头／空回答）不分流。
  if (isWordFindLengthError(err, qForSearch)) {
    return { answer: wordFindLengthRefusal(imageUrl), thinkSeconds: Number(((Date.now() - started) / 1000).toFixed(1)), webSearched, searchError, fallback: false };
  }
  // 备用链路已断开（2026-12-11）：主线路失败不再请求 Workers AI。
  // 额度用完明说额度用完；其余主线路失败统一成生成异常（2026-12-11 GPT 审稿
  // 第 3 项）：前端就地显示、不重问、不留半截答案、不存档。原始上游错只写
  // 服务端日志，不抛给前端——OCR 等调用方 catch 到的也是同一句生成异常。
  if (isQuotaExhaustedError(err)) {
    throw new Error(isBuiltinLine ? BUILTIN_QUOTA_MESSAGE : USER_QUOTA_MESSAGE);
  }
  if (!err || err.message !== ABNORMAL_ANSWER_MESSAGE) {
    console.error('[ask] 主线路失败，转生成异常：', err && err.message ? err.message : err);
  }
  throw abnormalAnswerError();
}
  // 第七轮跟进 GPT 裁决包 3：找词硬门——validateFinalAnswer 清理之后、返回之前；
  // 不通过直接改拒答。备用链路已断开（2026-12-11），不再有备用答案过此门。
  const gate = checkWordFindAnswer(answer, { question: qForSearch, imageUrl, sentSources });
  if (!gate.ok) answer = gate.answer;
return { answer, thinkSeconds: Number(((Date.now() - started) / 1000).toFixed(1)), webSearched, searchError, fallback };
}

// ---------- 流式输出（SSE） ----------
// 人话：普通问答是等 AI 把整段写完、一次返回，前几秒界面一片黑、像卡住了。
// 流式是 AI 写一个词就推一个词，前端边收边显示，首字几百毫秒就出来。
// 协议：后端把上游的流原样透传成 SSE 事件（token 事件推词，done 事件收尾）。
// 各家流的格式不一样，但都是"一行一个 JSON"：
//   - OpenAI 兼容（DeepSeek/OpenAI/custom）：data: {"choices":[{"delta":{"content":"词"}}]}，结尾 data: [DONE]
//   - Gemini：data: {"candidates":[{"content":{"parts":[{"text":"词"}]}}]}
//   - Ollama：每行一个裸 JSON {"message":{"content":"词"},"done":false}，done:true 结束

// 从上游 JSON 里抠出本行新出的词（纯函数，可单测）
function extractOpenAIDelta(d) { return d?.choices?.[0]?.delta?.content || ''; }
function extractGeminiText(d) {
  const parts = d?.candidates?.[0]?.content?.parts || [];
  return parts.map((x) => x.text || '').join('');
}
function extractOllamaText(d) { return d?.message?.content || ''; }

// 把上游响应体一行行读出来，每行解析后把新词交给 onToken。
// 中途断行（一个 JSON 被拆到两个 TCP 包）用 buf 拼起来再解析，不丢词。
// 返回最后一行带出的 finish_reason（第四轮 GPT 裁决 P0-3：流式也要保留
// 供应商结束原因，供最终校验判 length 截断）；没有就返回 null。
async function pumpSseStream(res, extract, onToken) {
  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  let buf = '';
  let finishReason = null;
  // 正常收尾信号（[DONE] / finish_reason / Ollama done:true /
  // Responses response.completed）：一个都没收到就 EOF 是上游中途
  // 断流，半截答案绝不能当完整答案存档（旧逻辑直接 return，
  // 截断回答被当 done 发给前端）。见函数尾的 incomplete 抛错。
  let sawTerminal = false;
  const noteTerminal = (d) => {
    if (d && (d.done === true || d.type === 'response.completed')) sawTerminal = true;
  };
  // 记下每行的 finish_reason（2026-12-10 验收 Q7/Q9 定位用）：上游返回零
  // content 且不报错时，只有这里能看到它是过滤、截断还是正常结束。
  // 只有带 finish_reason 的行（一般是最后一行）才记，不逐词刷日志。
  const noteFinish = (d) => {
    let fr = d && (d.choices?.[0]?.finish_reason || d.candidates?.[0]?.finishReason || d.done_reason);
    // Responses 接口（GPT 线路）：response.incomplete 带 incomplete_details.reason，
    // max_output_tokens 截断映射成 'length'，与 chat/completions 同口径判截断。
    if (!fr && d && d.type === 'response.incomplete') {
      fr = d.response?.incomplete_details?.reason === 'max_output_tokens' ? 'length' : 'incomplete';
    }
    if (fr) { finishReason = fr; sawTerminal = true; console.error('[stream] finish_reason:', fr); }
  };
  // 流内 error 行（2026-12-11）：Ollama 中途推 {"error":"..."}、OpenAI 兼容
  // 推 {"error":{"message":...}}、Gemini 推 {"error":{...}} 时，旧逻辑被
  // extract 吞成空文本，最终当空答案或静默截断。统一抛错走生成失败
  // （上层 askStream 按一时性/异常分流），不把半截当完整答案。
  const throwIfStreamError = (d) => {
    if (!d) return;
    // Responses 接口（GPT 线路）的失败事件：type='error' 或 'response.failed'，
    // 错误在 d.error / d.response.error 里；只取 message/code，绝不带 Key。
    const respErr = d.type === 'response.failed' ? d.response?.error : null;
    const raw = d.error || respErr;
    // Responses incomplete（非 max_output_tokens 截断）：上游中断类不完整，
    // 不能当成功答案返回——抛错走重试/兜底（审稿 P1）。length 截断由
    // noteFinish 记 finishReason，最终校验判异常后同样触发兜底。
    if (d.type === 'response.incomplete'
      && d.response?.incomplete_details?.reason !== 'max_output_tokens') {
      const err = new Error('上游流式接口报错：回答不完整');
      err.code = 'incomplete';
      throw err;
    }
    if (!raw && d.type !== 'error') return;
    const detail = typeof raw === 'string' ? raw : (raw?.message || raw?.code || d.message || '上游流式接口报错');
    const err = new Error(`上游流式接口报错：${detail}`);
    const code = (raw && typeof raw === 'object' && raw.code) || d.code;
    if (code) err.code = String(code);
    throw err;
  };
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      buf += decoder.decode(value, { stream: true });
      let nl;
      while ((nl = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, nl).trim();
        buf = buf.slice(nl + 1);
        if (!line || line.startsWith(':')) continue; // 空行 / 心跳注释
        const payload = line.startsWith('data:') ? line.slice(5).trim() : line;
        if (payload === '[DONE]') return finishReason;
        let d;
        try { d = JSON.parse(payload); } catch { continue; } // 半行 JSON 等下一包拼全
        throwIfStreamError(d);
        noteFinish(d);
        noteTerminal(d);
        const text = extract(d);
        if (text) onToken(text);
      }
    }
    // 尾巴上没换行符的最后一行（Ollama 偶尔这样）也别丢
    const tail = (buf + decoder.decode()).trim();
    if (tail && !tail.startsWith(':')) {
      const payload = tail.startsWith('data:') ? tail.slice(5).trim() : tail;
      if (payload === '[DONE]') sawTerminal = true;
      else if (payload) {
        try {
          const d = JSON.parse(payload);
          throwIfStreamError(d);
          noteFinish(d);
          noteTerminal(d);
          const text = extract(d); if (text) onToken(text);
        } catch (e) { if (e && /上游流式接口报错/.test(e.message || '')) throw e; }
      }
    }
  } finally {
    try { reader.releaseLock(); } catch {}
  }
  if (!sawTerminal) {
    // EOF 无收尾信号：上游断连/代理掐流。标一时性（UND_ERR_SOCKET
    // 在 isTransientProviderError 名单里），GPT 路由层 reset 后切智谱兜底
    // （非 GPT 线前端保留半截报中断），而不是把半截当完整答案。
    const err = new Error('上游流式接口中断：未收到结束信号');
    err.code = 'UND_ERR_SOCKET';
    throw err;
  }
  return finishReason;
}

// OpenAI 兼容接口的流式调用：body 里加 stream:true，上游就按行推词
async function streamOpenAICompatible({ url, body, headers, name, onToken, timeoutMs = 120000 }) {
  const res = await fetchWithSafeRedirects(url, {
    method: 'POST',
    headers,
    body: JSON.stringify({ ...body, stream: true }),
    // 流式回答整体可能超过 60 秒（长回答边写边推），单次上限 120 秒；
    // 重试时由总预算再收紧（见 callMainLineWithRetry 的 deadline）。
    signal: AbortSignal.timeout(timeoutMs),
  });
  if (!res.ok) throw await providerError(res, name);
  return pumpSseStream(res, extractOpenAIDelta, onToken);
}

async function streamDeepSeek({ question, imageUrl, aiKey, modelName, deepThink, historyMsgs, onToken, diagrams = true, timeoutMs = 120000 }) {
  return streamOpenAICompatible({
    url: 'https://api.deepseek.com/chat/completions',
    body: openAICompatibleBody({ modelName: modelName || 'deepseek-flash', question, imageUrl, thinking: deepThink ? 'enabled' : 'disabled', history: historyMsgs, diagrams }),
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${aiKey}` },
    name: 'DeepSeek',
    onToken,
    timeoutMs,
  });
}

async function streamOpenAI({ question, imageUrl, aiKey, modelName, historyMsgs, onToken, diagrams = true, timeoutMs = 120000 }) {
  return streamOpenAICompatible({
    url: 'https://api.openai.com/v1/chat/completions',
    body: openAICompatibleBody({ modelName: modelName || 'gpt-4o-mini', question, imageUrl, history: historyMsgs, diagrams }),
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${aiKey}` },
    name: 'OpenAI',
    onToken,
    timeoutMs,
  });
}

async function streamGemini({ question, imageUrl, aiKey, modelName, historyMsgs, onToken, diagrams = true, timeoutMs = 120000 }) {
  const model = modelName || 'gemini-2.0-flash';
  const parts = [{ text: question }];
  if (imageUrl) {
    if (/^https?:\/\//.test(imageUrl)) {
      parts.push({ fileData: { mimeType: 'image/jpeg', fileUri: imageUrl } });
    } else if (/^data:image\/(\w+);base64,/.test(imageUrl)) {
      const m = imageUrl.match(/^data:image\/(\w+);base64,(.+)$/);
      parts.push({ inlineData: { mimeType: `image/${m[1]}`, data: m[2] } });
    } else {
      parts.push({ text: `（附带图片：${imageUrl}，请结合图片回答）` });
    }
  }
  const res = await fetchWithSafeRedirects(
    `https://generativelanguage.googleapis.com/v1beta/models/${model}:streamGenerateContent?alt=sse&key=${aiKey}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(withPhysicsDiagrams({
        systemInstruction: { parts: [{ text: GEMINI_SYSTEM_PROMPT }] },
        contents: geminiContents(historyMsgs, parts),
      }, diagrams)),
      signal: AbortSignal.timeout(timeoutMs),
    }
  );
  if (!res.ok) throw await providerError(res, 'Gemini');
  return pumpSseStream(res, extractGeminiText, onToken);
}

async function streamCustom({ question, imageUrl, aiKey, endpoint, modelName, deepThink, historyMsgs, onToken, diagrams = true, maxTokens, timeoutMs = 120000 }) {
  const { url, format } = await resolveCustomEndpoint(endpoint);
  const headers = { 'Content-Type': 'application/json' };
  if (aiKey) headers.Authorization = `Bearer ${aiKey}`;
  if (format === 'ollama') {
    // Ollama：stream:true 后按行推裸 JSON，不带 data: 前缀，done:true 结束
    const res = await fetchWithSafeRedirects(url, {
      method: 'POST',
      headers,
      body: JSON.stringify({ model: modelName || 'llama3', messages: await ollamaMessages({ question, imageUrl, historyMsgs, diagrams }), stream: true }),
      signal: AbortSignal.timeout(timeoutMs),
    });
    if (!res.ok) throw await providerError(res, '自定义接口');
    return pumpSseStream(res, extractOllamaText, onToken);
  }
  // 深度思考 + 智谱线路：加 thinking 开关（与 askCustom 同款）
  const openAiBody = openAICompatibleBody({ modelName: modelName || 'custom', question, imageUrl, history: historyMsgs, diagrams });
  if (deepThink && String(endpoint || '').includes('bigmodel.cn')) openAiBody.thinking = { type: 'enabled' };
  // 第九轮跟进修复（GPT 裁决）：内置 glm-4v-flash 显式输出上限，与 askCustom 同款。
  if (typeof maxTokens === 'number' && maxTokens > 0) openAiBody.max_tokens = maxTokens;
  return streamOpenAICompatible({
    url,
    body: openAiBody,
    headers,
    name: '自定义接口',
    onToken,
    timeoutMs,
  });
}

// 流式统一入口：与 ask() 同款分发，只是把回答一个词一个词推给 onToken；
// 返回 { answer, thinkSeconds, webSearched }（answer 是全量文本，路由拿它存档）。
async function askStream({ model, question, rawQuestion, imageUrl, deepThink, aiKey, endpoint, modelName, webSearch, searchKey, searchProvider, searchKeySource, historyMsgs, onToken, onStatus, onPartial, onReset, isBuiltinLine, kbUsed, echoContext, sentSources, maxTokens, proofGuidance, deadlineAt }) {
  // Key 由调用方（ai.js 路由层）解析好再传进来，见 ask() 里的注释；这里不再直接读环境变量。
  // 例外：model='workers'（Cloudflare Workers AI）不用 Key。
  // isBuiltinLine：只用来挑额度用完的文案（见 ask()）；备用链路已断开，不再请求 Workers AI。
  const key = aiKey || '';
  const started = Date.now();
  // 共同 deadline（同 ask）：路由从请求开始计时传进来；没传就从这里起算。
  const budgetEnd = deadlineAt ?? (started + MAINLINE_RETRY_CONFIG.totalBudgetMs);
  let answer = '';
  let fallback = false; // 备用链路已断开：恒为 false，字段保留供再接时恢复
  // 新闻结构化时逐条推：模型出 JSON，写完一条就校验渲染一条推给前端，
  // 首条约 4 秒就出现，不用干等 20 秒才一次性出全文（用户嫌"好慢"的根因：
  // 以前出完才统一渲染，前面只显示"正在回答…"）。
  // 前端收到 partial 是整体替换占位消息（不是追加），最终 done 的答案与
  // 最后一条 partial 一致，不会重复、不会跳变。
  let newsMode = false;
  let newsResults = [];
  let lastPartial = '';
  // 词直接原样透传给前端：前端流式渲染用 splitPhysicsDiagrams(streaming:true)
  // 隐藏待定的图示协议（未闭合围栏、尾部裸 JSON 都不展示），图示闭合后再画；
  // 后端在这里扣住图示词会破坏前端的增量图示解析，也与既有测试约定的 token
  // 契约冲突，故不扣。收尾时 done 事件带最终答案整体替换。
  let pushedTokens = false;
  // 第七轮跟进 GPT 裁决包 3：找词题暂存候选文本，终检通过后再一次性推（终检前不推给前端）。
  let bufferWordFind = false;
  const emit = (t) => {
    answer += t;
    if (newsMode) {
      const partial = extractNewsPartial(answer, newsResults);
      if (partial && partial !== lastPartial) { lastPartial = partial; if (onPartial) onPartial(partial); }
      return;
    }
    if (bufferWordFind) return;
    onToken && onToken(t);
    pushedTokens = true;
  };
  // onReset：备用链路断开后不再触发（原来是切备用前通知前端清空半截内容）；
  // 前端回调保留，再接时恢复。没推过词时本来也不用通知。

  // 没 Key 就直说，不推假词（workers 模型不用 Key，不走这条）
  if (!key && model !== 'workers') {
    throw new Error('还没填 AI Key：去设置 → AI 接口填好 Key 再提问');
  }

  let finalQuestion = question;
  let webSearched = false;
  let searchError = null;
  // 联网搜索：按 searchProvider 分发（见 ask 里的注释）；搜索只看用户原问题（rawQuestion）。
  const qForSearch = (rawQuestion || question || '').trim();
  bufferWordFind = isWordFindQuestion(qForSearch);
  // 图示协议注入分流（同 ask()）：按原问题 + 历史判定，非物理题不注入。
  const diagrams = shouldInjectDiagramProtocol(qForSearch, historyMsgs);
  // 第五轮：最终校验的附加上下文——尾部问答回显清理用 echoContext、资料头
  // 护栏用本轮 sentSources 的 headerText；用户明确要求复现资料头或来源清单时跳过护栏。
  const finalCheckOpts = () => ({
    echoContext: echoContext || null,
    sentSources: Array.isArray(sentSources) ? sentSources : [],
    skipHeaderGuard: /(来源清单|出处清单|列出.*来源|来源列表|引用清单|复现.*(资料头|来源头))/.test(qForSearch),
    // 第九轮跟进修复：本轮注入的证明指导（供 validateFinalAnswer 剥尾块用）。
    proofGuidance: proofGuidance || '',
  });
  if (webSearch) {
    if (!searchKey) {
      searchError = 'no_key';
    } else {
      try {
        if (onStatus) onStatus('正在联网搜索…');
        const { results, timeSensitive } = await runSearch(qForSearch, { searchProvider, searchKey, modelName });
        if (results.length) {
          newsMode = timeSensitive && isNewsQuestion(qForSearch);
          newsResults = results;
          finalQuestion = buildSearchBlock(results) + question + (newsMode ? NEWS_JSON_RULES : (timeSensitive ? NEWS_OUTPUT_RULES : ''));
          webSearched = true;
          if (onStatus) onStatus(newsMode ? '正在整理新闻…' : '正在回答…');
        }
      } catch (err) {
        // 分类与 ask() 同款：用户 Key 无效才报 invalid_key，绝不悄悄切内置重试；其他失败只报 failed。
        if (err && err.code === 'busy') searchError = 'busy';
        else if (err && err.code === 'invalid_key' && searchKeySource === 'user') searchError = 'invalid_key';
        else searchError = 'failed';
        console.error('[web_search] 搜索失败，降级为普通问答：', err && err.message ? err.message : err);
      }
    }
  }

  // 模型名是前端传来的有效名，直接分发
  // 主线路失败直接抛错，不再自动改走 Workers AI（备用链路已断开，见再接说明）。
  // 最终校验与 ask() 共用（第四轮 GPT 裁决 P0-3）：复写/length/空回答都在
  // validateFinalAnswer 里判，抛错后由 catch 直接抛出（不再走 Workers 备用）。
  let streamFinishReason = null;
  // 异常重生成一次（同 ask()，2026-12-11 Q12 首次直接失败）：最终校验判
  // 异常（length 除外）或已推词后流一时性中断时，reset 前端半截内容后
  // 重生成 1 次，共享 budgetEnd；旧逻辑这两类都直接报生成异常须手动重问。
  for (let genAttempt = 1; ; genAttempt++) {
  try {
    // 流式重试：只在一时性失败且本轮还没攒过任何词时重试——失败发生在首词
    // 之前（典型如 429）才安全；已推半截内容由外层 genAttempt reset 后重生成。
    // word-find 缓冲模式下 answer 也会累积（未推前端），同样以 answer 为准。
    for (let attempt = 1; ; attempt++) {
      const remaining = budgetEnd - Date.now();
      if (remaining <= 0) throw abnormalAnswerError(); // 总预算耗尽：按生成异常返回
      const timeoutMs = Math.min(120000, remaining);
      const budgetCapped = remaining < 120000; // 这次尝试的超时被总预算封顶
      try {
        switch (model) {
          case 'deepseek':
            streamFinishReason = await streamDeepSeek({ question: finalQuestion, imageUrl, aiKey: key, modelName, deepThink: !!deepThink, historyMsgs, onToken: emit, diagrams, timeoutMs });
            break;
          case 'gemini':
            streamFinishReason = await streamGemini({ question: finalQuestion, imageUrl, aiKey: key, modelName, historyMsgs, onToken: emit, diagrams, timeoutMs });
            break;
          case 'openai':
            streamFinishReason = await streamOpenAI({ question: finalQuestion, imageUrl, aiKey: key, modelName, historyMsgs, onToken: emit, diagrams, timeoutMs });
            break;
          case 'custom':
            streamFinishReason = await streamCustom({ question: finalQuestion, imageUrl, aiKey: key, endpoint, modelName, deepThink: !!deepThink, historyMsgs, onToken: emit, diagrams, maxTokens, timeoutMs });
            break;
          case 'gpt':
            streamFinishReason = await streamGpt({ question: finalQuestion, aiKey: key, modelName, historyMsgs, onToken: emit, diagrams, timeoutMs });
            break;
          case 'workers': {
            const w0 = await askWorkersAI({ question: finalQuestion, imageUrl, historyMsgs, diagrams, timeoutMs });
            streamFinishReason = w0.finishReason;
            emit(w0.text);
            break;
          }
          default:
            throw new Error(`不支持的模型类型：${model}`);
        }
        break;
      } catch (streamErr) {
        if (budgetCapped && streamErr && streamErr.name === 'TimeoutError') throw abnormalAnswerError();
        if (attempt >= MAINLINE_RETRY_CONFIG.maxAttempts || !isTransientProviderError(streamErr) || answer !== '' || pushedTokens) throw streamErr;
        const waitMs = streamErr.retryAfterMs ?? MAINLINE_RETRY_CONFIG.delayMs;
        if (Date.now() + waitMs >= budgetEnd) throw abnormalAnswerError(); // 等待超过剩余预算就结束
        console.error(`[mainline-retry] 流式主线路一时性失败（第 ${attempt} 次），${waitMs}ms 后重试：`, streamErr && streamErr.message ? streamErr.message : streamErr);
        await sleep(waitMs);
      }
    }
    answer = await validateFinalAnswer(answer, streamFinishReason, { newsMode, newsResults, diagrams, ...finalCheckOpts() });
    break;
  } catch (err) {
    const retryable = err && err.code === 'abnormal_answer' && err.reason !== 'length';
    if (retryable && genAttempt < 2 && budgetEnd - Date.now() > 5000 && !isWordFindLengthError(err, qForSearch)) {
      console.error(`[mainline-retry] 流式生成异常（${(err && (err.reason || err.message)) || 'unknown'}），reset 后重生成一次`);
      answer = '';
      pushedTokens = false;
      lastPartial = '';
      streamFinishReason = null;
      if (onReset) onReset();
      continue;
    }
    // 第六轮 GPT-A 裁决 7：调用契约错误是程序错误，不得用备用线掩盖，直接抛出。
    if (err && err.code === 'validate_contract') throw err;
    // 第九轮点 5：找词题主线 length 截断 → 直接拒答，不请求 Workers。
    // 找词题默认先缓存输出（bufferWordFind），半截内容一般未推送；若已推送，
    // 拒答前先发 reset，不能让截断词表短暂显示。
    if (isWordFindLengthError(err, qForSearch)) {
      if (pushedTokens && onReset) onReset();
      return { answer: wordFindLengthRefusal(imageUrl), thinkSeconds: Number(((Date.now() - started) / 1000).toFixed(1)), webSearched, searchError, fallback: false };
    }
    // 备用链路已断开（2026-12-11）：主线路失败不再请求 Workers AI。
    // 额度用完明说额度用完；其余主线路失败统一成生成异常（2026-12-11 GPT 审稿
    // 第 3 项）：前端就地显示、不重问、不留半截答案、不存档。原始上游错只写
    // 服务端日志，不抛给前端。
    if (isQuotaExhaustedError(err)) {
      throw new Error(isBuiltinLine ? BUILTIN_QUOTA_MESSAGE : USER_QUOTA_MESSAGE);
    }
    if (!err || err.message !== ABNORMAL_ANSWER_MESSAGE) {
      console.error('[ask] 主线路失败，转生成异常：', err && err.message ? err.message : err);
    }
    throw abnormalAnswerError();
  }
  }
  // 第七轮跟进 GPT 裁决包 3：找词硬门（同 ask）；找词题终检通过后再一次性推词。
  const gate = checkWordFindAnswer(answer, { question: qForSearch, imageUrl, sentSources });
  if (!gate.ok) answer = gate.answer;
  if (bufferWordFind && !newsMode && answer) {
    if (onToken) onToken(answer);
    pushedTokens = true;
  }
  // 新闻逐条推的 partial 已经把内容显示完了，这里不用再 onToken 全文推一次——
  // 推了前端会追加重复；done 事件照常带最终答案，前端整体替换一次收尾。
  return { answer, thinkSeconds: Number(((Date.now() - started) / 1000).toFixed(1)), webSearched, searchError, fallback };
}


// 相关性二分类直调（2026-12-10 关卡 V2 用）：直接 POST 内置线路的 chat
// completions，不带 system、不经 ask()——321288d 的教训：ask() 会在系统
// 提示词里追加家教提示词 + 物理图示协议，离线验证却是不带 system 的裸调用；
// 复现对照支持 system 提示词是线上大面积误拒的最强主因候选（无 system 真题
// 放行 11–10/13，带线上 system 7/13，只带家教提示词 0/5），但不能坐实为
// 唯一原因，也不能简化成“多了多少字”——内容、指令优先级和任务冲突才是关键。
// 调用失败、Key 未配、非 OpenAI 兼容线路、超时时返回 ''（调用方一律放行，
// 不阻塞问答）。
// 提示词 V5（2026-12-10 GPT 方案 1 裁决）：V4 问“能不能用 14 本必修课本里的
// 知识回答”，把“高中学习任务”错当成“14 本必修教材能直接回答”——查单词、
// 查表格、找练习册题目、追问上文这类学习任务会被误拒。V5 改按学习任务判断，
// 支持“是／否／待澄清”完整标签：高中学习任务都算（哪怕课本里没有现成答案），
// 大学内容、时事、天气、新闻、生活常识、购票订票不算；指代不明、
// 缺关键信息、单看本题判断不了的回“待澄清”。temperature 0。
// 提示词 V6（2026-12-11 关卡误拒答修复，星驰 GPT 裁决 A 采纳）：V5 写
// “选修内容不算”已过时——33 本课本全入库（必修 14＋选择性必修 19），
// 选修课文细节题被分类器判“否”误拒（如带“今年”的课文题先被时效词
// 跳过检索、再被这条判否）。V6 删“选修内容不算”，改明“必修和选择性
// 必修课本都算”，并加一条课文细节正例（《赤壁赋》客人吹什么乐器类，
// 不用被误拒的原题，避免只对原题过拟合）。
// 注意：提示词是离线验证过的同一文本，改动须同步重跑离线关卡检查。
const RELEVANCE_GATE_PROMPT = '判断下面的问题是不是中国高中学习问题（语文、数学、英语、物理、化学、生物高中内容）。高中学习任务都算，哪怕课本里没有现成答案（查单词、查表格、找练习册题目、追问上文都算）；必修和选择性必修课本都算；大学内容、时事、天气、新闻、生活常识、购票订票不算。只回一个字：是、否 或 待澄清。指代不明、缺关键信息、单看本题判断不了的回“待澄清”。\n\n例子：\n问题：牛顿第一定律的内容是什么？\n是\n问题：牛顿是哪一年出版《自然哲学的数学原理》的？\n是\n问题：课本里那台洗衣机的脱水转速是多少？\n是\n问题：demand 的音标是什么？\n是\n问题：∫x²dx 等于多少？\n是\n问题：《赤壁赋》里客人吹的是什么乐器？\n是\n问题：练习册上找单词\n待澄清\n问题：那它的表示方法有哪些\n待澄清\n问题：今天天气怎么样？\n否\n问题：帮我订一张明天去北京的高铁票。\n否\n问题：什么是 SN2 反应机理？\n否\n问题：拉格朗日中值定理的内容是什么？\n否\n\n问题：';
const GATE_API_TIMEOUT_MS = 15000;
// 关卡请求体（纯函数，可单测）：messages 里只有 user 一条，不带 system——
// 这是与离线验证同一请求体的关键，ask()/openAICompatibleBody 绝不能插手。
function buildGateRequestBody(question, model) {
  return {
    model,
    temperature: 0,
    messages: [{ role: 'user', content: RELEVANCE_GATE_PROMPT + String(question || '').trim() }],
  };
}
async function classifyRelevance(question, builtin) {
  if (!builtin || !builtin.apiKey) return '';
  const provider = String(builtin.provider || '');
  if (provider !== 'custom' && provider !== 'deepseek' && provider !== 'openai') return '';
  try {
    const { url } = await resolveCustomEndpoint(builtin.endpoint);
    const res = await fetchWithSafeRedirects(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${builtin.apiKey}` },
      body: JSON.stringify(buildGateRequestBody(question, builtin.model)),
      signal: AbortSignal.timeout(GATE_API_TIMEOUT_MS),
    });
    if (!res.ok) return '';
    const data = await res.json();
    return data?.choices?.[0]?.message?.content || '';
  } catch {
    return '';
  }
}

module.exports = { ask, askStream, listModels, isTimeSensitive, isNewsQuestion, stripTrailingSeparators, classifyRelevance, REFUSAL_ANSWER, answerHasProse, hasProseText, ABNORMAL_ANSWER_MESSAGE, BUILTIN_QUOTA_MESSAGE, USER_QUOTA_MESSAGE, MAINLINE_RETRY_CONFIG };
// 导出纯函数供自动化测试
module.exports._test = { WORKERS_AI_URL, resolveCustomEndpoint, assertSafeEndpoint, isBlockedIp, extractOpenAIDelta, extractGeminiText, extractOllamaText, pumpSseStream, openAICompatibleBody, normalizeModelIds, sanitizeHistory, geminiContents, fetchWithSafeRedirects, loadOllamaImage, ollamaMessages, isTimeSensitive, isNewsQuestion, buildSearchQuery, buildSearchBlock, normalizePublishDate, NEWS_OUTPUT_RULES, NEWS_JSON_RULES, renderNewsAnswer, extractNewsPartial, readPartialField, validateNewsItems, formatNewsAnswer, stripUnbalancedQuotes, stripTrailingSeparators, todayZh, todayISO, searchForQuestion, runSearch, searchWithGemini, searchWithOpenAI, searchWithDeepSeek, MODELS_TIMEOUT_MS, parseWorkersAIResponse, askWorkersAI, answerHasProse, classifyRelevance, buildGateRequestBody, RELEVANCE_GATE_PROMPT, hasProseText, dropDiagramFences, shouldInjectDiagramProtocol, isAbnormalAnswer, validateFinalAnswer, isWordFindQuestion, WORD_FIND_REFUSAL, WORD_FIND_REFUSAL_NO_IMAGE, wordFindLengthRefusal, isWordFindLengthError, extractLetterMatrices, locateWordInMatrix, extractClaimedWords, checkWordFindAnswer, stripTrailingPromptEcho, stripTrailingEchoCore, stripTrailingGuidance, stripGuidanceEcho, planVerifiedEcho, hasInstructionLeak, FORM_B_TAIL_SENTENCE, hasHeaderDump, stripHeaderDumpLines, ABNORMAL_ANSWER_MESSAGE, BUILTIN_QUOTA_MESSAGE, USER_QUOTA_MESSAGE, isQuotaExhaustedError, isTransientProviderError, callMainLineWithRetry, MAINLINE_RETRY_CONFIG, providerError, abnormalAnswerError, INJECTED_INSTRUCTION_SENTENCES, SYSTEM_TASK_REQUIREMENTS, GEMINI_SYSTEM_PROMPT, assertSentSourcesShape, askCustom, streamCustom, gptResponsesBody, extractResponsesDelta, askGpt, streamGpt, GPT_RESPONSES_URL };
