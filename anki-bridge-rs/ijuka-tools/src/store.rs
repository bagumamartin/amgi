//! The collection access layer the tools run against.
//!
//! Tools are written once, against this trait, so the same code runs:
//!
//! * on a directly-held rslib `Collection` ([`crate::store_collection`]) —
//!   fixture tests and the future ijuka-server;
//! * on the app's live `Backend` ([`crate::store_backend`]) — the FFI tools
//!   service, where `Backend::with_col` is crate-private to `anki` and the
//!   only public route into the open collection is `run_service_method`.
//!
//! Data types are plain serde-friendly structs so tool code never touches
//! protobuf directly.

use serde::{Deserialize, Serialize};

use crate::error::ToolError;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct NoteData {
    pub id: i64,
    pub guid: String,
    pub notetype_id: i64,
    /// Modification time in seconds — the stale-note identity used by
    /// plan/commit.
    pub mtime_secs: i64,
    pub usn: i32,
    pub tags: Vec<String>,
    pub fields: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct CardData {
    pub id: i64,
    pub note_id: i64,
    pub deck_id: i64,
    pub template_idx: u32,
    pub queue: i32,
    pub ctype: u32,
    pub due: i64,
    pub interval: u32,
    pub ease_factor: u32,
    pub reps: u32,
    pub lapses: u32,
    pub flags: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct NotetypeData {
    pub id: i64,
    pub name: String,
    pub fields: Vec<String>,
    pub is_cloze: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DeckNodeData {
    pub deck_id: i64,
    pub name: String,
    pub new_count: u32,
    pub learn_count: u32,
    pub review_count: u32,
    pub children: Vec<DeckNodeData>,
}

impl DeckNodeData {
    /// Flatten the tree into childless nodes whose `name` is the full
    /// `Parent::Child` path. Tree nodes carry only their own segment, so the
    /// path is rebuilt here; the nameless root stays "".
    pub fn flatten(&self, out: &mut Vec<DeckNodeData>) {
        self.flatten_under("", out);
    }

    fn flatten_under(&self, parent: &str, out: &mut Vec<DeckNodeData>) {
        let name = if parent.is_empty() {
            self.name.clone()
        } else {
            format!("{parent}::{}", self.name)
        };
        out.push(DeckNodeData {
            deck_id: self.deck_id,
            name: name.clone(),
            new_count: self.new_count,
            learn_count: self.learn_count,
            review_count: self.review_count,
            children: Vec::new(),
        });
        for child in &self.children {
            child.flatten_under(&name, out);
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct RenderData {
    pub question_html: String,
    pub answer_html: String,
    pub css: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GraphsData {
    pub new_cards: u32,
    pub learn: u32,
    pub relearn: u32,
    pub young: u32,
    pub mature: u32,
    pub suspended: u32,
    pub buried: u32,
    pub today_answers: u32,
    pub today_correct: u32,
    pub today_learn: u32,
    pub today_review: u32,
    pub today_relearn: u32,
    pub today_answer_millis: u32,
    pub mature_passed_today: u32,
    pub mature_failed_today: u32,
    pub future_due_daily_load: u32,
    pub future_due_have_backlog: bool,
    pub fsrs: bool,
    pub rollover_hour: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct MediaCheckData {
    pub missing: Vec<String>,
    pub unused: Vec<String>,
    pub have_trash: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct StatusData {
    pub open: bool,
    pub collection_path: Option<String>,
}

/// Everything the tools need from the collection. One method per engine
/// operation, so each backend of this trait is mechanical.
pub trait ColStore {
    // -- search & reads --
    fn search_note_ids(&mut self, query: &str) -> Result<Vec<i64>, ToolError>;
    fn search_card_ids(&mut self, query: &str) -> Result<Vec<i64>, ToolError>;
    fn get_note(&mut self, nid: i64) -> Result<NoteData, ToolError>;
    fn get_card(&mut self, cid: i64) -> Result<CardData, ToolError>;
    fn cards_of_note(&mut self, nid: i64) -> Result<Vec<i64>, ToolError>;
    fn get_notetype(&mut self, ntid: i64) -> Result<NotetypeData, ToolError>;
    fn all_notetypes(&mut self) -> Result<Vec<NotetypeData>, ToolError>;
    /// Case-insensitive lookup by notetype name.
    fn notetype_id_by_name(&mut self, name: &str) -> Result<Option<i64>, ToolError>;
    fn deck_tree(&mut self) -> Result<DeckNodeData, ToolError>;
    fn render_card(&mut self, cid: i64) -> Result<RenderData, ToolError>;
    fn graphs(&mut self, search: &str, days: u32) -> Result<GraphsData, ToolError>;
    fn get_config_json(&mut self, key: &str) -> Result<Option<serde_json::Value>, ToolError>;
    fn check_media(&mut self) -> Result<MediaCheckData, ToolError>;
    /// Media filenames referenced by a field's HTML (`<img src>`, `[sound:]`, …).
    fn media_refs(&mut self, html: &str) -> Result<Vec<String>, ToolError>;
    /// Bytes of one file in the media folder; `None` when it is absent.
    /// Callers pass bare filenames only (see `tools::config_media`).
    fn read_media(&mut self, filename: &str) -> Result<Option<Vec<u8>>, ToolError>;
    fn status(&mut self) -> Result<StatusData, ToolError>;

    // -- writes --
    fn new_note(&mut self, ntid: i64) -> Result<NoteData, ToolError>;
    /// Adds the note (generating cards); returns the new note id.
    fn add_note(&mut self, note: &mut NoteData, deck_id: i64) -> Result<i64, ToolError>;
    fn update_note(&mut self, note: &NoteData) -> Result<(), ToolError>;
    fn remove_notes(&mut self, nids: &[i64]) -> Result<usize, ToolError>;
    fn add_tags_to_notes(&mut self, nids: &[i64], tags: &str) -> Result<usize, ToolError>;
    fn remove_tags_from_notes(&mut self, nids: &[i64], tags: &str) -> Result<usize, ToolError>;
    fn set_card_flags(&mut self, cids: &[i64], flag: u32) -> Result<usize, ToolError>;
    fn create_deck(&mut self, name: &str) -> Result<i64, ToolError>;
    fn rename_deck(&mut self, did: i64, new_name: &str) -> Result<(), ToolError>;
    fn delete_deck(&mut self, did: i64) -> Result<usize, ToolError>;
    fn set_config_json(&mut self, key: &str, value: &serde_json::Value) -> Result<(), ToolError>;
    /// Stores media bytes; returns the canonical filename.
    fn add_media(&mut self, desired_name: &str, data: &[u8]) -> Result<String, ToolError>;
    /// Moves files to the media trash (recoverable via Check Media).
    fn trash_media(&mut self, filenames: &[String]) -> Result<(), ToolError>;
    fn undo_status(&mut self) -> Result<Option<String>, ToolError>;
    fn undo(&mut self) -> Result<String, ToolError>;

    /// Snapshot/undo checkpoint taken before a destructive commit.
    /// Returns a human-readable description (backup path or checkpoint kind).
    fn snapshot(&mut self, backup_dir: Option<&str>) -> Result<String, ToolError>;
}
