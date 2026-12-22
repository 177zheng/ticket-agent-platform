#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
单条冒烟测试：验证 LLM 是否真的接上了
================================================
在跑 30 条评测之前先跑这个，避免模型名错误 / key 无效导致白跑。

用法：
    python3 smoke_test.py
    python3 smoke_test.py --base http://<你的服务器IP>:8080
    python3 smoke_test.py --text "打印机卡纸了取不出来"

检查项：
    1. 服务是否在线、当前 LLM 模式
    2. 提交 1 条工单，能否走完流水线
    3. 类别/优先级是否合理
    4. 回复草稿是否是「真正的 LLM 生成内容」（而不是 mock 模板）
    5. 是否有报错
"""

import argparse
import json
import sys
import time
import urllib.error
import urllib.request

TERMINAL = {"RESOLVED", "ESCALATED", "HUMAN_REVIEW", "FAILED"}


def api(base, path, method="GET", body=None, token=None, timeout=120):
    url = base.rstrip("/") + path
    data = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
    headers = {"Content-Type": "application/json; charset=utf-8", "Accept": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read().decode("utf-8")
            return json.loads(raw) if raw.strip() else None
    except urllib.error.HTTPError as e:
        raise RuntimeError("HTTP %s %s -> %s" % (e.code, path, e.read().decode("utf-8", "replace")[:400]))
    except urllib.error.URLError as e:
        raise RuntimeError("连接失败 %s: %s" % (url, e.reason))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="http://127.0.0.1:8080")
    ap.add_argument("--user", default="admin")
    ap.add_argument("--pass", dest="password", default="admin123")
    ap.add_argument("--title", default="VPN 连上了但打不开内网系统")
    ap.add_argument("--text", default="在家办公，VPN 客户端显示已连接成功，但是 OA 和 ERP 都打不开，重启电脑也没用。")
    ap.add_argument("--wait", type=int, default=180, help="单条最长等待秒数")
    args = ap.parse_args()

    print("=" * 60)
    print("  冒烟测试  ->  %s" % args.base)
    print("=" * 60)

    # ---- 1. 等服务就绪（刚重启可能还没起来）----
    meta = None
    for i in range(40):
        try:
            meta = api(args.base, "/api/meta", timeout=5)
            break
        except RuntimeError:
            time.sleep(2)
    if not meta:
        print("[X] 服务未响应，请检查 systemctl status ticket-agent-platform")
        sys.exit(1)

    mode = meta.get("llmMode")
    print("[1] 服务在线   llmMode=%s  model=%s" % (mode, meta.get("model")))
    if mode != "openai":
        print("    [X] 模式仍是 %s，不是 openai —— 配置没生效，别继续跑评测" % mode)
        sys.exit(1)
    print("    [OK] 已运行在真实 LLM 模式")

    # ---- 2. 登录 ----
    token = None
    for path in ("/api/auth/login", "/api/login"):
        try:
            r = api(args.base, path, "POST", {"username": args.user, "password": args.password})
            token = r.get("token")
            if token:
                print("[2] 登录成功   %s / %s" % (r.get("username"), r.get("role")))
                break
        except RuntimeError as e:
            last = e
    if not token:
        print("[X] 登录失败：%s" % last)
        sys.exit(1)

    # ---- 3. 提交工单 ----
    v = api(args.base, "/api/tickets", "POST", {"title": args.title, "description": args.text}, token=token)
    tid = v["id"]
    print("[3] 已提交工单 #%s：%s" % (tid, args.title))

    # ---- 4. 轮询 ----
    print("[4] 等待流水线处理（含 2 次 LLM 调用，通常 10~40 秒）...")
    deadline = time.time() + args.wait
    view = None
    while time.time() < deadline:
        time.sleep(3)
        view = api(args.base, "/api/tickets/%d" % tid, token=token)
        if view.get("status") in TERMINAL:
            break
        print("    ... 当前状态 %s" % view.get("status"))
    else:
        print("    [!] 超时 %d 秒，当前状态 %s" % (args.wait, view.get("status") if view else "?"))

    print("")
    print("-" * 60)
    print("  结果")
    print("-" * 60)
    print("  状态        : %s (%s)" % (view.get("statusLabel"), view.get("status")))
    print("  类别        : %s" % view.get("category"))
    print("  优先级      : %s (%s)" % (view.get("priorityLabel"), view.get("priority")))
    print("  处理组      : %s" % view.get("assignedTeam"))
    print("  分诊置信度  : %s" % view.get("triageConfidence"))
    print("  处置建议    : %s (%s)" % (view.get("suggestedActionLabel"), view.get("suggestedAction")))
    print("  回复置信度  : %s" % view.get("replyConfidence"))
    subs = view.get("subtasks") or []
    print("  拆解子任务  : %d 条" % len(subs))
    for i, s in enumerate(subs, 1):
        print("      %d. %s" % (i, s))
    manuals = view.get("manuals") or []
    print("  命中手册    : %d 条" % len(manuals))
    for m in manuals:
        print("      《%s》" % m.get("sourceTitle"))
    if view.get("failedStep"):
        print("  !! 失败阶段 : %s" % view.get("failedStep"))
    if view.get("errorMessage"):
        print("  !! 错误信息 : %s" % view.get("errorMessage"))

    draft = (view.get("replyDraft") or "").strip()
    print("")
    print("  回复草稿（前 600 字）：")
    print("  " + "-" * 56)
    for line in draft[:600].split("\n"):
        print("  | " + line)
    if len(draft) > 600:
        print("  | ...（共 %d 字）" % len(draft))
    print("  " + "-" * 56)

    # ---- 5. 判定 ----
    print("")
    ok = True
    if view.get("status") == "FAILED":
        print("[X] 流水线失败 —— 不要继续跑 30 条，先解决这个问题")
        ok = False
    elif len(draft) < 60:
        print("[X] 回复草稿过短（%d 字），不像 LLM 生成的完整邮件" % len(draft))
        ok = False
    elif "草稿-待人工完善" in draft:
        print("[X] 回复草稿是 mock 模板 —— 模式没真正切过去")
        ok = False
    else:
        print("[OK] 回复草稿是完整中文邮件（%d 字），LLM 已生效" % len(draft))

    if not manuals:
        print("[!] 未命中任何运维手册 —— 检索可能有问题（不影响评测，但值得注意）")
    print("=" * 60)
    print("  可以继续跑评测" if ok else "  先修问题，别急着跑评测")
    print("=" * 60)
    sys.exit(0 if ok else 2)


if __name__ == "__main__":
    main()
