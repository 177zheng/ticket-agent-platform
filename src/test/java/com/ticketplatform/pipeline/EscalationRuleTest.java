package com.ticketplatform.pipeline;

import com.ticketplatform.config.AppProperties;
import com.ticketplatform.domain.SuggestedAction;
import com.ticketplatform.domain.Ticket;
import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

/**
 * 紧急工单兜底规则的单元测试。
 *
 * <p>背景：评测发现接入真实 LLM 后，30 条评测集里 LLM 一次 ESCALATE 都没给出过，
 * 连「全公司 OA 都打不开、生产事故」也被判成 NEED_HUMAN。因此加硬规则兜底——
 * 命中紧急关键字时强制升级，未命中时不干扰 Agent 判断。</p>
 *
 * <p>这类规则必须测两个方向：<b>该拦的拦住</b>（生产级故障升级），
 * <b>不该拦的不误伤</b>（普通工单照常自动回复）。只测前者会导致误伤率飙升。</p>
 */
class EscalationRuleTest {

    private final EscalationRule rule = new EscalationRule(new AppProperties());

    private static Ticket ticket(String title, String description) {
        Ticket t = new Ticket();
        t.setTitle(title);
        t.setDescription(description);
        return t;
    }

    @Test
    void 全公司级故障_强制升级() {
        Ticket t = ticket("全公司 OA 都打不开紧急",
                "现在全公司 OA 都打不开，页面一直转圈，属于生产事故级别，请尽快处理。");
        assertEquals(SuggestedAction.ESCALATE, rule.override(t, SuggestedAction.NEED_HUMAN));
    }

    @Test
    void 整部门故障_强制升级() {
        Ticket t = ticket("办公室 Wi-Fi 整个部门都连不上",
                "今天到公司后发现手机和电脑都连不上 Wi-Fi，问了周围同事也连不上。");
        assertEquals(SuggestedAction.ESCALATE, rule.override(t, SuggestedAction.AUTO_REPLY));
    }

    @Test
    void 生产事故关键词_强制升级() {
        Ticket t = ticket("服务器宕机", "核心服务宕机，业务全部中断。");
        assertEquals(SuggestedAction.ESCALATE, rule.override(t, SuggestedAction.NEED_HUMAN));
    }

    /**
     * 反向用例（最关键）：普通工单不能被误伤。
     * 如果这条挂了，说明关键字太宽会造成大面积误升级，自动解决率会崩。
     */
    @Test
    void 普通工单_保持Agent的自动回复判断() {
        Ticket t = ticket("VPN 显示已连接但内网系统打不开",
                "VPN 显示已连接成功，但是 OA 和 ERP 都打不开，重启电脑也没用。");
        assertEquals(SuggestedAction.AUTO_REPLY, rule.override(t, SuggestedAction.AUTO_REPLY));
    }

    @Test
    void 普通工单_保持Agent的人工审核判断() {
        Ticket t = ticket("CRM 里客户联系电话显示错误",
                "CRM 里某个客户的联系人电话显示不对，和实际掌握的号码差一位。");
        assertEquals(SuggestedAction.NEED_HUMAN, rule.override(t, SuggestedAction.NEED_HUMAN));
    }

    @Test
    void Agent已判升级_保持原判断() {
        Ticket t = ticket("打印出来全是乱码", "打文件出来全是乱码。");
        assertEquals(SuggestedAction.ESCALATE, rule.override(t, SuggestedAction.ESCALATE));
    }

    @Test
    void 标题或描述为空_不抛异常() {
        assertDoesNotThrow(() -> rule.override(ticket(null, null), SuggestedAction.AUTO_REPLY));
        assertDoesNotThrow(() -> rule.override(ticket("", ""), SuggestedAction.AUTO_REPLY));
        assertEquals(SuggestedAction.AUTO_REPLY, rule.override(ticket(null, null), SuggestedAction.AUTO_REPLY));
    }

    @Test
    void 命中关键字可被审计记录() {
        assertEquals("全公司", rule.matchedKeyword("现在全公司 OA 都打不开"));
        assertNull(rule.matchedKeyword("打印机卡纸了"));
    }

    @Test
    void 关键字可通过配置覆盖() {
        AppProperties props = new AppProperties();
        props.getPipeline().setEscalateKeywords(List.of("P1", "一线不可用"));
        EscalationRule custom = new EscalationRule(props);

        Ticket p1 = ticket("P1 故障：核心链路不可用", "影响下单。");
        assertEquals(SuggestedAction.ESCALATE, custom.override(p1, SuggestedAction.NEED_HUMAN));

        // 换了配置后，默认关键字不再生效
        Ticket old = ticket("全公司 OA 打不开", "生产事故。");
        assertEquals(SuggestedAction.AUTO_REPLY, custom.override(old, SuggestedAction.AUTO_REPLY));
    }
}
