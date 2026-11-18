//! Note/card search and inspection (ported from `Tools/SearchTools.swift`).

use std::collections::HashMap;

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::core::{typed, Effect, Phase, Tier, ToolEntry};
use crate::error::ToolError;
use crate::store::{ColStore, DeckNodeData, NoteData};
use crate::tools::common::{card_state, sort_field};

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SearchIn {
    /// Anki search expression; empty = all notes/cards.
    pub query: String,
    /// Max matches to detail (default 20, ids capped at 200).
    pub limit: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct NoteHit {
    pub note_id: i64,
    pub sort_field: String,
    pub tags: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct SearchNotesOut {
    pub total: usize,
    pub shown: usize,
    pub notes: Vec<NoteHit>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CardHit {
    pub card_id: i64,
    pub deck_id: i64,
    pub deck_name: Option<String>,
    pub state: String,
    pub interval: u32,
    pub reps: u32,
    pub lapses: u32,
    pub flag: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct SearchCardsOut {
    pub total: usize,
    pub shown: usize,
    pub cards: Vec<CardHit>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NoteIdIn {
    /// Note id from search_notes.
    pub note_id: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct FieldValue {
    pub name: String,
    pub value: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct GetNoteOut {
    pub note_id: i64,
    pub notetype_id: i64,
    pub notetype_name: String,
    pub tags: Vec<String>,
    pub fields: Vec<FieldValue>,
    pub card_ids: Vec<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct CardIdIn {
    /// Card id from search_cards.
    pub card_id: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct GetCardOut {
    pub card_id: i64,
    pub note_id: i64,
    pub deck_id: i64,
    pub state: String,
    pub due: i64,
    pub interval: u32,
    pub ease_factor: u32,
    pub reps: u32,
    pub lapses: u32,
    pub flags: u32,
    pub fields: Vec<FieldValue>,
}

fn fields_of_note(store: &mut dyn ColStore, note: &NoteData) -> Result<Vec<FieldValue>, ToolError> {
    let nt = store.get_notetype(note.notetype_id)?;
    Ok(nt
        .fields
        .iter()
        .enumerate()
        .map(|(i, name)| FieldValue {
            name: name.clone(),
            value: note.fields.get(i).cloned().unwrap_or_default(),
        })
        .collect())
}

fn deck_names(store: &mut dyn ColStore) -> Result<HashMap<i64, String>, ToolError> {
    let tree = store.deck_tree()?;
    let mut flat = Vec::new();
    tree.flatten(&mut flat);
    Ok(flat.into_iter().map(|d: DeckNodeData| (d.deck_id, d.name)).collect())
}

pub fn search_tools() -> Vec<ToolEntry> {
    vec![
        typed(
            "search_notes",
            "Runs an Anki search over notes and returns matches with ids, sort field, and tags. Query syntax: standard Anki (e.g. \"tag:leech\", \"deck:Japanese is:due\", \"front:cat\"). Use returned note ids with get_note / update_note_fields.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, input: SearchIn, _phase: Phase, _tier: Tier| {
                let ids = store.search_note_ids(&input.query)?;
                let total = ids.len();
                if ids.is_empty() {
                    return Ok((
                        SearchNotesOut {
                            total: 0,
                            shown: 0,
                            notes: vec![],
                        },
                        format!("no matches for '{}'", input.query),
                    ));
                }
                let limit = input.limit.unwrap_or(20).min(200) as usize;
                let detailed = &ids[..limit.min(ids.len())];
                let mut notes = Vec::new();
                let mut lines = vec![format!("{total} match(es); showing {}:", detailed.len())];
                for &id in detailed {
                    let note = store.get_note(id)?;
                    let tags = note.tags.join(" ");
                    lines.push(format!(
                        "- id {} | {} | tags: {}",
                        id,
                        sort_field(&note),
                        if tags.is_empty() { "(none)".to_string() } else { tags }
                    ));
                    notes.push(NoteHit {
                        note_id: id,
                        sort_field: sort_field(&note),
                        tags: note.tags,
                    });
                }
                if total > detailed.len() {
                    lines.push(format!(
                        "… {} more (raise `limit` or narrow the query)",
                        total - detailed.len()
                    ));
                }
                Ok((SearchNotesOut { total, shown: detailed.len(), notes }, lines.join("\n")))
            },
        ),
        typed(
            "search_cards",
            "Runs an Anki search over cards, returning card ids with deck and scheduling state.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, input: SearchIn, _phase: Phase, _tier: Tier| {
                let ids = store.search_card_ids(&input.query)?;
                let total = ids.len();
                if ids.is_empty() {
                    return Ok((
                        SearchCardsOut {
                            total: 0,
                            shown: 0,
                            cards: vec![],
                        },
                        format!("no matches for '{}'", input.query),
                    ));
                }
                let deck_names = deck_names(store)?;
                let limit = input.limit.unwrap_or(20).min(200) as usize;
                let detailed = &ids[..limit.min(ids.len())];
                let mut cards = Vec::new();
                let mut lines = vec![format!("{total} match(es); showing {}:", detailed.len())];
                for &id in detailed {
                    let card = store.get_card(id)?;
                    let deck_name = deck_names.get(&card.deck_id).cloned();
                    let state = card_state(&card).to_string();
                    lines.push(format!(
                        "- id {} | {} | {} | ivl:{} reps:{} lapses:{} flag:{}",
                        id,
                        deck_name
                            .as_deref()
                            .map(|n| format!("'{n}'"))
                            .unwrap_or_else(|| format!("deck {}", card.deck_id)),
                        state,
                        card.interval,
                        card.reps,
                        card.lapses,
                        card.flags & 0b111
                    ));
                    cards.push(CardHit {
                        card_id: id,
                        deck_id: card.deck_id,
                        deck_name,
                        state,
                        interval: card.interval,
                        reps: card.reps,
                        lapses: card.lapses,
                        flag: card.flags & 0b111,
                    });
                }
                if total > detailed.len() {
                    lines.push(format!("… {} more", total - detailed.len()));
                }
                Ok((SearchCardsOut { total, shown: detailed.len(), cards }, lines.join("\n")))
            },
        ),
        typed(
            "get_note",
            "Fetches one note: every field by name, tags, notetype, and card count.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, input: NoteIdIn, _phase: Phase, _tier: Tier| {
                let note = store.get_note(input.note_id)?;
                let nt = store.get_notetype(note.notetype_id)?;
                let fields = fields_of_note(store, &note)?;
                let card_ids = store.cards_of_note(input.note_id)?;
                let out = GetNoteOut {
                    note_id: note.id,
                    notetype_id: nt.id,
                    notetype_name: nt.name.clone(),
                    tags: note.tags.clone(),
                    fields,
                    card_ids: card_ids.clone(),
                };
                let mut lines = vec![format!(
                    "note {} | notetype '{}' | tags: {}",
                    out.note_id,
                    out.notetype_name,
                    if out.tags.is_empty() { "(none)".to_string() } else { out.tags.join(" ") }
                )];
                for f in &out.fields {
                    lines.push(format!("  {}: {}", f.name, f.value));
                }
                lines.push(format!(
                    "  cards: {}",
                    card_ids.iter().map(|c| c.to_string()).collect::<Vec<_>>().join(", ")
                ));
                Ok((out, lines.join("\n")))
            },
        ),
        typed(
            "get_card",
            "Fetches one card: scheduling state, deck, and its note's fields.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, input: CardIdIn, _phase: Phase, _tier: Tier| {
                let card = store.get_card(input.card_id)?;
                let note = store.get_note(card.note_id)?;
                let fields = fields_of_note(store, &note)?;
                let out = GetCardOut {
                    card_id: card.id,
                    note_id: card.note_id,
                    deck_id: card.deck_id,
                    state: card_state(&card).to_string(),
                    due: card.due,
                    interval: card.interval,
                    ease_factor: card.ease_factor,
                    reps: card.reps,
                    lapses: card.lapses,
                    flags: card.flags,
                    fields,
                };
                let mut lines = vec![format!(
                    "card {} | {} | deck {} | due:{} ivl:{} ease:{} reps:{} lapses:{}",
                    out.card_id, out.state, out.deck_id, out.due, out.interval, out.ease_factor, out.reps, out.lapses
                )];
                for f in &out.fields {
                    lines.push(format!("  {}: {}", f.name, f.value));
                }
                Ok((out, lines.join("\n")))
            },
        ),
    ]
}
