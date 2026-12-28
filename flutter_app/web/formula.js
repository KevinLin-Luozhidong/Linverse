function linverseMath(latex, host, displayMode = true) {
  const options = {
    displayMode, throwOnError: true, trust: false,
    macros: { '\\unit': '\\mathrm{#1}', '\\vect': '\\vec{#1}' },
  };
  if (!host) return katex.renderToString(latex, options);
  try {
    katex.render(latex, host, options);
    return true;
  } catch {
    host.textContent = latex;
    return false;
  }
}
