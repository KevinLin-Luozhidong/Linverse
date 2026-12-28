# Linverse · 阶段 1 Flutter：B1 账号页、B2a–B2d AI助手、B3a–B3d 学习工具、B4 个人中心与 B5 早报看板

三栏入口：`?tab=assistant`（默认）、`?tab=tools`、`?tab=me`；旧入口 `?tab=diagnosis` 直达查漏补缺，返回学习工具。未知值回 AI助手。系统深浅主题；宽度 <1024 使用底栏，≥1024 使用左栏。设计值见 K1 `baseline-token-env-freeze.md` 第二章。

## C1 集成清单

对照本地原站 `frontend/src/App.tsx`、`pages/Tools.tsx`、`pages/Assistant.tsx`。Web 使用根路径查询或 `/#/?tab=…`；`LinverseApp.initialRoute` 可供宿主或测试指定冷启动位置。`forceTheme=dark|light` 只设置初始主题，之后仍可在设置切换。

|入口|目标与返回|
|---|---|
|`/login`、`/register`、`/recover`、`/account`|注册、找回退回登录，账号退回个人中心；登录成功清栈进入助手。|
|`/assistant` 或 `?tab=assistant`|`conv=会话ID` 加载历史；`brief=1` 直达早报，返回助手，可与 `conv` 同用。横幅点击与 `/briefing` 共用详情页。|
|`/tools` 或 `?tab=tools`|`tool=mistakes/notes/dict/kb/diagnosis`（五选一）与工具卡片共用路由，返回工具首页。兼容 `/diagnosis`、`?tab=diagnosis`。|
|`/me` 或 `?tab=me`|`view=profile/settings/report`（三选一）；设置、报告返回个人中心；点击收藏在助手回看原问答，可返回。|

子参数只在所属标签生效。原站另见 `shared/physicsDiagram.mjs`、`frontend/src/PhysicsDiagram.tsx`。`lib/assistant/physics_parser.dart` 对回答中的 v1 `wave`、`force`、`ray`、`circuit` 做字段和范围校验，支持 `physics-diagram`、JSON 围栏、数组和裸图示，单块 12000 字符、整答最多 8 幅。`PhysicsDiagram` 在本地绘制示意图，未知量不补数值；普通正文继续走公式组件，复制分享仍使用原回答。测试见 `test/c1_integration_test.dart`，仅以注入仓库验证 Flutter 内部闭环，不代表真实服务、浏览器历史或设备验收。

## B5 早报看板

AI 助手聊天区共用一条横幅：优先显示最新早报的日期和首条标题，否则显示汕头看板日期和天气，两者都没有时隐藏。进入 `/briefing` 后仅显示有数据的分段，返回保留对话和草稿。早报可按板块筛选、展开全文，Web 可在新标签页打开 HTTP(S) 原文。汕头看板按可用字段展示实况、日出日落、指标、预报、行程、展会及出行建议。

通过 `LinverseApp.briefingRepository` 注入 `BriefingRepository`。`latestBriefing()` 和 `latestShantouBoard()` 独立返回最新一期或 `null`，日期为 `YYYY-MM-DD`，横幅和详情复用请求。默认仓库与原生外链未接入，不伪造数据。测试见 `test/briefing_test.dart`。

## B4 个人中心

`?tab=me` 或 `/me` 展示个人资料、学习报告、会话收藏与设置，桌面双栏。通过 `LinverseApp.profileRepository` 注入 `ProfileRepository`；默认未接入，加载失败可重试，不伪造统计或空收藏。账号设置直接打开 B1 `/account`，不依赖资料加载。

从账号设置返回时重新加载资料、报告和收藏，加载中或失败时不展示上次结果。注入账号服务后，每次读取资料前先检查当前账号；已退出时不再请求资料。

主题初始跟随系统，深浅色、字号及通知偏好在本次运行内跨标签保留，不持久化、不调用推送服务。测试见 `test/profile_test.dart`。

## B3a 学习工具

`LinverseApp`、`AppRouter.initialRoutes` / `generate` 可注入 `toolsRepository`。默认 `UnavailableToolsRepository` 的读取、保存和删除均抛出 `ToolsUnavailable`，不联网、不持久化，不以空列表或写入成功替代未接入。内存 fake 仅用于测试。

- `lib/tools/repository.dart`：读取返回各自完整列表（含归档），每条记录须有稳定 `id` 和 `updatedAt`。`save` 无 ID 时新建、有 ID 时更新，仓库负责生成 ID 和更新时间；写操作确认成功后页面重新读取。筛选和排序在本地进行。
- 错题按科目筛选、按更新时间排序；单图附件沿用 `PlatformAdapter.pickFile`、`ImageAttachment.fromFile` 与 `ImageCropPage`，不上传。笔记标签以中英文逗号分隔，去重后筛选，置顶优先，再按更新时间倒序。

## B3b 词典

从学习工具进入词典。`LinverseApp`、`AppRouter.initialRoutes` / `generate` 可注入 `dictionaryRepository`。默认 `UnavailableDictionaryRepository` 只报告未接入，不联网、不保存、不模拟下载。测试 fake 不随应用发布。

- `lookup` 返回 `null` 表示无词条。在线查询异常时尝试离线一次，明确未接入除外；手动离线不会转在线。
- `vocabulary` 返回完整生词列表，`save` 按词条的 `word` 新增或更新，成功后才更新页面。新词立即到期，按到期时间复习；认识后间隔依次为 1、2、4、7、15、30 天，之后保持 30 天；不认识重置为 0 级，10 分钟后再复习。
- `watchPack` 每次订阅先给当前状态，再报告下载进度（0–1）、已安装版本或损坏状态。`downloadPack` 和 `recoverPack` 只发起操作，页面不根据调用返回推断安装成功。

## B3c 知识库

学习工具 → 知识库。`LinverseApp`、`AppRouter.initialRoutes` / `generate` 可注入 `kbRepository`。默认 `UnavailableKbRepository` 报告未接入，不联网。仅 `books()` 成功返回空列表时显示「还没有入库的书」。

- `lib/kb/catalog.dart` 收录六科 33 本本地参考书目，测试 fake 返回 `kbCatalog`，不作为线上入库结果。`KbBook` 以完整书名为键，含科目、册别、正文末页页码和有符号 PDF 偏移；正文页数不是 PDF 文件总页数。
- 按科目分组，可叠加书名、科目或册别搜索。桌面右栏、窄屏单栏。最近阅读在打开时按书名去重，最多六本，仅保留在当前学习工具页内存中，不代表 PDF 已加载成功。
- 点书从 PDF 第 1 页开始，偏移用于书页映射，不跳过封面。预览与下载复用 B2d 的 `PdfSource` 和 `DownloadResult`，未提供时分别提示未接入。

## B3d 查漏补缺

学习工具 → 查漏补缺，或通过 `?tab=diagnosis`、`/diagnosis` 进入。`LinverseApp` 与 `AppRouter.initialRoutes` / `generate` 可注入 `diagnosisRepository`。默认 `UnavailableDiagnosisRepository` 明确报告未接入，不请求网络，不内置样题或伪造结果。

- `subjects()` 提供学科，`load(subject)` 返回 12 道单选题及 CC BY 署名信息（`attribution` 由题库提供，含作者、来源及许可版本等）。`correctIndex` 从 0 开始。题量、选项、答案索引、知识点或署名不合要求时拒绝开考，可重试。
- 题干和选项沿用 `AnswerBody`。每题只计分一次，错题按知识点合并，作答中返回需确认放弃。进度和结果仅保留在页面内存中。
- `DiagnosisPage.modelName` 跟随助手当前选择；`onExplain` 接收对应知识点。应用内点击后返回助手并预填草稿，不自动发送。

## B2a AI助手

`LinverseApp`、`AppRouter.initialRoutes` / `generate`、`AppShell` 接受 `assistantRepository` 与 `platform`，独立于 B1 的 `repository`。默认 `UnavailableAssistantRepository` 的读取和写入均报未接入，`ask` 返回未接入错误事件；不生成演示回答、不伪造空历史或写入成功。仅测试注入 fake。

- 模型胶囊先列内置 GPT、智谱（无需填写 Key），再列我的模型和深度思考、联网搜索开关。选择仅影响后续提问的参数，不会发起联网搜索或配置密钥。建议只填入多行草稿，点发送才提交。
- `lib/assistant/models.dart` 以一次问答为一条 `AssistantMessage`。`AssistantToken` 追加原文；`AssistantDone` 须提供有效会话和消息 ID，有最终正文时替换增量，否则使用累积正文。空回答、会话不符、`AssistantError`、异常或缺少 `done` 的断流均不算完成。停止取消订阅；最后一轮失败或停止后可用原请求重试，不重复插入问题或覆盖新草稿。页面销毁时取消订阅，不做跨路由持久化或断点恢复。
- 回答正文仅在展示时处理公式，消息原文不改写。参考课本只展示仓库返回的已核验引用；未确认候选默认折叠；信息来源只展示名称和地址，不打开外链。前端不核验、抓取或生成引用。
- 复制与分享走 `PlatformAdapter`；收藏、存错题走仓库；直接回答带原消息 ID 再次调用 `ask`。只有接口成功才反馈成功。真实 AI、历史与收藏存储、错题服务均未接入。
- 手机使用会话 / 收藏抽屉，桌面使用可收起的同一会话栏。新建、切换、星标、单删及管理模式批量删除均以仓库结果为准，删除前确认。选择收藏展示该条问答，追问发到原会话；删除收藏不删除原会话。加载失败与空列表分开提示。

## B2b 公式与符号键盘

- `lib/formula/parser.dart` 仅识别回答正文中的 `$...$` 和 `$$...$$`。转义美元 `\$`、反引号代码、反引号或波浪号围栏、流式未闭合片段保留原文；不是 Markdown 渲染器。提问、引用、复制与分享不做公式转换。
- Web 入口按顺序加载本地 KaTeX CSS、JS、mhchem 和 `formula.js`，字体位于 `web/katex/fonts`。通过 `HtmlElementView` 和 `window.linverseMath` 排版 `\ce`、`\frac`、`\unit`、`\vect` 等，按内容测量，长式横向滚动。脚本缺失或渲染报错回退原文，不加载 CDN。非 Web 保留原文，后续在 `renderer_native.dart` 接入 ratex，不手写转换。
- 输入区「符号键盘」提供常用、希腊、运算、函数、集合、几何组，窄屏横滑分组、纵滑键位。按光标或选区编辑纯文本，支持退格、清空、关闭，不自动加公式定界符或发送。
- Flutter VM 测试覆盖解析、原文回退和键盘交互，不代替浏览器排版、字体加载、真机输入法或性能验收。本批入口直接加载 KaTeX，计入首屏预算；改为懒加载并复测前不能按需扣除。

## B2c 问题图片

- 输入区「拍照或选图」在 Web 使用系统文件选择器，能否直接拍照取决于浏览器和设备。复制、分享尝试调用浏览器 navigator，受权限和环境限制；失败会提示。非 Web 三项均明确未接入。
- 每个问题可带一张 JPEG、PNG、GIF 或 WebP，原文件最多 5 MB（5 × 1024 × 1024 字节）。Web 读取前查大小，客户端在解码前从文件头检查单边不超过 8192 像素、总像素不超过 1600 万，并复核解码器报告的尺寸。选图取消不替换旧附件；浏览器漏报取消时，窗口恢复焦点后延迟检查文件，完全无事件时 3 分钟后解除等待。发送前可移除图片，仍需输入非空问题。
- 拖动四角或框内移动，支持自由、1:1、4:3。`AssistantRequest.attachment` 保存文件名、类型、完整原图 bytes 与可选 `crop`（解码图左上为原点，左右除以宽、上下除以高，范围 0–1；用原图为 null）。缩略图展示原图。**选区不会删除框外内容，也不会压缩原文件**，请勿依赖选区隐藏隐私。`ImageProcessor.cropAndCompress` 仅预留接口。
- 带图请求沿用 `AssistantRepository.ask`，首段回答之前显示上传中，不模拟进度或上传成功。默认仓库明确失败，不联网。成功后该轮释放原请求，图片只留最长边 112 像素的独立预览。停止或失败后原请求和预览保留在该轮，最后一轮可重试，不覆盖新草稿。真实传输、服务端复验、浏览器及真机验收待接入。

## B2d PDF 查看器

- 已核验引用改用 `VerifiedCitation(book: ..., page: ..., excerpt: ..., pdf: ...)`。省略 `pdf` 时点击显示引用详情；有 `PdfBook` 时打开阅读页，关闭返回原回答。书页与 PDF 页均从 1 开始，目标 PDF 页 = 书页 + 有符号 `offset`（默认 0）。超范围定位到最近页并提示。底部显示 PDF 当前页 / 总页数，点击输入合法 PDF 页号直接跳转，不再加偏移。支持连续纵向滚动、右侧快滑和缩放。
- `lib/pdf/pdf_source.dart`：由仓库提供 `PdfSource`，`PdfBytes` 接受内存字节。默认 `PendingPdfSource` 和 `PendingPdfSource.sameOrigin('/api/...')` 均明确报未接入，后者只保留根相对路径，不发请求。重试重新取源并重建阅读器。不直连 Supabase、CDN，不持久化原书。鉴权、授权、同源代理及资源大小限制待接入。
- `PdfBook.download` 独立于预览；下载中禁止重复点击，后端限额映射为 `limited`，异常按失败处理。未注入不下载，只有适配器确认保存后才可返回 `saved`。未实现真实保存或配额服务。
- Web 使用 pdfrx 默认 Flutter 资源路径，无远端模块覆盖。离线 release 构建后检查 `build/web/assets/packages/pdfrx/assets/` 下的 `pdfium.wasm`（5,231,809 字节）、`pdfium_client.js` 和 `pdfium_worker.js` 与 3.9.1 缓存一致；WASM 按打开文档加载。静态核查不等于浏览器请求抓包或性能验收。**C-1 真机未关闭**：仍需实测同源请求、首屏预算、大书滚动/跳转/缩放、内存与返回行为。

## B1 账号页

个人中心 → 账号设置。以下是 Flutter 命名路由；Web 默认可用 `/#/login` 等哈希入口。直接访问 `/login` 等路径需要宿主将请求回退到应用入口，本批未配置服务器。

- `/login`：邮箱或用户名密码登录、邮箱验证码登录（不自动注册），记住登录仅传递用户选择。
- `/register`：邮箱和密码 → 邮箱验证 → 用户名与可选昵称 → 成功说明。验证结果仅在页面内存中使用，设名冲突可直接重选。
- `/recover`：邮箱验证、重置密码，成功后重新登录。
- `/account`：读取账号、修改密码或用户名、双验证码换绑邮箱、确认退出本机或全部设备。

默认 `UnavailableAuthRepository` 的所有调用均抛出 `AuthFailure(AuthError.unavailable)`，不会联网、发邮件、创建会话或模拟成功。只有测试在 `LinverseApp`、`AppRouter` 或页面构造时注入 fake。页面不持久化或记录密码和验证码。

接入前需冻结后端请求与结果、验证凭据生命周期、会话与全端失效语义，以及防枚举错误映射。发送接口应对账号存在与否给出一致响应；登录凭据不匹配统一映射为 `credentials`。`AuthResult.message` 须为可安全展示的文案，`requiresLogin` 指示是否需要重新登录。验证码有效期、限流、用户名保留与冷却、换绑限制均由后端强制执行。发信与预览域名方案待定，欢迎信由后端负责。前端测试不代表 K2-B、真实邮件或真机验收。

## 依赖冻结

沿用阶段 0 `linverse-flutter-spike/pubspec.yaml` 与 `docs/V0-toolchain.md`。pubspec 的范围是兼容下限，不代替 CI 精确钉版。

|组件|精确版本|使用边界|
|---|---|---|
|Flutter stable|3.50.4|仅 SDK flutter 和开发用 flutter_test|
|Dart|3.14.4|随 Flutter，不单独升级|
|pdfrx|3.9.1|B2d 阅读器，Web 资源随包分发|
|web|1.1.2|pdfrx 3.9.1 要求 `^1.1.2`，原 1.1.1 不兼容，精确锁定最低兼容版|
|ratex_flutter|0.1.16|仅后续原生公式组件批次，**不支持 Web**|

第三方直接依赖为 `web` 和 `pdfrx`，保留冻结 SDK 自带 Material（沿用阶段 0 的弃用提示设置）。变更版本须重验相关项。

## CI（在 flutter_app 目录）

```sh
bash tool/scaffold.sh
flutter pub get --offline
dart format lib/auth lib/assistant lib/formula lib/pdf test/auth_test.dart test/auth_validation_test.dart test/assistant*.dart test/fake_assistant.dart test/formula_test.dart test/pdf_test.dart
flutter analyze
flutter test test/auth_validation_test.dart test/auth_test.dart
flutter test test/assistant_controller_test.dart test/assistant_test.dart test/image_attachment_test.dart
flutter test
flutter build web --release --no-web-resources-cdn
```

CI 预装冻结 SDK 和依赖缓存。脚本用 `flutter create --project-name linverse_app` 在临时目录生成 Android、iOS、macOS、Windows、Web，仅补缺失目录和元数据，不覆盖手写代码。保留已有 Web 入口和公式资源。本批不部署。CanvasKit、KaTeX、pdfium.wasm 与字体均须同源打包、自托管，禁止 CDN；构建后另核网络请求，禁缓存敏感数据。

离线测试还需预置匹配宿主的 PDFium 原生库，否则 `pdfium_dart` 的构建钩子会尝试下载；`pub get --offline` 不控制该钩子。Linux x64 本批复用阶段 0 的 `.dart_tool/hooks_runner/shared/pdfium_dart/build/chromium_8125/linux-x64/libpdfium.so`。运行前可用 `mkdir -p .dart_tool/tmp; export TMPDIR="$PWD/.dart_tool/tmp"`。

已准备好 SDK 缓存和包配置时，离线检查可用 `flutter --no-version-check analyze --no-pub` 和 `flutter --no-version-check test --no-pub`。测试不需要业务网络；Flutter 测试驱动自身需要本机回环端口。

`--dart-define=API_BASE_URL=...` 仅用于非敏感地址，默认空即同源 `/api/...`。API 只定义错误、SSE 和会话边界，不发请求。真实账号服务、人机和四位图形码、其他业务页面、上传压缩、流式恢复及平台插件均不在本批。

## 首屏性能预算（计划 5.1，开工前冻结，NOT_TESTED）

|指标|阈值|测量条件|
|---|---|---|
|首屏同源资源压缩传输量|≤4 MB|release 构建 `--no-web-resources-cdn`，只计首屏必需资源，PDF/KaTeX 等按需资源不计入但须懒加载|
|冷启动可交互|≤5 秒|大陆真机浏览器、4G、清缓存首访|
|弱网首屏|≤8 秒出可交互骨架且有加载态|限速 1 Mbps 模拟|

超预算带数据回报、不切域名；阈值调整须经审查登记，不在测后倒定及格线。

## 迁移规范（2026-12-28 用户拍板，强制）

原站是唯一标准：长得一样 + 操作一样（点击/输入/切换/加载/动画/跳转全按原站对照）。派工必须附原站截图/CSS/数值/资源/操作对照表，禁止自行设计。每页过视觉门禁（并排/叠图/像素差异）与操作门禁，逐页清单 P0 不过不交付，边做边截不停工等点头，骨架先截图。全文见仓库根目录 `AGENTS.md`。
