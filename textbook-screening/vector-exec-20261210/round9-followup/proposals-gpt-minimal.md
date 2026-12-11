# 第九轮：待 GPT 审的五个改动点（最小送审包）

> 状态：用户 2026-12-11 10:19 拍板“大改包送 GPT 审，一次做完”。
> 按用户令：审稿只给改动点，不重读已定稿部分；五个点各自成包，可分开发送。
> 小修已由父级直接定、不送 GPT：① 离线 Q6 题面改回用户原话；② 比较提示词补结论定式
> （结论须写成“因此 X 更接近 Y”的完整句）；③ 通用找词提示词加列词上限 7 个；
> ④ 前端支持 $...$ 公式定界符。以下五个点全是大改（核验规则／护栏政策／回退链路）。

## 背景（共用证据，审稿人先读）

- 正式站 v0.4.6（ce0586b，第八轮）已上线。2026-12-11 09:16 浏览器重验 18 道：
  15 对、2 拒答、1 错。其中 Q6 拒答、Q13 两次生成异常是本轮要修的两题。
- Q6 原题（用户原话）：“细胞色素 c 猕猴和狗的差异”。正确材料：生物必修二 p107，
  猕猴与人的氨基酸差异 1 个、狗 11 个，结论应为猕猴更接近人类。
- Q13 通用问法（浏览器原话）：“请从英语练习册的单词矩阵中找出单词，列出你找到的单词”。
- 诊断复现（真实 /ask handler，round9-diag/results.json、gate-probe.js、confirm-exp.md）：
  Q6 原题 4 次复现全部正常作答、无拒答；Q13 通用问法两次复现主线均 finish_reason=length
  （2597、3129 字符）截断。

---

## 点 1：比较槽位检测——题里没 indicator 时从来源表头推断

### 现象与证据
- 现状：`parseComparisonSlot`（ai.js 874 行）要求题里有 `差异|相比|比较|相差`，
  且 `qInfo.attributes[0]`（QUESTION_ATTR_PHRASES，如“氨基酸差异”）非空。
  Q6 原题“细胞色素 c 猕猴和狗的差异”只有“差异”、没有属性词 → attributes=[]、slots=[]
  （gate-probe.js 实测），比较门禁对原题根本不适用；4 次复现答案都是无结论、无引用标记的
  unverified（数字对、结论缺失）。
- 离线 Q6 之所以 18/18，是因为第八轮验收把题面改成了显式问比较
  （“……氨基酸差异各是多少，哪个更接近人类”），测的是线上不存在的题。

### 拟改的单点
- 方案 A（推荐）：门禁时（checkComparisonAnswer 入口，ai.js 1099 行）若无 comparison 槽位，
  但问题含比较词（差异|相比|比较|相差）且含 ≥2 个实体，则从已发送来源里推断槽位：
  只认带数值表的来源形态——Markdown 表格（表头行含题中实体、数值行含数字）或
  图片描述“标注：X：n”形态；指标取表头里的度量词（如“氨基酸差异”），参考对象取表头
  里的共同比较对象（如“人”）；推断不出则门禁仍不适用（ok:true），不拦答案。
- 方案 B（备选）：题侧放宽——问题含比较词且含 ≥2 个实体时即建槽位，indicator 置空，
  由来源表头补齐；补不齐则门禁不适用。
- 请 GPT 裁决 A/B 取舍，并给出推断的准确口径：表头如何认定、实体如何匹配、
  多表／多指标时是否判歧义、非数值比较（“比较植物细胞和动物细胞的差异”）如何排除。

### 送审材料（只含该点）
1. `parseComparisonSlot`、`analyzeQuestion`（attributes 提取）、`checkComparisonAnswer` 入口原文；
2. gate-probe.js 的槽位实测输出（browser 原题 attributes=[]／offline 题 slots 含 comparison）；
3. 本节“拟改的单点”（A/B＋口径问题）。
- 不含：其他四点材料、Q13 材料、第八轮目录／引用材料。

### 预估用量
- 输入约 6k tokens；输出约 2–3k tokens。合计约 8–9k tokens。

### 验收标准
- Q6 原题复现：答案含数字 1／11＋正确结论＋引用标记、verified；无槽位推断的非数值
  比较题行为不变；后端比较单测全过；18 道重跑假认领 0 张。

---

## 点 2：门禁失效模式——解析失败不许谎称“材料不足”

### 现象与证据
- 现状：`comparisonFallback`（ai.js 1073 行）与 `checkComparisonAnswer` 第 4 步
  （ai.js 1136 行）在参考对象或数值缺失时，一律输出固定句
  “现有教材材料不足以确认比较结论。”（COMPARISON_UNKNOWN_ANSWER，ai.js 1070 行）。
- 体外证实这是谎报：只给 p103 Markdown 表格形态来源时，`extractSourceComparisonValues`
  取值为空（见点 3），fallback 精确输出线上拒答原文；但材料是够的（p103 表里有 1 和 11），
  只是解析器配不上。拒答与否取决于检索恰好送来哪种形态的块——是运气，不是保证。

### 拟改的单点
- 方案 A（推荐）：区分“材料真缺”与“解析失败”。来源正文里出现过槽位主体
  （实体名出现），但解析器没配出值 → 解析失败，不输出谎称句，改为 fail-open：
  原答案原样通过（ok:true），不拦截、不替换。来源里根本没出现过主体 → 材料真缺，
  保留固定拒答句。
- 方案 B（备选）：解析失败时转澄清（固定句改为“材料里有相关表格，但我没能确认具体数值，
  请告诉我……”），不 fail-open 也不谎称材料不足。
- 请 GPT 裁决 A/B 取舍，并给出“主体出现过”的准确判定口径（实体名出现是否足够；
  数字是否须同段出现；歧义值如何处理）。

### 送审材料（只含该点）
1. `comparisonFallback`、`checkComparisonAnswer` 第 3–4 步、`COMPARISON_UNKNOWN_ANSWER` 原文；
2. gate-probe.js 的 p103-only 实测输出（values=[] → 拒答原文）；
3. 本节“拟改的单点”（A/B＋口径问题）。
- 不含：其他四点材料、Q13 材料。

### 预估用量
- 输入约 5k tokens；输出约 2–3k tokens。合计约 7–8k tokens。

### 验收标准
- p103-only 用例不再输出谎称句（按裁决：fail-open 或转澄清）；材料真缺用例仍拒答；
  后端比较单测全过；18 道重跑假认领 0 张。

---

## 点 3：Markdown 表格按列配对解析

### 现象与证据
- 现状：`parseComparisonFactsInUnit`（ai.js 929 行）按逗号／顿号／分号／句号／换行切分句，
  要求同一分句内主体与数值相邻才算逐项明示。p103 正文的 Markdown 表格里，
  表头行“| 生物名称 | 黑猩猩 | 猕猴 | 狗 | …”与数值行“| 氨基酸差异/个 | 0 | 1 | 11 | …”
  分属不同分句，主体与数值永不同句 → 配对为 0（gate-probe.js 实测 values=[]）。
- 同一份材料，图片描述形态“标注：猕猴：1；狗：11”能正常配对（values=[猕猴=1@1, 狗=11@1]）。
  同一事实、两种形态，一种能取、一种取不到，是点 2 谎报的直接上游。

### 拟改的单点
- 方案 A（推荐）：在 `extractSourceComparisonValues`（ai.js 1048 行）里加 Markdown 表格
  配对：识别“| … |”表头行＋“|---|”分隔行＋数值行，按列对齐配对；数值行首格须是度量词
  （与槽位 indicator 一致，或 indicator 为空时取该行度量词作 indicator）；
  同一主体在多表／多行出现不同值 → 该主体歧义（沿用现有 ambiguousSubjects 语义）。
- 方案 B（备选）：只在 `parseComparisonFactsInUnit` 里把“|”当分隔符、把表格整块当一段处理，
  再走现有分句配对逻辑。
- 请 GPT 裁决 A/B 取舍，并给出表格认定的准确口径（分隔行是否必需；数值行首格如何认定
  为度量词；多数值行／合并单元格如何处理；非比较类表格是否排除）。

### 送审材料（只含该点）
1. `parseComparisonFactsInUnit`、`extractSourceComparisonValues` 原文；
2. p103 表格正文原样（表头行＋分隔行＋数值行）与 gate-probe.js 的 values=[] 输出；
3. 本节“拟改的单点”（A/B＋口径问题）。
- 不含：其他四点材料、Q13 材料。

### 预估用量
- 输入约 5k tokens；输出约 2–3k tokens。合计约 7–8k tokens。

### 验收标准
- p103-only 用例取值 [猕猴=1, 狗=11]、输出确定性比较句；图片形态用例行为不变；
  歧义值用例仍判歧义；后端比较单测全过；18 道重跑假认领 0 张。

---

## 点 4：headerRef 取错修复

### 现象与证据
- 现状：`extractSourceComparisonValues`（ai.js 1048 行）取第一个匹配
  `/与(.+?)的(?:氨基酸)?差异/` 的串当参考对象（headerRef），按来源顺序先到先得。
- 体外证实取错：Q6 来源里思考讨论句“人与猕猴和长臂猿的某段同源DNA的差异
  分别为2.4%、5.3%”排在表格句之前，headerRef 取成“猕猴和长臂猿的某段同源DNA”。
  无显式参考对象的问题（“猕猴和狗的氨基酸差异各是多少”，slot.reference=null），
  fallback 输出 nonsense：“猕猴与猕猴和长臂猿的某段同源DNA的氨基酸差异是1，
  狗与猕猴和长臂猿的某段同源DNA的氨基酸差异是11，因此猕猴更接近
  猕猴和长臂猿的某段同源DNA。”（gate-probe.js 实测）。
- 有显式参考对象时（slot.reference=“人”）headerRef 被覆盖，未爆；只在无参考对象时爆。

### 拟改的单点
- 方案 A（推荐）：headerRef 候选须是“表头型”匹配——匹配句所在 part 须同时含有
  可配对的数值表（Markdown 表格或“标注：X：n”形态）且表头含槽位主体；
  否则该候选作废；无合格候选时 headerRef 为 null（参考对象无法确认 → 门禁不适用，
  不拦答案、不编 nonsense）。
- 方案 B（备选）：改取最后一个匹配而非第一个（表格句通常在后），并要求匹配到的
  参考对象须是 QUESTION_ATTR_PHRASES 之外的短实体（≤4 字），超长串直接作废。
- 请 GPT 裁决 A/B 取舍，并给出“表头型”的准确判定口径。

### 送审材料（只含该点）
1. `extractSourceComparisonValues`、`comparisonFallback` 里 reference 的取值逻辑原文；
2. gate-probe.js 的无参考对象用例输出（nonsense 全文）；
3. 本节“拟改的单点”（A/B＋口径问题）。
- 不含：其他四点材料、Q13 材料。

### 预估用量
- 输入约 4k tokens；输出约 2k tokens。合计约 6k tokens。

### 验收标准
- 无参考对象用例不再输出 nonsense（按裁决：headerRef 为 null → 门禁不适用，
  或取到正确的“人”）；有参考对象用例行为不变；后端比较单测全过。

---

## 点 5：找词题 length 截断改走找词拒答、不经 Workers 备用

### 现象与证据
- 现状：`validateFinalAnswer`（providers.js 1656 行）对 finishReason==='length' 一律立即抛
  abnormal_answer；`ask()`／`askStream()` 的 catch（providers.js 约 1817／2100 行）
  走 Workers AI 备用一次；备用也异常时报“本次回答生成异常，请重试”。
  找词硬门 `checkWordFindAnswer`（providers.js 1576 行）在 `validateFinalAnswer` 成功之后
  才跑——主线一截断就抛错，根本到不了找词门。
- 实测：Q13 通用问法两次复现主线均 length 截断（2597、3129 字符）——“列出你找到的词”
  等于让模型无上限枚举，截断是必然的；备用 Workers（3B 小模型、同样 1024 tokens 上限）
  诊断时两次恰好接住（一次给了一串未核验的词、一次 3 个词 verified [5]），
  但线上两次都没接住。备用线是抛硬币，不能当 Q13 的兜底。
- 找词门本身工作正常：Workers 的 3 词答案能 verified，说明矩阵定位逻辑没问题。

### 拟改的单点
- 方案 A（推荐）：`ask()` 与 `askStream()` 里，abnormal 原因是 length 截断且
  `isWordFindQuestion(qForSearch)` 为真时，不走 Workers 备用，直接返回找词拒答
  （有图用 WORD_FIND_REFUSAL、无图用 WORD_FIND_REFUSAL_NO_IMAGE，providers.js 1454–1455 行），
  fallback=false；备用线自身 length 截断时同样改拒答、不抛错。
  非找词题的 length 截断保持现状（Workers 备用一次）。
- 方案 B（备选）：只在 `askStream()` 的流式 catch 里做上述分流，`ask()` 非流式保持现状；
  或只在备用也截断时才改拒答（主线截断仍先试备用一次）。
- 请 GPT 裁决 A/B 取舍，并给出分流的准确位置与口径：length 以外的 abnormal 原因
  （复写／泄漏／空回答）是否同样分流；拒答文本是否须过 `checkWordFindAnswer` 再确认；
  该拒答是否进历史存档（现有 abnormal 不存档、不进历史）。

### 送审材料（只含该点）
1. `validateFinalAnswer` length 段、`ask()`／`askStream()` 的 catch＋备用段、
   `checkWordFindAnswer`、`isWordFindQuestion`、两条拒答文案原文；
2. Q13 两次复现记录（主线 length 2597／3129 字符 → 备用接住／线上没接住）；
3. 本节“拟改的单点”（A/B＋口径问题）。
- 不含：其他四点材料、Q6 比较材料。

### 预估用量
- 输入约 6k tokens；输出约 2–3k tokens。合计约 8–9k tokens。

### 验收标准
- Q13 通用问法复现：主线截断后直接出找词拒答、不报“生成异常”、不走 Workers；
  非找词题 length 截断仍走 Workers 备用；找词门现有测试全过；
  18 道重跑 Q13（原题＋通用问法）0 编造、0 生成异常。

---

## 总预估
- 五点合计输入约 26k tokens、输出约 11–14k tokens，合计约 37–40k tokens 正文量。
- 对照第八轮实测：Codex 自身查代码＋跑实验的探索开销远大于正文量，
  第八轮正文预估 19–22k、实测 218,764 tokens（约 $0.28）。本轮按同等倍率估算，
  总量约 20–30 万 tokens、约 $0.25–0.40。
