package com.ticketplatform.security;

import com.ticketplatform.config.AppProperties;
import com.ticketplatform.domain.Role;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.Instant;
import java.util.Base64;

/**
 * 手写 JWT（HS256）签发与校验，不引第三方依赖。
 * 结构即标准 JWT 三段：base64url(header).base64url(payload).base64url(HMAC-SHA256)
 *
 * 面试点：为什么无状态 token 还要在网关侧能吊销？——TTL 短（默认12h）+
 * 需要强吊销时换 secret 全局失效，或升级为服务端会话/黑名单。
 */
@Component
public class JwtService {

    private static final Logger log = LoggerFactory.getLogger(JwtService.class);

    private final byte[] secret;
    private final long ttlHours;

    public JwtService(AppProperties props) {
        String raw = props.getSecurity().getSecret();
        this.secret = (raw == null ? "" : raw).getBytes(StandardCharsets.UTF_8);
        this.ttlHours = props.getSecurity().getTokenTtlHours();
        boolean usingPlaceholder = isPlaceholderSecret(raw);
        if (usingPlaceholder) {
            // fail-fast：生产环境用默认密钥等于任何人都能伪造 token，必须启动即失败而不是只告警
            if (props.getSecurity().isRequireExplicitSecret()) {
                throw new IllegalStateException(
                        "app.security.require-explicit-secret=true 但 JWT secret 仍是占位值，拒绝启动。"
                                + "请通过环境变量 JWT_SECRET 或配置 app.security.secret 指定随机长字符串。");
            }
            log.warn("JWT secret 使用的是默认/占位密钥，生产环境务必配置 app.security.secret！"
                    + "（可设置 app.security.require-explicit-secret=true 让生产环境启动即失败）");
        }
        if (this.secret.length < 32) {
            log.warn("JWT secret 长度仅 {} 字节，建议不少于 32 字节以抵抗离线爆破", this.secret.length);
        }
    }

    /**
     * 判断是否仍是「占位/默认」密钥。
     *
     * <p>必须大小写不敏感：仓库里默认值是 {@code change-me-...}，
     * 而部署脚本生成的占位值是 {@code CHANGE_ME_...} —— 若只按小写前缀匹配，
     * 大写占位符会被当成合法密钥，fail-fast 静默失效。</p>
     */
    static boolean isPlaceholderSecret(String raw) {
        if (raw == null || raw.isBlank()) {
            return true;
        }
        String lower = raw.toLowerCase(java.util.Locale.ROOT);
        return lower.contains("change-me") || lower.contains("change_me")
                || lower.contains("changeme") || lower.contains("please-use-a-long-random");
    }

    public record Claims(String username, Role role, long expiresAtEpoch) {
    }

    public String issue(String username, Role role) {
        long exp = Instant.now().plusSeconds(ttlHours * 3600).getEpochSecond();
        String header = b64("{\"alg\":\"HS256\",\"typ\":\"JWT\"}");
        String payload = b64("{\"sub\":\"" + username + "\",\"role\":\"" + role.name()
                + "\",\"exp\":" + exp + "}");
        String signingInput = header + "." + payload;
        return signingInput + "." + b64(hmac(signingInput));
    }

    /** 校验签名与有效期，失败抛 JwtException。 */
    public Claims verify(String token) {
        String[] parts = token.split("\\.");
        if (parts.length != 3) {
            throw new JwtException("token 格式非法");
        }
        String signingInput = parts[0] + "." + parts[1];
        String expected = b64(hmac(signingInput));
        if (!MessageDigest.isEqual(expected.getBytes(StandardCharsets.US_ASCII),
                parts[2].getBytes(StandardCharsets.US_ASCII))) {
            throw new JwtException("token 签名不匹配");
        }
        String payload = new String(Base64.getUrlDecoder().decode(parts[1]), StandardCharsets.UTF_8);
        String sub = extract(payload, "\"sub\":\"", "\"");
        String role = extract(payload, "\"role\":\"", "\"");
        long exp = Long.parseLong(extract(payload, "\"exp\":", "}"));
        if (Instant.now().getEpochSecond() >= exp) {
            throw new JwtException("token 已过期，请重新登录");
        }
        return new Claims(sub, Role.valueOf(role), exp);
    }

    public static class JwtException extends RuntimeException {
        public JwtException(String message) {
            super(message);
        }
    }

    private String extract(String json, String startMark, String endMark) {
        int i = json.indexOf(startMark) + startMark.length();
        int j = json.indexOf(endMark, i);
        return json.substring(i, j);
    }

    private byte[] hmac(String input) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(secret, "HmacSHA256"));
            return mac.doFinal(input.getBytes(StandardCharsets.UTF_8));
        } catch (Exception e) {
            throw new IllegalStateException("HMAC 计算失败", e);
        }
    }

    private static String b64(byte[] data) {
        return Base64.getUrlEncoder().withoutPadding().encodeToString(data);
    }

    private static String b64(String s) {
        return b64(s.getBytes(StandardCharsets.UTF_8));
    }
}
