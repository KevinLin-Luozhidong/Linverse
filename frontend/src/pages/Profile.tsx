import { useEffect, useRef, useState } from 'react'
import { I, Toast, Spin, useToast} from '../components'
import Cropper from '../Cropper'
import InstallCard from '../InstallCard'
import { getStats, getBadges, listProfiles, setAvatar, uploadImage, imgSrc, checkin, checkinDateKey, isCheckedInToday, accountPasswordStatus, type Stats, type Badge } from '@api'

// 个人中心：按正式版深色稿重做——头像区 + 双栏统计卡 + 7 天打卡 + 横向徽章 + 更多区
// 徽章解锁以后端为准，阈值兜底保证演示/离线也能亮

// 徽章定义：图标、配色、后端 id 映射、数值阈值兜底、未解锁时的进度文案
const BADGE_DEFS = [
  {
    key: 'first', icon: 'star4' as const, color: '#3b82f6', ids: ['first-mistake'],
    name: '初露锋芒', desc: '完成第 1 道题',
    statUnlock: (s: Stats) => s.mistakeCount >= 1,
    progress: (_s: Stats) => null as string | null,
  },
  {
    key: 'streak7', icon: 'flame' as const, color: '#f59e0b', ids: ['streak-7'],
    name: '七日连击', desc: '连续打卡 7 天',
    statUnlock: (s: Stats) => s.streakDays >= 7,
    progress: (s: Stats) => `${Math.min(s.streakDays, 7)}/7`,
  },
  {
    key: 'hundred', icon: 'target' as const, color: '#22c55e', ids: ['mistake-50'],
    name: '百题斩', desc: '累计刷题 100 道',
    statUnlock: (s: Stats) => s.mistakeCount >= 100,
    progress: (s: Stats) => `${Math.min(s.mistakeCount, 100)}/100`,
  },
  {
    key: 'hunter', icon: 'notebook' as const, color: '#3b82f6', ids: [] as string[],
    name: '错题猎手', desc: '收集错题 20 道',
    statUnlock: (s: Stats) => s.mistakeCount >= 20,
    progress: (s: Stats) => `${Math.min(s.mistakeCount, 20)}/20`,
  },
  {
    key: 'night', icon: 'moon' as const, color: '#94a3b8', ids: [] as string[],
    name: '夜之学者', desc: '夜间学习 10 次',
    statUnlock: (_s: Stats) => false,
    progress: (_s: Stats) => null as string | null,
  },
  {
    key: 'peak', icon: 'crown' as const, color: '#94a3b8', ids: [] as string[],
    name: '登峰造极', desc: '累计刷题 1000 道',
    statUnlock: (s: Stats) => s.mistakeCount >= 1000,
    progress: (s: Stats) => `${Math.min(s.mistakeCount, 1000)}/1000`,
  },
]

// 星期中文：0=周日
const DOW = ['日', '一', '二', '三', '四', '五', '六']

export default function Profile({ profileId, onOpenSettings, onOpenReport, active = true }: {
  profileId: string | null
  onOpenSettings: (view?: 'menu' | 'profile' | 'accounts' | 'password') => void
  onOpenReport: () => void
  active?: boolean
}) {
  const [stats, setStats] = useState<Stats | null>(null)
  const [badges, setBadges] = useState<Badge[]>([])
  const [name, setName] = useState('')
  const [avatar, setAvatarUrl] = useState('')
  const [uploadingAvatar, setUploadingAvatar] = useState(false)
  const avatarInput = useRef<HTMLInputElement>(null)
  const [mastered, setMastered] = useState(0)
  const [totalMistakes, setTotalMistakes] = useState(0)
  const [toastMsg, toastKey, setToast] = useToast()
  const [cropSrc, setCropSrc] = useState('')
  // 统计加载失败：以前只有骨架屏 + 一闪而过的 toast，失败后骨架永远不消失；
  // 现在失败原因常驻 + 重试按钮，打卡按钮也放进失败块（打卡本身不需要统计先加载）。
  const [statsError, setStatsError] = useState('')
  const [reloadKey, setReloadKey] = useState(0)
  // 每日打卡：与词典生词本共用同一个本地标记，两边状态一致；标记按账号隔离，
  // 以前是全局一个键，A 打卡后 B 也显示已打卡。
  // 后端同一天重复打卡只记一次（UNIQUE 约束），另一页按钮状态没来得及同步也无害
  const [checkinDone, setCheckinDone] = useState(() => isCheckedInToday(profileId))
  // 切换账号后重算打卡状态（页面常驻挂载，useState 只初始化一次不够）
  useEffect(() => { setCheckinDone(isCheckedInToday(profileId)) }, [profileId])
  // 账号密码状态：没设密码时才显示提示横幅；已设密码时不显示（null = 还没查到）
  // 个人中心页常驻挂载（切页只显隐不卸载），只依赖 profileId 不够：
  // 在设置页设完密码回来，横幅还停在旧状态。切回本页时（active 变 true）重拉一次。
  const [acctPwSet, setAcctPwSet] = useState<boolean | null>(null)
  useEffect(() => {
    if (!profileId) { setAcctPwSet(null); return }
    if (!active) return
    accountPasswordStatus(profileId).then((s) => setAcctPwSet(s.passwordSet)).catch(() => setAcctPwSet(null))
  }, [profileId, active])
  const [checkinBusy, setCheckinBusy] = useState(false)
  const doCheckin = async () => {
    if (!profileId || checkinBusy || checkinDone) return
    setCheckinBusy(true)
    // 乐观更新：点了立刻变「已打卡」+ 统计先 +1，不等接口回来
    // （冷启动时接口要几秒，以前按钮一直停在「打卡中…」像卡死）；
    // 接口失败再回滚按钮/统计/本地标记并提示。连续天数口径：
    // 今天未打卡时后端 streak 从昨天数，所以乐观值 = streak+1（0 变 1）。
    const today = new Date().toISOString().slice(0, 10)
    const prevStats = stats
    setCheckinDone(true)
    localStorage.setItem(checkinDateKey(profileId), today)
    if (prevStats) {
      setStats({
        ...prevStats,
        streakDays: prevStats.streakDays + 1,
        checkinDays: prevStats.checkinDays + 1,
        recentCheckins: prevStats.recentCheckins?.includes(today)
          ? prevStats.recentCheckins
          : [...(prevStats.recentCheckins || []), today],
      })
    }
    try {
      await checkin(profileId)
      setToast('打卡成功')
      // 打完立刻重拉统计校准乐观值，让连续天数和 7 天圆点以服务端为准
      getStats(profileId).then(setStats).catch(() => {})
    } catch (e) {
      setCheckinDone(false)
      if (localStorage.getItem(checkinDateKey(profileId)) === today) {
        localStorage.removeItem(checkinDateKey(profileId))
      }
      if (prevStats) setStats(prevStats)
      setToast(e instanceof Error ? e.message : '打卡失败')
    } finally {
      setCheckinBusy(false)
    }
  }

  useEffect(() => {
    if (!profileId) return
    // 切账号先清空旧数据，避免闪一下上个人的信息
    setStats(null); setBadges([]); setName(''); setAvatarUrl(''); setTotalMistakes(0); setMastered(0); setStatsError('')
    // 秒开：先从本地缓存恢复上次的数据立刻渲染，后台再静默刷新
    // （Vercel 无服务器冷启动时要几秒，不能让用户干等）
    const ck = (k: string) => `linverse.cache.${profileId}.${k}`
    try {
      const cs = localStorage.getItem(ck('stats'))
      if (cs) setStats(JSON.parse(cs))
      const cb = localStorage.getItem(ck('badges'))
      if (cb) setBadges(JSON.parse(cb))
      const cn = localStorage.getItem(ck('name'))
      if (cn) setName(cn)
      const ca = localStorage.getItem(ck('avatar'))
      if (ca) setAvatarUrl(ca)
      const cm = localStorage.getItem(ck('mistakes'))
      if (cm) {
        const parsed = JSON.parse(cm) as { mastered?: boolean }[] | { total: number; mastered: number }
        // 兼容两种缓存格式：旧版存的是 mastered 标记数组，新版直接存总数/已掌握数
        if (Array.isArray(parsed)) {
          setTotalMistakes(parsed.length)
          setMastered(parsed.filter((m) => m.mastered).length)
        } else {
          setTotalMistakes(parsed.total)
          setMastered(parsed.mastered)
        }
      }
    } catch { /* 缓存坏了就忽略，走网络 */ }
    // 后台刷新：拿到新数据后更新界面 + 覆盖缓存
    // 已掌握 x/y 直接取统计接口的聚合计数，不再全量拉错题列表（省一次大数据请求）
    getStats(profileId).then((s) => {
      setStats(s)
      setTotalMistakes(s.mistakeCount)
      if (typeof s.masteredMistakeCount === 'number') {
        setMastered(s.masteredMistakeCount)
        try { localStorage.setItem(ck('mistakes'), JSON.stringify({ total: s.mistakeCount, mastered: s.masteredMistakeCount })) } catch {}
      }
      try { localStorage.setItem(ck('stats'), JSON.stringify(s)) } catch {}
    }).catch((e) => {
      setToast(e instanceof Error ? e.message : '加载失败')
      setStatsError(e instanceof Error ? e.message : '加载失败')
    })
    getBadges(profileId).then((b) => {
      setBadges(b)
      try { localStorage.setItem(ck('badges'), JSON.stringify(b)) } catch {}
    }).catch(() => {})
    listProfiles().then((ps) => {
      // 同 App.tsx：数据库 id 可能是数字，比较前统一转字符串
      const me = ps.find((p) => String(p.id) === String(profileId))
      if (me) {
        setName(me.name)
        try { localStorage.setItem(ck('name'), me.name) } catch {}
        if (me.avatar_url) {
          setAvatarUrl(me.avatar_url)
          try { localStorage.setItem(ck('avatar'), me.avatar_url) } catch {}
        }
      }
    }).catch(() => {})
    // （已掌握 x/y 已由上面的 getStats 聚合计数提供，不再全量拉错题列表）
  }, [profileId, reloadKey])

  // 徽章是否解锁：后端状态优先，数值阈值兜底
  const unlockedOf = (b: (typeof BADGE_DEFS)[number], s: Stats) =>
    b.ids.some((id) => badges.find((x) => x.id === id)?.unlocked) || b.statUnlock(s)

  // 最近 7 天（含今天）：按连续打卡天数点亮最近的几天
  const weekDays = Array.from({ length: 7 }, (_, i) => {
    const d = new Date()
    d.setDate(d.getDate() - (6 - i))
    return d
  })
  // 按真实打卡日期点亮，不再按连续天数估算
  const recentSet = new Set((stats?.recentCheckins || []) as string[])
  const isLit = (d: Date) => {
    const k = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
    return recentSet.has(k)
  }

  const unlockedCount = stats ? BADGE_DEFS.filter((b) => unlockedOf(b, stats)).length : 0
  const avatarChar = (name || '我').slice(0, 1)

  // 换头像：选图 → 裁剪（可直接用原图）→ 上传到 Supabase → 存到账号上
  const changeAvatar = async (f: File | undefined) => {
    if (!f || !profileId) return
    setCropSrc(URL.createObjectURL(f))
  }
  const onCropDone = async (blob: Blob) => {
    const url = cropSrc
    setCropSrc('')
    if (url) URL.revokeObjectURL(url)
    if (!profileId) return
    setUploadingAvatar(true)
    try {
      const upUrl = await uploadImage(new File([blob], 'avatar.jpg', { type: 'image/jpeg' }))
      await setAvatar(profileId, upUrl)
      setAvatarUrl(upUrl)
      try { localStorage.setItem(`linverse.cache.${profileId}.avatar`, upUrl) } catch {}
      setToast('头像已更换')
    } catch (e) {
      setToast(e instanceof Error ? e.message : '上传失败')
    } finally {
      setUploadingAvatar(false)
    }
  }
  const onCropCancel = () => {
    if (cropSrc) URL.revokeObjectURL(cropSrc)
    setCropSrc('')
  }
  const copyId = async () => {
    if (!profileId) return
    try {
      await navigator.clipboard.writeText(profileId)
      setToast('账号 ID 已复制，换设备时凭它找回')
    } catch {
      setToast('复制失败，长按手动复制')
    }
  }

  return (
    <div className="me-sec">
      {/* 顶部：圆形头像（点一下换头像） + 个人中心/昵称 */}
      <div className="me-top">
        <button className="me-avatar" onClick={() => { if (!uploadingAvatar) avatarInput.current?.click() }}
          aria-label="更换头像" style={{ padding: 0, overflow: 'hidden', border: 0, cursor: uploadingAvatar ? 'default' : 'pointer', opacity: uploadingAvatar ? 0.6 : 1 }}>
          {avatar
            ? <img src={imgSrc(avatar)} alt="头像" style={{ width: '100%', height: '100%', objectFit: 'cover' }} />
            : uploadingAvatar ? <Spin /> : avatarChar}
        </button>
        <input ref={avatarInput} type="file" accept="image/*" style={{ display: 'none' }}
          onChange={(e) => { changeAvatar(e.target.files?.[0]); e.target.value = '' }} />
        <div className="me-id">
          <div className="me-kicker">个人中心</div>
          {/* 点名字直接进“个人资料”改名 */}
          <button className="me-nick" onClick={() => onOpenSettings('profile')} aria-label="改名字"
            style={{ background: 'none', border: 0, padding: 0, cursor: 'pointer', display: 'inline-flex', alignItems: 'center', gap: 8, fontFamily: 'inherit' }}>
            {name || '我'}
            <span style={{ color: 'var(--ink3)', display: 'inline-flex' }}><I n="edit" size={16} /></span>
          </button>
        </div>
      </div>

      {/* 账号 ID：本浏览器认的就是它，换设备时输入它找回 */}
      {profileId && (
        <button className="me-idrow" onClick={copyId} aria-label="复制账号 ID">
          <span className="me-idtext">账号 ID {profileId}</span>
          <span className="me-idcopy"><I n="copy" size={13} />复制</span>
        </button>
      )}

      {/* 没设账号密码才提示：换设备要靠账号 ID 加密码登录；已设密码不显示 */}
      {profileId && acctPwSet === false && (
        <div style={{ marginTop: 10, padding: '10px 12px', borderRadius: 12, background: 'var(--blue-soft)', color: 'var(--ink2)', fontSize: 'calc(13px * var(--fss))', lineHeight: 1.6 }}>
          给账号设个密码，换设备时用账号 ID 加密码就能登录
          <button onClick={() => onOpenSettings('password')}
            style={{ background: 'none', border: 0, padding: 0, marginLeft: 4, color: 'var(--blue)', fontSize: 'inherit', cursor: 'pointer', textDecoration: 'underline' }}>
            去设置账号密码
          </button>
        </div>
      )}

      {!stats ? (statsError ? (
        // 加载失败：以前只有骨架屏，失败后骨架永远不消失；现在原因常驻 + 重试，
        // 打卡按钮也放这里（打卡本身不需要统计先加载，统计挂了也能打卡）。
        <div style={{ textAlign: 'center', padding: '40px 20px' }}>
          <div style={{ color: 'var(--red)', fontSize: `calc(14px * var(--fss))` }}>加载失败：{statsError}</div>
          <div style={{ color: 'var(--ink2)', fontSize: `calc(13px * var(--fss))`, marginTop: 8 }}>
            如果是账号问题，先去恢复账号再重试
          </div>
          <div style={{ display: 'flex', gap: 10, justifyContent: 'center', marginTop: 16 }}>
            <button className="btn" onClick={() => setReloadKey((k) => k + 1)}>重试</button>
            <button className="btn btn-ghost" disabled={checkinDone || checkinBusy} onClick={doCheckin}>
              {checkinDone ? '✓ 今日已打卡' : checkinBusy ? '打卡中…' : '先打卡'}
            </button>
          </div>
        </div>
      ) : (
        // 骨架屏：占位块尺寸位置与最终布局一致，数据回来只填文字，布局不跳变
        <div className="me-skel" aria-hidden>
          <div className="me-stat-card"><div className="sk" style={{ height: 84 }} /></div>
          <div className="me-week-card"><div className="sk" style={{ height: 118 }} /></div>
          <div className="me-sec-kicker">成长记录</div>
          <div className="me-sec-title">成就徽章</div>
          <div className="me-badge-row">
            <div className="sk" style={{ flex: '0 0 108px', height: 132, borderRadius: 18 }} />
            <div className="sk" style={{ flex: '0 0 108px', height: 132, borderRadius: 18 }} />
            <div className="sk" style={{ flex: '0 0 108px', height: 132, borderRadius: 18 }} />
          </div>
        </div>
      )) : (<>
        {/* 统计卡 + 打卡卡：手机上 display:contents 上下排（和原来一样），
            桌面 1024px 以上横排并排，不再一列拉满宽屏 */}
        <div className="me-cards">
        {/* 双栏统计卡：连续打卡 / 累计刷题 */}
        <div className="me-stat-card">
          <div className="me-stat">
            <span className="me-stat-ic ic-flame"><I n="flame" size={17} /></span>
            <div className="me-stat-num">{stats.streakDays}</div>
            <div className="me-stat-label">连续打卡</div>
          </div>
          <div className="me-stat-div" />
          <div className="me-stat">
            <span className="me-stat-ic ic-target"><I n="target" size={17} /></span>
            <div className="me-stat-num">{stats.mistakeCount}</div>
            <div className="me-stat-label">累计刷题</div>
          </div>
        </div>

        {/* 最近 7 天学习打卡 */}
        <div className="me-week-card">
          <div className="me-week-head">
            <div>
              <div className="me-week-kicker">最近 7 天</div>
              <div className="me-week-title">学习打卡</div>
            </div>
            <div className="me-mastered">已掌握 {mastered}/{totalMistakes}</div>
          </div>
          <div className="me-dots">
            {weekDays.map((d, i) => (
              <div className="me-day" key={i}>
                <span className={'me-dot' + (isLit(d) ? ' on' : '')} />
                <span className="me-dow">{DOW[d.getDay()]}</span>
              </div>
            ))}
          </div>
          <button className="btn" style={{ width: '100%', marginTop: 12 }}
            disabled={checkinDone || checkinBusy} onClick={doCheckin}>
            {checkinDone ? '✓ 今日已打卡' : checkinBusy ? '打卡中…' : '每日打卡'}
          </button>
        </div>
        </div>{/* me-cards 结束 */}

        {/* 成长记录 / 成就徽章：横向滚动大卡片 */}
        <div className="me-sec-kicker">成长记录</div>
        <div className="me-sec-title">
          成就徽章
          <span className="me-count">{unlockedCount}/6</span>
        </div>
        <div className="me-badge-row">
          {BADGE_DEFS.map((b) => {
            const unlocked = unlockedOf(b, stats)
            const prog = unlocked ? null : b.progress(stats)
            return (
              <div key={b.key} className={'me-badge' + (unlocked ? '' : ' locked')}>
                <div
                  className="me-badge-icon"
                  style={unlocked
                    ? { background: `${b.color}26`, color: b.color }
                    : { background: 'var(--blue-soft)', color: 'var(--ink3)' }}
                >
                  <I n={b.icon} size={20} />
                </div>
                <div className="me-badge-name">{b.name}</div>
                <div className="me-badge-desc">{b.desc}</div>
                <div className={'me-badge-status' + (unlocked ? ' got' : '')}>
                  {unlocked ? '已获得' : prog}
                </div>
              </div>
            )
          })}
        </div>
      </>)}

      {/* 更多区：设置 / 学习报告（我的收藏已挪到 AI 助手左上角抽屉） */}
      <div className="me-sec-title">更多</div>
      <div className="more-card">
        <button className="more-row" onClick={() => onOpenSettings()}>
          <span className="sq gray" style={{ width: 36, height: 36, borderRadius: 11 }}><I n="gear" size={20} /></span>
          设置
          <span className="chev"><I n="chev" size={16} /></span>
        </button>
        <button className="more-row" onClick={onOpenReport}>
          <span className="sq blue" style={{ width: 36, height: 36, borderRadius: 11 }}><I n="chart" size={20} /></span>
          学习报告
          <span className="chev"><I n="chev" size={16} /></span>
        </button>
      </div>
      {/* 安装入口：装到主屏幕/桌面（安卓桌面一键装，iOS 给步骤） */}
      <InstallCard />
      <Toast msg={toastMsg} tkey={toastKey} />
      {cropSrc && (
        <Cropper src={cropSrc} onDone={onCropDone} onCancel={onCropCancel} />
      )}
    </div>
  )
}
