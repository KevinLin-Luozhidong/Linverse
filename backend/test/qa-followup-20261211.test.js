// 2026-12-11 问答遗留三处修复回归：
// 1. Q12 证明指导中段回显剥离 + 校验异常重生成一次
// 2. stripHeaderDumpLines 行尾句号放宽（Q2）
// 3. Ollama/OpenAI/Gemini 流内 error 行抛错
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { _test } = require('../src/ai/providers.js');
const { stripHeaderDumpLines, stripGuidanceEcho, validateFinalAnswer, pumpSseStream, extractOllamaText, extractOpenAIDelta } = _test;

const HEAD = '【教材来源1】《人教A版高中数学必修第二册》人教A版高中数学必修第二册｜第六章 平面向量及其应用，第43页';
const SRC = [{ headerText: HEAD, bodyParts: ['余弦定理三角形中任何一边的平方等于其他两边平方的和减去这两边与它们夹角的余弦的积的两倍'] }];

describe('stripHeaderDumpLines 行尾标点（Q2）', () => {
  it('来源头整行加句号可剥，保留正文', () => {
    const ans = '余弦定理公式是 c^2 = a^2 + b^2 - 2ab\\cos C。\n\n' + HEAD + '。';
    const r = stripHeaderDumpLines(ans, SRC);
    assert.equal(r.stripped, true);
    assert.ok(r.text.includes('余弦定理公式'));
    assert.ok(!r.text.includes(HEAD));
  });
  it('行尾分号/感叹号同样可剥', () => {
    for (const p of ['；', '！', '？', '.']) {
      const r = stripHeaderDumpLines('正文一句。\n' + HEAD + p, SRC);
      assert.equal(r.stripped, true, p);
    }
  });
  it('尾冒号仍不可挽救（保守边界不放松）', () => {
    const r = stripHeaderDumpLines('正文一句。\n' + HEAD + '：', SRC);
    assert.equal(r.text, null);
  });
  it('混合行（头后跟正文）仍不可挽救', () => {
    const r = stripHeaderDumpLines('正文一句。\n' + HEAD + '。这页讲了余弦定理。', SRC);
    assert.equal(r.text, null);
  });
  it('多行头：末行加句号可剥，非末行标点差异仍拒绝（GPT 审稿建议）', () => {
    const multi = [{ headerText: '【候选教材资料】\n' + HEAD, bodyParts: SRC[0].bodyParts }];
    const ok = stripHeaderDumpLines('正文一句。\n【候选教材资料】\n' + HEAD + '。', multi);
    assert.equal(ok.stripped, true);
    const bad = stripHeaderDumpLines('正文一句。\n【候选教材资料】。\n' + HEAD, multi);
    assert.equal(bad.stripped, false, '非末行标点差异不剥（此时也无完整头命中，原样返回）');
  });
  it('剥后含来源正文倾倒仍否决', () => {
    const ans = SRC[0].bodyParts[0] + '\n' + HEAD + '。';
    const r = stripHeaderDumpLines(ans, SRC);
    assert.equal(r.text, null);
  });
});

describe('证明指导中段回显剥离（Q12）', () => {
  const GUIDANCE = '【证明题要求】\n证明步骤要求：先核对题目的标号与已知条件；再由已知建立坐标或几何关系。\n【本题坐标证明（直接用本题的标号）】以中心 O 为原点，得 OA→＝(r，0)，CB→＝(r，0)。\n完成坐标减法后，逐分量比较 OA→＝A−O 与 CB→＝B−C。';
  it('中间两段指导被删，证明正文保留、内部标题删除', () => {
    const leak = '证明如下。\n证明步骤要求：先核对题目的标号与已知条件；再由已知建立坐标或几何关系。\n【本题坐标证明（直接用本题的标号）】以中心 O 为原点，得 OA→＝(r，0)，CB→＝(r，0)。\n完成坐标减法后，逐分量比较 OA→＝A−O 与 CB→＝B−C。\n因此 OA→＝CB→，得证。';
    const out = stripGuidanceEcho(leak, GUIDANCE);
    assert.ok(!out.includes('证明步骤要求'));
    assert.ok(!out.includes('逐分量比较'));
    assert.ok(!out.includes('本题坐标证明'));
    assert.ok(out.includes('以中心 O 为原点'));
    assert.ok(out.includes('得证'));
  });
  it('validateFinalAnswer 集成：中段泄漏不再判异常', async () => {
    const leak = '证明如下。\n证明步骤要求：先核对题目的标号与已知条件；再由已知建立坐标或几何关系。\n坐标计算得 OA→＝CB→。\n完成坐标减法后，逐分量比较 OA→＝A−O 与 CB→＝B−C。\n因此得证。';
    const out = await validateFinalAnswer(leak, 'stop', { diagrams: false, sentSources: [], proofGuidance: GUIDANCE });
    assert.ok(!out.includes('证明步骤要求'));
    assert.ok(out.includes('得证'));
  });
});

function mockRes(chunks) {
  const enc = new TextEncoder();
  const queue = chunks.map((c) => enc.encode(c));
  return { body: { getReader() { let i = 0; return {
    async read() { if (i >= queue.length) return { done: true, value: undefined }; return { done: false, value: queue[i++] }; },
    releaseLock() {},
  }; } } };
}

describe('流内 error 行抛错（Ollama 等）', () => {
  it('Ollama 中途 {"error":...} 抛错，不静默截断', async () => {
    const res = mockRes(['{"message":{"content":"你好"},"done":false}\n{"error":"model not found"}\n']);
    await assert.rejects(pumpSseStream(res, extractOllamaText, () => {}), /model not found/);
  });
  it('Ollama 尾行无换行的 error 也抛错', async () => {
    const res = mockRes(['{"message":{"content":"你好"},"done":false}\n{"error":"boom"}']);
    await assert.rejects(pumpSseStream(res, extractOllamaText, () => {}), /boom/);
  });
  it('OpenAI 兼容 {"error":{"message":...}} 抛错', async () => {
    const res = mockRes(['data: {"choices":[{"delta":{"content":"你"}}]}\n\ndata: {"error":{"message":"rate limited","code":"rate_limit"}}\n\n']);
    await assert.rejects(pumpSseStream(res, extractOpenAIDelta, () => {}), /rate limited/);
  });
  it('正常流不受影响', async () => {
    const res = mockRes(['{"message":{"content":"你好"},"done":false}\n{"done":true,"done_reason":"stop"}\n']);
    const got = [];
    const fr = await pumpSseStream(res, extractOllamaText, (t) => got.push(t));
    assert.deepEqual(got, ['你好']);
    assert.equal(fr, 'stop');
  });
});
