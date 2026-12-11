// 通用行内数学扫描：任何 \命令 都试送 KaTeX，不再只认 \frac、\sqrt、\ce。
// 背景：后端提示词让模型输出 \vec、\mathrm、\ce 等 LaTeX 命令并承诺前端会用
// KaTeX 排版，但旧扫描器只认 3 个命令，其余全被 cleanLatex 洗成命令名纯文本
// （\vec{F} → vecF，\rightarrow → rightarrow，2026-12-05 真站验证）。
// cleanLatex 本身不动（OCR 共用）；KaTeX 失败时不铺源码进正文，走
// “公式暂无法渲染＋查看公式原文”降级（第四轮 GPT 裁决缺陷 2 P0），绝不丢内容。
import { Fragment } from 'react'
import type { ReactNode } from 'react'
import { renderMathHtml } from './math'

export type MathSegment = { src: string; has: boolean; depth: number }

// 扫描一段文本，按 LaTeX 命令边界切分：
// - 含反斜杠的片段（has=true）交给 KaTeX；其余走旧的纯文本处理。
// - 定界公式 \(...\)、\[...\] 优先整体识别为一个数学段（第四轮 GPT 裁决缺陷 2
//   P0）：必须在丢弃定界信息之前做，内部标点不得再次切段。
// - 边界规则：反斜杠后吃 ASCII 字母命令（如 \vec、\mathrm、\rightarrow）
//   或单个控制符（如 \,）；花括号按深度配对，组内不按标点切分，
//   所以 \mathrm{m\,s^{-1}}、嵌套 \frac、\ce 内的 -> 都完整保留。
// - 圆/方括号 () [] 及 \left...\right 也按成对边界计深度（只在数学段内计）：
//   组内的 ,;: 不作终止符，组外保留正文切分规则；中文、正文标点在组内照常切段，
//   避免正文括号被吞进数学段。
// - 中文、换行、未列出的标点在深度 0 时终止片段；控制词只吃 ASCII 字母，
//   所以 \alpha中文 在中文前结束。
// - 数字、字母、空格与 {}^+-*/=<>()[].| 这些运算符在深度 0 时继续合并，
//   使 \vec{F} = m\vec{a}、5\,\mathrm{m\,s^{-1}} 整段送 KaTeX。
export function splitMathSegments(text: string): MathSegment[] {
  const out: MathSegment[] = []
  let pos = 0
  while (pos < text.length) {
    let end = pos
    let depth = 0
    let paren = 0
    let envDepth = 0
    let has = false
    for (; end < text.length; end++) {
      const ch = text[end]
      // 环境（\begin{aligned}…\end{aligned}）内换行不切段：多行环境须整段送 KaTeX，
      // 逐行切开每行都缺 \begin/\end，必然变“公式暂无法渲染”（Q12 实测形态）。
      if (/[\r\n]/.test(ch) && envDepth === 0) break
      if (ch === '$') {
        // $$...$$ 展示公式整体识别（模型常用；旧扫描器不认，$$ 裸露或公式被切碎）。
        const display = matchDisplayDollarMath(text, end)
        if (display) {
          has = true
          end += display.length - 1
          continue
        }
        // $...$ 行内公式（第九轮小修，2026-12-11）：模型有时用美元定界符写公式
        // （如 $a_n=v^2/r$），旧扫描器只认反斜杠命令，$ 号就原样裸露在正文里。
        // 只认“像公式”的 $...$：内容含 \ ^ _ = 等数学符号、不含中文、首尾无空格、
        // 长度合理；纯数字（如 $5、$0.28 价钱）不是公式，不吃，避免误伤正文。
        const delimited = matchDollarMath(text, end)
        if (delimited) {
          has = true
          end += delimited.length - 1
          continue
        }
      }
      if (ch === '\\') {
        // 定界公式整体吃进当前段：\(...\)、\[...\] 内部标点不切段。
        // 无闭合定界符时退回普通命令扫描，不丢内容。
        const delimited = matchDelimitedMath(text, end)
        if (delimited) {
          has = true
          end += delimited.length - 1
          continue
        }
        has = true
        const env = /^\\(begin|end)\{[A-Za-z*]+\}/.exec(text.slice(end))
        if (env) {
          if (env[1] === 'begin') envDepth++
          else if (envDepth > 0) envDepth--
          end += env[0].length - 1
          continue
        }
        const cmd = /^\\(?:[A-Za-z]+|.)/.exec(text.slice(end))
        if (!cmd) { depth = -1; end++; break }
        // \{ \} 是字面花括号（集合 {a, b} 就靠它）：同样按分组计深度
        if (cmd[0] === '\\{') depth++
        else if (cmd[0] === '\\}' && depth > 0) depth--
        end += cmd[0].length - 1
        continue
      }
      if (ch === '{') depth++
      if (ch === '}' && --depth < 0) { end++; break }
      // 圆/方括号成对边界：只在数学段内计深度
      if (has && (ch === '(' || ch === '[')) paren++
      else if (has && (ch === ')' || ch === ']') && paren > 0) paren--
      if (depth === 0 && !/[\w \t]/.test(ch) && !"{}^+-*/=<>()[].|".includes(ch)) {
        // 组内 ,;: 是公式的一部分（坐标里的逗号），不切段；其他字符
        // （中文、正文标点）照常切段，避免正文被吞进数学段。
        if (paren > 0 && (ch === ',' || ch === ';' || ch === ':')) continue
        // 环境内 &（对齐符）、,;: 与中文不切段，整段环境一起送 KaTeX。
        if (envDepth > 0) continue
        break
      }
    }
    end = Math.max(end, pos + 1)
    out.push({ src: text.slice(pos, end), has, depth })
    pos = end
  }
  return out
}

// 从 pos 处取一段完整的 $$...$$（含定界符，允许跨行）；无闭合返回 null。
function matchDisplayDollarMath(text: string, pos: number): string | null {
  if (!text.startsWith('$$', pos)) return null
  const idx = text.indexOf('$$', pos + 2)
  if (idx < 0) return null
  const inner = text.slice(pos + 2, idx)
  if (!inner.trim() || inner.length > 2000) return null
  return text.slice(pos, idx + 2)
}

// 从 pos 处取一段完整的 $...$（含定界符）；不符合公式形态返回 null。
// 要求：同行内有闭合 $、内容 1~200 码点、首尾无空白、不含中文与 $、
// 含数学符号（\ ^ _ = 等）或“字母＋数字＋运算符”组合；纯数字/纯文字不算。
function matchDollarMath(text: string, pos: number): string | null {
  if (text[pos] !== '$') return null
  if (text[pos + 1] === '$') return null // $$...$$ 另行处理，本轮不认
  let close = -1
  for (let i = pos + 1; i < text.length && i < pos + 202; i++) {
    if (text[i] === '\n' || text[i] === '\r') break
    if (text[i] === '$') { close = i; break }
  }
  if (close < 0) return null
  const inner = text.slice(pos + 1, close)
  if (!inner || inner.length > 200) return null
  if (/^\s|\s$/.test(inner)) return null
  if (/[\u4e00-\u9fa5]/.test(inner)) return null
  if (!/[\\^_=]/.test(inner) && !/[A-Za-z].*[0-9]|[0-9].*[A-Za-z]/.test(inner)) return null
  if (/^\d+(\.\d+)?$/.test(inner)) return null
  return text.slice(pos, close + 1)
}

// 从 pos 处取一段完整的 \(...\) 或 \[...\]（含定界符）；无闭合定界符返回 null。
function matchDelimitedMath(text: string, pos: number): string | null {
  const open = text.startsWith('\\(', pos) ? '\\(' : text.startsWith('\\[', pos) ? '\\[' : null
  if (!open) return null
  const close = open === '\\(' ? '\\)' : '\\]'
  const idx = text.indexOf(close, pos + 2)
  if (idx < 0) return null
  return text.slice(pos, idx + 2)
}

// 剥掉 LaTeX 定界符：模型常把公式包在 \(...\) 或 \[...\] 里（提示词明令不用包，
// 但模型并不总遵守，2026-12-05 真站验证又撞上），KaTeX 不认这些定界符，
// 必须先剥掉再送渲染；\(、\)、\[、\] 在 LaTeX 里只作定界符，没有别的含义，
// 剥掉不影响公式本身。$...$ 的首尾 $ 同样只作定界符，一并剥掉（段首段尾的
// 空白一并去掉——分段器会把公式前后的空格并进同一段，只剥行首行尾的 $ 会漏剥）。
// 剥完为空（如只有定界符）返回空串，调用方回退纯文本。
export function stripMathDelimiters(src: string): string {
  return src.replace(/\\\(|\\\)|\\\[|\\\]/g, '').replace(/^\s*\$\$/, '').replace(/\$\$\s*$/, '').replace(/^\s*\$/, '').replace(/\$\s*$/, '')
}

// KaTeX 渲染回退链（Q12 公式占位修复）：先行内模式；align/equation/gather
// 等环境 KaTeX 只许 display 模式，行内必抛错——再试 display；仍失败把
// display-only 环境名归一成行内等价环境（align→aligned、gather→gathered、
// equation 去壳）再试。全失败返回 null 走降级提示，不删片段、不改公式内容。
export function renderMathWithFallbacks(latex: string): string | null {
  const direct = renderMathHtml(latex) || renderMathHtml(latex, true)
  if (direct) return direct
  const normalized = latex
    .replace(/\\begin\{(align|alignat|split)\*?\}/g, '\\begin{aligned}')
    .replace(/\\end\{(align|alignat|split)\*?\}/g, '\\end{aligned}')
    .replace(/\\begin\{(gather|multline)\*?\}/g, '\\begin{gathered}')
    .replace(/\\end\{(gather|multline)\*?\}/g, '\\end{gathered}')
    .replace(/\\begin\{equation\*?\}/g, '')
    .replace(/\\end\{equation\*?\}/g, '')
  if (normalized === latex) return null
  return renderMathHtml(normalized) || renderMathHtml(normalized, true)
}

// 行内数学渲染：含反斜杠且括号配对的片段送 KaTeX；其余走 plain 回调
// （旧的上标拆分 + cleanLatex）；KaTeX 失败或括号不配对时不铺源码进正文，
// 改显示“公式暂无法渲染”＋“查看公式原文”展开项（第四轮 GPT 裁决缺陷 2 P0），
// 完整保留原始公式；不删片段后重试渲染，不无条件用 cleanLatex 洗。
// takeKey 由调用方提供，保证同一父级下的节点 key 不重复；不传时用段内位置。
export function mathInline(
  text: string,
  plain: (src: string) => ReactNode,
  takeKey?: () => string,
): ReactNode[] {
  const out: ReactNode[] = []
  let pos = 0
  const key = takeKey || (() => 'k' + pos)
  for (const seg of splitMathSegments(text)) {
    pos += seg.src.length
    if (!seg.has) {
      out.push(<Fragment key={key()}>{plain(seg.src)}</Fragment>)
      continue
    }
    let html: string | null = null
    if (seg.depth === 0) {
      try {
        // 先剥定界符再渲染：\(...\)、\[...\] 是模型包公式用的，KaTeX 不认。
        const stripped = stripMathDelimiters(seg.src)
        html = stripped.trim() ? renderMathWithFallbacks(stripped) : null
      } catch {
        html = null
      }
    }
    if (html) {
      out.push(<span key={key()} dangerouslySetInnerHTML={{ __html: html }} />)
    } else {
      out.push(
        <span key={key()} className="math-fallback">
          公式暂无法渲染
          <details>
            <summary>查看公式原文</summary>
            <code>{seg.src}</code>
          </details>
        </span>,
      )
    }
  }
  return out
}
