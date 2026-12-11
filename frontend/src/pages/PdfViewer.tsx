// 原书 PDF 阅读器（应用内）：用 pdf.js 把指定页渲染成 canvas，
// 宽度贴合手机屏幕（不再走浏览器自带 PDF 阅读器——
// 它在 iframe 里不认 #page= 跳页、也不做宽度适配，
// 在新标签里又没有明显退出键）。
// 页码是 PDF 实际页码（书页码 + 每本书的偏移），由调用方算好传进来；
// 分页器显示双口径（第五轮 GPT C4 修订版）：书页只在确认有映射的范围内显示，
// 其余只显示准确的 PDF 页——反对“共263页”（270−7 只是偏移后的数量，
// 不是印刷总数，末尾有后记/空白页/封底）。
import { useEffect, useRef, useState } from 'react'
import * as pdfjsLib from 'pdfjs-dist'
import workerUrl from 'pdfjs-dist/build/pdf.worker.min.mjs?url'
import { downloadKbPdf, kbPdfHeaders } from '@api'

pdfjsLib.GlobalWorkerOptions.workerSrc = workerUrl

export default function PdfViewer({ url, page, title, off, bookPage, lastBookPage, file }: {
  url: string; page: number; title: string; file?: string;
  // off：书页→PDF 页偏移；bookPage：本次点开的引用书页码（<=0 为前言引用）；
  // lastBookPage：该书最后有印刷页码的书页（未填时尾页不设上限，见 pageLabel 注释）。
  off: number; bookPage: number; lastBookPage?: number
}) {
  const wrapRef = useRef<HTMLDivElement>(null)
  const canvasRef = useRef<HTMLCanvasElement>(null)
  // 渲染竞争防护（GPT 评审 blocker）：快速翻页时旧渲染必须取消，否则旧页会盖掉新页、
  // 同一 canvas 并发渲染会报错。用序号丢弃过期的 getPage 结果。
  const renderTaskRef = useRef<pdfjsLib.RenderTask | null>(null)
  const seqRef = useRef(0)
  const [doc, setDoc] = useState<pdfjsLib.PDFDocumentProxy | null>(null)
  const [pageNum, setPageNum] = useState(page)
  const [numPages, setNumPages] = useState(0)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')

  // 打开一本书就重载一次；page 换书时回到调用方给的页
  useEffect(() => {
    let cancelled = false
    setLoading(true); setError(''); setDoc(null); setNumPages(0)
    setPageNum(page)
    pdfjsLib.getDocument({ url, httpHeaders: kbPdfHeaders(), withCredentials: true }).promise.then(
      (d) => { if (!cancelled) { setDoc(d); setNumPages(d.numPages); setLoading(false) } },
      (e) => { if (!cancelled) { setError('课本打不开：' + (e?.message || '加载失败')); setLoading(false) } },
    )
    return () => { cancelled = true }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [url])

  // 目标页同步（第五轮 GPT C4）：组件保持挂载时，调用方换目标页要同步跟上；
  // 加载 effect 仍只认 [url]，不因换目标页重载整本 PDF；不优先用 key 强制重建。
  // （诊断原文“关闭后重开必然停旧页”是错的：关闭会 setPdfView(null) 卸载组件，
  // 重开按 useState(page) 初始化；真正缺的是挂载期间对 page 属性变化的同步。）
  useEffect(() => { setPageNum(page) }, [url, page]) // eslint-disable-line react-hooks/exhaustive-deps

  // 双口径页码（第五轮 GPT C4 修订版）：
  // 书页只在确认有映射的范围内显示（off < PDF页 <= off + lastBookPage）；
  // 前 7 页不能全叫“前言”：统一显示“书前部分”，仅从前言引用点开的那一页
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

  // 当前页渲染：宽度贴合容器（手机屏），高度按比例来；页码越界就夹到有效范围。
  // 清晰度关键：必须按设备像素比渲染——canvas 只画 CSS 像素再由屏幕放大显示就是模糊；
  // 按 dpr 渲染（设备像素），CSS 尺寸不变，字就锐了。dpr 是运行时读的，
  // iPhone 3 倍、安卓 2/2.5/3 倍、桌面 1 倍都自适应，不写死某一台机器。
  // GPT 评审修正：canvas 用 ceil 取整；CSS 宽直接用容器宽（不取整）、高用 auto，
  // 免得容器变窄时固定高度把图拉变形。
  useEffect(() => {
    if (!doc || !canvasRef.current || !wrapRef.current) return
    const target = Math.min(Math.max(1, pageNum), doc.numPages)
    if (target !== pageNum) { setPageNum(target); return }
    const seq = ++seqRef.current
    // 先取消上一轮还没画完的渲染，避免旧页盖新页
    if (renderTaskRef.current) {
      try { renderTaskRef.current.cancel() } catch { /* 已结束的任务取消会抛错，忽略 */ }
      renderTaskRef.current = null
    }
    let cancelled = false
    doc.getPage(target).then((p) => {
      if (cancelled || seq !== seqRef.current || !canvasRef.current || !wrapRef.current) return
      const base = p.getViewport({ scale: 1 })
      const cssW = wrapRef.current.clientWidth || 360
      const dpr = Math.min(window.devicePixelRatio || 1, 3)
      const vp = p.getViewport({ scale: (cssW / base.width) * dpr })
      const canvas = canvasRef.current
      canvas.width = Math.ceil(vp.width)
      canvas.height = Math.ceil(vp.height)
      canvas.style.width = cssW + 'px'
      canvas.style.height = 'auto'
      // pdfjs-dist v6 的 render 要直接给 canvas 元素（不再只给 canvasContext）
      const task = p.render({ canvas, viewport: vp })
      renderTaskRef.current = task
      task.promise.catch(() => { /* 取消不算错误，静默 */ })
    })
    return () => {
      cancelled = true
      if (renderTaskRef.current) {
        try { renderTaskRef.current.cancel() } catch { /* 忽略 */ }
        renderTaskRef.current = null
      }
    }
  }, [doc, pageNum])

  return (
    <div className="pdf-body" ref={wrapRef}>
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
      {!loading && !error && (
        <>
          <canvas ref={canvasRef} className="pdf-canvas" />
          <div className="pdf-pager">
            <button className="mini-btn" disabled={pageNum <= 1} onClick={() => setPageNum((n) => n - 1)}>上一页</button>
            <span className="pdf-pageno">{pageLabel}</span>
            <button className="mini-btn" disabled={pageNum >= numPages} onClick={() => setPageNum((n) => n + 1)}>下一页</button>
          </div>
        </>
      )}
      <span style={{ display: 'none' }}>{title}</span>
    </div>
  )
}
