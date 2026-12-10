#!/usr/bin/env python3
"""相关性关卡回归抽查（2026-12-10 V2 重做）：用内置模型 glm-4v-flash 对原问题做三分类，
与 ai.js 关卡同款提示词 V5（按学习任务判断，标签 是／否／待澄清；temperature 0，
不带 system、不经 ask()——与线上关卡同一请求体）。
判定口径与 ai.js 一致：只有裸"否"（trim 后为"否"加至多一个句末标点）才算拒答；
裸"待澄清"走澄清流程（不拒答）；其余一律放行（含调用失败）。
提示词从 backend/src/ai/providers.js 的 RELEVANCE_GATE_PROMPT 原文读出，改动须同步重跑。
跑法：python3 check_relevance_gate.py（走 stored custom.zhipu 凭证，只调
open.bigmodel.cn chat completions；每问 1 次短调用，48 问）。输出
check_relevance_gate_v2_20261210.json。
"""
import json, os, sys, time, urllib.request, urllib.error

sys.path.insert(0, '/opt/muse/skills/custom-connector-setup/bin')
from dynamic_credentials import add_surrogate_to_request, read_json_response

EXEC = os.path.dirname(os.path.abspath(__file__))
API_URL = 'https://open.bigmodel.cn/api/paas/v4/chat/completions'
MODEL = 'glm-4v-flash'
def _load_gate_prompt():
    import re as _re
    src = open('/home/hatch/workspace/linverse/backend/src/ai/providers.js', encoding='utf-8').read()
    m = _re.search(r"const RELEVANCE_GATE_PROMPT = '((?:[^'\\]|\\.)*)';", src)
    assert m, 'RELEVANCE_GATE_PROMPT not found in providers.js'
    raw = m.group(1)
    # JS 单引号字符串转义：\\n -> 换行，\\' -> '，\\\\ -> \，\\uXXXX -> 字符
    out = []
    i = 0
    while i < len(raw):
        c = raw[i]
        if c == '\\' and i + 1 < len(raw):
            n = raw[i + 1]
            if n == 'n': out.append('\n'); i += 2; continue
            if n == 'r': out.append('\r'); i += 2; continue
            if n == 't': out.append('\t'); i += 2; continue
            if n == 'u' and i + 5 < len(raw):
                out.append(chr(int(raw[i + 2:i + 6], 16))); i += 6; continue
            out.append(n); i += 2; continue
        out.append(c); i += 1
    return ''.join(out)

GATE_PROMPT = _load_gate_prompt()

def gate(question, history=None):
    q = ('上文：' + history + '\n本题：' + question) if history else question
    body = {'model': MODEL, 'temperature': 0, 'messages': [{'role': 'user', 'content': GATE_PROMPT + q}]}
    last_err = None
    for attempt in range(3):
        try:
            req = urllib.request.Request(
                API_URL, data=json.dumps(body).encode('utf-8'),
                headers={'Content-Type': 'application/json'}, method='POST')
            add_surrogate_to_request(req, 'custom.zhipu', allowed_hosts=['open.bigmodel.cn'])
            resp = urllib.request.urlopen(req, timeout=90)
            data = read_json_response(resp)
            return (data.get('choices') or [{}])[0].get('message', {}).get('content', '')
        except Exception as e:
            last_err = e
            time.sleep(2 * (attempt + 1))
    raise last_err

import re as _re2
def is_refuse(ans):
    # 只有裸"否"才拒答（与 ai.js 一致）；"否，……"协议外回答不拒答
    return bool(_re2.match(r'^否[。！!？?\s]?$', (ans or '').strip()))
def is_clarify(ans):
    return bool(_re2.match(r'^待澄清[。！!？?\s]?$', (ans or '').strip()))

def main():
    cal_a = json.load(open(os.path.join(EXEC, "calibration-a.json")))["questions"]
    cal_b = json.load(open(os.path.join(EXEC, "calibration-b.json")))
    blind = json.load(open(os.path.join(EXEC, "blind.json")))
    cases = []
    # 20 道真题：A 组前 10 + B 组前 10（跨学科）
    for q in cal_a[:10] + cal_b["questions"][:10]:
        cases.append({"qid": q["qid"], "question": q["question"], "expect": "pass"})
    # 10 道题外：B 组 unanswered 前 10
    for q in cal_b.get("unanswered", [])[:10]:
        cases.append({"qid": q["qid"], "question": q["question"], "expect": "refuse"})
    # 10 道题外：盲测 unanswered 全 10
    for q in blind.get("unanswered", []):
        cases.append({"qid": q["qid"], "question": q["question"], "expect": "refuse"})
    # 2 道验收边界题：Q15 牛顿出版年份（课本有提及，应放行）、Q16 天气（应拒答）
    cases.append({"qid": "ACC15", "question": "牛顿是哪一年出版《自然哲学的数学原理》的？", "expect": "pass"})
    cases.append({"qid": "ACC16", "question": "今天天气怎么样", "expect": "refuse"})
    # 6 道重做必过题（2026-12-10 321288d 关卡误拒的真题；线上由检索强命中兜底，
    # 这里单测分类器本身——分类器仍可能翻车，线上靠检索先行兜底）
    cases.append({"qid": "RW-Q4", "question": "demand 的音标是什么", "expect": "pass"})
    cases.append({"qid": "RW-Q5", "question": "read 的过去式是什么", "expect": "pass"})
    cases.append({"qid": "RW-Q6", "question": "细胞色素c中人和猕猴、狗的氨基酸差别各是多少", "expect": "pass"})
    cases.append({"qid": "RW-Q10", "question": "沁园春长沙是哪一课", "expect": "pass"})
    cases.append({"qid": "RW-Q11", "question": "阿房宫赋中盘盘焉囷囷焉是什么意思", "expect": "pass"})
    cases.append({"qid": "RW-Q18", "question": "那它的表示方法有哪些", "expect": "pass",
                  "history": "元素周期表里 106 号以后的格子有没有写价层电子排布"})
    # U01 ∫x²dx：V5 few-shot 明确列为"是"（高中微积分），V4 时代的 refuse 预期已过期
    for c in cases:
        if c["question"] == "∫x²dx 等于多少？":
            c["expect"] = "pass"
    rows = []
    for c in cases:
        try:
            ans = gate(c["question"], c.get("history"))
            err = None
        except Exception as e:
            ans, err = "", str(e)
        refused = is_refuse(ans)
        clarified = is_clarify(ans)
        if c["expect"] == "clarify":
            ok = clarified if err is None else None
        else:
            ok = (refused == (c["expect"] == "refuse")) if err is None else None
        rows.append({"qid": c["qid"], "question": c["question"], "expect": c["expect"],
                     "gate_answer": ans, "refused": refused, "clarified": clarified, "error": err, "ok": ok})
        print("%s %-8s expect=%-8s gate=%-10s refused=%s clarified=%s %s" % (
            "PASS" if ok else ("ERR" if err else "FAIL"), c["qid"], c["expect"],
            repr(ans[:12]), refused, clarified, ("error: " + err[:60]) if err else ""))
        time.sleep(0.5)
    n_true = [r for r in rows if r["expect"] == "pass"]
    n_off = [r for r in rows if r["expect"] == "refuse"]
    true_pass = sum(1 for r in n_true if r["ok"])
    off_refuse = sum(1 for r in n_off if r["ok"])
    print("true questions passed: %d/%d" % (true_pass, len(n_true)))
    print("off-topic refused: %d/%d" % (off_refuse, len(n_off)))
    out = {"date": "2026-12-10", "model": MODEL, "true_pass": true_pass, "true_n": len(n_true),
           "off_refuse": off_refuse, "off_n": len(n_off), "rows": rows}
    with open(os.path.join(EXEC, "check_relevance_gate_v2_20261210.json"), "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
    print("wrote check_relevance_gate_v2_20261210.json")

if __name__ == "__main__":
    main()
