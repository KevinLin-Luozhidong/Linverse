const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { setImmediate: flush } = require('node:timers/promises');
const vm = require('node:vm');

function page() {
  const assets = [];
  const context = vm.createContext({
    document: {
      compatMode: 'CSS1Compat',
      createElement: tag => ({ tag }),
      head: { appendChild: element => assets.push(element) },
    },
  });
  const execute = file => vm.runInContext(
    fs.readFileSync(path.join(__dirname, '../web', file), 'utf8'), context);
  execute('formula.js');
  return { assets, execute, context, render: context.linverseMath };
}

test('首个公式才加载；等待 CSS、KaTeX 和 mhchem 后按原参数分别渲染', async () => {
  const { assets, execute, context, render } = page();
  assert.equal(assets.length, 0);
  const fraction = {}, chemistry = {};
  assert.equal(render('\\frac{1}{2}', fraction, false), true);
  assert.equal(render('\\ce{H2O}', chemistry, true), true);
  assert.equal(assets.length, 2);
  const [css, core] = assets;
  assert.equal(css.href, 'katex/katex.min.css');
  assert.equal(css.rel, 'stylesheet');
  assert.equal(core.src, 'katex/katex.min.js');
  execute(core.src);
  core.onload();
  await flush();
  const extension = assets[2];
  assert.equal(extension.src, 'katex/contrib/mhchem.min.js');
  execute(extension.src);
  context.katex.render = (latex, host, options) => {
    host.html = context.katex.renderToString(latex, options);
  };
  extension.onload();
  await flush();
  assert.deepEqual([fraction, chemistry], [{}, {}]);
  css.onload();
  await flush();
  assert.match(fraction.html, /mfrac/);
  assert.doesNotMatch(fraction.html, /katex-display/);
  assert.match(chemistry.html, /katex-display/);
  assert.match(chemistry.html, /msub/);
  const invalid = {};
  assert.equal(render('\\invalidCommand', invalid), false);
  assert.equal(invalid.textContent, '\\invalidCommand');
  assert.equal(assets.length, 3);
});

test('资源失败时所有等待中的公式和后续公式均回退到原文', async () => {
  const { assets, render } = page();
  const first = {}, second = {}, later = {};
  render('a<b', first);
  render('x^2', second);
  assets[1].onerror();
  await flush();
  render('y', later);
  await flush();
  assert.equal(first.textContent, 'a<b');
  assert.equal(second.textContent, 'x^2');
  assert.equal(later.textContent, 'y');
  assert.equal(assets.length, 2);
});
