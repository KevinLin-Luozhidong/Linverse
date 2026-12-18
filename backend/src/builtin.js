// 内置供应商 + Key：环境变量 AI_API_PROVIDER（默认 custom=智谱）+ AI_API_KEY。
// 人话：以前内置只有一把智谱 Key 写死在环境变量里；现在内置是一对——
// "哪家供应商 + 那家的 Key"。换内置 Key 时连同它所属的供应商一起换，
// AI_API_KEY 始终是该供应商的 Key（比如换成 DeepSeek，就把 AI_API_PROVIDER
// 改成 deepseek、AI_API_KEY 换成 DeepSeek 的 Key）。
// 问答兜底与联网搜索都按这里的供应商分发，不写死任何一家。
const BUILTIN_LINES = {
  // custom = 智谱：聊天走 OpenAI 兼容接口，搜索走 web_search
  custom: { provider: 'custom', endpoint: 'https://open.bigmodel.cn/api/paas/v4', model: 'glm-4v-flash', search: 'zhipu' },
  // Gemini：聊天走 generateContent，搜索走 Google Search grounding
  gemini: { provider: 'gemini', endpoint: 'https://generativelanguage.googleapis.com/v1beta', model: 'gemini-2.0-flash', search: 'gemini' },
  // OpenAI：聊天走 chat/completions，搜索走 Responses API 的 web_search 工具
  openai: { provider: 'openai', endpoint: 'https://api.openai.com/v1', model: 'gpt-4o-mini', search: 'openai' },
  // DeepSeek：聊天走 chat/completions，搜索走独立 Search API（/v1/tools/search，
  // 官方文档 2026-10-17 上线；不是对话里的 web_search 工具，是单独调的接口）
  deepseek: { provider: 'deepseek', endpoint: 'https://api.deepseek.com/v1', model: 'deepseek-chat', search: 'deepseek' },
};

// 环境变量里的写法容错：'zhipu' 当 'custom'；大小写、首尾空格不敏感；
// 填了不认识的值回落到智谱，不让一个拼错的变量把全站问答搞挂。
function normalizeBuiltinProvider(p) {
  const v = String(p || '').trim().toLowerCase();
  if (v === 'zhipu' || v === 'custom') return 'custom';
  if (BUILTIN_LINES[v]) return v;
  return 'custom';
}

function getBuiltinLine() {
  const provider = normalizeBuiltinProvider(process.env.AI_API_PROVIDER);
  const line = BUILTIN_LINES[provider];
  return {
    provider: line.provider,
    endpoint: line.endpoint,
    model: line.model,
    search: line.search,
    apiKey: process.env.AI_API_KEY || '',
  };
}

// GPT 内置线路（2026-12-18 用户改令：GPT 替换智谱成为默认主答模型）。
// 人话：GPT 走 Jarvis 公益站的 Responses 接口，Key 是专门给 Linverse 新建的
// 一把（站内名 linverse-gpt，带 $200 额度上限），只存服务端环境变量
// GPT_API_KEY，绝不进前端。智谱内置线路（上面 getBuiltinLine）不删，
// 留作备选行 + GPT 限额/失败/带图时的自动兜底，保证站点永不断答。
// 模型名可由 GPT_MODEL 环境变量覆盖（gpt-6.3-astra 恢复供应后改它即可，
// 不用改代码）；默认 gpt-6.1-sol（2026-12-18 实测可用，6.3 仍暂停供应）。
function getGptLine() {
  return {
    provider: 'gpt',
    endpoint: 'https://jarvisai.to/v1',
    model: (process.env.GPT_MODEL || '').trim() || 'gpt-6.1-sol',
    apiKey: process.env.GPT_API_KEY || '',
  };
}

module.exports = { BUILTIN_LINES, normalizeBuiltinProvider, getBuiltinLine, getGptLine };
