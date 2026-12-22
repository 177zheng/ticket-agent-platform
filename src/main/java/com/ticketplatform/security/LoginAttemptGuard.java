package com.ticketplatform.security;

import com.ticketplatform.config.AppProperties;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;

import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.LongSupplier;

/**
 * 登录尝试限流与临时锁定。
 *
 * <h3>为什么需要</h3>
 * 实测（加固前）：对 {@code /api/auth/login} 连发 8 次错误密码，返回码全是 {@code 401}，
 * <b>既无退避也无锁定</b> —— 攻击者可无限次暴力猜测口令。默认管理员是 {@code admin}，
 * 用户名本身就公开在 README 里，等于只剩密码一道防线。
 *
 * <h3>策略</h3>
 * 以「用户名 @ 客户端 IP」为粒度（按 IP 单独计数会误伤 NAT 后的正常用户，按用户名单独计数
 * 又能被换用户名绕过，两者组合最贴近真实攻击面）：
 * <ul>
 *   <li>窗口内失败次数达到 {@code login-max-attempts}（默认 5）→ 临时锁定 {@code login-block-minutes}（默认 10 分钟）</li>
 *   <li>登录成功立即清零，避免正常用户被历史失败拖累</li>
 *   <li>窗口过期自动重置，不会永久封禁</li>
 * </ul>
 *
 * <h3>为什么用内存实现</h3>
 * 单实例 MVP 足够，零外部依赖。多实例部署时各存各的，需要换成 Redis 才能共享计数
 * （与 {@code ChatCache} 的取舍同理）。
 *
 * <p>注意：本类只负责「限制猜测速率」，不替代「强密码 + HTTPS」。明文 HTTP 下抓包即可拿到口令，
 * 限流无法解决该问题。</p>
 */
@Component
public class LoginAttemptGuard {

    private static final Logger log = LoggerFactory.getLogger(LoginAttemptGuard.class);

    /** 防御性上限：异常大量用户名/IP 时避免 Map 无限增长 */
    private static final int MAX_TRACKED_KEYS = 10_000;

    private final int maxAttempts;
    private final long windowMs;
    private final long blockMs;
    private final LongSupplier clock;
    private final Map<String, Attempts> attempts = new ConcurrentHashMap<>();

    /**
     * 生产用构造器。显式标注 {@code @Autowired}：本类另有一个包级可见的「可控时钟」构造器供测试使用，
     * 存在多个构造器时 Spring 无法自动选择。
     */
    @org.springframework.beans.factory.annotation.Autowired
    public LoginAttemptGuard(AppProperties props) {
        this(props, System::currentTimeMillis);
    }

    /** 供测试注入可控时钟 */
    LoginAttemptGuard(AppProperties props, LongSupplier clock) {
        AppProperties.Security s = props.getSecurity();
        this.maxAttempts = Math.max(1, s.getLoginMaxAttempts());
        this.windowMs = Math.max(1, s.getLoginWindowMinutes()) * 60_000L;
        this.blockMs = Math.max(1, s.getLoginBlockMinutes()) * 60_000L;
        this.clock = clock;
    }

    /** 限流决策：是否被锁定，以及还需等待多少秒。 */
    public record Decision(boolean blocked, long retryAfterSeconds) {
        static Decision allowed() {
            return new Decision(false, 0);
        }
    }

    /** 查询当前是否被锁定（不改变计数）。 */
    public Decision check(String key) {
        Attempts a = attempts.get(key);
        if (a == null) {
            return Decision.allowed();
        }
        long now = clock.getAsLong();
        synchronized (a) {
            if (a.blockedUntil > now) {
                long waitSec = Math.max(1, (a.blockedUntil - now + 999) / 1000);
                return new Decision(true, waitSec);
            }
            if (a.blockedUntil != 0L && a.blockedUntil <= now) {
                // 锁定已过期：清零重新开始
                a.blockedUntil = 0L;
                a.failures = 0;
                a.windowStart = now;
            }
            return Decision.allowed();
        }
    }

    /** 记录一次失败尝试，必要时进入锁定。 */
    public void onFailure(String key) {
        long now = clock.getAsLong();
        if (attempts.size() > MAX_TRACKED_KEYS) {
            attempts.clear();
            log.warn("[LoginAttemptGuard] 跟踪条目超过 {}，已清空（异常流量或攻击）", MAX_TRACKED_KEYS);
        }
        Attempts a = attempts.computeIfAbsent(key, k -> new Attempts(now));
        synchronized (a) {
            if (a.blockedUntil > now) {
                return; // 已在锁定中，不重复计数
            }
            if (now - a.windowStart > windowMs) {
                a.windowStart = now;
                a.failures = 0;
            }
            a.failures++;
            if (a.failures >= maxAttempts) {
                a.blockedUntil = now + blockMs;
                log.warn("[LoginAttemptGuard] 「{}」连续失败 {} 次，锁定 {} 分钟",
                        key, a.failures, blockMs / 60_000L);
            }
        }
    }

    /** 登录成功：清零该 key 的失败计数。 */
    public void onSuccess(String key) {
        attempts.remove(key);
    }

    /** 仅用于测试与运维排查。 */
    public void clearAll() {
        attempts.clear();
    }

    /** 当前跟踪的 key 数量（用于监控/测试断言）。 */
    public int trackedKeys() {
        return attempts.size();
    }

    private static final class Attempts {
        private int failures;
        private long windowStart;
        private long blockedUntil;

        private Attempts(long windowStart) {
            this.windowStart = windowStart;
        }
    }
}
