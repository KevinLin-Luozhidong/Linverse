// 前后端共用同一份协议校验，避免流式预览、最终答案和历史回放各认一套格式。
const MAX_JSON_LENGTH = 12000;
const MAX_DIAGRAMS = 8;
const UNITS = ['m', 'cm', 'mm'];

function record(value, keys) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    && Object.keys(value).length === keys.length
    && keys.every((key) => Object.hasOwn(value, key));
}

function label(value, max = 40) {
  return typeof value === 'string' && value.trim().length > 0 && value.length <= max
    && /[\u3400-\u9fff]/.test(value)
    && !/[\u0000-\u001f\u007f-\u009f<>]/.test(value);
}

function number(value, min, max) {
  return typeof value === 'number' && Number.isFinite(value) && value >= min && value <= max;
}

function quantity(value) {
  return value === null || number(value, 1e-9, 1e9);
}

// 不做隐式类型转换、不补数值、不接受额外字段；未知的物理量必须显式写 null。
export function validatePhysicsDiagram(value) {
  if (!value || value.version !== 1 || !label(value.title)) return false;
  const base = ['version', 'type', 'title'];
  switch (value.type) {
    case 'wave':
      return record(value, [...base, 'amplitude', 'wavelength', 'displacementUnit', 'positionUnit', 'direction', 'phase'])
        && quantity(value.amplitude) && quantity(value.wavelength)
        && UNITS.includes(value.displacementUnit) && UNITS.includes(value.positionUnit)
        && ['left', 'right'].includes(value.direction)
        && (value.phase === null || number(value.phase, -360, 360));
    case 'force':
      return record(value, [...base, 'inclineAngle', 'friction', 'gravity', 'normal', 'frictionMagnitude'])
        && number(value.inclineAngle, 0, 60) && ['up', 'down', 'none'].includes(value.friction)
        && quantity(value.gravity) && quantity(value.normal) && quantity(value.frictionMagnitude)
        && (value.friction !== 'none' || value.frictionMagnitude === null);
    case 'ray':
      return record(value, [...base, 'scenario', 'incidenceAngle'])
        && value.scenario === 'plane-mirror'
        && (value.incidenceAngle === null || number(value.incidenceAngle, 0, 80));
    case 'circuit':
      return record(value, [...base, 'layout', 'resistors', 'voltage', 'switchClosed', 'ammeter'])
        && ['series', 'parallel'].includes(value.layout) && quantity(value.voltage)
        && typeof value.switchClosed === 'boolean' && typeof value.ammeter === 'boolean'
        && Array.isArray(value.resistors)
        && value.resistors.length >= (value.layout === 'parallel' ? 2 : 1) && value.resistors.length <= 3
        && value.resistors.every((item) => record(item, ['label', 'resistance'])
          && label(item.label, 12) && quantity(item.resistance));
    default:
      return false;
  }
}

export function parsePhysicsDiagram(json) {
  if (typeof json !== 'string' || json.length > MAX_JSON_LENGTH) return null;
  try {
    const value = JSON.parse(json);
    return validatePhysicsDiagram(value) ? value : null;
  } catch {
    return null;
  }
}

const DIAGRAM_TYPES = ['wave', 'force', 'ray', 'circuit'];

// 单个图示对象或图示对象数组：数组是模型爱用的批量写法（2026-12-07 用户手机
// 实测：glm-4v-flash 把四张图写成一个 ```json 数组，前端只认单个对象所以只
// 显示 JSON 原文）。attempted 表示内容看起来就是图示尝试（单个图示对象、或
// 全是图示对象的数组）；只有解析后是合法图示才画，像图示但校验不过的隐藏，
// 其他 JSON 保持原样当正文。
function isDiagramLike(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    && DIAGRAM_TYPES.includes(value.type);
}

export function parsePhysicsDiagrams(content) {
  if (typeof content !== 'string' || content.length > MAX_JSON_LENGTH) {
    // 超限图示候选隐藏，普通正文和代码保留（2026-12-10 GPT 方案 4 裁决）：
    // 超过 12000 字符的内容只当图示候选看——以 { 或 [ 开头且带 version:1 或图示 type。
    const over = typeof content === 'string' && content.length > MAX_JSON_LENGTH
      && /^[{[]/.test(content.trim())
      && (/"version"\s*:\s*1/.test(content) || /"type"\s*:\s*"(wave|force|ray|circuit)"/.test(content));
    return { diagrams: [], attempted: !!over, isArray: false };
  }
  let value;
  try {
    value = JSON.parse(content);
  } catch {
    // GPT 诊断裁决补的第五条泄漏路径：闭合围栏里非法 JSON（尾逗号、注释），
    // 解析失败后 attempted=false，内容会保留、JSON 碎片漏进正文。先试宽容解析
    // （去掉尾逗号、行首 // 注释、/* */ 注释），能解出图示对象的就是图示尝试，
    // 隐藏；还解不出时，只有内容本身就是 JSON 值形态（去空白后以 { 或 [ 开头）
    // 且带图示 type 才判隐藏——围栏套围栏、代码示例（如 ```js 里 const d = {...};）
    // 只是“包含”图示 JSON，必须保持原样。
    const stripped = content.trim()
      .replace(/\/\*[\s\S]*?\*\//g, '')
      .replace(/^[ \t]*\/\/[^\n]*/gm, '')
      .replace(/,\s*([}\]])/g, '$1');
    try {
      value = JSON.parse(stripped);
    } catch {
      // 还解不出时，结合顶层类型、协议上下文及版本或图示特征字段判断
      // （2026-12-10 GPT 方案 4 裁决：仅凭四种 type 不够稳，普通数据或协议
      // 教学代码也可能用这些值）：至少两个协议信号（version:1、图示 type、
      // 图示特征字段）才判隐藏。围栏套围栏时 stripRedundantOpeners 会去掉内层
      // 开围栏、只剩 JSON + 闭围栏标记，结尾是 ```，必须保持原样；未闭合围栏
      // 里 JSON 自身也被截断时（结尾没有 }），只要信号够就隐藏。
      const hasVersion = /"version"\s*:\s*1/.test(stripped);
      const hasType = /"type"\s*:\s*"(wave|force|ray|circuit)"/.test(stripped);
      const hasFeature = /"(amplitude|wavelength|displacementUnit|positionUnit|direction|phase|inclineAngle|friction|gravity|normal|frictionMagnitude|scenario|incidenceAngle|layout|resistors|voltage|switchClosed|ammeter)"\s*:/.test(stripped);
      const signals = (hasVersion ? 1 : 0) + (hasType ? 1 : 0) + (hasFeature ? 1 : 0);
      const looksLikeDiagram = /^[{[]/.test(stripped) && !/`{3,}\s*$/.test(stripped) && signals >= 2;
      return { diagrams: [], attempted: looksLikeDiagram, isArray: false };
    }
    const items = Array.isArray(value) ? value : [value];
    // 宽容处理只用于识别图示尝试，原串非法则隐藏、不画（2026-12-10 GPT 方案 4 裁决）。
    return { diagrams: [], attempted: items.length > 0 && items.every(isDiagramLike), isArray: Array.isArray(value) };
  }
  const isArray = Array.isArray(value);
  const items = isArray ? value : [value];
  const attempted = items.length > 0 && items.every(isDiagramLike);
  const diagrams = items.filter((item) => validatePhysicsDiagram(item));
  return { diagrams, attempted, isArray };
}

// 裸写 JSON 的提取：从 start 起按括号配对找完整 JSON 值（字符串里的括号不算）。
// 返回值结束位置（不含），配对不上返回 -1。
function extractJsonValue(text, start) {
  let depth = 0;
  let inString = false;
  let escape = false;
  for (let i = start; i < text.length; i++) {
    const ch = text[i];
    if (inString) {
      if (escape) escape = false;
      else if (ch === '\\') escape = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') { inString = true; continue; }
    if (ch === '{' || ch === '[') depth++;
    else if (ch === '}' || ch === ']') {
      depth--;
      if (depth === 0) return i + 1;
    }
  }
  return -1;
}

// 裸写在正文里的图示 JSON（没有围栏）：{"version":1,"type":"wave",...} 或
// [{"version":1,...}, {...}]。fenceSpans 是正文里普通代码块的区间（绝对偏移），
// 落在里面的候选一律跳过——代码块里的示例不画。state.count 跨围栏和裸 JSON
// 共用，全答案最多 MAX_DIAGRAMS 幅；isTail 表示这段正文就是答案末尾，流式
// 时末尾未写完的裸 JSON 先隐藏，等后续字符再定。
// 独占一行的裸 JSON 被画出或隐藏后，吃掉后面一个换行，避免正文里留空行。
function consumeLineBreak(segment, end, start) {
  return segment[end] === '\n' && (start === 0 || segment[start - 1] === '\n') ? end + 1 : end;
}

function splitBareDiagrams(segment, baseOffset, fenceSpans, state, { streaming = false, isTail = false } = {}) {
  const out = [];
  let cursor = 0;
  const startRe = /\[\s*\{\s*"(?:version"\s*:\s*1|type"\s*:\s*"(?:wave|force|ray|circuit)"|title"\s*:|amplitude"\s*:|wavelength"\s*:|inclineAngle"\s*:|scenario"\s*:|layout"\s*:)|\{\s*"(?:version"\s*:\s*1|type"\s*:\s*"(?:wave|force|ray|circuit)"|title"\s*:|amplitude"\s*:|wavelength"\s*:|inclineAngle"\s*:|scenario"\s*:|layout"\s*:)/g;
  let m;
  while ((m = startRe.exec(segment)) !== null) {
    const absStart = baseOffset + m.index;
    if (fenceSpans.some((span) => absStart >= span.start && absStart < span.end)) continue;
    const end = extractJsonValue(segment, m.index);
    if (end === -1) {
      if (streaming && isTail) {
        // 流式未写完的裸 JSON：截断，隐藏未完成的部分，等后续字符再定。
        if (cursor < m.index) out.push({ kind: 'text', text: segment.slice(cursor, m.index) });
        return out;
      }
      // 非流式还配不上括号：一定是生成被截断的尾巴（括号永远不会在后面补上
      // 了），隐藏它、但只隐藏到下一段落空行，不吞掉后面的正文段落
      // （2026-12-10 GPT 方案 4 裁决：不能仅凭 "version":1 就吞掉后续段落）。
      // 段内没有空行时（JSON 在段尾）才隐藏到段尾。
      if (cursor < m.index) out.push({ kind: 'text', text: segment.slice(cursor, m.index) });
      const blank = /\n[ \t]*\n/.exec(segment.slice(m.index));
      if (blank) {
        // 空行本身留一个换行当段落分隔，不留两个（前面已确认的正文末尾已有换行）
        cursor = m.index + blank.index + 1;
        startRe.lastIndex = cursor;
        continue;
      }
      return out;
    }
    const slice = segment.slice(m.index, end);
    if (slice.length > MAX_JSON_LENGTH) continue;
    const { diagrams, attempted } = parsePhysicsDiagrams(slice);
    if (diagrams.length > 0) {
      if (cursor < m.index) out.push({ kind: 'text', text: segment.slice(cursor, m.index) });
      for (const diagram of diagrams) {
        if (state.count >= MAX_DIAGRAMS) break;
        out.push({ kind: 'diagram', diagram, raw: '```physics-diagram\n' + JSON.stringify(diagram) + '\n```\n' });
        state.count++;
      }
      cursor = consumeLineBreak(segment, end, m.index);
      startRe.lastIndex = cursor;
    } else if (attempted) {
      // 像图示但校验不过：隐藏，不显示 JSON 原文。
      if (cursor < m.index) out.push({ kind: 'text', text: segment.slice(cursor, m.index) });
      cursor = consumeLineBreak(segment, end, m.index);
      startRe.lastIndex = cursor;
    }
    // 不是图示：保留原文，继续扫描。
  }
  if (cursor < segment.length) out.push({ kind: 'text', text: segment.slice(cursor) });
  return out;
}

// 围栏开标记（缩进不限）：模型在列表项里写围栏时会缩进
// （2026-12-07 用户手机实测：消息 272 里四张图的开围栏都是 5 空格缩进，
// 旧解析只认 0—3 空格，开围栏没认出来，后面的 ``` 反而配成普通代码块，
// 把下一张图的 JSON 吞进代码块区间里不画——波形和光路画了，受力和电路没画）。
function fenceOpenLine(bare) {
  const m = /^ *(`{3,}|~{3,})(.*)$/.exec(bare);
  return m ? { marker: m[1], lang: m[2] } : null;
}
function isDiagramOpener(bare) {
  const f = fenceOpenLine(bare);
  return !!f && /^physics-diagram(?:\s|$)/.test(f.lang);
}
function isJsonOpener(bare) {
  const f = fenceOpenLine(bare);
  return !!f && /^json$/i.test(f.lang.trim());
}
// 围栏里干净的开标记行：模型把开围栏重复写了两遍（消息 272 每张图都是
// ```physics-diagram 连写两次），解析 JSON 前去掉。只去语言名干净的
// （```physics-diagram / ```json），带参数的错误开头（```physics-diagram
// extra）不去，仍按坏块隐藏。
function isCleanDiagramOpener(bare) {
  return /^ *(`{3,}|~{3,})physics-diagram *$/.test(bare);
}
function isCleanJsonOpener(bare) {
  return /^ *(`{3,}|~{3,})json *$/i.test(bare);
}
function stripRedundantOpeners(content) {
  return content.split('\n').filter((line) => !isCleanDiagramOpener(line) && !isCleanJsonOpener(line)).join('\n');
}
// 独占一行的缩进裸围栏：模型重复写的闭围栏（消息 272 每张图后面都多一个
// 五空格缩进的 ```）。只认带缩进的，顶格的 ``` 是正常围栏，走正常流程。
function isStrayFenceLine(bare) {
  return /^ +(`{3,}|~{3,}) *$/.test(bare);
}
// 围栏闭合后，吃掉紧跟的空白行 + 缩进裸围栏行；只有吃到至少一个围栏行才
// 返回新的 textStart，否则原样返回（空白行保留）。
function swallowTrailingStrayFences(lines, startIndex, startPos) {
  let pos = startPos;
  let end = startPos;
  let sawFence = false;
  for (let i = startIndex; i < lines.length; i++) {
    const b = lines[i].replace(/\r?\n$/, '');
    if (b.trim() === '') { pos += lines[i].length; continue; }
    if (isStrayFenceLine(b)) { sawFence = true; pos += lines[i].length; end = pos; continue; }
    break;
  }
  return sawFence ? end : startPos;
}

// 只认独占一行的围栏；普通代码块里的示例保持原样。未闭合图示永不进入富文本渲染。
// ```json 围栏里装着合法图示 JSON（单个对象或数组）时也渲染成图，存档时归一化
// 成 physics-diagram 围栏。正文里裸写的图示 JSON 同样渲染，多个并列对象/数组都拆。
// 开围栏缩进不限、重复写的开围栏和闭围栏都容错（消息 272 的双开围栏 + 缩进）。
export function splitPhysicsDiagrams(text, { streaming = false } = {}) {
  // 独占一行的围栏（开围栏 + JSON + 闭围栏全在一行）：模型偶尔这样写，旧解析
  // 把整行当成一个语言名带内容的普通代码块，JSON 原文就漏出来了。先把它拆成
  // 三行再解析（多出来的换行只影响空白，不影响内容）。
  text = String(text || '').replace(/^([ \t]*`{3,}(?:json|physics-diagram)[ \t]+)(\{[^`\n]*\}|\[[^\n]*\])(\s*`{3,}[ \t]*)$/gm, '$1\n$2\n$3');
  const parts = [];
  const lines = text.match(/[^\n]*\n|[^\n]+$/g) || [];
  let position = 0;
  let textStart = 0;
  let codeFence = null;
  let diagramStart = -1;
  let jsonStart = 0;
  let diagramFence = null;
  let diagramCount = 0;
  let earlyReturn = false;
  const fenceSpans = [];
  function pushText(end) {
    if (end > textStart) parts.push({ kind: 'text', text: text.slice(textStart, end), start: textStart, end });
  }
  function pushDiagrams(found, suffix = '') {
    for (const diagram of found) {
      if (diagramCount >= MAX_DIAGRAMS) break;
      parts.push({ kind: 'diagram', diagram, raw: '```physics-diagram\n' + JSON.stringify(diagram) + '\n```' + suffix });
      diagramCount++;
    }
  }
  // 闭围栏：独占一行的裸围栏（缩进不限），标记字符相同、长度不短于开标记。
  function isCloseFor(bare, marker) {
    const f = fenceOpenLine(bare);
    return !!f && !f.lang.trim() && f.marker[0] === marker[0] && f.marker.length >= marker.length;
  }
  for (let li = 0; li < lines.length; li++) {
    const line = lines[li];
    const bare = line.replace(/\r?\n$/, '');
    const fence = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(bare);
    const fenceAny = fenceOpenLine(bare);
    if (diagramFence) {
      if (isCloseFor(bare, diagramFence)) {
        const rawContent = text.slice(jsonStart, position);
        const content = stripRedundantOpeners(rawContent);
        const { diagrams: found, isArray } = parsePhysicsDiagrams(content);
        if (found.length > 0) {
          if (!isArray && found.length === 1) {
            // 单个对象：原样保留（历史行为不变）；去掉了重复开围栏的才归一化。
            if (diagramCount < MAX_DIAGRAMS) {
              const raw = content === rawContent
                ? text.slice(diagramStart, position + line.length)
                : '```physics-diagram\n' + JSON.stringify(found[0]) + '\n```' + (line.endsWith('\n') ? '\n' : '');
              parts.push({ kind: 'diagram', diagram: found[0], raw });
              diagramCount++;
            }
          } else {
            pushDiagrams(found, line.endsWith('\n') ? '\n' : '');
          }
        }
        diagramFence = null;
        textStart = swallowTrailingStrayFences(lines, li + 1, position + line.length);
      }
    } else if (codeFence) {
      if (isCloseFor(bare, codeFence.marker)) {
        fenceSpans.push({ start: codeFence.start, end: position + line.length });
        // 围栏里的内容只要是图示 JSON（无论围栏语言写的是 json、python 还是
        // 别的——模型偶尔把图示 JSON 写进 python 围栏），合法就画、像图示但校验
        // 不过就隐藏；其他内容（真代码、非图示 JSON）保持原样当正文。
        const content = stripRedundantOpeners(text.slice(codeFence.contentStart, position));
        const { diagrams: found, attempted } = parsePhysicsDiagrams(content);
        const closingNewline = line.endsWith('\n') ? '\n' : '';
        if (found.length > 0) {
          pushText(codeFence.start);
          pushDiagrams(found, closingNewline);
          textStart = swallowTrailingStrayFences(lines, li + 1, position + line.length);
        } else if (attempted) {
          // 合法图示但超 8 幅、或像图示却校验不过：隐藏，不显示 JSON 原文。
          pushText(codeFence.start);
          textStart = swallowTrailingStrayFences(lines, li + 1, position + line.length);
        }
        codeFence = null;
      }
    } else if (isDiagramOpener(bare)) {
      pushText(position);
      diagramStart = position;
      jsonStart = position + line.length;
      diagramFence = fenceAny.marker;
      // 错误的开头（例如语言名后附带参数）同样隐藏，不能被当成有效 JSON 图示。
      if (fenceAny.lang.trim() !== 'physics-diagram') jsonStart = position;
    } else if (streaming && position + line.length === text.length && !line.endsWith('\n')
      && /^ {0,3}`{1,3}(?:physics-diagram)?$/.test(bare)
      && '```physics-diagram'.startsWith(bare.trimStart())) {
      pushText(position);
      earlyReturn = true;
      break;
    } else if (streaming && position + line.length === text.length && !line.endsWith('\n')
      && bare.trimStart().startsWith('```') && '```physics-diagram'.startsWith(bare.trimStart())) {
      pushText(position);
      earlyReturn = true;
      break;
    } else if (isJsonOpener(bare)) {
      codeFence = { marker: fenceAny.marker, lang: 'json', start: position, contentStart: position + line.length };
    } else if (fence) {
      codeFence = { marker: fence[1], lang: fence[2].trim(), start: position, contentStart: position + line.length };
    }
    position += line.length;
  }
  if (codeFence) {
    fenceSpans.push({ start: codeFence.start, end: text.length });
    // 未闭合的围栏（生成被截断、闭围栏没写出来）：只在非流式收尾时按闭合围栏
    // 同款处理——是图示就画、像图示就隐藏，不让 JSON 原文漏进正文；其他内容
    // 保持原样。流式中不提前画（等闭围栏再定，见下面测试）。
    if (!streaming) {
      const content = stripRedundantOpeners(text.slice(codeFence.contentStart));
      const { diagrams: found, attempted } = parsePhysicsDiagrams(content);
      if (found.length > 0) {
        pushText(codeFence.start);
        pushDiagrams(found, '');
        textStart = text.length;
      } else if (attempted) {
        pushText(codeFence.start);
        textStart = text.length;
      }
    }
  }
  if (!diagramFence && !earlyReturn) pushText(text.length);
  // 正文里裸写的图示 JSON：只在普通文本段里找，代码块里的示例不动。
  const state = { count: diagramCount };
  const out = [];
  for (const part of parts) {
    if (part.kind === 'text') out.push(...splitBareDiagrams(part.text, part.start, fenceSpans, state, { streaming, isTail: part.end === text.length }));
    else out.push(part);
  }
  return out;
}

// 输出端拦截（2026-12-10 GPT 方案 5 裁决）：代码层判定本题不是物理题时，
// 即使模型还是画了图，也在这里把图示块整个去掉、只留正文——不依赖模型听话。
// 与 sanitizePhysicsDiagrams 的区别：那个是“合法图留着给前端画”，这个是“图一律不要”。
export function dropPhysicsDiagrams(text) {
  return splitPhysicsDiagrams(String(text || '')).filter((p) => p.kind === 'text').map((p) => p.text).join('');
}

// 服务端收尾时只移除图示协议中的坏块，保留有效块原文，供前端和历史记录重复校验。
export function sanitizePhysicsDiagrams(text) {
  return splitPhysicsDiagrams(text).map((part) => part.kind === 'text' ? part.text : part.raw).join('');
}
