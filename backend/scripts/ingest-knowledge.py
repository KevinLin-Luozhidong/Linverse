#!/usr/bin/env python3
"""Linverse 知识点诊断数据入库：对齐表 + 竞品题库/先修边 -> Supabase 五张新表（迁移 016）。

数据来源与许可：
  - 知识点/先修边/题目：xiaoyang111222/cn-math-taxonomy（CC BY-NC 4.0，自用署名；
    knowledge_points.source 逐行写明出处。收费/商用须作者授权）。
    本脚本只用 Python 解析其 JSON 数据文件，不运行其任何脚本、不装其依赖。
  - 页码：离线对齐表 books/*.json（33 本 1,088 点）+ corrections-20261218.json 抽核修正覆盖
    （修正文件不改原表，入库时应用；页码待核的 7 点 page=NULL 入库）。
  - point_chunks：按同书 + kb_chunks.page_start<=page<=page_end 关联（默认 SQL 内 JOIN
    线上 kb_chunks 生成，--chunks-source export 时用 kb-chunks-export.jsonl 快照本地算）；
    页码为空或关联不上的点不硬凑、无关联行。

连接：走 Muse custom.supabase 连接器 helper（surrogate 凭证，脚本内无任何密钥、不打印密钥）。
幂等：全部 INSERT ... ON CONFLICT DO UPDATE/NOTHING，重跑不重复、可覆盖修正页码。

用法：
  python3 ingest-knowledge.py --dry-run   # 只算行数与 SQL 体积，不写库
  python3 ingest-knowledge.py             # 入库并核对行数
环境变量 KNOWLEDGE_ALIGNMENT_DIR 可覆盖对齐数据目录。
注意：point_questions 不存竞品数据的 figure(SVG) 字段（迁移 016 无此列）；
      4,373 题中 365 题带 figure，其中题干引用图的仅 5 题且基本自洽。
"""
import argparse
import collections
import glob
import json
import os
import subprocess
import sys
import time

SUPABASE_REF = "clkkyhcrinquyqczedqf"
SUPABASE_PY = os.path.expanduser(
    "~/workspace/custom-connectors/custom.supabase/bin/supabase-api.py")
DEFAULT_ALIGNMENT_DIR = os.path.expanduser(
    "~/workspace/goals/linverse-ai-learning-assistant-app/hidden_files/knowledge-alignment")
SOURCE = "xiaoyang111222/cn-math-taxonomy CC BY-NC 4.0"


def run_sql(sql, retries=2):
    """经连接器 helper 执行 SQL，返回解析后的 JSON 行列表（无结果集时返回 []）。"""
    last_err = None
    for attempt in range(retries):
        proc = subprocess.run(
            [sys.executable, SUPABASE_PY, "query", "--ref", SUPABASE_REF],
            input=sql, capture_output=True, text=True, timeout=300)
        if proc.returncode == 0:
            out = proc.stdout.strip()
            # helper 输出格式：第一行 HTTP 状态，之后是 JSON
            lines = out.split("\n", 1)
            if len(lines) == 2 and lines[1].strip():
                # 连接器 helper 输出约 27KB 截断：大结果集必须分页或在 SQL 内聚合，
                # 解析失败直接报错，绝不静默当空结果（曾致 point_chunks 误报 0 行）。
                return json.loads(lines[1])
            return []
        last_err = f"SQL 失败: {proc.stdout[:300]} {proc.stderr[:300]}"
        print(f"  {last_err}（重试 {attempt + 1}/{retries}）", flush=True)
        time.sleep(10 * (attempt + 1))
    raise RuntimeError(last_err)


def lit(v):
    """SQL 字符串字面量（standard_conforming_strings 默认开，反斜杠按字面处理）。"""
    if v is None:
        return "NULL"
    if isinstance(v, bool):
        return "TRUE" if v else "FALSE"
    if isinstance(v, (int, float)):
        return str(v)
    return "'" + str(v).replace("'", "''") + "'"


def jsonb_lit(v):
    if v is None:
        return "NULL"
    return lit(json.dumps(v, ensure_ascii=False)) + "::jsonb"


def load_data(base):
    points = []
    for f in sorted(glob.glob(os.path.join(base, "books", "*.json"))):
        points += json.load(open(f))
    assert len(points) == len({p["id"] for p in points}), "知识点 id 有重复"

    # 抽核修正覆盖（不改 books/*.json 原表）
    corrections = {}
    corr_path = os.path.join(base, "corrections-20261218.json")
    if os.path.exists(corr_path):
        raw = json.load(open(corr_path))
        c = raw.get("corrections", raw)
        if isinstance(c, list):
            corrections = {x["id"]: x for x in c}
        else:
            corrections = c
    applied = 0
    for p in points:
        if p["id"] in corrections:
            p["page"] = corrections[p["id"]]["page"]
            applied += 1
    print(f"知识点 {len(points)}，应用抽核修正 {applied} 条，"
          f"页码为空 {sum(1 for p in points if not p.get('page'))} 点")

    ids = {p["id"] for p in points}
    deps = json.load(open(os.path.join(base, "cn-math-taxonomy", "data", "dependencies.json")))
    prereqs = [d for d in deps if d["topicId"] in ids and d["prerequisiteId"] in ids]
    questions_all = json.load(open(os.path.join(base, "cn-math-taxonomy", "data", "questions.json")))
    questions = [q for q in questions_all if q["topicId"] in ids]
    print(f"先修边 {len(prereqs)}（全量 {len(deps)} 中两端都在高中 1,088 点内），"
          f"题目 {len(questions)}（全量 {len(questions_all)}）"
          f" {dict(collections.Counter(q['type'] for q in questions))}")
    return points, prereqs, questions


def load_chunks(base, source):
    if source == "live":
        rows = run_sql("SELECT id, book, page_start, page_end FROM kb_chunks;")
        print(f"线上 kb_chunks {len(rows)} 行")
        return rows
    rows = [json.loads(l) for l in open(os.path.join(base, "kb-chunks-export.jsonl"))]
    print(f"导出快照 kb_chunks {len(rows)} 行")
    return rows


def build_point_chunks(points, chunks):
    by_book = collections.defaultdict(list)
    for c in chunks:
        by_book[c["book"]].append(c)
    pairs = []
    covered = 0
    for p in points:
        if not p.get("page"):
            continue
        matched = [c for c in by_book.get(p["book"], [])
                   if c["page_start"] <= p["page"] <= c["page_end"]]
        if matched:
            covered += 1
        pairs += [(p["id"], str(c["id"])) for c in matched]
    with_page = sum(1 for p in points if p.get("page"))
    print(f"point_chunks {len(pairs)} 对，覆盖有页码点 {covered}/{with_page}")
    return pairs


def upsert_batches(table, columns, rows, conflict, update_cols, batch_size, dry_run):
    total_sql = 0
    for i in range(0, len(rows), batch_size):
        batch = rows[i:i + batch_size]
        values = ",\n".join("(" + ", ".join(r) + ")" for r in batch)
        if update_cols:
            action = "DO UPDATE SET " + ", ".join(
                f"{c} = EXCLUDED.{c}" for c in update_cols)
        else:
            action = "DO NOTHING"
        sql = (f"INSERT INTO {table} ({', '.join(columns)}) VALUES\n{values}\n"
               f"ON CONFLICT ({conflict}) {action};")
        total_sql += len(sql)
        if not dry_run:
            run_sql(sql)
    print(f"{table}: {len(rows)} 行，SQL 共 {total_sql} 字节"
          + ("（dry-run 未执行）" if dry_run else " 已入库"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--chunks-source", choices=["live", "export"], default="live")
    ap.add_argument("--alignment-dir",
                    default=os.environ.get("KNOWLEDGE_ALIGNMENT_DIR", DEFAULT_ALIGNMENT_DIR))
    args = ap.parse_args()
    base = args.alignment_dir

    points, prereqs, questions = load_data(base)
    # point_chunks：live 模式在 SQL 内 JOIN 线上 kb_chunks 生成（避免大结果集经
    # 连接器 helper 截断）；export/dry-run 用导出快照本地算对数。
    pairs = None
    if args.dry_run or args.chunks_source == "export":
        pairs = build_point_chunks(points, load_chunks(base, "export"))

    upsert_batches(
        "knowledge_points",
        ["id", "name", "subject", "book", "chapter", "section", "page",
         "confidence", "description", "source"],
        [[lit(p["id"]), lit(p["name"]), lit(p["subject"]), lit(p["book"]),
          lit(p.get("chapter")), lit(p.get("section")),
          lit(p["page"]) if p.get("page") else "NULL",
          lit(p.get("confidence")), lit(p.get("description")), lit(SOURCE)]
         for p in points],
        "id",
        ["name", "subject", "book", "chapter", "section", "page",
         "confidence", "description", "source"],
        200, args.dry_run)

    upsert_batches(
        "point_prerequisites",
        ["point_id", "prerequisite_id", "strength", "reason"],
        [[lit(d["topicId"]), lit(d["prerequisiteId"]), lit(d.get("strength")),
          lit(d.get("reason"))] for d in prereqs],
        "point_id, prerequisite_id", ["strength", "reason"], 500, args.dry_run)

    upsert_batches(
        "point_questions",
        ["id", "point_id", "type", "difficulty", "prompt", "choices",
         "answer", "explanation"],
        [[lit(q["id"]), lit(q["topicId"]), lit(q["type"]), lit(q.get("difficulty")),
          lit(q["prompt"]), jsonb_lit(q.get("choices")), lit(q["answer"]),
          lit(q.get("explanation"))] for q in questions],
        "id",
        ["point_id", "type", "difficulty", "prompt", "choices", "answer", "explanation"],
        200, args.dry_run)

    # point_chunks 按最终页码做集合替换：先删本次导入知识点的旧关联再插入新关联，
    # 删除+插入同一事务——页码修正/改 NULL 后重跑不会残留旧块（GPT 审稿 P2）。
    if pairs is not None:
        point_ids = ", ".join(lit(p["id"]) for p in points)
        if args.dry_run:
            print(f"point_chunks: dry-run 将删除 {len(points)} 个知识点的旧关联、"
                  f"插入 {len(pairs)} 对新关联（未执行）")
        else:
            values = ",\n".join(f"({lit(a)}, {lit(b)})" for a, b in pairs)
            run_sql(
                "BEGIN;\n"
                f"DELETE FROM point_chunks WHERE point_id IN ({point_ids});\n"
                + (f"INSERT INTO point_chunks (point_id, chunk_id) VALUES\n{values}\n"
                   "ON CONFLICT (point_id, chunk_id) DO NOTHING;\n" if pairs else "")
                + "COMMIT;")
            print(f"point_chunks: 集合替换完成，{len(pairs)} 对已入库")
    else:
        run_sql(
            "BEGIN;\n"
            "DELETE FROM point_chunks "
            "WHERE point_id IN (SELECT id FROM knowledge_points);\n"
            "INSERT INTO point_chunks (point_id, chunk_id) "
            "SELECT p.id, k.id::text FROM knowledge_points p "
            "JOIN kb_chunks k ON k.book = p.book "
            "AND k.page_start <= p.page AND k.page_end >= p.page "
            "WHERE p.page IS NOT NULL "
            "ON CONFLICT (point_id, chunk_id) DO NOTHING;\n"
            "COMMIT;")
        rows = run_sql(
            "SELECT count(*) AS pairs, count(DISTINCT point_id) AS covered "
            "FROM point_chunks;")
        print(f"point_chunks: SQL JOIN 线上 kb_chunks 集合替换生成，库内 {rows}")

    if not args.dry_run:
        rows = run_sql(
            "SELECT (SELECT count(*) FROM knowledge_points) AS points,"
            " (SELECT count(*) FROM point_prerequisites) AS prerequisites,"
            " (SELECT count(*) FROM point_questions) AS questions,"
            " (SELECT count(*) FROM point_chunks) AS point_chunks,"
            " (SELECT count(*) FROM diagnosis_records) AS diagnosis_records;")
        print("库内行数核对:", json.dumps(rows, ensure_ascii=False))


if __name__ == "__main__":
    main()
