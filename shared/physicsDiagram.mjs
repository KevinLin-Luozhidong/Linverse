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
  if (typeof content !== 'string' || content.length > MAX_JSON_LENGTH) return { diagrams: [], attempted: false, isArray: false };
  let value;
  try {
    value = JSON.parse(content);
  } catch {
    return { diagrams: [], attempted: false, isArray: false };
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
  const startRe = /\[\s*\{\s*"(?:version"\s*:\s*1|type"\s*:\s*"(?:wave|force|ray|circuit)")|\{\s*"(?:version"\s*:\s*1|type"\s*:\s*"(?:wave|force|ray|circuit)")/g;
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
      continue;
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

// 只认独占一行的围栏；普通代码块里的示例保持原样。未闭合图示永不进入富文本渲染。
// ```json 围栏里装着合法图示 JSON（单个对象或数组）时也渲染成图，存档时归一化
// 成 physics-diagram 围栏。正文里裸写的图示 JSON 同样渲染，多个并列对象/数组都拆。
export function splitPhysicsDiagrams(text, { streaming = false } = {}) {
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
  for (const line of lines) {
    const bare = line.replace(/\r?\n$/, '');
    const fence = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(bare);
    if (diagramFence) {
      if (fence && fence[1][0] === diagramFence[0] && fence[1].length >= diagramFence.length && !fence[2].trim()) {
        const { diagrams: found, isArray } = parsePhysicsDiagrams(text.slice(jsonStart, position));
        if (found.length > 0) {
          if (!isArray && found.length === 1) {
            // 单个对象：原样保留（历史行为不变）。
            if (diagramCount < MAX_DIAGRAMS) {
              parts.push({ kind: 'diagram', diagram: found[0], raw: text.slice(diagramStart, position + line.length) });
              diagramCount++;
            }
          } else {
            pushDiagrams(found, line.endsWith('\n') ? '\n' : '');
          }
        }
        diagramFence = null;
        textStart = position + line.length;
      }
    } else if (codeFence) {
      if (fence && fence[1][0] === codeFence.marker[0] && fence[1].length >= codeFence.marker.length && !fence[2].trim()) {
        fenceSpans.push({ start: codeFence.start, end: position + line.length });
        const content = text.slice(codeFence.contentStart, position);
        if (/^json$/i.test(codeFence.lang)) {
          const { diagrams: found, attempted } = parsePhysicsDiagrams(content);
          const closingNewline = line.endsWith('\n') ? '\n' : '';
          if (found.length > 0) {
            pushText(codeFence.start);
            pushDiagrams(found, closingNewline);
            textStart = position + line.length;
          } else if (attempted) {
            // 合法图示但超 8 幅、或像图示却校验不过：隐藏，不显示 JSON 原文。
            pushText(codeFence.start);
            textStart = position + line.length;
          }
          // 其他 JSON：保持原样当正文。
        }
        codeFence = null;
      }
    } else if (fence && /^physics-diagram(?:\s|$)/.test(fence[2])) {
      pushText(position);
      diagramStart = position;
      jsonStart = position + line.length;
      diagramFence = fence[1];
      // 错误的开头（例如语言名后附带参数）同样隐藏，不能被当成有效 JSON 图示。
      if (fence[2].trim() !== 'physics-diagram') jsonStart = position;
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
    } else if (fence) {
      codeFence = { marker: fence[1], lang: fence[2].trim(), start: position, contentStart: position + line.length };
    }
    position += line.length;
  }
  if (codeFence) fenceSpans.push({ start: codeFence.start, end: text.length });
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

// 服务端收尾时只移除图示协议中的坏块，保留有效块原文，供前端和历史记录重复校验。
export function sanitizePhysicsDiagrams(text) {
  return splitPhysicsDiagrams(text).map((part) => part.kind === 'text' ? part.text : part.raw).join('');
}
