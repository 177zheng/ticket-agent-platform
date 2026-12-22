#!/usr/bin/env bash
# ============================================================
#  企业工单多智能体处理平台 — 服务器端安装脚本
#  实测环境：阿里云轻量应用服务器 · Alibaba Cloud Linux 3 (dnf/RHEL8系)
#           2 vCPU / 2 GiB / 40 GiB · 登录用户 admin (需 sudo)
# ============================================================
#  用法（在服务器上，用 admin 用户执行）：
#    chmod +x server-setup.sh
#    sudo ./server-setup.sh
#
#  前提：JAR 已上传到 /tmp/ticket-agent-platform.jar
# ============================================================
set -uo pipefail

APP_NAME="ticket-agent-platform"
INSTALL_DIR="/opt/ticket-app"
APP_USER="ticketapp"
PORT="8080"
XMX="512m"
XMS="256m"
JAR_CANDIDATES="/tmp/ticket-agent-platform.jar /tmp/ticket-agent-platform-0.1.0-SNAPSHOT.jar"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
info(){ echo -e "${GREEN}[OK]${NC}   $*"; }
step(){ echo -e "\n${BLUE}==== $* ====${NC}"; }
warn(){ echo -e "${YELLOW}[注意]${NC} $*"; }
die(){  echo -e "${RED}[失败]${NC} $*"; exit 1; }

# ─────────────── 权限处理（root 或 sudo）───────────────
if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
    echo "以 root 身份运行"
else
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        SUDO="sudo"
        echo "以 $(id -un) 身份运行，使用免密 sudo"
    elif command -v sudo >/dev/null 2>&1; then
        SUDO="sudo"
        echo "以 $(id -un) 身份运行，将使用 sudo（可能提示输入密码）"
        sudo -v || die "sudo 验证失败，请确认当前用户有 sudo 权限"
    else
        die "当前用户 $(id -un) 无 sudo 权限，请用 root 运行：su - 然后重跑"
    fi
fi

# ─────────────── 0. 环境探测 ───────────────
step "0/7 环境探测"
. /etc/os-release 2>/dev/null || die "无法读取 /etc/os-release"
OS_ID="$ID"; OS_VER="${VERSION_ID:-?}"
echo "  系统      : ${PRETTY_NAME:-$OS_ID $OS_VER}"
echo "  CPU 核数  : $(nproc)"
echo "  内存      : $(free -m | awk '/^Mem:/{printf "%s MB 总 / %s MB 可用", $2, $7}')"
echo "  磁盘      : $(df -h / | awk 'NR==2{print $4" 可用"}')"
echo "  架构      : $(uname -m)"
echo "  包管理器  : $(command -v dnf || command -v yum || echo '未找到')"

# 端口占用检查
if ss -lntp 2>/dev/null | grep -q ":${PORT} "; then
    warn "端口 ${PORT} 已被占用："
    ss -lntp 2>/dev/null | grep ":${PORT} " | sed 's/^/    /'
    echo "  若占用者是本项目的旧实例，脚本会自动覆盖；若是别的程序请改脚本顶部 PORT"
    read -rp "  继续吗？(y/N) " a; [ "$a" = "y" ] || exit 1
fi

echo "  ---- 内存占用 TOP5 ----"
ps -eo pid,comm,%mem,rss --sort=-rss 2>/dev/null | head -6 | sed 's/^/  /'

# ─────────────── 1. 安装 JDK 21（多路兜底）───────────────
step "1/7 安装 JDK 21"
JDK_OK=0
if command -v java >/dev/null 2>&1; then
    JV=$(java -version 2>&1 | head -1 | sed -E 's/.*"([0-9]+).*/\1/')
    if [ "${JV:-0}" -ge 21 ] 2>/dev/null; then
        info "已安装 JDK ${JV}: $(command -v java)"
        JDK_OK=1
    else
        warn "当前 Java ${JV} 低于 21，需要升级"
    fi
fi

# 方案 A：包管理器（Alibaba Cloud Linux 3 源里若已有 21 就直接装）
if [ "$JDK_OK" -eq 0 ]; then
    PKG=""
    command -v dnf >/dev/null 2>&1 && PKG="dnf"
    [ -z "$PKG" ] && command -v yum >/dev/null 2>&1 && PKG="yum"

    if [ -n "$PKG" ]; then
        # 顺序很重要：Alinux 4 源里只有 dragonwell，没有 java-21-openjdk
        for p in java-21-alibaba-dragonwell-headless java-21-alibaba-dragonwell \
                 java-21-openjdk-headless java-21-openjdk; do
            echo "  尝试 ${PKG} install ${p} ..."
            if $SUDO $PKG install -y -q "$p" >/tmp/pkg.log 2>&1; then
                # 部分发行版装完不自动建 /usr/bin/java，手动补
                if ! command -v java >/dev/null 2>&1; then
                    for cand in /usr/lib/jvm/*/bin/java /usr/lib/jvm/java-21*/bin/java; do
                        [ -x "$cand" ] && $SUDO ln -sf "$cand" /usr/bin/java && break
                    done
                fi
                if java -version 2>&1 | grep -qE '"(21|22|23|24)'; then
                    info "已通过 ${PKG} 安装: $p"
                    JDK_OK=1; break
                fi
            fi
        done
        [ "$JDK_OK" -eq 0 ] && warn "包管理器装不上 JDK 21，改用官方压缩包"
    fi
fi

# 方案 B：下载 Temurin 21 压缩包（国内镜像优先，避免 GitHub 超时）
if [ "$JDK_OK" -eq 0 ]; then
    TMP_TGZ="/tmp/jdk21.tar.gz"
    # 国内可直连的多路镜像，失败自动换下一个
    # 以下地址已实测返回 HTTP 200（2026-12 验证），国内服务器可直连
    URLS=(
      "https://mirrors.huaweicloud.com/openjdk/21.0.2/openjdk-21.0.2_linux-x64_bin.tar.gz"
      "https://mirrors.tuna.tsinghua.edu.cn/Adoptium/21/jdk/x64/linux/OpenJDK21U-jdk_x64_linux_hotspot_21.0.13.1_2.tar.gz"
    )
    for u in "${URLS[@]}"; do
        echo "  下载 JDK21: ${u}"
        if command -v curl >/dev/null 2>&1; then
            curl -fSL --connect-timeout 10 --max-time 600 -o "$TMP_TGZ" "$u" 2>/dev/null && break
        else
            wget -q --timeout=15 -O "$TMP_TGZ" "$u" && break
        fi
        warn "该镜像失败，换下一个"
        rm -f "$TMP_TGZ"
    done

    if [ -s "$TMP_TGZ" ]; then
        $SUDO mkdir -p /usr/lib/jvm
        $SUDO tar xzf "$TMP_TGZ" -C /usr/lib/jvm || die "解压 JDK 失败"
        JDKDIR=$(ls -d /usr/lib/jvm/*21* /usr/lib/jvm/jdk-21* 2>/dev/null | head -1)
        [ -n "$JDKDIR" ] || die "解压后找不到 JDK 目录"
        $SUDO ln -sf "$JDKDIR/bin/java"    /usr/bin/java
        $SUDO ln -sf "$JDKDIR/bin/javac"   /usr/bin/javac 2>/dev/null
        $SUDO ln -sf "$JDKDIR/bin/keytool" /usr/bin/keytool 2>/dev/null
        echo "export JAVA_HOME=$JDKDIR" | $SUDO tee /etc/profile.d/java.sh >/dev/null
        $SUDO chmod +x /etc/profile.d/java.sh
        rm -f "$TMP_TGZ"
        if java -version 2>&1 | grep -qE '"(21|22|23|24)'; then
            info "JDK 21 安装完成: $JDKDIR"
            JDK_OK=1
        fi
    fi
fi

[ "$JDK_OK" -eq 1 ] || die "JDK 21 安装失败。请手动执行：
    curl -fSL -o /tmp/jdk21.tar.gz https://mirrors.huaweicloud.com/openjdk/21.0.2/openjdk-21.0.2_linux-x64_bin.tar.gz
    sudo mkdir -p /usr/lib/jvm && sudo tar xzf /tmp/jdk21.tar.gz -C /usr/lib/jvm
    sudo ln -sf /usr/lib/jvm/jdk-21.0.2/bin/java /usr/bin/java
  然后重跑本脚本"

JAVA_BIN=$(readlink -f "$(command -v java)")
[ -x "$JAVA_BIN" ] || die "找不到可执行的 java"
info "java 路径: ${JAVA_BIN}"
echo "  版本: $(java -version 2>&1 | head -1)"

# ─────────────── 2. swap ───────────────
step "2/7 检查 swap"
SWAP_MB=$(free -m | awk '/^Swap:/{print $2}')
if [ "${SWAP_MB:-0}" -lt 512 ]; then
    warn "swap 仅 ${SWAP_MB:-0} MB，创建 2GB swap 文件防止内存不足"
    if [ ! -f /swapfile ]; then
        $SUDO fallocate -l 2G /swapfile 2>/dev/null || \
            $SUDO dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
        $SUDO chmod 600 /swapfile
        $SUDO mkswap /swapfile >/dev/null
        $SUDO swapon /swapfile
        grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' | $SUDO tee -a /etc/fstab >/dev/null
        info "swap 已启用: $(free -m | awk '/^Swap:/{print $2" MB"}')"
    else
        $SUDO swapon /swapfile 2>/dev/null
        info "已启用已有 /swapfile"
    fi
else
    info "swap 已就绪: ${SWAP_MB} MB"
fi

# ─────────────── 3. 用户与目录 ───────────────
step "3/7 创建用户与目录"
if id "$APP_USER" >/dev/null 2>&1; then
    info "用户 $APP_USER 已存在"
else
    $SUDO useradd -r -s /sbin/nologin -d "$INSTALL_DIR" "$APP_USER" 2>/dev/null || \
        $SUDO useradd -r -s /sbin/nologin "$APP_USER" || die "创建用户失败"
    info "已创建系统用户 $APP_USER"
fi
$SUDO mkdir -p "$INSTALL_DIR/data" "$INSTALL_DIR/logs"
info "目录: $INSTALL_DIR"

# ─────────────── 4. 放置 JAR ───────────────
step "4/7 放置程序包"
SRC_JAR=""
for c in $JAR_CANDIDATES "$(dirname "$0")/ticket-agent-platform.jar"; do
    [ -f "$c" ] && { SRC_JAR="$c"; break; }
done
[ -n "$SRC_JAR" ] || die "没找到 JAR！请先上传：
    scp ticket-agent-platform-0.1.0-SNAPSHOT.jar root@<你的服务器IP>:/tmp/ticket-agent-platform.jar"

$SUDO cp -f "$SRC_JAR" "$INSTALL_DIR/app.jar"
info "已放置: $INSTALL_DIR/app.jar ($(du -h "$INSTALL_DIR/app.jar" | cut -f1))"

# ─────────────── 5. 生产配置 ───────────────
step "5/7 生成生产配置"
if [ ! -f "$INSTALL_DIR/application.yml" ]; then
    $SUDO tee "$INSTALL_DIR/application.yml" >/dev/null <<YAML
server:
  port: ${PORT}

spring:
  datasource:
    url: jdbc:h2:file:${INSTALL_DIR}/data/ticketdb;AUTO_SERVER=TRUE
    driver-class-name: org.h2.Driver
    username: sa
    password: ""
  jpa:
    hibernate:
      ddl-auto: update
    open-in-view: false
  h2:
    console:
      enabled: false
  servlet:
    multipart:
      max-file-size: 2MB
      max-request-size: 5MB

app:
  llm:
    mode: \${LLM_MODE:mock}
    base-url: \${LLM_BASE_URL:https://open.bigmodel.cn/api/paas/v4}
    api-key: \${LLM_API_KEY:}
    model: \${LLM_MODEL:glm-4.6}
    timeout-seconds: 120
  security:
    secret: \${JWT_SECRET:CHANGE_ME_PLEASE_USE_A_LONG_RANDOM_STRING_32PLUS}
    token-ttl-hours: 12

logging:
  file:
    path: ${INSTALL_DIR}/logs
  level:
    com.ticketplatform: INFO
    org.hibernate.SQL: warn
YAML
    info "已生成 $INSTALL_DIR/application.yml"
else
    info "已存在 application.yml，保留不覆盖"
fi

# ─────────────── 6. systemd 服务 ───────────────
step "6/7 注册 systemd 服务"
$SUDO tee /etc/systemd/system/${APP_NAME}.service >/dev/null <<UNIT
[Unit]
Description=Ticket Agent Platform (企业工单多智能体处理平台)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${APP_USER}
Group=${APP_USER}
WorkingDirectory=${INSTALL_DIR}
Environment="JAVA_HOME=$(dirname $(dirname "$JAVA_BIN"))"
EnvironmentFile=-${INSTALL_DIR}/env
ExecStart=${JAVA_BIN} -Xms${XMS} -Xmx${XMX} -XX:MaxMetaspaceSize=192m -XX:+ExitOnOutOfMemoryError -Dfile.encoding=UTF-8 -Duser.timezone=Asia/Shanghai -jar ${INSTALL_DIR}/app.jar
SuccessExitStatus=143
Restart=on-failure
RestartSec=10
LimitNOFILE=65536
StandardOutput=append:${INSTALL_DIR}/logs/stdout.log
StandardError=append:${INSTALL_DIR}/logs/stderr.log

[Install]
WantedBy=multi-user.target
UNIT

# 环境变量文件（改 LLM Key 就改这里，不用动 service）
if [ ! -f "$INSTALL_DIR/env" ]; then
    # 安装时随机生成 JWT 签名密钥，不再留占位符 —— 避免默认密钥被带上生产。
    # 优先 openssl rand -hex（输出即 64 位纯字母数字，熵 256bit）；
    # 回退到 /dev/urandom + base64 过滤（取 96 字节保证过滤后仍够长）。
    if command -v openssl >/dev/null 2>&1; then
        JWT_RANDOM=$(openssl rand -hex 32)
    else
        JWT_RANDOM=$(head -c 96 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-64)
    fi
    if [ "${#JWT_RANDOM}" -lt 32 ]; then
        warn "随机密钥生成异常（长度 ${#JWT_RANDOM}），已回退为固定占位值，请手动修改 $INSTALL_DIR/env"
        JWT_RANDOM="CHANGE_ME_PLEASE_USE_A_LONG_RANDOM_STRING_32PLUS"
    fi
    $SUDO tee "$INSTALL_DIR/env" >/dev/null <<ENVF
# 大模型配置：mode 改 openai 并填 key 即可接入真实模型
LLM_MODE=mock
LLM_BASE_URL=https://open.bigmodel.cn/api/paas/v4
LLM_API_KEY=
LLM_MODEL=glm-4.6
# JWT 签名密钥（安装时随机生成，权限 600，勿外泄）。
# 泄露或需要强制所有已登录用户下线时，改掉此值并重启即可让旧 token 立即失效。
JWT_SECRET=${JWT_RANDOM}
# 生产环境强制校验：若 JWT_SECRET 变回占位值，应用拒绝启动（fail-fast）
REQUIRE_EXPLICIT_SECRET=true
ENVF
    info "已生成 $INSTALL_DIR/env（含随机 JWT 密钥，长度 ${#JWT_RANDOM}）"
fi
$SUDO chmod 600 "$INSTALL_DIR/env"

$SUDO chown -R "$APP_USER:$APP_USER" "$INSTALL_DIR" 2>/dev/null || $SUDO chown -R "$APP_USER" "$INSTALL_DIR"
$SUDO chmod 644 "$INSTALL_DIR/app.jar"
$SUDO systemctl daemon-reload
$SUDO systemctl enable "$APP_NAME" >/dev/null 2>&1
info "服务已注册并设为开机自启"

# 本机 firewalld 放行（阿里云除了控制台防火墙，系统层也可能有 firewalld）
if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    $SUDO firewall-cmd --permanent --add-port=${PORT}/tcp >/dev/null 2>&1
    $SUDO firewall-cmd --reload >/dev/null 2>&1
    info "firewalld 已放行 ${PORT}/tcp"
else
    info "firewalld 未启用，跳过（端口由阿里云控制台防火墙管控）"
fi

# ─────────────── 7. 启动 + 验证 ───────────────
step "7/7 启动服务"
$SUDO systemctl restart "$APP_NAME"
echo -n "  等待启动"
OK=0
for i in $(seq 1 45); do
    sleep 2
    if curl -fsS "http://127.0.0.1:${PORT}/api/meta" >/dev/null 2>&1; then
        echo ""
        info "服务启动成功！"
        echo "  健康检查: $(curl -s "http://127.0.0.1:${PORT}/api/meta")"
        OK=1
        break
    fi
    systemctl is-active --quiet "$APP_NAME" || { echo ""; break; }
    echo -n "."
done

if [ "$OK" -ne 1 ]; then
    echo ""
    warn "未在 90 秒内就绪，最近日志："
    $SUDO tail -n 40 "$INSTALL_DIR/logs/stdout.log" 2>/dev/null | sed 's/^/  /'
    echo ""
    warn "排查： systemctl status ${APP_NAME}  |  journalctl -u ${APP_NAME} -n 50 --no-pager"
    exit 1
fi

echo ""
echo "============================================================"
echo -e "  ${GREEN}部署完成${NC}"
echo "============================================================"
echo "  本机访问   : http://127.0.0.1:${PORT}"
echo "  外网访问   : http://<你的服务器IP>:${PORT}"
echo "  默认管理员 : admin / admin123"
echo ""
echo "  ⚠ 浏览器打不开 → 99% 是云控制台防火墙没放行："
echo "     阿里云控制台 → 轻量应用服务器 → 服务器详情"
echo "     → 防火墙 → 添加规则 → TCP ${PORT}"
echo ""
echo "  常用命令："
echo "    sudo systemctl status  ${APP_NAME}"
echo "    sudo systemctl restart ${APP_NAME}"
echo "    sudo journalctl -u ${APP_NAME} -f"
echo "    tail -f ${INSTALL_DIR}/logs/stdout.log"
echo ""
echo "  改 LLM Key : sudo vi ${INSTALL_DIR}/env   然后 systemctl restart ${APP_NAME}"
echo "  数据库备份 : ${INSTALL_DIR}/data/"
echo "============================================================"