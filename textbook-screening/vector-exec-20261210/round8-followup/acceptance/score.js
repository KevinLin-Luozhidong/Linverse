// 第七轮跟进 GPT 三包实施验收评分：读 results.json，逐条打印答案摘要＋引用状态＋备用线。
// 用法：node score.js [results.json 路径，默认 ./results.json]
// 判对错仍按 18 道标准人工核对（见 task 任务书）；本脚本只做摘录，不自动判分。
const fs = require('node:fs');
const path = require('node:path');
const file = process.argv[2] || path.join(__dirname, 'results.json');
const results = JSON.parse(fs.readFileSync(file, 'utf-8'));
const core = ['q1', 'q2', 'q3', 'q4', 'q5', 'q6', 'q7', 'q8', 'q9', 'q10', 'q11', 'q12', 'q13', 'q14', 'q15', 'q16', 'q17', 'q18'];
let cards = 0;
let falseClaim = 0;
for (const r of results) {
  const d = r.done || {};
  const refs = (d.kbRefs || []).map((x) => x.sourceNo);
  if (refs.length) cards++;
  const ans = (r.answer || '').replace(/\s+/g, ' ');
  console.log(`=== ${r.key} | status=${d.citationStatus || '-'} refs=[${refs.join(',')}] fb=${d.fallback ? 'workers' : 'main'} gate=${d.gate || '-'} tokens=${r.tokenEvents || 0} resets=${r.resetEvents || 0} err=${r.sseError || r.handlerError || r.runnerError || ''}`);
  console.log(`Q: ${(r.question || '').slice(0, 80)}`);
  console.log(`A: ${ans.slice(0, 400)}`);
}
console.log(`\nTOTAL entries=${results.length} | entries with cards=${cards}`);
console.log('18 道核心题 keys:', core.filter((k) => results.some((r) => r.key === k)).length + '/18 present');
