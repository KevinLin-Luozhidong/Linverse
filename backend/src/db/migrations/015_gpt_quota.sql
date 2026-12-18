-- GPT 内置额度：按账号每天 100 次、全站每天 1000 次（2026-12-18 GPT 替换智谱为默认主答）。
-- GPT 内置额度（2026-12-18 GPT 替换智谱为默认主答）：按账号每天 100 次、
-- 全站每天 1000 次，短时间频率另有事件表（见迁移 015）。超限兜底智谱。
CREATE TABLE IF NOT EXISTS gpt_usage (
  profile_id INTEGER NOT NULL,
  day DATE NOT NULL DEFAULT CURRENT_DATE,
  used INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (profile_id, day)
);
CREATE TABLE IF NOT EXISTS gpt_events (
  id SERIAL PRIMARY KEY,
  profile_id INTEGER NOT NULL,
  ip TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE ON gpt_usage TO anon, authenticated;
GRANT SELECT, INSERT, DELETE ON gpt_events TO anon, authenticated;
ALTER TABLE public.gpt_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gpt_events ENABLE ROW LEVEL SECURITY;
