// replaceSourceIds 回归用例（第六轮 GPT-B 裁决，改后措辞）：
// node frontend/scripts/check-source-refs.mjs
// 用 esbuild 把 sourceRefs.ts 打成 ESM 临时包，再断言替换结果。
// 验收覆盖：句末、句中、文本开头、多来源区间、已核验与未核验混合、
// 书前页、缺结束页、反序异常、旧存档缺映射、空数组、流式收尾前（未传 refs）。
import { build} from 'esbuild';
import { mkdtempSync, rmSync} from 'node:fs';
import { tmpdir} from 'node:os';
import { join, dirname} from 'node:path';
import { fileURLToPath, pathToFileURL} from 'node:url';
import assert from 'node:assert/strict';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const outDir = mkdtempSync(join(root, 'scripts', '.tmp-refs-'));
const outFile = join(outDir, 'sourceRefs.mjs');
// 用转义写，防工具吞标记
const M = (n) => `\u3010教材来源${n}\u3011`;
const MR = (a, b) => `\u3010教材来源${a}–${b}\u3011`;
const CHEM1 = '人教版高中化学必修第一册';
const ref = (sourceNo, book, page_start, page_end) => ({ book, chapter: '', section: '', page_start, page_end, sourceNo});
try {
await build({
entryPoints: [join(root, 'src', 'sourceRefs.ts')],
bundle: true,
format: 'esm',
platform: 'node',
outfile: outFile,
logLevel: 'silent',
});
const { replaceSourceIds} = await import(pathToFileURL(outFile).href);

let n = 0;
const check = (name, fn) => { fn(); n += 1; console.log(`ok ${n} - ${name}`);};
const refs133 = [ref(1, CHEM1, 133, 133)];

// 1. 句末单页：完整括注，不再是裸书名
check('句末单页成完整括注', () => {
assert.equal(
replaceSourceIds(`106 号是𬭳。${M(1)}`, refs133),
`106 号是𬭳。（参考《${CHEM1}》第133页）`,
);
});

// 2. 句中同样完整括注
check('句中成完整括注', () => {
assert.equal(
replaceSourceIds(`结论${M(1)}正确`, refs133),
`结论（参考《${CHEM1}》第133页）正确`,
);
});

// 3. 文本开头同样完整括注
check('文本开头成完整括注', () => {
assert.equal(
replaceSourceIds(`${M(1)}指出，元素按原子序数排列。`, refs133),
`（参考《${CHEM1}》第133页）指出，元素按原子序数排列。`,
);
});

// 4. 区间逐号映射，各自完整书名和页码
check('多来源区间逐号映射', () => {
const refs = [ref(1, CHEM1, 133, 133), ref(2, '人教版高中化学必修第二册', 105, 107)];
assert.equal(
replaceSourceIds(`见${MR(1, 2)}。`, refs),
'见（参考《人教版高中化学必修第一册》第133页）、（参考《人教版高中化学必修第二册》第105–107页）。',
);
});

// 5. 同书不同范围分别显示，不合成未经来源支持的大范围
check('同书不同范围不合成大范围', () => {
const refs = [ref(1, CHEM1, 12, 12), ref(2, CHEM1, 25, 25)];
const out = replaceSourceIds(`见${MR(1, 2)}。`, refs);
assert.ok(out.includes('第12页') && out.includes('第25页'), '应分别显示第12页与第25页');
assert.ok(!out.includes('第12–25页'), '不得合成第12–25页');
});

// 6. 书前页不显示负数，显示“书前页”
check('书前页显示书前页', () => {
assert.equal(
replaceSourceIds(`见${M(1)}。`, [ref(1, '人教版高中语文必修上册', -4, -2)]),
'见（参考《人教版高中语文必修上册》书前页）。',
);
});

// 7. 缺结束页按起始页处理
check('缺结束页按起始页', () => {
assert.equal(
replaceSourceIds(`见${M(1)}。`, [ref(1, CHEM1, 133, undefined)]),
`见（参考《${CHEM1}》第133页）。`,
);
});

// 8. 已核验与未核验混合：已核验成括注，未核验保留占位，不借候选冒充
check('已核验与未核验混合', () => {
assert.equal(
replaceSourceIds(`见${MR(1, 2)}。`, refs133),
`见（参考《${CHEM1}》第133页）、教材来源2（未核验）。`,
);
});

// 9. 结果明确为空数组：全部走未核验占位
check('空数组全部走未核验占位', () => {
assert.equal(replaceSourceIds(`见${M(1)}。`, []), '见教材来源1（未核验）。');
});

// 10. 流式收尾前（未传 refs）：原文不动，等核验结果到了再替换
check('未传 refs 原文不动', () => {
assert.equal(replaceSourceIds(`见${M(1)}。`, undefined), `见${M(1)}。`);
});

// 11. 反序异常数据不猜范围，只写书名
check('反序异常只写书名不猜页码', () => {
assert.equal(
replaceSourceIds(`见${M(1)}。`, [ref(1, CHEM1, 25, 12)]),
`见（参考《${CHEM1}》）。`,
);
});

// 12. 旧存档缺 sourceNo 映射：保留未核验占位
check('旧存档缺映射保留占位', () => {
const noNo = [{ book: CHEM1, chapter: '', section: '', page_start: 133, page_end: 133}];
assert.equal(replaceSourceIds(`见${M(1)}。`, noNo), '见教材来源1（未核验）。');
});

// 13. 同一来源每句都标：只显示首次，后续重复括注去掉（2026-12-17 引用刷屏）
check('同一来源重复标注只显示一次', () => {
const out = replaceSourceIds(`定律也叫惯性定律${M(1)}。物体保持原状态的性质叫惯性${M(1)}。力是改变状态的原因${M(1)}。`, refs133);
assert.equal(out, `定律也叫惯性定律（参考《${CHEM1}》第133页）。物体保持原状态的性质叫惯性。力是改变状态的原因。`);
assert.equal(out.split('参考《').length - 1, 1);
});

// 14. 同书同页不同编号也只显示一次；不同页照常各显示
check('同书同页不同编号去重、不同页保留', () => {
const refs = [ref(1, CHEM1, 133, 133), ref(2, CHEM1, 133, 133), ref(3, CHEM1, 134, 134)];
const out = replaceSourceIds(`甲${M(1)}。乙${M(2)}。丙${M(3)}。`, refs);
assert.equal(out, `甲（参考《${CHEM1}》第133页）。乙。丙（参考《${CHEM1}》第134页）。`);
});

// 15. 区间里含已显示来源：只留新来源，不留顿号残渣
check('区间含已显示来源不留顿号', () => {
const refs = [ref(1, CHEM1, 133, 133), ref(2, CHEM1, 134, 134)];
assert.equal(
replaceSourceIds(`甲${M(1)}。乙${MR(1, 2)}。`, refs),
`甲（参考《${CHEM1}》第133页）。乙（参考《${CHEM1}》第134页）。`,
);
});

console.log(`\nreplaceSourceIds 回归：${n}/15 通过`);
} finally {
rmSync(outDir, { recursive: true, force: true});
}
