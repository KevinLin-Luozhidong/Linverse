// Re-validate a logged RAW answer through the production-faithful path:
// validateFinalAnswer with sentSources OBJECTS (sixth-round contract: headerTexts
// option removed, production finalCheckOpts passes sentSources), then
// verifyCitations on the final text.
const fs = require('node:fs');
const file = process.argv[2];
const t = fs.readFileSync(file, 'utf-8');
const head = JSON.parse(t.split('\n--- RAW ANSWER')[0]);
const raw = t.match(/--- RAW ANSWER \(verbatim\) ---\n([\s\S]*?)\n--- END RAW/)[1];
const fin = JSON.parse(t.match(/\{"line":"zhipu".*?\}/)[0]).finish_reason;
const ai = require('/home/hatch/workspace/linverse/backend/src/routes/ai')._test;
const { _test } = require('/home/hatch/workspace/linverse/backend/src/ai/providers.js');
const sentSources = head.sentSources.map((s) => {
  const r = head.refs.find((x) => x.sourceNo === s.sourceNo) || {};
  const where = [r.book, r.chapter, r.section].filter(Boolean).join('｜');
  const [a, b] = String(r.pages || '').split('-');
  const pg = a === b ? `第${a}页` : `第${a}-${b}页`;
  return { ...s, headerText: `【教材来源${s.sourceNo}】《${r.book}》${where}，${pg}` };
});
(async () => {
  const echoContext = { question: head.question, topicQuestion: '', faqQuestion: head.faq ? head.faq.q : '', faqAnswer: '' };
  let finalAnswer = raw; let abnormal = false;
  try {
    finalAnswer = await _test.validateFinalAnswer(raw, fin, {
      echoContext, sentSources,
    });
  } catch (e) { abnormal = true; console.log('VFA THREW:', e.message); }
  if (!abnormal) {
    const cit = ai.verifyCitations(finalAnswer, head.refs, { question: head.question, sentSources });
    console.log(JSON.stringify({ abnormal: false, finalChars: finalAnswer.length,
      hasMarker: /【教材来源/.test(finalAnswer),
      verifiedSourceNos: cit.verified.map((v) => v.sourceNo), status: cit.status }, null, 1));
    console.log('--- FINAL (production-faithful) ---');
    console.log(finalAnswer);
  } else {
    console.log(JSON.stringify({ abnormal: true }));
  }
})();
