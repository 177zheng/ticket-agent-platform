#!/usr/bin/env bash
# ============================================================
#  企业工单多智能体处理平台 — 一键部署脚本 (Linux 服务器)
# ============================================================
#  使用方法：
#    1. 将项目文件上传到服务器任意目录
#    2. chmod +x deploy.sh && ./deploy.sh
#
#  脚本自动完成：
#    - 安装/检测 JDK 21 (Eclipse Adoptium)
#    - 安装/检测 Maven 3.9+
#    - 构建 Spring Boot JAR
#    - 创建 systemd 服务（开机自启 + 崩溃重启）
#    - 配置防火墙
# ============================================================
set -euo pipefail

# ──── 颜色输出 ────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info()    { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

# ──── 配置（可按需修改）────
APP_NAME="ticket-agent-platform"
APP_DIR="/opt/${APP_NAME}"
APP_USER="ticketapp"
JAVA_XMX="512m"                 # JVM 最大堆内存，小服务器设 256m-512m
JAVA_XMS="256m"                 # JVM 初始堆内存
SERVER_PORT="8080"

# ──── 检测操作系统 ────
detect_os() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS=$ID
        OS_VERSION=$VERSION_ID
    else
        error "无法检测操作系统版本"
    fi
    info "检测到操作系统: ${OS} ${OS_VERSION}"
}

# ──── 安装 JDK 21 ────
install_jdk21() {
    if command -v java &> /dev/null; then
        JAVA_VER=$(java -version 2>&1 | head -1 | cut -d'"' -f2 | cut -d'.' -f1)
        if [ "$JAVA_VER" -ge 21 ]; then
            info "JDK 已安装: $(java -version 2>&1 | head -1)"
            return 0
        fi
    fi

    info "正在安装 JDK 21 (Eclipse Adoptium) ..."
    if [ "$OS" = "ubuntu" ] || [ "$OS" = "debian" ]; then
        sudo apt-get update -qq
        sudo apt-get install -y -qq wget apt-transport-https gnupg
        wget -qO - https://packages.adoptium.net/artifactory/api/gpg/key/public | \
            sudo gpg --dearmor -o /usr/share/keyrings/adoptium.gpg
        echo "deb [signed-by=/usr/share/keyrings/adoptium.gpg] https://packages.adoptium.net/artifactory/deb $(awk -F= '/^VERSION_CODENAME/{print$2}' /etc/os-release) main" | \
            sudo tee /etc/apt/sources.list.d/adoptium.list > /dev/null
        sudo apt-get update -qq
        sudo apt-get install -y -qq temurin-21-jdk
    elif [ "$OS" = "centos" ] || [ "$OS" = "rhel" ] || [ "$OS" = "rocky" ] || [ "$OS" = "almalinux" ]; then
        sudo yum install -y wget
        wget -qO /tmp/jdk21.rpm https://github.com/adoptium/temurin21-binaries/releases/latest/download/OpenJDK21U-jdk_x64_linux_hotspot_latest.rpm
        sudo rpm -i /tmp/jdk21.rpm
        rm -f /tmp/jdk21.rpm
    elif [ "$OS" = "openEuler" ]; then
        sudo yum install -y wget
        wget -qO /tmp/jdk21.tar.gz https://github.com/adoptium/temurin21-binaries/releases/latest/download/OpenJDK21U-jdk_x64_linux_hotspot_latest.tar.gz
        sudo mkdir -p /usr/lib/jvm
        sudo tar xzf /tmp/jdk21.tar.gz -C /usr/lib/jvm
        sudo ln -sf /usr/lib/jvm/jdk-21.*/bin/java /usr/bin/java
        sudo ln -sf /usr/lib/jvm/jdk-21.*/bin/javac /usr/bin/javac
        rm -f /tmp/jdk21.tar.gz
    else
        error "不支持的操作系统: ${OS}，请手动安装 JDK 21 后重试"
    fi
    info "JDK 21 安装完成: $(java -version 2>&1 | head -1)"
}

# ──── 安装 Maven ────
install_maven() {
    if command -v mvn &> /dev/null; then
        MVN_VER=$(mvn --version 2>&1 | head -1 | awk '{print $3}')
        info "Maven 已安装: ${MVN_VER}"
        return 0
    fi

    info "正在安装 Maven 3.9 ..."
    MAVEN_VERSION="3.9.9"
    if [ "$OS" = "ubuntu" ] || [ "$OS" = "debian" ]; then
        sudo apt-get install -y -qq maven 2>/dev/null || true
    elif [ "$OS" = "centos" ] || [ "$OS" = "rhel" ] || [ "$OS" = "rocky" ] || [ "$OS" = "almalinux" ] || [ "$OS" = "openEuler" ]; then
        sudo yum install -y maven 2>/dev/null || true
    fi

    if ! command -v mvn &> /dev/null; then
        info "包管理器安装失败，手动下载 Maven ${MAVEN_VERSION} ..."
        wget -qO /tmp/maven.tar.gz "https://dlcdn.apache.org/maven/maven-3/${MAVEN_VERSION}/binaries/apache-maven-${MAVEN_VERSION}-bin.tar.gz"
        sudo tar xzf /tmp/maven.tar.gz -C /opt
        sudo ln -sf /opt/apache-maven-${MAVEN_VERSION}/bin/mvn /usr/local/bin/mvn
        sudo tee /etc/profile.d/maven.sh > /dev/null <<< 'export M2_HOME=/opt/apache-maven-'${MAVEN_VERSION}
        rm -f /tmp/maven.tar.gz
    fi
    info "Maven 安装完成: $(mvn --version 2>&1 | head -1)"
}

# ──── 创建应用用户 ────
create_user() {
    if id "${APP_USER}" &>/dev/null; then
        info "用户 ${APP_USER} 已存在，跳过创建"
    else
        sudo useradd -r -s /bin/false -d "${APP_DIR}" -m "${APP_USER}"
        info "已创建系统用户: ${APP_USER}"
    fi
}

# ──── 清理 + 构建 ────
build_project() {
    SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
    PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

    info "开始构建项目 (目录: ${PROJECT_DIR}) ..."

    # 如果前端有 node_modules 但没构建产物，先构建前端
    FRONTEND_DIR="${PROJECT_DIR}/frontend"
    STATIC_DIR="${PROJECT_DIR}/src/main/resources/static"

    if [ -d "${FRONTEND_DIR}" ]; then
        if command -v npm &> /dev/null || command -v node &> /dev/null; then
            info "构建前端 (Vue + Vite) ..."
            cd "${FRONTEND_DIR}"
            if [ ! -d "node_modules" ]; then
                npm install --registry=https://registry.npmmirror.com
            fi
            npm run build
            cd "${PROJECT_DIR}"
            info "前端构建完成，产物已输出到 ${STATIC_DIR}"
        else
            warn "未检测到 Node.js，跳过前端构建（请确保 ${STATIC_DIR} 目录中已有前端产物）"
            if [ ! -f "${STATIC_DIR}/index.html" ]; then
                warn "   静态资源目录缺少 index.html，最终 JAR 将无法提供前端页面！"
            fi
        fi
    fi

    # Maven 构建
    cd "${PROJECT_DIR}"
    mvn clean package -DskipTests -q
    if [ $? -ne 0 ]; then
        error "Maven 构建失败，请检查 pom.xml 和源码"
    fi

    JAR_FILE=$(ls target/*.jar | head -1)
    info "构建成功: ${JAR_FILE}"
}

# ──── 部署到 /opt ────
deploy_to_opt() {
    SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
    PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
    JAR_FILE=$(ls "${PROJECT_DIR}/target"/*.jar | head -1)

    sudo mkdir -p "${APP_DIR}"
    sudo mkdir -p "${APP_DIR}/logs"
    sudo mkdir -p "${APP_DIR}/data"

    # 复制 JAR
    sudo cp "${JAR_FILE}" "${APP_DIR}/${APP_NAME}.jar"
    info "JAR 已复制到 ${APP_DIR}/${APP_NAME}.jar"

    # 复制配置文件（如果存在外部配置）
    if [ -f "${PROJECT_DIR}/src/main/resources/application.yml" ]; then
        sudo cp "${PROJECT_DIR}/src/main/resources/application.yml" "${APP_DIR}/application.yml"
        info "配置已复制到 ${APP_DIR}/application.yml"
    fi

    # 设置权限
    sudo chown -R "${APP_USER}:${APP_USER}" "${APP_DIR}"
    sudo chmod 500 "${APP_DIR}/${APP_NAME}.jar"
    info "权限已设置"
}

# ──── 创建 systemd 服务 ────
create_systemd_service() {
    info "创建 systemd 服务 ..."

    # 获取 JAVA_HOME
    JAVA_HOME=$(dirname $(dirname $(readlink -f $(which java))))
    info "JAVA_HOME: ${JAVA_HOME}"

    sudo tee /etc/systemd/system/${APP_NAME}.service > /dev/null << EOF
[Unit]
Description=企业工单多智能体处理平台
After=network.target

[Service]
Type=simple
User=${APP_USER}
Group=${APP_USER}
WorkingDirectory=${APP_DIR}
Environment="JAVA_HOME=${JAVA_HOME}"
Environment="JAVA_OPTS=-Xms${JAVA_XMS} -Xmx${JAVA_XMX} -Dfile.encoding=UTF-8 -Dserver.port=${SERVER_PORT}"
Environment="SPRING_CONFIG_LOCATION=file:${APP_DIR}/application.yml"
ExecStart=${JAVA_HOME}/bin/java \$JAVA_OPTS -jar ${APP_DIR}/${APP_NAME}.jar
ExecStop=/bin/kill -15 \$MAINPID
Restart=on-failure
RestartSec=10
StandardOutput=append:${APP_DIR}/logs/stdout.log
StandardError=append:${APP_DIR}/logs/stderr.log

# 安全加固
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=${APP_DIR}/data ${APP_DIR}/logs

[Install]
WantedBy=multi-user.target
EOF

    sudo systemctl daemon-reload
    info "systemd 服务已创建"
}

# ──── 配置防火墙 ────
configure_firewall() {
    PORT=${1:-8080}

    if command -v firewall-cmd &> /dev/null && systemctl is-active --quiet firewalld 2>/dev/null; then
        info "配置 firewalld 防火墙，开放端口 ${PORT} ..."
        sudo firewall-cmd --permanent --add-port=${PORT}/tcp 2>/dev/null || true
        sudo firewall-cmd --reload 2>/dev/null || true
    elif command -v ufw &> /dev/null; then
        info "配置 ufw 防火墙，开放端口 ${PORT} ..."
        sudo ufw allow ${PORT}/tcp 2>/dev/null || true
    elif command -v iptables &> /dev/null; then
        info "配置 iptables 防火墙，开放端口 ${PORT} ..."
        sudo iptables -I INPUT -p tcp --dport ${PORT} -j ACCEPT 2>/dev/null || true
        # 保存规则（持久化）
        if command -v iptables-save &> /dev/null; then
            sudo iptables-save | sudo tee /etc/iptables/rules.v4 > /dev/null 2>&1 || true
        fi
    fi
    info "防火墙配置完成"
}

# ──── 启动服务 ────
start_service() {
    info "启动 ${APP_NAME} 服务 ..."
    sudo systemctl enable "${APP_NAME}"
    sudo systemctl restart "${APP_NAME}"

    sleep 3
    if systemctl is-active --quiet "${APP_NAME}"; then
        info "服务已启动并设为开机自启 ✓"
    else
        warn "服务可能启动失败，查看日志: sudo journalctl -u ${APP_NAME} -f"
    fi
}

# ──── 打印访问信息 ────
print_info() {
    echo ""
    echo "============================================"
    echo -e "  ${GREEN}部署完成！${NC}"
    echo "============================================"
    echo ""
    echo "  服务状态:  sudo systemctl status ${APP_NAME}"
    echo "  查看日志:  sudo journalctl -u ${APP_NAME} -f"
    echo "  重启服务:  sudo systemctl restart ${APP_NAME}"
    echo "  停止服务:  sudo systemctl stop ${APP_NAME}"
    echo ""
    echo "  应用日志:  ${APP_DIR}/logs/"
    echo "  数据库文件: ${APP_DIR}/data/"
    echo ""

    # 获取服务器 IP
    SERVER_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
    if [ -z "$SERVER_IP" ]; then
        SERVER_IP="<服务器IP>"
    fi
    echo "  访问地址:  http://${SERVER_IP}:${SERVER_PORT}"
    echo ""
    echo "  默认管理员账号:  admin / admin123"
    echo "  首次启动自动创建种子数据（运维手册 + 历史工单）"
    echo ""
    echo "============================================"
}

# ──── 主流程 ────
main() {
    echo ""
    echo "============================================"
    echo "  企业工单多智能体处理平台 部署脚本"
    echo "============================================"
    echo ""

    detect_os
    install_jdk21
    install_maven
    create_user
    build_project
    deploy_to_opt
    create_systemd_service
    configure_firewall "${SERVER_PORT}"
    start_service
    print_info
}

main