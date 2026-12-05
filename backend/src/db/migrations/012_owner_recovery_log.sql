-- 所有者帮找回审计：只记谁在何时恢复了哪个账号，绝不含密码或密钥。
-- 恢复时服务端生成新随机凭证并轮换入库（旧设备随即退出），这里只记账不记密钥。
CREATE TABLE IF NOT EXISTS owner_recovery_log (
  id SERIAL PRIMARY KEY,
  profile_id INTEGER NOT NULL,
  actor_ip TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT ON owner_recovery_log TO anon, authenticated;
ALTER TABLE public.owner_recovery_log ENABLE ROW LEVEL SECURITY;
