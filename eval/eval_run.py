#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
企业工单多智能体平台 · 评测脚本
================================================
用途：批量提交评测集工单 → 等待流水线处理 → 统计分类准确率与处置动作合理率

只用 Python 标准库，无需 pip install。

用法（在服务器上）：
    python3 eval_run.py
    python3 eval_run.py --base http://127.0.0.1:8080 --user admin --pass admin123
    python3 eval_run.py --dataset eval_dataset.json --out report

产出：
    report_<时间戳>.csv    逐条明细（可用 Excel 打开）
    report_<时间戳>.json   完整结果
    控制台打印汇总指标

指标说明：
    分类准确率   = 类别判断正确的工单数 / 总数
    动作合理率   = 处置动作落在「可接受集合」内的工单数 / 总数
    自动解决率   = 判定为 AUTO_REPLY 且分类正确的工单数 / 总数
    失败率       = 流水线执行到 FAILED 的工单数 / 总数
"""

import argparse
import csv
import json
import os
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime

# 终态：到达这些状态就停止轮询
TERMINAL = {"RESOLVED", "ESCALATED", "HUMAN_REVIEW", "FAILED"}
# 完全处理失败（不是正常业务终态）
BROKEN = {"FAILED"}


def log(msg):
    print(msg, flush=True)


def api(base, path, method="GET", body=None, token=None, timeout=120):
    """调用后端接口，返回解析后的 JSON（或 None）"""
    url = base.rstrip("/") + path
    data = None
    headers = {"Content-Type": "application/json; charset=utf-8",
               "Accept": "application/json"}
    if body is not None:
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
    if token:
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8")
            return json.loads(raw) if raw.strip() else None
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")
        raise RuntimeError("HTTP %s %s -> %s" % (e.code, path, detail[:300]))
    except urllib.error.URLError as e:
        raise RuntimeError("连接失败 %s: %s" % (url, e.reason))


def login(base, username, password):
    for path in ("/api/auth/login", "/api/login"):
        try:
            r = api(base, path, "POST", {"username": username, "password": password})
            if r and r.get("token"):
                log("登录成功：%s（角色 %s）" % (r.get("username"), r.get("role")))
                return r["token"]
        except RuntimeError as e:
            last = e
            continue
    raise RuntimeError("登录失败，请检查用户名密码或接口路径: %s" % last)


def check_meta(base):
    """确认当前 LLM 模式，避免在 mock 模式下误以为是真实模型评测"""
    try:
        m = api(base, "/api/meta")
        mode = m.get("llmMode")
        model = m.get("model")
        log("当前 LLM 模式：%s，模型：%s" % (mode, model))
        return mode, model
    except Exception:
        log("（未能读取 /api/meta）")
        return None, None


def poll_until_done(base, token, tid, deadline):
    """轮询单张工单直到终态，返回最后一次的工单视图"""
    while time.time() < deadline:
        t = api(base, "/api/tickets/%d" % tid, token=token)
        if t and t.get("status") in TERMINAL:
            return t
        time.sleep(3)
    return api(base, "/api/tickets/%d" % tid, token=token)


def main():
    ap = argparse.ArgumentParser(description="工单平台智能体评测")
    ap.add_argument("--base", default="http://127.0.0.1:8080", help="服务地址")
    ap.add_argument("--user", default="admin", help="登录用户名")
    ap.add_argument("--pass", dest="password", default="admin123", help="登录密码")
    ap.add_argument("--dataset", default="eval_dataset.json", help="评测集文件")
    ap.add_argument("--out", default="report", help="输出文件前缀")
    ap.add_argument("--max-wait", type=int, default=3600, help="整体最长等待秒数")
    ap.add_argument("--interval", type=int, default=6, help="轮询间隔秒数")
    args = ap.parse_args()

    if not os.path.exists(args.dataset):
        log("找不到评测集文件：%s" % args.dataset)
        sys.exit(1)

    with open(args.dataset, "r", encoding="utf-8") as f:
        ds = json.load(f)
    cases = ds["cases"]
    log("载入评测集：%d 条，类别 %s" % (len(cases), "、".join(ds.get("categories", []))))

    mode, model = check_meta(args.base)
    token = login(args.base, args.user, args.password)

    # ---------- 1. 批量提交 ----------
    log("\n[1/3] 提交工单 ...")
    created = []
    t0 = time.time()
    for i, c in enumerate(cases, 1):
        try:
            v = api(args.base, "/api/tickets", "POST",
                    {"title": c["title"], "description": c["description"]}, token=token)
            created.append({
                "id": v["id"],
                "case": c,
                "submitEpoch": time.time(),
            })
            log("  [%2d/%d] #%s  %s" % (i, len(cases), v["id"], c["title"]))
        except RuntimeError as e:
            log("  [%2d/%d] 提交失败：%s" % (i, len(cases), e))
            created.append({"id": None, "case": c, "submitEpoch": time.time(), "error": str(e)})

    ok = [x for x in created if x["id"]]
    log("提交完成：成功 %d 条，失败 %d 条，耗时 %.1fs" % (len(ok), len(created) - len(ok), time.time() - t0))

    if not ok:
        log("没有任何工单提交成功，退出。")
        sys.exit(1)

    # ---------- 2. 轮询等待 ----------
    log("\n[2/3] 等待流水线处理（单线程队列，请耐心）...")
    deadline = time.time() + args.max_wait
    results = []
    while True:
        pending = [x for x in ok if "view" not in x]
        if not pending:
            break
        if time.time() > deadline:
            log("  达到最长等待时间（%ds），%d 条仍未完成，按超时记录" % (args.max_wait, len(pending)))
            break
        for x in pending:
            try:
                v = api(args.base, "/api/tickets/%d" % x["id"], token=token)
                if v.get("status") in TERMINAL:
                    x["view"] = v
                    x["doneEpoch"] = time.time()
            except RuntimeError:
                pass
        done = len(ok) - len([x for x in ok if "view" not in x])
        log("  进度 %d/%d" % (done, len(ok)))
        if done < len(ok):
            time.sleep(args.interval)

    # ---------- 3. 统计 ----------
    log("\n[3/3] 统计中 ...")
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    rows = []
    for x in created:
        c = x["case"]
        v = x.get("view")
        row = {
            "caseId": c["id"],
            "ticketId": x["id"],
            "title": c["title"],
            "expectCategory": c["expectCategory"],
            "actualCategory": None,
            "categoryCorrect": False,
            "priority": None,
            "actualAction": None,
            "acceptActions": "/".join(c["acceptActions"]),
            "actionAcceptable": False,
            "status": "NOT_CREATED" if x["id"] is None else ("TIMEOUT" if v is None else v.get("status")),
            "triageConfidence": None,
            "replyConfidence": None,
            "elapsedSec": None,
            "errorMessage": None,
            "note": c.get("note", ""),
        }
        if v:
            row["actualCategory"] = v.get("category")
            row["categoryCorrect"] = (v.get("category") == c["expectCategory"])
            row["priority"] = v.get("priority")
            row["actualAction"] = v.get("suggestedAction")
            row["actionAcceptable"] = v.get("suggestedAction") in c["acceptActions"]
            row["triageConfidence"] = v.get("triageConfidence")
            row["replyConfidence"] = v.get("replyConfidence")
            row["errorMessage"] = v.get("errorMessage")
            if x.get("doneEpoch"):
                row["elapsedSec"] = round(x["doneEpoch"] - x["submitEpoch"], 1)
        rows.append(row)

    total = len(rows)
    cat_ok = sum(1 for r in rows if r["categoryCorrect"])
    act_ok = sum(1 for r in rows if r["actionAcceptable"])
    auto_ok = sum(1 for r in rows if r["actualAction"] == "AUTO_REPLY" and r["categoryCorrect"])
    broken = sum(1 for r in rows if r["status"] in BROKEN)
    resolved = sum(1 for r in rows if r["status"] == "RESOLVED")
    escalated = sum(1 for r in rows if r["status"] == "ESCALATED")
    need_human = sum(1 for r in rows if r["status"] == "HUMAN_REVIEW")
    elapsed = sorted(r["elapsedSec"] for r in rows if r["elapsedSec"])
    # ⚠️ 重要：所有工单是批量一次性提交的，elapsedSec = 排队等待 + 实际处理。
    # 流水线是单线程串行队列，所以平均值会被队尾的长等待严重污染（30 条时能到 180 秒以上）。
    # 真实单条处理能力要用「首单到末单的时间窗口 / 间隔数」推算。
    if len(elapsed) >= 2:
        span = elapsed[-1] - elapsed[0]
        throughput = round(span / (len(elapsed) - 1), 1)
    else:
        span = None
        throughput = round(elapsed[0], 1) if elapsed else None
    avg_e2e = round(sum(elapsed) / len(elapsed), 1) if elapsed else None
    first_ticket = elapsed[0] if elapsed else None
    last_ticket = elapsed[-1] if elapsed else None

    # 按类别统计
    by_cat = {}
    for r in rows:
        k = r["expectCategory"]
        d = by_cat.setdefault(k, {"n": 0, "hit": 0})
        d["n"] += 1
        d["hit"] += 1 if r["categoryCorrect"] else 0

    def pct(a, b):
        return "%.1f%%" % (100.0 * a / b) if b else "N/A"

    # ---------- 输出 ----------
    csv_path = "%s_%s.csv" % (args.out, stamp)
    with open(csv_path, "w", encoding="utf-8-sig", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)

    summary = {
        "timestamp": stamp,
        "llmMode": mode,
        "llmModel": model,
        "datasetVersion": ds.get("version"),
        "total": total,
        "categoryAccuracy": round(100.0 * cat_ok / total, 1) if total else 0,
        "actionAcceptRate": round(100.0 * act_ok / total, 1) if total else 0,
        "autoResolveRate": round(100.0 * auto_ok / total, 1) if total else 0,
        "failRate": round(100.0 * broken / total, 1) if total else 0,
        "statusDist": {"RESOLVED": resolved, "ESCALATED": escalated, "HUMAN_REVIEW": need_human,
                       "FAILED_OR_TIMEOUT": total - resolved - escalated - need_human},
        "avgEndToEndSec": avg_e2e,
        "steadyThroughputSecPerTicket": throughput,
        "queueWindowSec": round(span, 1) if span else None,
        "firstTicketSec": first_ticket,
        "lastTicketQueueWaitSec": last_ticket,
        "byCategory": {k: {"n": v["n"], "hit": v["hit"],
                           "acc": round(100.0 * v["hit"] / v["n"], 1)} for k, v in by_cat.items()},
        "errors": [{"caseId": r["caseId"], "status": r["status"], "error": r["errorMessage"]}
                   for r in rows if r["status"] in BROKEN or r["status"] == "TIMEOUT"],
    }
    json_path = "%s_%s.json" % (args.out, stamp)
    with open(json_path, "w", encoding="utf-8") as f:
        json.dump({"summary": summary, "details": rows}, f, ensure_ascii=False, indent=2)

    print("")
    print("=" * 62)
    print("  评测结果  (llmMode=%s, model=%s)" % (mode, model))
    print("=" * 62)
    print("  样本数            : %d" % total)
    print("  分类准确率        : %s  (%d/%d)" % (pct(cat_ok, total), cat_ok, total))
    print("  处置动作合理率    : %s  (%d/%d)" % (pct(act_ok, total), act_ok, total))
    print("  自动解决率        : %s  (%d/%d)" % (pct(auto_ok, total), auto_ok, total))
    print("  流水线失败率      : %s" % pct(broken, total))
    if throughput is not None:
        print("  真实单条吞吐      : %.1f 秒/单  (%.1f 单/分钟)" % (throughput, 60.0 / throughput if throughput else 0))
    if span is not None:
        print("  30 条处理窗口     : %.0f 秒  队尾最长等待 %.0f 秒" % (span, last_ticket))
    if avg_e2e is not None:
        print("  端到端耗时(含排队): %.1f 秒/单  ← 含排队，不能当处理能力写" % avg_e2e)
    print("-" * 62)
    print("  终态分布          : 已解决 %d / 转人工 %d / 待审核 %d / 失败或超时 %d"
          % (resolved, escalated, need_human, total - resolved - escalated - need_human))
    print("-" * 62)
    print("  分类准确率（按类别）:")
    for k, v in by_cat.items():
        print("    %-10s %d/%d  %s" % (k, v["hit"], v["n"], pct(v["hit"], v["n"])))
    print("=" * 62)

    # 分类错误的样本，最适合面试时讲「局限在哪」
    wrong = [r for r in rows if not r["categoryCorrect"]]
    if wrong:
        print("\n  分类错误的样本（面试讲局限用）:")
        for r in wrong:
            print("    [%s] 期望「%s」→ 实际「%s」" % (r["caseId"], r["expectCategory"], r["actualCategory"]))
            print("          %s" % r["title"])
    else:
        print("\n  ✅ 全部分类正确")

    if summary["errors"]:
        print("\n  执行失败/超时:")
        for e in summary["errors"]:
            print("    [%s] %s  %s" % (e["caseId"], e["status"], (e["error"] or "")[:120]))

    print("")
    print("  明细 CSV : %s" % os.path.abspath(csv_path))
    print("  完整 JSON: %s" % os.path.abspath(json_path))
    print("")
    print("  简历可写：在 %d 条工单评测集上，分类准确率 %s，自动解决率 %s，单条处理吞吐 %s 秒/单"
          % (total, pct(cat_ok, total), pct(auto_ok, total),
             ("%.1f" % throughput) if throughput else "N/A"))


if __name__ == "__main__":
    main()
