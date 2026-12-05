//! [`ColStore`] over a directly-held rslib `Collection`.
//!
//! This is the "direct rslib API" backend: every operation maps to a public
//! `Collection`/storage/domain method, no protobuf byte round-trips. It is
//! what the fixture tests and the future ijuka-server use.

use std::path::PathBuf;

use anki::card::CardId;
use anki::collection::Collection;
use anki::decks::{Deck, DeckId, NativeDeckName};
use anki::notes::{Note, NoteId};
use anki::notetype::{NotetypeId, NotetypeKind};
use anki::search::SortMode;
use anki::services::{CollectionService, ConfigService, MediaService, StatsService};
use anki::template::RenderedNode;
use anki::timestamp::TimestampSecs;
use anki_proto::decks::DeckTreeNode;
use anki_proto::{generic, stats};

use crate::error::ToolError;
use crate::store::*;

pub struct CollectionStore<'a> {
    pub col: &'a mut Collection,
    /// Path of the collection file, when known (used for backups and the
    /// collection_status report).
    pub col_path: Option<PathBuf>,
}

impl<'a> CollectionStore<'a> {
    pub fn new(col: &'a mut Collection, col_path: Option<PathBuf>) -> Self {
        CollectionStore { col, col_path }
    }

    fn map_err(&self, err: anki::error::AnkiError) -> ToolError {
        ToolError::from_anki(err, self.col.tr())
    }
}

fn note_to_data(note: &Note) -> NoteData {
    NoteData {
        id: note.id.0,
        guid: note.guid.clone(),
        notetype_id: note.notetype_id.0,
        mtime_secs: note.mtime.0,
        usn: note.usn.0,
        tags: note.tags.clone(),
        fields: note.fields().clone(),
    }
}

fn note_from_data(data: &NoteData) -> Note {
    anki_proto::notes::Note {
        id: data.id,
        guid: data.guid.clone(),
        notetype_id: data.notetype_id,
        mtime_secs: data.mtime_secs as u32,
        usn: data.usn,
        tags: data.tags.clone(),
        fields: data.fields.clone(),
    }
    .into()
}

fn notetype_to_data(nt: &anki::notetype::Notetype) -> NotetypeData {
    NotetypeData {
        id: nt.id.0,
        name: nt.name.clone(),
        fields: nt.fields.iter().map(|f| f.name.clone()).collect(),
        is_cloze: nt.config.kind() == NotetypeKind::Cloze,
    }
}

fn tree_to_data(node: &DeckTreeNode) -> DeckNodeData {
    DeckNodeData {
        deck_id: node.deck_id,
        name: node.name.clone(),
        new_count: node.new_count,
        learn_count: node.learn_count,
        review_count: node.review_count,
        children: node.children.iter().map(tree_to_data).collect(),
    }
}

fn flatten_nodes(nodes: &[RenderedNode]) -> String {
    // Mirrors AnkiProtoBridge's joinRenderedNodes.
    nodes
        .iter()
        .map(|n| match n {
            RenderedNode::Text { text } => text.clone(),
            RenderedNode::Replacement { current_text, .. } => current_text.clone(),
        })
        .collect()
}

impl ColStore for CollectionStore<'_> {
    fn search_note_ids(&mut self, query: &str) -> Result<Vec<i64>, ToolError> {
        self.col
            .search_notes_unordered(query)
            .map(|ids| ids.into_iter().map(|id| id.0).collect())
            .map_err(|e| self.map_err(e))
    }

    fn search_card_ids(&mut self, query: &str) -> Result<Vec<i64>, ToolError> {
        self.col
            .search_cards(query, SortMode::NoOrder)
            .map(|ids| ids.into_iter().map(|id| id.0).collect())
            .map_err(|e| self.map_err(e))
    }

    fn get_note(&mut self, nid: i64) -> Result<NoteData, ToolError> {
        self.col
            .storage
            .get_note(NoteId(nid))
            .map_err(|e| self.map_err(e))?
            .map(|n| note_to_data(&n))
            .ok_or(ToolError::NotFound)
    }

    fn get_card(&mut self, cid: i64) -> Result<CardData, ToolError> {
        let card = self
            .col
            .storage
            .get_card(CardId(cid))
            .map_err(|e| self.map_err(e))?
            .ok_or(ToolError::NotFound)?;
        let p: anki_proto::cards::Card = card.into();
        Ok(CardData {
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
        })
    }

    fn cards_of_note(&mut self, nid: i64) -> Result<Vec<i64>, ToolError> {
        self.col
            .storage
            .all_card_ids_of_note_in_template_order(NoteId(nid))
            .map(|ids| ids.into_iter().map(|id| id.0).collect())
            .map_err(|e| self.map_err(e))
    }

    fn get_notetype(&mut self, ntid: i64) -> Result<NotetypeData, ToolError> {
        self.col
            .get_notetype(NotetypeId(ntid))
            .map_err(|e| self.map_err(e))?
            .map(|nt| notetype_to_data(&nt))
            .ok_or(ToolError::NotFound)
    }

    fn all_notetypes(&mut self) -> Result<Vec<NotetypeData>, ToolError> {
        self.col
            .get_all_notetypes()
            .map(|nts| nts.iter().map(|nt| notetype_to_data(nt)).collect())
            .map_err(|e| self.map_err(e))
    }

    fn notetype_id_by_name(&mut self, name: &str) -> Result<Option<i64>, ToolError> {
        let lower = name.to_lowercase();
        Ok(self
            .all_notetypes()?
            .into_iter()
            .find(|nt| nt.name.to_lowercase() == lower)
            .map(|nt| nt.id))
    }

    fn deck_tree(&mut self) -> Result<DeckNodeData, ToolError> {
        self.col
            .deck_tree(Some(TimestampSecs::now()))
            .map(|tree| tree_to_data(&tree))
            .map_err(|e| self.map_err(e))
    }

    fn render_card(&mut self, cid: i64) -> Result<RenderData, ToolError> {
        // render_existing_card reports a missing card as InvalidInput
        // ("no such card"); surface the typed NotFound instead.
        if self
            .col
            .storage
            .get_card(CardId(cid))
            .map_err(|e| self.map_err(e))?
            .is_none()
        {
            return Err(ToolError::NotFound);
        }
        self.col
            .render_existing_card(CardId(cid), false, false)
            .map(|out| RenderData {
                question_html: flatten_nodes(&out.qnodes),
                answer_html: flatten_nodes(&out.anodes),
                css: out.css,
            })
            .map_err(|e| self.map_err(e))
    }

    fn graphs(&mut self, search: &str, days: u32) -> Result<GraphsData, ToolError> {
        let resp = self
            .col
            .graphs(stats::GraphsRequest {
                search: search.to_string(),
                days,
            })
            .map_err(|e| self.map_err(e))?;
        let counts = resp.card_counts.and_then(|c| c.excluding_inactive);
        Ok(GraphsData {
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
            today_answer_millis: resp.today.as_ref().map(|t| t.answer_millis).unwrap_or(0),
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
        })
    }

    fn get_config_json(&mut self, key: &str) -> Result<Option<serde_json::Value>, ToolError> {
        let res = self.col.get_config_json(generic::String {
            val: key.to_string(),
        });
        match res {
            Ok(json) => Ok(Some(serde_json::from_slice(&json.json).map_err(|e| {
                ToolError::Engine {
                    code: "json_error".into(),
                    message: e.to_string(),
                }
            })?)),
            Err(anki::error::AnkiError::NotFound { .. }) => Ok(None),
            Err(e) => Err(self.map_err(e)),
        }
    }

    fn check_media(&mut self) -> Result<MediaCheckData, ToolError> {
        // Clone the i18n handle first: the MediaChecker borrows self.col, so
        // the error-mapping closures cannot also borrow self.
        let tr = self.col.tr().clone();
        let out = self
            .col
            .media_checker()
            .map_err(|e| ToolError::from_anki(e, &tr))?
            .check()
            .map_err(|e| ToolError::from_anki(e, &tr))?;
        Ok(MediaCheckData {
            missing: out.missing,
            unused: out.unused,
            have_trash: out.trash_count > 0,
        })
    }

    fn media_refs(&mut self, html: &str) -> Result<Vec<String>, ToolError> {
        self.col
            .extract_media_files(generic::String { val: html.to_string() })
            .map(|l| l.vals)
            .map_err(|e| self.map_err(e))
    }

    fn read_media(&mut self, filename: &str) -> Result<Option<Vec<u8>>, ToolError> {
        let path = self
            .col
            .get_absolute_media_path(generic::String { val: filename.to_string() })
            .map_err(|e| self.map_err(e))?
            .val;
        crate::store_backend::read_optional(std::path::Path::new(&path))
    }

    fn status(&mut self) -> Result<StatusData, ToolError> {
        Ok(StatusData {
            open: true,
            collection_path: self
                .col_path
                .as_ref()
                .map(|p| p.display().to_string()),
        })
    }

    fn new_note(&mut self, ntid: i64) -> Result<NoteData, ToolError> {
        let nt = self
            .col
            .get_notetype(NotetypeId(ntid))
            .map_err(|e| self.map_err(e))?
            .ok_or(ToolError::NotFound)?;
        Ok(note_to_data(&nt.new_note()))
    }

    fn add_note(&mut self, note: &mut NoteData, deck_id: i64) -> Result<i64, ToolError> {
        let mut domain = note_from_data(note);
        self.col
            .add_note(&mut domain, DeckId(deck_id))
            .map_err(|e| self.map_err(e))?;
        note.id = domain.id.0;
        note.mtime_secs = domain.mtime.0;
        Ok(domain.id.0)
    }

    fn update_note(&mut self, note: &NoteData) -> Result<(), ToolError> {
        let mut domain = note_from_data(note);
        self.col
            .update_note(&mut domain)
            .map_err(|e| self.map_err(e))?;
        Ok(())
    }

    fn remove_notes(&mut self, nids: &[i64]) -> Result<usize, ToolError> {
        let ids: Vec<NoteId> = nids.iter().map(|&n| NoteId(n)).collect();
        self.col
            .remove_notes(&ids)
            .map(|out| out.output)
            .map_err(|e| self.map_err(e))
    }

    fn add_tags_to_notes(&mut self, nids: &[i64], tags: &str) -> Result<usize, ToolError> {
        let ids: Vec<NoteId> = nids.iter().map(|&n| NoteId(n)).collect();
        self.col
            .add_tags_to_notes(&ids, tags)
            .map(|out| out.output)
            .map_err(|e| self.map_err(e))
    }

    fn remove_tags_from_notes(&mut self, nids: &[i64], tags: &str) -> Result<usize, ToolError> {
        let ids: Vec<NoteId> = nids.iter().map(|&n| NoteId(n)).collect();
        self.col
            .remove_tags_from_notes(&ids, tags)
            .map(|out| out.output)
            .map_err(|e| self.map_err(e))
    }

    fn set_card_flags(&mut self, cids: &[i64], flag: u32) -> Result<usize, ToolError> {
        let ids: Vec<CardId> = cids.iter().map(|&c| CardId(c)).collect();
        self.col
            .set_card_flag(&ids, flag)
            .map(|out| out.output)
            .map_err(|e| self.map_err(e))
    }

    fn create_deck(&mut self, name: &str) -> Result<i64, ToolError> {
        let mut deck = Deck::new_normal();
        deck.name = NativeDeckName::from_human_name(name);
        self.col.add_deck(&mut deck).map_err(|e| self.map_err(e))?;
        Ok(deck.id.0)
    }

    fn rename_deck(&mut self, did: i64, new_name: &str) -> Result<(), ToolError> {
        self.col
            .rename_deck(DeckId(did), new_name)
            .map_err(|e| self.map_err(e))?;
        Ok(())
    }

    fn delete_deck(&mut self, did: i64) -> Result<usize, ToolError> {
        self.col
            .remove_decks_and_child_decks(&[DeckId(did)])
            .map(|out| out.output)
            .map_err(|e| self.map_err(e))
    }

    fn set_config_json(&mut self, key: &str, value: &serde_json::Value) -> Result<(), ToolError> {
        self.col
            .set_config_json(key, value, false)
            .map_err(|e| self.map_err(e))?;
        Ok(())
    }

    fn add_media(&mut self, desired_name: &str, data: &[u8]) -> Result<String, ToolError> {
        self.col
            .media()
            .map_err(|e| self.map_err(e))?
            .add_file(desired_name, data)
            .map(|name| name.into_owned())
            .map_err(|e| self.map_err(e))
    }

    fn trash_media(&mut self, filenames: &[String]) -> Result<(), ToolError> {
        self.col
            .trash_media_files(anki_proto::media::TrashMediaFilesRequest {
                fnames: filenames.to_vec(),
            })
            .map_err(|e| self.map_err(e))
    }

    fn undo_status(&mut self) -> Result<Option<String>, ToolError> {
        let status = self.col.get_undo_status().map_err(|e| self.map_err(e))?;
        Ok(if status.undo.is_empty() {
            None
        } else {
            Some(status.undo)
        })
    }

    fn undo(&mut self) -> Result<String, ToolError> {
        let out = self.col.undo().map_err(|e| self.map_err(e))?;
        Ok(format!("{:?}", out.output.undone_op))
    }

    fn snapshot(&mut self, backup_dir: Option<&str>) -> Result<String, ToolError> {
        let dir = match backup_dir {
            Some(d) => std::path::PathBuf::from(d),
            None => match &self.col_path {
                Some(p) => p.with_extension("backups"),
                None => std::env::temp_dir().join(format!("ijuka-tools-backup-{}", std::process::id())),
            },
        };
        std::fs::create_dir_all(&dir).map_err(|e| ToolError::Engine {
            code: "io_error".into(),
            message: format!("cannot create backup dir {}: {e}", dir.display()),
        })?;
        match self
            .col
            .maybe_backup(dir.clone(), true)
            .map_err(|e| self.map_err(e))?
        {
            Some(handle) => {
                let res = handle.join().map_err(|_| ToolError::Engine {
                    code: "io_error".into(),
                    message: "backup thread panicked".into(),
                })?;
                res.map_err(|e| self.map_err(e))?;
                // Report the newest backup file in the folder.
                let mut newest: Option<(std::time::SystemTime, PathBuf)> = None;
                for entry in std::fs::read_dir(&dir).map_err(|e| ToolError::Engine {
                    code: "io_error".into(),
                    message: format!("cannot read backup dir: {e}"),
                })? {
                    let entry = entry.map_err(|e| ToolError::Engine {
                        code: "io_error".into(),
                        message: format!("cannot read backup dir entry: {e}"),
                    })?;
                    let path = entry.path();
                    if path.extension().map(|e| e == "colpkg").unwrap_or(false) {
                        let modified = entry.metadata().ok().and_then(|m| m.modified().ok());
                        if newest
                            .as_ref()
                            .map(|(t, _)| modified.map(|m| m > *t).unwrap_or(true))
                            .unwrap_or(true)
                        {
                            newest = Some((modified.unwrap_or(std::time::SystemTime::UNIX_EPOCH), path));
                        }
                    }
                }
                Ok(match newest {
                    Some((_, path)) => format!("backup {}", path.display()),
                    None => format!("backup in {}", dir.display()),
                })
            }
            // Collection unchanged since the last backup: the rslib undo
            // entry created by the destructive op itself is the checkpoint.
            None => Ok("undo-checkpoint (rslib undo entry for this operation)".to_string()),
        }
    }
}
