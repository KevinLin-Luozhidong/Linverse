import { useEffect, useRef, useState } from 'react'
import { I, Toast, Spin, Empty, useToast } from '../components'
import { kbBooks, kbDeleteBook, kbBookChunks, kbPdfUrl, downloadKbPdf, type KbBook, type KbChunk } from '@api'
import PdfViewer from './PdfViewer'

// 原书 PDF：存 Supabase 私有 bucket kb-pdfs，浏览器统一走本站 /api/kb/pdf 代理
// （大陆访问跟网站走同一入口，不直连 supabase.co）。书名键与 kb_chunks.book 逐字一致；
// 后端 backend/src/kbPdfs.js 有同一份白名单，测试会逐本比对两边。
// off 是"书页码 → PDF 页码"的偏移（2026-12-11 逐本 pdftotext 页脚投票核对，前言记 0）：
// 引用行点开 PDF 要跳对页，书第 p 页 = PDF 第 p+off 页；前言（p<=0）跳 PDF 第 1 页。
// lastBookPage 是该书最后有印刷页码的书页（逐本尾页核对；化学选修1 尾部页脚偏移
// 不恒定，正文口径取 off=5、lastBookPage=127）：
// 尾页的后记/空白页/封底没有书页码，查看器据此不机械减偏移（第五轮 GPT C4）。
// 新书入库时先用 pdftotext 核对偏移与尾页，再同步改后端白名单。
export const KB_PDF: Record<string, { file: string; size: string; off: number; lastBookPage?: number }> = {
  '人教A版高中数学必修第一册': { file: 'math-b1.pdf', size: '26.1MB', off: 7, lastBookPage: 259 },
  '人教A版高中数学必修第二册': { file: 'math-b2.pdf', size: '13.0MB', off: 7, lastBookPage: 270 },
  '人教版高中物理必修第一册': { file: 'phys-b1.pdf', size: '16.3MB', off: 5, lastBookPage: 127 },
  '人教版高中物理必修第二册': { file: 'phys-b2.pdf', size: '16.3MB', off: 5, lastBookPage: 107 },
  '人教版高中物理必修第三册': { file: 'phys-b3.pdf', size: '21.6MB', off: 5, lastBookPage: 137 },
  '人教版高中化学必修第一册': { file: 'chem-b1.pdf', size: '14.7MB', off: 5, lastBookPage: 129 },
  '人教版高中化学必修第二册': { file: 'chem-b2.pdf', size: '20.2MB', off: 5, lastBookPage: 129 },
  '人教版高中生物学必修1 分子与细胞': { file: 'bio-b1.pdf', size: '19.8MB', off: 9, lastBookPage: 131 },
  '人教版高中生物学必修2 遗传与进化': { file: 'bio-b2.pdf', size: '28.8MB', off: 9, lastBookPage: 126 },
  '人教版高中英语必修第一册': { file: 'eng-b1.pdf', size: '14.7MB', off: 7, lastBookPage: 126 },
  '人教版高中英语必修第二册': { file: 'eng-b2.pdf', size: '14.3MB', off: 7, lastBookPage: 115 },
  '人教版高中英语必修第三册': { file: 'eng-b3.pdf', size: '14.2MB', off: 7, lastBookPage: 118 },
  '人教版高中语文必修上册': { file: 'chin-b-shang.pdf', size: '6.4MB', off: 7, lastBookPage: 143 },
  '人教版高中语文必修下册': { file: 'chin-b-xia.pdf', size: '6.7MB', off: 7, lastBookPage: 158 },
  '人教版高中语文选择性必修上册': { file: 'chin-x-shang.pdf', size: '6.0MB', off: 5, lastBookPage: 107 },
  '人教版高中语文选择性必修中册': { file: 'chin-x-zhong.pdf', size: '7.5MB', off: 5, lastBookPage: 130 },
  '人教版高中语文选择性必修下册': { file: 'chin-x-xia.pdf', size: '5.2MB', off: 5, lastBookPage: 114 },
  '人教A版高中数学选择性必修第一册': { file: 'math-x1.pdf', size: '16.3MB', off: 5, lastBookPage: 147 },
  '人教A版高中数学选择性必修第二册': { file: 'math-x2.pdf', size: '13.2MB', off: 5, lastBookPage: 105 },
  '人教A版高中数学选择性必修第三册': { file: 'math-x3.pdf', size: '9.4MB', off: 5, lastBookPage: 147 },
  '人教版高中英语选择性必修第一册': { file: 'eng-x1.pdf', size: '12.8MB', off: 7, lastBookPage: 120 },
  '人教版高中英语选择性必修第二册': { file: 'eng-x2.pdf', size: '10.0MB', off: 7, lastBookPage: 123 },
  '人教版高中英语选择性必修第三册': { file: 'eng-x3.pdf', size: '12.7MB', off: 7, lastBookPage: 120 },
  '人教版高中英语选择性必修第四册': { file: 'eng-x4.pdf', size: '12.3MB', off: 7, lastBookPage: 118 },
  '人教版高中物理选择性必修第一册': { file: 'phys-x1.pdf', size: '10.4MB', off: 5, lastBookPage: 121 },
  '人教版高中物理选择性必修第二册': { file: 'phys-x2.pdf', size: '14.3MB', off: 5, lastBookPage: 115 },
  '人教版高中物理选择性必修第三册': { file: 'phys-x3.pdf', size: '12.3MB', off: 5, lastBookPage: 136 },
  '人教版高中化学选择性必修1 化学反应原理': { file: 'chem-x1.pdf', size: '12.3MB', off: 5, lastBookPage: 127 },
  '人教版高中化学选择性必修2 物质结构与性质': { file: 'chem-x2.pdf', size: '10.5MB', off: 3, lastBookPage: 107 },
  '人教版高中化学选择性必修3 有机化学基础': { file: 'chem-x3.pdf', size: '15.0MB', off: 5, lastBookPage: 154 },
  '人教版高中生物学选择性必修1 稳态与调节': { file: 'bio-x1.pdf', size: '21.8MB', off: 9, lastBookPage: 111 },
  '人教版高中生物学选择性必修2 生物与环境': { file: 'bio-x2.pdf', size: '28.1MB', off: 9, lastBookPage: 113 },
  '人教版高中生物学选择性必修3 生物技术与工程': { file: 'bio-x3.pdf', size: '38.6MB', off: 9, lastBookPage: 117 },
}

// 展开列表隐藏前置块：封面/扉页/版权/前言/导引对学生没用（封面竖排字抽出来还是碎的），
// 只保留目录和正文。口径（2026-12-11 全 33 本 134 个前置块逐块核对）：
// page_start<=0 是前置块（后端同口径：前言/导引不进引用）；其中目录块保留——
// 判据任一成立：独立“目录/Contents”标题行、目录点线行≥3、“p. 页码”引用≥2、
// 行尾页码行占比高、独立页码行占比高；目录之后的非散文前置块按目录续块保留
// （英语 Contents 表格续块无标题行无页码引用，靠这条）；目录后的散文块
// （科学家访谈/前言）隐藏。只影响本页显示，不删数据、不影响检索问答。
// 个别书扉页与目录合并成一块（如化学选修2），整块保留、开头带几行扉页字，无可避免。
function isDirectoryChunk(c: KbChunk): boolean {
  const lines = c.text.split('\n').map((l) => l.trim()).filter(Boolean)
  if (lines.some((l) => l.replace(/\s+/g, '') === '目录' || /^contents$/i.test(l))) return true
  const dotLines = lines.filter((l) => /…{4,}|\.{6,}/.test(l)).length
  if (dotLines >= 3) return true
  if ((c.text.match(/p\.\s*\d/g) || []).length >= 2) return true
  const endNum = lines.filter((l) => l.length > 1 && /(^|\s)(p\.\s*)?\d{1,3}$/.test(l)).length
  if (endNum >= 4 && endNum / lines.length >= 0.25) return true
  const numLines = lines.filter((l) => /^\d{1,3}$/.test(l)).length
  if (numLines >= 6 && numLines / lines.length >= 0.15) return true
  return false
}
function isProseChunk(c: KbChunk): boolean {
  const lines = c.text.split('\n').filter((l) => l.trim())
  return (c.text.match(/。/g) || []).length >= 5 || c.text.length / Math.max(lines.length, 1) > 45
}

// 知识库管理页：查课本的数据来源一览
// 每本书一行：书名 / 知识块数（文字块+图片块）；删除需点两次确认
// 点书名展开详情：原书 PDF（在线查阅/下载）+ 按页码排序的知识块列表（加载更多分页）
// active prop：面板可见时为 true，隐藏时为 false；隐藏时清除 confirmDel 状态（B2）
export default function Kb({ active }: { active?: boolean }) {
  const [books, setBooks] = useState<KbBook[]>([])
  const [loading, setLoading] = useState(true)
  const [confirmDel, setConfirmDel] = useState('') // 正在二次确认的书名
  const [deletingBook, setDeletingBook] = useState<string | null>(null) // 正在删哪本书：防连点只锁那一行，别把整列删除按钮都锁了
  const [toastMsg, toastKey, setToast] = useToast()
  // 展开的书详情：书名 / 已拉到的块 / 总数 / 拉取中 / 拉取失败 / 已展开全文的块 id
  const [expanded, setExpanded] = useState('')
  const [chunks, setChunks] = useState<KbChunk[]>([]) // 只存要显示的块（前置块已过滤）
  const [chunksTotal, setChunksTotal] = useState(0) // 后端总数（含被隐藏的前置块）
  const [fetchedCount, setFetchedCount] = useState(0) // 已从后端拉到的块数（含隐藏的），作分页 offset
  const seenDirRef = useRef(false) // 本次展开是否已出现目录块（目录续块判定用）
  const [chunksLoading, setChunksLoading] = useState(false)
  const [chunksError, setChunksError] = useState('')
  const [fullTextIds, setFullTextIds] = useState<Set<number>>(new Set())
  const [pdfView, setPdfView] = useState<{ book: string; file: string; off: number; lastBookPage?: number } | null>(null)
  const [downloadingBook, setDownloadingBook] = useState('')

  const loadChunks = (book: string, offset: number) => {
    setChunksLoading(true); setChunksError('')
    kbBookChunks(book, 20, offset)
      .then((r) => {
        setChunksTotal(r.total)
        setFetchedCount(offset + r.chunks.length)
        const visible = r.chunks.filter((c) => {
          if (c.page_start > 0) return true
          if (isDirectoryChunk(c)) { seenDirRef.current = true; return true }
          return seenDirRef.current && !isProseChunk(c) // 目录续块保留，前置散文隐藏
        })
        setChunks((v) => offset === 0 ? visible : [...v, ...visible])
      })
      .catch((e) => setChunksError(e instanceof Error ? e.message : '加载失败'))
      .finally(() => setChunksLoading(false))
  }
  const toggleExpand = (book: string) => {
    if (expanded === book) { setExpanded(''); return }
    setExpanded(book); setChunks([]); setChunksTotal(0); setFetchedCount(0)
    seenDirRef.current = false; setFullTextIds(new Set())
    loadChunks(book, 0)
  }

  const reload = () => {
    setLoading(true)
    kbBooks()
      .then((r) => setBooks(r.books))
      .catch((e) => setToast(e instanceof Error ? e.message : '加载失败'))
      .finally(() => setLoading(false))
  }
  useEffect(reload, [])

  // B2: 面板隐藏时清除 confirmDel，防止切 tab 再回来时静默触发删除
  useEffect(() => {
    if (active === false) setConfirmDel('')
  }, [active])

  // I4: 点页面空白处取消二次确认态
  useEffect(() => {
    if (!confirmDel) return
    const handler = (e: MouseEvent) => {
      const target = e.target as Element
      // 点删除按钮本身不取消（交给 onDelete 处理）
      if (target.closest('.kb-del-btn')) return
      setConfirmDel('')
    }
    document.addEventListener('pointerdown', handler)
    return () => document.removeEventListener('pointerdown', handler)
  }, [confirmDel])

  const onDelete = async (book: string) => {
    if (confirmDel !== book) { setConfirmDel(book); return } // 第一次点：进入确认态
    if (deletingBook) return
    setDeletingBook(book)
    try {
      const r = await kbDeleteBook(book)
      setToast(`已删除《${r.book}》，共 ${r.deleted} 个知识块`)
      setConfirmDel('')
      reload()
    } catch (e) {
      setToast(e instanceof Error ? e.message : '删除失败')
    } finally {
      setDeletingBook(null)
    }
  }

  if (loading) return <Spin />
  return (
    <div className="kb-page">
      {/* 页面头部 */}
      <div className="kb-header">
        <div className="kb-header-icon">
          <I n="db" size={22} />
        </div>
        <div>
          <h2 className="kb-header-title">知识库</h2>
          <p className="kb-header-sub">AI「查课本」的数据来源</p>
        </div>
        <div className="kb-header-count">
          <span className="kb-count-num">{books.length}</span>
          <span className="kb-count-label">本书</span>
        </div>
      </div>

      {/* 统计条 */}
      {books.length > 0 && (
        <div className="kb-stats-bar">
          <div className="kb-stat">
            <span className="kb-stat-num">
              {books.reduce((s, b) => s + b.chunks, 0).toLocaleString()}
            </span>
            <span className="kb-stat-label">知识块</span>
          </div>
          <div className="kb-stat-divider" />
          <div className="kb-stat">
            <span className="kb-stat-num">
              {books.reduce((s, b) => s + b.text_chunks, 0).toLocaleString()}
            </span>
            <span className="kb-stat-label">文字块</span>
          </div>
          <div className="kb-stat-divider" />
          <div className="kb-stat">
            <span className="kb-stat-num">
              {books.reduce((s, b) => s + b.fig_chunks, 0).toLocaleString()}
            </span>
            <span className="kb-stat-label">图片块</span>
          </div>
        </div>
      )}

      {/* 书目列表 */}
      {books.length === 0
        ? <Empty text="还没有入库的书，把 PDF 发给助手即可入库" />
        : (
          <div className="kb-list">
            {books.map((b, i) => (
              <div key={b.book}>
              <div className="kb-item" style={{ animationDelay: `${i * 40}ms`, cursor: 'pointer' }}
                onClick={() => toggleExpand(b.book)}>
                {/* 左侧序号 */}
                <div className="kb-item-idx">{i + 1}</div>

                {/* 图书图标 */}
                <div className="kb-item-icon">
                  <I n="book" size={20} />
                </div>

                {/* 书名与元信息 */}
                <div className="kb-item-info">
                  <div className="kb-item-title">《{b.book}》{expanded === b.book ? ' ▾' : ' ▸'}</div>
                  <div className="kb-item-meta">
                    <span className="kb-badge kb-badge-blue">{b.text_chunks} 文字块</span>
                    <span className="kb-badge kb-badge-purple">{b.fig_chunks} 图片块</span>
                  </div>
                </div>

                {/* 删除按钮（点它不触发展开） */}
                <button
                  className={'kb-del-btn' + (confirmDel === b.book ? ' confirm' : '')}
                  disabled={deletingBook === b.book}
                  onClick={(e) => { e.stopPropagation(); onDelete(b.book) }}
                  aria-label={confirmDel === b.book ? '再次点击确认删除' : `删除《${b.book}》`}
                >
                  {deletingBook === b.book
                    ? <span className="kb-del-spin" />
                    : confirmDel === b.book
                    ? <><I n="trash" size={14} sw={2.5} /><span>确认删除</span></>
                    : <I n="trash" size={16} />}
                </button>
              </div>

              {/* 展开详情：原书 PDF + 按页码排序的知识块 */}
              {expanded === b.book && (
                <div className="kb-detail">
                  {KB_PDF[b.book] ? (
                    <div className="kb-pdf-row">
                      <span className="kb-pdf-name">原书 PDF · {KB_PDF[b.book].size}</span>
                      <button
                        className="mini-btn"
                        onClick={(e) => { e.stopPropagation(); setPdfView({ book: b.book, ...KB_PDF[b.book] }) }}
                      >
                        在线查阅
                      </button>
                      <button
                        className="mini-btn"
                        disabled={downloadingBook === b.book}
                        onClick={async (e) => {
                          e.stopPropagation()
                          setDownloadingBook(b.book)
                          try { await downloadKbPdf(b.book, KB_PDF[b.book].file) }
                          catch { setToast('原书 PDF 下载失败，请稍后重试') }
                          finally { setDownloadingBook('') }
                        }}
                      >
                        {downloadingBook === b.book ? '下载中…' : '下载'}
                      </button>
                    </div>
                  ) : (
                    <div className="kb-pdf-row" style={{ color: 'var(--ink3)' }}>该书暂无原书 PDF</div>
                  )}
                  {chunksLoading && chunks.length === 0 && <Spin />}
                  {chunksError && <div style={{ color: 'var(--red)', fontSize: 13 }}>{chunksError}</div>}
                  {chunks.map((c) => {
                    const isFig = c.text.startsWith('【教材插图】')
                    const full = fullTextIds.has(c.id)
                    const shown = full || c.text.length <= 160 ? c.text : c.text.slice(0, 160) + '…'
                    return (
                      <div key={c.id} className="kb-chunk">
                        <div className="kb-chunk-head">
                          <span className="kb-badge kb-badge-blue">{c.page_start <= 0 ? '目录' : (c.section || c.chapter || '未分节')}</span>
                          {c.page_start > 0 && (
                            <span className="kb-item-date">第 {c.page_start}–{c.page_end} 页</span>
                          )}
                          {isFig && <span className="kb-badge kb-badge-purple">插图</span>}
                        </div>
                        <div className="kb-chunk-text">{shown}</div>
                        {c.text.length > 160 && (
                          <button className="mini-btn" onClick={() => setFullTextIds((v) => {
                            const n = new Set(v)
                            if (n.has(c.id)) n.delete(c.id); else n.add(c.id)
                            return n
                          })}>
                            {full ? '收起' : '展开全文'}
                          </button>
                        )}
                      </div>
                    )
                  })}
                  {fetchedCount > 0 && fetchedCount < chunksTotal && (
                    <button className="btn btn-ghost" style={{ width: '100%', marginTop: 8 }}
                      disabled={chunksLoading} onClick={() => loadChunks(b.book, fetchedCount)}>
                      {chunksLoading ? '加载中…' : `加载更多（已显示 ${chunks.length} 块）`}
                    </button>
                  )}
                  {!chunksLoading && chunks.length === 0 && fetchedCount >= chunksTotal && !chunksError && (
                    <Empty text="这本书还没有知识块" />
                  )}
                </div>
              )}
              </div>
            ))}
          </div>
        )
      }

      {/* 底部提示 */}
      <div className="kb-footer-tip">
        <I n="info" size={14} sw={1.5} />
        <span>想加新书？把教辅 PDF 发给助手，入库后这里自动更新</span>
      </div>

      {pdfView && (
        <div className="pdf-overlay" style={{ position: 'fixed', zIndex: 60 }}>
          <div className="pdf-nav">
            <button className="icon-btn" onClick={() => setPdfView(null)} aria-label="关闭">
              <I n="x" size={20} />
            </button>
            <span className="pdf-title">{pdfView.book}</span>
            <span className="brief-nav-sp" />
          </div>
          <PdfViewer
            url={kbPdfUrl(pdfView.book)}
            page={1}
            title={pdfView.book}
            off={pdfView.off}
            bookPage={0}
            lastBookPage={pdfView.lastBookPage}
            file={pdfView.file}
          />
        </div>
      )}

      <Toast msg={toastMsg} tkey={toastKey} />
    </div>
  )
}
