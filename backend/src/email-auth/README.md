# 邮箱账号后端（默认关闭，未上线）

2026-12-29 实现。规格：三种登录（用户名+密码 / 邮箱+密码 / 邮箱+验证码）、
用户名自设 4–20 字母开头、密码 ≥8、注册验邮箱后设用户名+欢迎信、
验证码 6 位 10 分钟五用途隔离限流防枚举。架构：Supabase Auth + 后端中转 + Brevo（2026-12-30 改：Resend 拒绝免费域名 mail.linverse.us.ci，Brevo 已认证该域名，免费 300 封/天）。

## 默认关闭（正式站零影响）
未设置 `EMAIL_AUTH_ENABLED=1` 或任一必需配置缺失时，`/api/email-auth/*`
一律返回 `503 {error:"unavailable"}`，不发邮件、不碰生产数据。
必需环境变量：`EMAIL_AUTH_ENABLED=1`、`SUPABASE_URL`、`SUPABASE_SERVICE_ROLE_KEY`、
`EMAIL_AUTH_HMAC_SECRET`（≥32 字符）、`BREVO_API_KEY`、`EMAIL_FROM`（如 `Linverse <no-reply@mail.linverse.us.ci>`）。`EMAIL_AUTH_MAILER` 默认 `brevo`，可设 `resend`（需 `RESEND_API_KEY`）。
`EMAIL_AUTH_MAILER=fake` 仅非 production 可用（测试假发送）。

## 启用前置（都待用户拍板/操作，本批未做）
1. ~~发信域名与 DNS~~ 已完成：Brevo 认证 mail.linverse.us.ci（DKIM/DMARC 记录已入 DNSHE，2026-12-30）；
2. Brevo API key 创建（控制台可能先要手机号验证）并配到预览后端环境变量；
3. 手动执行 `supabase/email-auth-migration.sql`（未执行；故意不放自动迁移目录）；
4. Supabase Auth 设置核对（关闭公开注册直连、确认邮件策略）；
5. 真实邮件闭环实测（注册/登录/找回各一封，含 QQ/163/126/Outlook 送达）；
6. Flutter 以 `--dart-define=EMAIL_AUTH=true` 切换接线（默认关，见下）。

## 模块
- `rules.js` 用户名/密码/邮箱纯规则（与 Flutter validation.dart 对齐）
- `config.js` 开关与配置完整性（缺项即 unavailable）
- `mailer.js` 发送抽象：BrevoMailer / ResendMailer / FakeMailer + 三种模板（验证码/欢迎/安全通知）
- `codes.js` 验证码核心：五用途隔离、HMAC 存储、10 分钟、错 5 次作废、新码废旧码、
  核销一次性、限流（邮箱 60 秒/时 5/天 15 全用途合计，IP 时 60）
- `store.js` MemoryStore（仅测试）/ PgStore（对应迁移 SQL，未实测连库）
- `supabaseAuth.js` GoTrue REST 适配（admin 建未确认用户/确认/密码登录/改密/换邮箱，
  转发 Sb-Forwarded-For）
- `service.js` 业务层（依赖注入可测）
- `../routes/email-auth.js` REST 路由，错误码对齐 Flutter AuthError

## 设计取舍
- 注册开始只用随机占位密码建未确认用户。`register/verify` 必须提交 email、code、password，
  验码通过才更新 Supabase 密码、确认邮箱并发 10 分钟 verification。业务库不保存密码。
  `finishRegistration` 在用户行锁内原子写入唯一用户名、完成状态和会话；用户名存在即已核销，冲突可重选。
- `POST data-profile` 用邮箱会话取得唯一数据账号（迁移 018）。只凭有效旧数据凭证迁移未绑定账号。
  绑定后 `x-profile-token` 为 `email:` 加会话 token；服务端逐次校验归属、有效期与撤销状态。
- 防枚举：发码类接口恒返回「如符合条件，验证码已发送。」（不存在/已注册不真发）；
  登录失败恒「账号或密码错误。」；限流返回 429（限流本身不泄露邮箱存在性，
  前端需要 throttled 提示，故不并入防枚举文案）。
- 会话：后端随机 token 只存 SHA-256；remember=30 天上限、否则 1 天；闲置 7 天过期；
  改密/重置/换绑全端退出；重置不发会话要求重新登录。
- 欢迎信失败进 welcome_email_outbox 去重重试，不使账号失效（重试执行器未做）。
- 登录限流事前检查（同账号+IP 15 分钟失败 5 次锁定，密码对也拒）。

## 接口（/api/email-auth）
POST login/password、login/code/send、login/code、register/start、register/resend、
register/verify、register/finish、recovery/send、recovery/reset、change-password、
change-username、change-email/old-code、change-email/new-code、change-email、logout；
GET me。会话 token 走请求头 `x-session-token`。

## 未通项
- 未连真实 Supabase/Brevo 实测（Brevo key 未创建）；PgStore 未连库实测。预览 /api 目前转发正式后端，启用前须隔离预览后端或用户拍板在正式后端开（正式站不动令下不能直接开）。
- 欢迎信 outbox 重试执行器、附件私有化未做。
- 人机验证+四位图形验证码按计划账号做好后再加（4.9）。
- Flutter `EmailAuthRepository` 已接线但默认不启用（dart-define 开关）。

邮件链接默认指向 `https://linverse.us.ci/`。预览环境可设置 `EMAIL_AUTH_SITE_URL` 为预览站点的 HTTP(S) 源地址（含协议和可选端口）。
