-- 内置联网搜索额度：按账号每天 20 次、全站每天 200 次，短时间频率另有事件表。
-- web_search_usage：一行记一个账号一天用了几次（profile_id + day 联合主键）；
-- 全站当天总量 = 当天所有行的 used 之和，扣减时在事务里用咨询锁串行化，
-- 保证并发下也不超。
CREATE TABLE IF NOT EXISTS web_search_usage (
  profile_id INTEGER NOT NULL,
  day DATE NOT NULL DEFAULT CURRENT_DATE,
  used INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (profile_id, day)
);
-- web_search_events：每次内置搜索记一笔（含账号 + 来源 IP），供每分钟频率限制用；
-- 10 分钟前的旧行在扣减时顺手清掉，表不会无限长。
CREATE TABLE IF NOT EXISTS web_search_events (
  id SERIAL PRIMARY KEY,
  profile_id INTEGER NOT NULL,
  ip TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE ON web_search_usage TO anon, authenticated;
GRANT SELECT, INSERT, DELETE ON web_search_events TO anon, authenticated;
ALTER TABLE public.web_search_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.web_search_events ENABLE ROW LEVEL SECURITY;
