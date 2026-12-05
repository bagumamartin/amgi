//! The 31 tools, in registry order (grouped like the Swift catalog).

pub mod common;
pub mod config_media;
pub mod decks;
pub mod notes;
pub mod render_stats;
pub mod review_context;
pub mod search;

use crate::core::ToolEntry;

/// All tools. Order is stable and is the manifest order.
pub fn all_tools() -> Vec<ToolEntry> {
    let mut tools = Vec::new();
    tools.push(crate::guidance::ijuka_tool());
    tools.push(crate::guidance::ijuka_guide_tool());
    tools.extend(decks::deck_tools());
    tools.extend(search::search_tools());
    tools.extend(notes::note_tools());
    tools.extend(render_stats::render_stats_tools());
    tools.extend(config_media::config_media_tools());
    tools.extend(review_context::review_context_tools());
    tools
}
