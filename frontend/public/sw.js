// Linverse Service Worker：让网站能装到主屏幕/桌面，离线时不白屏。
//
// 缓存策略（为什么这样选）：
// - 页面导航 network-first：永远先拿最新版外壳，用户不会卡在旧版；
//   断网才回退到离线提示页。index.html 本身不进缓存，避免旧外壳
//   引用已被新部署替换掉的带哈希资源文件。
// - 只缓存应用外壳的静态资源：/assets/（带哈希的 JS/CSS）、/fonts/、
//   图标、离线页。stale-while-revalidate：先用缓存秒开，后台悄悄更新；
//   文件名带哈希，新版是新文件，不会串版。
// - 其余一律直连网络，绝不缓存：/api/（问答、鉴权、站点门）、
//   /uploads/ 等用户图片（多账号共用一台设备时缓存会串图）、
//   非 GET、跨域请求。
const CACHE = 'linverse-shell-v2'
const PRECACHE = ['/offline.html', '/icon-192.png', '/icon-512.png', '/icon-maskable-512.png', '/apple-touch-icon.png']

// 能进缓存的路径白名单：外壳资源目录 + 图标 + 离线页，其余不碰
const isCacheable = (pathname) =>
  pathname.startsWith('/assets/') ||
  pathname.startsWith('/fonts/') ||
  pathname === '/offline.html' ||
  /^\/icon-[\w-]+\.png$/.test(pathname) ||
  pathname === '/apple-touch-icon.png' ||
  pathname === '/favicon-64.png'

self.addEventListener('install', (e) => {
  e.waitUntil(
    caches.open(CACHE).then((c) => c.addAll(PRECACHE)).then(() => self.skipWaiting()),
  )
})

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys()
      // 只清自己前缀的旧缓存，别误删同源其他应用的缓存
      .then((keys) => Promise.all(
        keys.filter((k) => k.startsWith('linverse-') && k !== CACHE).map((k) => caches.delete(k)),
      ))
      .then(() => self.clients.claim()),
  )
})

self.addEventListener('fetch', (e) => {
  const req = e.request
  if (req.method !== 'GET') return
  const url = new URL(req.url)
  if (url.origin !== self.location.origin) return
  if (url.pathname.startsWith('/api/')) return

  // 页面导航：先网络，断网给离线提示页
  if (req.mode === 'navigate') {
    e.respondWith(
      fetch(req).catch(() => caches.match('/offline.html')),
    )
    return
  }

  // 白名单外的资源（用户图片、装饰图等）直连网络，不进缓存
  if (!isCacheable(url.pathname)) return

  // 外壳静态资源：先缓存秒开，后台更新。
  // waitUntil 必须在事件处理同步阶段登记，否则浏览器可能在缓存写完前
  // 就把 Service Worker 杀掉，更新永远写不进去。
  let keepAliveDone
  e.waitUntil(new Promise((resolve) => { keepAliveDone = resolve }))
  e.respondWith(
    (async () => {
      try {
        const cache = await caches.open(CACHE)
        const hit = await cache.match(req)
        const network = fetch(req)
          .then(async (res) => {
            if (res.ok) await cache.put(req, res.clone())
            return res
          })
          .catch(() => hit)
        network.then(keepAliveDone, keepAliveDone)
        return hit || network
      } catch {
        keepAliveDone()
        return fetch(req)
      }
    })(),
  )
})
