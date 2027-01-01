# 2027-01-01 光标透明 DOM Paste 覆盖层检查点

## 状态与边界

- 分支：`stage1-flutter-wip`；本轮主要实现/验证约 07:37–07:48 UTC（约 11 分钟）。只写 `flutter_app/`，未提交、未部署。
- 动手前读取根 AGENTS、auth_form 全文、旧 clipboard_anchor 实现、auth_test 粘贴用例、repair-20270101-caret-paste.md。原有 Flutter tracked diff 备份在 `/tmp/linverse-before-overlay.diff`（空）；现有 `textbook-screening/faq-q7-valence-pending.md` 改动和既存未跟踪文件未修改。
- **这是可供 VM 复测/真机候选构建的代码，不是已验收修复。气泡最终位置仍由 Safari 决定；未完成 iPhone 真机验证，P0 未闭环。**
- 无真机 Safari、系统气泡截图或录屏；并排/叠图/像素差异证据本轮均未取得。不生成假气泡图，不用静态分析或 Widget 测试代替视觉和操作门禁。

## 根因与新机制

用户已在真机证伪 3e5abe0：平移隐藏 `flt-text-editing` 的 transform 不改变用户实际命中的 DOM 节点，不能改变这类系统菜单的交互锚点。旧 align、transform 保存/恢复、测试注入全部移除，没有继续调 transform。

本轮采用用户提供的 WebKit 交互元素 rect 依据：让第二次点光标真实命中一个很小的 DOM 元素，而不是全屏 Flutter 画布。覆盖层是 body 下固定定位、背景透明、无边框、无文字、无阴影、无 tabindex、aria-hidden 的 div；有事件监听器，但没有可见网站按钮。尺寸 44×44 Flutter 逻辑像素，中心与 caret 中心一致；按所属 flutter-view 的边界/缩放转成 CSS 像素，不重复乘 DPR，不把 scrollY 再加进 client 坐标。普通全屏无缩放场景即 44×44 CSS 像素。

只在 **iOS Web** 启用；桌面不创建、不读取。Android Web 和非 Web 移动端继续使用已有 Flutter 点击/Clipboard.getData 路径，不挂 DOM 覆盖层，避免改变 Android 命中、焦点和系统菜单。非 Web 条件实现没有 DOM 导入，覆盖层操作为空、覆盖层专用读取返回 null；Widget 测试显式注入替身与 reader。

资格仍为框已聚焦、键盘高度 >=160、180ms 内高度稳定、非 busy、当前路由、应用活动。DOM 还须可见且 activeElement 是 flutter-view 内的 input/textarea。首点时没有可命中覆盖层；如果键盘尚未稳定，第二点也不会读取。iOS Web 普通 Flutter onTap 不再触发读取：点覆盖区之外仍交给 Flutter 移动光标/选区，而不是整框任意点击都读剪贴板。

## 事件、焦点与用户激活

1. `pointerdown` 仅记录主指针 ID/位置，preventDefault + stopImmediatePropagation，**不读剪贴板**。非主指针使本次候选点击无效。div 不可聚焦，也不调用 focus/blur，因此不主动转移编辑焦点。
2. `touchstart/touchmove/touchend` 显式 passive:false 并 preventDefault；配合 touch-action:none、禁用 selection/callout，阻止这块小区域产生原生拖动、页面滚动/缩放或长按菜单。外部区域不拦截。取消、移动超过 10 CSS px 不粘贴。
3. 使用可信 `pointerup`（并匹配 pointerId、检查编辑元素仍为 activeElement）**同步**调用 AuthState 资格/重入检查，随后同步调用 `navigator.clipboard.readText()`。只在启动读取之后 await 结果。没有 timer、microtask、requestAnimationFrame、await 或重新聚焦夹在手势与 readText 之间。
4. iOS Web 此入口直接调用与 Flutter clipboard strategy 相同的浏览器 primitive，不经过 MethodChannel，消除将来引擎消息分派是否异步的依赖。SDK 本地依据：`engine/src/flutter/lib/web_ui/lib/src/engine/clipboard.dart` 的 ClipboardStrategy.getData 也调用 `_clipboard.readText()`。Android 等旧入口保留 Clipboard.getData。
5. **不依赖 click 存在**：取消 touchstart/pointerdown 的默认行为可能抑制兼容鼠标/click；残留 click/contextmenu 只阻止默认行为与传播，不读取，所以同一次手势不会双读。Pointer Events 的取消默认行为不等于停止后续 pointerup；HTML 用户激活模型把非 mouse 的可信 pointerup 列为 activation-triggering input event，preventDefault 本身不是激活消费 API。这是选择 pointerup 而不是 touchstart 内 readText 或取消后等 click 的设计依据。
6. 上述规范依据不能替代 Safari 动态验证；本轮在线规范抓取没有得到可引用页面，未宣称已独立复核用户提到的 WebKit 源码版本。仍需真机确认当前 iOS/WebKit 在这条事件链上保留 user gesture、命中节点和系统菜单。尤其取消 touch 默认行为后是否仍更新期望的交互 rect，是实机必验项。

## 跟随与清理

- 每个已经发生的 Flutter 帧结束后重取 RenderEditable caret 和完整 ancestor transform，覆盖打字、移动光标、内部横向滚动、页面滚动及 250ms reveal 动画。只重新注册 post-frame callback，不为轮询主动 scheduleFrame，静止时不会自行跑无限帧。
- 真实 caret 不在编辑 paintBounds 或外层垂直滚动 viewport 内时移除；浏览器 visualViewport 外的节点不显示。window/visualViewport scroll 也按最新 view 边界重算 CSS 几何。
- 失焦、键盘 metrics 变化（含收起）、切登录方式、应用非活动、路由覆盖、busy、dispose 都清理。DOM blur、visibilitychange、pagehide、resize/visualViewport resize 同样撤销；恢复后必须重新满足资格，隐藏文档不重新挂节点。DOM 监听和元素幂等删除。
- 每次 overlay 实例有独立 token，旧实例回调即使晚到、甚至同一个输入重新获得焦点，也不能读取。pending read 不重入；失焦/切换/忙碌等使用 epoch 作废。文本任意变化都会递增 epoch，哪怕改掉后又改回原文也丢弃旧读取。
- 非空内容仍通过 userUpdateTextEditingValue 插入当前光标/替换选区，复用原 formatters；密码保持遮掩，验证码过滤非数字并限 6 位。拒绝、空值、JS Promise 异常静默结束并允许重试，不新增原站没有的提示。

## 文件

- `lib/auth/auth_form.dart`：覆盖层资格、每帧定位、生命周期、同步读取入口与过期结果保护；移除旧 align 调用。
- `lib/platform/clipboard_anchor.dart`：沿用条件导入路径，改为覆盖层工厂/可挂载判断/读取接口和 debug 注入。
- `lib/platform/clipboard_anchor_web.dart`：真实透明 div、指针/触摸处理、直接 readText、DOM 几何与清理；无隐藏编辑元素 transform 修改。
- `lib/platform/clipboard_anchor_native.dart`：非 Web 空实现、无 DOM。
- 新增 `lib/platform/clipboard_overlay.dart`：共享接口和 44×44 光标居中几何。
- `test/auth_test.dart`：移除旧 align/restore 断言；新增 12 个 iOS overlay/Android 隔离用例（含参数化展开）；保留旧移动端/桌面粘贴回归。
- 本检查点。

## 验证记录

- Dart format 已执行，仅目标文件。
- 针对上述 Dart 文件和 auth_test 的 analyze：`No issues found!`，日志 `/tmp/linverse-overlay-analyze-final.log`。最终状态以这份日志为准。
- `git diff --check -- flutter_app` 通过；lib/test 全文搜索没有 alignClipboardAnchor、debugClipboardAnchor、_restoreClipboardAnchor 残留。
- 已试 `flutter test --no-pub test/auth_test.dart`，启动阶段被只读 SDK 阻断：update_engine_version.sh 写 `bin/cache/engine.stamp.tmp.*` / `engine.realm` 失败。日志 `/tmp/linverse-overlay-auth-test.log`。**本轮 Widget 用例没有执行，不能写测试通过。**没有修改 SDK 或绕过沙箱权限。
- 新用例覆盖：首次零读取；159px/180ms 门槛；覆盖层坐标等于真实 caret、44px 居中；普通区域点击不读；回调内同步启动一次读取与防重入；输入、选区和滚动后跟随；失焦/收键盘移除；pending 期间文本改回、失焦、收键盘、切方式、销毁、DOM 失效、后台、busy 的过期丢弃；密码拒绝/空值后重试、插入/选区替换；验证码 6 位；Android 不挂层；桌面无层无读取。
- Widget 注入验证的是 Flutter 生命周期/几何/读取调用顺序；不能证明真实 DOM 命中、Safari 激活、键盘或系统菜单摆位。未运行 Web build。

## 2027-01-01 busy 失败用例修正（本轮）

### 输入结果与根因

- 用户转述的助手 VM 上轮结果：analyze 无问题；`flutter test --no-pub test/auth_test.dart` 为 44 过、1 败，失败在 busy 分支 `overlay.onPaste()` 后 `reads` 为 0。这是修正前的外部复跑结果，不是本轮测试通过记录。
- 判定为测试输入方式与覆盖层句柄取用时机的问题，不放宽生产代码的可见性检查。该分支先保存空输入的 overlay，再直接设 `controller.text = address`。本地 SDK `widgets/editable_text.dart` 的 `TextEditingController.text` setter 会把 selection 设为 -1；`_didChangeTextEditingValue` 在聚焦时纠正到文本末尾，却不调度光标滚入。相反，`updateEditingValue` 明确只在用户输入路径调用 `_scheduleShowCaretOnScreen`，源码注释也明确程序化修改不触发此行为。
- 因而测试字体下邮箱文本超出单行宽度时，程序化赋值可以留下视口外的末尾光标；`_syncPasteOverlay` 的 paintBounds/viewport 检查会撤销 overlay 和 token。随后调用的是保存的失效闭包，token 检查直接返回，`reads=0` 是保护生效，不应删除该检查来凑绿。真实用户输入则经滚入路径，不能用上述程序化赋值替代。此结论依据本地源码与用户提供的失败结果；本沙箱尚未执行到 Widget 断言，修正后运行结果仍待助手 VM 验证。

### 修法与断言

- 仅改 `test/auth_test.dart` 与本记录；未改生产 Dart、页面、布局、DOM 或平台规格，未提交、未部署，未操作其他既存改动。
- busy 准备邮箱改走 `tester.enterText(field, address)`，等待滚入完成后取当前 overlay；读取前明确断言 overlay 未销毁、读取次数仍为 0，再保留同步一次读取断言。
- 保留全部 8 个作废分支、过期结果不插入、旧闭包不能再读的原有断言。busy 额外断言请求确已进入仓库一次、请求仍 pending、输入已禁用、原 overlay 已销毁、读取仍只有一次，再返回旧粘贴结果并检查邮箱保持不变。不删用例、不改原期待值。
- 新增 iOS 长邮箱回归：用户输入明显超出单行的邮箱，要求实际发生横向滚动、末尾光标在 paintBounds 内、当前透明层存活且锚点等于真实 caret；输入阶段零读取，调用回调同步读一次，最后文字在末尾插入 `XY`、选区正确、焦点保留且存在有效 overlay。防止把真实长文本不能粘贴误当成可接受行为。

### 本轮验证与检查点

- 动手前保存 `git diff -- flutter_app` 至 `/tmp/linverse-paste-before-20270101.diff`；两个目标文件的原件保存于 `/tmp/linverse-paste-busy-before/`（含原本未跟踪的本记录）。
- `dart format test/auth_test.dart`：无格式变化。
- 使用本机 SDK 内的 Dart，针对 auth_form、clipboard_anchor 三份实现、clipboard_overlay 与 auth_test 执行 analyze：`No issues found!`；日志 `/tmp/linverse-paste-busy-analyze.log`。
- `git diff --check -- flutter_app`：通过。
- 尝试 `flutter test --no-pub test/auth_test.dart`：在 SDK 启动阶段写 `bin/cache/engine.stamp.tmp.*` / `engine.realm` 时遭只读文件系统拒绝；日志 `/tmp/linverse-paste-busy-test.log`。**本轮 Widget 用例未执行，不宣称修正后测试通过。**未修改 SDK、未绕过沙箱。
- 助手 VM 修正后复跑结果：**留待助手补充**；请记录 auth_test 实际计数（新增 1 例）、analyze 及真实失败日志，不沿用修正前 44/1 充当新结果。
- 本轮为测试夹具修正，无新增截图/并排图，也未完成 Safari 真机操作门禁；P0 真机气泡位置与视觉门禁仍待验，P1 未新增近似放行。不能以静态分析通过冒充 P0 完成。

## P0/P1 与真机验收

| 项目 | 状态 |
| --- | --- |
| P0 首点零读取、聚焦/键盘无回归 | 代码/用例已补，VM/真机待跑 |
| P0 气泡在光标上方 | **待真机，不宣称修好** |
| P0 无可见网站按钮、布局/文案不变 | 未改可见 Widget；深浅三档截图/并排/叠图/像素差异待补 |
| P0 位置跟随、区域外移动光标、退出路径 | 用例已补未执行，真机待验 |
| P0 安全/6 位/桌面/Android | 保留逻辑并补回归用例，VM 待跑 |
| P1 平台字体/图标近似 | 本轮未新增设计或近似放行，未取得新截图 |

助手 VM：先 `flutter test --no-pub test/auth_test.dart`，再 `flutter analyze` 和现有 Web 构建流程；通过后才提供候选版本给真机。不能用本检查点替代实际测试结果。

真机至少录屏登录/注册/找回/账号安全共用输入的邮箱、密码、验证码；390×844 深浅各套，另补平板/桌面对照。重点：第一次点空/非空输入无 readText；稳定后点 caret 一次只读一次；系统 Paste 确认/取消/拒绝；非空中段与反向选区；横向长文本；键盘/reveal 动画、滚动后新位置；页面边缘和键盘上沿的气泡方向；输入过程中和 pending 时切框/收键盘/切方式/切浏览器标签/返回。

风险：Safari 可能因边缘可用空间把系统菜单放在下方，API 没有 force-above；透明层 44px 内的点击/拖动让位于 Paste，范围外仍是 Flutter；44px 区域内不支持拖动选区是该机制的明确交互代价。复杂 CSS 旋转/斜切嵌入未验证，普通 view 平移/缩放按边界映射。系统菜单 pending 且页面完全不发失效事件时，不能凭空知道用户取消，须等 Promise/生命周期事件；不加超时伪装完成。
