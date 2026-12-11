// 数学扫描器 6 个回归用例（2026-12-10 第四轮 GPT 裁决缺陷 2 P0）：
//   node frontend/scripts/check-inline-math.mjs
// 用 esbuild 把 inlineMath.tsx（含 KaTeX）打成 ESM 临时包，再断言分段与渲染。
// 正确公式须完整渲染，正文不得被吞入数学段；坏公式走“公式暂无法渲染＋查看公式原文”降级。
import { build } from 'esbuild';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import assert from 'node:assert/strict';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const outDir = mkdtempSync(join(root, 'scripts', '.tmp-math-'));
const outFile = join(outDir, 'inlineMath.mjs');
try {
  await build({
    entryPoints: [join(root, 'src', 'inlineMath.tsx')],
    bundle: true,
    format: 'esm',
    platform: 'node',
    jsx: 'automatic',
    external: ['react', 'react-dom'],
    outfile: outFile,
    logLevel: 'silent',
  });
  const { splitMathSegments, mathInline } = await import(pathToFileURL(outFile).href);

  // 从 mathInline 返回的 React 节点树里抠文本：katex 的 HTML 在
  // dangerouslySetInnerHTML 里，普通文本在 children 里。
  function collectText(node, out) {
    if (node == null || typeof node === 'boolean') return;
    if (typeof node === 'string' || typeof node === 'number') { out.push(String(node)); return; }
    if (Array.isArray(node)) { node.forEach((n) => collectText(n, out)); return; }
    if (typeof node === 'object') {
      if (node.props?.dangerouslySetInnerHTML?.__html) out.push(node.props.dangerouslySetInnerHTML.__html);
      if (node.props?.children !== undefined) collectText(node.props.children, out);
    }
  }
  function hasFallback(nodes) {
    let found = false;
    const walk = (node) => {
      if (node == null || typeof node !== 'object') return;
      if (Array.isArray(node)) { node.forEach(walk); return; }
      if (node.props?.className === 'math-fallback') found = true;
      if (node.props?.children !== undefined) walk(node.props.children);
    };
    walk(nodes);
    return found;
  }
  const renderText = (text) => {
    const out = [];
    collectText(mathInline(text, (s) => s), out);
    return out.join('');
  };
  const renders = (text) => {
    const t = renderText(text);
    return t.includes('katex') && !hasFallback(mathInline(text, (s) => s));
  };

  let n = 0;
  const check = (name, fn) => { fn(); n += 1; console.log(`ok ${n} - ${name}`); };

  // 1. 原始 B 坐标公式（诊断复现样例）：逗号不得切断公式
  check('原始 B 坐标公式完整渲染', () => {
    const text = String.raw`B 点坐标为 \( \left(\frac{r}{2}, \frac{\sqrt{3}r}{2}\right) \)，由图可知`;
    const segs = splitMathSegments(text);
    const math = segs.find((s) => s.has);
    assert.ok(math, '应切出数学段');
    assert.equal(math.src.trim(), String.raw`\( \left(\frac{r}{2}, \frac{\sqrt{3}r}{2}\right) \)`, '定界公式应整体识别，内部逗号不切段');
    assert.ok(renders(text), '应完整渲染，不回退源码');
    assert.ok(segs.slice(segs.indexOf(math) + 1).every((s) => !s.has), '公式后的正文不得被吞入数学段');
    assert.ok(renderText(text).includes('由图可知'), '正文应保留');
  });

  // 2. 同式的展示公式
  check('展示公式完整渲染', () => {
    const text = String.raw`\[ \left(\frac{r}{2}, \frac{\sqrt{3}r}{2}\right) \]`;
    const segs = splitMathSegments(text);
    assert.equal(segs.length, 1, '整段应是一个数学段');
    assert.ok(segs[0].has, '应为数学段');
    assert.ok(renders(text), '应完整渲染');
  });

  // 3. 带坐标相减的向量式（含嵌套 \left(…\right)）
  check('带坐标相减的向量式完整渲染', () => {
    const text = String.raw`\(\overrightarrow{CB} = B - C = \left(\frac{r}{2} - \left(-\frac{r}{2}\right), \frac{\sqrt{3}r}{2} - \frac{\sqrt{3}r}{2}\right) = (r, 0)\)`;
    const segs = splitMathSegments(text);
    assert.equal(segs.length, 1, '整段应是一个数学段，嵌套括号与逗号不得切断');
    assert.ok(renders(text), '应完整渲染');
  });

  // 4. 嵌套圆括号与方括号
  check('嵌套圆括号与方括号完整渲染', () => {
    const text = String.raw`\(\left[\left(1, 2\right), 3\right]\)`;
    const segs = splitMathSegments(text);
    assert.equal(segs.length, 1, '整段应是一个数学段');
    assert.ok(renders(text), '应完整渲染');
  });

  // 5. 无逗号向量式＋紧随其后的普通标点正文
  check('无逗号向量式渲染且正文不被吞', () => {
    const text = String.raw`\(\overrightarrow{OA} = \overrightarrow{CB}\)，所以 OA 与 CB 相等`;
    assert.ok(renders(text), '应完整渲染');
    const segs = splitMathSegments(text);
    const math = segs.find((s) => s.has);
    assert.ok(math, '应切出数学段');
    const tail = segs.slice(segs.indexOf(math) + 1);
    assert.ok(tail.length > 0 && tail.every((s) => !s.has), '紧随的标点正文不得被吞入数学段');
    assert.ok(tail.map((s) => s.src).join('').includes('所以 OA 与 CB 相等'), '正文应完整保留');
  });

  // 6. 真正缺 \right 的坏公式：不渲染、不删片段重试，走提示＋原文展开
  check('缺 \\right 的坏公式走降级提示＋原文展开', () => {
    const text = String.raw`\(\left(\frac{r}{2}, \frac{\sqrt{3}r}{2})\)`;
    const nodes = mathInline(text, (s) => s);
    assert.ok(hasFallback(nodes), '应显示“公式暂无法渲染”降级');
    const t = renderText(text);
    assert.ok(t.includes('公式暂无法渲染'), '应有降级提示');
    assert.ok(t.includes('查看公式原文'), '应有“查看公式原文”展开项');
    assert.ok(t.includes(String.raw`\left(\frac{r}{2}, \frac{\sqrt{3}r}{2})\)`), '应完整保留原始公式');
    assert.ok(!t.includes('katex'), '坏公式不得渲染成看似正确的公式');
  });

    // 7. aligned 环境整段渲染（& 与 \\ 不切段，Q12 公式占位形态）
  check('aligned 环境完整渲染', () => {
    const text = String.raw`计算得 \begin{aligned} \overrightarrow{OA} &= (r, 0) \\ \overrightarrow{CB} &= (r, 0) \end{aligned}，故相等`;
    assert.ok(renders(text), 'aligned 应完整渲染');
    assert.ok(renderText(text).includes('故相等'), '正文应保留');
  });

  // 8. align 环境（KaTeX 只许 display）走回退渲染
  check('align 环境回退渲染', () => {
    const text = String.raw`\begin{align} \overrightarrow{OA} &= (r, 0) \\ \overrightarrow{CB} &= (r, 0) \end{align}`;
    assert.ok(renders(text), 'align 应完整渲染');
  });

  // 9. $$...$$ 展示公式
  check('$$ 展示公式完整渲染', () => {
    const text = String.raw`结论 $$\overrightarrow{OA} = \overrightarrow{CB}$$ 成立`;
    assert.ok(renders(text), '$$ 应完整渲染');
    assert.ok(renderText(text).includes('成立'), '正文应保留');
  });

  // 10. 多行 aligned（换行不切段）
  check('多行 aligned 完整渲染', () => {
    const text = '\\begin{aligned}\n\\overrightarrow{OA} &= (r, 0) \\\\\n\\overrightarrow{CB} &= (r, 0)\n\\end{aligned}';
    assert.ok(renders(text), '多行 aligned 应完整渲染');
  });

  console.log(`\n数学扫描器回归：${n}/10 通过`);
} finally {
  rmSync(outDir, { recursive: true, force: true });
}
