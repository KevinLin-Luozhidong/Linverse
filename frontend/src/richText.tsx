// 共享数学渲染：从 Assistant.tsx 抽出来，供错题本、笔记本等展示态共用。
// 展示态才用；编辑态 textarea 保持纯文本，不走这里。
// 规则：\frac、\sqrt、\ce 和单字符底数上标走 KaTeX 专业渲染；
// 其余普通文本跑 cleanLatex 兜底（下标、简单符号），绝不丢内容、绝不抛异常。
import type { ReactNode } from 'react'
import { cleanLatex } from './latex'
import { renderMathHtml } from './math'

// KaTeX 渲染一段 LaTeX 成行内节点；失败返回 null（调用方回退到纯文本）。
// KaTeX 输出是安全的 HTML（trust:false），直接插进页面。
export function mathNode(latex: string, key: number | string): ReactNode | null {
  const html = renderMathHtml(latex)
  if (!html) return null
  return <span key={key} dangerouslySetInnerHTML={{ __html: html }} />
}

// 从 source[start] 起读一个 {…} 组：按花括号深度配对，支持嵌套。
// 失败（不配对、到文末未闭合、起首不是 {）返回 null，调用方负责回退。
export function readFractionGroup(source: string, start: number): { content: string; end: number } | null {
  if (source[start] !== '{') return null
  let depth = 0
  for (let i = start; i < source.length; i += 1) {
    if (source[i] === '{') depth += 1
    else if (source[i] === '}') {
      depth -= 1
      if (depth === 0) return { content: source.slice(start + 1, i), end: i + 1 }
      if (depth < 0) return null
    }
  }
  return null
}

// 从 source[start] 起读 \frac{分子}{分母}；分子或分母为空也返回 null（走回退）。
export function readFraction(source: string, start: number): { numerator: string; denominator: string; end: number } | null {
  if (!source.startsWith('\\frac', start)) return null
  const num = readFractionGroup(source, start + 5)
  if (!num) return null
  const den = readFractionGroup(source, num.end)
  if (!den) return null
  if (!num.content || !den.content) return null
  return { numerator: num.content, denominator: den.content, end: den.end }
}

// 从 source[start] 起读 \ce{化学式}；失败返回 null。
// 化学方程式走 KaTeX 的 mhchem 扩展（\ce{H2O}、\ce{2H2 + O2 -> 2H2O}），不再手写。
export function readCe(source: string, start: number): { content: string; end: number } | null {
  if (!source.startsWith('\\ce', start)) return null
  const g = readFractionGroup(source, start + 3)
  if (!g || !g.content) return null
  return { content: g.content, end: g.end }
}

// 从 source[start] 起读 \sqrt{被开方数} 或 \sqrtX（单个字符）；失败返回 null。
// 根号必须画成真正的部首（√ + 横线盖住被开方数），不能只转成 √{...} 纯文本——
// 纯文本画不出横线，高中生要的是课本那种。
export function readSqrt(source: string, start: number): { radicand: string; end: number } | null {
  if (!source.startsWith('\\sqrt', start)) return null
  const g = readFractionGroup(source, start + 5)
  if (g) {
    if (!g.content) return null
    return { radicand: g.content, end: g.end }
  }
  // \sqrt 后直接跟单个字符（\sqrt5）也算开方；空格、反斜杠不算
  const ch = source[start + 5]
  if (ch && !/\s/.test(ch) && ch !== '\\') {
    return { radicand: ch, end: start + 6 }
  }
  return null
}

// 上标拆分：单字符底数 + ^ + 指数（x^2、A^{n+1}）切出来走 KaTeX；
// 复杂底数（如 (x+y)^2）不拆，留给 cleanLatex 原样显示。
// 不带 /g：split 用不到 /g，留给以后 .test 用也不会被 lastIndex 坑。
export const SUPERSCRIPT_SPLIT = /([A-Za-z0-9]\^(?:\{[^{}]*\}|[A-Za-z0-9]))/

// 普通文本段：上标走 KaTeX，其余跑 cleanLatex（下标、简单符号兜底）。
// 注意顺序：先拆上标再 cleanLatex——cleanLatex 会把 \frac 压成 a/b，
// 所以 \frac/\sqrt/\ce 必须由外层先配对解析，不能直接整段丢进来。
function renderPlainSegment(plain: string, keyRef: { k: number }): ReactNode[] {
  const out: ReactNode[] = []
  if (!plain) return out
  for (const p of plain.split(SUPERSCRIPT_SPLIT)) {
    if (!p) continue
    if (/^[A-Za-z0-9]\^/.test(p)) {
      const node = mathNode(p, keyRef.k)
      if (node) { out.push(node); keyRef.k += 1; continue }
    }
    out.push(<span key={keyRef.k}>{cleanLatex(p)}</span>)
    keyRef.k += 1
  }
  return out
}

// 行内数学渲染：\frac、\sqrt、\ce 走 KaTeX 专业渲染，其他内容原样显示。
// 不做标题/列表/**重点**二次排版——那是 AI 回答专用的 renderRich 的事。
export function renderInlineMath(text: string): ReactNode[] {
  const out: ReactNode[] = []
  let cursor = 0
  const keyRef = { k: 0 }
  const pushPlain = (plain: string) => {
    for (const n of renderPlainSegment(plain, keyRef)) out.push(n)
  }
  while (cursor < text.length) {
    const atFrac = text.indexOf('\\frac', cursor)
    const atSqrt = text.indexOf('\\sqrt', cursor)
    const atCe = text.indexOf('\\ce', cursor)
    let at = -1
    let kind: 'frac' | 'sqrt' | 'ce' | null = null
    if (atFrac >= 0 && (atSqrt < 0 || atFrac <= atSqrt) && (atCe < 0 || atFrac <= atCe)) { at = atFrac; kind = 'frac' }
    else if (atSqrt >= 0 && (atCe < 0 || atSqrt <= atCe)) { at = atSqrt; kind = 'sqrt' }
    else if (atCe >= 0) { at = atCe; kind = 'ce' }
    if (at < 0 || !kind) { pushPlain(text.slice(cursor)); break }
    pushPlain(text.slice(cursor, at))
    if (kind === 'sqrt') {
      const r = readSqrt(text, at)
      if (r) {
        const node = mathNode(text.slice(at, r.end), keyRef.k)
        if (node) { out.push(node); keyRef.k += 1; cursor = r.end; continue }
      }
      pushPlain('\\sqrt')
      cursor = at + 5
      continue
    }
    if (kind === 'ce') {
      const c = readCe(text, at)
      if (c) {
        const node = mathNode(text.slice(at, c.end), keyRef.k)
        if (node) { out.push(node); keyRef.k += 1; cursor = c.end; continue }
      }
      pushPlain('\\ce')
      cursor = at + 3
      continue
    }
    const f = readFraction(text, at)
    if (f) {
      const node = mathNode(text.slice(at, f.end), keyRef.k)
      if (node) { out.push(node); keyRef.k += 1; cursor = f.end; continue }
    }
    // 解析失败回退，绝不抛异常：能拆出分子/分母就拼成 a/b 纯文本；
    // 只拆出分子就拼成分子/；连分子都没有就原样保留 \frac，继续往后扫。
    const num = readFractionGroup(text, at + 5)
    if (num) {
      const den = readFractionGroup(text, num.end)
      if (den) { pushPlain(`${num.content}/${den.content}`); cursor = den.end }
      else { pushPlain(`${num.content}/`); cursor = num.end }
    } else {
      pushPlain('\\frac')
      cursor = at + 5
    }
  }
  return out
}

// 展示态用的行内数学文本组件：错题本题面、笔记本内容直接用这个包一层。
// 不包 block 元素，父级原有的行数截断（line-clamp）与 pre-wrap 换行不受影响。
export function MathText({ text }: { text: string }) {
  return <>{renderInlineMath(text)}</>
}

// ---- 回答末尾的杂项清理：分隔行压并 + 联网来源拆块 ----

// 分隔行（Markdown 的 --- / *** / ___）：模型偶发在回答末尾反复输出
// （2026-11-28 实测：一条点到直线距离的回答后跟了 569 行 ---，存库原文里
// 就是这样，不是前端重复渲染）。成因：提示词里各段之间就用 --- 分隔
// （buildFinalQuestion），模型答完后顺着提示词的结构复读分隔符，
// 陷入重复循环直到写满才停。
export const SEPARATOR_LINE = /^(---+|\*\*\*+|___+)$/

// 压掉连续的分隔行：中间只隔空行也算连续，只留第一行；
// 真正的内容行会断开连续，中间单个分隔行不受影响。
export function collapseSeparators(text: string): string {
  const out: string[] = []
  let lastWasSep = false
  for (const ln of text.split('\n')) {
    const t = ln.trim()
    if (SEPARATOR_LINE.test(t)) {
      if (lastWasSep) continue
      lastWasSep = true
      out.push(ln)
    } else {
      if (t !== '') lastWasSep = false
      out.push(ln)
    }
  }
  return out.join('\n')
}

// 链接：http(s) 开头，到空白或中文标点/括号为止（模型常在链接后跟 。或 ））。
const SOURCE_URL = /https?:\/\/[^\s\u3002\uff09\uff08）()\[\]<>\"'，。；、]+/g

// 拆出回答末尾的"信息来源"段：模型在联网回答末尾顺手写的
// "信息来源：https://..."（链接也可能在下一行），从正文里剥出来单独成块。
// 拆不出来就返回 null——调用方保留原文，绝不吞正文。
// 只认"尾巴全是链接"的情况：标记行之后每一非空行都必须含链接，
// 否则（后面还有正文、没有链接、链接超过 10 条）一律不拆。
export function splitWebSources(text: string): { body: string; sources: string[] } | null {
  const lines = text.split('\n')
  let marker = -1
  for (let i = lines.length - 1; i >= 0; i--) {
    if (/^\s*[-*•]?\s*信息来源[:：]/.test(lines[i])) { marker = i; break }
  }
  if (marker < 0) return null
  const tail = lines.slice(marker)
  const urls: string[] = []
  for (let j = 0; j < tail.length; j++) {
    let t = tail[j].trim()
    if (t === '') continue
    if (j === 0) {
      t = t.replace(/^[-*•]?\s*信息来源[:：]\s*/, '')
      if (t === '') continue // 标记行本身没带链接，链接在下面几行
    }
    const found = t.match(SOURCE_URL)
    if (!found) return null
    // 这一行除链接外只允许空白和分隔标点；出现标题以外的文字就不拆
    const stripped = t.replace(SOURCE_URL, '').trim()
    if (/[^\s,;，。、]/.test(stripped)) return null
    urls.push(...found)
  }
  if (urls.length === 0 || urls.length > 10) return null
  const body = lines.slice(0, marker).join('\n').replace(/\s+$/, '')
  if (body.trim() === '') return null
  return { body, sources: [...new Set(urls)] }
}
