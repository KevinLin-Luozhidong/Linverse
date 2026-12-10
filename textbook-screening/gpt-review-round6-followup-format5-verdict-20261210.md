# Linverse 问答第六轮跟进：格式 5“来源头 run 不得认领”修法——星驰 GPT 裁决原文

- 日期：2026-12-10；分支 fix/qa-rework，HEAD ae1a2fa
- 审稿模型：星驰 GPT gpt-6.1-sol（Codex 只读，-s read-only）；送审稿：textbook-screening/gpt-review-round6-followup-format5-prompt-20261210.md
- 以下为 GPT 裁决原文，未改动一字（仅加本头）。

---

## 1. 总体裁决：需修改

目标正确，但 §1 的字面定义不够，直接按“`run` 是否完全落在 `headerText` 内”实现，**不能堵住 Q13-1B**。

原因：

- `findVerbatimRuns` 当前只读取 `bodyParts`，不读取 `headerText` 或 `extraHeaderTexts`。
- Q13-1B 的 run 不在 `headerText` 中，而是在图片描述 `bodyParts[0]` 的开头身份引导语中。
- 因此，单纯比较 `runStr` 与 `headerText`，结果仍会把该 run 当正文命中。

应把“来源头”定义为**来源级受保护范围**，包括：

1. `headerText` 的规范化文本；
2. 全部 `extraHeaderTexts` 的规范化文本；
3. `bodyParts` 开头可确定识别为来源身份引导语的前缀；
4. `标注：`、`标注:` 这类结构性分隔标签本身，但不包括其后的事实内容。

当前数据形态下，图片块前缀应定义为：

> 当某个 `bodyPart` 以 `【教材插图】` 开始，并且在第一个分隔冒号之前同时包含该来源的书名标识和页码／“前言”标识时，从 `bodyPart` 开头一直到该页码标识之后的第一个 `：` 或 `:`，均属于来源身份引导前缀。

因此，Q13-1B 中：

```text
【教材插图】人教版高中英语必修第一册WORKBOOK第89页其他：
```

应整体视为受保护前缀；后面的：

```text
这是一张英语单词搜索游戏……
标注：
O U P C H……
```

才是正文区域。

不要把正文中任意位置出现的书名、章节或页码全部标成来源头，否则会误伤合法事实。

---

## 2. 落点：`findVerbatimRuns` 必须处理，`format5RunCoversClaims` 做防御性复核

结论：采用 **(a) 为主、(b) 为防御、(c) 不增加独立逻辑** 的分层方案。

### 必须落在 `findVerbatimRuns`

原因是 `runs` 会继续流入：

- `format5RunCoversClaims`
- `computeFactVeto` 的 `unitFactsSupportedBy` 替代路径
- `tryIndependentFactClaim`

如果只在格式 5 登记循环中排除：

```js
for (const run of runs) { ... }
```

则来源头 run 仍可能影响 veto 或独立事实认领。

`findVerbatimRuns` 应只返回至少存在一个**完整落在正文区域内**的来源命中。来源头专属 run 不应进入 `runs`。

还有一个实现细节很重要：不能先沿用现有“原始 `includes` 命中、扩展到最长 run、最后再过滤”的算法，然后只在末尾剔除。因为一个从来源头开始、跨入正文的候选可能把 `i` 推进到正文之后，导致真正的正文起点被跳过。

应在以下三个阶段都使用“正文命中”判断：

1. 16 码点 probe 是否命中；
2. 向后扩展候选时是否仍命中；
3. 最终确定 `runSources` 时是否存在完整正文命中。

### `format5RunCoversClaims` 做防御性复核

在函数最前面增加同一共享谓词：

```js
if (!runHasEligibleBodyOccurrence(run, sentSources)) return false;
```

随后保留现有：

```js
if (!slots.length) return true;
```

这样不会重审无模板规则，只确保一个来源头-only run 即使被测试或未来代码直接传入，也不能通过。

### `verifyCitations` 不应再实现第三份排除逻辑

否则三层规则容易漂移。`verifyCitations` 只消费已经过滤过的 `runs`。

---

## 3. 部分重叠判定

结论：**严格要求 run 的整个来源命中落在正文区域内；跨边界的命中不计。**

| 情形 | 结论 | 理由 |
|---|---|---|
| (i) run 完全在来源头内 | 不认领 | 来源身份不能作正文证据 |
| (ii) 一端在来源头、一端伸入正文 | 不认领该次命中 | 该 run 本身包含来源头，不能用“跨进正文”洗掉头部 |
| (iii) run 完全在正文内，但包含书名／页码 | 可认领，但仍须满足主张覆盖 | 只保护结构化的来源头范围，不保护正文中任意位置的身份事实 |
| (iv) 同一字符串同时出现在来源头和正文事实记录 | 可认领正文那一次命中 | 判定按“来源中的具体 occurrence”进行，不按字符串全局否决 |

必要条件应同时满足：

1. `runCP.length >= 16`；
2. 存在一个 `runStr` 在 `bodyPart` 中的完整 occurrence，且该 occurrence 的每一个码点都不在受保护范围；
3. 对有模板的问题，该 occurrence 所在记录还必须覆盖对应答案主张。

不建议采用“只要正文重叠部分达到 16 码点就算通过”。那会允许一个包含来源头的跨边界 run 取得认领资格。

因此，本次定义是：

> **完整正文 occurrence 本身至少 16 码点；跨边界 occurrence 不计。**

---

## 4. 无模板问题：对 Q13-1B 足够，但不是一般性主张校验

结论：**对 Q13-1B 足够；对所有无模板问题不够。**

Q13-1B 的唯一 30 码点 run 是图片块开头的身份引导语。过滤后没有剩余 run，所以该案例可以变为 `unverified`。

但如果无模板答案另外逐字抄出：

```text
O U P C H F M O B G J N L
```

并且其中有连续至少 16 个码点满足现有资格条件，那么它仍可能成为正文 run；由于 `slots` 为空，现有逻辑仍会：

```js
if (!slots.length) return true;
```

这属于既有“无模板问题保留格式 5 行为”的范围，不是来源头排除本身能解决的问题。

本次修法的充分性边界应明确为：

- 能保证：来源头-only run 不再认领；
- 能保证：Q13-1B 的已知假认领消失；
- 不能保证：无模板问题中的任意正文长串都一定对应答案主张。

若要阻止矩阵整行等非主张正文，还需要另设无模板事实／词条校验规则，不能伪装成来源头修法，也不应并入本次审稿范围。

---

## 5. 边界情形裁决

结论：除新增的“嵌入式来源头”情形外，既有判定均不改变。

| 情形 | 本次判定 | 是否改变既有口径 |
|---|---|---|
| 15 码点 | 不认领 | 不改变 |
| 16 码点 | 认领，前提是完整正文命中 | 不改变 |
| 题干复述 | 不认领；继续由 mask 处理 | 不改变 |
| 来源头 | 不认领，包括嵌入 `bodyParts` 开头的图片身份前缀 | **补强生产形态** |
| 跨 chunk 拼接 | 不认领 | 不改变 |
| 多源歧义 | 不选 top-1，保持未确认 | 不改变 |
| 纯数字串 | 不认领 | 不改变 |
| demand 音标卡 | 继续认领来源 2 | 不改变 |
| fb-Q7 | 继续 `unverified` | 不改变 |
| fb-Q10 | 继续 `unverified` | 不改变 |

特别是 16 码点用例：如果 16 码点命中完全位于正文区域，应继续认领；如果其中一部分落在来源头，则不认领，即使总长度达到 16。

---

## 6. Q13-1B 修法后的预期结果

对题目：

```text
练习册上找单词
```

以及给定答案和 `sentSources` 重跑，预期如下。

### `findVerbatimRuns`

```js
[]
```

原先的唯一候选：

```js
{
  sourceIdx: 0,
  runStr: '【教材插图】人教版高中英语必修第一册WORKBOOK第89页'
}
```

因其 occurrence 完全落在受保护的图片身份引导前缀内，不再返回。

### `format5RunCoversClaims`

生产路径中没有 run，因此该函数不会被调用。

若新增防御性单测，直接构造原先那个 header-only run 调用时，预期：

```js
false
```

这是因为它不具备完整正文 occurrence；不是因为 `slots` 是否为空。

### `verifyCitations`

预期：

```js
{
  status: 'unverified',
  verified: []
}
```

不能返回：

```js
{
  status: 'verified',
  verified: [{ sourceNo: 1, ... }]
}
```

---

## 7. 可直接实施的规格

### 改动函数

只改：

- `backend/src/routes/ai.js`
  - `findVerbatimRuns`
  - `format5RunCoversClaims`
  - 新增共享的来源头范围／正文 occurrence 辅助函数
  - 修正格式 5 注释
- `backend/test/qa-round5.test.js`
- `backend/test/qa-round6.test.js` 或新增同范围 follow-up 测试

不需要改 `kb.js`；现有 `headerText`、`extraHeaderTexts`、`bodyParts` 已足够构造判断。

### 归一化

统一使用：

```js
String(value || '').normalize('NFC').replace(/\s+/gu, '')
```

长度、范围和 occurrence 位置全部使用：

```js
Array.from(normalized)
```

不能使用 UTF-16 `.length`。

### 受保护范围构造

伪代码：

```js
function buildProtectedHeaderRanges(source, partCP) {
  const part = partCP.join('');
  const ranges = [];

  for (const header of [
    source.headerText,
    ...(Array.isArray(source.extraHeaderTexts)
      ? source.extraHeaderTexts
      : []),
  ]) {
    const h = normNoSpace(header);
    if (h && part.startsWith(h)) {
      ranges.push([0, codePoints(h).length]);
    }
  }

  const identity = parseIdentityFromHeader(source.headerText);
  const prefix = findLeadingIdentityPrefix(part, identity);

  if (prefix) {
    ranges.push([0, prefix.endCP]);
  }

  for (const marker of findAllMarkers(part, /标注[：:]/gu)) {
    ranges.push([marker.startCP, marker.endCP]);
  }

  return mergeRanges(ranges);
}
```

`findLeadingIdentityPrefix` 的当前确定性规则：

- 起点必须是 `【教材插图】`，或正文开头直接是来源书名标识；
- 前缀中必须出现该来源的书名 token；
- 前缀中还必须出现同一来源的页码 token或 `前言`；
- 从起点到页码／前言之后的第一个 `：` 或 `:` 为受保护范围；
- 未满足上述结构时，不把任意书名／页码文本猜成来源头。

`headerText` 和 `extraHeaderTexts` 的精确匹配只保护 bodyPart 的开头，不保护正文中间偶然出现的同样字符串。

### occurrence 判定

```js
function hasFullBodyOccurrence(partCP, needleCP, protectedRanges) {
  for (const start of allOccurrences(partCP, needleCP)) {
    const end = start + needleCP.length;
    const overlapsHeader = protectedRanges.some(([a, b]) =>
      start < b && end > a
    );
    if (!overlapsHeader) return true;
  }
  return false;
}
```

`findVerbatimRuns` 的 probe、扩展和最终 `runSources` 都必须调用该谓词，而不能继续使用不区分来源头的 `parts.some(p => p.includes(...))`。

每个返回的 run 最好保存：

```js
{
  sourceIdx,
  runCP,
  runStart,
  runEnd,
  runStr,
  bodyOccurrences
}
```

`format5RunCoversClaims` 先执行：

```js
if (!runHasEligibleBodyOccurrence(run, sentSources)) return false;
```

然后保留原有槽位逻辑：

```js
if (!slots.length) return true;
```

### 必增／必回归测试

至少包括：

1. Q13-1B 完整复现：嵌入图片头 run 不再产生候选，最终 `unverified`；
2. `【教材插图】书名 WORKBOOK 第89页：事实正文`：头前缀不认领，冒号后的 16 码点事实可认领；
3. `bodyParts` 完全等于 `headerText`：不认领；
4. `extraHeaderTexts` 作为 FAQ 头：不认领；
5. run 从头部跨入正文：不认领；
6. run 完全位于正文且长度 16：继续认领；
7. 同一字符串头部有一次、正文有一次：只要正文 occurrence 覆盖主张，允许认领；
8. 正文中间出现书名／页码，但不是引导前缀：不应被误屏蔽；
9. 15／16 码点和补充平面汉字边界回归；
10. 题干复述、跨 chunk、多源歧义、纯数字回归；
11. demand 音标卡回归；
12. fb-Q7、fb-Q10 回归；
13. 无模板普通正文长串继续保持既有行为，防止本次改动意外重审无模板规则。

### 注释

结论：**必须修正注释。**

当前“来源头、书名页码……不在 `bodyParts` 里”的断言与生产图片块不符。建议改为：

> 来源头字段、FAQ 来源头以及 `bodyParts` 中可识别的身份引导前缀不作正文证据；格式 5 只接受完整落在正文区域内的原文命中。不得假设所有来源头都位于 `bodyParts` 之外。

只改注释不会解决问题，但实现和注释应同步。

---

## 8. 风险与反例

### 反例一：正文事实句中间出现书名／页码

例如：

```text
本题在正文中明确说明，人教版高中英语必修第一册第89页的矩阵含有……
```

如果只保护 bodyPart 的结构化开头，这段中间的书名／页码不会被误判为来源头。只要完整 run 位于正文，并且主张覆盖检查通过，可以认领。

### 反例二：图片描述事实紧接身份引导语

例如：

```text
【教材插图】人教版高中英语必修第一册WORKBOOK第89页：
图中从左到右列出了……
```

若答案完整照抄“身份引导语＋事实”，整个跨边界 run 不认领；但答案只照抄冒号后的事实部分，且达到 16 码点并覆盖主张，则可以认领。

这是有意取舍：来源头不能因和事实连写就变成证据。若需要保留认领，应让答案引用正文事实部分，或使用显式来源格式。

### 反例三：同一身份字符串也是正文事实的一部分

如果同一字符串在 bodyPart 开头的身份前缀和后面的事实句中各出现一次，必须按 occurrence 判定：

- 头部 occurrence：不认领；
- 正文 occurrence：在满足长度和主张覆盖时可认领。

不能按 `runStr` 全局否决，否则会误伤合法正文。

---

## 实施规格摘要

1. 结论：原提案按字面实施需修改；目标本身通过。  
2. 改动主落点：`findVerbatimRuns`。  
3. 防御落点：`format5RunCoversClaims` 复用同一正文 occurrence 谓词。  
4. `verifyCitations` 不新增第三份来源头逻辑。  
5. 保护 `headerText`、全部 `extraHeaderTexts` 的开头精确匹配。  
6. 保护图片块开头的 `【教材插图】＋书名＋页码/前言＋首个冒号`。  
7. 只保护 `标注：` 标签本身，不保护其后的事实内容。  
8. NFC、去空白；长度和范围按 Unicode 码点。  
9. occurrence 必须完整位于正文；跨头／正文边界不计。  
10. 完整正文 run 至少 16 码点，且继续满足原资格条件。  
11. 有槽位时仍必须覆盖对应答案主张。  
12. 无槽位规则本身不重审；来源头过滤前置即可修复 Q13-1B。  
13. Q13-1B：`findVerbatimRuns() === []`。  
14. Q13-1B：原 header-only run 直接送入格式 5 防御检查应为 `false`。  
15. Q13-1B：`verifyCitations()` 为 `{ verified: [], status: 'unverified' }`。  
16. 回归：15／16 码点、题干复述、跨 chunk、多源歧义、纯数字。  
17. 回归：图片头、纯 `headerText`、`extraHeaderTexts`、跨边界。  
18. 回归：正文 16 码点真命中、正文身份句、同串头／正文双 occurrence。  
19. 回归：demand 音标、fb-Q7、fb-Q10。  
20. 同步修正“来源头不在 bodyParts”这一不实注释。