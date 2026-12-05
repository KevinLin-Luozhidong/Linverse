import { useState } from 'react'
import { siteVerify, setPid, setProfileToken, clearPid, getPid, getProfileToken, listProfiles } from '@api'

// 访问密码门：全屏密码输入页。
// 主人先在"设置 → 访问密码"里定好密码，再把密码告诉朋友；朋友打开网址先过这道门。
// 找回账号：进门的时候就能凭访问密码 + 账号 ID + 恢复密钥恢复，不用邮箱、不用进应用里翻设置。
// 恢复发生在自动建号之前，不会再造一个空号。
// 门上不列出账号：公开入口列出账号等于告诉别人有哪些账号 ID 能试。
export default function SiteGate({ onPass }: { onPass: () => void }) {
  const [pw, setPw] = useState('')
  const [err, setErr] = useState('')
  const [busy, setBusy] = useState(false)
  const [mode, setMode] = useState<'enter' | 'recover'>('enter')
  const [recId, setRecId] = useState('')
  const [recToken, setRecToken] = useState('')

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
        <input
          className="input gate-input" type="password" placeholder="访问密码"
          value={pw} onChange={(e) => setPw(e.target.value)}
          onKeyDown={(e) => { if (e.key === 'Enter') submitRecover() }}
          autoFocus
        />
        <input
          className="input gate-input" style={{ marginTop: 8 }} placeholder="账号 ID"
          value={recId} onChange={(e) => setRecId(e.target.value)}
          onKeyDown={(e) => { if (e.key === 'Enter') submitRecover() }}
        />
        <input
          className="input gate-input" style={{ marginTop: 8 }} type="password" placeholder="恢复密钥" autoComplete="off"
          value={recToken} onChange={(e) => setRecToken(e.target.value)}
          onKeyDown={(e) => { if (e.key === 'Enter') submitRecover() }}
        />
        {err && <div className="gate-err">{err}</div>}
        <button className="btn gate-btn" onClick={submitRecover} disabled={busy}>
          {busy ? '验证中…' : '验证并恢复账号'}
        </button>
        <button className="btn btn-ghost gate-btn" style={{ marginTop: 10 }}
          onClick={() => { setMode('enter'); setErr('') }}>
          返回
        </button>
      </>)}
    </div>
  )
}
