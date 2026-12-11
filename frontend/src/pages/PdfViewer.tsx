// 原书 PDF 阅读器（应用内）：pdf.js 连续滚动渲染，像正常 PDF 阅读器一样
// 上下滑动连着看多页，不再一页一页点上一页/下一页（2026-12-11 用户反馈）。
// 虚拟化：整本书只铺等高的页面占位框，只把可见区及前后各 1 页渲染成
// canvas，滑远的页取消渲染并释放画布，避免 143 页全渲染爆内存。
// 宽度贴合容器（手机屏宽，桌面封顶 860px 居中），清晰度按设备像素比
// 渲染（dpr 运行时读、封顶 3，iPhone/安卓/桌面自适应，不写死机器）。
// 页码是 PDF 实际页码（书页码 + 每本书的偏移），由调用方算好传进来；
// 引用卡打开定位到引用页，Kb 页在线查阅从第一页开始；
// 分页器显示双口径（第五轮 GPT C4 修订版）：书页只在确认有映射的范围内显示，
// 其余只显示准确的 PDF 页——反对“共263页”（270−7 只是偏移后的数量，
// 不是印刷总数，末尾有后记/空白页/封底）。
// 底部页码可点：输入 PDF 页序数字直接跳转；滚动时页码跟随当前页。
// 右侧快速滑动手柄（2026-12-11 用户反馈：连续滚动翻远处还是慢）：按住
// 上下拖整本书按比例快速滚动，拖动时旁边冒页码气泡；手柄位置由滚动
// 位置同步驱动，跳页/引用定位/上一页下一页时自动跟随。
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import * as pdfjsLib from 'pdfjs-dist'
import workerUrl from 'pdfjs-dist/build/pdf.worker.min.mjs?url'
import { downloadKbPdf, kbPdfHeaders } from '@api'

pdfjsLib.GlobalWorkerOptions.workerSrc = workerUrl

const PAGE_GAP = 8 // 页与页之间的间隔（CSS px）
const PAD_Y = 8 // 滚动区上下留白
const MAX_PAGE_W = 860 // 桌面宽屏时单页宽度封顶，免得一页占满整屏
const RENDER_MARGIN = 1 // 可见区前后各多渲染 1 页：再多会抢渲染资源，目标页反而慢
const THUMB_H = 56 // 快速滑动手柄高度（触摸目标 ≥44px，56 更容易按住）

// 单页画布：进入渲染窗口才挂载，离开窗口卸载并释放画布内存。
function PdfPage({ doc, pageNum, cssW, onAspect }: {
  doc: pdfjsLib.PDFDocumentProxy; pageNum: number; cssW: number;
  onAspect: (pageNum: number, aspect: number) => void
}) {
  const canvasRef = useRef<HTMLCanvasElement>(null)
  const [done, setDone] = useState(false) // 画完才露面，之前显示“第 N 页”占位，免白屏
  useEffect(() => {
    let cancelled = false
    let task: pdfjsLib.RenderTask | null = null
    doc.getPage(pageNum).then((p) => {
      if (cancelled || !canvasRef.current) return
      const base = p.getViewport({ scale: 1 })
      onAspect(pageNum, base.width / base.height)
      const dpr = Math.min(window.devicePixelRatio || 1, 3)
      const vp = p.getViewport({ scale: (cssW / base.width) * dpr })
      const canvas = canvasRef.current
      canvas.width = Math.ceil(vp.width)
      canvas.height = Math.ceil(vp.height)
      // pdfjs-dist v6 的 render 要直接给 canvas 元素（不再只给 canvasContext）
      task = p.render({ canvas, viewport: vp })
      task.promise.then(
        () => { if (!cancelled) setDone(true) },
        () => { /* 取消不算错误，静默 */ },
      )
    }).catch(() => { /* 单页取不到就留占位，不拖垮整本 */ })
    return () => {
      cancelled = true
      if (task) { try { task.cancel() } catch { /* 已结束的任务取消会抛错，忽略 */ } }
      // 释放画布位图内存：远离可见区的页不占着几 MB 不放
      if (canvasRef.current) { canvasRef.current.width = 0; canvasRef.current.height = 0 }
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [doc, pageNum, cssW])
  return <canvas ref={canvasRef} className="pdf-canvas" style={{ opacity: done ? 1 : 0 }} />
}

export default function PdfViewer({ url, page, title, off, bookPage, lastBookPage, file }: {
  url: string; page: number; title: string; file?: string;
  // off：书页→PDF 页偏移；bookPage：本次点开的引用书页码（<=0 为前言引用）；
  // lastBookPage：该书最后有印刷页码的书页（未填时尾页不设上限，见 pageLabel 注释）。
  off: number; bookPage: number; lastBookPage?: number
}) {
  const scrollRef = useRef<HTMLDivElement>(null)
  const wrapRef = useRef<HTMLDivElement>(null) // 滚动区外框：手柄绝对定位的参照
  const thumbRef = useRef<HTMLDivElement>(null) // 快速滑动手柄（位置直接写 transform，不走 state 免卡）
  const [doc, setDoc] = useState<pdfjsLib.PDFDocumentProxy | null>(null)
  const [numPages, setNumPages] = useState(0)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')
  const [pageNum, setPageNum] = useState(page) // 当前页（滚动跟随）
  const [cssW, setCssW] = useState(0) // 单页 CSS 宽（容器宽封顶后）
  const [defaultAspect, setDefaultAspect] = useState(0.707) // 先按 A4 比例占位，拿到真页后修正
  const [aspects, setAspects] = useState<Record<number, number>>({}) // 个别页比例不同时逐页修正
  const [range, setRange] = useState<[number, number]>([1, 1]) // 渲染窗口 [起, 止]
  const [positioned, setPositioned] = useState(false) // 已滚到打开目标页（之前藏起来免闪第一页）
  const [editing, setEditing] = useState(false) // 页码输入中
  const [jumpText, setJumpText] = useState('')
  const [dragging, setDragging] = useState(false) // 快速滑动拖动中（手柄变实＋页码气泡）
  const dragRef = useRef<{ pointerId: number; grabDy: number } | null>(null)
  const rafRef = useRef(0)
  const anchorRef = useRef<{ page: number; frac: number }>({ page, frac: 0 }) // 宽度变化时恢复位置用
  const targetRef = useRef(page) // 打开/换目标页时要滚到的页

  // 打开一本书就重载一次
  useEffect(() => {
    let cancelled = false
    setLoading(true); setError(''); setDoc(null); setNumPages(0)
    setAspects({}); setPositioned(false); setEditing(false)
    targetRef.current = page
    setPageNum(page)
    anchorRef.current = { page, frac: 0 }
    pdfjsLib.getDocument({ url, httpHeaders: kbPdfHeaders(), withCredentials: true }).promise.then(
      async (d) => {
        if (cancelled) return
        // 先拿目标页的真实比例，占位高度从一开始就准，定位不跳
        try {
          const p = await d.getPage(Math.min(Math.max(1, page), d.numPages))
          const vp = p.getViewport({ scale: 1 })
          if (!cancelled) setDefaultAspect(vp.width / vp.height)
        } catch { /* 拿不到就用默认比例，渲染时逐页修正 */ }
        if (cancelled) return
        setDoc(d); setNumPages(d.numPages); setLoading(false)
      },
      (e) => { if (!cancelled) { setError('课本打不开：' + (e?.message || '加载失败')); setLoading(false) } },
    )
    return () => { cancelled = true }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [url])

  // 挂载期间调用方换目标页（引用卡连点）：滚到新目标页，不重载整本
  useEffect(() => {
    if (targetRef.current === page) return
    targetRef.current = page
    if (doc && positioned) scrollToPage(page)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [page])

  // 量容器宽：单页宽 = 容器宽（封顶 MAX_PAGE_W）。旋转/改窗口时跟随，
  // 并按锚点页恢复滚动位置，免得宽度一变页就漂走。
  useLayoutEffect(() => {
    const el = scrollRef.current
    if (!el) return
    const measure = () => {
      const w = Math.min(el.clientWidth || 360, MAX_PAGE_W)
      setCssW((prev) => (Math.abs(prev - w) > 0.5 ? w : prev))
    }
    measure()
    const ro = new ResizeObserver(measure)
    ro.observe(el)
    return () => ro.disconnect()
  }, [loading, error])

  // 每页高度与顶部位置（占位框等高，滚动数学全靠这张表）
  const layout = useMemo(() => {
    const heights: number[] = []
    const tops: number[] = []
    let y = PAD_Y
    for (let i = 1; i <= numPages; i++) {
      const h = cssW > 0 ? cssW / (aspects[i] || defaultAspect) : 0
      heights.push(h); tops.push(y)
      y += h + PAGE_GAP
    }
    return { heights, tops, total: numPages ? y - PAGE_GAP + PAD_Y : 0 }
  }, [numPages, cssW, aspects, defaultAspect])
  const layoutRef = useRef(layout)
  layoutRef.current = layout

  const clampPage = useCallback(
    (n: number) => Math.min(Math.max(1, Math.round(n) || 1), Math.max(1, numPages)),
    [numPages],
  )

  const scrollToPage = useCallback((n: number) => {
    const el = scrollRef.current
    if (!el || !numPages) return
    const target = clampPage(n)
    el.scrollTop = layoutRef.current.tops[target - 1] ?? 0
    setPageNum(target)
    anchorRef.current = { page: target, frac: 0 }
    // 立刻同步渲染窗口，目标页马上开始渲染，不等 scroll 事件
    requestAnimationFrame(() => syncRef.current())
  }, [clampPage, numPages])

  // 手柄位置 = 滚动比例 × 可移动距离。直接写 transform 不走 React state：
  // 滚动/拖动每帧都更新，走 state 会整页重渲染导致跟手卡顿。
  const updateThumb = useCallback(() => {
    const el = scrollRef.current, thumb = thumbRef.current, wrap = wrapRef.current
    if (!el || !thumb || !wrap) return
    const max = el.scrollHeight - el.clientHeight
    const frac = max > 0 ? Math.min(1, Math.max(0, el.scrollTop / max)) : 0
    const travel = Math.max(0, wrap.clientHeight - THUMB_H)
    thumb.style.transform = `translateY(${frac * travel}px)`
  }, [])

  // 滚动跟随：算当前页（视口中线所在页）与渲染窗口（可见区 ± RENDER_MARGIN）
  const syncFromScroll = useCallback(() => {
    updateThumb()
    const el = scrollRef.current
    if (!el || !numPages) return
    const { heights, tops } = layoutRef.current
    const viewTop = el.scrollTop
    const viewBottom = viewTop + el.clientHeight
    const mid = viewTop + el.clientHeight / 2
    let first = numPages, last = 1, current = 1
    for (let i = 1; i <= numPages; i++) {
      const top = tops[i - 1], bottom = top + heights[i - 1]
      if (bottom > viewTop && top < viewBottom) {
        if (i < first) first = i
        if (i > last) last = i
      }
      if (top <= mid) current = i
    }
    if (first > last) { first = current; last = current }
    const nextRange: [number, number] = [
      Math.max(1, first - RENDER_MARGIN),
      Math.min(numPages, last + RENDER_MARGIN),
    ]
    setRange((prev) => (prev[0] === nextRange[0] && prev[1] === nextRange[1] ? prev : nextRange))
    setPageNum((prev) => (prev === current ? prev : current))
    const h = heights[current - 1] || 1
    anchorRef.current = { page: current, frac: Math.min(1, Math.max(0, (mid - tops[current - 1]) / h)) }
  }, [numPages, updateThumb])

  const syncRef = useRef(syncFromScroll)
  syncRef.current = syncFromScroll

  const onScroll = useCallback(() => {
    if (rafRef.current) return
    rafRef.current = requestAnimationFrame(() => { rafRef.current = 0; syncFromScroll() })
  }, [syncFromScroll])
  useEffect(() => () => { if (rafRef.current) cancelAnimationFrame(rafRef.current) }, [])

  // 文档与宽度都就绪后，先滚到打开目标页再露面（引用卡定位不闪第一页）
  useLayoutEffect(() => {
    if (!doc || !numPages || cssW <= 0 || positioned) return
    scrollToPage(targetRef.current)
    syncFromScroll()
    setPositioned(true)
  }, [doc, numPages, cssW, positioned, scrollToPage, syncFromScroll])

  // 手柄在 positioned 后才挂载，挂载当帧按当前滚动位置摆好（引用定位打开
  // 时手柄直接在对应比例处，不从顶部闪过去）
  useLayoutEffect(() => { if (positioned) updateThumb() }, [positioned, updateThumb])

  // 宽度变化（旋转屏幕等）：按锚点恢复到同一页同一位置
  const prevCssWRef = useRef(0)
  useLayoutEffect(() => {
    if (!positioned || cssW <= 0) { prevCssWRef.current = cssW; return }
    if (prevCssWRef.current && Math.abs(prevCssWRef.current - cssW) > 0.5) {
      const el = scrollRef.current
      const { page: ap, frac } = anchorRef.current
      const { heights, tops } = layoutRef.current
      if (el && tops[ap - 1] !== undefined) {
        el.scrollTop = tops[ap - 1] + frac * (heights[ap - 1] || 0) - el.clientHeight / 2
        syncFromScroll()
      }
    }
    prevCssWRef.current = cssW
  }, [cssW, positioned, syncFromScroll])

  // 个别页比例与默认不同：修正占位高度；修正页在视口上方时同步补偿滚动，
  // 免得内容跳动（课本各页同尺寸是常态，这只是兜底）。
  const onAspect = useCallback((n: number, aspect: number) => {
    setAspects((prev) => {
      const cur = prev[n] || defaultAspect
      if (Math.abs(cur - aspect) / aspect < 0.005) return prev
      const el = scrollRef.current
      if (el && cssW > 0) {
        const delta = cssW / aspect - cssW / cur
        const top = layoutRef.current.tops[n - 1] ?? 0
        if (top + cssW / cur <= el.scrollTop) el.scrollTop += delta
      }
      return { ...prev, [n]: aspect }
    })
  }, [cssW, defaultAspect])

  // 快速滑动拖动：Pointer Events 一套同时管触摸与鼠标；按下时记手指在
  // 手柄内的偏移，拖动时手柄顶部位置按比例映射成 scrollTop，整本书
  // 跟着快速滚动，渲染仍走虚拟化（快速拖过时占位页正常显示）。
  const onThumbDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (e.pointerType === 'mouse' && e.button !== 0) return
    const thumb = thumbRef.current
    if (!thumb) return
    e.preventDefault()
    thumb.setPointerCapture(e.pointerId)
    dragRef.current = { pointerId: e.pointerId, grabDy: e.clientY - thumb.getBoundingClientRect().top }
    setDragging(true)
  }
  const onThumbMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const drag = dragRef.current, el = scrollRef.current, wrap = wrapRef.current
    if (!drag || drag.pointerId !== e.pointerId || !el || !wrap) return
    const travel = Math.max(1, wrap.clientHeight - THUMB_H)
    const handleTop = e.clientY - drag.grabDy - wrap.getBoundingClientRect().top
    const frac = Math.min(1, Math.max(0, handleTop / travel))
    el.scrollTop = frac * Math.max(0, el.scrollHeight - el.clientHeight)
    // 立刻同步当前页/渲染窗口/手柄，页码气泡跟手不延迟（不等 scroll 事件）
    syncFromScroll()
  }
  const onThumbUp = (e: React.PointerEvent<HTMLDivElement>) => {
    if (dragRef.current?.pointerId !== e.pointerId) return
    dragRef.current = null
    setDragging(false)
  }

  // 双口径页码（第五轮 GPT C4 修订版）：
  // 书页只在确认有映射的范围内显示（off < PDF页 <= off + lastBookPage）；
  // 前几页不能全叫“前言”：统一显示“书前部分”，仅从前言引用点开的那一页
  // （bookPage <= 0，PDF 第 1 页）显示“前言”；后记/空白页/封底等未编号页
  // 只显示 PDF 页，不机械减偏移。lastBookPage 未填时尾页不设上限（新书填表前
  // 的过渡行为，见 Kb.tsx 的 lastBookPage 注释）。
  const pageLabel = (() => {
    const pdfPart = `PDF第${pageNum}/${numPages}页`
    if (pageNum > off) {
      if (lastBookPage !== undefined && pageNum - off > lastBookPage) return pdfPart
      return `书页第${pageNum - off}页（${pdfPart}）`
    }
    if (bookPage <= 0 && pageNum === page) return `前言（${pdfPart}）`
    return `书前部分（${pdfPart}）`
  })()

  const submitJump = () => {
    const n = parseInt(jumpText, 10)
    setEditing(false)
    if (Number.isFinite(n)) scrollToPage(n)
  }

  return (
    <div className="pdf-body">
      {loading && <div className="pdf-status">正在打开课本…</div>}
      {error && (
        <div className="pdf-status">
          <div>{error}</div>
          <button
            className="mini-btn"
            onClick={() => { if (file) downloadKbPdf(title, file).catch(() => setError('课本打不开：下载也失败了，请稍后重试')) }}
          >
            下载原书 PDF
          </button>
        </div>
      )}
      {!loading && !error && doc && (
        <>
          <div className="pdf-scroll-wrap" ref={wrapRef}>
          <div
            className="pdf-scroll"
            ref={scrollRef}
            onScroll={onScroll}
            style={{ visibility: positioned ? 'visible' : 'hidden' }}
          >
            <div className="pdf-pages" style={{ height: layout.total }}>
              {Array.from({ length: numPages }, (_, i) => i + 1).map((n) => (
                <div
                  key={n}
                  className="pdf-page-slot"
                  style={{
                    top: layout.tops[n - 1],
                    width: cssW,
                    height: layout.heights[n - 1],
                  }}
                >
                  <span className="pdf-page-loading">第 {n} 页</span>
                  {positioned && n >= range[0] && n <= range[1] && (
                    <PdfPage doc={doc} pageNum={n} cssW={cssW} onAspect={onAspect} />
                  )}
                </div>
              ))}
            </div>
          </div>
          {positioned && numPages > 1 && (
            <div
              ref={thumbRef}
              className={'pdf-thumb' + (dragging ? ' dragging' : '')}
              role="slider"
              aria-label="快速滑动"
              aria-valuemin={1}
              aria-valuemax={numPages}
              aria-valuenow={pageNum}
              onPointerDown={onThumbDown}
              onPointerMove={onThumbMove}
              onPointerUp={onThumbUp}
              onPointerCancel={onThumbUp}
            >
              {dragging && <span className="pdf-thumb-bubble">{pageLabel}</span>}
              <svg width="16" height="26" viewBox="0 0 16 26" fill="none" aria-hidden="true">
                <path d="M3 8 L8 3 L13 8" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" />
                <path d="M3 18 L8 23 L13 18" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" />
              </svg>
            </div>
          )}
          </div>
          <div className="pdf-pager">
            <button className="mini-btn" disabled={pageNum <= 1} onClick={() => scrollToPage(pageNum - 1)}>上一页</button>
            {editing ? (
              <span className="pdf-jump">
                <input
                  className="pdf-jump-input"
                  type="number"
                  inputMode="numeric"
                  min={1}
                  max={numPages}
                  value={jumpText}
                  autoFocus
                  onFocus={(e) => e.target.select()}
                  onChange={(e) => setJumpText(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter') submitJump()
                    if (e.key === 'Escape') setEditing(false)
                  }}
                  aria-label="输入 PDF 页码跳转"
                />
                <span className="pdf-pageno">/ {numPages}</span>
                <button className="mini-btn" onClick={submitJump}>跳转</button>
                <button className="mini-btn" onClick={() => setEditing(false)}>取消</button>
              </span>
            ) : (
              <button
                className="pdf-pageno pdf-pageno-btn"
                onClick={() => { setJumpText(String(pageNum)); setEditing(true) }}
                aria-label="点击输入页码跳转"
              >
                {pageLabel}
              </button>
            )}
            <button className="mini-btn" disabled={pageNum >= numPages} onClick={() => scrollToPage(pageNum + 1)}>下一页</button>
          </div>
        </>
      )}
      <span style={{ display: 'none' }}>{title}</span>
    </div>
  )
}
