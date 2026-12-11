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
const realKb = require('../src/routes/kb.js');
function stubModule(resolvedPath, exportsObj) {
  require.cache[resolvedPath] = {
    id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
  };
}
stubModule(require.resolve('../src/db/dao.js'), {
  getSettings: async () => ({}),
  getConversation: async () => ({ id: 1 }),
updateConversationTitle: async () => ({ id: 1 }),
  createConversation: async () => ({ id: 99 }),
  addMessage: async () => ({}),
});
stubModule(require.resolve('../src/ai/providers.js'), {
  ask: async () => ({ answer: '桩回答【教材来源1】', thinkSeconds: 0, webSearched: true }),
  askStream: async () => ({ answer: '桩回答', thinkSeconds: 0, webSearched: false }),
  listModels: async () => [],
  isTimeSensitive: realProviders.isTimeSensitive,
  isNewsQuestion: realProviders.isNewsQuestion,
  stripTrailingSeparators: realProviders.stripTrailingSeparators,
  classifyRelevance: async () => '',
  answerHasProse: realProviders.answerHasProse,
  MAINLINE_RETRY_CONFIG: realProviders.MAINLINE_RETRY_CONFIG,
  REFUSAL_ANSWER: realProviders.REFUSAL_ANSWER,
});
stubModule(require.resolve('../src/routes/kb.js'), {
  searchKbContext: async () => ({ context: '教材块', refs: [], faq: null }),
  buildRetrievalQuery: (q) => q,
  isSmallTalk: realKb.isSmallTalk,
  isAnaphoricQuestion: realKb.isAnaphoricQuestion,
  resolveFollowUp: realKb.resolveFollowUp,
  needsRetrievalContext: realKb.needsRetrievalContext,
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
    // 2026-12-10：存档的是后端核验通过的引用（kbRefs）＋核验状态（citationStatus），
    // 桩答案带【教材来源1】，核验应通过。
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
      assert.deepEqual(assistantCall[4], { kbRefs: [{ ...refs[0], sourceNo: 1 }], kbCandidates: [{ ...refs[0] }], citationStatus: 'verified' });
      const userCall = calls.find((c) => c[2] === 'user');
      assert.ok(userCall, '没存 user 消息');
      assert.equal(userCall[4], undefined);
    } finally {
      daoStub.addMessage = origAdd;
      kbStub.searchKbContext = origSearch;
    }
  });

  it("model='workers'（老账号存量）重映射为空、走内置／默认线路，响应 model 不是 'workers'", async () => {
    // 2026-12-11 拆备用链路：菜单已去掉 Workers 直选；老账号本地还存着 'workers' 时，
    // 路由按没选模型处理（reqModel='' → effModel 默认 deepseek 或内置线）。
    // ai.js 在加载时把 providers.ask 解构出来，桩拦不到调用本身；改断言真实 handler
    // 的响应：重映射失败时 effModel 会是 'workers'，响应 model 就会是 'workers'。
    const handle = findAskHandler();
    const req = { body: { profileId: '3', question: '集合的定义是什么', model: 'workers', useKb: true, historyMsgs: [] } };
    const res = mockRes();
    let err = null;
    await handle(req, res, (e) => { err = e; });
    assert.equal(err, null, err && err.message);
    assert.ok(res.jsonBody && typeof res.jsonBody.answer === 'string');
    assert.notEqual(res.jsonBody.model, 'workers', "model='workers' 不得一路传到响应里");
    assert.equal(res.jsonBody.fallback, false, '拆掉备用链路后 fallback 恒为 false');
  });
});
