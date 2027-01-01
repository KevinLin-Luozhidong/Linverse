# 2027-01-01 系统 Paste 光标锚点检查点

工作分支 `stage1-flutter-wip`。本批约 05:41–05:48 UTC；仅本地工作树，不提交、不部署、不改 frontend/。F1 的 web/index.html、web/manifest.json 与新增 apple-touch-icon-180.png 保持原状。动手前 tracked diff 备份：`/tmp/linverse-before-caret-20270101.diff`。

## 查证依据（离线）

项目 `.dart_tool/package_config.json` 指向 `/home/hatch/workspace/tools/flutter`，版本 3.50.4。以下路径均相对此 SDK 的 `engine/src/flutter/lib/web_ui/lib/src/engine/`，是本地 SDK 证据，不等于对当前线上编译产物版本的鉴定：

- `view_embedder/dom_manager.dart:18–44,54–59`：`flutter-view` 的 light DOM 子节点 `flt-text-editing-host` 与 `flt-glass-pane`、`flt-semantics-host` 并列，画布位于 glass pane 的 shadow root；编辑元素不在该画布 shadow root 内。
- `text_editing/text_editing.dart:69–108,175–195,2801`：引擎编辑 input/textarea 有 `flt-text-editing` class；普通编辑元素插入当前 view 的 editing host；absolute，left/top 为 0，margin/padding/border 为 0，文字、背景和原生 caret 透明。不是简单 display:none 的 input。
- 同文件 `:1386–1424,2043–2085,2107`：普通几何使用全局变换；iOS 聚焦时暂移至 -9999，然后等待 100ms 再定位，以避免键盘自动滚动。
- 同文件 `:2542–2549`：Web 的 `TextInput.setCaretRect` 是 no-op。`:2996–3016`：引擎将整个编辑框的 width/height 和 matrix transform 写入 DOM，并不提供系统粘贴菜单锚点设置接口。
- `clipboard.dart:106–108`：读取直接调用 `navigator.clipboard.readText()`，没有坐标或 above 参数。

因此：隐藏编辑元素位置可能影响 Safari 原生 UI 是本次修复的待实机验证假设；本地证据不能证明它一定影响权限气泡，也不能证明完全无关。没有联网、没有凭空声称 Safari 支持指定气泡方向。

## 修改

- `lib/auth/auth_form.dart`：保留所有原资格检查和 selection 替换逻辑。在同一次 tap 的读取前同步获取 `RenderEditable.getLocalRectForCaret`，以完整 `getTransformTo(null)` 转换为 Flutter view 逻辑坐标；传入 view 的逻辑尺寸。顺序为 hideToolbar → 资格检查 → 测量 → align → Clipboard.getData → finally restore。无 await/frame 延迟，避免主动消耗用户激活窗口。邮箱、密码、验证码共用此入口。
- `lib/platform/clipboard_anchor.dart`：条件导入、测试注入回调。非 Web 实现为空操作，不引用 DOM。
- `lib/platform/clipboard_anchor_web.dart`：只处理当前 activeElement，且必须是带 Flutter 编辑 class 的 input/textarea；按其所属 flutter-view 的 boundingClientRect 计算 CSS 像素位置和缩放，不重复乘 DPR，也不叠加 scrollY/visualViewport.offsetTop（boundingClientRect 与 CSS transform 采用同一坐标系）。仅在现有 transform 前叠加平移，将编辑元素左上角临时对齐 caret 左上角。
- 不移动/重建 DOM、不调用 focus/blur/scroll、不改 value、selection、字体、尺寸、position；相较重挂载、缩成 1px 或重新聚焦，降低键盘收起、缩放和编辑滚动风险。保存/恢复 transform 的值及 priority，不整份回写 style；引擎如已更新 transform，则不覆盖新几何。恢复幂等。
- Promise 成功、空值、拒绝/异常通过 finally 恢复；Flutter 失焦/切标签/收键盘/销毁通过原资格清理同步撤销；DOM blur、视口 resize/scroll、页面 visibilitychange 也撤销，避免 Promise 尚未结束时遗留偏移。
- `test/auth_test.dart`：现有 Android/iOS 首点 reads=0、再点 reads=1 测试增加 caret/viewSize 精确断言及 align → read → restore 顺序，等待读取期间不重入；新增拒绝时恢复；桌面测试禁止调用 anchor。保留非空插入/选区替换、键盘稳定资格、密码及验证码 6 位等既有回归。

## 风险与未闭环（重要）

这是候选定位修复，不是“已保证气泡在上方”的交付。系统权限 UI 最终位置和方向由 Safari 决定，Flutter/Web API 没有 force-above 参数；桌面或 Android 测试不能证明 iOS 气泡行为。

1. 保持 input/textarea 原尺寸和原 selection 意味着这里只移动元素边界，不重建其原生文本 caret；非空文字、密码掩码、长文本内部横向滚动、非折叠选区时，原生 caret 未必与元素左上角重合。如果 Safari 锚定原生 caret 而非元素框，本方案仍可能偏移。为了不破坏输入行为，没有篡改 DOM selection 或字体来伪造锚点。
2. 引擎后续 geometry 更新可以覆盖临时 transform；不加 MutationObserver 抢写，避免与引擎竞争导致跳动。Safari 也可能直接按触摸事件位置或使用自己的 UI 策略定位，移动元素可能无效。
3. CSS transform 不参与正常文档流，不主动滚动，但仍不能离线保证 Safari 对聚焦元素变换不会自动平移视口，或边缘处 transformed overflow 不改变可滚动范围。收到 viewport 变动立即恢复，不据此宣称零滚动已实测。
4. 默认全屏 Flutter view 支持；带祖先 CSS 旋转/斜切或复杂 transform 的嵌入场景没有验证。semantics 模式若编辑元素不是 Flutter class 的当前 activeElement，则安全跳过，读取仍保持原行为。
5. 用户在系统菜单取消而浏览器既不 settle Promise 也不发送 blur/viewport/visibility 事件时，网页无法直接获知取消；下一次资格清理或页面销毁可撤销。没有引入任意超时去提前打断系统菜单。

若真机显示元素已对齐但气泡仍乱跑，应撤回该候选定位假设，不继续硬调 CSS。最近的系统级备选是让真正可见的原生 DOM input/textarea 承担输入并使用 Safari 自带选区/Paste 菜单（不是网站按钮）；它涉及 Flutter 平台视图、原站外观、密码/验证码及首点行为重验，而且系统仍可因边缘空间不足改在下方，不能承诺绝对 above。本批没有擅自替换输入组件。

## 验证与交接

- 对本次 4 个 Dart 源文件和 auth_test 做静态分析：No issues found。`/tmp/linverse-caret-analyze-final.log`。
- 标准 flutter test 入口试跑被 SDK 只读拒绝，尚未执行用例：`engine.stamp.tmp`、`engine.realm` 无法写入；绕过启动 shell 直接运行 flutter_tools.snapshot 也因 `cache/libimobiledevice.stamp` 只读退出。日志 `/tmp/linverse-caret-auth-test.log`、`/tmp/linverse-caret-auth-test-direct.log`。没有修改 SDK 或规避沙箱权限。
- VM 复跑：在 flutter_app/ 执行 `flutter test --no-pub test/auth_test.dart`。
- 无真机 Safari 与本次录屏访问权限；未截图、未生成假气泡截图，也没有用 CanvasKit/桌面截图冒充系统级气泡验收。P0：系统菜单光标上方、随点随走和无滚动/缩放/键盘扰动均待 iPhone 实测；P1 未新增视觉设计，尚无平台截图差异登记。功能测试与静态分析不能替代此门禁。
- 实机检查：390×844 深浅主题，登录/注册/找回/账号安全，邮箱/密码/验证码；首次点击零读取，键盘稳定后再点空 caret、非空中段、长文本末尾、带选区；确认/取消/拒绝、读取中切框/收键盘/切标签/返回；屏幕右边缘与键盘上边缘重点观察。需要录屏证明系统 Paste 位置、页面 scrollX/Y/visualViewport 无异常、输入/6 位限制不回归。
