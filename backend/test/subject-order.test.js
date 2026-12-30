// 全站统一学科顺序：语文、数学、英语、物理、化学、生物
// （其后历史、地理、政治）。后端排序工具与 33 本白名单目录序。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const {
  SUBJECT_ORDER, subjectRank, compareSubjects, bookSubjectRank,
} = require('../src/subjectOrder');
const { KB_PDFS } = require('../src/kbPdfs');

describe('统一学科顺序', () => {
  it('六科顺序写死为语文、数学、英语、物理、化学、生物', () => {
    assert.deepEqual(
      SUBJECT_ORDER.slice(0, 6),
      ['语文', '数学', '英语', '物理', '化学', '生物'],
    );
    const shuffled = ['生物', '化学', '物理', '英语', '数学', '语文'];
    assert.deepEqual(
      shuffled.sort(compareSubjects),
      ['语文', '数学', '英语', '物理', '化学', '生物'],
    );
  });

  it('生物学与生物同位，表外学科排最后', () => {
    assert.equal(subjectRank('生物学'), subjectRank('生物'));
    assert.ok(subjectRank('美术') > subjectRank('政治'));
    assert.deepEqual(
      ['美术', '生物学', '语文'].sort(compareSubjects),
      ['语文', '生物学', '美术'],
    );
  });

  it('书名按学科定位，33 本白名单已按统一顺序排', () => {
    assert.equal(bookSubjectRank('人教版高中语文必修上册'), 0);
    assert.equal(bookSubjectRank('人教版高中生物学必修1 分子与细胞'), 5);
    assert.equal(bookSubjectRank('新入库教辅'), SUBJECT_ORDER.length);
    const ranks = KB_PDFS.map((entry) => bookSubjectRank(entry.book));
    assert.deepEqual(ranks, [...ranks].sort((a, b) => a - b));
    assert.equal(KB_PDFS[0].book, '人教版高中语文必修上册');
  });
});
