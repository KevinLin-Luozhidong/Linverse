import { useEffect, useState } from 'react'
import { I, Toast, Spin, Empty, useToast } from '../components'
import { kbBooks, kbPdfUrl, downloadKbPdf, type KbBook } from '@api'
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

// 书卡封面图：从原书 PDF 第一页抽的缩略图（public/covers/，与 file 同名换 .jpg），
// 书卡和最近阅读栏都用它，33 本一眼能认出是哪本。
export const kbCoverUrl = (book: string) =>
  KB_PDF[book] ? `/covers/${KB_PDF[book].file.replace(/\.pdf$/, '.jpg')}` : ''

// 最近阅读：纯前端记在 localStorage（桌面宽屏右侧小栏用），只存书名和时间，
// 不分账号——书是全站共享的课本，没有隐私问题。最多留 6 本，新的排前面。
const RECENT_KEY = 'linverse.kb.recent'
function loadRecent(): string[] {
  try {
    const raw = JSON.parse(localStorage.getItem(RECENT_KEY) || '[]')
    if (!Array.isArray(raw)) return []
    return raw.filter((b): b is string => typeof b === 'string' && !!KB_PDF[b]).slice(0, 6)
  } catch { return [] }
}
function recordRecent(book: string) {
  try {
    const next = [book, ...loadRecent().filter((b) => b !== book)].slice(0, 6)
    localStorage.setItem(RECENT_KEY, JSON.stringify(next))
    return next
  } catch { return loadRecent() }
}

// 知识库页（2026-12-11 用户定）：整页只留书名和原书 PDF，不再展开看知识块，
// 不显示块数/日期，也没有删书按钮。kb_chunks 数据与后端接口不动，照常供检索问答。
// active prop 保留与 Tools 页的调用兼容，本页已无需要按可见性重置的状态。
export default function Kb(_props: { active?: boolean }) {
  const [books, setBooks] = useState<KbBook[]>([])
  const [loading, setLoading] = useState(true)
  const [toastMsg, toastKey, setToast] = useToast()
  const [pdfView, setPdfView] = useState<{ book: string; file: string; off: number; lastBookPage?: number } | null>(null)
  const [downloadingBook, setDownloadingBook] = useState('')
  const [recent, setRecent] = useState<string[]>(() => loadRecent())

  // 打开一本书：记进最近阅读，再开 PDF 查看器
  const openBook = (book: string) => {
    if (!KB_PDF[book]) return
    setRecent(recordRecent(book))
    setPdfView({ book, ...KB_PDF[book] })
  }

  useEffect(() => {
    kbBooks()
      .then((r) => setBooks(r.books))
      .catch((e) => setToast(e instanceof Error ? e.message : '加载失败'))
      .finally(() => setLoading(false))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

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

      {/* 书目列表：书名 + 原书 PDF。桌面宽屏（1440px 以上）右侧多一栏最近阅读，
          手机/平板上 .kb-recent 不显示，布局和原来一模一样 */}
      {books.length === 0
        ? <Empty text="还没有入库的书，把 PDF 发给助手即可入库" />
        : (
        <div className="kb-layout">
          <div className="kb-list">
            {books.map((b, i) => (
              <div key={b.book} className="kb-item" style={{ animationDelay: `${i * 40}ms` }}>
                {/* 原书封面缩略图，序号做左上角角标 */}
                <div className="kb-cover">
                  {KB_PDF[b.book]
                    ? <img src={kbCoverUrl(b.book)} alt="" loading="lazy" />
                    : <span className="kb-cover-fallback"><I n="book" size={20} /></span>}
                  <span className="kb-cover-idx">{i + 1}</span>
                </div>

                {/* 书名与原书 PDF */}
                <div className="kb-item-info">
                  <div className="kb-item-title">《{b.book}》</div>
                  {KB_PDF[b.book] ? (
                    <div className="kb-pdf-row">
                      <span className="kb-pdf-name">原书 PDF · {KB_PDF[b.book].size}</span>
                      <button
                        className="mini-btn"
                        onClick={() => openBook(b.book)}
                      >
                        在线查阅
                      </button>
                      <button
                        className="mini-btn"
                        disabled={downloadingBook === b.book}
                        onClick={async () => {
                          setDownloadingBook(b.book)
                          try { await downloadKbPdf(b.book, KB_PDF[b.book].file) }
                          catch (e) { setToast(e instanceof Error ? e.message : '原书 PDF 下载失败，请稍后重试') }
                          finally { setDownloadingBook('') }
                        }}
                      >
                        {downloadingBook === b.book ? '下载中…' : '下载'}
                      </button>
                    </div>
                  ) : (
                    <div className="kb-pdf-row" style={{ color: 'var(--ink3)' }}>该书暂无原书 PDF</div>
                  )}
                </div>
              </div>
            ))}
          </div>

          {/* 最近阅读：只在桌面宽屏显示（CSS 控制），没记录时整栏不渲染，不留空面板 */}
          {recent.length > 0 && (
            <aside className="kb-recent">
              <div className="kb-recent-title"><I n="clock" size={14} />最近阅读</div>
              {recent.map((book) => (
                <button key={book} className="kb-recent-item" onClick={() => openBook(book)}>
                  <img className="kb-recent-cover" src={kbCoverUrl(book)} alt="" loading="lazy" />
                  <span className="kb-recent-text">
                    <span className="kb-recent-book">《{book}》</span>
                    <span className="kb-recent-size">原书 PDF · {KB_PDF[book].size}</span>
                  </span>
                </button>
              ))}
            </aside>
          )}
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
