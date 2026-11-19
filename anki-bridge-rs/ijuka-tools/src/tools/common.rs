//! Shared helpers for tool handlers.

use crate::error::ToolError;
use crate::store::{CardData, ColStore, DeckNodeData};

/// Resolve a deck given as full `Parent::Child` name (case-insensitive), an
/// unambiguous last segment, or numeric id,
/// mirroring `Resolver.deckID` in the Swift tools.
pub fn resolve_deck(store: &mut dyn ColStore, name_or_id: &str) -> Result<DeckNodeData, ToolError> {
    let tree = store.deck_tree()?;
    let mut flat = Vec::new();
    tree.flatten(&mut flat);
    if let Ok(id) = name_or_id.parse::<i64>() {
        if let Some(d) = flat.iter().find(|d| d.deck_id == id) {
            return Ok(d.clone());
        }
    }
    let lower = name_or_id.trim().to_lowercase();
    if let Some(d) = flat.iter().find(|d| d.name.to_lowercase() == lower) {
        return Ok(d.clone());
    }
    // Fallback: a bare last segment ("Mid II"), but only when exactly one
    // deck ends in it — never guess between two same-named subdecks.
    let mut leaf = flat.into_iter().filter(|d| {
        d.name.rsplit("::").next().is_some_and(|s| s.to_lowercase() == lower)
    });
    match (leaf.next(), leaf.next()) {
        (Some(d), None) => Ok(d),
        _ => Err(ToolError::NotFound),
    }
}

/// Human-readable card state from the raw queue column (SearchTools.state).
pub fn card_state(card: &CardData) -> &'static str {
    match card.queue {
        -3 => "sibling-buried",
        -2 => "buried",
        -1 => "suspended",
        0 => "new",
        1 => "learning",
        2 => "review",
        3 => "day-learning",
        _ => "unknown",
    }
}

/// First field with HTML stripped — the stand-in for the browser sort field
/// (rslib keeps `sort_field` crate-private; the proto Note has no sfld).
pub fn sort_field(note: &crate::store::NoteData) -> String {
    note.fields
        .first()
        .map(|f| anki::text::strip_html(f).trim().to_string())
        .unwrap_or_default()
}

/// Render a deck tree as indented lines (deck_tree tool text).
pub fn tree_lines(nodes: &[DeckNodeData], depth: usize, out: &mut Vec<String>) {
    for node in nodes {
        let indent = "  ".repeat(depth);
        out.push(format!(
            "{indent}{} (id {}) — new:{} learn:{} review:{}",
            node.name, node.deck_id, node.new_count, node.learn_count, node.review_count
        ));
        tree_lines(&node.children, depth + 1, out);
    }
}
