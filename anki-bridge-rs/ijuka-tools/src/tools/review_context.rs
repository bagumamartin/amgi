//! Live review-session context (ported from `ReviewContextTools.swift`).

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::core::{typed, Effect, Phase, Tier, ToolEntry};
use crate::error::ToolError;
use crate::store::ColStore;
use crate::tools::decks::EmptyIn;

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct AnswerOut {
    pub card_id: i64,
    pub rating: u32,
    pub at_ms: i64,
}

/// The review-session snapshot. The Rust core cannot fill this: the live
/// session state (current card, queue position, answers given) exists only
/// in the running app, which the Swift `ReviewContextTools` reads over the
/// IPC bridge (`MCPBridge.sessionStateMethod`). The core therefore reports
/// [`ToolError::Unavailable`]; the device adapter serves the real snapshot
/// in phase 2. The shape below is the wire contract both sides share.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct ReviewContextOut {
    pub scope: String,
    pub deck_id: i64,
    pub is_all_decks_scope: bool,
    pub current_card_id: Option<i64>,
    pub current_note_id: Option<i64>,
    pub card_ordinal: u32,
    pub is_answer_revealed: bool,
    pub queue_remaining: u32,
    pub remaining_new: u32,
    pub remaining_learning: u32,
    pub remaining_review: u32,
    pub reviewed: u32,
    pub correct: u32,
    pub streak: u32,
    pub is_finished: bool,
    pub answered: Vec<AnswerOut>,
    pub buried_in_scope: Option<u32>,
    pub suspended_in_scope: Option<u32>,
}

pub fn review_context_tools() -> Vec<ToolEntry> {
    vec![typed(
        "get_review_context",
        "What the user is looking at right now in the Ijuka app: the current card (id + note id), the review scope, queue position and remaining counts, whether the answer side is revealed, and every answer given this session. Requires Ijuka to be open — call this first when the user says \"this card\", \"current card\", or \"today's review\", then use get_card / get_note / render_card on the ids it returns.",
        Effect::Read,
        // Device-only: the live review screen exists only in the app process.
        // The Rust core has no session state and returns Unavailable; the
        // Swift adapter serves this tool from the IPC bridge. A server
        // replica has no review screen to report.
        false,
        |_store: &mut dyn ColStore, _in: EmptyIn, _phase: Phase, _tier: Tier| -> Result<(ReviewContextOut, String), ToolError> {
            Err(ToolError::Unavailable)
        },
    )]
}
