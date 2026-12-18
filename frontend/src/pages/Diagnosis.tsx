import { useEffect, useState } from 'react'
import { I, Toast, Spin, Empty, useToast } from '../components'
import {
  diagSubjects, diagStart, diagSubmit, diagHistory, kbPdfUrl,
  getCurrentModel, effectiveModelName,
  type DiagSubject, type DiagQuiz, type DiagSubmitResult, type DiagHistoryItem,
  type DiagWeakPoint,
} from '@api'
import { MathText } from '../richText'
import { KB_PDF } from './Kb'
import PdfViewer from './PdfViewer'

// 知识点诊断（2026-12-18 新增）：选学科（可按书）→ 12 题 → 判分 → 薄弱点指回教材页。
// 题面/选项/解析走 richText 的 KaTeX 管线；「看教材第X页」复用 Kb 的 PDF 查看器与页码偏移；
// 「让 X 讲讲」（X=当前选中模型名）经 onAskGpt 跳问答页预填问题（App 负责切 tab + 传预填文本）。
// 数据来源 xiaoyang111222/cn-math-taxonomy（CC BY-NC 4.0），页脚署名。

// 学科卡配色：六科各一色，装饰看得见（用户定：淡渐变不够）
const SUBJECT_COLORS: Record<string, string> = {
  '数学': 'linear-gradient(135deg,#3b82f6,#60a5fa)',
  '语文': 'linear-gradient(135deg,#f43f5e,#fb7185)',
  '英语': 'linear-gradient(135deg,#8b5cf6,#a78bfa)',
  '物理': 'linear-gradient(135deg,#06b6d4,#22d3ee)',
  '化学': 'linear-gradient(135deg,#22c55e,#4ade80)',
  '生物': 'linear-gradient(135deg,#f59e0b,#fbbf24)',
}
const subjectColor = (s: string) => SUBJECT_COLORS[s] || 'linear-gradient(135deg,#3b82f6,#60a5fa)'

type Phase = 'pick' | 'quiz' | 'result'

export default function Diagnosis({ profileId, onAskGpt, onBack }: {
  profileId: string | null
  onAskGpt?: (question: string) => void
  onBack?: () => void // 回学习工具（诊断入口收在学习工具里，2026-12-18 用户拍板）
}) {
  const [phase, setPhase] = useState<Phase>('pick')
  const [subjects, setSubjects] = useState<DiagSubject[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('') // 加载失败与真空题库分开，别把网络故障显示成未入库
  const [history, setHistory] = useState<DiagHistoryItem[]>([])
  const [selSubject, setSelSubject] = useState<string>('')
  const [selBook, setSelBook] = useState<string | null>(null) // null = 全科
  const [quiz, setQuiz] = useState<DiagQuiz | null>(null)
  const [answers, setAnswers] = useState<Record<string, string>>({})
  // 提交快照：结果页按实际判分的那份答案回显，判分期间改动不串台（GPT 审稿 P2）
  const [submittedAnswers, setSubmittedAnswers] = useState<Record<string, string>>({})
  const [busy, setBusy] = useState(false)
  const [result, setResult] = useState<DiagSubmitResult | null>(null)
  const [pdfView, setPdfView] = useState<
    { book: string; file: string; off: number; lastBookPage?: number; bookPage: number } | null>(null)
  const [confirmLeave, setConfirmLeave] = useState(false) // 答题中点返回的放弃确认
  const [toastMsg, toastKey, setToast] = useToast()

  const loadPick = () => {
    setLoading(true)
    setLoadError('')
    diagSubjects()
      .then((r) => {
        setSubjects(r)
        setSelSubject((prev) => (prev && r.some((s) => s.subject === prev) ? prev : (r[0]?.subject || '')))
      })
      .catch((e) => setLoadError(e instanceof Error ? e.message : '加载失败'))
      .finally(() => setLoading(false))
    diagHistory().then(setHistory).catch(() => {})
  }
  useEffect(loadPick, [profileId]) // eslint-disable-line react-hooks/exhaustive-deps

  const cur = subjects.find((s) => s.subject === selSubject)
  const totalPoints = cur ? cur.books.reduce((n, b) => n + b.points, 0) : 0
  const totalQuestions = cur ? cur.books.reduce((n, b) => n + b.questions, 0) : 0

  const start = async () => {
    if (!selSubject || busy) return
    setBusy(true)
    try {
      const q = await diagStart(selSubject, selBook)
      setQuiz(q)
      setAnswers({})
      setResult(null)
      setPhase('quiz')
      document.querySelector('.main')?.scrollTo({ top: 0 })
    } catch (e) {
      setToast(e instanceof Error ? e.message : '抽题失败，请重试')
    } finally { setBusy(false) }
  }

  const answeredCount = quiz
    ? quiz.questions.filter((q) => (answers[q.questionId] || '').trim() !== '').length
    : 0

  const submit = async () => {
    if (!quiz || busy) return
    const snapshot = { ...answers }
    setSubmittedAnswers(snapshot)
    setBusy(true)
    try {
      const r = await diagSubmit(quiz.subject, quiz.book,
        quiz.questions.map((q) => ({ questionId: q.questionId, answer: snapshot[q.questionId] || '' })))
      setResult(r)
      setPhase('result')
      diagHistory().then(setHistory).catch(() => {})
    } catch (e) {
      setToast(e instanceof Error ? e.message : '提交失败，请重试')
    } finally { setBusy(false) }
  }

  // 看教材第X页：书页码 + KB_PDF 偏移 = PDF 页码（与 Assistant 引用卡同一口径）
  const openTextbook = (book: string, page: number) => {
    const pdf = KB_PDF[book]
    if (!pdf) { setToast('这本书暂无原书 PDF'); return }
    setPdfView({ book, ...pdf, bookPage: page })
  }

  const askGpt = (w: DiagWeakPoint) => {
    const where = w.page != null ? `（《${w.book}》第${w.page}页）` : `（《${w.book}》）`
    onAskGpt?.(`请按教材讲解知识点：${w.name}${where}。我刚做查漏补缺题没答对，请讲清概念、易错点，再出一道类似的练习题让我试试。`)
  }

  // 返回：答题中→回选学科（已答>0 先确认放弃）；结果页→回选学科；选学科→回学习工具
  const leaveQuiz = () => {
    setConfirmLeave(false)
    setPhase('pick'); setQuiz(null); setAnswers({}); setResult(null)
    loadPick()
    document.querySelector('.main')?.scrollTo({ top: 0 })
  }
  const handleBack = () => {
    if (busy) return // 抽题/判分请求中不许返回，防请求完成后把人拽回答题/结果页（GPT 审 P2）
    if (phase === 'quiz') {
      if (answeredCount > 0) setConfirmLeave(true)
      else leaveQuiz()
    } else if (phase === 'result') {
      setPhase('pick'); loadPick()
      document.querySelector('.main')?.scrollTo({ top: 0 })
    } else {
      onBack?.()
    }
  }

  // 「让 X 讲讲」按钮跟着当前选中模型变名（2026-12-18 用户拍板：选谁写谁，
  // 预填过去实际用哪个模型，按钮就写哪个，不写死 GPT）。每次渲染现读，
  // 在问答页切了模型再回来，名字跟着变。
  // 实时性（2026-12-18 用户强调不要写死）：模型名不存 state、每次渲染现读；
  // 再监听 focus/storage 强制重渲染——在问答页切了模型回来，按钮名立刻跟着变
  const [, setModelTick] = useState(0)
  useEffect(() => {
    const bump = () => setModelTick((n) => n + 1)
    window.addEventListener('focus', bump)
    window.addEventListener('storage', bump)
    return () => { window.removeEventListener('focus', bump); window.removeEventListener('storage', bump) }
  }, [])
  const curModel = getCurrentModel(profileId)
  const deepThinkOn = typeof localStorage !== 'undefined' && localStorage.getItem('linverse.deepThink') === '1'
  // 自填 Key 模型写具体模型名（如 glm-4v-flash、deepseek-flash），与模型菜单该行
  // 主名一致（菜单也是 effectiveModelName 优先）；不能用 getCustomName() 那个
  // 供应商类名——没传接口地址时它只会回「自定义」（2026-12-18 验收实测）。
  // custom 没存模型名时后端默认 glm-4v-flash（ai.js），兜底同名不撒谎。
  const askModelName =
    curModel === 'gpt' ? 'GPT'
    : curModel === 'builtin' ? '智谱'
    : effectiveModelName(curModel, deepThinkOn)
      || (curModel === 'custom' ? 'glm-4v-flash' : '')
      || ({ deepseek: 'DeepSeek', gemini: 'Gemini', openai: 'OpenAI' } as Record<string, string>)[curModel]
      || 'AI'

  const last = history[0]

  return (
    <div className="diag-page">
      <div className="diag-head">
        <button className="diag-back" onClick={handleBack} disabled={busy} aria-label="返回">
          <I n="back" size={20} /><span>返回</span>
        </button>
        <span className="diag-head-icon"><I n="target" size={22} /></span>
        <div>
          <h2 className="diag-title">查漏补缺</h2>
          <p className="diag-sub">12 道题摸清薄弱点，错题直接指回教材哪一页</p>
        </div>
      </div>

      {phase === 'pick' && (
        <>
          {last && (
            <div className="diag-last">
              <I n="clock" size={15} />
              <span>
                上次查漏补缺：{last.subject}{last.book ? ` · ${last.book}` : ''}，
                答对 {last.correct}/{last.total}
                {last.weakPointNames.length > 0 && <>，薄弱：{last.weakPointNames.slice(0, 3).join('、')}
                  {last.weakPointNames.length > 3 ? ` 等 ${last.weakPointNames.length} 个` : ''}</>}
                （{new Date(last.createdAt).toLocaleString('zh-CN', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit' })}）
              </span>
            </div>
          )}

          {loading ? <Spin /> : loadError ? (
            <Empty text={`题库加载失败：${loadError}`}
              action={<button className="btn" onClick={loadPick}>重试</button>} />
          ) : subjects.length === 0 ? (
            <Empty text="题库还没入库，稍后再来" />
          ) : (
            <>
              <div className="diag-subjects">
                {subjects.map((s) => {
                  const pts = s.books.reduce((n, b) => n + b.points, 0)
                  const qs = s.books.reduce((n, b) => n + b.questions, 0)
                  return (
                    <button key={s.subject}
                      className={'diag-subject' + (s.subject === selSubject ? ' active' : '')}
                      onClick={() => { setSelSubject(s.subject); setSelBook(null) }}>
                      <span className="diag-subject-badge" style={{ background: subjectColor(s.subject) }}>
                        {s.subject.slice(0, 1)}
                      </span>
                      <span className="diag-subject-name">{s.subject}</span>
                      <span className="diag-subject-meta">{pts} 个知识点 · {qs} 道题</span>
                    </button>
                  )
                })}
              </div>

              {cur && (
                <div className="diag-books">
                  <div className="diag-books-label">范围</div>
                  <div className="diag-book-chips">
                    <button className={'mini-chip' + (selBook === null ? ' active' : '')}
                      onClick={() => setSelBook(null)}>
                      全科（{totalPoints} 点 / {totalQuestions} 题）
                    </button>
                    {cur.books.map((b) => (
                      <button key={b.book}
                        className={'mini-chip' + (selBook === b.book ? ' active' : '')}
                        onClick={() => setSelBook(b.book)}>
                        {b.book.replace(/^人教A?版高中/, '')}（{b.points} 点）
                      </button>
                    ))}
                  </div>
                </div>
              )}

              <button className="btn diag-start" onClick={start} disabled={busy || !selSubject}>
                {busy ? '抽题中…' : `开始查漏补缺（${selSubject}${selBook ? ' · 按书' : ' · 全科'}，12 题）`}
              </button>
            </>
          )}
        </>
      )}

      {phase === 'quiz' && quiz && (
        <>
          <div className="diag-progress-row">
            <span>{quiz.subject}{quiz.book ? ` · ${quiz.book}` : ' · 全科'}</span>
            <span>已答 {answeredCount}/{quiz.questions.length}</span>
          </div>
          <div className="diag-progress">
            <div className="diag-progress-fill"
              style={{ width: `${(answeredCount / quiz.questions.length) * 100}%` }} />
          </div>

          {quiz.questions.map((q, i) => (
            <div key={q.questionId} className="diag-q">
              <div className="diag-q-head">
                <span className="diag-q-no">{i + 1}</span>
                <span className="diag-q-point">{q.pointName}</span>
                <span className="diag-q-type">{q.type === 'choice' ? '选择题' : '填空题'}</span>
              </div>
              <div className="diag-q-prompt"><MathText text={q.prompt} /></div>
              {q.type === 'choice' && q.choices ? (
                <div className="diag-choices">
                  {q.choices.map((c) => (
                    <button key={c.key} disabled={busy}
                      className={'diag-choice' + (answers[q.questionId] === c.key ? ' active' : '')}
                      onClick={() => setAnswers((a) => ({ ...a, [q.questionId]: c.key }))}>
                      <span className="diag-choice-key">{c.key}</span>
                      <span><MathText text={c.text} /></span>
                    </button>
                  ))}
                </div>
              ) : (
                <input className="input diag-numeric" inputMode="text" autoComplete="off" disabled={busy}
                  placeholder="输入答案（如 3、0.5、1/2）"
                  value={answers[q.questionId] || ''}
                  onChange={(e) => setAnswers((a) => ({ ...a, [q.questionId]: e.target.value }))} />
              )}
            </div>
          ))}

          <div className="diag-actions">
            <button className="btn btn-ghost" onClick={handleBack} disabled={busy}>
              放弃重选
            </button>
            <button className="btn" onClick={submit} disabled={busy}>
              {busy ? '判分中…' : answeredCount < quiz.questions.length
                ? `提交（还有 ${quiz.questions.length - answeredCount} 题没答）` : '提交判分'}
            </button>
          </div>
        </>
      )}

      {phase === 'result' && result && quiz && (
        <>
          <div className="diag-score" style={{ background: subjectColor(quiz.subject) }}>
            <div className="diag-score-num">{result.correct}<span>/{result.total}</span></div>
            <div className="diag-score-text">
              {quiz.subject}{quiz.book ? ` · ${quiz.book}` : ' · 全科'}查漏补缺完成
              {result.weakPoints.length === 0
                ? '，全对，这一块很扎实'
                : `，${result.weakPoints.length} 个知识点要补`}
            </div>
          </div>

          {result.weakPoints.length > 0 && (
            <>
              <h3 className="diag-section">薄弱知识点（先补这些）</h3>
              {result.weakPoints.map((w) => (
                <div key={w.pointId} className="diag-weak">
                  <div className="diag-weak-name">{w.name}</div>
                  <div className="diag-weak-meta">
                    《{w.book}》{w.chapter ? ` · ${w.chapter}` : ''}
                    {w.page != null ? ` · 第 ${w.page} 页` : ' · 页码待核'}
                  </div>
                  {w.prerequisites.length > 0 && (
                    <div className="diag-weak-prereq">
                      先修也要看看：
                      {w.prerequisites.map((p, pi) => (
                        <span key={p.pointId}>
                          {pi > 0 && '、'}
                          {p.page != null && KB_PDF[p.book] ? (
                            <button className="diag-prereq-link" onClick={() => openTextbook(p.book, p.page!)}>
                              {p.name}{p.book !== w.book ? `（《${p.book}》第 ${p.page} 页）` : `（第 ${p.page} 页）`}
                            </button>
                          ) : (
                            <>{p.name}{p.page != null
                              ? (p.book !== w.book ? `（《${p.book}》第 ${p.page} 页）` : `（第 ${p.page} 页）`)
                              : (p.book !== w.book ? `（《${p.book}》）` : '')}</>
                          )}
                        </span>
                      ))}
                    </div>
                  )}
                  <div className="diag-weak-actions">
                    {w.page != null && KB_PDF[w.book] && (
                      <button className="mini-btn" onClick={() => openTextbook(w.book, w.page!)}>
                        <I n="book" size={14} /> 看教材第 {w.page} 页
                      </button>
                    )}
                    <button className="mini-btn" onClick={() => askGpt(w)}>
                      <I n="sparkle" size={14} /> 让 {askModelName} 讲讲
                    </button>
                  </div>
                </div>
              ))}
            </>
          )}

          <h3 className="diag-section">逐题结果</h3>
          {quiz.questions.map((q, i) => {
            const r = result.results.find((x) => x.questionId === q.questionId)
            if (!r) return null
            const given = submittedAnswers[q.questionId] || ''
            const givenText = q.type === 'choice' && q.choices
              ? (q.choices.find((c) => c.key === given)?.text ?? given) : given
            const correctText = q.type === 'choice' && q.choices
              ? (q.choices.find((c) => c.key === r.correctAnswer)?.text ?? r.correctAnswer)
              : r.correctAnswer
            return (
              <div key={q.questionId} className={'diag-q diag-review ' + (r.correct ? 'ok' : 'bad')}>
                <div className="diag-q-head">
                  <span className="diag-q-no">{i + 1}</span>
                  <span className="diag-q-point">{q.pointName}</span>
                  <span className={'diag-verdict ' + (r.correct ? 'ok' : 'bad')}>
                    {r.correct ? '答对' : '答错'}
                  </span>
                </div>
                <div className="diag-q-prompt"><MathText text={q.prompt} /></div>
                <div className="diag-review-line">
                  你的答案：{given ? <MathText text={givenText} /> : '（没答）'}
                  {!r.correct && <>　正确答案：<MathText text={correctText} /></>}
                </div>
                {r.explanation && (
                  <div className="diag-explain"><MathText text={r.explanation} /></div>
                )}
              </div>
            )
          })}

          <div className="diag-actions">
            <button className="btn btn-ghost" onClick={() => { setPhase('pick'); loadPick() }}>
              换个学科
            </button>
            <button className="btn" onClick={start} disabled={busy}>
              {busy ? '抽题中…' : '再来一组'}
            </button>
          </div>
        </>
      )}

      <div className="diag-footer">
        知识点与题目来源：xiaoyang111222/cn-math-taxonomy（CC BY-NC 4.0）
      </div>

      {pdfView && (
        <div className="pdf-overlay" style={{ position: 'fixed', zIndex: 60 }}>
          <div className="pdf-nav">
            <button className="icon-btn" onClick={() => setPdfView(null)} aria-label="关闭">
              <I n="x" size={20} />
            </button>
            <span className="pdf-title">{pdfView.book} · 第 {pdfView.bookPage} 页</span>
            <span className="brief-nav-sp" />
          </div>
          <PdfViewer
            url={kbPdfUrl(pdfView.book)}
            page={pdfView.bookPage > 0 ? pdfView.bookPage + pdfView.off : 1}
            title={pdfView.book}
            off={pdfView.off}
            bookPage={pdfView.bookPage}
            lastBookPage={pdfView.lastBookPage}
            file={pdfView.file}
          />
        </div>
      )}

      {confirmLeave && (
        <div className="diag-confirm-overlay" role="dialog" aria-modal="true">
          <div className="diag-confirm-card">
            <div className="diag-confirm-title">这轮还没提交</div>
            <p className="diag-confirm-text">返回会放弃已经答的 {answeredCount} 道题，确定吗？</p>
            <div className="diag-confirm-actions">
              <button className="btn btn-ghost" onClick={() => setConfirmLeave(false)}>继续答题</button>
              <button className="btn" onClick={leaveQuiz}>放弃返回</button>
            </div>
          </div>
        </div>
      )}

      <Toast msg={toastMsg} tkey={toastKey} />
    </div>
  )
}
