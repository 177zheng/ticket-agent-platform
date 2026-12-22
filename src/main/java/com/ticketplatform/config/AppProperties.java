package com.ticketplatform.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

/**
 * 平台配置项，见 application.yml 的 app.* 前缀。
 */
@ConfigurationProperties(prefix = "app")
public class AppProperties {

    private final Llm llm = new Llm();
    private final Pipeline pipeline = new Pipeline();
    private final Knowledge knowledge = new Knowledge();
    private final Security security = new Security();

    public Llm getLlm() { return llm; }
    public Pipeline getPipeline() { return pipeline; }
    public Knowledge getKnowledge() { return knowledge; }
    public Security getSecurity() { return security; }

    public static class Llm {
        /** mock | openai */
        private String mode = "mock";
        private String baseUrl = "https://open.bigmodel.cn/api/paas/v4";
        private String apiKey = "";
        private String model = "glm-4.6";
        private double temperature = 0.2;
        private int maxTokens = 1024;
        private int timeoutSeconds = 60;

        public String getMode() { return mode; }
        public void setMode(String mode) { this.mode = mode; }
        public String getBaseUrl() { return baseUrl; }
        public void setBaseUrl(String baseUrl) { this.baseUrl = baseUrl; }
        public String getApiKey() { return apiKey; }
        public void setApiKey(String apiKey) { this.apiKey = apiKey; }
        public String getModel() { return model; }
        public void setModel(String model) { this.model = model; }
        public double getTemperature() { return temperature; }
        public void setTemperature(double temperature) { this.temperature = temperature; }
        public int getMaxTokens() { return maxTokens; }
        public void setMaxTokens(int maxTokens) { this.maxTokens = maxTokens; }
        public int getTimeoutSeconds() { return timeoutSeconds; }
        public void setTimeoutSeconds(int timeoutSeconds) { this.timeoutSeconds = timeoutSeconds; }
    }

    public static class Pipeline {
        private int retryAttempts = 3;
        private long retryBackoffMs = 800;
        /**
         * 紧急工单强制升级的关键字：命中任一即强制 ESCALATE，覆盖 Agent 的判断。
         * 评测发现 LLM 会过度保守（连生产事故都判 NEED_HUMAN），故用硬规则兜底。
         * 可通过配置覆盖，例如追加公司特有的「P1」「一线不可用」等词。
         */
        private java.util.List<String> escalateKeywords = java.util.List.of(
                "全员", "全公司", "整个部门", "所有人", "大面积", "生产事故", "宕机", "紧急");

        public int getRetryAttempts() { return retryAttempts; }
        public void setRetryAttempts(int retryAttempts) { this.retryAttempts = retryAttempts; }
        public long getRetryBackoffMs() { return retryBackoffMs; }
        public void setRetryBackoffMs(long retryBackoffMs) { this.retryBackoffMs = retryBackoffMs; }
        public java.util.List<String> getEscalateKeywords() { return escalateKeywords; }
        public void setEscalateKeywords(java.util.List<String> escalateKeywords) { this.escalateKeywords = escalateKeywords; }
    }

    public static class Knowledge {
        private int chunkSize = 400;
        private int chunkOverlap = 80;
        private int topK = 3;
        /**
         * 手册片段的最低相关性分数（重叠 token 数 / 查询 token 数）。
         * 原为硬编码 0.08。已改为可配置并做过消融实验：
         * 0.08 → 自动解决率 26.7%；0.25 → 10.0%（更差，因为相关手册也被过滤掉）。
         * 结论：瓶颈是上下文供给，不是噪音，故保留 0.08 并开放配置。
         */
        private double minScore = 0.08;
        /** 相似历史工单的最低分数。同样保留原值 0.05，开放配置。 */
        private double similarMinScore = 0.05;

        public int getChunkSize() { return chunkSize; }
        public void setChunkSize(int chunkSize) { this.chunkSize = chunkSize; }
        public int getChunkOverlap() { return chunkOverlap; }
        public void setChunkOverlap(int chunkOverlap) { this.chunkOverlap = chunkOverlap; }
        public int getTopK() { return topK; }
        public void setTopK(int topK) { this.topK = topK; }
        public double getMinScore() { return minScore; }
        public void setMinScore(double minScore) { this.minScore = minScore; }
        public double getSimilarMinScore() { return similarMinScore; }
        public void setSimilarMinScore(double similarMinScore) { this.similarMinScore = similarMinScore; }
    }

    public static class Security {
        /** HMAC 签名密钥；生产环境必须改成随机长字符串 */
        private String secret = "change-me-in-production-please-use-a-long-random-secret-key";
        private long tokenTtlHours = 12;
        /** 前端 vite 开发服务器的跨域白名单 */
        private java.util.List<String> corsOrigins =
                java.util.List.of("http://localhost:5173", "http://127.0.0.1:5173");

        /** 登录限流：窗口内允许的最大失败次数（实测加固前为无限次） */
        private int loginMaxAttempts = 5;
        /** 登录限流：失败计数的时间窗口（分钟） */
        private int loginWindowMinutes = 10;
        /** 登录限流：达到阈值后的锁定时长（分钟） */
        private int loginBlockMinutes = 10;

        /**
         * 是否要求显式配置 secret：true 时若仍使用默认值则<b>启动失败</b>（fail-fast），
         * 避免默认密钥被带上生产。开发环境保持 false 以便零配置启动。
         */
        private boolean requireExplicitSecret = false;

        public String getSecret() { return secret; }
        public void setSecret(String secret) { this.secret = secret; }
        public long getTokenTtlHours() { return tokenTtlHours; }
        public void setTokenTtlHours(long tokenTtlHours) { this.tokenTtlHours = tokenTtlHours; }
        public java.util.List<String> getCorsOrigins() { return corsOrigins; }
        public void setCorsOrigins(java.util.List<String> corsOrigins) { this.corsOrigins = corsOrigins; }
        public int getLoginMaxAttempts() { return loginMaxAttempts; }
        public void setLoginMaxAttempts(int loginMaxAttempts) { this.loginMaxAttempts = loginMaxAttempts; }
        public int getLoginWindowMinutes() { return loginWindowMinutes; }
        public void setLoginWindowMinutes(int loginWindowMinutes) { this.loginWindowMinutes = loginWindowMinutes; }
        public int getLoginBlockMinutes() { return loginBlockMinutes; }
        public void setLoginBlockMinutes(int loginBlockMinutes) { this.loginBlockMinutes = loginBlockMinutes; }
        public boolean isRequireExplicitSecret() { return requireExplicitSecret; }
        public void setRequireExplicitSecret(boolean requireExplicitSecret) { this.requireExplicitSecret = requireExplicitSecret; }
    }
}
