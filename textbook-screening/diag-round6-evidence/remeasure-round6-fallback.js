// 第六轮备用线重测：备用线日志（q5/q7/q9/q10.log）只存了 refs（书名＋页码），
// 无 sentSources。本脚本从库里按（书名＋起止页）取回同身份的全部块重建
// sentSources（实测每个 ref 恰好只有一个 chapter/section 身份，重建精确；
// 唯一不确定是原发送列表可能是该身份块的子集——多取的块只会增加同一来源
// 内的支持，不会凭空多出一个来源），再跑改后 verifyCitations。
// 用法：先跑 /tmp/fb-fetch.py 取 /tmp/fb-chunks.json，再 node 本脚本。
const fs = require('node:fs');
const path = require('node:path');
const ai = require('../../backend/src/routes/ai.js')._test;
const { verifyCitations } = ai;

const chunks = JSON.parse(fs.readFileSync('/tmp/fb-chunks.json', 'utf8'));
for (const q of ['q5', 'q7', 'q9', 'q10']) {
  const text = fs.readFileSync(path.join(__dirname, `${q}.log`), 'utf8');
  const head = JSON.parse(text.split('\n--- WORKERS RAW ---')[0]);
  const finalMarker = '--- WORKERS FINAL ---\n';
  const finalAnswer = text.slice(text.indexOf(finalMarker) + finalMarker.length).replace(/\n$/, '');
  const tailJson = text.slice(text.indexOf('--- END WORKERS RAW ---') + '--- END WORKERS RAW ---'.length, text.indexOf(finalMarker)).trim();
  const tail = JSON.parse(tailJson);
  const refs = head.refs.map((r) => {
    const m = String(r.pages).match(/^(\d+)-(\d+)$/);
    return { ...r, page_start: m ? +m[1] : 0, page_end: m ? +m[2] : 0 };
  });
  const sentSources = chunks[q].map((entry, i) => ({
    sourceNo: i + 1,
    headerText: `【教材来源${i + 1}】《${entry.book}》第${entry.page_start}页`,
    bodyParts: entry.rows.map((r) => r.text),
    extraHeaderTexts: [],
  }));
  const result = verifyCitations(finalAnswer, refs, {
    question: head.question || '',
    topicQuestion: '',
    faqQuestion: '',
    sentSources,
  });
  const newNos = (result.verified || []).map((v) => v.sourceNo);
  console.log(`${q} | ${head.question} | old [${(tail.verifiedSourceNos || []).join(',')}] (${tail.status}) -> new [${newNos.join(',')}] (${result.status})`);
  console.log(`   answer: ${finalAnswer.replace(/\s+/g, ' ').slice(0, 160)}`);
}
