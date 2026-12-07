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

// json 围栏兜底（2026-12-07 用户手机实测：glm-4v-flash 把图示写进 ```json
// 围栏，前端不认所以只显示 JSON 原文）。只有解析后是合法图示才画；看起来
// 像图示但校验不过的隐藏；其他 JSON 保持原样当正文。
function looksLikeDiagramAttempt(content) {
  try {
    const value = JSON.parse(content);
    return value !== null && typeof value === 'object' && !Array.isArray(value)
      && DIAGRAM_TYPES.includes(value.type);
  } catch {
    return false;
  }
}

// 只认独占一行的围栏；普通代码块里的示例保持原样。未闭合图示永不进入富文本渲染。
// ```json 围栏里装着合法图示 JSON 时也渲染成图，存档时归一化成 physics-diagram 围栏。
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
  function pushText(end) {
    if (end > textStart) parts.push({ kind: 'text', text: text.slice(textStart, end) });
  }
  for (const line of lines) {
    const bare = line.replace(/\r?\n$/, '');
    const fence = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(bare);
    if (diagramFence) {
      if (fence && fence[1][0] === diagramFence[0] && fence[1].length >= diagramFence.length && !fence[2].trim()) {
        const diagram = parsePhysicsDiagram(text.slice(jsonStart, position));
        if (diagram && diagramCount < MAX_DIAGRAMS) {
          parts.push({ kind: 'diagram', diagram, raw: text.slice(diagramStart, position + line.length) });
          diagramCount++;
        }
        diagramFence = null;
        textStart = position + line.length;
      }
    } else if (codeFence) {
      if (fence && fence[1][0] === codeFence.marker[0] && fence[1].length >= codeFence.marker.length && !fence[2].trim()) {
        const content = text.slice(codeFence.contentStart, position);
        if (/^json$/i.test(codeFence.lang)) {
          const diagram = parsePhysicsDiagram(content);
          const closingNewline = line.endsWith('\n') ? '\n' : '';
          if (diagram && diagramCount < MAX_DIAGRAMS) {
            pushText(codeFence.start);
            parts.push({ kind: 'diagram', diagram, raw: '```physics-diagram\n' + content.trim() + '\n```' + closingNewline });
            diagramCount++;
            textStart = position + line.length;
          } else if (diagram || looksLikeDiagramAttempt(content)) {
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
      return parts;
    } else if (streaming && position + line.length === text.length && !line.endsWith('\n')
      && bare.trimStart().startsWith('```') && '```physics-diagram'.startsWith(bare.trimStart())) {
      pushText(position);
      return parts;
    } else if (fence) {
      codeFence = { marker: fence[1], lang: fence[2].trim(), start: position, contentStart: position + line.length };
    }
    position += line.length;
  }
  if (!diagramFence) pushText(text.length);
  return parts;
}

// 服务端收尾时只移除图示协议中的坏块，保留有效块原文，供前端和历史记录重复校验。
export function sanitizePhysicsDiagrams(text) {
  return splitPhysicsDiagrams(text).map((part) => part.kind === 'text' ? part.text : part.raw).join('');
}
