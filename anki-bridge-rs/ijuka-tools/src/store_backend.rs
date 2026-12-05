//! [`ColStore`] over the app's live `anki::backend::Backend`.
//!
//! `Backend::with_col` is `pub(crate)` inside the vendored `anki` crate, so
//! from outside it the only public route into the open collection is
//! `Backend::run_service_method(service, method, protobuf_bytes)`. This
//! backend is that route: each operation is one engine RPC. It exists so
//! the FFI tools service (service id 201 on `anki_run_method`) runs every
//! tool against the *same* collection object the app owns — one owner, no
//! second `Collection` handle on the SQLite file.
//!
//! The (service, method) number pairs below mirror
//! `Sources/AnkiProtoBridge/ServiceCatalog.swift` — the same numeric table
//! the existing aux methods in `anki-bridge-rs/src/lib.rs` already use.
//! Errors come back as encoded `BackendError` and are decoded into the
//! typed [`ToolError`] (kind kept, no string matching).

use anki::backend::Backend;
use anki_proto::{cards, collection, config, decks, generic, media, notes, notetypes, search, stats, tags};
use anki_proto::card_rendering::{rendered_template_node, RenderedTemplateNode};
use prost::Message;

use crate::error::{tool_error_from_backend_error_bytes, ToolError};
use crate::store::*;

// Backend service ids (ServiceCatalog.swift `ServiceID`).
// `pub(crate)` so the service_indices test can check them against the protos.
pub(crate) const COLLECTION: u32 = 3; // BackendCollectionService
pub(crate) const CARDS: u32 = 5;
pub(crate) const DECKS: u32 = 7;
pub(crate) const CONFIG: u32 = 9;
pub(crate) const CARD_RENDERING: u32 = 27;
pub(crate) const NOTES: u32 = 25;
pub(crate) const NOTETYPES: u32 = 23;
pub(crate) const SEARCH: u32 = 29;
pub(crate) const STATS: u32 = 43;
pub(crate) const MEDIA: u32 = 41;
pub(crate) const TAGS: u32 = 45;

// Method ids within each service (ServiceCatalog.swift method enums; the
// collection-service ones are shifted by the six backend-native methods).
pub(crate) const M_CREATE_BACKUP: u32 = 2;
pub(crate) const M_GET_UNDO_STATUS: u32 = 7;
pub(crate) const M_UNDO: u32 = 8;

pub(crate) const M_GET_CARD: u32 = 0;
pub(crate) const M_SET_FLAG: u32 = 4;

pub(crate) const M_NEW_DECK: u32 = 0;
pub(crate) const M_ADD_DECK: u32 = 1;
pub(crate) const M_DECK_TREE: u32 = 4;
pub(crate) const M_REMOVE_DECKS: u32 = 16;
pub(crate) const M_RENAME_DECK: u32 = 18;

pub(crate) const M_GET_CONFIG_JSON: u32 = 0;
pub(crate) const M_SET_CONFIG_JSON_NO_UNDO: u32 = 2;

pub(crate) const M_RENDER_EXISTING_CARD: u32 = 6;

pub(crate) const M_NEW_NOTE: u32 = 0;
pub(crate) const M_ADD_NOTE: u32 = 1;
pub(crate) const M_UPDATE_NOTES: u32 = 5;
pub(crate) const M_GET_NOTE: u32 = 6;
pub(crate) const M_REMOVE_NOTES: u32 = 7;
pub(crate) const M_CARDS_OF_NOTE: u32 = 12;

pub(crate) const M_GET_NOTETYPE: u32 = 6;
pub(crate) const M_GET_NOTETYPE_NAMES: u32 = 8;
pub(crate) const M_GET_NOTETYPE_ID_BY_NAME: u32 = 10;

pub(crate) const M_SEARCH_CARDS: u32 = 1;
pub(crate) const M_SEARCH_NOTES: u32 = 2;

pub(crate) const M_GRAPHS: u32 = 2;

pub(crate) const M_CHECK_MEDIA: u32 = 1;
pub(crate) const M_ADD_MEDIA_FILE: u32 = 2;
pub(crate) const M_TRASH_MEDIA_FILES: u32 = 4;
pub(crate) const M_EXTRACT_MEDIA_FILES: u32 = 8;
pub(crate) const M_GET_ABSOLUTE_MEDIA_PATH: u32 = 9;

pub(crate) const M_ADD_NOTE_TAGS: u32 = 7;
pub(crate) const M_REMOVE_NOTE_TAGS: u32 = 8;

pub struct BackendStore<'a> {
    pub backend: &'a Backend,
}

impl<'a> BackendStore<'a> {
    pub fn new(backend: &'a Backend) -> Self {
        BackendStore { backend }
    }
}

fn rpc<Req: Message, Resp: Message + Default>(
    backend: &Backend,
    service: u32,
    method: u32,
    req: &Req,
) -> Result<Resp, ToolError> {
    let bytes = backend
        .run_service_method(service, method, &req.encode_to_vec())
        .map_err(|err_bytes| tool_error_from_backend_error_bytes(&err_bytes))?;
    Resp::decode(&bytes[..]).map_err(|e| ToolError::Engine {
        code: "proto_error".into(),
        message: e.to_string(),
    })
}

pub(crate) fn read_optional(path: &std::path::Path) -> Result<Option<Vec<u8>>, ToolError> {
    match std::fs::read(path) {
        Ok(data) => Ok(Some(data)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(ToolError::Engine {
            code: "io_error".into(),
            message: format!("cannot read media file: {e}"),
        }),
    }
}

fn note_to_data(n: &notes::Note) -> NoteData {
    NoteData {
        id: n.id,
        guid: n.guid.clone(),
        notetype_id: n.notetype_id,
        mtime_secs: n.mtime_secs as i64,
        usn: n.usn,
        tags: n.tags.clone(),
        fields: n.fields.clone(),
    }
}

fn note_from_data(d: &NoteData) -> notes::Note {
    notes::Note {
        id: d.id,
        guid: d.guid.clone(),
        notetype_id: d.notetype_id,
        mtime_secs: d.mtime_secs as u32,
        usn: d.usn,
        tags: d.tags.clone(),
        fields: d.fields.clone(),
    }
}

fn notetype_to_data(nt: &notetypes::Notetype) -> NotetypeData {
    NotetypeData {
        id: nt.id,
        name: nt.name.clone(),
        fields: nt.fields.iter().map(|f| f.name.clone()).collect(),
        is_cloze: nt.config.as_ref().map(|c| c.kind).unwrap_or(0) == 1,
    }
}

fn tree_to_data(node: &decks::DeckTreeNode) -> DeckNodeData {
    DeckNodeData {
        deck_id: node.deck_id,
        name: node.name.clone(),
        new_count: node.new_count,
        learn_count: node.learn_count,
        review_count: node.review_count,
        children: node.children.iter().map(tree_to_data).collect(),
    }
}

fn flatten_render_nodes(nodes: &[RenderedTemplateNode]) -> String {
    nodes
        .iter()
        .map(|n| match &n.value {
            Some(rendered_template_node::Value::Text(t)) => t.clone(),
            Some(rendered_template_node::Value::Replacement(r)) => r.current_text.clone(),
            None => String::new(),
        })
        .collect()
}

impl ColStore for BackendStore<'_> {
    fn search_note_ids(&mut self, query: &str) -> Result<Vec<i64>, ToolError> {
        rpc::<_, search::SearchResponse>(
            self.backend,
            SEARCH,
            M_SEARCH_NOTES,
            &search::SearchRequest {
                search: query.to_string(),
                order: None,
            },
        )
        .map(|r| r.ids)
    }

    fn search_card_ids(&mut self, query: &str) -> Result<Vec<i64>, ToolError> {
        rpc::<_, search::SearchResponse>(
            self.backend,
            SEARCH,
            M_SEARCH_CARDS,
            &search::SearchRequest {
                search: query.to_string(),
                order: None,
            },
        )
        .map(|r| r.ids)
    }

    fn get_note(&mut self, nid: i64) -> Result<NoteData, ToolError> {
        rpc::<_, notes::Note>(self.backend, NOTES, M_GET_NOTE, &notes::NoteId { nid })
            .map(|n| note_to_data(&n))
    }

    fn get_card(&mut self, cid: i64) -> Result<CardData, ToolError> {
        rpc::<_, cards::Card>(self.backend, CARDS, M_GET_CARD, &cards::CardId { cid }).map(|p| {
            CardData {
                id: p.id,
                note_id: p.note_id,
                deck_id: p.deck_id,
                template_idx: p.template_idx as u32,
                queue: p.queue,
                ctype: p.ctype,
                due: p.due as i64,
                interval: p.interval,
                ease_factor: p.ease_factor as u32,
                reps: p.reps,
                lapses: p.lapses,
                flags: p.flags as u32,
            }
        })
    }

    fn cards_of_note(&mut self, nid: i64) -> Result<Vec<i64>, ToolError> {
        rpc::<_, cards::CardIds>(self.backend, NOTES, M_CARDS_OF_NOTE, &notes::NoteId { nid })
            .map(|r| r.cids)
    }

    fn get_notetype(&mut self, ntid: i64) -> Result<NotetypeData, ToolError> {
        rpc::<_, notetypes::Notetype>(
            self.backend,
            NOTETYPES,
            M_GET_NOTETYPE,
            &notetypes::NotetypeId { ntid },
        )
        .map(|nt| notetype_to_data(&nt))
    }

    fn all_notetypes(&mut self) -> Result<Vec<NotetypeData>, ToolError> {
        rpc::<_, notetypes::NotetypeNames>(
            self.backend,
            NOTETYPES,
            M_GET_NOTETYPE_NAMES,
            &generic::Empty::default(),
        )
        .map(|names| {
            // Names alone lack field lists; fetch each notetype. The catalog
            // is tiny (a handful of stock notetypes), so N RPCs is fine.
            names
                .entries
                .iter()
                .map(|e| e.id)
                .collect::<Vec<_>>()
        })
        .and_then(|ids| {
            ids.into_iter()
                .map(|id| self.get_notetype(id))
                .collect::<Result<Vec<_>, _>>()
        })
    }

    fn notetype_id_by_name(&mut self, name: &str) -> Result<Option<i64>, ToolError> {
        match rpc::<_, notetypes::NotetypeId>(
            self.backend,
            NOTETYPES,
            M_GET_NOTETYPE_ID_BY_NAME,
            &generic::String {
                val: name.to_string(),
            },
        ) {
            Ok(nt) => Ok(Some(nt.ntid)),
            Err(ToolError::NotFound) => {
                // Fall back to a case-insensitive scan of all notetypes
                // (the engine lookup is exact-match).
                let lower = name.to_lowercase();
                Ok(self
                    .all_notetypes()?
                    .into_iter()
                    .find(|nt| nt.name.to_lowercase() == lower)
                    .map(|nt| nt.id))
            }
            Err(e) => Err(e),
        }
    }

    fn deck_tree(&mut self) -> Result<DeckNodeData, ToolError> {
        rpc::<_, decks::DeckTreeNode>(
            self.backend,
            DECKS,
            M_DECK_TREE,
            &decks::DeckTreeRequest {
                now: anki::timestamp::TimestampSecs::now().0,
            },
        )
        .map(|tree| tree_to_data(&tree))
    }

    fn render_card(&mut self, cid: i64) -> Result<RenderData, ToolError> {
        // renderExistingCard reports a missing card as invalid_input; surface
        // the typed NotFound instead (matches the Collection backend).
        self.get_card(cid)?;
        rpc::<_, anki_proto::card_rendering::RenderCardResponse>(
            self.backend,
            CARD_RENDERING,
            M_RENDER_EXISTING_CARD,
            &anki_proto::card_rendering::RenderExistingCardRequest {
                card_id: cid,
                browser: false,
                partial_render: false,
            },
        )
        .map(|r| RenderData {
            question_html: flatten_render_nodes(&r.question_nodes),
            answer_html: flatten_render_nodes(&r.answer_nodes),
            css: r.css,
        })
    }

    fn graphs(&mut self, search: &str, days: u32) -> Result<GraphsData, ToolError> {
        rpc::<_, stats::GraphsResponse>(
            self.backend,
            STATS,
            M_GRAPHS,
            &stats::GraphsRequest {
                search: search.to_string(),
                days,
            },
        )
        .map(|resp| {
            let counts = resp.card_counts.and_then(|c| c.excluding_inactive);
            GraphsData {
                new_cards: counts.as_ref().map(|c| c.new_cards).unwrap_or(0),
                learn: counts.as_ref().map(|c| c.learn).unwrap_or(0),
                relearn: counts.as_ref().map(|c| c.relearn).unwrap_or(0),
                young: counts.as_ref().map(|c| c.young).unwrap_or(0),
                mature: counts.as_ref().map(|c| c.mature).unwrap_or(0),
                suspended: counts.as_ref().map(|c| c.suspended).unwrap_or(0),
                buried: counts.as_ref().map(|c| c.buried).unwrap_or(0),
                today_answers: resp.today.as_ref().map(|t| t.answer_count).unwrap_or(0),
                today_correct: resp.today.as_ref().map(|t| t.correct_count).unwrap_or(0),
                today_learn: resp.today.as_ref().map(|t| t.learn_count).unwrap_or(0),
                today_review: resp.today.as_ref().map(|t| t.review_count).unwrap_or(0),
                today_relearn: resp.today.as_ref().map(|t| t.relearn_count).unwrap_or(0),
                today_answer_millis: resp
                    .today
                    .as_ref()
                    .map(|t| t.answer_millis)
                    .unwrap_or(0),
                mature_passed_today: resp
                    .true_retention
                    .as_ref()
                    .and_then(|r| r.today.as_ref())
                    .map(|t| t.mature_passed)
                    .unwrap_or(0),
                mature_failed_today: resp
                    .true_retention
                    .as_ref()
                    .and_then(|r| r.today.as_ref())
                    .map(|t| t.mature_failed)
                    .unwrap_or(0),
                future_due_daily_load: resp
                    .future_due
                    .as_ref()
                    .map(|f| f.daily_load)
                    .unwrap_or(0),
                future_due_have_backlog: resp
                    .future_due
                    .as_ref()
                    .map(|f| f.have_backlog)
                    .unwrap_or(false),
                fsrs: resp.fsrs,
                rollover_hour: resp.rollover_hour,
            }
        })
    }

    fn get_config_json(&mut self, key: &str) -> Result<Option<serde_json::Value>, ToolError> {
        match rpc::<_, generic::Json>(
            self.backend,
            CONFIG,
            M_GET_CONFIG_JSON,
            &generic::String {
                val: key.to_string(),
            },
        ) {
            Ok(json) => serde_json::from_slice(&json.json)
                .map(Some)
                .map_err(|e| ToolError::Engine {
                    code: "json_error".into(),
                    message: e.to_string(),
                }),
            Err(ToolError::NotFound) => Ok(None),
            Err(e) => Err(e),
        }
    }

    fn check_media(&mut self) -> Result<MediaCheckData, ToolError> {
        rpc::<_, media::CheckMediaResponse>(
            self.backend,
            MEDIA,
            M_CHECK_MEDIA,
            &generic::Empty::default(),
        )
        .map(|r| MediaCheckData {
            missing: r.missing,
            unused: r.unused,
            have_trash: r.have_trash,
        })
    }

    fn media_refs(&mut self, html: &str) -> Result<Vec<String>, ToolError> {
        rpc::<_, generic::StringList>(
            self.backend,
            MEDIA,
            M_EXTRACT_MEDIA_FILES,
            &generic::String { val: html.to_string() },
        )
        .map(|l| l.vals)
    }

    fn read_media(&mut self, filename: &str) -> Result<Option<Vec<u8>>, ToolError> {
        let path = rpc::<_, generic::String>(
            self.backend,
            MEDIA,
            M_GET_ABSOLUTE_MEDIA_PATH,
            &generic::String { val: filename.to_string() },
        )?
        .val;
        read_optional(std::path::Path::new(&path))
    }

    fn status(&mut self) -> Result<StatusData, ToolError> {
        // Probe with a cheap collection op: if the backend has no open
        // collection the RPC fails with CollectionNotOpen.
        match rpc::<_, collection::UndoStatus>(
            self.backend,
            COLLECTION,
            M_GET_UNDO_STATUS,
            &generic::Empty::default(),
        ) {
            Ok(_) => Ok(StatusData {
                open: true,
                collection_path: None,
            }),
            Err(_) => Ok(StatusData {
                open: false,
                collection_path: None,
            }),
        }
    }

    fn new_note(&mut self, ntid: i64) -> Result<NoteData, ToolError> {
        rpc::<_, notes::Note>(
            self.backend,
            NOTES,
            M_NEW_NOTE,
            &notetypes::NotetypeId { ntid },
        )
        .map(|n| note_to_data(&n))
    }

    fn add_note(&mut self, note: &mut NoteData, deck_id: i64) -> Result<i64, ToolError> {
        let resp: notes::AddNoteResponse = rpc(
            self.backend,
            NOTES,
            M_ADD_NOTE,
            &notes::AddNoteRequest {
                note: Some(note_from_data(note)),
                deck_id,
            },
        )?;
        note.id = resp.note_id;
        Ok(resp.note_id)
    }

    fn update_note(&mut self, note: &NoteData) -> Result<(), ToolError> {
        rpc::<_, collection::OpChanges>(
            self.backend,
            NOTES,
            M_UPDATE_NOTES,
            &notes::UpdateNotesRequest {
                notes: vec![note_from_data(note)],
                skip_undo_entry: false,
            },
        )
        .map(|_| ())
    }

    fn remove_notes(&mut self, nids: &[i64]) -> Result<usize, ToolError> {
        rpc::<_, collection::OpChangesWithCount>(
            self.backend,
            NOTES,
            M_REMOVE_NOTES,
            &notes::RemoveNotesRequest {
                note_ids: nids.to_vec(),
                card_ids: vec![],
            },
        )
        .map(|r| r.count as usize)
    }

    fn add_tags_to_notes(&mut self, nids: &[i64], tags: &str) -> Result<usize, ToolError> {
        rpc::<_, collection::OpChangesWithCount>(
            self.backend,
            TAGS,
            M_ADD_NOTE_TAGS,
            &tags::NoteIdsAndTagsRequest {
                note_ids: nids.to_vec(),
                tags: tags.to_string(),
            },
        )
        .map(|r| r.count as usize)
    }

    fn remove_tags_from_notes(&mut self, nids: &[i64], tags: &str) -> Result<usize, ToolError> {
        rpc::<_, collection::OpChangesWithCount>(
            self.backend,
            TAGS,
            M_REMOVE_NOTE_TAGS,
            &tags::NoteIdsAndTagsRequest {
                note_ids: nids.to_vec(),
                tags: tags.to_string(),
            },
        )
        .map(|r| r.count as usize)
    }

    fn set_card_flags(&mut self, cids: &[i64], flag: u32) -> Result<usize, ToolError> {
        rpc::<_, collection::OpChangesWithCount>(
            self.backend,
            CARDS,
            M_SET_FLAG,
            &cards::SetFlagRequest {
                card_ids: cids.to_vec(),
                flag,
            },
        )
        .map(|r| r.count as usize)
    }

    fn create_deck(&mut self, name: &str) -> Result<i64, ToolError> {
        let mut deck: decks::Deck = rpc(
            self.backend,
            DECKS,
            M_NEW_DECK,
            &generic::Empty::default(),
        )?;
        deck.name = name.to_string();
        rpc::<_, collection::OpChangesWithId>(self.backend, DECKS, M_ADD_DECK, &deck).map(|r| r.id)
    }

    fn rename_deck(&mut self, did: i64, new_name: &str) -> Result<(), ToolError> {
        rpc::<_, collection::OpChanges>(
            self.backend,
            DECKS,
            M_RENAME_DECK,
            &decks::RenameDeckRequest {
                deck_id: did,
                new_name: new_name.to_string(),
            },
        )
        .map(|_| ())
    }

    fn delete_deck(&mut self, did: i64) -> Result<usize, ToolError> {
        rpc::<_, collection::OpChangesWithCount>(
            self.backend,
            DECKS,
            M_REMOVE_DECKS,
            &decks::DeckIds { dids: vec![did] },
        )
        .map(|r| r.count as usize)
    }

    fn set_config_json(&mut self, key: &str, value: &serde_json::Value) -> Result<(), ToolError> {
        let value_json = serde_json::to_vec(value).map_err(|e| ToolError::Engine {
            code: "json_error".into(),
            message: e.to_string(),
        })?;
        rpc::<_, generic::Empty>(
            self.backend,
            CONFIG,
            M_SET_CONFIG_JSON_NO_UNDO,
            &config::SetConfigJsonRequest {
                key: key.to_string(),
                value_json,
                undoable: false,
            },
        )
        .map(|_| ())
    }

    fn add_media(&mut self, desired_name: &str, data: &[u8]) -> Result<String, ToolError> {
        rpc::<_, generic::String>(
            self.backend,
            MEDIA,
            M_ADD_MEDIA_FILE,
            &media::AddMediaFileRequest {
                desired_name: desired_name.to_string(),
                data: data.to_vec(),
            },
        )
        .map(|s| s.val)
    }

    fn trash_media(&mut self, filenames: &[String]) -> Result<(), ToolError> {
        rpc::<_, generic::Empty>(
            self.backend,
            MEDIA,
            M_TRASH_MEDIA_FILES,
            &media::TrashMediaFilesRequest {
                fnames: filenames.to_vec(),
            },
        )
        .map(|_| ())
    }

    fn undo_status(&mut self) -> Result<Option<String>, ToolError> {
        rpc::<_, collection::UndoStatus>(
            self.backend,
            COLLECTION,
            M_GET_UNDO_STATUS,
            &generic::Empty::default(),
        )
        .map(|s| if s.undo.is_empty() { None } else { Some(s.undo) })
    }

    fn undo(&mut self) -> Result<String, ToolError> {
        rpc::<_, collection::OpChangesAfterUndo>(
            self.backend,
            COLLECTION,
            M_UNDO,
            &generic::Empty::default(),
        )
        .map(|r| r.operation)
    }

    fn snapshot(&mut self, backup_dir: Option<&str>) -> Result<String, ToolError> {
        match backup_dir {
            Some(dir) => {
                let created: generic::Bool = rpc(
                    self.backend,
                    COLLECTION,
                    M_CREATE_BACKUP,
                    &collection::CreateBackupRequest {
                        backup_folder: dir.to_string(),
                        force: true,
                        wait_for_completion: true,
                    },
                )?;
                Ok(if created.val {
                    format!("backup in {dir}")
                } else {
                    "undo-checkpoint (rslib undo entry for this operation)".to_string()
                })
            }
            None => Ok("undo-checkpoint (rslib undo entry for this operation)".to_string()),
        }
    }
}
