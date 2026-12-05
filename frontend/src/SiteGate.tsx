import { useState } from 'react'
import { siteVerify, setPid, setProfileToken, clearPid, getPid, getProfileToken, listProfiles, ownerRecoveryPreview, ownerRecover } from '@api'

// 访问密码门：全屏密码输入页。
// 主人先在"设置 → 访问密码"里定好密码，再把密码告诉朋友；朋友打开网址先过这道门。
// 找回账号：进门的时候就能输入账号 ID 恢复，不用邮箱、不用进应用里翻设置。
// 两种办法：①凭访问密码 + 账号 ID + 恢复密钥；②所有者帮找回（访问密码 + 账号 ID + 所有者密码）。
// 恢复发生在自动建号之前，不会再造一个空号。
// 门上不列出账号：公开入口列出账号等于告诉别人有哪些账号 ID 能试。
export default function SiteGate({ onPass }: { onPass: () => void }) {
  const [pw, setPw] = useState('')
  const [err, setErr] = useState('')
  const [busy, setBusy] = useState(false)
  const [mode, setMode] = useState<'enter' | 'recover'>('enter')
  const [recMethod, setRecMethod] = useState<'key' | 'owner'>('key')
  const [recId, setRecId] = useState('')
  const [recToken, setRecToken] = useState('')
  const [recOwnerPw, setRecOwnerPw] = useState('')
  const [recPreview, setRecPreview] = useState<{ id: number; name: string; lastUsedAt: string } | null>(null)

  const submit = async () => {
    const p = pw.trim()
    if (!p || busy) return
    setBusy(true)
    setErr('')
    try {
      await siteVerify(p) // 成功后服务端把凭证种成 httpOnly cookie，后续请求浏览器自动带上
      onPass()
    } catch (e) {
      setErr(e instanceof Error ? e.message : '密码不对，再试一次')
    } finally {
      setBusy(false)
    }
  }

  // 找回账号（恢复密钥）：先过访问密码门拿 cookie，再凭 ID + 恢复密钥认账号；
  // 认到了才进站，认不到就把本机原来的账号恢复回去、留在门上，不建新号。
  const submitRecover = async () => {
    const p = pw.trim()
    const id = recId.trim()
    const token = recToken.trim()
    if (!p || !id || !token) {
      if (!p) setErr('请输入访问密码')
      else setErr('请输入账号 ID 和恢复密钥')
      return
    }
    if (busy) return
    // 先记下本机原来的账号：找回失败要恢复回去，不能直接清空——
    // 清空了本机就丢了当前账号，下次进站会自动再造一个空号。
    const previousId = getPid()
    const previousToken = previousId ? getProfileToken(previousId) : ''
    setBusy(true)
    setErr('')
    try {
      await siteVerify(p)
      setPid(id)
      setProfileToken(token, id)
      const ps = await listProfiles()
      if (!ps.some((x) => String(x.id) === String(id))) throw new Error('账号 ID 或恢复密钥不正确')
      onPass()
    } catch (e) {
      setProfileToken('', id)
      if (previousId) {
        setPid(previousId)
        setProfileToken(previousToken, previousId)
      } else {
        clearPid()
      }
      setErr(e instanceof Error ? e.message : '找回失败')
    } finally {
      setBusy(false)
    }
  }

  // 所有者帮找回：先预览确认是哪个账号，再发新凭证切换过去。
  // 预览不改本机凭证；只有确认恢复成功后才切换。
  const doOwnerPreview = async () => {
    const p = pw.trim()
    const id = recId.trim()
    const opw = recOwnerPw.trim()
    if (!p) { setErr('请输入访问密码'); return }
    if (!id) { setErr('请输入要找回的账号 ID'); return }
    if (!opw) { setErr('请输入所有者密码'); return }
    if (busy) return
    setBusy(true)
    setErr('')
    try {
      await siteVerify(p)
      const pv = await ownerRecoveryPreview(id, opw)
      setRecPreview(pv)
    } catch (e) {
      setErr(e instanceof Error ? e.message : '预览失败')
    } finally {
      setBusy(false)
    }
  }
  const doOwnerRecover = async () => {
    if (!recPreview || busy) return
    const opw = recOwnerPw.trim()
    setBusy(true)
    setErr('')
    try {
      const r = await ownerRecover(String(recPreview.id), opw)
      setPid(String(r.id))
      setProfileToken(r.authToken, String(r.id))
      onPass()
    } catch (e) {
      setErr(e instanceof Error ? e.message : '恢复失败')
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="gate">
      <img className="gate-icon" src="/apple-touch-icon.png" alt="Linverse" />
      <div className="gate-title">Linverse</div>
      {mode === 'enter' ? (<>
        <div className="gate-sub">输入访问密码进入</div>
        <input
          className="input gate-input" type="password" placeholder="访问密码"
          value={pw} onChange={(e) => setPw(e.target.value)}
          onKeyDown={(e) => { if (e.key === 'Enter') submit() }}
          autoFocus
        />
        {err && <div className="gate-err">{err}</div>}
        <button className="btn gate-btn" onClick={submit} disabled={busy}>
          {busy ? '验证中…' : '进入'}
        </button>
        <button className="btn btn-ghost gate-btn" style={{ marginTop: 10 }}
          onClick={() => { setMode('recover'); setErr('') }}>
          找回账号
        </button>
      </>) : (<>
        <div className="gate-sub">找回账号：输入账号 ID 恢复，不用邮箱</div>
        <div className="seg" style={{ marginBottom: 12 }}>
          <button className={recMethod === 'key' ? 'on' : ''}
            onClick={() => { setRecMethod('key'); setRecPreview(null); setErr('') }}>恢复密钥</button>
          <button className={recMethod === 'owner' ? 'on' : ''}
            onClick={() => { setRecMethod('owner'); setRecPreview(null); setErr('') }}>所有者帮找回</button>
        </div>
        <input
          className="input gate-input" type="password" placeholder="访问密码"
          value={pw} onChange={(e) => setPw(e.target.value)}
          onKeyDown={(e) => { if (e.key === 'Enter') recMethod === 'key' ? submitRecover() : doOwnerPreview() }}
          autoFocus
        />
        <input
          className="input gate-input" style={{ marginTop: 8 }} placeholder="账号 ID"
          value={recId} onChange={(e) => { setRecId(e.target.value); setRecPreview(null) }}
          onKeyDown={(e) => { if (e.key === 'Enter') recMethod === 'key' ? submitRecover() : doOwnerPreview() }}
        />
        {recMethod === 'key' ? (<>
          <input
            className="input gate-input" style={{ marginTop: 8 }} type="password" placeholder="恢复密钥" autoComplete="off"
            value={recToken} onChange={(e) => setRecToken(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter') submitRecover() }}
          />
          {err && <div className="gate-err">{err}</div>}
          <button className="btn gate-btn" onClick={submitRecover} disabled={busy}>
            {busy ? '验证中…' : '验证并恢复账号'}
          </button>
        </>) : (<>
          <input
            className="input gate-input" style={{ marginTop: 8 }} type="password" placeholder="所有者密码" autoComplete="off"
            value={recOwnerPw} onChange={(e) => setRecOwnerPw(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter') doOwnerPreview() }}
          />
          {err && <div className="gate-err">{err}</div>}
          <button className="btn gate-btn" onClick={doOwnerPreview} disabled={busy}>
            {busy ? '查询中…' : '预览要找回的账号'}
          </button>
          {recPreview && (
            <div className="field" style={{ marginTop: 10 }}>
              <div style={{ fontSize: 'calc(14px * var(--fss))', lineHeight: 1.6 }}>
                将切换到账号 ID {recPreview.id}（{recPreview.name}），
                最近使用 {new Date(recPreview.lastUsedAt).toLocaleString('zh-CN')}。
                <span style={{ color: 'var(--red)' }}>切换后当前账号会退出。</span>
              </div>
              <button className="btn" style={{ width: '100%', marginTop: 8 }} disabled={busy} onClick={doOwnerRecover}>
                {busy ? '恢复中…' : '确认恢复并切换'}
              </button>
            </div>
          )}
        </>)}
        <button className="btn btn-ghost gate-btn" style={{ marginTop: 10 }}
          onClick={() => { setMode('enter'); setErr(''); setRecPreview(null) }}>
          返回
        </button>
      </>)}
    </div>
  )
}
