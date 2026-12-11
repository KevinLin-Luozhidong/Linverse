import { useEffect, useState } from 'react'
import { I } from './components'
import { canPromptInstall, isIOS, isStandalone, onInstallAvailabilityChange, promptInstall } from './pwa'

// 个人中心「安装 Linverse」卡：能一键装就给按钮，iOS 给图文步骤，
// 已装好就显示已安装。不弹窗、不打扰，只安静待在个人中心。
export default function InstallCard() {
  const [, force] = useState(0)
  const [installed, setInstalled] = useState(isStandalone())

  useEffect(() => onInstallAvailabilityChange(() => force((n) => n + 1)), [])

  if (installed) {
    return (
      <div className="more-card install-card">
        <div className="install-row">
          <span className="sq blue" style={{ width: 36, height: 36, borderRadius: 11 }}><I n="check" size={20} /></span>
          <div>
            <div className="install-title">已安装 Linverse</div>
            <div className="install-sub">正以 App 方式打开，全屏无地址栏</div>
          </div>
        </div>
      </div>
    )
  }

  return (
    <div className="more-card install-card">
      <div className="install-row">
        <span className="sq blue" style={{ width: 36, height: 36, borderRadius: 11 }}><I n="download" size={20} /></span>
        <div>
          <div className="install-title">安装 Linverse</div>
          <div className="install-sub">装到主屏幕/桌面，像 App 一样全屏打开</div>
        </div>
      </div>
      {canPromptInstall() ? (
        <button
          className="install-btn"
          onClick={async () => {
            if (await promptInstall()) setInstalled(true)
          }}
        >
          安装到{isIOS() ? '主屏幕' : '这台设备'}
        </button>
      ) : isIOS() ? (
        <ol className="install-steps">
          <li>点 Safari 底部的「分享」按钮 <I n="share" size={15} /></li>
          <li>在菜单里选「添加到主屏幕」</li>
          <li>点右上角「添加」，桌面上就多了一个 Linverse</li>
        </ol>
      ) : (
        <div className="install-hint">
          在浏览器菜单里找「安装应用」或「添加到主屏幕」，即可装到这台设备。
        </div>
      )}
    </div>
  )
}
