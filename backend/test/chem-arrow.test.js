// 化学气体/沉淀箭头确定性修正（2026-12-18 用户真机反馈：H₂ 标成 ↓）。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { fixChemArrows, needsAnswerGateBuffer } = require('../src/routes/ai.js')._test;

describe('fixChemArrows', () => {
  it('截图原例：氢气 ↓ 改 ↑', () => {
    assert.equal(fixChemArrows('Zn + 2H⁺ → Zn²⁺ + H₂↓'), 'Zn + 2H⁺ → Zn²⁺ + H₂↑');
  });
  it('KaTeX/mhchem 写法变体', () => {
    assert.equal(
      fixChemArrows(String.raw`\ce{Zn + 2H+ -> Zn^2+ + H2 \downarrow}`),
      String.raw`\ce{Zn + 2H+ -> Zn^2+ + H2 \uparrow}`);
    assert.equal(fixChemArrows(String.raw`\mathrm{H_2}\downarrow`), String.raw`\mathrm{H_2}\uparrow`);
    assert.equal(fixChemArrows('生成 CO2↓ 和 NH₃↓'), '生成 CO2↑ 和 NH₃↑');
  });
  it('沉淀 ↑ 改 ↓', () => {
    assert.equal(
      fixChemArrows('BaCl2 + Na2SO4 → BaSO4↑ + 2NaCl'),
      'BaCl2 + Na2SO4 → BaSO4↓ + 2NaCl');
    assert.equal(fixChemArrows('CaCO₃↑'), 'CaCO₃↓');
    assert.equal(fixChemArrows('AgCl↑'), 'AgCl↓');
  });
  it('正确标注不改', () => {
    assert.equal(fixChemArrows('H₂↑，BaSO₄↓'), 'H₂↑，BaSO₄↓');
  });
  it('讨论箭头对错本身不误伤', () => {
    assert.equal(fixChemArrows('注意 H₂↓ 是写错的，应标 ↑'), '注意 H₂↓ 是写错的，应标 ↑');
  });
  it('带系数也修正、连体化学式不误匹配（GPT 审 P1）', () => {
    assert.equal(fixChemArrows('2H₂↓ + 2BaSO₄↑'), '2H₂↑ + 2BaSO₄↓');
    assert.equal(fixChemArrows('H2O2↓'), 'H2O2↓');
  });
  it('讲解句不被翻转（GPT 审 P1）', () => {
    assert.equal(fixChemArrows('AgCl↑ 是错误写法，应该写 AgCl↓'), 'AgCl↑ 是错误写法，应该写 AgCl↓');
    assert.equal(fixChemArrows('H₂↓ 是错误的，应改成 H₂↑'), 'H₂↓ 是错误的，应改成 H₂↑');
  });
  it('反应物侧不碰、生成语境修正（GPT 窄审 P2）', () => {
    assert.equal(fixChemArrows('H₂↓ + O₂ → H₂O'), 'H₂↓ + O₂ → H₂O');
    assert.equal(fixChemArrows('反应生成 H₂↓'), '反应生成 H₂↑');
    assert.equal(fixChemArrows('Zn + 2H⁺ → Zn²⁺ + H₂↓'), 'Zn + 2H⁺ → Zn²⁺ + H₂↑');
  });
  it('化学问题走流式暂存、普通问题不暂存', () => {
    assert.equal(needsAnswerGateBuffer('锌和盐酸反应的化学方程式是什么', ''), true);
    assert.equal(needsAnswerGateBuffer('集合的表示方法有哪些', ''), false);
  });
});
