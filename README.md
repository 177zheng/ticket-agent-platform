# 企业工单多智能体处理平台

多 Agent 协同自动处理企业 IT 工单：**规划 Agent** 拆解分类工单，**检索 Agent** 查运维手册（RAG）和历史相似工单，**回复 Agent** 生成回复草稿并给出处置建议，支持自动回复、人工审核、转人工的完整业务闭环，含状态机流转审计与失败重试。

**技术栈**：Java 21 · Spring Boot 3.5 · Spring Data JPA · H2/MySQL/PostgreSQL · Vue 3 · Vite · Element Plus · ECharts

[![CI](https://github.com/177zheng/ticket-agent-platform/actions/workflows/ci.yml/badge.svg)](https://github.com/177zheng/ticket-agent-platform/actions/workflows/ci.yml)

![技术架构](https://img.shields.io/badge/后端-Spring%20Boot%203.5-6DB33F) ![前端](https://img.shields.io/badge/前端-Vue3%20%2B%20Element%20Plus-42b883) ![Agent](https://img.shields.io/badge/Agent-多智能体流水线-blue)

## 架构

```
                 ┌─────────────── Vue3 + Element Plus 管理端 ───────────────┐
                 │  仪表盘(统计图表)   工单管理(审核/重试)   知识库(导入/检索) │
                 └──────────────────────────┬───────────────────────────────┘
                                            │ REST API（构建产物打进同一个 jar）
邮件/页面 提交工单                           ▼
      │        Spring Boot 后端
      ▼
 NEW ──► TRIAGING ──► RETRIEVING ──► DRAFTING ──┬─► HUMAN_REVIEW ─► RESOLVED
        (规划Agent)    (检索Agent)    (回复Agent)  ├─► RESOLVED(自动发邮件)
            │            │              │         └─► ESCALATED ──► RESOLVED(人工关闭)
            └────────────┴──────────────┴──► FAILED(记录失败阶段，支持断点重试)
```

- **规划 Agent（TriageAgent）**：输出类别/优先级/处理组/处理步骤（LLM 结构化输出）
- **检索 Agent（RetrievalAgent）**：知识库 RAG 检索 + 历史已解决工单相似案例检索
- **回复 Agent（ReplyAgent）**：综合分诊与检索结果生成回复草稿，决策 AUTO_REPLY / NEED_HUMAN / ESCALATE
- **编排器（TicketPipeline）**：单线程顺序执行，每阶段独立事务（REQUIRES_NEW），失败落 FAILED 并记录失败阶段；重试从断点续跑，已完成阶段不重算
- **紧急升级兜底（EscalationRule）**：命中组织级/事故级关键字（全员 / 全公司 / 整个部门 / 生产事故 / 宕机…）时**强制 ESCALATE**，覆盖 Agent 判断并写审计事件——生产级故障不交给概率模型单独决定（由来与实测数据见「效果评测」）
- **LLM 双模式**：`mock`（内置规则引擎，无需 API Key）/ `openai`（任意 OpenAI 兼容接口，含 3 次指数退避重试、4xx 不重试）

## 快速开始

三选一，从快到重：

**方式 A：Docker 一键启动（推荐，什么都不用装）**

```bash
docker compose up -d --build
# 浏览器访问 http://127.0.0.1:8080（admin / admin123）
```

自动完成：多阶段构建镜像（Maven 编译 → JRE 运行）→ 启动 MySQL 8（utf8mb4、自动建库）→ 等健康检查通过后启动应用。头像与数据落在宿主机 `./data` 和命名卷，`docker compose down` 不丢数据。

**方式 B：本机 JDK 直接跑**（要求 JDK 21+、Maven 3.6.3+；仓库已含前端构建产物）：

```bash
mvn -DskipTests package
java -jar target/ticket-agent-platform-0.1.0-SNAPSHOT.jar
```

**方式 C：前端开发模式**（Node 16+）：

```bash
cd frontend && npm install --registry=https://registry.npmmirror.com && npm run dev
```

首次启动自动灌入 **默认管理员 + 6 篇运维手册 + 6 条历史工单**。

### 登录与权限

- **管理员**：用户名 `admin`，密码 `admin123`（系统预置，注册接口不开放管理员角色——即使请求里带 `role=ADMIN` 也会被强制为员工）
- **员工**：登录页点「注册员工账号」自助注册

| 能力 | 员工 EMPLOYEE | 管理员 ADMIN |
|---|---|---|
| 提交工单（触发 Agent 流水线） | ✅ | ✅ |
| 查看工单 | 仅自己提交的 | 全量 |
| 仪表盘统计 | 仅自己的数据（scope=MINE） | 全局（scope=ALL） |
| 人工审核/驳回回复草稿 | ❌ 403 | ✅ |
| 失败工单断点重试 / 关闭转人工工单 | ❌ 403 | ✅ |
| 知识库导入/检索（页面与接口） | ❌ 403 | ✅ |

技术实现：Spring Security 无状态会话 + 手写 HS256 JWT（零第三方依赖）+ `@PreAuthorize` 方法级权限 + 前端路由守卫与按角色渲染；密码 BCrypt 哈希存储；提单人信息取自登录态、后端写入，客户端不可伪造。

### 前端开发模式（热更新）

```bash
cd frontend
npm install --registry=https://registry.npmmirror.com   # 首次
npm run dev        # 开发服务器 http://localhost:5173，/api 自动代理到 8080
npm run build      # 构建产物直接输出到后端 static 目录，重新打包即可
```

### 接入真实大模型（任意 OpenAI 兼容接口）

```bash
export LLM_API_KEY=你的key
java -jar target/*.jar --app.llm.mode=openai --app.llm.model=glm-4.6
```

DeepSeek：`--app.llm.base-url=https://api.deepseek.com`；本地 Ollama：`--app.llm.base-url=http://localhost:11434/v1`。

### 换数据库：MySQL / PostgreSQL

默认用嵌入式 H2（零配置）；三选一，只差一个启动参数：

```bash
# 本机 MySQL（需先建库: CREATE DATABASE ticketdb DEFAULT CHARACTER SET utf8mb4;）
java -jar target/*.jar --spring.profiles.active=mysql
#   连接默认 root/123456，可用 DB_USER / DB_PASSWORD 环境变量覆盖

# PostgreSQL
java -jar target/*.jar --spring.profiles.active=postgres
```

切换后是全新空库（自动建表+重新灌种子数据），H2 的旧数据文件 `data/ticketdb.mv.db` 仍保留、互不影响；去掉启动参数即回到 H2。Windows 下也可直接双击 `start.bat`（H2）或 `start-mysql.bat`（MySQL）。

## API 一览

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/api/tickets` | 创建工单，自动触发流水线 |
| GET | `/api/tickets` / `/{id}` | 列表 / 详情（含事件时间线） |
| POST | `/api/tickets/{id}/retry` | 失败重试（从失败阶段断点续跑） |
| POST | `/api/tickets/{id}/review` | 人工审核 `{approve, comment}` |
| POST | `/api/tickets/{id}/close` | 转人工工单处理完毕关闭 |
| GET | `/api/tickets/stats` | 状态/类别分布统计 |
| POST | `/api/knowledge/manual` | 导入运维手册 `{title, content}`（自动切块） |
| GET | `/api/knowledge/manuals` / `/search?q=` | 手册列表 / 检索调试 |
| GET | `/api/meta` | 运行元信息（LLM 模式等） |
| POST | `/api/auth/register` | 员工自助注册（角色强制 EMPLOYEE） |
| POST | `/api/auth/login` | 登录，返回 JWT + 用户信息 |
| GET | `/api/auth/me` | 当前登录人信息 |

## 目录结构

```
ticket-agent-platform/
├── src/main/java/com/ticketplatform/
│   ├── agent/        三个 Agent（Triage/Retrieval/Reply）+ 结果模型
│   ├── pipeline/     TicketPipeline 编排器 + EscalationRule 紧急升级硬规则
│   ├── domain/       Ticket / TicketStatus(状态机) / TicketEvent(审计) / KnowledgeChunk
│   ├── llm/          OpenAI 兼容客户端（重试）+ JSON 容错解析
│   ├── service/      知识库RAG / 状态流转服务(统一入口) / 邮件 / 种子数据
│   ├── security/     JWT(HS256手写) / 认证过滤器 / Security配置 / 当前用户
│   ├── web/          REST 控制器 + 全局异常处理 + 认证接口
│   └── repo/         Spring Data JPA 仓库
├── src/test/java/                 58 个自动化测试（单元 + MockMvc 集成）
├── src/main/resources/static/     前端构建产物（npm run build 输出）
├── frontend/                      Vue3 前端源码（Vite + Element Plus + ECharts）
│   └── src/views/                 Dashboard / Tickets / Knowledge / Login / Register
├── eval/                          效果评测：30 条评测集 + 评测脚本 + 实验报告 + 原始数据
├── docs/                          文档配图（评测结果可视化）
└── deploy/                        部署脚本（systemd 一键安装 / Nginx 反代配置）
```

## 技术亮点与设计取舍

- **多智能体编排**：规划→检索→回复三段式 Agent 流水线，每阶段独立事务（REQUIRES_NEW），任一阶段失败落 FAILED 并支持**断点续跑**（已完成阶段结果持久化复用，不重算）
- **状态机驱动的业务闭环**：工单 8 状态全流转经统一入口校验（非法流转直接拒绝），每次变化写审计事件表，前端时间线完整回放"谁在何时做了什么"
- **LLM 工程化**：OpenAI 兼容协议适配任意模型（GLM/DeepSeek/Qwen/Ollama）；指数退避重试 + 4xx 快速失败；结构化输出容错解析；**Mock 模式**让系统无 API Key 也能完整演示（这也是单测/演示的依赖隔离手段）
- **RAG 检索**：手册自动切块（固定窗口+重叠），中文 bigram 分词相似度检索，历史工单案例检索为回复提供依据；接口抽象预留 pgvector/ES 升级路径
- **人机协同知识回流**：每张已解决工单都落 `resolution`（最终处理方案）字段——自动回复的存回复内容、人工审核的存所发草稿、**转人工的存管理员关闭时必填的处理方案**；检索 Agent 优先用它做相似工单匹配，人工处理经验越多，Agent 后续回答越准
- **不满意重开闭环**：提单人对已解决工单不满意可一键重开转人工（必填原因，仅限本人或管理员），人工纠正后的新方案覆盖旧方案回流知识库——**错误答案会被持续修正**，状态机支持 RESOLVED→ESCALATED→RESOLVED 循环且全程留痕
- **登录鉴权与角色权限**：JWT 无状态认证 + 员工/管理员双角色数据隔离与操作权限（前后端双重防护），密码 BCrypt 存储
- **以评测驱动改进**：自建 30 条评测集与消融实验，量化出「LLM 分类更准但自动解决率反而下降」以及「LLM 从不升级重大故障」，据此引入硬规则兜底；并在复跑中发现自己首轮结论其实是模型噪声（详见「效果评测」）
- **工程完整度**：前后端分离开发、同进程部署（前端构建产物打进 jar，演示零依赖）；H2 零配置起步、Profile 切 MySQL/PostgreSQL；全局异常处理 + 参数校验；Docker 多阶段构建 + GitHub Actions CI + systemd 部署脚本

## 自动化测试

`mvn test` 一条命令，**58 个用例**分两层：

- **单元测试（51 个）**：状态机全部合法/非法流转断言（守住"非法流转必须被拒绝"的底线）、手写 JWT 的签发/篡改/过期、中英混合分词、LLM 输出 JSON 容错提取、**紧急升级规则**与 **Prompt 注入防护**与**登录限流**（均含反向用例：普通工单不得被误升级 / 正常工单不得被误判为注入）
- **集成测试（7 个）**：MockMvc 走真实 HTTP + Security 过滤链 + 内存 H2，覆盖：匿名 401、注册角色强制、Mock 流水线自动回复全链路（分类/检索/草稿/审计事件数）、员工/管理员数据隔离（MINE/ALL）、越权操作 403 矩阵、**不满意重开→人工纠正→方案覆盖回流**完整闭环

> **真实战果 1**：Tokenizer 的测试用例首跑就抓出一个存量 bug——中英混排时（如 `ERP系统报500`）英文缓冲未在中文边界结算，导致 `erp500` 黏词、影响检索召回。修复后回归全绿。这也是"Mock 模式让测试不依赖外部 API"的直接收益。
>
> **真实战果 2**：给紧急升级规则写测试时，专门写了「普通工单不能被误升级」的**反向用例**。只测"紧急词会触发升级"很容易通过，但关键字定得太宽会把大量普通工单误升级、自动解决率直接崩——反向用例比正向用例更能防住真实事故。

## 效果评测

不止验证"能跑通"，还量化了"好不好"。

评测集 **30 条工单**覆盖 6 类 IT 问题（账号权限 / 网络接入 / 办公设备 / 企业邮箱 / 终端设备 / 业务系统），每条人工标注**期望类别**与**可接受的处置动作集合**。

![效果评测](docs/eval-benchmark.png)

```bash
cd eval
python3 smoke_test.py --base http://127.0.0.1:8080    # 先确认 LLM 连通（1 条冒烟）
python3 eval_run.py  --base http://127.0.0.1:8080    # 跑完整 30 条，产出 CSV/JSON 明细
```

### 结果（智谱 GLM-4-Flash，30 条）

| 配置 | 分类准确率 | 动作合理率 | 自动解决率 | 重大故障升级数 |
|---|---|---|---|---|
| mock 规则引擎 | 86.7% | 63.3% | **83.3%** | 1 |
| 真实 LLM（基线） | **93.3%** | 60.0% | 26.7% | **0** |
| 真实 LLM + 紧急规则兜底（默认） | **93.3%** | **63.3%** | 20.0% | **3** |

### 三个关键发现

1. **准确性提升 ≠ 业务价值提升**。接入 LLM 后分类准确率 +6.6pp（修好了 4 处关键词误命中），但**自动解决率从 83.3% 掉到 26.7%**——规则引擎"命中手册就自动回"虽粗糙但召回高，LLM 更谨慎却把绝大多数工单推给了人工审核。若这是真实业务，人工工作量会涨 3 倍。

2. **LLM 从不主动升级重大故障**。30 条里一次 `ESCALATE` 都没给出过——连「全公司 OA 都打不开、生产事故级别」也只判需人工审核，混进普通队列。因此新增 `EscalationRule` 硬规则兜底：命中组织级/事故级关键字（全员 / 全公司 / 整个部门 / 生产事故 / 宕机 / 大面积…）即强制升级，不交给概率模型决定。**结果 3/3 正确、其余 27 条零误伤**，动作合理率 60.0% → 63.3%。这段结论可复现，因为它是确定性逻辑、不经过 LLM。

3. **评测自身的噪声底约 ±10pp**。曾假设"检索噪音让 LLM 不敢自动回复"，把相关性阈值从 0.08 提到 0.25；首跑自动解决率腰斩到 10%，看似印证了假设。**但用完全相同配置复跑得到 20%，与未改时一致**——那 10% 是模型波动，不是阈值效应，我原来的因果解释是错的。据此量化出该评测方法的噪声底为 **±3 条工单（±10pp）**，因此所有对比改为多轮取平均，并明确「小于 3 条的差异不可信」。

> **第 3 条是这次评测最有价值的产出**：它证明的不是"我调参成功了"，而是"我知道什么证据才算证据，并且能推翻自己的结论"。

详细报告与逐条原始数据：[`eval/P0修复与消融实验报告.md`](eval/P0修复与消融实验报告.md)、[`eval/评测报告.md`](eval/评测报告.md)，同目录 `*.csv` / `*.json` 为每次运行的完整明细。

## 安全加固

在真实部署实例上做**黑盒探测 + 攻击复现**（不是只读代码推断），发现并修复 4 项问题，详见 [SECURITY.md](SECURITY.md)。

| 问题 | 加固前（实测） | 加固后 |
|---|---|---|
| **登录暴力破解** | 连发 8 次错误密码 → `401 × 8`，零拦截 | `401 × 5` → `429`，锁定 10 分钟；锁定期内正确密码也拒绝 |
| **Prompt 指令注入** | 注入可把 `confidence` 抬到 **1.0**、`priority` 抬到 **URGENT** | 置信度封顶 0.5、`priority` 恢复 MEDIUM、强制转人工、**跳过 LLM 生成** |
| **H2 控制台放行** | 在 `permitAll` 白名单内（开启即未授权读写全库） | 移出白名单，需登录且管理员 |
| **JWT 默认密钥** | 仅 `log.warn`，可被带上生产 | `require-explicit-secret` fail-fast，启动即失败 |

核心设计：

- **Prompt 注入三层防护** —— ① 输入用 `<ticket>` 定界符隔离并转义逃逸 ② **输出白名单收敛**（类别必须命中枚举，宁可回落兜底类别也不让脏数据入库）③ **存疑即降权**：命中注入特征则置信度封顶、跳过 LLM 生成并强制转人工
  > 原则：检测是尽力而为的，真正的兜底是「不信任模型输出」+「不让可疑输入触发任何自动动作」
- **登录限流粒度** = 用户名 @ 客户端 IP —— 按 IP 单独计会误伤 NAT 后整个内网，按用户名单独计又能被换用户名绕过
- 新增 **22 个安全单元测试**（含「正常工单不得被误判为注入」「普通工单不得被误升级」等反向用例）

## 部署

- **容器**：`docker compose up -d --build`（多阶段构建 + MySQL 8 + 健康检查 + 数据卷持久化）
- **云服务器 / 裸机**：`sudo ./deploy/server-setup.sh` 一键装成 systemd 服务——自动装 JDK 21（源里没有则回退国内镜像）、内存不足自动建 2GB swap、独立运行用户、开机自启、崩溃 10 秒重启、启动后健康轮询
- **反向代理**：`deploy/nginx-ticket-platform.conf`（HTTPS + HSTS + 安全响应头 + 长超时）

详见 [DEPLOY.md](DEPLOY.md)。已在 **2 vCPU / 2 GiB** 云服务器实测：单 JAR 进程约 400 MB 内存，与既有服务共存无压力。

## 升级路线（按需）

1. **真实邮件**：新增 `MailSender` 实现用 `spring-boot-starter-mail`，或给现有类加 `@Primary`
2. **向量检索**：`KnowledgeBaseService.search()` 换 pgvector / Elasticsearch，接口不变
3. **Spring AI**：`LlmClient` 换成 Spring AI 的 `ChatClient` 实现，Agent 层不动
4. **收票渠道**：新增 IMAP 收件轮询或 Chatwoot Webhook 接入 `TicketController`
5. **并发**：`TicketPipeline` 的单线程执行器换线程池，按工单 ID 分片保证顺序（实测突发 30 条时队尾等待约 6 分钟，这是当前最明确的瓶颈）
6. **动作判定分层化**：现在只在"紧急升级"这一处做了硬规则兜底，`AUTO_REPLY / NEED_HUMAN` 的判定仍完全交给 LLM，可继续引入规则层做初判

## 已知限制（MVP 范围）

- **LLM 动作判定过度保守**：实测 30 条里从不主动 `ESCALATE`，已用硬规则兜底缓解；但根因是 `ReplyAgent` prompt 中 AUTO_REPLY 的门槛偏高，尚未彻底解决
- **自动解决率偏低**：真实 LLM 下约 20~27%，mock 规则引擎约 83%——说明"交给模型判断"未必优于启发式规则，需按场景权衡
- **流水线单线程顺序执行**：单条约 10~13 秒（2 次 LLM 调用）；突发提交 30 条时队尾等待约 6 分钟
- **知识库检索是字符 bigram 重叠度打分**，不是语义向量检索，同义词召回弱（"登不上"匹配不到"无法登录"）
- **评测集规模有限**：30 条、每类 5 条，统计功效有限；处置动作的"可接受集合"为主观标注
- **默认口令**：默认管理员 `admin/admin123` 仅用于演示，生产必须修改（用户名公开在 README 里，等于只剩密码一道防线）
- **安全残余风险**：线上仍为明文 HTTP（口令/JWT 可被抓包）、非登录接口无限流、工单列表未分页、检索全表扫描、无 CSP 响应头 —— 完整清单与建议见 [SECURITY.md](SECURITY.md) 第七节