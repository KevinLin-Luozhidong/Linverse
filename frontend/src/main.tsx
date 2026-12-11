import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import './styles.css'
// 专业数学排版：KaTeX（根号横线、分数、上下标、化学 mhchem 全交给它，不再手写转换）
import 'katex/dist/katex.min.css'
import 'katex/contrib/mhchem'
import App from './App'
// 访问统计（Vercel Web Analytics，免费 Hobby 档）：在入口注入一次即可
import { inject } from '@vercel/analytics'
inject()
// PWA：接安装事件 + 注册 Service Worker（能装到主屏幕、离线不白屏）
import { initPwa } from './pwa'
initPwa()

// 应用入口：挂载到 #root
createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
)
// React 已接管：撤掉 index.html 里的原生启动屏
;(window as unknown as { __hideSplash?: () => void; __reactBooted?: boolean }).__reactBooted = true
;(window as unknown as { __hideSplash?: () => void }).__hideSplash?.()
