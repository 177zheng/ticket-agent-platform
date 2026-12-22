# 评测指南：接入真实 LLM 并跑出可写进简历的数字

> 目标：从「能跑通」升级到「能量化」。产出 4 个数字：分类准确率、处置动作合理率、自动解决率、平均耗时。

---

## 0. 为什么必须做这一步

面试官对 AI 项目的第一句话通常是「效果怎么样」。如果只能回答「能跑通」，说服力接近于零。

做了这一步，你能说：

> 「我构造了 30 条工单评测集覆盖 6 个类别，mock 规则引擎基线分类准确率 86.7%；接入 GLM-4.6 后提升到 XX%，主要改善在 XX 类，仍然错在 XX 类，因为……」

这一句话的信息密度，超过描述十个功能点。

而且——**mock 基线已经是个很好的对照实验**。它证明你不是只跑了一次就交差，而是有 baseline 意识。

---

## 1. 前置条件

### 1.1 服务器上有 Python 3

```bash
python3 --version
```

没有就装：

```bash
sudo dnf install -y python3
```

### 1.2 一个真实 API Key

推荐 **智谱 GLM**（国内直连、注册简单、有免费模型）：

1. 打开 https://open.bigmodel.cn/
2. 手机号注册登录
3. 右上角头像 → **API Keys** → 创建新 Key
4. 复制那串 key（形如 `xxxxxxxx.xxxxxxxxxxxxxxxx`）

> **模型选择**：
> - `glm-4-flash` —— **免费**，30 条评测完全够用，**建议先用这个跑通**
> - `glm-4.6` —— 效果更好，按量计费（这个项目跑 30 条约几分钱）

备选：DeepSeek `https://api.deepseek.com` + `deepseek-chat`（需充值，但极便宜）

---

## 2. 配置服务器接入 LLM

> ⚠️ **顺序极其重要**：先设好 API Key，**最后**才改 `LLM_MODE`，全部改完再重启。
> 如果 `mode=openai` 而 key 为空，应用会**启动失败**（`IllegalStateException`），演示站直接挂掉。

在 Workbench 终端里，**一次一条**执行（网页终端粘贴多行会失效）。

### 第 1 条：设置 API Key（把 `你的KEY` 换成真实值）

```bash
sudo sed -i 's|^LLM_API_KEY=.*|LLM_API_KEY=你的KEY|' /opt/ticket-app/env
```

### 第 2 条：确认 key 写进去了

```bash
sudo grep LLM_API_KEY /opt/ticket-app/env
```

应该看到 `LLM_API_KEY=xxxxxxxx.xxxxxxxx`。**确认非空再往下走。**

### 第 3 条：设置模型

```bash
sudo sed -i 's|^LLM_MODEL=.*|LLM_MODEL=glm-4-flash|' /opt/ticket-app/env
```

### 第 4 条：设置接口地址（智谱）

```bash
sudo sed -i 's|^LLM_BASE_URL=.*|LLM_BASE_URL=https://open.bigmodel.cn/api/paas/v4|' /opt/ticket-app/env
```

### 第 5 条：最后才切换模式

```bash
sudo sed -i 's|^LLM_MODE=.*|LLM_MODE=openai|' /opt/ticket-app/env
```

### 第 6 条：核对全部配置

```bash
sudo cat /opt/ticket-app/env
```

应该长这样：

```
LLM_MODE=openai
LLM_BASE_URL=https://open.bigmodel.cn/api/paas/v4
LLM_API_KEY=xxxxxxxx.xxxxxxxx
LLM_MODEL=glm-4-flash
JWT_SECRET=...
```

### 第 7 条：重启

```bash
sudo systemctl restart ticket-agent-platform
```

### 第 8 条：确认起来了且模式正确

```bash
curl -s http://127.0.0.1:8080/api/meta
```

期望输出：

```json
{"llmMode":"openai","model":"glm-4-flash"}
```

### 如果没起来

```bash
sudo systemctl status ticket-agent-platform --no-pager
sudo tail -n 30 /opt/ticket-app/logs/stdout.log
```

看到 `app.llm.mode=openai 但未配置 API Key` → 回到第 1 条，key 没写进去。

**紧急回滚**（把站点先救回来）：

```bash
sudo sed -i 's|^LLM_MODE=.*|LLM_MODE=mock|' /opt/ticket-app/env
sudo systemctl restart ticket-agent-platform
```

---

## 3. 先手动验证一条

**不要直接跑 30 条**。先确认单条能通，否则会浪费 30 次调用。

打开浏览器 `http://<你的服务器IP>:8080` → 登录 → 新建工单：

```
标题：VPN 连上了但打不开内网系统
描述：在家办公，VPN 显示已连接，但 OA 和 ERP 都打不开。
```

等 10~20 秒刷新详情，检查：

| 检查项 | 期望 |
|---|---|
| 状态 | 已解决 / 待人工审核 / 已转人工 |
| 类别 | 网络与接入 |
| 回复草稿 | **是一段真正的中文邮件**，引用了《VPN 接入故障排查手册》 |

如果回复草稿是「（草稿-待人工完善）...」或者内容很机械，说明还是 mock 模式，回第 2 节检查。

---

## 4. 上传评测文件

在 **Windows PowerShell** 里：

```powershell
scp "<项目路径>\eval\eval_run.py" admin@<你的服务器IP>:/tmp/eval_run.py
```

```powershell
scp "<项目路径>\eval\eval_dataset.json" admin@<你的服务器IP>:/tmp/eval_dataset.json
```

---

## 5. 运行评测

在 Workbench 终端：

### 第 1 条：建工作目录并放好文件

```bash
mkdir -p ~/eval && cp /tmp/eval_run.py /tmp/eval_dataset.json ~/eval/ && cd ~/eval && ls -l
```

应该看到两个文件。

### 第 2 条：跑

```bash
python3 ~/eval/eval_run.py
```

**预计耗时**：单线程流水线 + 每单 2 次 LLM 调用。GLM-4-Flash 大约 5~10 秒/单，**30 条约 5~8 分钟**。终端会持续打印进度。

### 第 3 条：看结果

跑完会打印：

```
==============================================================
  评测结果  (llmMode=openai, model=glm-4-flash)
==============================================================
  样本数            : 30
  分类准确率        : 90.0%  (27/30)
  处置动作合理率    : 76.7%  (23/30)
  自动解决率        : 70.0%  (21/30)
  流水线失败率      : 0.0%
  平均处理耗时      : 8.4 秒/单
--------------------------------------------------------------
  终态分布          : 已解决 21 / 转人工 6 / 待审核 3 / 失败或超时 0
--------------------------------------------------------------
  分类准确率（按类别）:
    账号与权限  5/5  100.0%
    网络与接入  5/5  100.0%
    办公设备    4/5  80.0%
    ...
```

（上面是示意数据，实际以你的运行结果为准）

同时生成两个文件：

- `report_<时间戳>.csv` —— 逐条明细，用 Excel 打开逐条看
- `report_<时间戳>.json` —— 完整结果，含每条的错误信息

### 第 4 条（重要）：看分类错误的样本

脚本最后会列出所有分类错误的样本。**这些是你面试时的金矿**：

```
  分类错误的样本（面试讲局限用）:
    [DEV-02] 期望「办公设备」→ 实际「终端设备」
          打印出来全是乱码
```

记住 1~2 个具体例子，面试被问「局限在哪」时直接讲这个，比说「准确率不高」有说服力得多。

---

## 6. 结果怎么解读

### 6.1 先在 mock 模式下跑一次做基线

在切 openai 之前，先用 mock 跑一遍（免费、几秒钟）：

```bash
python3 ~/eval/eval_run.py --out baseline_mock
```

我在本地已经帮你验证过，mock 模式的参考结果：

| 指标 | mock 基线 |
|---|---|
| 分类准确率 | **86.7%**（26/30） |
| 处置动作合理率 | 63.3% |
| 自动解决率 | 83.3% |
| 平均耗时 | 2.8 秒/单（无 LLM 调用） |

**mock 的 4 个错误样本**（关键词规则引擎的真实短板）：

| 样本 | 期望 | 实际 | 原因 |
|---|---|---|---|
| DEV-02 打印乱码 | 办公设备 | 终端设备 | 「乱码」命中了终端关键词 |
| DEV-04 打印机脱机 | 办公设备 | 网络与接入 | 「网络」关键词抢先命中 |
| MAIL-03 Outlook 弹密码框 | 企业邮箱 | 账号与权限 | 「密码」关键词优先级更高 |
| PC-04 C 盘空间不足 | 终端设备 | 业务系统 | 误命中「系统」关键词 |

这些正好说明**关键词匹配的天花板**：它只看字面，不理解语义。

### 6.2 切到 openai 再跑

```bash
python3 ~/eval/eval_run.py --out real_glm4flash
```

### 6.3 这么对比

| 指标 | mock 基线 | GLM-4-Flash | 变化 |
|---|---|---|---|
| 分类准确率 | 86.7% | ? | ? |
| 处置动作合理率 | 63.3% | ? | ? |
| 自动解决率 | 83.3% | ? | ? |
| 平均耗时 | 2.8s | ? | ? |

**这张表就是你的简历 bullet。**

如果能说出「LLM 把处置动作合理率从 63.3% 提升到 76.7%，因为规则引擎只要命中手册就自动回复，而 LLM 能根据问题复杂度判断该不该转人工」—— 这个分析深度，远超大部分实习简历。

### 6.4 指标定义

| 指标 | 定义 | 说明 |
|---|---|---|
| **分类准确率** | 类别判断正确 / 总数 | 最核心，对齐「规划 Agent」质量 |
| **处置动作合理率** | 动作落在可接受集合 / 总数 | 数据集里每条都标了可接受动作集合，命中任一即算对 |
| **自动解决率** | 判为 AUTO_REPLY 且分类正确 / 总数 | 直接体现业务价值（省了多少人工） |
| **流水线失败率** | 状态为 FAILED / 总数 | 稳定性指标 |
| **平均耗时** | 提交 → 观测到终态 | 含轮询粒度，是近似值 |

---

## 7. 排错

| 现象 | 原因 | 解决 |
|---|---|---|
| `登录失败` | 密码不对 | `--pass 你的密码` 传参 |
| `连接失败 http://127.0.0.1:8080` | 服务没起 | `sudo systemctl status ticket-agent-platform` |
| 全部 `FAILED`，errorMessage 含 `401` | API Key 无效 | 重新复制 key，注意别带空格 |
| 全部 `FAILED`，含 `超时` | 网络或模型太慢 | 换 `glm-4-flash`；或调大 `timeout-seconds` |
| 全部 `FAILED`，含 `解析...失败` | 模型没按 JSON 格式输出 | 换更擅长指令遵循的模型（`glm-4.6`） |
| 卡在「进度 0/30」很久 | LLM 调用慢或超时重试 | 正常，等；单条最多 3 次重试 × 60s |
| 跑到一半终端断了 | Workbench 会话超时 | 重新连上，看已生成的 report 文件 |
| `ModuleNotFoundError` | 用了 `python` 而不是 `python3` | 用 `python3` |

---

## 8. 跑完之后

### 8.1 把数字填进简历

打开 `项目总结与实习准备.md` 的 4.3 节，把这三个数填进去：

```
在 30 条工单评测集（6 类别）上：
- 分类准确率 XX%（mock 规则引擎基线 86.7%）
- 自动解决率 XX%
- 平均处理耗时 XX 秒/单
- 主要错误集中在 XX 类，原因是 XX
```

### 8.2 数据集可以扩容

30 条是够用的起步量。想更严谨可以扩到 100 条：

- 打开 `eval_dataset.json`，在 `cases` 数组里加条目
- `id` 保持唯一（如 `ACC-06`）
- `acceptActions` 填可接受的处置动作
- `note` 写清楚标注理由 —— **这个字段在面试时是你的底气**

### 8.3 下一步可做

- 换不同模型跑同一数据集，做 **模型对比**（glm-4-flash vs deepseek-chat vs qwen-plus）
- 调整 `temperature` 看稳定性（同一数据集跑 3 次，看准确率方差）
- 把结果整理成一张图表放进 GitHub README

---

## 附：本地已验证

这份脚本已在本地用 mock 模式完整跑通（30 条全部提交、处理、统计、生成 CSV/JSON），不是未经验证的草稿。

参考产出见同目录 `localmock_*.csv` / `localmock_*.json`。
