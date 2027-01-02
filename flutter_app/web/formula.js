let katexLoading;
let katexReady = false;

function loadMathAsset(path) {
  return new Promise((resolve, reject) => {
    const css = path.endsWith('.css');
    const element = document.createElement(css ? 'link' : 'script');
    if (css) {
      element.rel = 'stylesheet';
      element.href = path;
    } else {
      element.src = path;
    }
    element.onload = resolve;
    element.onerror = reject;
    document.head.appendChild(element);
  });
}

function linverseMath(latex, host, displayMode = true) {
  const options = {
    displayMode, throwOnError: true, trust: false,
    macros: { '\\unit': '\\mathrm{#1}', '\\vect': '\\vec{#1}' },
  };
  const fallback = () => {
    if (!host) return latex;
    host.textContent = latex;
    return false;
  };
  const render = () => {
    try {
      if (!host) return katex.renderToString(latex, options);
      katex.render(latex, host, options);
      return true;
    } catch {
      return fallback();
    }
  };
  if (katexReady) return render();
  katexLoading ??= Promise.all([
    loadMathAsset('katex/katex.min.css'),
    loadMathAsset('katex/katex.min.js').then(() =>
      loadMathAsset('katex/contrib/mhchem.min.js')),
  ]).then(() => { katexReady = true; });
  const pending = katexLoading.then(render, fallback);
  return host ? true : pending;
}
