package com.ticketplatform.pipeline;

import com.ticketplatform.config.AppProperties;
import com.ticketplatform.domain.SuggestedAction;
import com.ticketplatform.domain.Ticket;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;

import java.util.List;

/**
 * 紧急工单兜底硬规则。
 *
 * <h3>为什么需要这一层</h3>
 * 评测发现的真实缺陷：接入真实 LLM 后，30 条评测集里 LLM <b>一次 ESCALATE 都没给出过</b>——
 * 连「全公司 OA 都打不开、生产事故级别」这种工单，也被判成 {@code NEED_HUMAN}，
 * 混进普通待人工审核队列，没有任何升级通知动作。
 *
 * <p>根因是 LLM 的安全对齐倾向「交给人类更稳妥」，而 prompt 里对「紧急」的判定又缺少可校准的边界。
 * 结论：<b>生产级故障是否升级，不应该由概率模型单独决定。</b></p>
 *
 * <h3>设计</h3>
 * 采用「硬规则兜底 + LLM 处理中间地带」的分层判定：
 * <ul>
 *   <li>工单文本命中组织级/事故级关键字 → <b>强制 ESCALATE</b>，覆盖 Agent 的判断</li>
 *   <li>未命中 → 保留 Agent 的原始判断，不干扰正常流程</li>
 * </ul>
 *
 * 关键字可通过 {@code app.pipeline.escalate-keywords} 配置，无需改代码即可调整。
 */
@Component
public class EscalationRule {

    private static final Logger log = LoggerFactory.getLogger(EscalationRule.class);

    private final List<String> keywords;

    public EscalationRule(AppProperties props) {
        this.keywords = props.getPipeline().getEscalateKeywords();
    }

    /**
     * 对 Agent 给出的处置建议做最终裁决。
     *
     * @param ticket      工单（取标题与描述做关键字匹配）
     * @param agentAction Agent 给出的处置建议
     * @return 命中紧急信号时强制 {@link SuggestedAction#ESCALATE}，否则原样返回 agentAction
     */
    public SuggestedAction override(Ticket ticket, SuggestedAction agentAction) {
        if (agentAction == SuggestedAction.ESCALATE) {
            return agentAction;                       // 已经是升级，无需干预
        }
        if (!isUrgent(ticket.getTitle(), ticket.getDescription())) {
            return agentAction;                       // 没有紧急信号，尊重 Agent 判断
        }
        log.warn("[EscalationRule] 工单#{} 命中紧急关键字，强制升级（覆盖 Agent 判断 {} → ESCALATE）",
                ticket.getId(), agentAction);
        return SuggestedAction.ESCALATE;
    }

    /** 标题或描述中是否出现任一紧急关键字（忽略大小写，中文直接包含匹配）。 */
    public boolean isUrgent(String title, String description) {
        if (keywords.isEmpty()) {
            return false;
        }
        String text = ((title == null ? "" : title) + " " + (description == null ? "" : description))
                .toLowerCase();
        return matchedKeyword(text) != null;
    }

    /** 返回命中的关键字（供审计记录展示），未命中返回 null。 */
    public String matchedKeyword(String text) {
        if (text == null) {
            return null;
        }
        String lower = text.toLowerCase();
        for (String kw : keywords) {
            if (kw != null && !kw.isBlank() && lower.contains(kw.toLowerCase())) {
                return kw;
            }
        }
        return null;
    }

    public List<String> getKeywords() {
        return keywords;
    }
}
