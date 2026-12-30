import { useEffect, useRef, useState } from 'react'
import { I, Toast, Spin, Empty, Sheet, useToast} from '../components'
import MathKeyboard, { insertIntoTextarea, deleteBackward } from '../MathKeyboard'
import Cropper from '../Cropper'
import { cleanLatex } from '../latex'
import { MathText } from '../richText'
import {
  listMistakes, createMistake, updateMistake, deleteMistake,
  uploadImage, ocr, imgSrc, getAiKey, type Mistake,
} from '@api'

// 错题本：默认按科目排列，可切换排序
// 题目保留原图展示，不强制转文字；OCR 只是可选的辅助填入

const SUBJECTS = ['语文', '数学', '英语', '物理', '化学', '生物', '历史', '地理', '政治']
type Sort = 'subject' | 'time' | 'timeAsc' | 'unmastered'
// 排序选项（收进一个下拉按钮，不平铺）

// 空表单默认值
const blank = (profileId: string): Omit<Mistake, 'id'> => ({
  profileId, subject: '数学', questionText: '', questionImageUrl: '',
  answerText: '', answerImageUrl: '', reason: '', mastered: false,
})

export default function Mistakes({ profileId }: { profileId: string | null }) {
  const [list, setList] = useState<Mistake[]>([])
  const [loading, setLoading] = useState(true)
  const [sort, setSort] = useState<Sort>('subject')
  const [sortOpen, setSortOpen] = useState(false) // 排序下拉菜单
  const SORTS: { v: Sort; label: string }[] = [
    { v: 'subject', label: '按科目' },
    { v: 'time', label: '最新录入' },
    { v: 'timeAsc', label: '最早录入' },
    { v: 'unmastered', label: '未掌握优先' },
  ]
  const [editing, setEditing] = useState<Omit<Mistake, 'id'> & { id?: string } | null>(null)
  const [toastMsg, toastKey, setToast] = useToast()
  const [ocrBusy, setOcrBusy] = useState(false)
  const [uploading, setUploading] = useState<'q' | 'a' | ''>('') // 正在上传哪张图
  const [delId, setDelId] = useState('') // 二次确认删除（单条）
  const [batchConfirm, setBatchConfirm] = useState(false) // 批量删除二次确认
  const [saving, setSaving] = useState(false) // 保存中：防连点
  // 数学符号盘：三个文本框共用一块盘，点哪个框、符号就插到哪个框
  const [mathOpen, setMathOpen] = useState(false)
  const [mathField, setMathField] = useState<'q' | 'a' | 'r'>('q')
  const qRef = useRef<HTMLTextAreaElement>(null)
  const aRef = useRef<HTMLTextAreaElement>(null)
  const rRef = useRef<HTMLTextAreaElement>(null)
  // 符号盘展开时把当前文本框滚进可视区，避免保存按钮被盘挡住
  useEffect(() => {
    if (!mathOpen) return
    const refs = { q: qRef, a: aRef, r: rRef }
    refs[mathField].current?.scrollIntoView({ block: 'nearest', behavior: 'smooth' })
  }, [mathOpen])
  const [masteredBusy, setMasteredBusy] = useState<string | null>(null) // 正在提交掌握态的错题 id：防连点
  const [selectMode, setSelectMode] = useState(false) // 批量选择模式
  const [selected, setSelected] = useState<Set<string>>(new Set())
  const [batchBusy, setBatchBusy] = useState(false)
  const fileRef = useRef<HTMLInputElement>(null)
  const [fileTarget, setFileTarget] = useState<'q' | 'a'>('q')
  const [cropSrc, setCropSrc] = useState('') // 裁剪中的图片本地地址，有值就弹出裁剪器

  const reload = () => {
    if (!profileId) { setLoading(false); return }
    setLoading(true)
    listMistakes(profileId)
      .then(setList)
      .catch((e) => setToast(e instanceof Error ? e.message : '加载失败'))
      .finally(() => setLoading(false))
  }
  useEffect(() => { reload() }, [profileId]) // eslint-disable-line react-hooks/exhaustive-deps

  // 排序：科目分组 / 最新录入 / 最早录入 / 未掌握优先
  // 时间戳取 created_at（后端行）或 createdAt（演示数据），缺失时回退 id；不再依赖后端返回顺序
  const mTime = (m: Mistake) => new Date(m.created_at || m.createdAt || 0).getTime()
  const sorted = [...list].sort((a, b) => {
    if (sort === 'time') return mTime(b) - mTime(a) || Number(b.id) - Number(a.id)
    if (sort === 'timeAsc') return mTime(a) - mTime(b) || Number(a.id) - Number(b.id)
    if (sort === 'unmastered') return Number(a.mastered) - Number(b.mastered)
    // 全站统一学科顺序（SUBJECTS：语文、数学、英语、物理、化学、生物…）；
    // 表外科目排在表内之后，表外之间回退 zh 拼音序。
    const ia = SUBJECTS.indexOf(a.subject)
    const ib = SUBJECTS.indexOf(b.subject)
    if (ia >= 0 && ib >= 0) return ia - ib
    if (ia >= 0) return -1
    if (ib >= 0) return 1
    return a.subject.localeCompare(b.subject, 'zh')
  })

  // 分组渲染（按科目排序时加分组标题）
  const groups: { title: string; items: Mistake[] }[] = []
  if (sort === 'subject') {
    for (const m of sorted) {
      const g = groups.find((x) => x.title === m.subject)
      if (g) g.items.push(m)
      else groups.push({ title: m.subject, items: [m] })
    }
  } else {
    groups.push({ title: '', items: sorted })
  }

  // 保存（新建或编辑）
  const save = async () => {
    if (!editing || !profileId || saving) return
    if (!editing.questionText.trim() && !editing.questionImageUrl) {
      setToast('题目文字和图片至少填一项')
      return
    }
    setSaving(true)
    try {
      if (editing.id) {
        const { id, ...rest } = editing
        await updateMistake(id, rest, profileId || undefined)
      } else {
        await createMistake({ ...editing, profileId })
      }
      setEditing(null)
      reload()
      setToast('已保存')
    } catch (e) {
      setToast(e instanceof Error ? e.message : '保存失败')
    } finally {
      setSaving(false)
    }
  }

  // 上传图片：题目图 / 答案图
  const pickImage = (target: 'q' | 'a') => {
    setFileTarget(target)
    fileRef.current?.click()
  }
  // 选图后先裁剪：不直接上传，弹出裁剪器让用户框出题目区域
  const onFile = (f: File | undefined) => {
    if (!f || !editing) return
    if (fileRef.current) fileRef.current.value = ''
    const url = URL.createObjectURL(f)
    setCropSrc(url)
  }
  // 裁剪完成（或直接使用原图）：走原来的上传流程
  const onCropDone = async (blob: Blob) => {
    const url = cropSrc
    setCropSrc('')
    if (url) URL.revokeObjectURL(url)
    if (!editing) return
    setUploading(fileTarget)
    try {
      const upUrl = await uploadImage(new File([blob], 'crop.jpg', { type: 'image/jpeg' }))
      setEditing((e) => e ? {
        ...e,
        ...(fileTarget === 'q' ? { questionImageUrl: upUrl } : { answerImageUrl: upUrl }),
      } : e)
      setToast('图片已添加，填完信息点保存')
    } catch (e) {
      setToast(e instanceof Error ? e.message : '上传失败')
    } finally {
      setUploading('')
    }
  }
  const onCropCancel = () => {
    if (cropSrc) URL.revokeObjectURL(cropSrc)
    setCropSrc('')
  }

  // OCR 识别题目图文字，自动填入题目输入框
  const doOcr = async () => {
    if (!editing?.questionImageUrl) return
    // 没配 Key 直接明说，不调接口也不装作"识别完成"
    if (!getAiKey()) { setToast('先去个人中心-设置里填写 AI Key'); return }
    setOcrBusy(true)
    try {
      const r = await ocr(editing.questionImageUrl, profileId || undefined)
      // 后端无 Key 或识别失败会带 error 字段；以前没检查，空文本也报"识别完成"，这就是"读不出来"的根因
      if (r.error || !r.text.trim()) {
        setToast(r.error || '没识别出文字，换张更清晰的图试试')
        return
      }
      setEditing((e) => e ? { ...e, questionText: e.questionText ? e.questionText + '\n' + cleanLatex(r.text) : cleanLatex(r.text) } : e)
      setToast('识别完成')
    } catch (e) {
      setToast(e instanceof Error ? e.message : '识别失败')
    } finally {
      setOcrBusy(false)
    }
  }

  const remove = async (id: string) => {
    if (delId !== id) { setDelId(id); return }
    try {
      await deleteMistake(id, profileId || undefined)
      setDelId('')
      reload()
      setToast('已删除')
    } catch (e) {
      setToast(e instanceof Error ? e.message : '删除失败')
    }
  }

  // 批量删除选中：点第一次进确认态，第二次才真正删除
  const batchRemove = async () => {
    if (selected.size === 0 || batchBusy) return
    if (!batchConfirm) {
      setBatchConfirm(true)
      setToast(`再点一次确认删除 ${selected.size} 条`)
      return
    }
    setBatchConfirm(false)
    setBatchBusy(true)
    const ids = [...selected]
    const failed: string[] = []
    for (const id of ids) {
      try { await deleteMistake(id, profileId || undefined) }
      catch { failed.push(id) }
    }
    const okCount = ids.length - failed.length
    setSelected(new Set(failed))
    if (failed.length === 0) {
      setSelectMode(false)
      setToast(`已删除 ${okCount} 条`)
    } else {
      setToast(`删除 ${okCount} 条，${failed.length} 条失败可重试`)
    }
    reload()
    setBatchBusy(false)
  }
  const toggleSelect = (id: string) => {
    setBatchConfirm(false) // 选中项变化，确认态失效重算
    setSelected((s) => {
      const next = new Set(s)
      if (next.has(id)) next.delete(id)
      else next.add(id)
      return next
    })
  }

  const toggleMastered = async (m: Mistake) => {
    if (masteredBusy) return
    const next = !m.mastered
    // 先改本地（响应快），失败再回滚
    setList((v) => v.map((x) => x.id === m.id ? { ...x, mastered: next } : x))
    setMasteredBusy(m.id)
    try {
      await updateMistake(m.id, { mastered: next }, profileId || undefined)
    } catch (e) {
      setList((v) => v.map((x) => x.id === m.id ? { ...x, mastered: !next } : x))
      setToast(e instanceof Error ? e.message : '更新失败')
    } finally { setMasteredBusy(null) }
  }

  const ed = editing // 表单编辑中的数据

  return (
    <div className="mistake-sec">
      <div className="work-head">
        <div className="work-kicker">学习工具</div>
        <div className="work-title">错题本</div>
        <div className="work-desc">每次弄清一个错误，就离真正掌握更近一步</div>
      </div>
      <div className="toolbar-row" style={{ padding: '10px 0 0' }}>
        {/* 排序收进一个下拉按钮：点一下展开选，不平铺占地方 */}
        <div style={{ position: 'relative' }}>
          <button className="btn btn-ghost sort-btn" onClick={() => setSortOpen(!sortOpen)} aria-label="排序方式">
            {SORTS.find((s) => s.v === sort)?.label}
            <I n="chev" size={14} />
          </button>
          {sortOpen && (
            <>
              <div className="drop-mask" onClick={() => setSortOpen(false)} />
              <div className="drop-menu">
                {SORTS.map((o) => (
                  <button key={o.v} className={sort === o.v ? 'on' : ''}
                    onClick={() => { setSort(o.v); setSortOpen(false) }}>
                    {sort === o.v ? <I n="check" size={16} /> : <span style={{ width: 16 }} />}
                    {o.label}
                  </button>
                ))}
              </div>
            </>
          )}
        </div>
        <button className={'mini-chip' + (selectMode ? ' active' : '')}
          onClick={() => { setSelectMode(!selectMode); setSelected(new Set()); setBatchConfirm(false) }}>
          {selectMode ? '取消选择' : '批量选择'}
        </button>
      </div>

      {loading ? <Spin /> : list.length === 0 ? (
        <Empty text="还没有错题，点右下角开始收录" />
      ) : groups.map((g) => (
        <div key={g.title || 'all'}>
          {g.title && <div className="sec-title">{g.title}</div>}
          {g.items.map((m) => (
            <div key={m.id} className={'m-card' + (selected.has(m.id) ? ' selected' : '')}
              style={{ position: 'relative' }}
              onClick={() => selectMode ? toggleSelect(m.id) : setEditing({ ...m })}>
              {selectMode && (
                <div style={{
                  position: 'absolute', top: 10, right: 10, width: 24, height: 24,
                  borderRadius: '50%', border: '2px solid var(--blue)',
                  background: selected.has(m.id) ? 'var(--blue)' : 'transparent',
                  display: 'flex', alignItems: 'center', justifyContent: 'center',
                  color: '#fff', fontSize: `calc(14px * var(--fss))`, fontWeight: 700, zIndex: 2,
                }}>
                  {selected.has(m.id) ? '✓' : ''}
                </div>
              )}
              <div style={{ display: 'flex', gap: 10, alignItems: 'flex-start' }}>
                {m.questionImageUrl && (
                  <img className="m-list-thumb" src={imgSrc(m.questionImageUrl)} alt="题目"
                    style={{ width: 64, height: 64, objectFit: 'cover', borderRadius: 10, flexShrink: 0 }} />
                )}
                <div style={{ flex: 1, minWidth: 0 }}>
                  <div>
                    <span className="m-subject">{m.subject}</span>
                    {!!m.mastered && <span className="mastered-tag" style={{ marginLeft: 8 }}><I n="check" size={14} sw={2.5} />已掌握</span>}
                  </div>
                  {m.questionText && (
                    <div className="m-q" style={{
                      display: '-webkit-box', WebkitLineClamp: 2, WebkitBoxOrient: 'vertical',
                      overflow: 'hidden', marginTop: 6,
                    }}>
                      {<MathText text={m.questionText} />}
                    </div>
                  )}
                  {m.answerText && (
                    <div className="m-a" style={{
                      display: '-webkit-box', WebkitLineClamp: 2, WebkitBoxOrient: 'vertical',
                      overflow: 'hidden', marginTop: 6,
                    }}>
                      <span style={{ color: 'var(--ink3)' }}>答案：</span>
                      {<MathText text={m.answerText} />}
                    </div>
                  )}
                </div>
              </div>
              {!selectMode && (
                <div className="m-foot">
                  <button className="mini-btn" disabled={masteredBusy === m.id} onClick={(e) => { e.stopPropagation(); toggleMastered(m) }}>
                    {masteredBusy === m.id ? '提交中…' : m.mastered ? '标为未掌握' : '标为已掌握'}
                  </button>
                  <button className="mini-btn" onClick={(e) => { e.stopPropagation(); setEditing({ ...m }) }}>编辑</button>
                  {delId === m.id
                    ? <button className="mini-btn" style={{ color: 'var(--red)' }} onClick={(e) => { e.stopPropagation(); remove(m.id) }}>确认删除</button>
                    : <button className="mini-btn" style={{ color: 'var(--ink3)' }} onClick={(e) => { e.stopPropagation(); remove(m.id) }}>删除</button>}
                </div>
              )}
            </div>
          ))}
        </div>
      ))}

      {/* 批量操作栏 */}
      {selectMode && (
        <div style={{
          position: 'fixed', bottom: 'calc(76px + env(safe-area-inset-bottom))',
          left: 16, right: 16, zIndex: 40,
          background: 'var(--card)', border: '1px solid var(--line)',
          borderRadius: 16, padding: '10px 12px',
          display: 'flex', gap: 8, alignItems: 'center',
          boxShadow: '0 4px 20px rgba(0,0,0,0.12)',
        }}>
          <span style={{ fontSize: `calc(13px * var(--fss))`, color: 'var(--ink2)', flex: 1 }}>
            已选 {selected.size} 条
          </span>
          <button className="mini-chip" onClick={() => {
            if (selected.size === list.length && list.length > 0) setSelected(new Set())
            else setSelected(new Set(list.map((m) => m.id)))
          }}>
            {selected.size === list.length && list.length > 0 ? '全不选' : '全选'}
          </button>
          <button className="mini-btn" style={{ color: 'var(--red)', borderColor: 'var(--red)' }}
            onClick={batchRemove} disabled={selected.size === 0 || batchBusy}>
            {batchBusy ? '删除中…' : batchConfirm ? `确认删除(${selected.size})` : `删除(${selected.size})`}
          </button>
        </div>
      )}

      {/* 新建按钮 */}
      {!selectMode && (
        <button className="fab" aria-label="新建错题"
          onClick={() => profileId && setEditing(blank(profileId))}>
          <I n="plus" size={26} />
        </button>
      )}

      {/* 新建 / 编辑表单 */}
      <input ref={fileRef} type="file" accept="image/*"
        style={{ display: 'none' }} onChange={(e) => onFile(e.target.files?.[0])} />
      <Sheet open={!!ed} onClose={() => setEditing(null)} title={ed?.id ? '编辑错题' : '新建错题'}>
        {ed && (
          <>
            <div className="field">
              <div className="field-label">科目</div>
              <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
                {SUBJECTS.map((s) => (
                  <button key={s} className={'mini-chip' + (ed.subject === s ? ' active' : '')}
                    onClick={() => setEditing({ ...ed, subject: s })}>{s}</button>
                ))}
              </div>
            </div>
            <div className="field">
              <div className="field-label">题目原图（保留原图展示）</div>
              <div className="img-row">
                {ed.questionImageUrl && (
                  <div className="img-thumb">
                    <img src={imgSrc(ed.questionImageUrl)} alt="题目图" />
                    <button onClick={() => setEditing({ ...ed, questionImageUrl: '' })}>×</button>
                  </div>
                )}
                <button className="upload-btn" onClick={() => pickImage('q')} disabled={uploading === 'q'}>
                  {uploading === 'q' ? <Spin /> : <><I n="camera" size={22} />拍照/上传</>}
                </button>
              </div>
              {ed.questionImageUrl && (
                <button className="mini-btn" onClick={doOcr} disabled={ocrBusy}>
                  {ocrBusy ? '识别中…' : '识别文字填入下方'}
                </button>
              )}
            </div>
            <div style={{ marginBottom: 10 }}>
              <button className={'math-toggle' + (mathOpen ? ' on' : '')}
                style={{ width: '100%', height: 40, borderRadius: 'var(--radius-sm)' }}
                onClick={() => setMathOpen(!mathOpen)} aria-pressed={mathOpen}>
                ∑ 数学符号盘
              </button>
              <div style={{ display: mathOpen ? 'block' : 'none', marginTop: 8 }}>
                <MathKeyboard
                  onInsert={(s, c) => {
                    const refs = { q: qRef, a: aRef, r: rRef }
                    const vals = { q: ed.questionText, a: ed.answerText || '', r: ed.reason || '' }
                    const keys = { q: 'questionText', a: 'answerText', r: 'reason' } as const
                    insertIntoTextarea(refs[mathField].current, vals[mathField],
                      (v) => setEditing({ ...ed, [keys[mathField]]: v }), s, c)
                  }}
                  onBackspace={() => {
                    const refs = { q: qRef, a: aRef, r: rRef }
                    const vals = { q: ed.questionText, a: ed.answerText || '', r: ed.reason || '' }
                    const keys = { q: 'questionText', a: 'answerText', r: 'reason' } as const
                    deleteBackward(refs[mathField].current, vals[mathField],
                      (v) => setEditing({ ...ed, [keys[mathField]]: v }))
                  }}
                  onClose={() => setMathOpen(false)} />
              </div>
            </div>
            <div className="field">
              <div className="field-label">题目（可选）</div>
              <textarea ref={qRef} className="textarea" value={ed.questionText}
                placeholder="手打或点上方识别文字自动填入"
                onFocus={() => setMathField('q')}
                onChange={(e) => setEditing({ ...ed, questionText: e.target.value })} />
            </div>
            <div className="field">
              <div className="field-label">答案图（可选）</div>
              <div className="img-row">
                {ed.answerImageUrl && (
                  <div className="img-thumb">
                    <img src={imgSrc(ed.answerImageUrl)} alt="答案图" />
                    <button onClick={() => setEditing({ ...ed, answerImageUrl: '' })}>×</button>
                  </div>
                )}
                <button className="upload-btn" onClick={() => pickImage('a')} disabled={uploading === 'a'}>
                  {uploading === 'a' ? <Spin /> : <><I n="image" size={22} />配图</>}
                </button>
              </div>
            </div>
            <div className="field">
              <div className="field-label">正确答案（可选）</div>
              <textarea ref={aRef} className="textarea" style={{ minHeight: 64 }} value={ed.answerText || ''}
                onFocus={() => setMathField('a')}
                onChange={(e) => setEditing({ ...ed, answerText: e.target.value })} />
            </div>
            <div className="field">
              <div className="field-label">错因（可选）</div>
              <textarea ref={rRef} className="textarea" style={{ minHeight: 64 }} value={ed.reason || ''}
                placeholder="比如概念混淆、审题失误，多行详细记录"
                onFocus={() => setMathField('r')}
                onChange={(e) => setEditing({ ...ed, reason: e.target.value })} />
            </div>
            <div className="set-row">
              <span className="sr-label">已掌握</span>
              <button className={'mini-chip' + (ed.mastered ? ' active' : '')}
                onClick={() => setEditing({ ...ed, mastered: !ed.mastered })}>
                {ed.mastered ? '✓ 已掌握' : '未掌握'}
              </button>
            </div>
            <button className="btn" style={{ width: '100%', marginTop: 6 }} onClick={save} disabled={saving}>{saving ? '保存中…' : '保存'}</button>
          </>
        )}
      </Sheet>
      {/* 图片裁剪器：选图后先裁再上传 */}
      {cropSrc && (
        <Cropper src={cropSrc} onDone={onCropDone} onCancel={onCropCancel} />
      )}
      <Toast msg={toastMsg} tkey={toastKey} />
    </div>
  )
}
