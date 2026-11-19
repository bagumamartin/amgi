//! Note mutation tools (ported from `Tools/NoteTools.swift`) — the heart of
//! "agent, fix my cards". All note writes carry the note id in their args, so
//! the core's plan-token stale-note protection watches them automatically.

use std::collections::HashMap;

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::core::{typed, Effect, Phase, Tier, ToolEntry};
use crate::error::ToolError;
use crate::store::{ColStore, NoteData};
use crate::tools::common::resolve_deck;
use crate::tools::decks::EmptyIn;

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct NotetypeOut {
    pub id: i64,
    pub name: String,
    pub is_cloze: bool,
    pub fields: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct NotetypesListOut {
    pub notetypes: Vec<NotetypeOut>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AddNoteIn {
    /// Notetype name.
    pub notetype: String,
    /// Full deck name.
    pub deck: String,
    /// Field name → content.
    pub fields: HashMap<String, String>,
    /// Optional tags.
    pub tags: Option<Vec<String>>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct AddNoteOut {
    /// Null in the plan phase, set on commit.
    pub note_id: Option<i64>,
    pub deck_id: i64,
    pub deck_name: String,
    pub notetype: String,
    pub fields_set: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct UpdateNoteFieldsIn {
    pub note_id: i64,
    /// Subset of field names → new content.
    pub fields: HashMap<String, String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct UpdateNoteFieldsOut {
    pub note_id: i64,
    pub changed_fields: Vec<String>,
    /// Note mtime after the update; null in the plan phase.
    pub mtime_secs: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct UpdateNoteTagsIn {
    pub note_id: i64,
    /// Complete replacement tag list.
    pub tags: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct UpdateNoteTagsOut {
    pub note_id: i64,
    pub tags: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NoteIdsTagsIn {
    pub note_ids: Vec<i64>,
    pub tags: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct TagsOut {
    pub note_ids: Vec<i64>,
    pub tags: Vec<String>,
    /// Notes touched; null in the plan phase.
    pub notes_updated: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetCardFlagsIn {
    pub card_ids: Vec<i64>,
    /// 0–7 (0 clears).
    pub flag: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct SetCardFlagsOut {
    pub card_ids: Vec<i64>,
    pub flag: i64,
    pub cards_updated: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeleteNotesIn {
    pub note_ids: Vec<i64>,
    /// Must be true.
    pub confirm: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct DeleteNotesOut {
    /// Notes deleted (commit phase); empty in the plan phase.
    pub deleted: Vec<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct UndoLastActionOut {
    pub undone: bool,
    /// Label of the undone operation.
    pub label: Option<String>,
}

/// Apply a field patch to a note, mirroring the Swift validation exactly:
/// unknown field names and all-empty patches are invalid input.
fn apply_field_patch(
    store: &mut dyn ColStore,
    note: &mut NoteData,
    patch: &HashMap<String, String>,
) -> Result<Vec<String>, ToolError> {
    let nt = store.get_notetype(note.notetype_id)?;
    let mut changed = Vec::new();
    for (idx, name) in nt.fields.iter().enumerate() {
        if let Some(value) = patch.get(name) {
            if let Some(slot) = note.fields.get_mut(idx) {
                *slot = value.clone();
            }
            changed.push(name.clone());
        }
    }
    let unknown: Vec<&String> = patch
        .keys()
        .filter(|k| !nt.fields.iter().any(|f| f == *k))
        .collect();
    if !unknown.is_empty() {
        let mut names: Vec<&str> = unknown.iter().map(|s| s.as_str()).collect();
        names.sort_unstable();
        return Err(ToolError::invalid(
            "fields",
            format!(
                "unknown field(s) for '{}': {}",
                nt.name,
                names.join(", ")
            ),
        ));
    }
    if changed.is_empty() {
        return Err(ToolError::invalid(
            "fields",
            "none of the provided keys matched this notetype's fields",
        ));
    }
    Ok(changed)
}

pub fn note_tools() -> Vec<ToolEntry> {
    vec![
        typed(
            "notetypes_list",
            "Lists every notetype with exact field names and whether it is cloze. Always call before add_note; never invent a notetype or field name.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, _in: EmptyIn, _phase: Phase, _tier: Tier| {
                let nts = store.all_notetypes()?;
                let mut lines = Vec::new();
                let out = NotetypesListOut {
                    notetypes: nts
                        .iter()
                        .map(|nt| {
                            let kind = if nt.is_cloze { " [cloze]" } else { "" };
                            lines.push(format!(
                                "- '{}'{kind} fields: {}",
                                nt.name,
                                nt.fields.join(", ")
                            ));
                            NotetypeOut {
                                id: nt.id,
                                name: nt.name.clone(),
                                is_cloze: nt.is_cloze,
                                fields: nt.fields.clone(),
                            }
                        })
                        .collect(),
                };
                let text = if lines.is_empty() {
                    "(no notetypes)".to_string()
                } else {
                    lines.join("\n")
                };
                Ok((out, text))
            },
        ),
        typed(
            "add_note",
            "Adds one note, which may generate one or more scheduled cards. Inspect notetypes_list and representative target-deck notes first; preserve the user's style and write a focused active-retrieval prompt. Field names must match exactly. Prefer plain text/minimal semantic HTML; reference uploaded media as <img src=\"name.jpg\"> or [sound:name.mp3].",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: AddNoteIn, phase: Phase, _tier: Tier| {
                let ntid = store
                    .notetype_id_by_name(&input.notetype)?
                    .ok_or(ToolError::NotFound)?;
                let nt = store.get_notetype(ntid)?;
                let mut note = store.new_note(ntid)?;
                let changed = apply_field_patch(store, &mut note, &input.fields)?;
                if note.fields.iter().all(|f| f.is_empty()) {
                    return Err(ToolError::invalid(
                        "fields",
                        format!(
                            "no content provided; expected field(s): {}",
                            nt.fields.join(", ")
                        ),
                    ));
                }
                note.tags = input.tags.clone().unwrap_or_default();
                let deck = resolve_deck(store, &input.deck)?;
                match phase {
                    Phase::Plan => Ok((
                        AddNoteOut {
                            note_id: None,
                            deck_id: deck.deck_id,
                            deck_name: deck.name.clone(),
                            notetype: nt.name.clone(),
                            fields_set: changed.clone(),
                        },
                        format!(
                            "will add note to '{}' with notetype '{}' — fields: {}",
                            deck.name,
                            nt.name,
                            changed.join(", ")
                        ),
                    )),
                    Phase::Commit => {
                        let note_id = store.add_note(&mut note, deck.deck_id)?;
                        Ok((
                            AddNoteOut {
                                note_id: Some(note_id),
                                deck_id: deck.deck_id,
                                deck_name: deck.name.clone(),
                                notetype: nt.name.clone(),
                                fields_set: changed.clone(),
                            },
                            format!(
                                "added note {note_id} to '{}' ({} field(s) set)",
                                deck.name,
                                changed.len()
                            ),
                        ))
                    }
                }
            },
        ),
        typed(
            "update_note_fields",
            "Partially updates a note's fields — only the keys you provide are changed. Always fetch first with get_note, preserve unrelated content and formatting, and use render_card when presentation may change. The write is planned against the note's current mtime; commit fails with a conflict if the note changed since the plan.",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: UpdateNoteFieldsIn, phase: Phase, _tier: Tier| {
                let mut note = store.get_note(input.note_id)?;
                let changed = apply_field_patch(store, &mut note, &input.fields)?;
                match phase {
                    Phase::Plan => Ok((
                        UpdateNoteFieldsOut {
                            note_id: note.id,
                            changed_fields: changed.clone(),
                            mtime_secs: None,
                        },
                        format!(
                            "will update {} field(s) on note {}: {}",
                            changed.len(),
                            note.id,
                            changed.join(", ")
                        ),
                    )),
                    Phase::Commit => {
                        store.update_note(&note)?;
                        let after = store.get_note(note.id)?;
                        Ok((
                            UpdateNoteFieldsOut {
                                note_id: note.id,
                                changed_fields: changed.clone(),
                                mtime_secs: Some(after.mtime_secs),
                            },
                            format!("updated {} field(s) on note {}", changed.len(), note.id),
                        ))
                    }
                }
            },
        ),
        typed(
            "update_note_tags",
            "Replaces the full tag list of a note (empty array clears tags). Planned against the note's current mtime; commit conflicts if the note changed since the plan.",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: UpdateNoteTagsIn, phase: Phase, _tier: Tier| {
                let mut note = store.get_note(input.note_id)?;
                note.tags = input.tags.clone();
                match phase {
                    Phase::Plan => Ok((
                        UpdateNoteTagsOut {
                            note_id: note.id,
                            tags: input.tags.clone(),
                        },
                        if input.tags.is_empty() {
                            format!("will clear tags on note {}", note.id)
                        } else {
                            format!("will set tags [{}] on note {}", input.tags.join(" "), note.id)
                        },
                    )),
                    Phase::Commit => {
                        store.update_note(&note)?;
                        Ok((
                            UpdateNoteTagsOut {
                                note_id: note.id,
                                tags: input.tags.clone(),
                            },
                            if input.tags.is_empty() {
                                format!("cleared tags on note {}", note.id)
                            } else {
                                format!("set tags [{}] on note {}", input.tags.join(" "), note.id)
                            },
                        ))
                    }
                }
            },
        ),
        typed(
            "add_tags",
            "Adds tags to multiple notes at once (bulk leech triage etc.).",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: NoteIdsTagsIn, phase: Phase, _tier: Tier| {
                if input.tags.is_empty() {
                    return Err(ToolError::invalid("tags", "must be non-empty"));
                }
                if input.note_ids.is_empty() {
                    return Err(ToolError::invalid("note_ids", "must be non-empty"));
                }
                let tags = input.tags.join(" ");
                match phase {
                    Phase::Plan => Ok((
                        TagsOut {
                            note_ids: input.note_ids.clone(),
                            tags: input.tags.clone(),
                            notes_updated: None,
                        },
                        format!("will add [{tags}] to {} note(s)", input.note_ids.len()),
                    )),
                    Phase::Commit => {
                        let n = store.add_tags_to_notes(&input.note_ids, &tags)? as u32;
                        Ok((
                            TagsOut {
                                note_ids: input.note_ids.clone(),
                                tags: input.tags.clone(),
                                notes_updated: Some(n),
                            },
                            format!("added [{tags}] to {} note(s)", input.note_ids.len()),
                        ))
                    }
                }
            },
        ),
        typed(
            "remove_tags",
            "Removes tags from multiple notes.",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: NoteIdsTagsIn, phase: Phase, _tier: Tier| {
                if input.tags.is_empty() {
                    return Err(ToolError::invalid("tags", "must be non-empty"));
                }
                if input.note_ids.is_empty() {
                    return Err(ToolError::invalid("note_ids", "must be non-empty"));
                }
                let tags = input.tags.join(" ");
                match phase {
                    Phase::Plan => Ok((
                        TagsOut {
                            note_ids: input.note_ids.clone(),
                            tags: input.tags.clone(),
                            notes_updated: None,
                        },
                        format!("will remove [{tags}] from {} note(s)", input.note_ids.len()),
                    )),
                    Phase::Commit => {
                        let n = store.remove_tags_from_notes(&input.note_ids, &tags)? as u32;
                        Ok((
                            TagsOut {
                                note_ids: input.note_ids.clone(),
                                tags: input.tags.clone(),
                                notes_updated: Some(n),
                            },
                            format!("removed [{tags}] from {} note(s)", input.note_ids.len()),
                        ))
                    }
                }
            },
        ),
        typed(
            "set_card_flags",
            "Sets Anki's colored flags on cards (0=none … 7). Flag 3 is the conventional marker Anki applies to leeches.",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: SetCardFlagsIn, phase: Phase, _tier: Tier| {
                if !(0..=7).contains(&input.flag) {
                    return Err(ToolError::invalid("flag", "must be 0–7"));
                }
                if input.card_ids.is_empty() {
                    return Err(ToolError::invalid("card_ids", "must be non-empty"));
                }
                match phase {
                    Phase::Plan => Ok((
                        SetCardFlagsOut {
                            card_ids: input.card_ids.clone(),
                            flag: input.flag,
                            cards_updated: None,
                        },
                        format!("will set flag {} on {} card(s)", input.flag, input.card_ids.len()),
                    )),
                    Phase::Commit => {
                        let n = store.set_card_flags(&input.card_ids, input.flag as u32)? as u32;
                        Ok((
                            SetCardFlagsOut {
                                card_ids: input.card_ids.clone(),
                                flag: input.flag,
                                cards_updated: Some(n),
                            },
                            format!("set flag {} on {} card(s)", input.flag, input.card_ids.len()),
                        ))
                    }
                }
            },
        ),
        typed(
            "delete_notes",
            "Deletes notes and their cards. Destructive; requires confirm=true and the full tier. A snapshot/undo checkpoint is taken first.",
            Effect::Destructive,
            true,
            |store: &mut dyn ColStore, input: DeleteNotesIn, phase: Phase, _tier: Tier| {
                if !input.confirm {
                    return Err(ToolError::invalid(
                        "confirm",
                        "must be true — this permanently deletes the notes",
                    ));
                }
                if input.note_ids.is_empty() {
                    return Ok((
                        DeleteNotesOut { deleted: vec![] },
                        "nothing to delete".to_string(),
                    ));
                }
                // Mirror the Swift per-id removeNote: a missing id is NotFound.
                for &nid in &input.note_ids {
                    store.get_note(nid)?;
                }
                match phase {
                    Phase::Plan => Ok((
                        DeleteNotesOut { deleted: vec![] },
                        format!(
                            "will permanently delete {} note(s) and their cards: {} — destructive, snapshot taken on commit",
                            input.note_ids.len(),
                            input.note_ids.iter().map(|i| i.to_string()).collect::<Vec<_>>().join(", ")
                        ),
                    )),
                    Phase::Commit => {
                        let removed = store.remove_notes(&input.note_ids)?;
                        Ok((
                            DeleteNotesOut {
                                deleted: input.note_ids.clone(),
                            },
                            format!(
                                "deleted {removed} note(s): {}",
                                input.note_ids.iter().map(|i| i.to_string()).collect::<Vec<_>>().join(", ")
                            ),
                        ))
                    }
                }
            },
        ),
        // Device-only: the undo stack is per-process state of whichever
        // process owns the collection. On the device that is the app, so
        // this undoes the app's session actions (the Swift tool's purpose).
        // A server could only ever undo its own ops, which the review
        // marks as device-only semantics.
        typed(
            "undo_last_action",
            "Undoes the most recent undoable collection action (notes/deck ops). Safety net after an agent edit that went wrong. History lives in memory: it covers actions since Ijuka last started, so a restart empties it. On device this covers the app's own session; a server replica can only undo its own writes.",
            Effect::Write,
            false,
            |store: &mut dyn ColStore, _in: EmptyIn, phase: Phase, _tier: Tier| {
                match phase {
                    Phase::Plan => Ok((
                        UndoLastActionOut {
                            undone: false,
                            label: store.undo_status()?,
                        },
                        match store.undo_status()? {
                            Some(label) => format!("will undo last action: {label}"),
                            None => "nothing to undo (history covers only actions since Ijuka last started; fix a note with update_note_fields or remove it with delete_notes)".to_string(),
                        },
                    )),
                    Phase::Commit => match store.undo_status()? {
                        Some(_) => {
                            let label = store.undo()?;
                            Ok((
                                UndoLastActionOut {
                                    undone: true,
                                    label: Some(label.clone()),
                                },
                                format!("undone: {label}"),
                            ))
                        }
                        None => Ok((
                            UndoLastActionOut {
                                undone: false,
                                label: None,
                            },
                            "nothing to undo (history covers only actions since Ijuka last started; fix a note with update_note_fields or remove it with delete_notes)".to_string(),
                        )),
                    },
                }
            },
        ),
    ]
}
