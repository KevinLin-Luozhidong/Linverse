// PWA 安装与离线：注册 Service Worker、接住浏览器的「安装」事件。
// 安卓 Chrome / 桌面 Chrome、Edge 会发 beforeinstallprompt，先存下来，
// 等用户在个人中心点「安装」时再弹出，不打扰正在学习的人。
// iOS Safari 没有这个事件，只能引导用户走「分享 → 添加到主屏幕」。

type InstallPromptEvent = Event & {
  prompt: () => Promise<void>
  userChoice: Promise<{ outcome: 'accepted' | 'dismissed' }>
}

let deferred: InstallPromptEvent | null = null
const listeners = new Set<() => void>()

function notify() {
  listeners.forEach((fn) => fn())
}

// 是否已经装好、正以独立 App 方式打开（无浏览器地址栏）
export function isStandalone(): boolean {
  return (
    window.matchMedia('(display-mode: standalone)').matches ||
    (navigator as unknown as { standalone?: boolean }).standalone === true
  )
}

// 是否 iPhone/iPad 的 Safari（iPad 新版伪装成 Mac，用触摸点数区分）
export function isIOS(): boolean {
  const ua = navigator.userAgent
  return /iPhone|iPad|iPod/.test(ua) || (ua.includes('Macintosh') && navigator.maxTouchPoints > 1)
}

export function canPromptInstall(): boolean {
  return deferred !== null
}

export function onInstallAvailabilityChange(fn: () => void): () => void {
  listeners.add(fn)
  return () => listeners.delete(fn)
}

// 弹出系统安装框；返回用户是否接受
export async function promptInstall(): Promise<boolean> {
  if (!deferred) return false
  const evt = deferred
  deferred = null
  notify()
  await evt.prompt()
  const choice = await evt.userChoice
  return choice.outcome === 'accepted'
}

// 入口调用一次：接安装事件 + 注册 Service Worker（仅正式构建，开发时不缓存）
export function initPwa() {
  window.addEventListener('beforeinstallprompt', (e) => {
    e.preventDefault()
    deferred = e as InstallPromptEvent
    notify()
  })
  window.addEventListener('appinstalled', () => {
    deferred = null
    notify()
  })
  if (import.meta.env.PROD && 'serviceWorker' in navigator) {
    window.addEventListener('load', () => {
      navigator.serviceWorker.register('/sw.js').catch(() => {
        // 注册失败不影响正常使用，网站照常打开
      })
    })
  }
}
