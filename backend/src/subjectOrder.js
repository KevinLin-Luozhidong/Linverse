// 全站统一学科顺序：语文、数学、英语、物理、化学、生物
// （其后历史、地理、政治）。查漏补缺选学科、知识库书单等
// 后端返回顺序都按这张表排，前端/Flutter 不再各自排序；
// 表外学科/书排在表内之后（同级保持原有相对顺序，靠稳定排序）。
const SUBJECT_ORDER = ['语文', '数学', '英语', '物理', '化学', '生物', '历史', '地理', '政治'];

// 学科名 → 顺序位。课本目录里生物写作「生物学」，与查漏的「生物」同位。
function subjectRank(subject) {
  const name = String(subject || '').trim();
  const normalized = name === '生物学' ? '生物' : name;
  const index = SUBJECT_ORDER.indexOf(normalized);
  return index >= 0 ? index : SUBJECT_ORDER.length;
}

function compareSubjects(a, b) {
  return subjectRank(a) - subjectRank(b);
}

// 书名 → 学科顺序位：取书名中最先出现的学科名
// （如「人教版高中生物学必修1…」命中生物）。
function bookSubjectRank(book) {
  const title = String(book || '');
  let best = SUBJECT_ORDER.length;
  let bestAt = Infinity;
  SUBJECT_ORDER.forEach((subject, index) => {
    const at = title.indexOf(subject);
    if (at >= 0 && at < bestAt) {
      bestAt = at;
      best = index;
    }
  });
  return best;
}

module.exports = { SUBJECT_ORDER, subjectRank, compareSubjects, bookSubjectRank };
