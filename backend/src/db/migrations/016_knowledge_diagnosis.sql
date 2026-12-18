-- 知识点诊断（2026-12-18 用户拍板）：知识点 / 先修关系 / 诊断题 / 知识点-教材块关联 / 诊断记录。
-- 数据来源：xiaoyang111222/cn-math-taxonomy（CC BY-NC 4.0，自用署名，见 knowledge_points.source），
-- 页码对齐 Linverse 33 本教材（离线对齐表 + 抽核修正，入库脚本 backend/scripts/ingest-knowledge.py）。
-- 纯新增表，不改 kb_chunks 等现有表。RLS 全开、无公开策略：后端走 DATABASE_URL 直连
-- （postgres 角色绕过 RLS），Data API 的 anon/authenticated 无任何访问权。
-- 幂等：全部 IF NOT EXISTS，冷启动迁移重跑不报错。

CREATE TABLE IF NOT EXISTS knowledge_points (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  subject TEXT NOT NULL,
  book TEXT NOT NULL,
  chapter TEXT,
  section TEXT,
  page INTEGER,
  confidence TEXT,
  description TEXT,
  source TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS point_prerequisites (
  point_id TEXT NOT NULL REFERENCES knowledge_points(id) ON DELETE CASCADE,
  prerequisite_id TEXT NOT NULL REFERENCES knowledge_points(id) ON DELETE CASCADE,
  strength TEXT,
  reason TEXT,
  PRIMARY KEY (point_id, prerequisite_id)
);

CREATE TABLE IF NOT EXISTS point_questions (
  id TEXT PRIMARY KEY,
  point_id TEXT NOT NULL REFERENCES knowledge_points(id) ON DELETE CASCADE,
  type TEXT NOT NULL,
  difficulty TEXT,
  prompt TEXT NOT NULL,
  choices JSONB,
  answer TEXT NOT NULL,
  explanation TEXT
);

-- chunk_id 存 kb_chunks.id 的文本形式（kb_chunks.id 为 integer；此处按文本存，不建外键，
-- 关联由入库脚本按同书 + page_start<=page<=page_end 生成，页码待核的点无关联行）。
CREATE TABLE IF NOT EXISTS point_chunks (
  point_id TEXT NOT NULL REFERENCES knowledge_points(id) ON DELETE CASCADE,
  chunk_id TEXT NOT NULL,
  PRIMARY KEY (point_id, chunk_id)
);

CREATE TABLE IF NOT EXISTS diagnosis_records (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  account_id BIGINT NOT NULL,
  subject TEXT NOT NULL,
  book TEXT,
  total INTEGER NOT NULL,
  correct INTEGER NOT NULL,
  detail JSONB,
  weak_points JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_knowledge_points_subject_book
  ON knowledge_points (subject, book);
CREATE INDEX IF NOT EXISTS idx_point_questions_point_id
  ON point_questions (point_id);
CREATE INDEX IF NOT EXISTS idx_diagnosis_records_account_created
  ON diagnosis_records (account_id, created_at DESC);

ALTER TABLE public.knowledge_points ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.point_prerequisites ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.point_questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.point_chunks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.diagnosis_records ENABLE ROW LEVEL SECURITY;

-- Supabase 默认权限会给 public 新表自动授予 anon/authenticated 全量权限（含不受 RLS
-- 约束的 TRUNCATE），显式收回，只留后端直连 / service role 访问。
REVOKE ALL ON knowledge_points, point_prerequisites, point_questions,
  point_chunks, diagnosis_records FROM anon, authenticated;
