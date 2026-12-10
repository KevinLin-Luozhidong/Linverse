// 流式输出回归测试：纯函数 + 模拟流，不碰数据库、不调外部接口
// 跑法：npm test（node --test）
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { ask, askStream, _test } = require('../src/ai/providers.js');
const { extractOpenAIDelta, extractGeminiText, extractOllamaText, pumpSseStream, openAICompatibleBody } = _test;

// 模拟上游响应体：按给定字节块逐个返回
function mockRes(chunks) {
  const enc = new TextEncoder();
  const queue = chunks.map((c) => enc.encode(c));
  return {
    body: {
      getReader() {
        let i = 0;
        return {
          async read() {
            if (i >= queue.length) return { done: true, value: undefined };
            return { done: false, value: queue[i++] };
          },
          releaseLock() {},
        };
      },
    },
  };
}

describe('流式提取器（providers.js）', () => {
  it('OpenAI delta：只取 choices[0].delta.content', () => {
    assert.equal(extractOpenAIDelta({ choices: [{ delta: { content: '你好' } }] }), '你好');
    assert.equal(extractOpenAIDelta({ choices: [{ delta: {} }] }), '');
    assert.equal(extractOpenAIDelta({}), '');
  });
  it('Gemini：拼 parts 里的 text', () => {
    assert.equal(extractGeminiText({ candidates: [{ content: { parts: [{ text: '你' }, { text: '好' }] } }] }), '你好');
    assert.equal(extractGeminiText({}), '');
  });
  it('Ollama：取 message.content，done 行不出词', () => {
    assert.equal(extractOllamaText({ message: { content: '你好' }, done: false }), '你好');
    assert.equal(extractOllamaText({ done: true }), '');
  });
});

describe('pumpSseStream（行解析）', () => {
  it('SSE 行按顺序出词，[DONE] 停止', async () => {
    const res = mockRes([
      'data: {"choices":[{"delta":{"content":"你"}}]}\n\ndata: {"choices":[{"delta":{"content":"好"}}]}\n\ndata: [DONE]\n\n',
    ]);
    const got = [];
    await pumpSseStream(res, extractOpenAIDelta, (t) => got.push(t));
    assert.deepEqual(got, ['你', '好']);
  });
  it('一个 JSON 被拆到两个包也能拼全', async () => {
    const res = mockRes([
      'data: {"choices":[{"delta":{"con',
      'tent":"你好"}}]}\n\ndata: [DONE]\n\n',
    ]);
    const got = [];
    await pumpSseStream(res, extractOpenAIDelta, (t) => got.push(t));
    assert.deepEqual(got, ['你好']);
  });
  it('Ollama 裸 JSON 行也能读，done 行不出词', async () => {
    const res = mockRes([
      '{"message":{"content":"你"},"done":false}\n{"message":{"content":"好"},"done":false}\n{"done":true}\n',
    ]);
    const got = [];
    await pumpSseStream(res, extractOllamaText, (t) => got.push(t));
    assert.deepEqual(got, ['你', '好']);
  });
  it('空行和心跳注释跳过', async () => {
    const res = mockRes([': ping\n\ndata: {"choices":[{"delta":{"content":"好"}}]}\n\n']);
    const got = [];
    await pumpSseStream(res, extractOpenAIDelta, (t) => got.push(t));
    assert.deepEqual(got, ['好']);
  });
});

// 思考开关进请求体（openAICompatibleBody）：DeepSeek/智谱用 thinking 参数
describe('thinking 参数进请求体', () => {
  it('传 thinking=enabled：请求体带 thinking.type=enabled', () => {
    const b = openAICompatibleBody({ modelName: 'deepseek-flash', question: 'hi', thinking: 'enabled' });
    assert.equal(b.model, 'deepseek-flash');
    assert.deepEqual(b.thinking, { type: 'enabled' });
  });
  it('传 thinking=disabled：请求体带 thinking.type=disabled', () => {
    const b = openAICompatibleBody({ modelName: 'deepseek-flash', question: 'hi', thinking: 'disabled' });
    assert.deepEqual(b.thinking, { type: 'disabled' });
  });
  it('不传 thinking：请求体没有 thinking 字段', () => {
    const b = openAICompatibleBody({ modelName: 'gpt-4o-mini', question: 'hi' });
    assert.equal('thinking' in b, false);
  });
});

// temperature 只在显式传时进请求体（相关性关卡传 0 去随机性；正常问答不传，行为不变）
describe('temperature 参数进请求体', () => {
  it('传 temperature=0：请求体带 temperature: 0', () => {
    const b = openAICompatibleBody({ modelName: 'glm-4v-flash', question: 'hi', temperature: 0 });
    assert.equal(b.temperature, 0);
  });
  it('不传 temperature：请求体没有 temperature 字段', () => {
    const b = openAICompatibleBody({ modelName: 'glm-4v-flash', question: 'hi' });
    assert.equal('temperature' in b, false);
  });
});

// 演示模式已删：没 Key 就报错，不推假词、不给假答案
describe('没 Key 直接报错', () => {
  it('askStream 没 Key：不推一个词，直接抛错', async () => {
    const saved = process.env.AI_API_KEY;
    delete process.env.AI_API_KEY;
    try {
      const got = [];
      await assert.rejects(
        askStream({ model: 'deepseek', question: '解方程 2x+5=13', onToken: (t) => got.push(t) }),
        /AI Key/
      );
      assert.deepEqual(got, []);
    } finally {
      if (saved !== undefined) process.env.AI_API_KEY = saved;
    }
  });
  it('ask 没 Key：直接抛错', async () => {
    const saved = process.env.AI_API_KEY;
    delete process.env.AI_API_KEY;
    try {
      await assert.rejects(ask({ model: 'deepseek', question: '你好' }), /AI Key/);
    } finally {
      if (saved !== undefined) process.env.AI_API_KEY = saved;
    }
  });
});

// 空回答当失败（2026-12-10 验收 Q7/Q9 白卷根因修法）：
// 上游返回零 content 且不报错时，空串不能当成功——ask/askStream 应抛错，
// 允许备用时自动切 Workers AI；前端不再收到静默白卷。
describe('空回答当失败（ask / askStream）', () => {
  function stubFetch(handler) {
    const orig = global.fetch;
    global.fetch = handler;
    return () => { global.fetch = orig; };
  }
  const okJson = (data) => ({ ok: true, status: 200, json: async () => data });
  const emptyDeepSeek = () => okJson({ choices: [{ message: { content: '' } }] });
  const workersAnswer = () => okJson({ response: '备用答案' });
  const sseEmpty = () => ({
    ok: true, status: 200,
    body: mockRes(['data: {"choices":[{"delta":{},"finish_reason":"content_filter"}]}\n\ndata: [DONE]\n\n']).body,
  });

  it('ask：主线路返回空 content → 抛"模型返回了空回答"', async () => {
    const restore = stubFetch(async () => emptyDeepSeek());
    try {
      await assert.rejects(
        ask({ model: 'deepseek', question: '硫酸钡溶于水吗', aiKey: 'k' }),
        /模型返回了空回答/
      );
    } finally { restore(); }
  });

  it('ask：空 content 只有空白字符也算空', async () => {
    const restore = stubFetch(async () => okJson({ choices: [{ message: { content: '   \n' } }] }));
    try {
      await assert.rejects(
        ask({ model: 'deepseek', question: '硫酸钡溶于水吗', aiKey: 'k' }),
        /模型返回了空回答/
      );
    } finally { restore(); }
  });

  it('ask：空 content + 允许备用 → 自动切 Workers AI，fallback=true', async () => {
    const restore = stubFetch(async (url) => {
      if (String(url).includes('kevinlin.us.ci')) return workersAnswer();
      return emptyDeepSeek();
    });
    try {
      const r = await ask({ model: 'deepseek', question: '硫酸钡溶于水吗', aiKey: 'k', fallbackToWorkers: true });
      assert.equal(r.answer, '备用答案');
      assert.equal(r.fallback, true);
    } finally { restore(); }
  });

  it('ask：正常答案不抛错', async () => {
    const restore = stubFetch(async () => okJson({ choices: [{ message: { content: '不溶' } }] }));
    try {
      const r = await ask({ model: 'deepseek', question: '硫酸钡溶于水吗', aiKey: 'k' });
      assert.equal(r.answer, '不溶');
    } finally { restore(); }
  });

  it('askStream：零个 content delta → 抛"模型返回了空回答"', async () => {
    const restore = stubFetch(async () => sseEmpty());
    try {
      const got = [];
      await assert.rejects(
        askStream({ model: 'deepseek', question: '元素周期表里 106 号以后的格子有没有写价层电子排布', aiKey: 'k', onToken: (t) => got.push(t) }),
        /模型返回了空回答/
      );
      assert.deepEqual(got, []);
    } finally { restore(); }
  });

  it('askStream：零 delta + 允许备用 → 自动切 Workers AI', async () => {
    const restore = stubFetch(async (url) => {
      if (String(url).includes('kevinlin.us.ci')) return workersAnswer();
      return sseEmpty();
    });
    try {
      const got = [];
      const r = await askStream({ model: 'deepseek', question: '元素周期表里 106 号以后的格子有没有写价层电子排布', aiKey: 'k', onToken: (t) => got.push(t), fallbackToWorkers: true });
      assert.equal(r.answer, '备用答案');
      assert.equal(r.fallback, true);
    } finally { restore(); }
  });

  it('pumpSseStream：finish_reason 被记下来（content_filter）', async () => {
    const logs = [];
    const origErr = console.error;
    console.error = (...a) => logs.push(a.join(' '));
    try {
      const res = mockRes(['data: {"choices":[{"delta":{},"finish_reason":"content_filter"}]}\n\ndata: [DONE]\n\n']);
      await pumpSseStream(res, extractOpenAIDelta, () => {});
      assert.ok(logs.some((l) => l.includes('content_filter')), '应记下 content_filter：' + JSON.stringify(logs));
    } finally { console.error = origErr; }
  });
});
