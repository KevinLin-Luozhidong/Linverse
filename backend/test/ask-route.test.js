// /ask 路由回归测试：doKb 作用域 P0 回归（2026-11-28）
// 6f566f0 把 const doKb 声明在了 if (isStream) 块里，块外的 if (doKb) 读不到，
// 所有问答都报 doKb is not defined、线上聊天全挂。本测试用桩模块调真实 handler，
// 覆盖 doKb=true / false 两条分支，不碰数据库、不调外部接口。
// 跑法：npm test（node --test，每个测试文件独立进程，桩不会漏到别的测试）
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

// 先拿真实的 isTimeSensitive：doKb 的判断逻辑必须走真实现
const realProviders = require('../src/ai/providers.js');

// 桩掉 dao / providers / kb：路由 require 时拿到的是这些桩
// isSmallTalk 用真实函数（纯函数）：doKb 的寒暄判断必须走真实现
// 关卡桩：ask 按问题区分——含"能不能用中国高中必修课本"的是相关性关卡调用
// （V4 提示词），返回 stubGateAnswer（默认"是"）；其余是正常问答，返回"桩回答"。
const realKb = require('../src/routes/kb.js');
let stubGateAnswer = '是';
function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}
stubModule(require.resolve('../src/db/dao.js'), {
  getSettings: async () => ({}),
  getConversation: async () => ({ id: 1 }),
  createConversation: async () => ({ id: 99 }),
  addMessage: async () => ({}),
});
stubModule(require.resolve('../src/ai/providers.js'), {
  ask: async ({ question }) => {
    if (String(question || '').includes('能不能用中国高中必修课本')) {
      if (stubGateAnswer instanceof Error) throw stubGateAnswer;
      return { answer: stubGateAnswer, thinkSeconds: 0, webSearched: false };
    }
    return { answer: '桩回答', thinkSeconds: 0, webSearched: true };
  },
  askStream: async () => ({ answer: '桩回答', thinkSeconds: 0, webSearched: false }),
  listModels: async () => [],
  isTimeSensitive: realProviders.isTimeSensitive,
  isNewsQuestion: realProviders.isNewsQuestion,
  stripTrailingSeparators: realProviders.stripTrailingSeparators,
});
stubModule(require.resolve('../src/routes/kb.js'), {
  searchKbContext: async () => ({ context: '教材块', refs: [], faq: null }),
  buildRetrievalQuery: (q) => q,
  isSmallTalk: realKb.isSmallTalk,
});

const router = require('../src/routes/ai.js');

function findAskHandler() {
  const layer = router.stack.find((l) => l.route && l.route.path === '/ask');
  assert.ok(layer, '找不到 /ask 路由');
  return layer.route.stack[0].handle; // ah() 包过的 handler
}

function mockRes() {
  const res = {
    statusCode: 200,
    jsonBody: null,
    status(c) { this.statusCode = c; return this; },
    json(b) { this.jsonBody = b; return this; },
    writeHead() {}, write() {}, end() {},
  };
  return res;
}

describe('/ask 路由 doKb 作用域回归', () => {
  it('时效问题＋联网搜索（doKb=false）不抛错、正常返回答案', async () => {
    const handle = findAskHandler();
    const req = { body: { profileId: '3', question: '今日新闻', webSearch: true, searchKey: 'x', useKb: true, historyMsgs: [] } };
    const res = mockRes();
    let err = null;
    await handle(req, res, (e) => { err = e; });
    assert.equal(err, null, err && err.message);
    assert.ok(res.jsonBody && typeof res.jsonBody.answer === 'string');
    assert.equal(res.jsonBody.kbUsed, false);
  });

  it('普通问题＋查课本（doKb=true）不抛错、正常返回答案', async () => {
    const handle = findAskHandler();
    const req = { body: { profileId: '3', question: '集合的定义是什么', useKb: true, historyMsgs: [] } };
    const res = mockRes();
    let err = null;
    await handle(req, res, (e) => { err = e; });
    assert.equal(err, null, err && err.message);
    assert.ok(res.jsonBody && typeof res.jsonBody.answer === 'string');
    assert.equal(res.jsonBody.kbUsed, true);
  });

  it('纯寒暄“你好”不查课本（kbUsed=false）、正常返回答案', async () => {
    // 2026-12-07 实测：“你好”附了 4 条无关教材来源。整句寒暄应跳过检索。
    const handle = findAskHandler();
    const kbStub = require.cache[require.resolve('../src/routes/kb.js')].exports;
    let searched = false;
    const origSearch = kbStub.searchKbContext;
    kbStub.searchKbContext = async (...a) => { searched = true; return origSearch(...a); };
    try {
      const req = { body: { profileId: '3', question: '你好', useKb: true, historyMsgs: [] } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      assert.ok(res.jsonBody && typeof res.jsonBody.answer === 'string');
      assert.equal(res.jsonBody.kbUsed, false);
      assert.equal(searched, false, '寒暄不应调检索');
    } finally {
      kbStub.searchKbContext = origSearch;
    }
  });

  it('带图时“你好”不跳过检索（图片本身是题目）', async () => {
    const handle = findAskHandler();
    const req = { body: { profileId: '3', question: '你好', imageUrl: 'https://example.com/pic.jpg', useKb: true, historyMsgs: [] } };
    const res = mockRes();
    let err = null;
    await handle(req, res, (e) => { err = e; });
    assert.equal(err, null, err && err.message);
    assert.ok(res.jsonBody && typeof res.jsonBody.answer === 'string');
    assert.equal(res.jsonBody.kbUsed, true);
  });

  it('有引用时 assistant 消息带 metadata.kbRefs 存档、user 消息不带', async () => {
    // 引用块持久化（迁移 011）：saveTurn 必须把本轮 kbRefs 写进 assistant 消息的
    // 第 5 参数 metadata 里，否则重进历史会话拿不到引用块。user 消息不带 metadata。
    const daoStub = require.cache[require.resolve('../src/db/dao.js')].exports;
    const kbStub = require.cache[require.resolve('../src/routes/kb.js')].exports;
    const calls = [];
    const origAdd = daoStub.addMessage;
    const origSearch = kbStub.searchKbContext;
    const refs = [{ book: '数学', chapter: '第一章', section: '1.1', page_start: 1, page_end: 2 }];
    daoStub.addMessage = async (...args) => { calls.push(args); return {}; };
    kbStub.searchKbContext = async () => ({ context: '教材块', refs, faq: null });
    try {
      const handle = findAskHandler();
      const req = { body: { profileId: '3', question: '集合的定义是什么', useKb: true, historyMsgs: [] } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      const assistantCall = calls.find((c) => c[2] === 'assistant');
      assert.ok(assistantCall, '没存 assistant 消息');
      assert.deepEqual(assistantCall[4], { kbRefs: refs });
      const userCall = calls.find((c) => c[2] === 'user');
      assert.ok(userCall, '没存 user 消息');
      assert.equal(userCall[4], undefined);
    } finally {
      daoStub.addMessage = origAdd;
      kbStub.searchKbContext = origSearch;
    }
  });
});

// 检索先干净查、上文只作兜底（2026-12-10 验收根因修法）：
// 以前 retrievalQuery 直接拼上最近两条用户问题，中文提问几乎都 ≤12 字、
// 几乎每道都被污染（demand 音标查出化学/数学引用）。现在先用原题查一次，
// 只有查不到或头名距离很弱（top-1 > 0.55）时，才拼上文重查一次。
describe('/ask 路由：检索先干净查、上文只作兜底', () => {
  it('Q4 demand 音标：干净查命中强结果时不拼上文、不重查', async () => {
    const kbStub = require.cache[require.resolve('../src/routes/kb.js')].exports;
    const origSearch = kbStub.searchKbContext;
    const calls = [];
    kbStub.searchKbContext = async (q) => {
      calls.push(q);
      return { context: '英语必修一 p69 音标块', refs: [], faq: null, topDistance: 0.4 };
    };
    try {
      const handle = findAskHandler();
      const req = { body: {
        profileId: '3',
        question: 'demand 这个单词音标怎么读',
        useKb: true,
        historyMsgs: [
          { role: 'user', content: '余弦定理公式是什么' },
          { role: 'user', content: '钪的相对原子质量是多少' },
        ],
      } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      assert.equal(calls.length, 1, '干净查命中就不应重查：' + JSON.stringify(calls));
      assert.equal(calls[0], 'demand 这个单词音标怎么读', '第一次检索必须用干净原题');
      assert.equal(res.jsonBody.kbUsed, true);
    } finally {
      kbStub.searchKbContext = origSearch;
    }
  });

  it('M2 指代追问：干净查不到时拼上文重查，找回第 1 轮主题', async () => {
    const kbStub = require.cache[require.resolve('../src/routes/kb.js')].exports;
    const origSearch = kbStub.searchKbContext;
    const origBuild = kbStub.buildRetrievalQuery;
    const calls = [];
    kbStub.searchKbContext = async (q) => {
      calls.push(q);
      if (q === '那它的表示方法有哪些') {
        return { context: '', refs: [], faq: null, topDistance: 0.9 };
      }
      return { context: '集合表示方法教材块', refs: [], faq: null, topDistance: 0.4 };
    };
    kbStub.buildRetrievalQuery = realKb.buildRetrievalQuery;
    try {
      const handle = findAskHandler();
      const req = { body: {
        profileId: '3',
        question: '那它的表示方法有哪些',
        useKb: true,
        historyMsgs: [
          { role: 'user', content: '集合的定义是什么' },
          { role: 'assistant', content: '集合的定义如下……' },
        ],
      } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      assert.equal(calls.length, 2, '干净查不到时应重查一次：' + JSON.stringify(calls));
      assert.equal(calls[0], '那它的表示方法有哪些', '第一次必须是干净原题');
      assert.ok(calls[1].includes('集合的定义是什么'), '第二次应拼上文找回主题：' + calls[1]);
      assert.ok(calls[1].includes('那它的表示方法有哪些'), '第二次应保留本轮问题');
      assert.equal(res.jsonBody.kbUsed, true);
    } finally {
      kbStub.searchKbContext = origSearch;
      kbStub.buildRetrievalQuery = origBuild;
    }
  });
});

// 相关性前置关卡（2026-12-10 验收 Q16 根因修法）：课本外问题直接拒答，
// 不调 KB、不调联网搜索。关卡只在内置 Key 已配时生效（测试里临时设 AI_API_KEY）。
describe('/ask 路由：相关性前置关卡', () => {
  it('判"否"：天气问题直接拒答，不查课本', async () => {
    const kbStub = require.cache[require.resolve('../src/routes/kb.js')].exports;
    const origSearch = kbStub.searchKbContext;
    let searched = false;
    kbStub.searchKbContext = async (...a) => { searched = true; return origSearch(...a); };
    const prevKey = process.env.AI_API_KEY;
    const prevGate = stubGateAnswer;
    process.env.AI_API_KEY = 'test-key';
    stubGateAnswer = '否';
    try {
      const handle = findAskHandler();
      const req = { body: { profileId: '3', question: '今天天气怎么样', useKb: true, webSearch: true, searchKey: 'x', historyMsgs: [] } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      assert.equal(res.jsonBody.answer, '这个问题课本里没有，我答不了课本外的事');
      assert.equal(res.jsonBody.kbUsed, false);
      assert.equal(res.jsonBody.webSearched, false);
      assert.equal(searched, false, '拒答不应调检索');
    } finally {
      kbStub.searchKbContext = origSearch;
      stubGateAnswer = prevGate;
      if (prevKey === undefined) delete process.env.AI_API_KEY; else process.env.AI_API_KEY = prevKey;
    }
  });

  it('判"不能"：也是明确拒绝，直接拒答', async () => {
    const prevKey = process.env.AI_API_KEY;
    const prevGate = stubGateAnswer;
    process.env.AI_API_KEY = 'test-key';
    stubGateAnswer = '不能';
    try {
      const handle = findAskHandler();
      const req = { body: { profileId: '3', question: '今天天气怎么样', useKb: true, historyMsgs: [] } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      assert.equal(res.jsonBody.answer, '这个问题课本里没有，我答不了课本外的事');
      assert.equal(res.jsonBody.webSearched, false);
    } finally {
      stubGateAnswer = prevGate;
      if (prevKey === undefined) delete process.env.AI_API_KEY; else process.env.AI_API_KEY = prevKey;
    }
  });

  it('判"是"：真题照常走，不拒答', async () => {
    const prevKey = process.env.AI_API_KEY;
    const prevGate = stubGateAnswer;
    process.env.AI_API_KEY = 'test-key';
    stubGateAnswer = '是';
    try {
      const handle = findAskHandler();
      const req = { body: { profileId: '3', question: '牛顿第一定律是什么', useKb: true, historyMsgs: [] } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      assert.equal(res.jsonBody.answer, '桩回答');
      assert.equal(res.jsonBody.kbUsed, true);
    } finally {
      stubGateAnswer = prevGate;
      if (prevKey === undefined) delete process.env.AI_API_KEY; else process.env.AI_API_KEY = prevKey;
    }
  });

  it('关卡调用失败：放行，不阻塞真题', async () => {
    const prevKey = process.env.AI_API_KEY;
    const prevGate = stubGateAnswer;
    process.env.AI_API_KEY = 'test-key';
    stubGateAnswer = new Error('关卡挂了');
    try {
      const handle = findAskHandler();
      const req = { body: { profileId: '3', question: '牛顿第一定律是什么', useKb: true, historyMsgs: [] } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      assert.equal(res.jsonBody.answer, '桩回答');
    } finally {
      stubGateAnswer = prevGate;
      if (prevKey === undefined) delete process.env.AI_API_KEY; else process.env.AI_API_KEY = prevKey;
    }
  });

  it('新闻问题放行：关卡不拦"今日新闻"', async () => {
    const prevKey = process.env.AI_API_KEY;
    const prevGate = stubGateAnswer;
    process.env.AI_API_KEY = 'test-key';
    stubGateAnswer = '否';
    try {
      const handle = findAskHandler();
      const req = { body: { profileId: '3', question: '今日新闻', webSearch: true, searchKey: 'x', useKb: true, historyMsgs: [] } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      assert.equal(res.jsonBody.answer, '桩回答', '新闻问题即使关卡判否也应放行');
    } finally {
      stubGateAnswer = prevGate;
      if (prevKey === undefined) delete process.env.AI_API_KEY; else process.env.AI_API_KEY = prevKey;
    }
  });

  it('打招呼跳过关卡：关卡判否也不拦"你好"', async () => {
    const prevKey = process.env.AI_API_KEY;
    const prevGate = stubGateAnswer;
    process.env.AI_API_KEY = 'test-key';
    stubGateAnswer = '否';
    try {
      const handle = findAskHandler();
      const req = { body: { profileId: '3', question: '你好', useKb: true, historyMsgs: [] } };
      const res = mockRes();
      let err = null;
      await handle(req, res, (e) => { err = e; });
      assert.equal(err, null, err && err.message);
      assert.equal(res.jsonBody.answer, '桩回答', '打招呼不应被关卡拒答');
    } finally {
      stubGateAnswer = prevGate;
      if (prevKey === undefined) delete process.env.AI_API_KEY; else process.env.AI_API_KEY = prevKey;
    }
  });
});
