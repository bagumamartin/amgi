//! Deck inspection and lifecycle tools (ported from `Tools/DeckTools.swift`).

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::core::{typed, Effect, Phase, Tier, ToolEntry};
use crate::error::ToolError;
use crate::store::{ColStore, DeckNodeData};
use crate::tools::common::{resolve_deck, tree_lines};

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct DeckTreeOut {
    pub decks: Vec<DeckNodeOut>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct DeckNodeOut {
    pub name: String,
    pub deck_id: i64,
    pub new_count: u32,
    pub learn_count: u32,
    pub review_count: u32,
    pub children: Vec<DeckNodeOut>,
}

fn node_out(n: &DeckNodeData) -> DeckNodeOut {
    DeckNodeOut {
        name: n.name.clone(),
        deck_id: n.deck_id,
        new_count: n.new_count,
        learn_count: n.learn_count,
        review_count: n.review_count,
        children: n.children.iter().map(node_out).collect(),
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CollectionStatusOut {
    pub open: bool,
    /// Collection file path when the host knows it.
    pub collection_path: Option<String>,
    /// The tier this call was made with.
    pub tier: String,
    /// Profile identity — app-side state; null from the Rust core.
    pub profile: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckCountsIn {
    /// Deck full name (e.g. "Default") or numeric id.
    pub deck: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct DeckCountsOut {
    pub deck_id: i64,
    pub name: String,
    pub new_count: u32,
    pub learn_count: u32,
    pub review_count: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateDeckIn {
    /// Full deck path, e.g. "Languages::Japanese::Vocab".
    pub name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CreateDeckOut {
    pub name: String,
    /// Null in the plan phase, set on commit.
    pub deck_id: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct RenameDeckIn {
    /// Current full deck name or id.
    pub deck: String,
    /// New full deck name.
    pub new_name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct RenameDeckOut {
    pub deck_id: i64,
    pub old_name: String,
    pub new_name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeleteDeckIn {
    /// Full deck name or id.
    pub deck: String,
    /// Must be true.
    pub confirm: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct DeleteDeckOut {
    pub deck_id: i64,
    pub name: String,
    /// Cards removed; null in the plan phase.
    pub cards_removed: Option<u32>,
}

pub fn deck_tools() -> Vec<ToolEntry> {
    vec![
        typed(
            "deck_tree",
            "Full deck hierarchy with today's due counts (new / learning / review) per deck, including subdecks. Use this to orient before any other call.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, _in: EmptyIn, _phase: Phase, _tier: Tier| {
                let tree = store.deck_tree()?;
                let out = DeckTreeOut {
                    decks: tree.children.iter().map(node_out).collect(),
                };
                let mut lines = Vec::new();
                tree_lines(&tree.children, 0, &mut lines);
                let text = if lines.is_empty() {
                    "(no decks)".to_string()
                } else {
                    lines.join("\n")
                };
                Ok((out, text))
            },
        ),
        // Device-only: the profile identity, app-running mode and engine
        // path live in the app (EngineHolder/paths in IjukaMCP), not in the
        // collection. The Rust core reports what the collection handle
        // knows (open state, path when available, tier); the Swift adapter
        // adds profile/mode. Not portable: a server has no "app running".
        typed(
            "collection_status",
            "Reports which profile this server exposes, whether the collection is currently open, and the capability tier. (On device, the Swift adapter additionally reports the engine mode and why the collection is closed when the app holds the engine lock.)",
            Effect::Read,
            false,
            |store: &mut dyn ColStore, _in: EmptyIn, _phase: Phase, tier: Tier| {
                let status = store.status()?;
                let out = CollectionStatusOut {
                    open: status.open,
                    collection_path: status.collection_path.clone(),
                    tier: format!("{tier:?}").to_lowercase(),
                    profile: None,
                };
                let mut lines = vec![
                    format!("collection: {}", status.collection_path.as_deref().unwrap_or("(unknown)")),
                    format!("open: {}", status.open),
                    format!("tier: {}", out.tier),
                ];
                if !status.open {
                    lines.push("state: closed — no collection open on this handle".to_string());
                }
                Ok((out, lines.join("\n")))
            },
        ),
        typed(
            "deck_counts",
            "Due counts (new/learning/review) for one deck by name or id.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, input: DeckCountsIn, _phase: Phase, _tier: Tier| {
                let deck = resolve_deck(store, &input.deck)?;
                let out = DeckCountsOut {
                    deck_id: deck.deck_id,
                    name: deck.name.clone(),
                    new_count: deck.new_count,
                    learn_count: deck.learn_count,
                    review_count: deck.review_count,
                };
                let text = format!(
                    "new:{} learn:{} review:{}",
                    out.new_count, out.learn_count, out.review_count
                );
                Ok((out, text))
            },
        ),
        typed(
            "create_deck",
            "Creates a deck by full name (parent decks are created implicitly by Anki naming).",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: CreateDeckIn, phase: Phase, _tier: Tier| {
                if input.name.trim().is_empty() {
                    return Err(ToolError::invalid("name", "must be non-empty"));
                }
                match phase {
                    Phase::Plan => Ok((
                        CreateDeckOut {
                            name: input.name.clone(),
                            deck_id: None,
                        },
                        format!(
                            "will create deck '{}' (parent decks created implicitly)",
                            input.name
                        ),
                    )),
                    Phase::Commit => {
                        let id = store.create_deck(&input.name)?;
                        Ok((
                            CreateDeckOut {
                                name: input.name.clone(),
                                deck_id: Some(id),
                            },
                            format!("created deck '{}' (id {id})", input.name),
                        ))
                    }
                }
            },
        ),
        typed(
            "rename_deck",
            "Renames a deck (full path). Cards move with it.",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: RenameDeckIn, phase: Phase, _tier: Tier| {
                let deck = resolve_deck(store, &input.deck)?;
                if input.new_name.trim().is_empty() {
                    return Err(ToolError::invalid("new_name", "must be non-empty"));
                }
                match phase {
                    Phase::Plan => Ok((
                        RenameDeckOut {
                            deck_id: deck.deck_id,
                            old_name: deck.name.clone(),
                            new_name: input.new_name.clone(),
                        },
                        format!("will rename '{}' → '{}'", deck.name, input.new_name),
                    )),
                    Phase::Commit => {
                        store.rename_deck(deck.deck_id, &input.new_name)?;
                        Ok((
                            RenameDeckOut {
                                deck_id: deck.deck_id,
                                old_name: deck.name.clone(),
                                new_name: input.new_name.clone(),
                            },
                            format!("renamed '{}' → '{}'", deck.name, input.new_name),
                        ))
                    }
                }
            },
        ),
        typed(
            "delete_deck",
            "Deletes a deck AND all its cards. Destructive; requires confirm=true and the full tier. A snapshot/undo checkpoint is taken first.",
            Effect::Destructive,
            true,
            |store: &mut dyn ColStore, input: DeleteDeckIn, phase: Phase, _tier: Tier| {
                // confirm=true is enforced both here and in the core policy.
                if !input.confirm {
                    return Err(ToolError::invalid(
                        "confirm",
                        "must be true — this deletes the deck and its cards",
                    ));
                }
                let deck = resolve_deck(store, &input.deck)?;
                if deck.deck_id == 1 {
                    return Err(ToolError::invalid(
                        "deck",
                        "the built-in Default deck cannot be deleted",
                    ));
                }
                match phase {
                    Phase::Plan => Ok((
                        DeleteDeckOut {
                            deck_id: deck.deck_id,
                            name: deck.name.clone(),
                            cards_removed: None,
                        },
                        format!(
                            "will delete deck '{}' (id {}) and all its cards — destructive, snapshot taken on commit",
                            deck.name, deck.deck_id
                        ),
                    )),
                    Phase::Commit => {
                        let removed = store.delete_deck(deck.deck_id)? as u32;
                        Ok((
                            DeleteDeckOut {
                                deck_id: deck.deck_id,
                                name: deck.name.clone(),
                                cards_removed: Some(removed),
                            },
                            format!("deleted deck '{}' ({removed} card(s) removed)", deck.name),
                        ))
                    }
                }
            },
        ),
    ]
}

/// Empty input schema shared by parameterless tools.
#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct EmptyIn {}
