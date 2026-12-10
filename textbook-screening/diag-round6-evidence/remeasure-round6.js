// 第六轮独立认领重测：用改后 verifyCitations 离线重放第六轮 26 次主线＋4 次备用线
// 已存证据日志（finalAnswer + sentSources + refs），逐张核对引用对口。
// 用法：node textbook-screening/diag-round6-evidence/remeasure-round6.js
// 注意：只重放核验环节（不重跑检索与模型）。Q10 目录豁免、Q13 同页补取是检索侧
// 改动，旧日志里没有目录块／同页文字块，重放不能体现，须由新会话验收。
const fs = require('node:fs');
const path = require('node:path');
const ai = require('../../backend/src/routes/ai.js');
const { verifyCitations } = ai._test;

const DIR = __dirname;
const MAIN = ['q2', 'q3', 'q5', 'q6', 'q7', 'q8', 'q9', 'q10', 'q11', 'q12', 'q13', 'q14', 'q15'];
const files = [];
for (const q of MAIN) for (const rep of ['1', '2']) files.push(`${q}-${rep}.log`);
// 备用线日志（q5/q7/q9/q10.log）无 sentSources，见下单独处理，不在此离线重放。

function parseLog(text) {
  const rawIdx = text.indexOf('--- RAW ANSWER (verbatim) ---');
  const header = JSON.parse(text.slice(0, rawIdx).trim());
  const finMarker = '--- FINAL ANSWER (after validateFinalAnswer) ---\n';
  const finIdx = text.indexOf(finMarker);
  if (finIdx >= 0) {
    const endIdx = text.indexOf('--- END FINAL ANSWER ---', finIdx);
    const finalAnswer = text.slice(finIdx + finMarker.length, endIdx).replace(/\n$/, '');
    const tail = JSON.parse(text.slice(endIdx + '--- END FINAL ANSWER ---'.length).trim());
    return { header, finalAnswer, tail };
  }
  // 异常日志：无 FINAL ANSWER（生产上不核验，citationStatus 为 abnormal-no-verify）。
  // 尾部 JSON 是最后一个以 '{\n "abnormal"' 开头的块；不跑 verifyCitations。
  const tailStart = text.lastIndexOf('{\n "abnormal"');
  const tail = JSON.parse(text.slice(tailStart).trim());
  return { header, finalAnswer: null, tail };
}
function refsFromLog(header) {
  return (header.refs || []).map((r) => {
    const m = String(r.pages || '').match(/^(\d+)-(\d+)$/);
    return {
      ...r,
      page_start: m ? Number(m[1]) : 0,
      page_end: m ? Number(m[2]) : 0,
    };
  });
}
const rows = [];
for (const f of files) {
  const text = fs.readFileSync(path.join(DIR, f), 'utf8');
  const { header, finalAnswer, tail } = parseLog(text);
  const refs = refsFromLog(header);
  let result;
  let note = '';
  if (finalAnswer === null) {
    // 异常日志：生产上不核验，保持未认领，不跑 verifyCitations。
    result = { verified: [], status: 'abnormal-no-verify' };
    note = ' [异常，未核验]';
  } else {
    try {
      result = verifyCitations(finalAnswer, refs, {
        question: header.question || '',
        topicQuestion: '',
        faqQuestion: (header.faq && header.faq.question) || '',
        sentSources: header.sentSources || [],
      });
    } catch (e) {
      result = { verified: [], status: 'error:' + e.message };
    }
  }
  const newNos = (result.verified || []).map((v) => v.sourceNo);
  rows.push({
    file: f,
    question: header.question || '',
    abnormal: !!tail.abnormal,
    hasMarker: !!tail.hasMarker,
    oldNos: tail.verifiedSourceNos || [],
    oldStatus: tail.citationStatus,
    newNos,
    newStatus: result.status,
    finalAnswer: finalAnswer === null ? '(异常，无最终答案)' : finalAnswer.replace(/\s+/g, ' ').slice(0, 120),
    note,
  });
}
console.log('file | abnormal | hasMarker | old -> new | status');
for (const r of rows) {
  console.log(`${r.file} | abn=${r.abnormal} | mark=${r.hasMarker} | [${r.oldNos.join(',')}] -> [${r.newNos.join(',')}] | ${r.oldStatus} -> ${r.newStatus}${r.note} | ${r.finalAnswer}`);
}
const claimed = rows.filter((r) => r.newNos.length > 0);
console.log(`\n认领：${claimed.length}/${rows.length} 次；主线认领：${claimed.filter((r) => r.file.includes('-')).length}/26；备用线认领：${claimed.filter((r) => !r.file.includes('-')).length}/4`);
