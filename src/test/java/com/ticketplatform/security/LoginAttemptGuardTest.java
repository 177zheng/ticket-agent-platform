package com.ticketplatform.security;

import com.ticketplatform.config.AppProperties;
import org.junit.jupiter.api.Test;

import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.*;

/**
 * 登录限流与锁定的单元测试。
 *
 * <p>背景：加固前实测 —— 连发 8 次错误密码全部返回 401，无退避无锁定。
 * 默认管理员用户名 {@code admin} 公开在 README 里，等于只剩密码一道防线。</p>
 *
 * <p>用可控时钟（{@link AtomicLong}）代替真实时间，避免测试里 sleep。</p>
 */
class LoginAttemptGuardTest {

    private final AtomicLong now = new AtomicLong(1_700_000_000_000L);

    /** 默认配置：5 次失败 / 10 分钟窗口 / 锁定 10 分钟 */
    private LoginAttemptGuard newGuard() {
        return new LoginAttemptGuard(new AppProperties(), now::get);
    }

    private void advanceMinutes(long minutes) {
        now.addAndGet(minutes * 60_000L);
    }

    @Test
    void 未达阈值不锁定() {
        LoginAttemptGuard guard = newGuard();
        String key = "admin@10.0.0.1";
        for (int i = 0; i < 4; i++) {
            guard.onFailure(key);
        }
        assertFalse(guard.check(key).blocked(), "4 次失败不应锁定（阈值为 5）");
    }

    @Test
    void 达到阈值后锁定并给出等待秒数() {
        LoginAttemptGuard guard = newGuard();
        String key = "admin@10.0.0.1";
        for (int i = 0; i < 5; i++) {
            guard.onFailure(key);
        }
        LoginAttemptGuard.Decision d = guard.check(key);
        assertTrue(d.blocked());
        assertEquals(600, d.retryAfterSeconds(), "默认锁定 10 分钟 = 600 秒");
    }

    @Test
    void 锁定期间继续尝试_无论密码对错都应被拒() {
        LoginAttemptGuard guard = newGuard();
        String key = "admin@10.0.0.1";
        for (int i = 0; i < 5; i++) {
            guard.onFailure(key);
        }
        advanceMinutes(3);
        LoginAttemptGuard.Decision d = guard.check(key);
        assertTrue(d.blocked());
        assertEquals(420, d.retryAfterSeconds(), "剩余 7 分钟 = 420 秒");

        // 锁定中再失败一次，不应延长或重置锁定（避免攻击者无限续锁正常用户）
        guard.onFailure(key);
        assertEquals(420, guard.check(key).retryAfterSeconds());
    }

    @Test
    void 锁定期满后自动解除并清零计数() {
        LoginAttemptGuard guard = newGuard();
        String key = "admin@10.0.0.1";
        for (int i = 0; i < 5; i++) {
            guard.onFailure(key);
        }
        advanceMinutes(10);
        now.addAndGet(1); // 刚过锁定时刻
        assertFalse(guard.check(key).blocked(), "锁定期满应解除");

        // 解除后计数已清零：再失败 4 次仍不应锁定
        for (int i = 0; i < 4; i++) {
            guard.onFailure(key);
        }
        assertFalse(guard.check(key).blocked());
    }

    @Test
    void 登录成功清零失败计数() {
        LoginAttemptGuard guard = newGuard();
        String key = "admin@10.0.0.1";
        for (int i = 0; i < 4; i++) {
            guard.onFailure(key);
        }
        guard.onSuccess(key);
        assertEquals(0, guard.trackedKeys(), "成功登录后应移除该 key 的计数");

        // 清零后再失败 4 次仍不锁
        for (int i = 0; i < 4; i++) {
            guard.onFailure(key);
        }
        assertFalse(guard.check(key).blocked());
    }

    @Test
    void 窗口过期后计数重置() {
        LoginAttemptGuard guard = newGuard();
        String key = "admin@10.0.0.1";
        for (int i = 0; i < 4; i++) {
            guard.onFailure(key);
        }
        advanceMinutes(11); // 超过 10 分钟窗口
        for (int i = 0; i < 4; i++) {
            guard.onFailure(key);
        }
        assertFalse(guard.check(key).blocked(), "窗口已过期，计数应从 0 重算");

        // 再来一次即可达阈值
        guard.onFailure(key);
        assertTrue(guard.check(key).blocked());
    }

    @Test
    void 不同用户或不同IP之间互不影响() {
        LoginAttemptGuard guard = newGuard();
        for (int i = 0; i < 5; i++) {
            guard.onFailure("admin@10.0.0.1");
        }
        assertTrue(guard.check("admin@10.0.0.1").blocked());
        // 同用户换 IP、同 IP 换用户，都不应被牵连
        assertFalse(guard.check("admin@10.0.0.2").blocked());
        assertFalse(guard.check("zhangsan@10.0.0.1").blocked());
    }

    @Test
    void 阈值可通过配置调整() {
        AppProperties props = new AppProperties();
        props.getSecurity().setLoginMaxAttempts(3);
        props.getSecurity().setLoginBlockMinutes(2);
        LoginAttemptGuard guard = new LoginAttemptGuard(props, now::get);

        String key = "admin@10.0.0.1";
        guard.onFailure(key);
        guard.onFailure(key);
        assertFalse(guard.check(key).blocked());
        guard.onFailure(key);
        LoginAttemptGuard.Decision d = guard.check(key);
        assertTrue(d.blocked());
        assertEquals(120, d.retryAfterSeconds(), "锁定 2 分钟 = 120 秒");
    }

    @Test
    void 未记录的key默认放行() {
        assertFalse(newGuard().check("nobody@127.0.0.1").blocked());
    }
}
