// 问答重做回归（2026-12-10，321288d 翻车重做，分支 fix/qa-rework）：
// 关卡 V2（V5 提示词＋三标签＋检索强命中＋待澄清流程）、后端引用核验、
// 流式 reset 事件。不碰数据库、不调外部接口。
const { describe, it} = require('node:test');
const assert = require('node:assert/strict');

const realProviders = require('../src/ai/providers.js');
const realKb = require('../src/routes/kb.js');

function stubModule(resolvedPath, exportsObj) {
require.cache[resolvedPath] = {
id: resolvedPath, filename: resolvedPath, loaded: true, exports: exportsObj,
};
}
let classifyResult = '';
let classifyQuestion = '';
let classifyCalls = 0;
let lastAskQuestion = '';
stubModule(require.resolve('../src/db/dao.js'), {
getSettings: async () => ({}),
getConversation: async () => ({ id: 1}),
updateConversationTitle: async () => ({ id: 1 }),
createConversation: async () => ({ id: 99}),
addMessage: async () => ({}),
});
stubModule(require.resolve('../src/ai/providers.js'), {
ask: async (opts) => { lastAskQuestion = opts.question; return { answer: '桩回答【教材来源1】', thinkSeconds: 0, webSearched: false};},
askStream: async (opts) => {
if (opts.onReset) opts.onReset();
if (opts.onToken) opts.onToken('桩');
return { answer: '桩回答【教材来源1】', thinkSeconds: 0, webSearched: false};
},
listModels: async () => [],
isTimeSensitive: realProviders.isTimeSensitive,
isNewsQuestion: realProviders.isNewsQuestion,
stripTrailingSeparators: realProviders.stripTrailingSeparators,
classifyRelevance: async (q) => { classifyCalls++; classifyQuestion = q; return classifyResult; },
answerHasProse: realProviders.answerHasProse,
MAINLINE_RETRY_CONFIG: realProviders.MAINLINE_RETRY_CONFIG,
REFUSAL_ANSWER: realProviders.REFUSAL_ANSWER,
});
let searchResult = { context: '', refs: [], faq: null, topDistance: 0.9};
let searchCalls = 0;
stubModule(require.resolve('../src/routes/kb.js'), {
searchKbContext: async () => { searchCalls++; return searchResult; },
buildRetrievalQuery: (q) => q,
isSmallTalk: realKb.isSmallTalk,
isAnaphoricQuestion: realKb.isAnaphoricQuestion,
resolveFollowUp: realKb.resolveFollowUp,
needsRetrievalContext: realKb.needsRetrievalContext,
});

const router = require('../src/routes/ai.js');
const { verifyCitations} = router._test;

function findAskHandler() {
const layer = router.stack.find((l) => l.route && l.route.path === '/ask');
assert.ok(layer, '找不到 /ask 路由');
return layer.route.stack[0].handle;
}
function mockRes() {
const res = {
statusCode: 200, jsonBody: null, events: [],
status(c) { this.statusCode = c; return this;},
json(b) { this.jsonBody = b; return this;},
writeHead() {},
write(chunk) {
const m = /^event: (\S+)\ndata: (.*)\n\n$/s.exec(String(chunk));
if (m) this.events.push({ type: m[1], data: JSON.parse(m[2])});
},
end() {},
};
return res;
}
async function callAsk(body) {
const handle = findAskHandler();
const req = { body: { profileId: '3', useKb: true, historyMsgs: [],...body}};
const res = mockRes();
let err = null;
await handle(req, res, (e) => { err = e;});
assert.equal(err, null, err && err.message);
return res;
}

const refs2 = [
{ book: '数学必修二', chapter: '第六章', section: '6.1', page_start: 24, page_end: 24},
{ book: '英语必修一', chapter: 'UNIT 5', section: '5.1', page_start: 69, page_end: 69},
];

describe('引用核验 verifyCitations（GPT 方案 2 裁决）', () => {
it('是本轮唯一来源 ID，并携带原始来源编号 sourceNo', () => {
const r = verifyCitations('答案见【教材来源2】。', refs2);
assert.deepEqual(r.verified, [{ ...refs2[1], sourceNo: 2 }]);
assert.equal(r.status, 'verified');
});
it('展开区间', () => {
const r = verifyCitations('见【教材来源1–2】。', refs2);
assert.equal(r.verified.length, 2);
});
it('（参考：《书名》第X页）按书名＋页码匹配，并携带原始来源编号', () => {
const r = verifyCitations('（参考：《数学必修二》第24页）', refs2);
assert.deepEqual(r.verified, [{ ...refs2[0], sourceNo: 1 }]);
});
it('只有页码的简写（第七轮跟进 GPT 裁决包 1）：无书名不收，同句带书名才收；命中多本书判歧义不收', () => {
const bare = verifyCitations('必修一 p69', refs2);
assert.deepEqual(bare.verified, []);
assert.equal(bare.status, 'unverified');
const withBook = verifyCitations('必修一 p69，《英语必修一》。', refs2);
assert.deepEqual(withBook.verified, [{ ...refs2[1], sourceNo: 2 }]);
const amb = verifyCitations('教材 p24', [
{ book: '数学必修二', page_start: 24, page_end: 24},
{ book: '物理必修一', page_start: 24, page_end: 24},
]);
assert.equal(amb.verified.length, 0);
assert.equal(amb.status, 'unverified');
});
it('混用格式合并核验；什么都解析不上时不回退成“全部引用”', () => {
const r = verifyCitations('见【教材来源1】，又见《英语必修一》第69页。', refs2);
assert.equal(r.verified.length, 2);
const none = verifyCitations('正文没写任何出处。', refs2);
assert.equal(none.verified.length, 0);
assert.equal(none.status, 'unverified');
});
it('不存在的来源编号不收', () => {
const r = verifyCitations('见【教材来源9】。', refs2);
assert.equal(r.verified.length, 0);
});
});

describe('关卡 V6 提示词（GPT 方案 1 裁决＋2026-12-11 误拒答修复 A）', () => {
it('按学习任务判断，支持 是／否／待澄清 三标签；必修和选择性必修都算', () => {
const p = realProviders._test.RELEVANCE_GATE_PROMPT;
assert.match(p, /待澄清/);
assert.match(p, /学习任务/);
assert.match(p, /demand/);
assert.doesNotMatch(p, /我答不了课本外的事/); // 拒答理由不再是“课本里没有”
assert.doesNotMatch(p, /选修内容不算/); // V6：33 本全入库，选修不再判题外
assert.match(p, /选择性必修/);
});
});

describe('关卡 V2 路由行为', () => {
it('分类器回裸“否”才拒答，响应带 gate=refused，不调 KB 正文', async () => {
classifyResult = '否'; classifyCalls = 0;
searchResult = { context: '', refs: [], faq: null, topDistance: 0.9};
const res = await callAsk({ question: '今天天气怎么样'});
assert.equal(res.jsonBody.answer, realProviders.REFUSAL_ANSWER);
assert.equal(res.jsonBody.gate, 'refused');
assert.equal(res.jsonBody.kbUsed, false);
});
  it('时效问题跳过检索先行、直进分类器：天气拒答且零次检索', async () => {
    classifyResult = '否'; classifyCalls = 0; searchCalls = 0;
    searchResult = { context: '', refs: [], faq: null, topDistance: 0.9 };
    const res = await callAsk({ question: '今天天气怎么样' });
    assert.equal(res.jsonBody.answer, realProviders.REFUSAL_ANSWER);
    assert.equal(res.jsonBody.gate, 'refused');
    assert.equal(searchCalls, 0, '时效问题关卡不应调检索');
  });
it('分类器回“否，这个问题……”协议外回答：不拒答，走不确定分支', async () => {
classifyResult = '否，这个问题不在高中范围内'; classifyCalls = 0;
searchResult = { context: '', refs: [], faq: null, topDistance: 0.9};
const res = await callAsk({ question: '今天天气怎么样'});
assert.notEqual(res.jsonBody.answer, realProviders.REFUSAL_ANSWER);
assert.equal(res.jsonBody.gate, 'uncertain');
});
  it('指代追问带上文消歧：分类器收到上文本题，判是放行', async () => {
    classifyResult = '是'; classifyCalls = 0; classifyQuestion = '';
    searchResult = { context: '', refs: [], faq: null, topDistance: 0.9 };
    const res = await callAsk({ question: '那它的表示方法有哪些', historyMsgs: [{ role: 'user', content: '元素周期表里 106 号以后的格子有没有写价层电子排布' }] });
    assert.equal(classifyCalls, 1);
    assert.match(classifyQuestion, /上文：元素周期表/);
    assert.match(classifyQuestion, /本题：那它的表示方法有哪些/);
    assert.equal(res.jsonBody.gate, 'classifier-yes');
  });
  it('指代追问无上文可消歧：不问分类器、直接走澄清', async () => {
    classifyResult = '否'; classifyCalls = 0;
    searchResult = { context: '', refs: [], faq: null, topDistance: 0.9 };
    const res = await callAsk({ question: '那它的表示方法有哪些' });
    assert.equal(classifyCalls, 0);
    assert.equal(res.jsonBody.gate, 'clarify');
    assert.match(lastAskQuestion, /反问用户确认/);
  });
  it('那今天天气怎么样有独立题意：仍走分类器、回否即拒答', async () => {
    classifyResult = '否'; classifyCalls = 0;
    searchResult = { context: '', refs: [], faq: null, topDistance: 0.9 };
    const res = await callAsk({ question: '那今天天气怎么样' });
    assert.equal(classifyCalls, 1);
    assert.equal(res.jsonBody.gate, 'refused');
  });
it('分类器回“待澄清”：主流程带追问指示，不直接拒答', async () => {
classifyResult = '待澄清'; classifyCalls = 0;
searchResult = { context: '', refs: [], faq: null, topDistance: 0.9};
const res = await callAsk({ question: '那它的表示方法有哪些'});
assert.equal(res.jsonBody.gate, 'clarify');
assert.match(lastAskQuestion, /反问用户确认/);
assert.notEqual(res.jsonBody.answer, realProviders.REFUSAL_ANSWER);
});
it('检索强命中（topDistance 0.4）直接放行，分类器根本不跑', async () => {
classifyResult = '否'; classifyCalls = 0;
searchResult = { context: '教材块', refs: refs2, faq: null, topDistance: 0.4};
const res = await callAsk({ question: 'demand 的音标是什么'});
assert.equal(classifyCalls, 0);
assert.equal(res.jsonBody.gate, 'retrieval');
assert.equal(res.jsonBody.kbUsed, true);
assert.deepEqual(res.jsonBody.kbRefs, [{ ...refs2[0], sourceNo: 1 }]);
assert.deepEqual(res.jsonBody.kbCandidates, refs2);
assert.equal(res.jsonBody.citationStatus, 'verified');
});
it('topDistance 为 null（向量检索失败）不算强命中，必须进分类器', async () => {
classifyResult = '是'; classifyCalls = 0;
searchResult = { context: '教材块', refs: [], faq: null, topDistance: null};
const res = await callAsk({ question: 'demand 的音标是什么'});
assert.equal(classifyCalls, 1);
assert.equal(res.jsonBody.gate, 'classifier-yes');
});
it('流式：切备用前发 reset 事件，前端清空已推的半截内容', async () => {
classifyResult = '是'; classifyCalls = 0;
searchResult = { context: '', refs: [], faq: null, topDistance: 0.9};
const res = await callAsk({ question: '牛顿第一定律是什么', stream: true});
const reset = res.events.find((e) => e.type === 'reset');
assert.ok(reset, '没收到 reset 事件');
const done = res.events.find((e) => e.type === 'done');
assert.ok(done, '没收到 done 事件');
assert.equal(done.data.gate, 'classifier-yes');
});
});
