# 企业工单多智能体处理平台 — 服务器部署指南

## 📋 目录

1. [项目架构概览](#1-项目架构概览)
2. [服务器准备](#2-服务器准备)
3. [部署方式一：Docker 部署（推荐）](#3-部署方式一docker-部署推荐)
4. [部署方式二：原生部署（Linux）](#4-部署方式二原生部署linux)
5. [部署方式三：Windows Server](#5-部署方式三windows-server)
6. [Nginx 反向代理 + HTTPS](#6-nginx-反向代理--https)
7. [配置 LLM 真实 API](#7-配置-llm-真实-api)
8. [日常运维](#8-日常运维)
9. [常见问题](#9-常见问题)

---

## 1. 项目架构概览

```
                    ┌──────────────────────────┐
  浏览器 ──────────→│  Nginx (可选, 443 反代)  │
                    │  ↓ :8080                 │
                    │  Spring Boot JAR         │
                    │  ├── REST API (/api/*)   │
                    │  ├── Vue 前端页面         │
                    │  ├── 智能体流水线          │
                    │  │   ├── TriageAgent     │──→ LLM API (智谱/OpenAI/DeepSeek)
                    │  │   ├── RetrievalAgent  │
                    │  │   └── ReplyAgent      │
                    │  └── H2 数据库 (文件)     │
                    └──────────────────────────┘
```

| 组件 | 技术栈 | 说明 |
|------|--------|------|
| **后端** | Java 21 + Spring Boot 3.5.16 | REST API + 智能体流水线 |
| **前端** | Vue 3 + Element Plus + ECharts | SPA，构建后嵌入 JAR |
| **数据库** | H2 (文件模式) | 裸机运行为 H2 零配置；`docker compose` 编排会额外拉起 MySQL 8（自动建库、utf8mb4）；也可切 PostgreSQL |
| **LLM** | OpenAI 兼容接口 | 支持智谱 GLM / DeepSeek / Qwen / OpenAI |
| **端口** | 8080 | 可自定义 |
| **内存** | 最低 256MB，推荐 512MB | JVM 配置见下方 |

---

## 2. 服务器准备

### 2.1 最低配置

| 资源 | 最低要求 | 推荐配置 |
|------|----------|----------|
| CPU | 1 核 | 2 核 |
| 内存 | 1 GB | 2 GB |
| 磁盘 | 10 GB | 20 GB+ |
| 系统 | Ubuntu 22.04 / CentOS 8 / Rocky 9 | Ubuntu 22.04 LTS |

### 2.2 购买服务器后的初始设置

```bash
# 1. SSH 登录服务器
ssh root@你的服务器IP

# 2. 更新系统
# Ubuntu/Debian:
sudo apt update && sudo apt upgrade -y

# CentOS/Rocky/AlmaLinux:
sudo yum update -y

# 3. 安装基础工具
sudo apt install -y curl wget git vim   # Ubuntu
sudo yum install -y curl wget git vim   # CentOS

# 4. 设置防火墙（云服务器还需要在控制台开放端口）
sudo ufw allow 22/tcp      # SSH
sudo ufw allow 80/tcp      # HTTP
sudo ufw allow 443/tcp     # HTTPS
sudo ufw allow 8080/tcp    # 应用（如果不用 Nginx 反代可直接用）
sudo ufw enable
```

### 2.3 云服务器控制台设置

登录你的云服务器厂商控制台（阿里云/腾讯云/华为云等），在**安全组**中添加入方向规则：

| 端口 | 用途 |
|------|------|
| 22 | SSH 远程连接 |
| 80 | HTTP 网站 |
| 443 | HTTPS 网站 |
| 8080 | 应用直接访问（有 Nginx 则可不开） |

---

## 3. 部署方式一：Docker 部署（推荐 ⭐）

### 3.1 安装 Docker

```bash
# 官方一键安装脚本（Ubuntu/Debian/CentOS 通用）
curl -fsSL https://get.docker.com | sudo bash

# 启动 Docker 并设置开机自启
sudo systemctl enable docker --now

# 将当前用户加入 docker 组（之后不用每句都 sudo）
sudo usermod -aG docker $USER
newgrp docker

# 安装 Docker Compose 插件
sudo apt install docker-compose-plugin -y   # Ubuntu
sudo yum install docker-compose-plugin -y   # CentOS
```

### 3.2 上传项目到服务器

```bash
# 方式 1: 用 Git 克隆（如果你有 Git 仓库）
git clone 你的仓库地址
cd ticket-agent-platform

# 方式 2: 用 scp 上传（从你的电脑上传）
#   在你本地电脑执行：
#   scp -r ticket-agent-platform root@服务器IP:/opt/
#   然后在服务器上: cd /opt/ticket-agent-platform

# 方式 3: 用 FTP 工具（FileZilla / WinSCP）上传到 /opt/ticket-agent-platform
```

### 3.3 构建并启动

```bash
cd /opt/ticket-agent-platform

# 1. 构建镜像 + 启动（首次有点慢，之后很快）
docker compose up -d --build

# 2. 查看启动日志
docker compose logs -f

# 3. 看到 "Started TicketPlatformApplication" 则启动成功
```

### 3.4 验证部署

```bash
# 在服务器上测试
curl http://localhost:8080/api/meta

# 输出类似: {"llmMode":"mock","model":"glm-4.6"}

# 浏览器访问
# http://你的服务器IP:8080
```

### 3.5 常用 Docker 命令

```bash
# 启动
docker compose up -d

# 停止
docker compose down

# 重启
docker compose restart

# 查看日志
docker compose logs -f

# 查看日志（最近 100 行）
docker compose logs --tail=100

# 进入容器
docker compose exec app sh

# 重新构建（代码更新后）
docker compose up -d --build

# 查看资源占用
docker stats
```

---

## 4. 部署方式二：原生部署（Linux）

适合不想用 Docker 的情况。已提供一键部署脚本。

### 4.1 上传项目并运行部署脚本

```bash
# 1. 将项目上传到服务器任意目录，进入项目
cd /opt/ticket-agent-platform

# 2. 赋予执行权限
chmod +x deploy/deploy.sh

# 3. 运行一键部署
sudo ./deploy/deploy.sh
```

脚本自动完成：
- 安装 JDK 21
- 安装 Maven 3.9
- 构建前端 (npm run build)
- 构建后端 (mvn package)
- 创建系统用户 `ticketapp`
- 部署到 `/opt/ticket-agent-platform/`
- 创建 systemd 服务（开机自启 + 崩溃重启）
- 配置防火墙

### 4.2 手动部署（如果脚本不适用）

```bash
# 1. 安装 JDK 21
sudo apt install openjdk-21-jdk -y    # Ubuntu 22.04+

# 2. 安装 Node.js（用于构建前端）
curl -fsSL https://deb.nodesource.com/setup_20.x | sudo bash -
sudo apt install nodejs -y

# 3. 安装 Maven
sudo apt install maven -y

# 4. 构建前端
cd frontend
npm install --registry=https://registry.npmmirror.com
npm run build
cd ..

# 5. 构建后端 JAR
mvn clean package -DskipTests

# 6. 运行
java -jar target/ticket-agent-platform-0.1.0-SNAPSHOT.jar

# 7. 后台运行（按需）
nohup java -jar target/ticket-agent-platform-0.1.0-SNAPSHOT.jar > app.log 2>&1 &
```

### 4.3 systemd 服务管理

```bash
# 启动服务
sudo systemctl start ticket-agent-platform

# 查看状态
sudo systemctl status ticket-agent-platform

# 查看日志
sudo journalctl -u ticket-agent-platform -f

# 设为开机自启
sudo systemctl enable ticket-agent-platform

# 重启
sudo systemctl restart ticket-agent-platform

# 停止
sudo systemctl stop ticket-agent-platform
```

---

## 5. 部署方式三：Windows Server

### 5.1 手动部署

```bash
# 1. 安装 JDK 21
#    下载: https://adoptium.net/download/ → JDK 21 → Windows x64

# 2. 安装 Node.js
#    下载: https://nodejs.org/ → LTS 版本

# 3. 安装 Maven
#    下载: https://maven.apache.org/download.cgi
#    解压到 C:\maven，添加 C:\maven\bin 到 PATH 环境变量

# 4. 构建前端
cd frontend
npm install --registry=https://registry.npmmirror.com
npm run build
cd ..

# 5. 构建后端
mvn clean package -DskipTests

# 6. 运行
java -jar target\ticket-agent-platform-0.1.0-SNAPSHOT.jar
```

### 5.2 注册为 Windows 服务（开机自启）

```bash
# 下载 nssm: https://nssm.cc/download
# 解压后进入 nssm 所在目录

nssm install TicketAgentPlatform

# 弹出窗口配置:
#   Application Path: C:\Program Files\Eclipse Adoptium\jdk-21\bin\java.exe
#   Startup Directory: C:\ticket-agent-platform
#   Arguments: -jar target\ticket-agent-platform-0.1.0-SNAPSHOT.jar

nssm start TicketAgentPlatform
```

---

## 6. Nginx 反向代理 + HTTPS

### 6.1 安装 Nginx

```bash
sudo apt install nginx -y    # Ubuntu
sudo yum install nginx -y    # CentOS
sudo systemctl enable nginx --now
```

### 6.2 配置反向代理

```bash
# 复制配置文件
sudo cp deploy/nginx-ticket-platform.conf /etc/nginx/sites-available/ticket-platform
sudo ln -s /etc/nginx/sites-available/ticket-platform /etc/nginx/sites-enabled/

# **编辑配置文件，把 example.com 改成你的域名**
sudo vim /etc/nginx/sites-available/ticket-platform

# 测试配置
sudo nginx -t

# 重载配置
sudo systemctl reload nginx
```

### 6.3 配置 HTTPS（Let's Encrypt 免费证书）

```bash
# 安装 certbot
sudo apt install certbot python3-certbot-nginx -y   # Ubuntu
sudo yum install certbot python3-certbot-nginx -y   # CentOS

# 申请证书（把 example.com 换成你的域名）
sudo certbot --nginx -d example.com

# 测试自动续期
sudo certbot renew --dry-run

# certbot 会自动添加定时任务，每天检查证书是否需要续期
```

如果你的服务器没有域名只有 IP，可以不用配置 HTTPS，直接用 `http://IP:8080` 访问。

---

## 7. 配置 LLM 真实 API

默认使用 **mock 模式**（内置规则引擎），不调用真实 LLM 也能跑通全部流程。

### 7.1 切换真实 LLM

编辑 `application.yml`（Docker 环境编辑 `.env` 或 `application-prod.yml`）：

```yaml
app:
  llm:
    mode: openai           # ← 从 mock 改为 openai
    base-url: https://open.bigmodel.cn/api/paas/v4   # 智谱 GLM
    api-key: ${LLM_API_KEY} # 环境变量传入
    model: glm-4.6
```

### 7.2 支持的 LLM 平台

| 平台 | base-url | model 示例 |
|------|----------|------------|
| 智谱 GLM | `https://open.bigmodel.cn/api/paas/v4` | `glm-4.6` |
| DeepSeek | `https://api.deepseek.com` | `deepseek-chat` |
| 阿里百炼 | `https://dashscope.aliyuncs.com/compatible-mode/v1` | `qwen-plus` |
| OpenAI | `https://api.openai.com/v1` | `gpt-4o-mini` |
| Ollama 本地 | `http://localhost:11434/v1` | `qwen2.5:7b` |

### 7.3 Docker 环境设置 API Key

```bash
# 方式 1: .env 文件
echo "LLM_API_KEY=你的API_KEY" >> .env
docker compose up -d

# 方式 2: 直接传环境变量
LLM_API_KEY=你的API_KEY docker compose up -d
```

### 7.4 原生部署设置 API Key

```bash
# 环境变量方式
export LLM_API_KEY="你的API_KEY"
java -jar target/ticket-agent-platform-0.1.0-SNAPSHOT.jar

# 或者直接写在启动命令里
java -Dapp.llm.api-key="你的API_KEY" -jar target/ticket-agent-platform-0.1.0-SNAPSHOT.jar
```

---

## 8. 日常运维

### 8.1 日志位置

```bash
# Docker
docker compose logs -f

# 原生部署
tail -f /opt/ticket-agent-platform/logs/stdout.log
sudo journalctl -u ticket-agent-platform -f

# Windows
# 查看 app.log 或控制台窗口
```

### 8.2 数据备份

```bash
# H2 数据库文件位置
# Docker:   docker 卷 app_data 中（/var/lib/docker/volumes/...）
# 原生部署: /opt/ticket-agent-platform/data/ticketdb.mv.db

# 备份数据库文件
# Docker:
docker cp ticket-agent-platform:/app/data ./backup_data_$(date +%Y%m%d)
tar czf ticket-backup-$(date +%Y%m%d).tar.gz backup_data/

# 原生:
tar czf ticket-backup-$(date +%Y%m%d).tar.gz /opt/ticket-agent-platform/data/
```

### 8.3 更新部署

```bash
# Docker 方式
cd /opt/ticket-agent-platform
git pull                     # 拉取最新代码
docker compose up -d --build # 重新构建并重启

# 原生方式
cd /opt/ticket-agent-platform
git pull
cd frontend && npm run build && cd ..
mvn clean package -DskipTests
sudo systemctl restart ticket-agent-platform
```

### 8.4 监控存活

```bash
# 创建健康检查脚本
cat > /opt/health-check.sh << 'EOF'
#!/bin/bash
if ! curl -sf http://localhost:8080/api/meta > /dev/null; then
  echo "$(date): 服务异常，尝试重启"
  docker compose restart app  # Docker
  # systemctl restart ticket-agent-platform  # 原生
fi
EOF
chmod +x /opt/health-check.sh

# 添加到 crontab（每 5 分钟检查一次）
(crontab -l 2>/dev/null; echo "*/5 * * * * /opt/health-check.sh >> /var/log/ticket-health.log 2>&1") | crontab -
```

---

## 9. 常见问题

### Q1: 端口 8080 被占用
```bash
# 查看是谁占用了 8080
sudo lsof -i :8080
# 关闭占用的进程
sudo kill -9 PID
# 或者改成其他端口 -Dserver.port=9090
```

### Q2: 构建时 Maven 下载很慢
```bash
# 使用国内镜像（阿里云）
# 编辑 ~/.m2/settings.xml，添加:
# <mirrors>
#   <mirror>
#     <id>aliyun</id>
#     <mirrorOf>central</mirrorOf>
#     <url>https://maven.aliyun.com/repository/central</url>
#   </mirror>
# </mirrors>
```

### Q3: Docker 构建时报 "Out of memory"
```bash
# 方法 1: 增加服务器内存
# 方法 2: 减少 JVM 堆内存
# 修改 Dockerfile 中的 JAVA_OPTS: -Xmx256m

# 方法 3: 先用本地构建好的 JAR，跳过 Docker 内构建
# （见高级部署方案）
```

### Q4: "数据库连接失败"
```bash
# H2 文件模式不需要额外数据库
# 检查 data 目录是否有写入权限:
ls -la /opt/ticket-agent-platform/data/
sudo chown -R ticketapp:ticketapp /opt/ticket-agent-platform/data/
```

### Q5: 启动后显示 "Please sign in" 无法访问
- 首次启动会自动创建管理员账号：`admin` / `admin123`
- 先注册一个账号或直接使用管理员登录

### Q6: 如何让外网通过域名访问
```bash
# 1. 在域名 DNS 添加 A 记录，指向你的服务器 IP
# 2. 安装 Nginx（见第 6 节）
# 3. 配置域名反代到 localhost:8080
# 4. 申请 HTTPS 证书
```

---

## 📞 文件结构

```
ticket-agent-platform/
├── deploy/
│   ├── deploy.sh              # Linux 一键部署脚本
│   ├── deploy-windows.bat     # Windows 部署脚本
│   └── nginx-ticket-platform.conf  # Nginx 配置模板
├── Dockerfile                 # Docker 镜像定义
├── docker-compose.yml         # Docker Compose 编排
├── .dockerignore              # Docker 忽略文件
├── application-prod.yml       # 生产环境配置模板
├── pom.xml                    # Maven 依赖
├── start.bat                  # 本地开发启动脚本
├── build.bat                  # 本地开发构建脚本
├── frontend/                  # Vue 前端
│   ├── package.json
│   ├── vite.config.js
│   └── src/
└── src/                       # Spring Boot 后端
    └── main/
        ├── java/
        └── resources/
            └── application.yml
```

---

> **推荐方案**: 如果你是新手，建议用 **Docker 方式**，只需 3 条命令就能完成部署。
> 
> ```bash
> docker compose up -d --build  # 就这么简单！
> ```