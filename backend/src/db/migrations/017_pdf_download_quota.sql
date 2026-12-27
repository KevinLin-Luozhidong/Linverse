-- 原书 PDF 下载限额（2026-12-27 用户拍板）：防 Supabase egress 5GB/月被整本下载吃爆。
-- 只记整本下载（download=1 或无 Range 的 GET），在线查阅的 Range 分段不计数。
-- 限额数值在 dao.js：每账号每天 300MB、全站每月 4GB 熔断（留 1GB 给在线看）。
CREATE TABLE IF NOT EXISTS pdf_download_usage (
  profile_id INTEGER NOT NULL,
  day DATE NOT NULL DEFAULT CURRENT_DATE,
  bytes BIGINT NOT NULL DEFAULT 0,
  downloads INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (profile_id, day)
);
GRANT SELECT, INSERT, UPDATE ON pdf_download_usage TO anon, authenticated;
ALTER TABLE public.pdf_download_usage ENABLE ROW LEVEL SECURITY;
