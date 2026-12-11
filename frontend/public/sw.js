// Linverse Service Worker：让网站能装到主屏幕/桌面，离线时不白屏。
//
// 缓存策略（为什么这样选）：
// - 页面导航 network-first：永远先拿最新版外壳，用户不会卡在旧版；
//   断网才回退到离线提示页。index.html 本身不进缓存，避免旧外壳
//   引用已被新部署替换掉的带哈希资源文件。
// - 静态资源（带哈希的 JS/CSS、图片、字体）stale-while-revalidate：
//   先用缓存秒开，后台悄悄更新；文件名带哈希，新版是新文件，不会串版。
// - /api/、非 GET、跨域请求一律不碰：问答、鉴权、站点门全部直连网络，
//   绝不缓存，避免拿到过期答案或串账号。
const CACHE = 'linverse-shell-v1'
const PRECACHE = ['/offline.html', '/manifest.webmanifest', '/icon-192.png', '/icon-512.png']

self.addEventListener('install', (e) => {
  e.waitUntil(
    caches.open(CACHE).then((c) => c.addAll(PRECACHE)).then(() => self.skipWaiting()),
  )
})

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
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

  // 静态资源：先缓存秒开，后台更新
  const isStatic =
    ['script', 'style', 'image', 'font', 'manifest'].includes(req.destination) ||
    url.pathname.startsWith('/assets/') ||
    url.pathname.startsWith('/fonts/')
  if (!isStatic) return

  e.respondWith(
    caches.open(CACHE).then(async (cache) => {
      const hit = await cache.match(req)
      const network = fetch(req)
        .then((res) => {
          if (res.ok) cache.put(req, res.clone())
          return res
        })
        .catch(() => hit)
      return hit || network
    }),
  )
})
