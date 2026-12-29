-- ⚠️ 未执行：邮箱账号系统迁移（2026-12-29 写就，默认关闭阶段）。
-- 不要放进 backend/src/db/migrations/（那里启动自动执行）。
-- 启用前置：用户拍板发信域名/DNS、配好 Resend key 后，手动在 Supabase SQL 编辑器执行。
-- 回滚：按文件末尾 DROP 顺序逆序执行（会删邮箱账号数据，执行前先备份）。
CREATE TABLE IF NOT EXISTS user_profiles (
  auth_user_id UUID PRIMARY KEY,           -- Supabase Auth UUID，业务数据永久挂它
  email_lower TEXT NOT NULL UNIQUE,
  nickname TEXT,
  avatar_url TEXT,
  confirmed BOOLEAN NOT NULL DEFAULT false,
  email_changed_at TIMESTAMPTZ,
  recovered_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS usernames (
  username_lower TEXT PRIMARY KEY,          -- 小写唯一，防并发抢注
  username_display TEXT NOT NULL,
  auth_user_id UUID NOT NULL UNIQUE,
  changed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS username_history (
  id BIGSERIAL PRIMARY KEY,
  username_lower TEXT NOT NULL,
  auth_user_id UUID NOT NULL,
  protected_until TIMESTAMPTZ NOT NULL      -- 旧名保护 90 天
);
CREATE INDEX IF NOT EXISTS idx_username_history_lower ON username_history(username_lower);
CREATE TABLE IF NOT EXISTS auth_challenges (
  id BIGSERIAL PRIMARY KEY,
  email_lower TEXT NOT NULL,
  purpose TEXT NOT NULL CHECK (purpose IN ('registration','login','recovery','old_email','new_email')),
  code_hmac TEXT NOT NULL,                  -- 只存 HMAC 摘要，不存明文验证码
  expires_at TIMESTAMPTZ NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  consumed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_auth_challenges_lookup ON auth_challenges(email_lower,purpose,created_at DESC);
CREATE TABLE IF NOT EXISTS auth_send_log (
  id BIGSERIAL PRIMARY KEY,
  email_lower TEXT NOT NULL,
  ip TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_auth_send_log_email ON auth_send_log(email_lower,created_at DESC);
CREATE INDEX IF NOT EXISTS idx_auth_send_log_ip ON auth_send_log(ip,created_at DESC);
CREATE TABLE IF NOT EXISTS auth_rate_limits (
  id BIGSERIAL PRIMARY KEY,
  key TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_auth_rate_limits_key ON auth_rate_limits(key,created_at DESC);
CREATE TABLE IF NOT EXISTS app_sessions (
  token_hash TEXT PRIMARY KEY,              -- 只存 SHA-256，不存明文会话
  auth_user_id UUID NOT NULL,
  remember BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_app_sessions_user ON app_sessions(auth_user_id);
CREATE TABLE IF NOT EXISTS security_events (
  id BIGSERIAL PRIMARY KEY,
  auth_user_id UUID,
  event TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS welcome_email_outbox (
  dedupe_key TEXT PRIMARY KEY,              -- 欢迎信去重+受控重试
  auth_user_id UUID NOT NULL,
  email_lower TEXT NOT NULL,
  username_display TEXT NOT NULL,
  sent_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- RLS 全开零 policy：后端独占，Data API 读不到
ALTER TABLE user_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE usernames ENABLE ROW LEVEL SECURITY;
ALTER TABLE username_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE auth_challenges ENABLE ROW LEVEL SECURITY;
ALTER TABLE auth_send_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE auth_rate_limits ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE security_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE welcome_email_outbox ENABLE ROW LEVEL SECURITY;
-- 回滚（手动，逆序）：
-- DROP TABLE IF EXISTS welcome_email_outbox,security_events,app_sessions,auth_rate_limits,
--   auth_send_log,auth_challenges,username_history,usernames,user_profiles;
