// Round-9 confirmation probe: which sent-source form makes the comparison
// gate emit the live refusal text, and what headerRef does it pick?
// Reads round9-diag/results.json (q6-browser-2/3 real sentSources).
// Run: node gate-probe.js  (after exp2.js finishes, it also reads q6-browser-4/5)
const fs = require('node:fs');
const path = require('node:path');
const T = require('/home/hatch/workspace/linverse/backend/src/routes/ai.js')._test;

const results = JSON.parse(fs.readFileSync(path.join(__dirname, 'results.json'), 'utf8'));
const q6runs = results.filter((r) => r.key && r.key.startsWith('q6-browser-'));
console.log('q6 browser runs in results.json:', q6runs.map((r) => r.key).join(', '));

const qBro = '细胞色素 c 猕猴和狗的差异';
const qOff = '细胞色素 c 表里，猕猴和狗与人的氨基酸差异各是多少，哪个更接近人类';

// 1. Slot construction for both question forms.
for (const [name, q] of [['browser', qBro], ['offline', qOff]]) {
  const info = T.analyzeQuestion(q, q);
  const slots = T.parseQuestionSlots(q, q);
  console.log(`\n[${name}] attributes=${JSON.stringify(info.attributes)} slots=${JSON.stringify(slots)}`);
}

// 2. Source-form probe: full sentSources vs p103-text-table-only vs image-only.
const rep = q6runs[q6runs.length - 1];
const full = rep.retrievals[rep.retrievals.length - 1].sentSources;
const p103only = full.filter((s) => s.sourceNo === 3);
const imgOnly = full.filter((s) => s.sourceNo === 1);
const qiOff = T.analyzeQuestion(qOff, qOff);
const slotsOff = T.parseQuestionSlots(qOff, qOff);
const slot = slotsOff.find((s) => s.kind === 'comparison');
console.log('\noffline slot:', JSON.stringify(slot));

for (const [name, ss] of [['full', full], ['p103-table-only', p103only], ['image-only', imgOnly]]) {
  const src = T.extractSourceComparisonValues(slot, ss, qiOff);
  const vals = [...src.values.entries()].map(([k, v]) => `${k}=${v.value}@${v.sourceNo}`);
  console.log(`\n[${name}] values=[${vals.join(', ')}] ambiguous=[${[...src.ambiguousSubjects].join(',')}] headerRef=${JSON.stringify(src.headerRef)}`);
  console.log(`  fallback: ${T.comparisonFallback(slot, ss, qiOff)}`);
}

// 3. Gate behaviour on a numbers-only answer under each source form.
const numOnly = '猕猴的差异是1个，狗的差异是11个。';
for (const [name, ss] of [['full', full], ['p103-table-only', p103only]]) {
  const r = T.checkComparisonAnswer(numOnly, { question: qOff, topicQuestion: qOff, qInfo: qiOff, slots: slotsOff, sentSources: ss });
  console.log(`\n[gate numbers-only | ${name}] ok=${r.ok} reason=${r.reason || '-'} answer=${String(r.answer || '(kept)').slice(0, 110)}`);
}

// 4. HeaderRef trap: offline question WITHOUT an explicit reference
// ("猕猴和狗的氨基酸差异各是多少") — slot.reference is null, gate must
// fall back to headerRef. What does it pick?
const qNoRef = '猕猴和狗的氨基酸差异各是多少';
const qiNoRef = T.analyzeQuestion(qNoRef, qNoRef);
const slotsNoRef = T.parseQuestionSlots(qNoRef, qNoRef);
console.log('\n[no-ref question] slots=', JSON.stringify(slotsNoRef));
const slotNoRef = slotsNoRef.find((s) => s.kind === 'comparison');
if (slotNoRef) {
  const src = T.extractSourceComparisonValues(slotNoRef, full, qiNoRef);
  console.log('  headerRef=', JSON.stringify(src.headerRef));
  console.log('  fallback:', T.comparisonFallback(slotNoRef, full, qiNoRef));
}

// 5. What did the live handler runs actually answer? (all q6-browser reps)
for (const r of q6runs) {
  const d = r.done || {};
  console.log(`\n[${r.key}] fallback=${d.fallback} status=${d.citationStatus} answer=${JSON.stringify((r.answer || '').slice(0, 120))}`);
}
console.log('\nPROBE DONE');
