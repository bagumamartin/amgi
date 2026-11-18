//! Card rendering and collection statistics (ported from
//! `Tools/RenderStatsTools.swift`).

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::core::{typed, Effect, Phase, Tier, ToolEntry};
use crate::store::ColStore;
use crate::tools::search::CardIdIn;

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct RenderCardOut {
    pub card_id: i64,
    pub question_html: String,
    pub answer_html: String,
    pub css: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct CollectionStatsIn {
    /// Optional Anki search filter (default whole collection).
    pub search: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CardCountsOut {
    pub new_cards: u32,
    pub learn: u32,
    pub relearn: u32,
    pub young: u32,
    pub mature: u32,
    pub suspended: u32,
    pub buried: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct TodayOut {
    pub answers: u32,
    pub correct: u32,
    pub learn: u32,
    pub review: u32,
    pub relearn: u32,
    pub answer_millis: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct FutureDueOut {
    pub daily_load: u32,
    pub have_backlog: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CollectionStatsOut {
    pub counts: CardCountsOut,
    pub today: TodayOut,
    /// Mature true retention for today as a percentage, null when no
    /// mature reviews yet.
    pub true_retention_mature_today_pct: Option<f64>,
    pub future_due: FutureDueOut,
    pub fsrs: bool,
    pub rollover_hour: u32,
}

pub fn render_stats_tools() -> Vec<ToolEntry> {
    vec![
        typed(
            "render_card",
            "Returns canonical Anki template output (front HTML, back HTML, CSS). Use after field/markup/media edits. Ijuka may show compatible text cards through its native renderer instead, so this verifies HTML/template semantics rather than native typography or a screenshot.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, input: CardIdIn, _phase: Phase, _tier: Tier| {
                let r = store.render_card(input.card_id)?;
                let out = RenderCardOut {
                    card_id: input.card_id,
                    question_html: r.question_html.clone(),
                    answer_html: r.answer_html.clone(),
                    css: r.css.clone(),
                };
                let text = format!(
                    "FRONT:\n{}\n\nBACK:\n{}\n\nCSS:\n{}",
                    r.question_html, r.answer_html, r.css
                );
                Ok((out, text))
            },
        ),
        typed(
            "collection_stats",
            "Collection health summary: card-state totals, today's review activity, true retention, and future due load.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, input: CollectionStatsIn, _phase: Phase, _tier: Tier| {
                let g = store.graphs(input.search.as_deref().unwrap_or(""), 365)?;
                let mature_total = g.mature_passed_today + g.mature_failed_today;
                let pct = if mature_total > 0 {
                    Some(g.mature_passed_today as f64 / mature_total as f64 * 100.0)
                } else {
                    None
                };
                let out = CollectionStatsOut {
                    counts: CardCountsOut {
                        new_cards: g.new_cards,
                        learn: g.learn,
                        relearn: g.relearn,
                        young: g.young,
                        mature: g.mature,
                        suspended: g.suspended,
                        buried: g.buried,
                    },
                    today: TodayOut {
                        answers: g.today_answers,
                        correct: g.today_correct,
                        learn: g.today_learn,
                        review: g.today_review,
                        relearn: g.today_relearn,
                        answer_millis: g.today_answer_millis,
                    },
                    true_retention_mature_today_pct: pct,
                    future_due: FutureDueOut {
                        daily_load: g.future_due_daily_load,
                        have_backlog: g.future_due_have_backlog,
                    },
                    fsrs: g.fsrs,
                    rollover_hour: g.rollover_hour,
                };
                let mature_rate = match pct {
                    Some(p) => format!("{p:.1}%"),
                    None => "n/a".to_string(),
                };
                let text = format!(
                    "cards: new:{} learning:{} relearning:{} young:{} mature:{} suspended:{} buried:{}\ntoday: {} answers, {} correct ({} learn / {} review / {} relearn), {}s spent\ntrue retention (mature, today): {mature_rate}\nfuture due daily load: {} | backlog: {}\nFSRS: {} | rollover hour: {}",
                    out.counts.new_cards, out.counts.learn, out.counts.relearn, out.counts.young,
                    out.counts.mature, out.counts.suspended, out.counts.buried,
                    out.today.answers, out.today.correct, out.today.learn, out.today.review, out.today.relearn,
                    out.today.answer_millis / 1000,
                    out.future_due.daily_load, out.future_due.have_backlog,
                    if out.fsrs { "enabled" } else { "off" }, out.rollover_hour
                );
                Ok((out, text))
            },
        ),
    ]
}
