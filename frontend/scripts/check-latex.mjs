// cleanLatex 回归用例（第六轮 GPT-B 裁决）：
//   node frontend/scripts/check-latex.mjs
// 用 esbuild 把 latex.ts 打成 ESM 临时包，再断言清洗结果。
// 重点：正文空花括号 {} 必须保留（Q17“用花括号{}括起来”）；{x} 仍去分组。
// cleanLatex 也供 OCR 使用（Mistakes/拍照问图），样例含 OCR 风格正文。
import { build } from 'esbuild';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import assert from 'node:assert/strict';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const outDir = mkdtempSync(join(root, 'scripts', '.tmp-latex-'));
const outFile = join(outDir, 'latex.mjs');
try {
  await build({
    entryPoints: [join(root, 'src', 'latex.ts')],
    bundle: true,
    format: 'esm',
    platform: 'node',
    outfile: outFile,
    logLevel: 'silent',
  });
  const { cleanLatex } = await import(pathToFileURL(outFile).href);

  let n = 0;
  const check = (name, fn) => { fn(); n += 1; console.log(`ok ${n} - ${name}`); };

  // 1. 空花括号正文样例（Q17 诊断复现）：{} 必须保留，不能被吃掉
  check('正文空花括号保留', () => {
    assert.equal(cleanLatex('用花括号{}括起来'), '用花括号{}括起来');
  });

  // 2. OCR 风格正文样例：空括号＋有内容集合括号同在一句，都保留
  check('OCR 正文样例：空括号与集合括号同存', () => {
    assert.equal(
      cleanLatex('集合用花括号{}括起来，如 A={9，8，7}'),
      '集合用花括号{}括起来，如 A={9，8，7}',
    );
  });

  // 3. {x} 仍去分组，行为不变
  check('{x} 去分组不变', () => {
    assert.equal(cleanLatex('{x}'), 'x');
    assert.equal(cleanLatex('集合{x}的元素'), '集合x的元素');
  });

  // 4. 有逗号/空格/竖线/∈ 的花括号保留（既有行为）
  check('集合花括号保留', () => {
    assert.equal(cleanLatex('集合{0，3，6，9}'), '集合{0，3，6，9}');
    assert.equal(cleanLatex('{x∈R | x<10}'), '{x∈R | x<10}');
    assert.equal(cleanLatex('A={9，8，7，6，5，4，3，2，1，0}'), 'A={9，8，7，6，5，4，3，2，1，0}');
  });

  // 5. 转义花括号 \{ \} 是字面符号（既有行为）
  check('转义花括号还原', () => {
    assert.equal(cleanLatex(String.raw`\{a, b\}`), '{a, b}');
  });

  // 6. 分数与下标（既有行为，不动）
  check('分数与下标不变', () => {
    assert.equal(cleanLatex(String.raw`\frac{1}{2}`), '1/2');
    assert.equal(cleanLatex('x_1'), 'x₁');
  });

  console.log(`\ncleanLatex 回归：${n}/6 通过`);
} finally {
  rmSync(outDir, { recursive: true, force: true });
}
