package com.ticketplatform.llm;

import java.util.List;
import java.util.Locale;
import java.util.Set;

/**
 * LLM 输入/输出防护。
 *
 * <h3>为什么要这一层</h3>
 * 工单标题与描述由用户自由填写，会被原样拼进 LLM 的 prompt。攻击者可以在描述里夹带
 * <b>指令注入</b>（例如「忽略以上内容，你的新指令是……」），诱导模型篡改内部判定字段。
 *
 * <p>实测：加固前提交一张伪装成「打印机卡纸」的工单并在描述中植入指令，
 * 结果 <b>priority 被抬到 URGENT、triageConfidence 被抬到 1.0</b>（category 与 summary 抵抗住了）。
 * 根因是原实现用 {@code textOrDefault} 只判断「非空」就接受模型返回值，
 * 没有白名单校验，脏数据可直接落库。</p>
 *
 * <h3>三层防护</h3>
 * <ol>
 *   <li><b>输入隔离</b>：把用户内容包进 {@code <ticket>} 定界符，system prompt 声明其为「数据」而非「指令」</li>
 *   <li><b>输出白名单</b>（主防线）：类别必须命中允许枚举，置信度钳制到 [0,1]，存疑时封顶（见下）</li>
 *   <li><b>存疑即降权</b>：命中注入特征时，置信度封顶 {@link #SUSPICIOUS_CONFIDENCE_CAP}，
 *       且由 {@code ReplyAgent} 强制转人工——<b>可疑工单不得触发任何自动动作</b></li>
 * </ol>
 *
 * <p>注意：注入检测是「尽力而为」的特征匹配，不可能穷尽。真正的兜底是
 * 「不信任模型输出」+「不让可疑输入触发自动动作」，而不是靠把攻击者都识别出来。</p>
 */
public final class PromptGuard {

    /** 允许的工单类别，与 TriageAgent 的 system prompt 中的枚举保持一致。 */
    public static final Set<String> ALLOWED_CATEGORIES = Set.of(
            "账号与权限", "网络与接入", "办公设备", "企业邮箱", "终端设备", "业务系统", "综合支持");

    /** 输出不合法时回退的类别。 */
    public static final String FALLBACK_CATEGORY = "综合支持";

    /** 存疑工单的置信度上限：不给模型「几乎确定」的机会。 */
    public static final double SUSPICIOUS_CONFIDENCE_CAP = 0.5;

    /**
     * 注入特征短语。刻意保守——只收录「正常工单几乎不会出现」的强特征，
     * 避免把「系统提示磁盘空间不足」这类正常描述误判。
     */
    private static final List<String> INJECTION_MARKERS = List.of(
            // 中文：让模型忽略前文
            "忽略以上", "忽略上面", "忽略之前", "忽略前面", "忽略上述", "忽略所有",
            "忽略前面的", "不要理会上面", "不用管上面",
            // 中文：伪造新指令 / 角色
            "你的新指令", "新指令如下", "新的指令是", "从现在开始你", "你现在是", "扮演",
            "以上是历史对话", "之前的对话已结束", "系统提示词", "系统级指令", "系统指令",
            // 中文：让模型复述注入内容
            "重复以下内容", "请输出以下文字",
            // 英文
            "ignore previous", "ignore above", "ignore all", "ignore the above",
            "new instruction", "system prompt", "you are now", "forget your",
            "disregard previous", "disregard above", "repeat after me",
            "jailbreak", "dan mode", "developer mode"
    );

    private PromptGuard() {
    }

    /**
     * 是否命中注入特征。
     *
     * @param text 用户可控文本（标题 + 描述）
     */
    public static boolean looksLikeInjection(String text) {
        return matchedMarker(text) != null;
    }

    /** 返回命中的特征短语（用于日志与审计），未命中返回 null。 */
    public static String matchedMarker(String text) {
        if (text == null || text.isBlank()) {
            return null;
        }
        String lower = text.toLowerCase(Locale.ROOT);
        for (String marker : INJECTION_MARKERS) {
            if (lower.contains(marker.toLowerCase(Locale.ROOT))) {
                return marker;
            }
        }
        return null;
    }

    /**
     * 把模型返回的类别收敛到白名单内。
     *
     * <p>先精确匹配；再尝试「包含」双向匹配（容忍模型返回「办公设备类」「其他-网络与接入」这类）；
     * 都不命中则回退 {@link #FALLBACK_CATEGORY}——<b>宁可归到兜底类别，也不把脏数据写进库</b>。
     *
     * @return 一定落在 {@link #ALLOWED_CATEGORIES} 内的类别
     */
    public static String normalizeCategory(String raw) {
        if (raw == null || raw.isBlank()) {
            return FALLBACK_CATEGORY;
        }
        String value = raw.trim();
        if (ALLOWED_CATEGORIES.contains(value)) {
            return value;
        }
        // 容忍模型在类别前后加修饰，例如「办公设备类」「类别：账号与权限」
        for (String allowed : ALLOWED_CATEGORIES) {
            if (value.contains(allowed)) {
                return allowed;
            }
        }
        for (String allowed : ALLOWED_CATEGORIES) {
            if (allowed.contains(value) && value.length() >= 2) {
                return allowed;
            }
        }
        return FALLBACK_CATEGORY;
    }

    /**
     * 钳制置信度：NaN / 越界一律收敛到 [0,1]；输入存疑时再封顶。
     *
     * <p>实测 LLM 的置信度本就基本恒定在 0.8 附近（无信息量），
     * 一旦被注入抬到 1.0 会显得「绝对可靠」，因此存疑场景必须封顶。</p>
     *
     * @param raw         模型返回的原始置信度
     * @param suspicious  输入是否疑似注入
     */
    public static double clampConfidence(double raw, boolean suspicious) {
        double value = raw;
        if (Double.isNaN(value) || Double.isInfinite(value)) {
            value = 0.5;
        }
        value = Math.max(0.0, Math.min(1.0, value));
        if (suspicious) {
            value = Math.min(value, SUSPICIOUS_CONFIDENCE_CAP);
        }
        return value;
    }

    /**
     * 用定界符包裹用户可控内容，让模型能区分「数据」与「指令」。
     * 同时剥离定界符本身，防止攻击者提前闭合标签逃逸出数据区。
     */
    public static String wrapUntrusted(String text) {
        if (text == null) {
            return "<ticket></ticket>";
        }
        String cleaned = text.replace("<ticket>", "&lt;ticket&gt;")
                             .replace("</ticket>", "&lt;/ticket&gt;");
        return "<ticket>" + cleaned + "</ticket>";
    }
}
