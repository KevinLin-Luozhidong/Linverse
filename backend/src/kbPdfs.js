// 33 本原书 PDF 白名单目录（2026-12-11 逐本核对源文件、页数与印刷页偏移）。
// book 必须与 live kb_chunks.book 逐字一致；file 是 Supabase 私有 bucket
// kb-pdfs 内的固定 object 名。前端 Kb.tsx 有同一份映射，backend/test/kb-pdf.test.js
// 会逐本比对两边，防止只改一处导致引用卡与代理白名单不一致。
// 按全站统一学科顺序排：语文、数学、英语、物理、化学、生物。
const KB_PDFS = [
  { book: "人教版高中语文必修上册", file: "chin-b-shang.pdf", bytes: 6402313, pages: 154, off: 7, lastBookPage: 143 },
  { book: "人教版高中语文必修下册", file: "chin-b-xia.pdf", bytes: 6715842, pages: 170, off: 7, lastBookPage: 158 },
  { book: "人教版高中语文选择性必修上册", file: "chin-x-shang.pdf", bytes: 5974227, pages: 114, off: 5, lastBookPage: 107 },
  { book: "人教版高中语文选择性必修中册", file: "chin-x-zhong.pdf", bytes: 7483875, pages: 138, off: 5, lastBookPage: 130 },
  { book: "人教版高中语文选择性必修下册", file: "chin-x-xia.pdf", bytes: 5214212, pages: 122, off: 5, lastBookPage: 114 },
  { book: "人教A版高中数学必修第一册", file: "math-b1.pdf", bytes: 26138616, pages: 270, off: 7, lastBookPage: 259 },
  { book: "人教A版高中数学必修第二册", file: "math-b2.pdf", bytes: 13020868, pages: 282, off: 7, lastBookPage: 270 },
  { book: "人教A版高中数学选择性必修第一册", file: "math-x1.pdf", bytes: 16337580, pages: 154, off: 5, lastBookPage: 147 },
  { book: "人教A版高中数学选择性必修第二册", file: "math-x2.pdf", bytes: 13170114, pages: 114, off: 5, lastBookPage: 105 },
  { book: "人教A版高中数学选择性必修第三册", file: "math-x3.pdf", bytes: 9362033, pages: 154, off: 5, lastBookPage: 147 },
  { book: "人教版高中英语必修第一册", file: "eng-b1.pdf", bytes: 14704146, pages: 138, off: 7, lastBookPage: 126 },
  { book: "人教版高中英语必修第二册", file: "eng-b2.pdf", bytes: 14270612, pages: 126, off: 7, lastBookPage: 115 },
  { book: "人教版高中英语必修第三册", file: "eng-b3.pdf", bytes: 14202806, pages: 130, off: 7, lastBookPage: 118 },
  { book: "人教版高中英语选择性必修第一册", file: "eng-x1.pdf", bytes: 12809514, pages: 130, off: 7, lastBookPage: 120 },
  { book: "人教版高中英语选择性必修第二册", file: "eng-x2.pdf", bytes: 9968316, pages: 134, off: 7, lastBookPage: 123 },
  { book: "人教版高中英语选择性必修第三册", file: "eng-x3.pdf", bytes: 12684455, pages: 130, off: 7, lastBookPage: 120 },
  { book: "人教版高中英语选择性必修第四册", file: "eng-x4.pdf", bytes: 12330614, pages: 130, off: 7, lastBookPage: 118 },
  { book: "人教版高中物理必修第一册", file: "phys-b1.pdf", bytes: 16310933, pages: 134, off: 5, lastBookPage: 127 },
  { book: "人教版高中物理必修第二册", file: "phys-b2.pdf", bytes: 16251494, pages: 114, off: 5, lastBookPage: 107 },
  { book: "人教版高中物理必修第三册", file: "phys-b3.pdf", bytes: 21556582, pages: 143, off: 5, lastBookPage: 137 },
  { book: "人教版高中物理选择性必修第一册", file: "phys-x1.pdf", bytes: 10448338, pages: 130, off: 5, lastBookPage: 121 },
  { book: "人教版高中物理选择性必修第二册", file: "phys-x2.pdf", bytes: 14339668, pages: 122, off: 5, lastBookPage: 115 },
  { book: "人教版高中物理选择性必修第三册", file: "phys-x3.pdf", bytes: 12278176, pages: 143, off: 5, lastBookPage: 136 },
  { book: "人教版高中化学必修第一册", file: "chem-b1.pdf", bytes: 14719774, pages: 139, off: 5, lastBookPage: 129 },
  { book: "人教版高中化学必修第二册", file: "chem-b2.pdf", bytes: 20200187, pages: 139, off: 5, lastBookPage: 129 },
  { book: "人教版高中化学选择性必修1 化学反应原理", file: "chem-x1.pdf", bytes: 12347748, pages: 139, off: 5, lastBookPage: 127 },
  { book: "人教版高中化学选择性必修2 物质结构与性质", file: "chem-x2.pdf", bytes: 10476075, pages: 115, off: 3, lastBookPage: 107 },
  { book: "人教版高中化学选择性必修3 有机化学基础", file: "chem-x3.pdf", bytes: 14980642, pages: 163, off: 5, lastBookPage: 154 },
  { book: "人教版高中生物学必修1 分子与细胞", file: "bio-b1.pdf", bytes: 19771634, pages: 141, off: 9, lastBookPage: 131 },
  { book: "人教版高中生物学必修2 遗传与进化", file: "bio-b2.pdf", bytes: 28807227, pages: 138, off: 9, lastBookPage: 126 },
  { book: "人教版高中生物学选择性必修1 稳态与调节", file: "bio-x1.pdf", bytes: 21801973, pages: 123, off: 9, lastBookPage: 111 },
  { book: "人教版高中生物学选择性必修2 生物与环境", file: "bio-x2.pdf", bytes: 28148776, pages: 126, off: 9, lastBookPage: 113 },
  { book: "人教版高中生物学选择性必修3 生物技术与工程", file: "bio-x3.pdf", bytes: 38564520, pages: 130, off: 9, lastBookPage: 117 },
];

module.exports = { KB_PDFS };
