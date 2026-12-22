#!/usr/bin/env bash
# ============================================================
#  服务器端更新脚本（由本地 update-server.ps1 调用，也可以手工执行）
# ============================================================
#  用法（在服务器上，root 或 sudo）：
#      sudo bash /tmp/update-remote.sh [/tmp/ticket-agent-platform.jar]
#
#  做 5 件事：
#    1. 备份当前 app.jar
#    2. 替换为新包并修正属主/权限
#    3. 若 JWT_SECRET 仍是占位值 → 轮换成随机值，并开启 fail-fast
#    4. 重启服务
#    5. 健康检查（轮询 /api/meta）
# ============================================================
set -uo pipefail

APP_NAME="ticket-agent-platform"
INSTALL_DIR="/opt/ticket-app"
APP_USER="ticketapp"
PORT="8080"
SRC_JAR="${1:-/tmp/ticket-agent-platform.jar}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info(){ echo -e "${GREEN}[OK]${NC}   $*"; }
warn(){ echo -e "${YELLOW}[注意]${NC} $*"; }
die(){  echo -e "${RED}[失败]${NC} $*"; exit 1; }

[ "$(id -u)" -eq 0 ] || die "请用 root 或 sudo 执行"

[ -f "$SRC_JAR" ] || die "找不到新程序包：$SRC_JAR（请先上传）"
[ -f "$INSTALL_DIR/app.jar" ] || die "目标位置没有现有包，请先跑 server-setup.sh 做首次安装"

# ---- 1. 备份 ----
BACKUP="$INSTALL_DIR/app.jar.bak.$(date +%Y%m%d-%H%M%S)"
cp -f "$INSTALL_DIR/app.jar" "$BACKUP"
info "已备份旧包：$BACKUP"

# ---- 2. 替换 ----
cp -f "$SRC_JAR" "$INSTALL_DIR/app.jar"
chown "$APP_USER:$APP_USER" "$INSTALL_DIR/app.jar" 2>/dev/null || chown "$APP_USER" "$INSTALL_DIR/app.jar"
chmod 644 "$INSTALL_DIR/app.jar"
info "新包已就位（$(du -h "$INSTALL_DIR/app.jar" | cut -f1)）"

# ---- 3. 轮换 JWT 密钥（仅在仍是占位值时）----
ENV_FILE="$INSTALL_DIR/env"
if [ -f "$ENV_FILE" ]; then
    CURRENT_SECRET=$(grep -E '^JWT_SECRET=' "$ENV_FILE" | head -1 | cut -d= -f2- || true)
    case "$CURRENT_SECRET" in
        *CHANGE_ME*|*change-me*|*change_me*|*changeme*|*please-use-a-long-random*|"")
            if command -v openssl >/dev/null 2>&1; then
                NEW_SECRET=$(openssl rand -hex 32)
            else
                NEW_SECRET=$(head -c 96 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-64)
            fi
            sed -i "s|^JWT_SECRET=.*|JWT_SECRET=${NEW_SECRET}|" "$ENV_FILE"
            if grep -q '^REQUIRE_EXPLICIT_SECRET=' "$ENV_FILE"; then
                sed -i 's|^REQUIRE_EXPLICIT_SECRET=.*|REQUIRE_EXPLICIT_SECRET=true|' "$ENV_FILE"
            else
                printf '\n# 生产环境强制校验：JWT_SECRET 为占位值时拒绝启动\nREQUIRE_EXPLICIT_SECRET=true\n' >> "$ENV_FILE"
            fi
            chmod 600 "$ENV_FILE"
            info "JWT 密钥仍是占位值 → 已轮换为随机值（长度 ${#NEW_SECRET}），并开启 fail-fast"
            warn "  ⚠ 轮换后所有已登录用户需重新登录（旧 token 立即失效，这是预期行为）"
            ;;
        *)
            info "JWT 密钥已是自定义值，保持不变"
            ;;
    esac
else
    warn "未找到 $ENV_FILE，跳过密钥检查"
fi

# ---- 4. 重启 ----
systemctl restart "$APP_NAME" || die "重启失败，请查看 journalctl -u $APP_NAME -n 50"
info "服务已重启"

# ---- 5. 健康检查 ----
echo -n "  等待启动"
OK=0
for _ in $(seq 1 45); do
    sleep 2
    if curl -fsS "http://127.0.0.1:${PORT}/api/meta" >/dev/null 2>&1; then
        OK=1
        echo ""
        break
    fi
    systemctl is-active --quiet "$APP_NAME" || { echo ""; break; }
    echo -n "."
done

if [ "$OK" -ne 1 ]; then
    echo ""
    echo -e "${RED}启动失败${NC}，最近日志："
    tail -n 40 "$INSTALL_DIR/logs/stdout.log" 2>/dev/null | sed 's/^/  /'
    echo ""
    echo "回滚命令："
    echo "  cp -f $BACKUP $INSTALL_DIR/app.jar && chown $APP_USER:$APP_USER $INSTALL_DIR/app.jar && systemctl restart $APP_NAME"
    exit 1
fi

info "启动成功"
echo "  健康检查: $(curl -s "http://127.0.0.1:${PORT}/api/meta")"
echo ""
echo "  回滚方式（如需）："
echo "    sudo cp -f $BACKUP $INSTALL_DIR/app.jar"
echo "    sudo systemctl restart $APP_NAME"
