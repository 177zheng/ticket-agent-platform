# ============================================================
#  企业工单多智能体处理平台 — Docker 镜像
# ============================================================
#  构建: docker build -t ticket-agent-platform .
#  运行: docker run -d -p 8080:8080 --name ticket-app ticket-agent-platform

# ──── 阶段 1: 构建前端 ────
FROM node:20-alpine AS frontend-builder
WORKDIR /app/frontend
COPY frontend/package.json ./
RUN npm install --registry=https://registry.npmmirror.com
COPY frontend/ ./
RUN npm run build

# ──── 阶段 2: 构建后端 JAR ────
FROM maven:3.9-eclipse-temurin-21-alpine AS backend-builder

WORKDIR /app
# 先复制 pom 利用 Docker 层缓存
COPY pom.xml .
RUN mvn dependency:go-offline -B -q 2>/dev/null || true

COPY src/ ./src/
# 从前端构建阶段复制产物
COPY --from=frontend-builder /app/frontend/dist/ ./src/main/resources/static/

RUN mvn clean package -DskipTests -B -q

# ──── 阶段 3: 运行时 ────
FROM eclipse-temurin:21-jre-alpine

LABEL maintainer="admin"
LABEL description="企业工单多智能体处理平台"

# 安装 tini 作为 init 进程（正确处理信号）
RUN apk add --no-cache tini curl tzdata && \
    cp /usr/share/zoneinfo/Asia/Shanghai /etc/localtime && \
    echo "Asia/Shanghai" > /etc/timezone && \
    apk del tzdata

RUN addgroup -S appgroup && adduser -S appuser -G appgroup

WORKDIR /app
RUN mkdir -p /app/data /app/logs && chown -R appuser:appgroup /app

# 外部配置文件挂载点（可选，不挂载则用内置 application.yml）
RUN touch /app/application.yml && chown appuser:appgroup /app/application.yml

COPY --from=backend-builder /app/target/*.jar /app/app.jar

USER appuser

ENV JAVA_OPTS="-Xms256m -Xmx512m -Dfile.encoding=UTF-8"

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD curl -f http://localhost:8080/api/meta || exit 1

ENTRYPOINT ["/sbin/tini", "--"]
CMD java ${JAVA_OPTS} \
  -Dspring.config.location=optional:file:/app/application.yml,classpath:/application.yml \
  -jar /app/app.jar