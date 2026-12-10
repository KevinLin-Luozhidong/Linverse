# Linverse 问答第六轮跟进：格式 5“来源头 run 不得认领”修法送审稿

- 日期：2026-12-10；仓库 ~/workspace/linverse，分支 fix/qa-rework，HEAD ae1a2fa
- 审稿员：格式 5 审稿员（只审不改代码）；审稿模型：星驰 GPT gpt-6.1-sol（Codex 只读）
- **审稿范围只限本次格式 5 改动**，不重审第六轮已定稿部分（A/B 实验结论、B 臂不上生产、Q12 证明题、Q10 目录豁免、FAQ 门禁等均不在本次审稿范围内）。

## 1. 待审修法提案（原文）

> 来源头 run 不得作为认领证据——来源头只能作身份信息（定位出处），不能作正文证据。也就是说，verifyCitations 的格式 5 原文命中在匹配 run 时，必须排除完全落在来源头（headerText）内的 run；只有覆盖正文（bodyParts）内容且覆盖对应答案主张的 run 才能认领。

## 2. 触发案例 Q13-1B（实证，已离线复现）

- 出处：textbook-screening/vector-exec-20261210/round6-ab-acceptance/AB-REPORT-20261210.md 第 82 行与第 210 行（§4.1 与 §8 建议 3）；逐次日志 logs/q13-1b.log。
- 问题：`练习册上找单词`（无册、页、题号的开放追问）。
- 答案（关键句）：“例如，在【教材插图】人教版高中英语必修第一册WORKBOOK第89页中，我们可以找到单词 "UP" 和 "CH"。”
- 来源 1 的 bodyParts[0] 全文（图片描述块）：
  `【教材插图】人教版高中英语必修第一册\nWORKBOOK\n第89页其他：这是一张英语单词搜索游戏（Word Search）的插图，用于练习词汇查找。\n标注：O U P C H F M O B G J N L；R U A R B M C R A C K Z U；…；S U R V I V E；…；T R A P；T S U P P L Y E T C E C A；S T R I K E A R K K H H P`
- 事实：UP/CH 只是矩阵首行相邻字母（O U P C H…），不是该游戏的词；真词是 SURVIVE / SUPPLY / STRIKE / CRACK / TRAP / CRASH。
- 离线复现结果（node 直接调 backend/src/routes/ai.js 的 _test 导出，sentSources 与生产日志一致）：
  - `findVerbatimRuns` 产出唯一 run：sourceIdx 0，长度 **30 码点**，runStr = `【教材插图】人教版高中英语必修第一册WORKBOOK第89页`。
  - `parseQuestionSlots('练习册上找单词')` = `[]`（无模板）；`format5RunCoversClaims` 返回 **true**（见 §3 代码，slots 为空时无条件 true）。
  - `verifyCitations` 返回 `{status:'verified', verified:[{sourceNo:1, book:'人教版高中英语必修第一册', page_start:89, page_end:89}]}`——即一张 [1] 假认领卡。
- 关键核查（同一复现脚本）：
  - run 是否为归一化后 headerText 的子串？**否（false）**。headerText = `【教材来源1】《人教版高中英语必修第一册》人教版高中英语必修第一册｜WORKBOOK，第89页`，归一化（NFC＋去空白）后含 `》`、`｜`、`，` 等标点，run 字符串不是其子串。
  - run 是否为归一化后 bodyParts[0] 的子串？**是（true）**——run 完整落在 bodyParts[0] 首段的身份引导语 `【教材插图】人教版高中英语必修第一册 WORKBOOK 第89页其他：…` 之内。

## 3. 相关代码（backend/src/routes/ai.js，HEAD ae1a2fa）

### 3.1 findVerbatimRuns（约 1125 行）——只以 bodyParts 为匹配语料

```js
function findVerbatimRuns(text, sentSources, opts) {
  // ...
  const partsBySource = sentSources.map((s, si) => ({
    si,
    parts: (Array.isArray(s.bodyParts) ? s.bodyParts : []).map((p) => normNoSpace(p)).filter(Boolean),
  }));
  // 16 码点探针起步，向后扩展最长 run；runSources.size === 1 且 verbatimRunQualifies(runCP) 才入选
  // verbatimRunQualifies：run ≥16 码点、其中 ≥8 个字母/汉字/数字、至少含 1 个字母/汉字（纯数字、纯符号不算）
  // 屏蔽：buildVerbatimMask 把问题/主题/FAQ 问句及通用模板中连续 ≥8 码点的片段先屏蔽；不得跨原始 chunk 拼凑
}
```

要点：该函数**从不读取 headerText / extraHeaderTexts**；只要 run 文本出现在某 bodyPart 里即为候选。

### 3.2 format5RunCoversClaims（约 1286 行）——无槽位时无条件放行

```js
function format5RunCoversClaims(run, text, sentSources, opts, qInfo, slots) {
  if (!slots.length) return true;   // ← Q13 这类无模板问题直接 true
  const assertions = parseSlotAssertions(text, slots, qInfo);
  for (const slot of slots) {
    const mine = assertions.filter((a) => a.slot === slot);
    if (!mine.length) return false;
    if (!mine.some((a) => runCoversAssertion(run, a, sentSources, qInfo))) return false;
  }
  return true;
}
```

`runCoversAssertion` / `runRecordsOfSource` 同样只查 bodyParts：找包含 runStr 的局部记录再绑定事实。来源头 run 之所以能过关，有两层原因：(a) Q13 无槽位，检查本身 vacuous true；(b) 即使有槽位，run 所在的“记录”就是含身份引导语的图片描述块，记录内未必含答案主张。

### 3.3 verifyCitations（约 1440 行）格式 5 段注释与实现

- 循环：`for (const run of runs) { if (format5RunCoversClaims(...)) add(run.sourceIdx); }`
- 该段注释称：“来源头、书名页码、FAQ 问句、系统指令、证明指导不在 bodyParts 里，天然不作正文证据”。
- **该注释对图片描述块不成立**：生产 sentSources 的 bodyParts 首段本身就是身份引导语（见 §2 来源 1 的 bodyParts[0]），书名＋章节＋页码以正文形态进了匹配语料。
- runs 还被另外两处复用：`computeFactVeto` 的 alt 路径（unitFactsSupportedBy：run 在单元内＋runCoversFact 通过即可免 veto）与 `tryIndependentFactClaim`（任一跨源 run 即阻断独立认领）。

### 3.4 sentSources 的构造（backend/src/routes/kb.js 约 508–576 行）

- 每来源：`headerText = '【教材来源N】《书名》书名｜章节｜节，第X页'`（独立字段，不进 bodyParts）；`bodyParts = 该来源的 chunk 文本数组`；FAQ 归并时 `extraHeaderTexts` 另记 FAQ 头。
- 但图片描述 chunk 的文本本身以 `【教材插图】书名 章节 第X页…：描述…标注：…` 开头——身份信息以正文形态存在于 bodyParts 内，且与事实内容（字母矩阵标注）在**同一个 bodyPart** 里。

### 3.5 buildFinalQuestion 的资料说明（约 1578 行）

- intro 写明：“每段开头的【教材来源N】就是它的真实出处，引用时照抄编号与书名页码；来源头仅用于定位出处；不得整段输出来源头、重复书名或目录元数据。”
- 即：提示词层面已要求来源头只定位、不作证据；核验层未落实同一原则，是本次修法的动机。

## 4. 已有裁决与测试口径（不得推翻，只可补强）

- 第六轮 GPT-A 裁决第 3 条（textbook-screening/gpt-review-round6-A-verdict.md）：格式 5 须“合格 run 覆盖对应的答案主张，而非只与该句相邻；同时来源中的对应局部记录确实属于同一对象、关系和条件”；“单一来源覆盖全部所问关键主张；题型不支持、槽位未回答或主张无法解析时，格式 5 保持未确认”；fb-Q7、fb-Q10 应为 unverified。
- 第五轮 round5 测试（backend/test/qa-round5.test.js“原文命中”一节，已有且须回归通过）：
  - 15 码点不认领、16 码点认领；补充平面汉字按 1 码点算（15 不认领、16 认领）；
  - 题干复述先屏蔽（与问题连续重合 ≥8 码点即屏蔽），剩下的不足 16 码点不认领；
  - “来源头不能作正文证据：答案只照抄来源头”——但该用例的 fixture 里 headerText 与 bodyParts 是分离的（bodyParts 不含头文字），**未覆盖生产图片块“头文字在 bodyParts 内”的形态**；
  - 跨 chunk 不能凑长度；同一长串在两条来源里都有时多源歧义不选 top-1；纯数字串、纯符号串不认领。
- 第六轮 round6 测试（backend/test/qa-round6.test.js §3）：fb-Q7（[5] 的重合只支持表格介绍，不得转认 [2]）、fb-Q10（无课次槽位不认领）、demand 音标卡保留、无模板问题保留既有格式 5 行为。

## 5. 请 GPT 逐项裁决的问题

1. **总体裁决**：对 §1 提案给通过 / 需修改 / 反对，并给出理由。特别注意：提案字面定义是“完全落在来源头（headerText）内”，而 §2 实测证明 Q13-1B 的 30 码点 run **不在**归一化 headerText 内、而在 bodyParts 首段引导语内。按字面定义实施能否堵住 Q13-1B？若不能，定义应如何修正（例如“来源头”是否须扩为 headerText ＋ extraHeaderTexts ＋各 bodyPart 的身份引导前缀）？引导前缀的边界如何确定性地界定（例如以 `【教材插图】…第X页…：` 或 `标注：` 为界？或以书名／章节／页码字段拼出的身份串为准？）？请给出可直接写进代码的定义，不要只给方向。
2. **落点**：排除逻辑应放在哪一层？(a) `findVerbatimRuns`（候选生成时即排除头 run，使其永不成候选）；(b) `format5RunCoversClaims`（主张检查时排除）；(c) `verifyCitations` 格式 5 循环。须考虑 runs 被 `computeFactVeto` 与 `tryIndependentFactClaim` 复用的事实：只在 (b) 或 (c) 排除是否会漏掉 veto alt 路径与独立认领的头 run 影响？请明确指定唯一落点（或分层组合）及理由。
3. **部分重叠判定**：run 跨越头／正文边界时如何判定？以下情形请逐一给结论：(i) run 完全在头内；(ii) run 一端在头内、一端伸入正文事实句；(iii) run 完全在正文内但其中包含书名页码等身份片段；(iv) 同一字符串既是头文字、又逐字出现在正文事实记录里（例如正文句本身复述书名）。“正文部分本身须 ≥16 码点”与“正文重叠部分须覆盖答案主张”哪一个是必要条件？是否两者都要？
4. **无模板问题**：Q13 的问题无槽位，`format5RunCoversClaims` 现状是无条件 true。本次只排除头 run 是否足以让 Q13-1B 复现为 unverified？还是无模板问题下头 run 之外的其他非主张 run（如照抄字母矩阵行 “O U P C H…” 本身）仍可能认领，需要另设 guard？请界定本次改动的充分性边界：若不足，请说明缺口及最小补救（不得扩大为重审无模板放行规则本身，只裁决与本次改动的接口）。
5. **边界情形逐项判定**（与既有测试口径衔接，逐条给认领／不认领及理由）：15 码点不认领／16 码点认领；题干复述；来源头；跨 chunk；多源歧义；纯数字。请确认本次改动是否改变其中任一条的既有判定；若改变，指出哪一条、为什么。
6. **Q13-1B 复现后预期结果**：修法落地后，对 §2 的答案与 sentSources 逐项重跑，`findVerbatimRuns`、`format5RunCoversClaims`、`verifyCitations` 各应为何值？请写出期望值（run 列表、true/false、verified/status）。
7. **可直接实施的规格**：请写出实施员可照做的规格——改哪个函数、判断条件的伪代码或精确文字表述（归一化方式、比较单位按码点、头范围的构造方法）、以及新增／回归测试用例清单（至少覆盖：Q13-1B 复现、图片块头引导语、纯 headerText 形态、跨越头／正文边界、正文 16 码点真命中回归、demand 音标卡回归、fb-Q7/fb-Q10 回归）。另请裁决：verifyCitations 注释中“来源头不在 bodyParts 里”的不实断言是否须随本次改动一并修正措辞（只改注释）？
8. **风险与反例**：请给出至少两个可能被本次改动误伤的合法认领场景（例如正文事实句本身含有书名／页码、插图描述中明确写出的事实记录），并说明规格如何避免误伤；若无法完全避免，请说明取舍。

## 6. 输出格式要求

- 逐项回答 §5 的 8 个问题，每项先给结论（通过／需修改／反对，或认领／不认领），再给理由与规格。
- 最后给一份“实施规格摘要”（≤30 行）：函数、条件、边界判定表、Q13-1B 期望值、测试清单。
- 不讨论 A/B 实验、B 臂、Q12 证明题、Q10、FAQ、阈值与 main 分支；不建议改动核验之外的模块。
