package com.ticketplatform.security;

import com.ticketplatform.config.AppProperties;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

/**
 * JWT 密钥「占位值检测 + fail-fast」的单元测试。
 *
 * <p>背景：加固前只打 warn 日志，默认密钥可被带上生产 —— 而默认密钥公开在仓库里，
 * 任何人都能伪造任意用户的 token。</p>
 *
 * <p>这里特别覆盖一个**因大小写导致的静默失效**：仓库默认值是 {@code change-me-...}（小写），
 * 而部署脚本生成的占位值是 {@code CHANGE_ME_...}（大写）。若检测只做小写前缀匹配，
 * 大写占位符会被当成合法密钥、fail-fast 永远不触发 —— 防护形同虚设。</p>
 */
class JwtServiceSecretTest {

    private static AppProperties props(String secret, boolean requireExplicit) {
        AppProperties p = new AppProperties();
        p.getSecurity().setSecret(secret);
        p.getSecurity().setRequireExplicitSecret(requireExplicit);
        return p;
    }

    @Test
    void 默认小写占位值_应被识别() {
        assertTrue(JwtService.isPlaceholderSecret("change-me-in-production-please-use-a-long-random-secret-key"));
    }

    @Test
    void 大写占位值_也必须被识别_否则fail_fast静默失效() {
        assertTrue(JwtService.isPlaceholderSecret("CHANGE_ME_PLEASE_USE_A_LONG_RANDOM_STRING_32PLUS"));
        assertTrue(JwtService.isPlaceholderSecret("Change-Me-In-Production"));
        assertTrue(JwtService.isPlaceholderSecret("changeme123"));
    }

    @Test
    void 空值与空白视为占位() {
        assertTrue(JwtService.isPlaceholderSecret(null));
        assertTrue(JwtService.isPlaceholderSecret(""));
        assertTrue(JwtService.isPlaceholderSecret("   "));
    }

    @Test
    void 真实随机密钥不得被误判() {
        assertFalse(JwtService.isPlaceholderSecret("Zk8r2NwQ9xYb3TvLm5Hc7PdF1sJg6KaE"));
        assertFalse(JwtService.isPlaceholderSecret("a".repeat(64)));
    }

    @Test
    void 生产模式_占位密钥应启动失败() {
        IllegalStateException e = assertThrows(IllegalStateException.class,
                () -> new JwtService(props("CHANGE_ME_PLEASE_USE_A_LONG_RANDOM_STRING_32PLUS", true)));
        assertTrue(e.getMessage().contains("拒绝启动"));
    }

    @Test
    void 生产模式_真实密钥应正常启动() {
        assertDoesNotThrow(() -> new JwtService(
                props("Zk8r2NwQ9xYb3TvLm5Hc7PdF1sJg6KaEq3RtYuIo9PaSdFg", true)));
    }

    @Test
    void 开发模式_占位密钥允许启动_便于零配置体验() {
        JwtService svc = assertDoesNotThrow(() -> new JwtService(props("change-me-in-production", false)));
        // 仍可正常签发/校验
        String token = svc.issue("zhangsan", com.ticketplatform.domain.Role.EMPLOYEE);
        assertEquals("zhangsan", svc.verify(token).username());
    }
}
