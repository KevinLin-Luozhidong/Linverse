import { Fragment, memo, useEffect, useRef, useState, type ReactNode } from 'react'
import { I, Toast, Spin, Empty, useToast} from '../components'
import Cropper from '../Cropper'
import Briefing from './Briefing'
import Shantou from './Shantou'
import PdfViewer from './PdfViewer'
import { cleanLatex } from '../latex'
import { replaceSourceIds } from '../sourceRefs'
import { renderInlineMath as renderUserText, mathNode, SUPERSCRIPT_SPLIT, collapseSeparators, splitWebSources, SEPARATOR_LINE } from '../richText'
import { mathInline } from '../inlineMath'
import PhysicsDiagram, { splitPhysicsDiagrams } from '../PhysicsDiagram'
import { listFavs, removeFav, type Fav } from '../favs'
import {
  ask, askStream, listConversations, createConversation, getConversation, deleteConversation,
  toggleConversationFavorite, batchDeleteConversations,
  getSettings, getAiKey, effectiveModelName, getCustomName, seedCustomModel, uploadImage, imgSrc, createMistake, getStats, listMistakes,
  getCurrentModel, setCurrentModel, hasManualModelChoice,
  getLatestBriefing, getLatestShantouBoard, searchAvailability, isPersistentAssistantError,
  type ConversationMeta, type ChatMsg, type KbRef, type DailyBriefing, type ShantouBoard, kbPdfUrl,
} from '@api'
import { toggleFav, isFav } from '../favs'
import MathKeyboard, { insertIntoTextarea, deleteBackward } from '../MathKeyboard'
import { KB_PDF } from './Kb'

// 稳定空回调：传给 memo 化的 AnswerCard，避免父级每轮重渲染都传新函数导致 memo 失效
const noop = () => {}

// AI 助手页：聊天 + 打字机输出 + 拍照问图 + 会话抽屉
// 顶栏：汉堡 + 模型胶囊（模型菜单分"模型"/"功能"两组），状态胶囊只在未填 Key 时出现

const MODELS = [
  { v: 'deepseek', label: 'DeepSeek' },
  { v: 'gemini', label: 'Gemini' },
  { v: 'openai', label: 'OpenAI' },
  { v: 'custom', label: '智谱' },
  // Workers AI 备用模型已去掉（2026-12-11 用户令“去掉，以后再接”）：菜单不再提供
  // 'workers' 直选；老账号本地存量若还存着 'workers'，getCurrentModel 会按 'custom'
  // 处理（见 api.ts），路由层也会重映射到内置线路（见 ai.js）。再接时把这一行加回来。
]

// 'YYYY-MM-DD' → 「10月22日」：纯字符串拆拼，不用 Date，避免时区差一天（早报入口横条用）
function briefDay(d: string) {
  const m = d.match(/^(\d{4})-(\d{2})-(\d{2})$/)
  if (!m) return d
  return `${Number(m[2])}月${Number(m[3])}日`
}

// ---- 轻量富文本渲染：标题 / 列表 / **重点**（重点变蓝色）+ 分数叠排 ----
function renderRich(text: string, streaming = false): ReactNode[] {
  // 先隔离协议块，再走原有公式排版；未闭合或不合法的图示不泄漏 JSON，也不打断正文。
  return splitPhysicsDiagrams(text, { streaming }).map((part, index) => part.kind === 'diagram'
    ? <PhysicsDiagram key={index} diagram={part.diagram} />
    : <Fragment key={index}>{renderRichText(part.text)}</Fragment>)
}

function renderRichText(text: string): ReactNode[] {
  const out: ReactNode[] = []
  // 模型偶发连写几百行 ---（2026-11-28 实测 569 行），先压成一行再分行渲染
  // 多行公式（\begin{aligned}…\end{aligned}、$$…$$、\[…\]）先合并成一行
  // 再逐行渲染：逐行切开每行都缺闭合，必然变“公式暂无法渲染”（Q12）。
  const rawLines = collapseSeparators(text).split('\n')
  const lines: string[] = []
  for (const raw of rawLines) {
    const prev = lines[lines.length - 1]
    const unclosed = prev !== undefined && (
      ((prev.match(/\\begin\{/g) || []).length > (prev.match(/\\end\{/g) || []).length)
      || ((prev.match(/\$\$/g) || []).length % 2 === 1)
      || (prev.includes('\\[') && !prev.includes('\\]'))
    )
    if (unclosed) lines[lines.length - 1] = prev + ' ' + raw.trim()
    else lines.push(raw)
  }
  let listBuf: { ordered: boolean; items: string[] } | null = null
  const flushList = () => {
    if (!listBuf) return
    const L = listBuf.ordered ? 'ol' : 'ul'
    out.push(<L key={'l' + out.length}>{listBuf.items.map((t, i) => <li key={i}>{inline(t)}</li>)}</L>)
    listBuf = null
  }
  // 行内：**重点** 转蓝色高亮；LaTeX 命令走通用扫描进 KaTeX（见 inlineMath.tsx）；
  // 上标 base^exp 走 KaTeX；其余普通文本段跑 cleanLatex（下标、简单符号）。
  function inline(s: string): ReactNode[] {
    const out: ReactNode[] = []
    let key = 0
    const takeKey = () => 'k' + (key++)
    // Markdown 链接 [文本](url) 先拆出来：链接文本与 URL 都不进 cleanLatex，
    // URL 里的 _数字会被 cleanLatex 洗成下标，必须原样保留；链接点开走新标签。
    const LINK_RE = /\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g
    // 纯文本叶：上标 base^exp 走 KaTeX；其余跑 cleanLatex（下标、简单符号）。
    // 先拆上标再 cleanLatex——cleanLatex 会把 \frac 压成 a/b，
    // 所以 LaTeX 命令必须由 mathInline 先配对解析，不能直接整段丢进来。
    const plainLeaf = (t: string): ReactNode => {
      const nodes: ReactNode[] = []
      for (const p of t.split(SUPERSCRIPT_SPLIT)) {
        if (!p) continue
        if (/^[A-Za-z0-9]\^/.test(p)) {
          const node = mathNode(p, takeKey())
          if (node) { nodes.push(node); continue }
        }
        nodes.push(<span key={takeKey()}>{cleanLatex(p)}</span>)
      }
      return <>{nodes}</>
    }
    const renderPlainText = (t: string) => {
      if (!t) return
      // **重点** 先拆：高亮标记不能进 KaTeX 扫描，否则 ** 会被数学段吞掉。
      // 复杂底数（如 (x+y)^2）暂不拆，仍走 cleanLatex 原样显示，不出错即可。
      for (const bp of t.split(/(\*\*[^*]+\*\*)/g)) {
        if (!bp) continue
        if (bp.startsWith('**') && bp.endsWith('**') && bp.length > 4) {
          out.push(<span key={takeKey()} className="hl">{mathInline(bp.slice(2, -2), plainLeaf, takeKey)}</span>)
        } else {
          for (const n of mathInline(bp, plainLeaf, takeKey)) out.push(n)
        }
      }
    }
    const renderPlain = (plain: string) => {
      if (!plain) return
      let last = 0
      let m: RegExpExecArray | null
      while ((m = LINK_RE.exec(plain)) !== null) {
        if (m.index > last) renderPlainText(plain.slice(last, m.index))
        out.push(<a key={takeKey()} href={m[2]} target="_blank" rel="noreferrer">{m[1]}</a>)
        last = m.index + m[0].length
      }
      if (last < plain.length) renderPlainText(plain.slice(last))
    }
    renderPlain(s)
    return out
  }
  lines.forEach((raw, i) => {
    const line = raw.trim()
    const ol = line.match(/^\d+[.、]\s*(.*)/)
    const ul = line.match(/^[-*•]\s+(.*)/)
    if (line.startsWith('##')) {
      flushList()
      out.push(<h4 key={i}>{inline(line.replace(/^#+\s*/, ''))}</h4>)
    } else if (SEPARATOR_LINE.test(line)) {
      // 单独一行的 --- / *** / ___ 是 Markdown 分隔线，画成横线而不是印出三个字符
      flushList()
      out.push(<hr key={i} />)
    } else if (ol || ul) {
      const ordered = !!ol
      const item = (ol ? ol[1] : ul![1])
      if (!listBuf || listBuf.ordered !== ordered) { flushList(); listBuf = { ordered, items: [] } }
      listBuf.items.push(item)
    } else if (!line) {
      flushList()
    } else {
      flushList()
      out.push(<p key={i}>{inline(line)}</p>)
    }
  })
  flushList()
  return out
}

// 拆出"相关知识点"行：单独渲染成演示版样式的知识点行
function splitKnowledge(text: string): { body: string; know: string[] } {
  const lines = text.split('\n')
  const know: string[] = []
  const rest = lines.filter((l) => {
    const m = l.trim().match(/^相关知识点[:：]\s*(.*)/)
    if (m && m[1]) {
      know.push(...m[1].split(/[、，,]/).map((s) => s.trim()).filter(Boolean))
      return false
    }
    return true
  })
  return { body: rest.join('\n'), know }
}

// 剥掉正文里模型顺手写的行内引用“（参考：……）”/“(参考：……)”：
// 同一份引用信息已经在底下的“参考课本”卡片里以结构化、可点开 PDF 的形式出现，
// 行内那句只是重复，还打断段落、跟正文一个样式分不出来。
// 只有当 kbRefs 非空（卡片会显示）时才剥；kbRefs 为空时保留行内引用，不丢信息。
// 剥完把多余空行压回两行以内，避免留出空白段落。
function stripInlineRefs(text: string): string {
  return text
    .replace(/[（(]参考[:：][^）)]*[）)]/g, '')
    .replace(/\n{3,}/g, '\n\n')
    .trim()
}

// 正文 prose 检测（2026-12-10 重验 Q2/Q7 根因）：只剩图示围栏/裸图示 JSON 的
// 回答没有一句正文，后端已把它当失败处理；这里是最后一道防线——收到这种
// 答案不渲染空卡片，显示重试提示。
// 与后端 hasProseText 同口径：去图示块后，去（参考/见：…）和围栏标记行，
// 再看是否含字母/数字/√∈∪∩≤≥≠±×÷→∫∑∏∂∞——公式、数值、代码都算正文，
// 只有图示、协议碎片、纯分隔符不算。
function hasAnswerProse(answer: string): boolean {
  const text = splitPhysicsDiagrams(answer || '').filter((p) => p.kind === 'text').map((p) => p.text).join('')
  const cleaned = text
    .replace(/[（(](?:参考|见)[:：][^）)]*[）)]/g, '')
    .split('\n')
    .filter((line) => !/^\s*```/.test(line) && !/^\s*(?:[-*_·•]\s*){3,}\s*$/.test(line))
    .join('\n')
  return /[\p{L}\p{N}√∈∪∩≤≥≠±×÷→∫∑∏∂∞]/u.test(cleaned)
}

// 引用核验在后端做（2026-12-10 GPT 方案 2 裁决）：kbRefs 是后端按实际发给模型
// 的来源白名单核验通过的引用，前端直接渲染，不再自己解析正文；核验没通过时
// 后端给 kbCandidates（全部候选），前端折叠展示“检索候选材料（未确认引用）”，
// 不暗示都被采用，也不谎称“本次未引用课本原文”。
// 剥掉正文里的来源编号标记（U+3010/U+3011 是【】，写转义防工具吞标记）：
// 同一份引用信息已在底下卡片里结构化展示，行内标记只是重复。
// 引用卡片展示去重（第五轮 GPT C2）：只对渲染数组去重，身份口径与后端一致
// book/chapter/section/page_start/page_end；字符串 NFC＋空白规范化，
// 页码转数值、缺失结束页按起始页算。[24,24] 与 [24,25] 是不同范围，不合并。
// replaceSourceIds 继续用完整原始 kbRefs，绝不能因去重改核验映射——
// 旧答案同时出现来源 1、3 时，两个行内编号都要保持已核验映射。
function dedupeKbRefs(refs: KbRef[]): KbRef[] {
  const normStr = (s: string | undefined) => (s || '').normalize('NFC').replace(/\s+/g, ' ').trim()
  const seen = new Set<string>()
  return refs.filter((r) => {
    const start = Number(r.page_start) || 0
    const end = r.page_end ? Number(r.page_end) : start
    const key = JSON.stringify([normStr(r.book), normStr(r.chapter), normStr(r.section), start, end])
    if (seen.has(key)) return false
    seen.add(key)
    return true
  })
}

// 错题本科目推断（GPT 终审项 6）：检查全部已核验引用的书名；
// 能识别的科目只有一种时作为默认建议，不能让第一条来源决定多科回答的分类；
// 无引用、无法识别或多科冲突时返回 null（显示“请选择科目”，保存前要求选择，
// 避免继续静默归入数学）。书名别称：思想政治／道德与法治 → 政治。
const SUBJECT_ALIASES: [RegExp, string][] = [
  [/数学/, '数学'], [/物理/, '物理'], [/化学/, '化学'], [/英语/, '英语'],
  [/生物/, '生物'], [/语文/, '语文'], [/历史/, '历史'], [/地理/, '地理'],
  [/思想政治|道德与法治|政治/, '政治'],
]
function inferMistakeSubject(refs?: KbRef[]): string | null {
  const found = new Set<string>()
  ;(refs || []).forEach((r) => {
    for (const [re, s] of SUBJECT_ALIASES) {
      if (re.test(r.book || '')) { found.add(s); break }
    }
  })
  return found.size === 1 ? [...found][0] : null
}

// AI 回答卡片：富文本 + 相关知识点 + 胶囊按钮（复制 / 存入错题本 / 分享 / 收藏）
// memo 化：流式每 120ms 刷一次，以前整条对话列表每个卡片都重跑 renderRich，
// 手机上主线程被占满就是"卡顿"的来源；现在只有正在输出的那条重渲染。
// props 全是原始值或稳定回调（onToast 是 setState，onSkip 用模块级 noop），memo 才生效。
const AnswerCard = memo(function AnswerCard({ text, question, profileId, thinkText, typing, onSkip, onToast, showActions = true, showSkip = false, kbRefs, kbCandidates, citationStatus, onOpenRef }: {
  text: string; question: string; profileId: string | null;
  thinkText: string; typing: boolean; onSkip: () => void; onToast: (m: string) => void;
  showActions?: boolean; showSkip?: boolean; kbRefs?: KbRef[];
  kbCandidates?: KbRef[]; citationStatus?: string;
  // 打开原书 PDF：url/page 是 PDF 地址与实际页码，title 只传书名（第五轮 GPT C4，
  // 页码由查看器分页器双口径显示）；off 是书页→PDF 页偏移，bookPage 是引用
  // 的书页码（<=0 为前言引用），lastBookPage 是该书最后有印刷页码的书页（尾页
  // 后记/空白页/封底没有书页码，查看器据此不机械减偏移）。
  onOpenRef?: (url: string, page: number, title: string, off: number, bookPage: number, lastBookPage?: number, file?: string) => void;
}) {
  const [favTick, setFavTick] = useState(0)
  // 无 PDF 的引用详情：点开后就地显示该条出处信息（第四轮 GPT 裁决缺陷 3 P0）
  const [refDetail, setRefDetail] = useState<KbRef | null>(null)
  // 错题本科目（项 6）：state 只保存用户手动选择；未手选时用当前引用推导出的科目
  // （后到的引用能更新默认值，用户手选也不会被覆盖）；手选状态存在本卡片实例里，
  // 按回答身份隔离——切会话后新卡片重新推导，不沿用上一张卡片的选择。
  const [manualSubject, setManualSubject] = useState<string | null>(null)
  const SUBJECTS = ['数学', '物理', '化学', '英语', '语文', '生物', '历史', '地理', '政治']
  const fav = profileId ? isFav(profileId, question, text) : false
  void favTick
  // 注意：这里不能先跑 cleanLatex——它会把 \frac{a}{b} 压成 a/b，
  // renderRich 就再也认不出分数了。分数由 renderRich 的 inline 先配对解析，
  // 普通文本段在 inline 里再单独跑 cleanLatex；cleanLatex 本身不动（OCR 也在用）。
  // 知识点名仍单独过一遍 cleanLatex，保持以前的显示（如下标 x_1 → x₁）。
  const cleanText = text
  const { body: bodyRaw, know: knowRaw } = splitKnowledge(cleanText)
  // kbRefs 是后端核验通过的引用（见文件头注释），直接放进“参考课本”卡片；
  // 行内引用（参考：……）与来源编号标记只在卡片有内容可对应时才剥掉，
  // 卡片没有引用时保留行内那句，不丢信息。
  // 展示去重（第五轮 GPT C2）：同身份重复卡只显示一张；行内编号映射仍用
  // 完整 kbRefs（见下面 body 的 replaceSourceIds），不动核验结果。
  const citedKbRefs = dedupeKbRefs(kbRefs || [])
  // 候选栏同样只对渲染数组去重（第五轮 GPT C2）。
  const shownCandidates = dedupeKbRefs(kbCandidates || [])
  // 项 6 默认科目：全部已核验引用的书名只认出一种科目时才作默认，多科/无引用/无法识别 → “请选择科目”
  const mistakeSubject = manualSubject || inferMistakeSubject(citedKbRefs) || '请选择科目'
  const body = kbRefs ? replaceSourceIds(stripInlineRefs(bodyRaw), kbRefs) : bodyRaw
  // 联网来源单独成块：模型写在末尾的"信息来源：链接"从正文里剥出来，
  // 放进和"参考课本"一样的卡片里；只有输出完成（!typing）才拆，
  // 流式中保持原文不动；拆不出来（splitWebSources 返回 null）正文原样保留。
  const src = !typing ? splitWebSources(body) : null
  const bodyShown = src ? src.body : body
  const webSources = src ? src.sources : []
  const know = knowRaw.map((k) => cleanLatex(k))

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(text)
      onToast('已复制')
    } catch {
      onToast('复制失败')
    }
  }
  // 存入错题本：问题进题目，答案进正确答案
  const [savingMistake, setSavingMistake] = useState(false)
  const saveToMistakes = async () => {
    if (!profileId || savingMistake) return
    // 未确认科目时不静默归入数学：先请用户选科目
    if (mistakeSubject === '请选择科目') { onToast('请先选择科目'); return }
    setSavingMistake(true)
    try {
      await createMistake({
        profileId, subject: mistakeSubject,
        questionText: question || '（AI 问答）',
        questionImageUrl: '', answerText: text, answerImageUrl: '', reason: '', mastered: false,
      })
      onToast('已存入错题本')
    } catch (e) {
      onToast(e instanceof Error ? e.message : '存入失败')
    } finally { setSavingMistake(false) }
  }
  const favToggle = () => {
    if (!profileId) return
    const liked = toggleFav(profileId, question, text)
    setFavTick((t) => t + 1)
    onToast(liked ? '已收藏' : '已取消收藏')
  }
  // 分享到外面：系统分享面板优先（微信/QQ/备忘录等），没有就退回复制
  const share = async () => {
    if (navigator.share) {
      try { await navigator.share({ title: question || 'Linverse', text }) } catch { /* 用户取消不提示 */ }
    } else {
      try { await navigator.clipboard.writeText(text); onToast('已复制，去别处粘贴分享') } catch { onToast('分享失败') }
    }
  }
  // 引用行点开原书 PDF：跳到对应页（书页码 + 每本书的 PDF 偏移，前言跳第 1 页）。
  // 走应用内 pdf.js 浮层（顶部有关闭 × 回聊天，页宽贴合手机屏），
  // 不再 window.open 新标签（手机上新标签的 PDF 阅读器没有明显退出键），
  // 也不用 iframe（iframe 里浏览器阅读器不认 #page=、总停在第 1 页且不贴合宽度）。
  // 无 PDF 时不静默返回（第四轮 GPT 裁决缺陷 3 P0）：打开引用详情，显示
  // “该书暂无原书 PDF”＋该条实际携带的书名/章节/节/页码。
  const openRef = (r: KbRef) => {
    const pdf = KB_PDF[r.book]
    if (!pdf) { setRefDetail(r); return }
    const pdfPage = r.page_start > 0 ? r.page_start + pdf.off : 1
    // 外层标题只传书名（第五轮 GPT C4）：页码由查看器分页器双口径显示、随翻页同步，
    // 不再把首次引用的页码拼进标题（翻页后标题会与当前页矛盾）；前言引用也不再拼“第前言页”。
    if (onOpenRef) { onOpenRef(kbPdfUrl(r.book), pdfPage, r.book, pdf.off, r.page_start, pdf.lastBookPage, pdf.file); return }
  }

  return (
    <div className="answer">
      <div className="rich">{renderRich(bodyShown, typing)}{typing && <span className="caret" />}</div>
      {know.length > 0 && (
        <div className="ans-know">
          <b>相关知识点：</b>
          {know.map((k, i) => <span key={i} className="k">{k}{i < know.length - 1 ? '、' : ''}</span>)}
        </div>
      )}
      {thinkText && <div className="ans-think">{typing ? <span className="think-spin" aria-hidden /> : null}{thinkText}</div>}
      {!typing && showActions && citedKbRefs.length > 0 && (
        <div className="ans-refs fade-in">
          <div className="ans-refs-title"><I n="book" size={13} />参考课本</div>
          {citedKbRefs.map((r, i) => (
            <button key={i} className="ans-ref" onClick={() => openRef(r)}>
              <span className="ans-ref-text">
                <span className="ans-ref-book">{r.book}</span>
                <span className="ans-ref-loc">{[r.chapter, r.section].filter(Boolean).join(' · ')}{r.page_start > 0 ? ` · 第${r.page_start}${r.page_end > r.page_start ? `–${r.page_end}` : ''}页` : ' · 前言'}</span>
              </span>
              {/* 无 PDF 的书先标出来，点开看引用详情而不是原书 PDF（第四轮 GPT 裁决缺陷 3 P2） */}
              {!KB_PDF[r.book] && <span className="ans-ref-nopdf">暂无 PDF</span>}
              <I n="chev" size={18} />
            </button>
          ))}
        </div>
      )}
      {/* 未核验候选：后端没从正文里识别到可核验的引用时，全部候选材料折叠展示，
          标题写明“未确认引用”，不暗示都被答案采用，也不再谎称“本次未引用课本原文”。 */}
      {!typing && showActions && citedKbRefs.length === 0 && citationStatus === 'unverified' && shownCandidates.length > 0 && (
        <div className="ans-refs fade-in">
          <details>
            <summary className="ans-refs-title"><I n="book" size={13} />检索候选材料（未确认引用）</summary>
            {shownCandidates.map((r, i) => (
              <button key={i} className="ans-ref" onClick={() => openRef(r)}>
                <span className="ans-ref-text">
                  <span className="ans-ref-book">{r.book}</span>
                  <span className="ans-ref-loc">{[r.chapter, r.section].filter(Boolean).join(' · ')}{r.page_start > 0 ? ` · 第${r.page_start}${r.page_end > r.page_start ? `–${r.page_end}` : ''}页` : ' · 前言'}</span>
                </span>
                {!KB_PDF[r.book] && <span className="ans-ref-nopdf">暂无 PDF</span>}
                <I n="chev" size={18} />
              </button>
            ))}
          </details>
        </div>
      )}
      {/* 引用详情：无 PDF 的引用点开后显示（第四轮 GPT 裁决缺陷 3 P0）——
          “该书暂无原书 PDF”＋该条实际携带的书名/章节/节/页码；缺失字段不补造，
          不把章节页码包装成引用原文；KbRef 不带原文摘录字段，所以这里不显示摘录。 */}
      {refDetail && (
        <div className="ans-ref-detail fade-in">
          <div className="ans-ref-detail-head">
            <span className="ans-ref-detail-title">引用详情</span>
            <button className="mini-btn" onClick={() => setRefDetail(null)}>关闭</button>
          </div>
          <div className="ans-ref-detail-note">该书暂无原书 PDF</div>
          <div className="ans-ref-detail-rows">
            <div>书名：{refDetail.book}</div>
            {refDetail.chapter ? <div>章节：{refDetail.chapter}</div> : null}
            {refDetail.section ? <div>节：{refDetail.section}</div> : null}
            <div>页码：{refDetail.page_start > 0 ? `第${refDetail.page_start}${refDetail.page_end > refDetail.page_start ? `–${refDetail.page_end}` : ''}页` : '前言'}</div>
          </div>
        </div>
      )}
      {/* 联网来源块：和"参考课本"同一个卡片样式，正文末尾的"信息来源"链接剥出来放这里；
          链接直接点开原文（新标签），长链接自动断行，不撑出屏幕 */}
      {webSources.length > 0 && (
        <div className="ans-refs fade-in">
          <div className="ans-refs-title"><I n="search" size={13} />信息来源</div>
          {webSources.map((u, i) => (
            <a key={i} className="ans-ref" href={u} target="_blank" rel="noreferrer">
              <span className="ans-ref-text">
                <span className="ans-ref-url">{u}</span>
              </span>
              <I n="chev" size={18} />
            </a>
          ))}
        </div>
      )}
      {!typing && showActions && (
        <div className="ans-actions fade-in">
          <button className="cap-btn" onClick={copy}><I n="copy" size={14} />复制</button>
          <button className="cap-btn" onClick={share}><I n="share" size={14} />分享</button>
          <button className="cap-btn" onClick={saveToMistakes} disabled={savingMistake}
            title={`科目：${mistakeSubject}`}>
            <I n="notebook" size={14} />{savingMistake ? '存入中…' : '存入错题本'}
          </button>
          <select value={mistakeSubject} disabled={savingMistake} onChange={(e) => setManualSubject(e.target.value === '请选择科目' ? null : e.target.value)}
            style={{ fontSize: `calc(12px * var(--fss))`, border: '1px solid var(--bd)', borderRadius: 6, padding: '2px 4px', background: 'var(--bg)', color: 'var(--ink)' }}>
            <option value="请选择科目">请选择科目</option>
            {SUBJECTS.map((s) => <option key={s} value={s}>{s}</option>)}
          </select>
          <button className={'cap-btn' + (fav ? ' liked' : '')} onClick={favToggle}>
            <I n="heart" size={14} />{fav ? '已收藏' : '收藏'}
          </button>
        </div>
      )}
      {typing && showSkip && (
        <div className="type-tools">
          <button className="cap-btn" onClick={onSkip}>直接回答</button>
        </div>
      )}
    </div>
  )
})
function TypeMsg(props: Omit<Parameters<typeof AnswerCard>[0], 'typing' | 'onSkip' | 'thinkText'> & {
  onDone: () => void; onSkipDone: () => void; text: string;
}) {
  const { text, onDone, onSkipDone, ...rest } = props
  const [n, setN] = useState(0)
  const done = n >= text.length
  useEffect(() => {
    if (done) { onDone(); return }
    const t = setInterval(() => {
      setN((v) => Math.min(v + 6, text.length)) // 每次多显示 6 个字符
    }, 28)
    return () => clearInterval(t)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [done, text])
  return <AnswerCard {...rest} text={text.slice(0, n)} typing={!done} thinkText="" showSkip onSkip={() => { setN(text.length); onSkipDone() }} />
}

// 回答下方的耗时标注：深度思考开着才写"已深度思考"，没开只写"用时"——
// 以前不管开没开都写深度思考，是错的
function thinkLabel(m: ChatMsg): string {
  if (!m.thinkSeconds) return ''
  return m.deepThink ? `已深度思考 · ${m.thinkSeconds} 秒` : `用时 ${m.thinkSeconds} 秒`
}

export default function Assistant({ profileId, active = true, prefill = null, onPrefillConsumed }: {
  profileId: string | null; active?: boolean;
  // 诊断页「让 GPT 讲讲」预填：nonce 变化时把问题填进输入框（不自动发送，用户确认再发）；
  // 输入框已有草稿时追加在草稿后、不覆盖；消费后回调父级清空，防重挂载重放（GPT 审稿 P2）
  prefill?: { text: string; nonce: number } | null;
  onPrefillConsumed?: () => void;
}) {
  const [convs, setConvs] = useState<ConversationMeta[]>([])
  // 每日早报 / 汕头看板共用一条入口横幅：挂载时各拉最新一期，哪个拉到就显示哪个，
  // 失败/暂无数据都静默（不弹错、不挡聊天）。覆盖层首次打开后常驻挂载，display 显隐
  // （同 App 其它面板惯例）
  // 早报/看板一天才换一期：先读本地缓存立刻显示，后台再拉新的（stale-while-revalidate），
  // 横条不用等后端冷启动才出现；缓存超过一天就不要，日期写在横条上，旧数据看得出来。
  const readPeekCache = <T,>(key: string): T | null => {
    try {
      const raw = localStorage.getItem(key)
      if (!raw) return null
      const { at, data } = JSON.parse(raw)
      if (Date.now() - at > 24 * 3600 * 1000) return null
      return data as T
    } catch { return null }
  }
  const writePeekCache = (key: string, data: unknown) => {
    try { localStorage.setItem(key, JSON.stringify({ at: Date.now(), data })) } catch {}
  }
  const [briefPeek, setBriefPeek] = useState<DailyBriefing | null>(() => readPeekCache('linverse.briefPeek'))
  const [shantouPeek, setShantouPeek] = useState<ShantouBoard | null>(() => readPeekCache('linverse.shantouPeek'))
  const [briefOpen, setBriefOpen] = useState(false)
  const [briefVisited, setBriefVisited] = useState(false)
  // 覆盖层当前分段：默认早报；横幅点进来时由 openPanel 指定要落在哪一段
  const [overlayTab, setOverlayTab] = useState<'brief' | 'shantou'>('brief')
  const openPanel = (tab: 'brief' | 'shantou') => {
    setBriefVisited(true)
    setOverlayTab(tab)
    setBriefOpen(true)
  }
  useEffect(() => {
    getLatestBriefing().then((b) => { if (b) { writePeekCache('linverse.briefPeek', b); setBriefPeek(b) } }).catch(() => {})
    getLatestShantouBoard().then((b) => { if (b) { writePeekCache('linverse.shantouPeek', b); setShantouPeek(b) } }).catch(() => {})
  }, [])
  // 截图调试用：?brief=1 直接打开早报子页（保持原行为，落在早报 tab）
  useEffect(() => {
    if (new URLSearchParams(location.search).get('brief') === '1') openPanel('brief')
  }, [])
  const [convId, setConvId] = useState<string | null>(null)
  const [msgs, setMsgs] = useState<ChatMsg[]>([])
  const [input, setInput] = useState('')
  useEffect(() => {
    if (!prefill) return
    setInput((prev) => (prev.trim() ? prev + '\n\n' + prefill.text : prefill.text))
    onPrefillConsumed?.()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [prefill?.nonce])
  const [sending, setSending] = useState(false)
  const sendReqIdRef = useRef<string>('') // 发送请求时的唯一ID，防止切会话后消息串台
  const openSeqRef = useRef(0) // 打开会话的序号，只让最后一次点击的响应写状态，防止后发先至
  // 会话切换统一代次（2026-12-10 第四轮 GPT 裁决缺陷 4 P0）：openSeqRef 不再只归
  // openConv 所有——newConv、openConv 及删除后触发的切换共用这一个代次，
  // 每个异步操作捕获启动时代次，过期回包不得改变当前选择和消息。
  // convIdRef：当前会话 ID 的同步镜像（setConvId 是排队更新，旧闭包读不到最新值）；
  // switchingRef：建会话锁（同步），建会话期间禁发；sendingReqIdRef：正在发送那一轮的
  // 请求 ID，旧请求 finally 不能解除新一轮的 sending。
  const convIdRef = useRef<string | null>(null)
  const switchingRef = useRef(false)
  const sendingReqIdRef = useRef('')
  const [switching, setSwitching] = useState(false)
  // 同步写会话 ID：ref 立刻生效（send/newConv 读它），state 随后刷新界面
  const applyConvId = (id: string | null) => {
    convIdRef.current = id
    setConvId(id)
  }
  const setSwitchingLocked = (v: boolean) => {
    switchingRef.current = v
    setSwitching(v)
  }
  // 默认供应商：启动兜底 'custom'（GPT 终审项 5），最终默认以后端 s.aiProvider 为准
  // （下边 effect 首次载入当前账号时从后端设置读）；旧的 'demo' 自动迁过来
  const [model, setModel] = useState(() => {
    const saved = getCurrentModel()
    return saved && saved !== 'demo' ? saved : 'gpt'
  })
  const [deepThink, setDeepThink] = useState(() => localStorage.getItem('linverse.deepThink') === '1')
  // 联网搜索开关：默认关，用户手动打开；用"自定义"那栏的智谱 Key 去搜，
  // 所以跟当前聊的是哪个模型没关系（DeepSeek 上也能搜）——只要那栏是智谱且填了 Key 就能用
  const [webSearch, setWebSearch] = useState(() => localStorage.getItem('linverse.webSearch') === '1')
  const [isZhipu, setIsZhipu] = useState(false)
  // 内置联网搜索：以后端返回的布尔值为准（只返回布尔值，不返回 Key）；
  // 内置 Key 换供应商时搜索跟着换供应商走，不写死智谱一家。
  const [builtinSearchAvailable, setBuiltinSearchAvailable] = useState(false)
  // 内置问答：当前模型没填 Key 时走站主内置——提醒只放助手页，不在接口页暴露内置配置
  const [builtinAvailable, setBuiltinAvailable] = useState(false)
  const [builtinProvider, setBuiltinProvider] = useState('')
  const [builtinLoaded, setBuiltinLoaded] = useState(false)
  // GPT 内置（2026-12-18 默认主答）：可用性以后端布尔值为准，不回 Key。
  const [gptAvailable, setGptAvailable] = useState(false)
  // 内置是否可用：只问后端 /search/availability（只回布尔值，不回 Key）。
  // 失败要重试，不能一次失败就认命：助手页挂载时账号凭证可能还没就绪——
  // 本地记得账号 ID 但 token 丢了，App 要先走 claimProfile 重新认领，token 到位时
  // profileId 不变、effect 不重跑；挂载那次 401 了，整场会话就再也看不到内置行
  // （2026-12-07 云端浏览器实测：直接进聊天页、菜单只有 4 行、无内置行）。
  // 所以失败后 3 秒、8 秒各补一次；成功（哪怕站主没配内置）不重试。
  const refreshBuiltin = async (): Promise<boolean> => {
    try {
      const s = await searchAvailability()
      setBuiltinSearchAvailable(!!s.builtinAvailable && !!s.searchSupported)
      setBuiltinAvailable(!!s.builtinAvailable)
      setBuiltinProvider(s.builtinProvider || '')
      setGptAvailable(!!s.gptAvailable)
      setBuiltinLoaded(true)
      return true
    } catch {
      setBuiltinSearchAvailable(false)
      setBuiltinAvailable(false)
      setBuiltinLoaded(true)
      return false
    }
  }
  useEffect(() => {
    let alive = true
    const timers: number[] = []
    const attempt = (n: number) => {
      refreshBuiltin().then((ok) => {
        if (!ok && alive && n < 2) timers.push(window.setTimeout(() => attempt(n + 1), n === 0 ? 3000 : 5000))
      })
    }
    attempt(0)
    return () => { alive = false; timers.forEach((t) => window.clearTimeout(t)) }
  }, [profileId])
  const webSearchAvailable = (isZhipu && !!getAiKey('custom')) || builtinSearchAvailable
  // 搜索没用上时按原因说清楚：额度、Key 无效、没配 Key、搜太快、搜索正忙各有各的说法
  const searchErrorToast = (r: { webSearched?: boolean; searchError?: string }) => {
    if (r.webSearched) return
    if (r.searchError === 'quota') setToast('今日内置搜索次数已用完（每账号每天 20 次），这次按普通问答回的')
    else if (r.searchError === 'invalid_key') setToast('你填的智谱 Key 无效，联网搜索没用上')
    else if (r.searchError === 'no_key') setToast('没配智谱 Key，联网搜索用不了')
    else if (r.searchError === 'rate_limited') setToast('搜得太快了，稍等一下再试')
    else if (r.searchError === 'busy') setToast('搜索正忙，稍后再试')
    else setToast('联网搜索没搜到，这次按普通问答回的')
  }
  // 查课本开关：RAG 检索知识库，默认开；后端知识库为空时自动降级，不影响问答
  const [useKb, setUseKb] = useState(() => localStorage.getItem('linverse.useKb') !== '0')
  const [drawerOpen, setDrawerOpen] = useState(false) // 抽屉默认关闭，不闪现
  const [menuOpen, setMenuOpen] = useState(false) // 模型下拉
  // 原书 PDF 浮层：点“参考课本”后在应用内全屏打开，顶部有关闭 × 回聊天；
  // 用 pdf.js 渲染指定页（宽度贴合手机屏）——
  // 浏览器自带 PDF 阅读器在 iframe 里不认 #page= 跳页、也不做宽度适配，
  // 在新标签里又没有明显退出键。page 是 PDF 实际页码（书页码 + 偏移）；
  // off/bookPage/lastBookPage 供查看器显示双口径页码（第五轮 GPT C4）。
  const [pdfView, setPdfView] = useState<{ url: string; page: number; title: string; off: number; bookPage: number; lastBookPage?: number; file?: string } | null>(null)
  const menuWrapRef = useRef<HTMLDivElement>(null)
  // 点菜单外任意处关闭：窗口级 mousedown + ref 判定（全屏遮罩层实测两次没接住点击，顶栏 sticky 层叠上下文可疑，改走这条最稳的路）
  useEffect(() => {
    if (!menuOpen) return
    const onDown = (e: MouseEvent) => {
      if (menuWrapRef.current && !menuWrapRef.current.contains(e.target as Node)) setMenuOpen(false)
    }
    window.addEventListener('mousedown', onDown)
    return () => window.removeEventListener('mousedown', onDown)
  }, [menuOpen])
  // Esc 关闭模型菜单（点空白处已有全屏遮罩层关菜单）
  useEffect(() => {
    if (!menuOpen) return
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setMenuOpen(false) }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [menuOpen])
  // 抽屉标签：会话列表 / 我的收藏（原来在个人中心"更多"里，现挪到这里和历史会话放一起）
  const [drawerTab, setDrawerTab] = useState<'conv' | 'fav'>('conv')
  const [favs, setFavs] = useState<Fav[]>([])
  const [favOpenId, setFavOpenId] = useState('')
  // 打开抽屉或切到收藏时刷新收藏列表（收藏是在回答卡片上点的，抽屉里要实时）
  useEffect(() => {
    if (drawerOpen && drawerTab === 'fav' && profileId) setFavs(listFavs(profileId))
  }, [drawerOpen, drawerTab, profileId])
  const unFav = (id: string) => {
    if (!profileId) return
    removeFav(profileId, id)
    setFavs((v) => v.filter((f) => f.id !== id))
  }
  const [toastMsg, toastKey, setToast] = useToast()
  const [imgUrl, setImgUrl] = useState('') // 待发送的图片
  const [cropSrc, setCropSrc] = useState('') // 裁剪中的图片，有值就弹裁剪器
  const [uploading, setUploading] = useState(false)
  const [uploadPreview, setUploadPreview] = useState('') // 上传中的本地缩略图：有值才显示"上传中"遮罩
  const [imgSize, setImgSize] = useState({ w: 0, h: 0 }) // 待发图片的自然尺寸：发出去时写进 img 的 width/height 属性提前占位，图片慢慢加载时气泡不跳变
  // typingFor：正在打字的消息下标（-1 = 无），合并了 typing + typingIdx 两个状态，避免不同步
  const [typingFor, setTypingFor] = useState(-1)
  // streamingFor：正在流式输出的消息下标（-1 = 无）；streamStatus：流式进行中的状态文案
  const [streamingFor, setStreamingFor] = useState(-1)
  const [streamStatus, setStreamStatus] = useState('')
  const typing = typingFor >= 0
  const [deletingId, setDeletingId] = useState('') // 二次确认删除的会话
  // 会话管理模式：勾选 + 全选 + 批量删除 + 星标收藏（关抽屉自动退出）
  const [manage, setManage] = useState(false)
  const [selected, setSelected] = useState<Set<string>>(new Set())
  const [batchConfirm, setBatchConfirm] = useState(false)
  const [batchBusy, setBatchBusy] = useState(false) // 批量删除中：防连点
  const fileRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLDivElement>(null)
  // 粘底开关：用户在底部才跟随输出，翻上去读旧消息时不被拽回到底
  const stickRef = useRef(true)
  const activeConvRef = useRef<HTMLDivElement>(null)
  const inputRef = useRef<HTMLTextAreaElement>(null)
  const [mathOpen, setMathOpen] = useState(false) // 数学符号盘开关

  // 读设置里的默认模型（第一次打开没选过模型时，用设置里存的供应商）
  // + "自定义"那栏的接口地址（用来推断那栏的名字：现在是智谱，换了供应商就跟着换）
  // 切回聊天页时重读一次（设置页里改了地址/名字后，回来就显示新的）
  const [customEndpoint, setCustomEndpoint] = useState('')
  const modelDefaultForRef = useRef<string | null>(null) // 已按后端默认同步过的账号
  const modelChoiceSeqRef = useRef(0) // 用户每次手动选模型就 +1，迟到的设置回包看到序号变了就作废
  useEffect(() => {
    if (!profileId || !active) return
    // 先同步本账号本地存过的选择（或启动兜底），不等后端回包；
    // 换账号时立即切走，设置加载期间绝不发送上一账号的 Key
    // （模型与 Key 都按账号取，见 api.ts getCurrentModel / getAiKey）。
    setModel(getCurrentModel(profileId))
    let cancelled = false // GPT 审查 M6：账号切换时旧设置回包作废，别把旧账号的播种盖到新账号上
    const seqAtRequest = modelChoiceSeqRef.current
    // 首次载入当前账号时读后端默认；只在账号变化时做一次，不在每次 active 变化时重置；
    // 同账号用户已主动选过的模型保留，不用后端默认盖掉。
    const needDefault = modelDefaultForRef.current !== profileId && !hasManualModelChoice(profileId)
    getSettings(profileId).then((s) => {
      if (cancelled) return
      // 迟到的回包不得覆盖用户刚做出的手动选择
      if (needDefault && modelChoiceSeqRef.current === seqAtRequest && !hasManualModelChoice(profileId)) {
        // 后端默认是智谱 custom 且没填自己的 Key 时，按新默认走 GPT（2026-12-18 改令）；
        // 用户手动选过的模型上面已挡住，不会被这里盖掉。
        const rawDefault = s.aiProvider && s.aiProvider !== 'demo' ? s.aiProvider : 'gpt'
        const backendDefault = rawDefault === 'custom' && !getAiKey('custom', profileId) ? 'gpt' : rawDefault
        setModel(backendDefault)
        setCurrentModel(backendDefault, profileId)
      }
      modelDefaultForRef.current = profileId
      // 智谱的模型名以前存在后端设置里：按"账号+接口地址"播种——换了账号或换了地址就按后端重播，
      // 别让上一个账号的模型名串过来（GPT 审查 M4）
      // （聊天页也要播：用户不打开设置页、直接进聊天页时，菜单里也得显示 glm-4v-flash）
      seedCustomModel(profileId, s.aiModel, s.aiEndpoint)
      setCustomEndpoint(s.aiEndpoint || '')
    }).catch(() => {})
    return () => { cancelled = true }
  }, [profileId, active])

  // "自定义"那栏是不是智谱（看接口地址含不含 bigmodel.cn）：跟当前聊的是哪个模型没关系，
  // 联网搜索用的是这栏的 Key，所以 DeepSeek 上也要能搜。
  // 之前这里写了 model !== 'custom' 就直接判 false，导致 DeepSeek 上开关永远是灰的——已改掉。
  // （设置页改了地址后切回来会自动重查，不用刷新页面）
  useEffect(() => {
    if (!profileId) { setIsZhipu(false); return }
    getSettings(profileId).then((s) => {
      setIsZhipu(!!s.aiEndpoint && s.aiEndpoint.includes('bigmodel.cn'))
    }).catch(() => setIsZhipu(false))
  }, [profileId, active])

  // 拉会话列表
  const reloadConvs = () => {
    if (!profileId) return
    listConversations(profileId).then(setConvs).catch(() => {})
  }
  useEffect(() => {
    reloadConvs()
    // 截图调试用：?conv=会话id 自动打开该会话
    const cid = new URLSearchParams(location.search).get('conv')
    if (cid) openConv(cid)
  }, [profileId]) // eslint-disable-line react-hooks/exhaustive-deps

  // 打开会话：加载历史消息
  const openConv = async (id: string) => {
    if (!profileId) return
    // 切会话先作废在途的旧提问回包（旧序号对不上就丢弃，不再追加进新会话），
    // 再记一次打开序号：连点两个会话时，只有最后一次的响应能写状态。
    // 第四轮 GPT 裁决缺陷 4 P0：与 newConv 共用统一切换代次 openSeqRef，
    // 不能各自维护互不相关的序号；同时作废旧发送的 sending 状态，旧流的
    // catch/finally 不得再动新界面（send 内用代次＋请求 ID 双重校验）。
    sendReqIdRef.current = ''
    sendingReqIdRef.current = ''
    setSending(false)
    const seq = ++openSeqRef.current
    try {
      const c = await getConversation(id, profileId)
      if (seq !== openSeqRef.current) return // 已被更新的点击超车，丢弃过期响应
      applyConvId(id)
      // 引用块持久化（迁移 011）：历史消息的 kbRefs 存在 metadata 里，读出来还原；
      // 必须是数组才认（防脏数据），老数据没有 metadata，自然没有引用块。
      setMsgs(c.messages.map((m) => ({
        ...m,
        kbRefs: Array.isArray(m.metadata?.kbRefs) ? m.metadata!.kbRefs : m.kbRefs,
        kbCandidates: Array.isArray((m.metadata as { kbCandidates?: unknown } | undefined)?.kbCandidates) ? (m.metadata as { kbCandidates: KbRef[] }).kbCandidates : undefined,
        citationStatus: typeof m.metadata?.citationStatus === 'string' ? m.metadata!.citationStatus : undefined,
      })))
      setTypingFor(-1)
      setStreamingFor(-1)
      setDrawerOpen(false)
    } catch (e) {
      if (seq !== openSeqRef.current) return
      setToast(e instanceof Error ? e.message : '加载失败')
    }
  }

  // 新建会话：立刻在服务端建一条并切过去，列表马上能看到（以前只清本地，列表里不出新会话，
  // 用户会以为“点了没反应”）；已在空白会话上时只关抽屉，不重复建空行。
  // 第四轮 GPT 裁决缺陷 4 P0：开头、任何 await 之前同步完成——递增统一切换代次、
  // 立即失效旧发送请求、同步清空当前会话 ID 的 ref 并更新 convId、msgs、typingFor、
  // 同步设置建会话锁；建会话成功先同步写当前会话 ID 的 ref 再更新状态解除锁，
  // 列表按 ID 去重插入；失败保留新空白界面并提示，不恢复旧 ID。
  const newConv = async () => {
    const seq = ++openSeqRef.current
    sendReqIdRef.current = '' // 作废在途的旧提问回包
    sendingReqIdRef.current = ''
    setSending(false)
    applyConvId(null)
    setMsgs([])
    setTypingFor(-1)
    setStreamingFor(-1)
    setDrawerOpen(false)
    if (!profileId) return
    if (msgs.length === 0) return // 已在空白会话上：不再重复建空行
    setSwitchingLocked(true)
    try {
      const c = await createConversation(profileId)
      if (seq !== openSeqRef.current) return // 已被更新的切换超车，丢弃过期回包
      applyConvId(String(c.id))
      setConvs((v) => [c, ...v.filter((x) => String(x.id) !== String(c.id))])
      if (seq === openSeqRef.current) setSwitchingLocked(false)
    } catch (e) {
      if (seq !== openSeqRef.current) return
      // 建失败也不卡住：保留新空白界面、不恢复旧 ID，失败原因弹出来，不静默
      setToast('新会话创建失败，请重试')
      setSwitchingLocked(false)
    }
  }

  // 删除会话：点两次确认
  const delConv = async (id: string) => {
    if (!profileId) return
    if (deletingId !== id) { setDeletingId(id); return }
    try {
      await deleteConversation(id, profileId)
      setDeletingId('')
      setConvs((v) => v.filter((c) => c.id !== id))
      if (convId === id) newConv()
    } catch (e) {
      setToast(e instanceof Error ? e.message : '删除失败')
    }
  }

  // 抽屉打开时，滚动到已选中的会话；关抽屉时退出管理模式、清空勾选
  useEffect(() => {
    if (drawerOpen && activeConvRef.current) {
      activeConvRef.current.scrollIntoView({ block: 'nearest', behavior: 'smooth' })
    }
    if (!drawerOpen) { setManage(false); setSelected(new Set()); setBatchConfirm(false) }
  }, [drawerOpen])

  // 星标收藏 / 取消收藏：乐观更新列表，失败回滚并提示
  const toggleFavConv = async (id: string, favorite: boolean) => {
    if (!profileId) return
    setConvs((v) => v.map((c) => c.id === id ? { ...c, favorite } : c))
    try {
      await toggleConversationFavorite(id, profileId, favorite)
      // 收藏置顶是后端排序规则，刷新一次让顺序立刻生效
      reloadConvs()
    } catch (e) {
      setConvs((v) => v.map((c) => c.id === id ? { ...c, favorite: !favorite } : c))
      setToast(e instanceof Error ? e.message : '收藏失败')
    }
  }

  // 批量删除：管理栏点两次确认，删完退出管理模式；删除中禁用按钮防连点
  const batchDel = async () => {
    if (!profileId || selected.size === 0 || batchBusy) return
    if (!batchConfirm) { setBatchConfirm(true); return }
    setBatchBusy(true)
    try {
      const ids = [...selected]
      await batchDeleteConversations(profileId, ids)
      setConvs((v) => v.filter((c) => !selected.has(c.id)))
      if (convId && selected.has(convId)) newConv()
      setSelected(new Set()); setBatchConfirm(false); setManage(false)
      setToast(`已删除 ${ids.length} 个会话`)
    } catch (e) {
      setToast(e instanceof Error ? e.message : '批量删除失败')
    } finally { setBatchBusy(false) }
  }

  // 聊天区自动滚到底（粘底式）：流式每 120ms 刷一次，以前无条件 scrollTop =
  // scrollHeight，配合键盘开合、内容长高，页面就一直跳。现在只在用户本
  // 来就贴底时才跟，翻上去读旧消息时不动；发送新问题时强制重新粘底。
  // 贴底的判定只留 8px 余量：以前是 120px，慢慢往上拖一点（<120px）还算"贴底"，
  // 流式每 120ms 刷一次就把人拽回底，手指根本翻不上去、像页面划不动一样
  // （用户 2026-11-28 报"传了图片发出去页面划不动"，长回答流式时最明显）。
  const onListScroll = () => {
    const el = listRef.current
    if (!el) return
    stickRef.current = el.scrollHeight - el.scrollTop - el.clientHeight < 8
  }
  useEffect(() => {
    const el = listRef.current
    if (el && stickRef.current) el.scrollTop = el.scrollHeight
  }, [msgs, typing])

  // 拍照 / 选图：先裁剪（可直接用原图），再上传拿到 url，随问题一起发
  const onPickImage = async (f: File | undefined) => {
    if (!f) return
    if (fileRef.current) fileRef.current.value = ''
    const url = URL.createObjectURL(f)
    setCropSrc(url)
  }
  // 裁剪完成（或直接用原图）：上传
  const onCropDone = async (blob: Blob) => {
    const url = cropSrc
    setCropSrc('')
    if (url) URL.revokeObjectURL(url)
    // 上传中先给一张本地缩略图 + "上传中" 遮罩，别让屏幕干等（用户 2026-11-28 要求）
    const previewUrl = URL.createObjectURL(blob)
    setUploadPreview(previewUrl)
    setUploading(true)
    // 先量出图的自然尺寸：发出去时写进 img 的 width/height 属性占位（只给 aspect-ratio 不够，
    // 没加载完的图片宽度不定、算不出高度，实测仍是 0×0；有了 width/height 属性浏览器立刻按比例留好位置）
    try {
      const bmp = await createImageBitmap(blob)
      setImgSize({ w: bmp.width, h: bmp.height })
      bmp.close()
    } catch { setImgSize({ w: 0, h: 0 }) }
    try {
      const upUrl = await uploadImage(new File([blob], 'crop.jpg', { type: 'image/jpeg' }))
      setImgUrl(upUrl)
    } catch (e) {
      setToast(e instanceof Error ? e.message : '上传失败')
    } finally {
      setUploading(false)
      setUploadPreview('')
      URL.revokeObjectURL(previewUrl)
    }
  }
  const onCropCancel = () => {
    if (cropSrc) URL.revokeObjectURL(cropSrc)
    setCropSrc('')
  }

  // 未掌握错题复习提醒：空会话时显示，有多少未掌握就提醒多少
  const [unmasteredCount, setUnmasteredCount] = useState(0)
  const [quizBusy, setQuizBusy] = useState(false)
  // 聊天区空了就刷新一次未掌握数（新会话、切会话后都会回到空态）
  useEffect(() => {
    if (!profileId || msgs.length !== 0) return
    getStats(profileId)
      .then((st) => setUnmasteredCount(Math.max(0, (st.mistakeCount || 0) - (st.masteredMistakeCount || 0))))
      .catch(() => {})
  }, [msgs.length, profileId]) // eslint-disable-line react-hooks/exhaustive-deps

  // 发送问题（presetQ：复习提醒等程序发起的提问直接传问题，不读输入框）
  const send = async (presetQ?: string) => {
    const q = (presetQ ?? input).trim()
    // 第四轮 GPT 裁决缺陷 4 P0：建会话锁是同步 ref，send() 入口先查它——
    // 光靠按钮禁用不够，回车及其他调用入口一样拦；建会话期间禁发。
    if ((!q && !imgUrl) || sending || switchingRef.current || !profileId) return
    const question = q || '请讲讲这张图里的题目'
    const userMsg: ChatMsg = {
      role: 'user', content: question,
      imageUrl: imgUrl || undefined,
      imgW: imgSize.w || undefined,
      imgH: imgSize.h || undefined,
      createdAt: new Date().toISOString(),
    }
    stickRef.current = true
    setMsgs((v) => [...v, userMsg])
    setInput('')
    setSending(true)
    // typingFor 先设为一个临时占位，实际 index 在收到回答后再设
    const reqId = crypto.randomUUID()
    sendReqIdRef.current = reqId // 唯一请求ID，防止多次请求串台
    sendingReqIdRef.current = reqId
    // 本轮发送的归属：启动时代次＋目标会话（显式目标会话有值时，返回 ID 不能
    // 无条件覆盖它——发送期间可能新建/切走了别的会话）。
    const seq = openSeqRef.current
    const targetConvId = convIdRef.current
    const isCurrent = () => sendReqIdRef.current === reqId && openSeqRef.current === seq
    const savedImgUrl = userMsg.imageUrl // 失败时恢复图片用
    setImgUrl('')
    setImgSize({ w: 0, h: 0 })
    // 流式占位消息下标：用户消息在 msgs.length，AI 占位在 msgs.length + 1
    const aiIdx = msgs.length + 1
    try {
      setCurrentModel(model, profileId)
      // 构造历史消息（不含刚追加的用户消息，最多取最近 8 条）；生成异常／额度
      // 提示不是答案，不得进下一轮送模历史（2026-12-11 GPT 审稿第 3 项）——
      // 后端 sanitizeHistory 也有同款兜底，这里是前端第一道。
      const historyMsgs = msgs
        .filter((m) => !isPersistentAssistantError(m.content))
        .slice(-8)
        .map((m) => ({ role: m.role, content: m.content }))
      const params = {
        profileId,
        conversationId: convIdRef.current || undefined, // 用同步镜像：旧闭包里的 convId 可能是切会话前的值
        question,
        imageUrl: userMsg.imageUrl,
        model,
        deepThink,
        modelName: effectiveModelName(model, deepThink) || undefined, // 模型名：用户在设置里每个供应商自己选的，顶栏显示的和实际用的都是这个
    aiKey: getAiKey(model) || undefined, // Key 只从本地读，按当前模型取对应的 Key 随请求带给后端
        webSearch: webSearch && webSearchAvailable, // 开关开且有智谱 Key 才传 true
        searchKey: (webSearch && webSearchAvailable) ? getAiKey('custom') || undefined : undefined, // 联网搜索用的智谱 Key（"自定义"那栏的）；开关关了就不带，别把无关的 Key 发出去（GPT 审查 m1）
        useKb, // 查课本：RAG 检索知识库
        historyMsgs,
      }
      // 流式优先：先占一条空 AI 消息，词来了就往里面追加（120ms 刷一次界面，别每词都重排版）
      let full = ''
      let flushTimer: number | null = null
      const updatePlaceholder = () => {
        if (!isCurrent()) return
        setMsgs((v) => v.map((m, i) => (i === aiIdx ? { ...m, content: full } : m)))
      }
      const stopFlush = () => {
        if (flushTimer !== null) { window.clearInterval(flushTimer); flushTimer = null }
      }
      try {
        setMsgs((v) => [...v, {
          role: 'assistant' as const, content: '', createdAt: new Date().toISOString(),
        }])
        setStreamingFor(aiIdx)
        setStreamStatus('正在思考…')
        flushTimer = window.setInterval(updatePlaceholder, 120)
        const r = await askStream(params,
          (t) => { full += t },
          (text) => { if (isCurrent()) setStreamStatus(text) },
          // 新闻逐条渲染：partial 是当前完整全文，整体替换（不是追加）；
          // 普通问答不走 partial，full 仍由 onToken 追加。
          (text) => { if (isCurrent()) full = text },
          // onReset：备用链路断开后后端不再发 reset（2026-12-11 去掉 Workers 备用），回调保留待再接
          () => { if (isCurrent()) { full = ''; setMsgs((v) => v.map((m, i) => (i === aiIdx ? { ...m, content: '' } : m))) } },
        )
        stopFlush()
        updatePlaceholder()
        // 只有还在同一个会话里，才落库信息（防止切会话后串台）
        if (isCurrent()) {
          // 有明确目标会话时不无条件用返回 ID 覆盖（本轮就是它才认；没目标时才收下返回的新 ID）
          if (!targetConvId || r.conversationId === targetConvId) applyConvId(r.conversationId)
          setMsgs((v) => v.map((m, i) => (i === aiIdx ? {
            ...m, content: (r.answer && hasAnswerProse(r.answer)) ? r.answer : '刚才没收到回答，点重试',
            webSearched: !!r.webSearched, kbUsed: !!r.kbUsed, kbRefs: r.kbRefs,
            kbCandidates: r.kbCandidates, citationStatus: r.citationStatus,
            fallback: !!r.fallback,
            thinkSeconds: r.thinkSeconds || 0, deepThink,
          } : m)))
          // GPT 兜底智谱等提示（限额/带图/失败）：大白话说一声
          if (r.notice) setToast(r.notice)
          // 开了联网搜索却没搜到：按原因说一声，别让他以为开关是摆设
          else if (params.webSearch) searchErrorToast(r)
        }
        reloadConvs()
      } catch (streamErr) {
        stopFlush()
        // 生成异常或额度用完（主线路复写了同一条指令/截断，或额度用完）：不回落整段 ask()，
        // 不重问；删掉占位消息，就地留一句提示，不存档
        // （第四轮 GPT 裁决缺陷 1 P0：异常不进历史；后端已排除了该文本进历史，
        // 前端这里同样不把它当作正常回答归档）。
        if (streamErr instanceof Error && isPersistentAssistantError(streamErr.message) && isCurrent()) {
          setMsgs((v) => v.filter((_, i) => i !== aiIdx))
          setStreamingFor(-1)
          setMsgs((v) => [...v, {
            role: 'assistant' as const, content: streamErr.message, createdAt: new Date().toISOString(),
          }])
          return
        }
        // 还没收到词：删掉占位消息，回落到整段返回的老路
        if (full === '' && isCurrent()) {
          setMsgs((v) => v.filter((_, i) => i !== aiIdx))
          setStreamingFor(-1)
          const r = await ask(params)
          if (isCurrent()) {
            if (!targetConvId || r.conversationId === targetConvId) applyConvId(r.conversationId)
            setMsgs((v) => {
              const next: ChatMsg[] = [...v, {
                role: 'assistant' as const, content: (r.answer && hasAnswerProse(r.answer)) ? r.answer : '刚才没收到回答，点重试', createdAt: new Date().toISOString(),
                webSearched: !!r.webSearched, kbUsed: !!r.kbUsed, kbRefs: r.kbRefs,
                kbCandidates: r.kbCandidates, citationStatus: r.citationStatus,
                fallback: !!r.fallback,
                thinkSeconds: r.thinkSeconds || 0, deepThink,
              }]
              setTypingFor(next.length - 1)
              return next
            })
            if (r.notice) setToast(r.notice)
            else if (params.webSearch) searchErrorToast(r)
          }
          reloadConvs()
        } else if (isCurrent()) {
          // 已收到一部分：留着已收到的词，告诉用户中断了（不再重问，避免重复扣费）
          updatePlaceholder()
          setToast('回答中断了，只收到一部分，再问一次试试')
        }
      } finally {
        stopFlush()
        // 只清除本轮自己的流式标记：旧请求 finally 不能动新一轮的 streamingFor
        setStreamingFor((cur) => (cur === aiIdx ? -1 : cur))
      }
    } catch (e) {
      // 出错时：如果还在同一会话，移除用户消息并恢复图片、弹失败提示；已切走就不动也不弹（别在新会话里报旧会话的错）
      if (isCurrent()) {
        const msg = e instanceof Error ? e.message : '发送失败'
        // 生成异常或额度用完：问题留在对话里，留一句提示，不重问、不回落、不存档
        if (isPersistentAssistantError(msg)) {
          setMsgs((v) => [...v, {
            role: 'assistant' as const, content: msg, createdAt: new Date().toISOString(),
          }])
          setTypingFor(-1)
          return
        }
        // 没填 Key / 自定义接口地址没配好不一样：问题不能悄悄消失——留在对话里、下面跟一条常驻的
        // 报错，再把问题放回输入框（输入框空着才放，不抢用户正在打的字），
        // 填好设置点发送就能接着问（2026-11-28 快速开始实测：空号点入口
        // 只闪一下 toast 就回到空状态，用户根本不知道问没问出去）。
        // 自定义接口地址没配/写错也是配置问题，同样常驻报错，别只闪 toast。
        const isConfigError = msg.includes('还没填 AI Key')
          || msg.includes('自定义接口地址')
          || msg.includes('未配置自定义')
        if (isConfigError) {
          const hint = msg.includes('还没填 AI Key')
            ? msg
            : '自定义接口地址没填对：去设置 → AI 接口，把接口地址填好再提问'
          setMsgs((v) => [...v, {
            role: 'assistant' as const, content: hint, createdAt: new Date().toISOString(),
          }])
          setInput((cur) => (cur === '' ? question : cur))
        } else {
          setMsgs((v) => v.slice(0, -1))
          setToast(msg)
        }
        // 只在用户没有在等待期间主动清除图片时才恢复（避免违背用户意图）
        setImgUrl((cur) => cur === '' && savedImgUrl ? savedImgUrl : cur)
        setTypingFor(-1)
      }
    } finally {
      // 旧请求 finally 不能解除新一轮的 sending：只清本轮自己的 sending
      if (sendingReqIdRef.current === reqId) setSending(false)
    }
  }

  // 复习提醒点按：取最多 5 道未掌握错题，让 AI 一次出一道考你
  const startQuiz = async () => {
    if (!profileId || quizBusy || sending) return
    setQuizBusy(true)
    try {
      const all = await listMistakes(profileId)
      const un = all.filter((m) => !m.mastered).slice(0, 5)
      if (!un.length) { setUnmasteredCount(0); setToast('没有未掌握的错题了'); return }
      const lines = un.map((m, i) => `${i + 1}. 【${m.subject}】${(m.questionText || '').trim().slice(0, 60) || '图片题，见错题本'}`)
      await send(`请根据下面这几道我还没掌握的错题出题考我，一次出一道，等我答完再讲对错：\n${lines.join('\n')}`)
    } catch (e) {
      setToast(e instanceof Error ? e.message : '取错题失败')
    } finally { setQuizBusy(false) }
  }

  // "自定义"那栏的名字：用户在设置里定的，没定过就按接口地址推断（现在是智谱）
  // 每次渲染都重读本地存的名字，设置页改完回来立刻生效
  const models = MODELS.map((m) => (m.v === 'custom' ? { ...m, label: getCustomName(customEndpoint) } : m))
  // 内置提醒：当前模型没填 Key 且站主配了内置时，聊天走内置，不用填 Key
  // 内置标签按服务端线路的供应商定名，不借用户"自定义"那栏的标签——那栏地址
  // 不是智谱时标签会变「自定义」，内置行和「当前用内置X回答」就成了类名
  // （2026-12-18 验收：选谁写谁）。内置 custom 线路就是智谱 glm-4v-flash。
  const builtinLabel = ({ custom: '智谱', deepseek: 'DeepSeek', gemini: 'Gemini', openai: 'OpenAI' } as Record<string, string>)[builtinProvider] || ''
  const onBuiltin = builtinLoaded && builtinAvailable && !!builtinLabel && !getAiKey(model)
  // 模型菜单：内置是独立的一行（站主的 Key，不用自己填），和"自定义那栏填自己 Key 的智谱"是两回事，
  // 只是刚好用了同一个模型（glm-4v-flash）——不能把「内置」角标贴在智谱行上（2026-12-07 用户纠正）。
  // 内置没配好时不出现这行。
  // 菜单分组（2026-12-18 用户拍板）：GPT 与智谱同收「内置」组放一起排最前（都不用填 Key），
  // 自填 Key 的模型另成「我的模型」组。只改分组与文案，不改选择逻辑/默认值/兜底。
  const builtinModels = [
    ...(gptAvailable ? [{ v: 'gpt', label: 'GPT' }] : []),
    ...((builtinLoaded && builtinAvailable && builtinLabel)
      ? [{ v: 'builtin', label: builtinLabel }]
      : []),
  ]
  const menuModels = [...builtinModels, ...models]
  // 点开模型菜单时内置行还没出来，当场再问一次后端——挂载那次可能赶在凭证就绪前
  // 401 了，重试窗口也可能没覆盖到；菜单是用户实际看的地方，这里兜底最稳。
  // 内置行已在就不重复问。
  const renderModelRow = (m: { v: string; label: string }) => (
    <button key={m.v} className={m.v === model ? 'on' : ''}
      onClick={() => {
        setModel(m.v)
        setCurrentModel(m.v, profileId, true) // 用户手动选模型：记一笔，迟到的设置回包不得盖掉
        modelChoiceSeqRef.current++
        setMenuOpen(false)
      }}>
      {m.v === model && <I n="check" size={15} sw={2.5} />}{effectiveModelName(m.v, deepThink) || m.label}
      <span style={{ marginLeft: 'auto', display: 'flex', alignItems: 'center', gap: 6 }}>
        <span style={{ opacity: 0.55, fontSize: 12 }}>{m.v === 'gpt' ? '不用填 Key · 默认' : m.v === 'builtin' ? '不用填 Key' : m.label}</span>
      </span>
    </button>
  )
  const toggleMenu = () => {
    if (!menuOpen && !(builtinLoaded && builtinAvailable && builtinLabel)) refreshBuiltin()
    setMenuOpen((v) => !v)
  }
  // 顶栏模型胶囊：显示真正要用的模型名（用户在设置里选的；深度思考开时 OpenAI 显示 o3、Gemini 显示 gemini-2.5-flash）
  // 没填过模型名时回落到供应商名字
  const modelLabel = effectiveModelName(model, deepThink)
    || (menuModels.find((m) => m.v === model)?.label || 'DeepSeek')
  // 右上状态胶囊只在有事要提醒时出现：未填 Key（要去设置里填 Key）。
  // 按当前模型查：DeepSeek 没填 Key 就提醒，智谱填了就不提醒，各算各的。
  // 内置配好时没填 Key 也不提醒——聊天走内置，提醒在顶栏下面那行。
  const statusCap = getAiKey(model) || !builtinLoaded || builtinAvailable
    ? null
    : { t: '未填 Key', cls: 'demo' }

  // 桌面宽屏（1440px 以上）右侧引用栏：放最近一条带核验引用回答的参考课本，
  // 点开定位到原书 PDF 对应页。没有引用时整栏不渲染，不留空面板；
  // 手机/平板上 .ref-rail 不显示，引用仍在回答卡片里（和原来一样）。
  const railMsg = [...msgs].reverse().find((m) => m.role !== 'user' && (m.kbRefs?.length ?? 0) > 0)
  const railRefs = railMsg ? dedupeKbRefs(railMsg.kbRefs || []) : []
  const openRailRef = (r: KbRef) => {
    const pdf = KB_PDF[r.book]
    if (!pdf) return
    const pdfPage = r.page_start > 0 ? r.page_start + pdf.off : 1
    setPdfView({ url: kbPdfUrl(r.book), page: pdfPage, title: r.book, off: pdf.off, bookPage: r.page_start, lastBookPage: pdf.lastBookPage, file: pdf.file })
  }

  return (
    <div className="chat-wrap">
      {/* 桌面端会话栏：1024px 以上常驻左侧（.conv-rail 默认 display:none），手机上仍走左侧抽屉 */}
      <div className="conv-rail">
        <div className="conv-rail-head">
          <span>会话</span>
          <button className="mini-btn" onClick={() => setDrawerOpen(true)}>管理</button>
        </div>
        <button className="btn btn-ghost" style={{ width: '100%' }} onClick={newConv}>
          ＋ 新会话
        </button>
        <div className="conv-rail-list">
          {convs.length === 0 ? (
            <div className="rail-suggest">
              <div className="rail-suggest-label">还没有会话，点一个开始问</div>
              <button className="rail-suggest-item" onClick={() => send('集合的定义是什么')}>集合的定义是什么？</button>
              <button className="rail-suggest-item" onClick={() => send('今日新闻')}>今日新闻</button>
              <button className="rail-suggest-item" onClick={() => send('abandon 是什么意思')}>abandon 是什么意思</button>
            </div>
          ) : null}
          {convs.map((c) => (
            <div key={c.id}
              className={'conv-item' + (c.id === convId ? ' active' : '')}
              onClick={() => openConv(c.id)}>
              <span className="conv-title">{c.title || '新会话'}</span>
              <button className={'conv-star' + (c.favorite ? ' on' : '')} aria-label={c.favorite ? '取消收藏会话' : '收藏会话'}
                onClick={(e) => { e.stopPropagation(); toggleFavConv(c.id, !c.favorite) }}>
                {c.favorite ? '★' : '☆'}
              </button>
            </div>
          ))}
        </div>
      </div>
      {/* chat-main：桌面端右侧聊天列（1024px 以上 flex 列）；手机上 display:contents 不占位，里面元素照旧是 chat-wrap 的子项。
          注意：开口必须在顶栏之前——顶栏要是落在 chat-main 外面，桌面上它会变成 chat-wrap 横排里的一个整列
          （整屏高、内容竖直居中悬在半空），还会把聊天列挤窄。 */}
      <div className="chat-main">
      {/* 顶栏：汉堡 / 模型胶囊 / 状态胶囊 */}
      <div className="chat-topbar" style={{ flexWrap: 'wrap', gap: 4 }}>
        {/* 汉堡只在手机/平板用：桌面会话栏已常驻，顶栏再留一个是冗余（CSS 在 1024px 以上隐藏） */}
        <button className="icon-btn chat-menu-btn" onClick={() => setDrawerOpen(true)} aria-label="会话列表">
          <I n="menu" />
        </button>
        <div className="model-wrap" ref={menuWrapRef}>
          <button className="model-pill" onClick={toggleMenu} aria-label="选择模型">
            {modelLabel}<I n="chev" size={14} />
          </button>
          {menuOpen && (
            <>
              <div style={{ position: 'fixed', inset: 0, zIndex: 49 }} onClick={() => setMenuOpen(false)} />
              <div className="model-menu" style={{ zIndex: 50 }}>
                {/* 菜单分组（2026-12-18 用户拍板）：「内置」GPT+智谱放一起排最前（不用填 Key），
                    「我的模型」自填 Key 的另成一组，下面「功能」是回答时加什么 */}
                {builtinModels.length > 0 && <div className="model-menu-label">内置</div>}
                {builtinModels.map(renderModelRow)}
                {builtinModels.length > 0 && (
                  <div style={{ height: 1, background: 'var(--bd)', margin: '6px 8px' }} />
                )}
                <div className="model-menu-label">我的模型</div>
                {models.map(renderModelRow)}
                <div style={{ height: 1, background: 'var(--bd)', margin: '6px 8px' }} />
                <div className="model-menu-label">功能</div>
                <button className={deepThink ? 'on' : ''}
                  onClick={() => { const v = !deepThink; setDeepThink(v); localStorage.setItem('linverse.deepThink', v ? '1' : '0') }}
                  aria-label="深度思考开关" aria-pressed={deepThink}>
                  <I n="sparkle" size={15} />深度思考
                  <span style={{ marginLeft: 'auto', display: 'flex' }}>{deepThink && <I n="check" size={15} />}</span>
                </button>
                <button className={webSearch && webSearchAvailable ? 'on' : ''}
                  disabled={!webSearchAvailable}
                  title={!webSearchAvailable ? '联网搜索要用智谱 Key 或内置搜索' : undefined}
                  style={!webSearchAvailable ? { opacity: 0.45 } : undefined}
                  onClick={() => {
                    const v = !webSearch; setWebSearch(v); localStorage.setItem('linverse.webSearch', v ? '1' : '0')
                  }}>
                  <I n="search" size={15} />联网搜索
                  <span style={{ marginLeft: 'auto', display: 'flex' }}>{webSearch && webSearchAvailable && <I n="check" size={15} />}{!webSearchAvailable && <span style={{ fontSize: 12, opacity: 0.7 }}>需智谱 Key</span>}</span>
                </button>
                <button className={useKb ? 'on' : ''}
                  onClick={() => {
                    const v = !useKb; setUseKb(v); localStorage.setItem('linverse.useKb', v ? '1' : '0')
                  }}>
                  <I n="book" size={15} />查课本
                  <span style={{ marginLeft: 'auto', display: 'flex' }}>{useKb && <I n="check" size={15} />}</span>
                </button>
              </div>
            </>
          )}
        </div>
        {/* 深度思考也收进模型菜单的功能组了，顶栏只留汉堡和模型胶囊 */}
        {statusCap && <span className={'status-cap ' + statusCap.cls}>{statusCap.t}</span>}
      </div>
      {model === 'gpt' && gptAvailable ? (
        <div style={{ padding: '6px 16px 0', fontSize: 12, color: 'var(--ink2)' }}>
          当前用 GPT 回答，不用填 Key
        </div>
      ) : onBuiltin && (
        <div style={{ padding: '6px 16px 0', fontSize: 12, color: 'var(--ink2)' }}>
          当前用内置{builtinLabel}回答，不用填 Key
        </div>
      )}

      {/* 左侧抽屉：新建会话 + 会话/收藏双标签，默认关闭不闪现 */}
      <div className={'drawer-mask' + (drawerOpen ? ' open' : '')} onClick={() => setDrawerOpen(false)} />
      <aside className={'drawer' + (drawerOpen ? ' open' : '')} aria-hidden={!drawerOpen}>
        <div className="drawer-head">
          <button className="btn btn-ghost" style={{ width: '100%' }} onClick={newConv}>
            ＋ 新会话
          </button>
          <div className="seg" style={{ marginTop: 10 }}>
            <button className={drawerTab === 'conv' ? 'on' : ''} onClick={() => setDrawerTab('conv')}>会话</button>
            <button className={drawerTab === 'fav' ? 'on' : ''} onClick={() => setDrawerTab('fav')}>
              我的收藏{favs.length > 0 ? ` · ${favs.length}` : ''}
            </button>
          </div>
          {drawerTab === 'conv' && convs.length > 0 && (
            <div style={{ marginTop: 10, textAlign: 'right' }}>
              <button className="mini-btn" onClick={() => { setManage(!manage); setSelected(new Set()); setBatchConfirm(false) }}>
                {manage ? '完成' : '管理'}
              </button>
            </div>
          )}
        </div>
        <div className="drawer-list">
          {drawerTab === 'conv' ? (<>
            {manage && (
              <div className="drawer-manage-bar">
                <button className="mini-btn" onClick={() => {
                  setBatchConfirm(false)
                  setSelected(selected.size === convs.length ? new Set() : new Set(convs.map((c) => c.id)))
                }}>
                  {selected.size === convs.length ? '取消全选' : '全选'}
                </button>
                <span style={{ color: 'var(--ink3)', fontSize: 13 }}>已选 {selected.size} 个</span>
                <button className="mini-btn" style={{ color: 'var(--red)' }} disabled={selected.size === 0 || batchBusy} onClick={batchDel}>
                  {batchBusy ? '删除中…' : batchConfirm ? `确认删除 ${selected.size} 个` : '删除所选'}
                </button>
              </div>
            )}
            {convs.length === 0 && <Empty text="还没有会话，开始第一次提问吧" />}
            {convs.map((c) => (
              <div key={c.id} ref={c.id === convId ? activeConvRef : undefined}
                className={'conv-item' + (c.id === convId ? ' active' : '') + (manage && selected.has(c.id) ? ' selected' : '')}
                onClick={() => {
                  if (manage) {
                    setBatchConfirm(false)
                    setSelected((v) => { const n = new Set(v); if (n.has(c.id)) n.delete(c.id); else n.add(c.id); return n })
                  } else openConv(c.id)
                }}>
                {manage && (
                  <input className="conv-check" type="checkbox" checked={selected.has(c.id)} readOnly
                    aria-label={`选择会话 ${c.title || '新会话'}`} />
                )}
                <span className="conv-title">{c.title || '新会话'}</span>
                <button className={'conv-star' + (c.favorite ? ' on' : '')} aria-label={c.favorite ? '取消收藏会话' : '收藏会话'}
                  onClick={(e) => { e.stopPropagation(); toggleFavConv(c.id, !c.favorite) }}>
                  {c.favorite ? '★' : '☆'}
                </button>
                {!manage && (deletingId === c.id
                  ? <button className="mini-btn" style={{ color: 'var(--red)' }}
                      onClick={(e) => { e.stopPropagation(); delConv(c.id) }}>确认删除</button>
                  : <button className="conv-del" aria-label="删除会话"
                      onClick={(e) => { e.stopPropagation(); delConv(c.id) }}><I n="trash" size={18} /></button>)}
              </div>
            ))}
          </>) : (<>
            {favs.length === 0 && <Empty text="还没有收藏，在 AI 回答卡片上点收藏试试" />}
            {favs.map((f) => (
              <div key={f.id} className="fav-card">
                <div className="fav-q" onClick={() => setFavOpenId(favOpenId === f.id ? '' : f.id)}>
                  {renderUserText(f.q)}
                </div>
                {favOpenId === f.id && <div className="fav-a" style={{ WebkitLineClamp: 'unset' }}>{renderRich(f.a)}</div>}
                <div className="fav-foot">
                  <button className="mini-btn" style={{ color: 'var(--red)' }}
                    onClick={() => unFav(f.id)}>取消收藏</button>
                </div>
              </div>
            ))}
          </>)}
        </div>
      </aside>

      {/* 早报 / 汕头看板共用入口横条：两者任一有数据才出现；早报优先，没有早报才显示看板 */}
      {(briefPeek || shantouPeek) && !briefOpen && (
        <button className="brief-strip" onClick={() => (briefPeek ? openPanel('brief') : openPanel('shantou'))}>
          {briefPeek ? (
            <>
              <span className="brief-strip-ic"><I n="flame" size={16} sw={2.5} /></span>
              <span className="brief-strip-t">每日早报 · {briefDay(briefPeek.date)}</span>
              <span className="brief-strip-h">
                {briefPeek.sections.find((s) => s.items.length > 0)?.items[0]?.title || ''}
              </span>
            </>
          ) : shantouPeek ? (
            <>
              <span className="brief-strip-ic"><I n="chart" size={16} sw={2.5} /></span>
              <span className="brief-strip-t">汕头看板 · {briefDay(shantouPeek.date)}</span>
              {/* payload 可能缺失（后端老数据），缺了就只显示标题，不拼出 undefined */}
              <span className="brief-strip-h">
                {shantouPeek.payload?.hero
                  ? `${shantouPeek.payload.hero.condition} ${shantouPeek.payload.hero.temp_c}°C`
                  : ''}
              </span>
            </>
          ) : null}
          <I n="chev" size={16} />
        </button>
      )}

      {/* 聊天区 */}
      <div className="chat-list" ref={listRef} onScroll={onListScroll}>
        {msgs.length === 0 && (
          <div className="chat-welcome">
            {/* 空状态装饰：渐变光球 + 彩色快捷卡，不再大片空白 */}
            <div className="w-orb" aria-hidden><I n="sparkle" size={34} /></div>
            <div className="w-title">随时问问题</div>
            <div className="w-sub">打字问或拍照问，我会按考试的规矩一步步讲</div>
            <div className="w-chips">
              <button className="w-chip c-blue" onClick={() => send('集合的定义是什么')}><span className="w-chip-ic"><I n="book" size={16} /></span>集合的定义是什么</button>
              <button className="w-chip c-violet" onClick={() => send('牛顿第一定律是什么')}><span className="w-chip-ic"><I n="target" size={16} /></span>牛顿第一定律是什么</button>
              <button className="w-chip c-amber" onClick={() => send('demand 的音标是什么')}><span className="w-chip-ic"><I n="dict" size={16} /></span>demand 的音标</button>
              <button className="w-chip c-green" onClick={() => send('《阿房宫赋》讲了什么')}><span className="w-chip-ic"><I n="notebook" size={16} /></span>《阿房宫赋》讲了什么</button>
            </div>
            {unmasteredCount > 0 && (
              <button className="quiz-nudge" onClick={startQuiz} disabled={quizBusy || sending || switching}>
                <I n="target" size={16} sw={1.5} />你有 {unmasteredCount} 道未掌握错题，要让 AI 出题考你吗？
              </button>
            )}
          </div>
        )}
        {msgs.map((m, i) => (
          <div key={`${m.createdAt || ''}:${i}`} className={'msg ' + (m.role === 'user' ? 'user' : '')}>
            {m.role === 'user' ? (
              <div className="user-bubble">
                {m.imageUrl && <img src={imgSrc(m.imageUrl)} alt="题目图片" width={m.imgW} height={m.imgH} />}
                {renderUserText(m.content)}
              </div>
            ) : i === typingFor && typingFor >= 0 ? (
              // 只有正在打字的那条 AI 消息用打字机效果（按下标，不按"最后一条"，避免重播上一条）
              <TypeMsg
                text={m.content}
                question={i > 0 && msgs[i - 1].role === 'user' ? msgs[i - 1].content : ''}
                profileId={profileId}
                onDone={() => setTypingFor(-1)}
                onSkipDone={() => setTypingFor(-1)}
                onToast={setToast}
              />
            ) : i === streamingFor && streamingFor >= 0 ? (
              // 流式输出中：边收词边显示，光标是卡片内的 caret；typing=true 让操作栏
              // 和引用块藏到输出完才浮现，状态文案带经典圆圈转圈
              <AnswerCard
                text={m.content}
                question={i > 0 && msgs[i - 1].role === 'user' ? msgs[i - 1].content : ''}
                profileId={profileId}
                thinkText={streamStatus}
                typing
                showActions={false}
                kbRefs={m.kbRefs}
                kbCandidates={m.kbCandidates}
                citationStatus={m.citationStatus}
                onSkip={noop}
                onToast={setToast}
                onOpenRef={(url, page, title, off, bookPage, lastBookPage, file) => setPdfView({ url, page, title, off, bookPage, lastBookPage, file })}
              />
            ) : (
              <AnswerCard
                text={m.content}
                question={i > 0 && msgs[i - 1].role === 'user' ? msgs[i - 1].content : ''}
                profileId={profileId}
                thinkText={!typing ? [
                  (m as ChatMsg & { webSearched?: boolean }).webSearched ? '已联网搜索' : '',
                  (m as ChatMsg & { kbUsed?: boolean }).kbUsed ? '已查课本' : '',
                  (m as ChatMsg & { fallback?: boolean }).fallback ? '备用模型回答' : '',
                  thinkLabel(m),
                ].filter(Boolean).join(' · ') : ''}
                typing={false}
                kbRefs={m.kbRefs}
                kbCandidates={m.kbCandidates}
                citationStatus={m.citationStatus}
                onSkip={noop}
                onToast={setToast}
                onOpenRef={(url, page, title, off, bookPage, lastBookPage, file) => setPdfView({ url, page, title, off, bookPage, lastBookPage, file })}
              />
            )}
          </div>
        ))}
        {sending && streamingFor < 0 && (<div className="spin-slot"><Spin /></div>)}
      </div>

      {/* 底部输入区：蓝色圆形拍照键 + 输入框 + 蓝色圆形发送键 */}
      <div className="math-wrap" style={{ display: mathOpen ? 'block' : 'none', padding: '0 14px 8px' }}>
        <MathKeyboard
          onInsert={(s, c) => insertIntoTextarea(inputRef.current, input, setInput, s, c)}
          onBackspace={() => deleteBackward(inputRef.current, input, setInput)}
          onClose={() => setMathOpen(false)} />
      </div>
      <div className="composer">
        <input ref={fileRef} type="file" accept="image/*"
          style={{ display: 'none' }} onChange={(e) => onPickImage(e.target.files?.[0])} />
        <button className="cam-btn" onClick={() => fileRef.current?.click()} aria-label="拍照提问" disabled={uploading}>
          {uploading ? <Spin /> : <I n="camera" size={24} />}
        </button>
        {uploading && uploadPreview && (
          <div className="photo-preview photo-uploading">
            <img src={uploadPreview} alt="正在上传" />
            <div className="photo-uploading-mask"><Spin /><span>上传中…</span></div>
          </div>
        )}
        {imgUrl && (
          <div className="photo-preview">
            <img src={imgSrc(imgUrl)} alt="待发送" />
            <button onClick={() => setImgUrl('')} aria-label="移除图片">×</button>
          </div>
        )}
        <div className="composer-box">
          <button className={'math-toggle' + (mathOpen ? ' on' : '')}
            onClick={() => setMathOpen(!mathOpen)} aria-label="数学符号盘" aria-pressed={mathOpen}>
            ∑
          </button>
          <textarea ref={inputRef} className="chat-input" rows={1} value={input}
            placeholder="随时问问题"
            readOnly={sending || switching}
            style={sending ? { opacity: 0.6 } : undefined}
            onChange={(e) => setInput(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send() } }} />
          <button className="send-btn" onClick={() => send()}
            disabled={sending || switching || uploading || (!input.trim() && !imgUrl)} aria-label="发送">
            <I n="send" size={18} />
          </button>
        </div>
      </div>
      {/* 早报 / 汕头看板子页：覆盖层盖住聊天区，返回回到对话（聊天状态不卸载） */}
      {briefVisited && (
        <div className="brief-overlay" style={{ display: briefOpen ? 'flex' : 'none' }}>
          <div className="brief-nav">
            <button className="icon-btn" onClick={() => setBriefOpen(false)} aria-label="返回">
              <I n="back" size={20} />
            </button>
            {/* 分段切换：复用抽屉的 .seg 样式；对应数据为 null 就不显示那一段 */}
            <div className="seg" style={{ flex: 1, justifyContent: 'center' }}>
              {briefPeek && (
                <button className={overlayTab === 'brief' ? 'on' : ''} onClick={() => setOverlayTab('brief')}>早报</button>
              )}
              {shantouPeek && (
                <button className={overlayTab === 'shantou' ? 'on' : ''} onClick={() => setOverlayTab('shantou')}>汕头看板</button>
              )}
            </div>
            <span className="brief-nav-sp" />
          </div>
          {/* 两个页同时挂载、用 display 显隐，不条件卸载，保持各自滚动/展开状态 */}
          <div className="brief-scroll">
            <div style={{ display: overlayTab === 'brief' ? 'block' : 'none' }}>
              <Briefing active={briefOpen && overlayTab === 'brief'} />
            </div>
            <div style={{ display: overlayTab === 'shantou' ? 'block' : 'none' }}>
              <Shantou active={briefOpen && overlayTab === 'shantou'} />
            </div>
          </div>
        </div>
      )}
      </div>{/* chat-main 结束：早报覆盖层在 chat-main 里，桌面只盖聊天列、手机上仍盖全屏 */}
      {/* 右侧引用栏：只在 1440px 以上显示（CSS 控制），无引用时不渲染 */}
      {railRefs.length > 0 && (
        <aside className="ref-rail">
          <div className="ref-rail-title"><I n="book" size={14} />参考课本</div>
          <div className="ref-rail-list">
            {railRefs.map((r, i) => (
              <button key={i} className="ans-ref" onClick={() => openRailRef(r)} disabled={!KB_PDF[r.book]}>
                <span className="ans-ref-text">
                  <span className="ans-ref-book">{r.book}</span>
                  <span className="ans-ref-loc">{[r.chapter, r.section].filter(Boolean).join(' · ')}{r.page_start > 0 ? ` · 第${r.page_start}${r.page_end > r.page_start ? `–${r.page_end}` : ''}页` : ' · 前言'}</span>
                </span>
                {!KB_PDF[r.book] && <span className="ans-ref-nopdf">暂无 PDF</span>}
              </button>
            ))}
          </div>
        </aside>
      )}
      <Toast msg={toastMsg} tkey={toastKey} />
      {cropSrc && (
        <Cropper src={cropSrc} onDone={onCropDone} onCancel={onCropCancel} />
      )}
      {/* 原书 PDF 浮层：应用内全屏打开，顶部有关闭 × 回聊天；pdf.js 把指定页渲染成
          贴合手机屏宽的图片，带上一页/下一页（iframe 与新标签两条路都已证实不行） */}
      {pdfView && (
        <div className="pdf-overlay">
          <div className="pdf-nav">
            <button className="icon-btn" onClick={() => setPdfView(null)} aria-label="关闭">
              <I n="x" size={20} />
            </button>
            <span className="pdf-title">{pdfView.title}</span>
            <span className="brief-nav-sp" />
          </div>
          <PdfViewer url={pdfView.url} page={pdfView.page} title={pdfView.title} off={pdfView.off} bookPage={pdfView.bookPage} lastBookPage={pdfView.lastBookPage} file={pdfView.file} />
        </div>
      )}
    </div>
  )
}
