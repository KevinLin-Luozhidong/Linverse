# Linverse 问答第八轮：四处核验规则点送审（一次全送四个包）

- 日期：2026-12-11；仓库 ~/workspace/linverse，分支 fix/qa-rework，HEAD 2c8a589＋Q6 提示词小修未提交
- 审稿员：只审不改代码；审稿模型：星驰 GPT gpt-6.1-sol（Codex 只读）
- **审稿范围只限本次四个核验规则点**，不重审已定稿部分（Q7 截断修法、Q13 找词硬门、格式 4 页码简写同句带书名、课次 veto、FAQ 门禁、Q12 证明题等均不在范围内）。
- 背景：`backend/src/routes/ai.js` 的 `verifyCitations(answer, refs, opts)` 决定答案是否拿到引用卡：返回 verified 即出卡，unverified 即不出卡。格式 1＝显式编号（下文用 \u3010\u6559\u6750\u6765\u6e90N\u3011 表示，即字面量）；格式 2/3＝《书名》第 X 页；格式 4＝只有页码的简写（须同句带书名，来源页区间须完整覆盖被引页区间）；格式 5＝原文命中（连续 ≥16 码点与某来源正文逐字重合）。登记前有 veto：`computeFactVeto`（事实不支持时禁认领编号）＋`computeLessonVeto`（课次证据门禁）＋`checkElementTriples`（元素名三元组错位时整题 veto）。`parseQuestionSlots` 把问题解析为有限模板槽位（lesson／year／yesno／numeric／formula／verb／phonetic／definition）；`parseAnswerFacts` 按槽位解析答案中的事实断言；`bindFactToSource` 把断言绑定到来源正文。
- 请对四个包各自给出明确裁决（口径／取舍／放哪层／阈值），并给出准确的判定口径和边界条件；不需要写代码，只裁决。
- 约束：本次审稿只读提案所附代码段与下列文件，不得全库翻代码、不得跑全量实验；如需核对实现细节，只读 `backend/src/routes/ai.js`、`backend/src/routes/kb.js` 的指名函数。

---

## 包 A：Q6 核验加 comparison 槽位

### 现象与证据
- 浏览器 live（2026-12-10 23:57）：Q6"细胞色素 c 猕猴和狗的差异"，数字对（猕猴 1、狗 11），结论颠倒，称"狗比猕猴更接近人类"。上轮浏览器重验答对过，代码改动未触及此题，暂判模型方差，但不能因此忽略。
- 材料全对：来源 1 生物必修二 p107，猕猴 1、狗 11，已 verified；失败在生成推理，不在检索。
- 离线 Q6 题面只问数字（"各是多少"），结论从未被验收；本轮验收已把 Q6 题面改问比较。
- `parseQuestionSlots` 对 Q6 返回 []（无"是什么／有哪些／定义"等触发词），`computeFactVeto` 因 slots 为空直接放行。

### 相关代码

`parseQuestionSlots`（ai.js 约 525–575 行）：
```js
function parseQuestionSlots(question, topicQuestion) {
const q = [...new Set([(question || '').trim(), (topicQuestion || '').trim()].filter(Boolean))].join(' ');
const qInfo = analyzeQuestion(question, topicQuestion);
const slots = [];
if (/哪一课|第几课|课次/.test(q)) { /* lesson 槽位 */}
if (/哪一年|哪年/.test(q)) slots.push({ kind: 'year',...});
if (/(有没有|是否|是不是)/.test(q)) { /* field/yesno 槽位 */}
if (/是多少|多少/.test(q) && qInfo.attributes.length) slots.push({ kind: 'numeric', attribute: qInfo.attributes[0]});
if (/公式|方程式/.test(q)) slots.push({ kind: 'formula'});
if (/过去式|过去分词/.test(q)) { /* verb 槽位 */}
if (/音标/.test(q)) { /* phonetic 槽位 */}
if (!slots.length && /(是什么|是什么意思|有哪些|定义)/.test(q)) { /* definition 槽位 */}
return slots;
}
```

`analyzeQuestion` 的参考实体抽取（ai.js 约 493 行起）：
```js
// 参考实体：问题里"X与Y的差异／相比"结构中与后的 Y（如 Q6 的"人"）；
// 答案侧配对时排除参考实体，只认主体实体。
let references = [];
const refM = q.match(/(.+?)与(.+?)(的.+差异|相比|比较|相差)/);
if (refM) { for (const e of entities) if (refM[2].includes(e)) references.push(e);}
```

`parseAnswerFacts`（ai.js 约 846–866 行）：
```js
function parseAnswerFacts(answer, qInfo, slots) {
const kinds = new Set(slots.map((s) => s.kind));
const facts = [];
for (const unit of splitAnswerUnits(answer)) {
if (kinds.has('numeric') || kinds.has('year')) facts.push(...parseNumericFactsInUnit(unit.text, qInfo));
if (kinds.has('formula')) facts.push(...parseFormulaFactsInUnit(unit.text, qInfo));
if (kinds.has('field') || kinds.has('yesno')) facts.push(...parseYesNoFactsInUnit(unit.text, qInfo, slots));
if (kinds.has('verb')) facts.push(...parseVerbFactsInUnit(unit.text, qInfo, slots));
}
// 去重（同 kind＋同关键字段）。
return facts.filter(/* 同 kind＋同关键字段去重 */);
}
```

`computeFactVeto` 开头与 checkUnit（ai.js 约 1490–1510 行）：
```js
function computeFactVeto(text, sentSources, refs, opts, qInfo, slots, units, runs) {
const banned = new Set();
if (!slots.length) return banned; // 无槽位直接放行——Q6 的现状
const checkUnit = (unitIdx, sourceNo) => {
if (unitIdx == null) {
if (parseAnswerFacts(text, qInfo, slots).some((f) => f.status === 'parsed')) banned.add(sourceNo);
return;
}
const unitFacts = parseAnswerFacts(units[unitIdx].text, qInfo, slots);
if (!unitFacts.length) return;
if (!unitFactsSupportedBy(unitFacts, units[unitIdx].text, sourceNo, sentSources, qInfo, runs)) banned.add(sourceNo);
};
// 格式 1：显式编号。for (const mk of attachMarkers(text, units)) checkUnit(mk.unitIdx, mk.sourceNo);
// 格式 2/3：《书名》第X页。格式 4：页码简写。
}
```

### 拟改的单点
- `parseQuestionSlots` 增加 comparison 槽位：问题含"差异／相比／比较／相差"且有两个以上实体时，`slots.push({ kind: 'comparison', entities: [...], reference})`。实体与参考实体沿用 `analyzeQuestion` 已有抽取。
- `parseAnswerFacts` 增加 comparison 断言解析：答案中"实体＋数值"的配对绑定，以及结论方向（谁更接近／更大／更小）。
- `computeFactVeto` 增加 comparison 检查：配对数值与来源绑定不一致、或结论方向与数值比较结果相反时，禁认该来源。
- 请 GPT 裁决：comparison 断言的准确解析口径（数值配对怎么绑、结论方向怎么判、"更接近"这类关系词怎么映射到数值大小关系）；是否只审数值比较类（氨基酸差异数）还是通用比较；结论写反时是禁认领，还是触发拒答／重答。

### 验收标准
- Q6 新题面（问比较）离线多次结论不再写反；comparison 槽位现有测试全过；18 道重跑不退步。

---

## 包 B：Q11 kb_faq 加一行标准问答

### 现象与证据
- 教材原文（语文必修下 p148，注释 m，全文在库，kb_chunks id 2599/2600）：
"m﹝盘盘焉，囷（qūn）囷焉，蜂房水涡〕回环曲折，像蜂房，像水涡（一样稠密层叠）。盘盘，盘旋的样子。囷囷，曲折回旋的样子。"
- 注释里没有"粮仓"二字；浏览器错答"囷囷＝结构紧密、房屋密集如蜂巢"是邻注释"蜂房水涡"串味；"盘盘"只说"错综复杂"丢了"盘旋"。
- kb_faq 现有 97 行，无"盘盘／囷囷／阿房宫"相关行（已查 LIKE，无重复）；标准问答命中时逐字照抄答案（既有机制，FAQ 阈值 0.3 不动）。

### 拟改的单点
- kb_faq 新增一行（profile_id 0，embedding 用 embedding-3 对问题文本做向量）：

| 字段 | 值 |
|---|---|
| question | 阿房宫赋里盘盘焉囷囷焉是什么意思 |
| answer | 盘盘，盘旋的样子；囷囷，曲折回旋的样子。整句是说阿房宫回环曲折，像蜂房、像水涡一样稠密层叠。 |
| book | 人教版高中语文必修下册 |
| chapter | 第八单元 |
| page_start / page_end | 148 / 148 |

- 请 GPT 裁决：答案措辞——是否加入"囷是圆形的粮仓，囷囷即回旋得像粮仓一样"（教材注释无"粮仓"二字，但 18 道验收标准以"回旋如粮仓"为正确；加入是否算超出教材）；chapter 字段取值（第八单元，与 kb_chunks 一致）；该行与现有 FAQ 行有无冲突／误触发风险（邻近问句如"蜂房水涡是什么意思"会不会误命中；FAQ 门禁是否须加）。

### 验收标准
- Q11 原题跑检索，FAQ 命中（distance < 0.3）且答案逐字采用本行；邻近问句不误命中；18 道重跑不退步。

---

## 包 C：目录 A 课次问题确定性取目录＋B 无目录证据不得断言课次

### 现象与证据
- 浏览器 live 目录回归 2/4：百合花答第 4 课（应第 3 课）、阿房宫赋答第 8 课（应第 16 课）；两处错误答案都没引用目录源，veto 没拦是职责边界（veto 只管引用登记，不管答案正文）。
- 检索侧（kb.js 约 468–487 行）：目录豁免只扫描 fused（融合后 top 结果），目录块不进融合 top-9 就拿不到，不主动取。
- 提示词侧（ai.js Q10_LESSON_NOTE，约 1910 行）："不得编造课次"只在"问课次＋材料含目录"双条件时才追加；没目录的那轮模型收不到这句。
- 目录回归另两处是对的（立在地球边上放号第 2 课、短歌行第 7 课）。

### 相关代码

kb.js 目录豁免（约 468–487 行）：
```js
// Q10 目录豁免（第六轮 GPT-B 裁决 2）：仅限课次意图；目录块须通过既有检索
// 门槛（已在 fused 里），按融合原序混入候选、占现有 1 个来源名额。
let directoryLessonNo = null;
let directoryRow = null;
if (isLessonQuestion(question)) {
const lessonName = extractLessonName(question);
if (lessonName) {
for (const r of fused) {
const dir = parseDirectoryBlock(r);
if (!dir) continue;
const num = directoryLessonMatch(dir, lessonName);
if (num!= null) {
directoryRow = r; directoryLessonNo = num;
break;
}
}
}
}
const nonPreface = fused.filter((r) => r.page_start > 0 || r === directoryRow);
```

ai.js Q10 课次提示句（约 1910 行）与触发条件（约 1950–1957 行）：
```js
const Q10_LESSON_NOTE = '若用户问的是第几课、哪一课，且上述材料中含有目录，请按目录中的课名条目直接给出课次（例如"第1课"），并在该句末写\u3010\u6559\u6750\u6765\u6e90N\u3011；目录中没有该课时，不得编造课次。';
const LESSON_QUESTION_RE = /哪一课|第几课|课次/;
// 材料是否含目录结构：独立"目录"标题行＋单元标题＋至少两条不同编号的课名条目。
function contextHasDirectoryBlock(context) { /* 见 ai.js 约 1918 行 */}
const lessonNote = (LESSON_QUESTION_RE.test(q) && contextHasDirectoryBlock(context))
? `\n${Q10_LESSON_NOTE}\n`
: '';
```

`computeLessonVeto` 口径摘要（ai.js 约 1658–1664 行）：目录来源按结构化目录解析，找到所问课名且课次相同才允许；找到课名但课次不同只禁该来源；目录中没有所问课名视为"该来源不能证明"，该来源不应登记，但不做全局答案 veto。非目录来源：不从章节号、页码或普通数字推断课次；只有正文同一事实记录明确写出"课名＋第 N 课"时才可作证据，否则该来源不能支持课次主张。

### 拟改的单点
- A（检索侧，kb.js searchKbContext）：课次问题确定性取目录——isLessonQuestion 且 lessonName 非空时，若 fused 里未命中目录豁免，追加一次确定性目录查询（kb_chunks 中 page_start<=0 的目录块，按 parseDirectoryBlock 解析、课名精确匹配，复用 directoryLessonMatch），命中则按现有豁免口径混入（占现有 1 个来源名额，不另开）；未命中则无目录。
- B（提示词侧，ai.js buildFinalQuestion）：无目录证据时追加反向说明——问课次且材料无目录结构时，追加"上述材料中没有目录，无法从目录确认课次；不得凭记忆编造课次，如无法确认请说无法从教材确认"（措辞请 GPT 定，与 Q10_LESSON_NOTE 互斥）。
- 请 GPT 裁决：A 的查询口径（是否限定同书、课名多本同名时怎么办、查不到目录时是否降级）；B 的措辞与触发条件；无目录证据时答案写出课次应如何处理（是否也须在核验层拦截——veto 只管引用登记，不管正文；正文断言是否需要一道新门）。

### 验收标准
- 目录回归 4/4（百合花、阿房宫赋、立在地球边上放号、短歌行）；无目录证据的课次问法不再编造课次；18 道重跑不退步。

---

## 包 D：Q14 四项

### 现象与证据
- 浏览器 live Q14（向心加速度公式）：正文先称"教材来源 1（未核验）的第 31 页找到"，同句又引用第 33–34 页、第 33 页，同一公式页码自相矛盾；33 页与 33–34 页为同章重复卡。引用卡共 4 张。
- 真来源 1（31–32 页，有公式定义）被 veto 封了：模型把标记写在句首，findUnitForMarker 附着不到事实单元（规则 A 要求 ui>0、规则 B 要求纯标记行、规则 C 要求标记在单元句末，句首标记三条全不中，unitIdx=null），checkUnit(null) 遇整题有可判定事实即 ban，前端标成"（未核验）"。
- 不含公式的来源 2、4、5（32–33、33、34–35 页）却被格式 2/3"页区间重叠即认领"（inRange 重叠判定）批量放行。
- 格式 4：同一本书多个来源都完整覆盖被引区间时全部登记，不判歧义（只判多本书歧义：books.size!== 1 才跳过）。
- 引用附着的单元无可判定事实时（如"在第 31 页找到"这类元句），登记不做事实补验。
- 离线 3 次全是无标记答案，天然抓不到这个 bug；本轮验收已加固定引用句式用例（句首标记＋另句引页）。

### 相关代码

`findUnitForMarker`（ai.js 约 1054–1110 行）：
```js
function findUnitForMarker(text, units, start, end) {
const ui = units.findIndex((u) => start >= u.start && start < u.end);
if (ui < 0) return null;
const unit = units[ui];
const stripped = unit.text.replace(//g, '').trim();
const isMarkerOnly = stripped === '' || /^[\s。！？；、，]*$/.test(stripped);
const beforeInUnit = text.slice(unit.start, start);
// A. 标记在单元开头、其前只有空白，且上一单元以句读收尾：附着于紧邻的前一事实单元。
if (/^\s*$/.test(beforeInUnit) && ui > 0) {
const prev = units[ui - 1];
const gap = text.slice(prev.end, start);
if (/[。！？；.!?]$/.test(prev.text.trim()) && (isMarkerOnly ||!/\n\s*\n/.test(gap))) {
if (/^(---+|\*\*\*+|___+)$/.test(prev.text.trim()) || /^```/.test(prev.text.trim())) return null;
return ui - 1;
}
if (!isMarkerOnly) return null;
}
// B. 纯标记独立行：向前归属紧邻的前一事实单元。
if (isMarkerOnly) { /* 向前找第一个非空单元，遇分隔线／围栏返回 null */}
// C. 标记在单元句末（其后只有空白或句读）：附着于本单元。
const after = text.slice(end, unit.end);
if (/^[\s。！？；、，]*$/.test(after)) return ui;
// D. 单元中部、前置或归属不明的标记：本轮不认领。
return null;
}
function attachMarkers(text, units) {
const res = [];
const re = //g;
let m;
while ((m = re.exec(text))!== null) {
const a = Number(m[1]);
const b = m[2]? Number(m[2]): a;
const unitIdx = findUnitForMarker(text, units, m.index, m.index + m[0].length);
for (let n = a; n <= b; n++) res.push({ sourceNo: n, unitIdx, index: m.index});
}
return res;
}
```

`verifyCitations` 格式 2/3 与格式 4（ai.js 约 1800–1860 行）：
```js
const inRange = (r, ps, pe) => {
const rs = r.page_start > 0? r.page_start: 1;
const re = r.page_end > rs? r.page_end: rs;
return ps <= re && pe >= rs; // 重叠即认领——待改
};
// 格式 2/3：《书名》第X页
sent.forEach((r, i) => {
const rb = norm(r.book); const cb = norm(book);
if (rb!== cb &&!rb.includes(cb) &&!cb.includes(rb)) return;
if (inRange(r, ps, Math.max(pe, ps))) add(i);
});
// 格式 4：页码简写须与书名出现在同一句单元内才认领；来源页区间须完整覆盖被引页区间。
const covering = [];
sent.forEach((r, i) => {
const rb = norm(r.book);
if (!titles.some((t) => { const cb = norm(t); return rb === cb || rb.includes(cb) || cb.includes(rb);})) return;
const rs = r.page_start > 0? r.page_start: 1;
const re = r.page_end > rs? r.page_end: rs;
if (rs <= ps && pe <= re) covering.push(i);
});
const books = new Set(covering.map((i) => norm(sent[i].book)));
if (books.size!== 1 ||!covering.length) continue;
covering.forEach((i) => add(i)); // 同书多源全覆盖时全部登记——待改
```

`computeFactVeto` 格式 2/3/4（ai.js 约 1533–1600 行）：与 verifyCitations 同口径的 inRange 重叠判定；格式 4 命中多本书判歧义（books.size!== 1 跳过），同书多源不判歧义。

### 拟改的单点（四项，各自独立裁决）
- D1 句首标记附着：findUnitForMarker 增加前向附着——标记在单元开头、其后同一单元内有正文时，附着于本单元（ui=0 时必走此路；ui>0 且上一单元不以句读收尾时也走此路）；附着后 checkUnit 照常核验该单元事实绑定，不通过则禁认。问 GPT：前向附着是否安全（有无误附着场景）；与规则 A（向后附着）的优先级。
- D2 格式 2/3 改重叠为覆盖：verifyCitations 与 computeFactVeto 的格式 2/3 中，inRange 重叠判定改为来源页区间完整覆盖被引页区间（与格式 4 同口径：rs <= ps && pe <= re）。
- D3 格式 4 多源判歧义：同一本书多个来源都完整覆盖被引区间时，不再全部登记。问 GPT：都不登记，还是只取最窄区间／页码最接近的一个；与独立事实认领的衔接。
- D4 事实无关句引用补验：引用附着的单元无可判定事实时，不凭该单元单独登记；改为以整题事实绑定为准（整题可判定事实须绑定到该来源），否则不登记。问 GPT：补验口径（整题绑定还是不登记）、与 D1 的衔接。
- 另：前端不合并嵌套区间——D2/D3 落地后同一公式的多页码卡应不再出现；若仍出现，前端合并属小修，不在本包。

### 验收标准
- Q14 固定引用句式用例（句首标记＋另句引页）通过——真来源登记、错来源不登记、同一公式不出现自相矛盾页码；格式 2/3/4 现有测试全过；18 道重跑假认领 0 张。

---

## 合计
- 四个包正文合计约 35k tokens（输入约 23k＋输出约 12k）。
- Codex 自身探索开销：上轮三包正文预估 19–22k、实际 791,875 tokens（约 $1.01），Codex 自行查代码并跑实验占大头。本轮已把关键代码段原文附在送审材料里，探索应大幅收窄，但仍按上轮实测留足余量：合计预估 300k–800k tokens，约 $0.40–1.00。
