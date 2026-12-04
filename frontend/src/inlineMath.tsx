// 通用行内数学扫描：任何 \命令 都试送 KaTeX，不再只认 \frac、\sqrt、\ce。
// 背景：后端提示词让模型输出 \vec、\mathrm、\ce 等 LaTeX 命令并承诺前端会用
// KaTeX 排版，但旧扫描器只认 3 个命令，其余全被 cleanLatex 洗成命令名纯文本
// （\vec{F} → vecF，\rightarrow → rightarrow，2026-12-05 真站验证）。
// cleanLatex 本身不动（OCR 共用）；KaTeX 失败或括号不配对时原样输出文本，绝不丢内容。
import { Fragment } from 'react'
import type { ReactNode } from 'react'
import { renderMathHtml } from './math'

export type MathSegment = { src: string; has: boolean; depth: number }

// 扫描一段文本，按 LaTeX 命令边界切分：
// - 含反斜杠的片段（has=true）交给 KaTeX；其余走旧的纯文本处理。
// - 边界规则：反斜杠后吃 ASCII 字母命令（如 \vec、\mathrm、\rightarrow）
//   或单个控制符（如 \,）；花括号按深度配对，组内不按标点切分，
//   所以 \mathrm{m\,s^{-1}}、嵌套 \frac、\ce 内的 -> 都完整保留。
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
    let has = false
    for (; end < text.length; end++) {
      const ch = text[end]
      if (/[\r\n]/.test(ch)) break
      if (ch === '\\') {
        has = true
        const cmd = /^\\(?:[A-Za-z]+|.)/.exec(text.slice(end))
        if (!cmd) { depth = -1; end++; break }
        end += cmd[0].length - 1
        continue
      }
      if (ch === '{') depth++
      if (ch === '}' && --depth < 0) { end++; break }
      if (depth === 0 && !/[\w \t]/.test(ch) && !"{}^+-*/=<>()[].|".includes(ch)) break
    }
    end = Math.max(end, pos + 1)
    out.push({ src: text.slice(pos, end), has, depth })
    pos = end
  }
  return out
}

// 剥掉 LaTeX 定界符：模型常把公式包在 \(...\) 或 \[...\] 里（提示词明令不用包，
// 但模型并不总遵守，2026-12-05 真站验证又撞上），KaTeX 不认这些定界符，
// 必须先剥掉再送渲染；\(、\)、\[、\] 在 LaTeX 里只作定界符，没有别的含义，
// 剥掉不影响公式本身。剥完为空（如只有定界符）返回空串，调用方回退纯文本。
export function stripMathDelimiters(src: string): string {
  return src.replace(/\\\(|\\\)|\\\[|\\\]/g, '')
}

// 行内数学渲染：含反斜杠且括号配对的片段送 KaTeX；其余走 plain 回调
// （旧的上标拆分 + cleanLatex）；KaTeX 失败或括号不配对时原样输出文本，
// 绝不进 cleanLatex（会被洗成命令名）。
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
        html = stripped.trim() ? renderMathHtml(stripped) : null
      } catch {
        html = null
      }
    }
    if (html) {
      out.push(<span key={key()} dangerouslySetInnerHTML={{ __html: html }} />)
    } else {
      out.push(<span key={key()}>{seg.src}</span>)
    }
  }
  return out
}
