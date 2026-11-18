//! Shared fixture: a real rslib collection in a tempdir, plus call helpers.

use anki::collection::{Collection, CollectionBuilder};
use anki::decks::DeckId;
use anki::notes::NoteId;
use ijuka_tools::{CallRequest, CallResponse, ColStore, CollectionStore, Tier, ToolError};
use serde_json::Value;

pub struct Fixture {
    pub dir: tempfile::TempDir,
    pub col: Collection,
}

pub fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let col_path = dir.path().join("collection.anki2");
    let mut builder = CollectionBuilder::new(&col_path);
    builder.with_desktop_media_paths();
    let col = builder.build().unwrap();
    Fixture { dir, col }
}

impl Fixture {
    pub fn store(&mut self) -> CollectionStore<'_> {
        CollectionStore::new(
            &mut self.col,
            Some(self.dir.path().join("collection.anki2")),
        )
    }

    /// Add a Basic note (Front/Back) to the Default deck; returns its id.
    pub fn add_basic_note(&mut self, front: &str, back: &str) -> i64 {
        let ntid = self
            .col
            .get_notetype_by_name("Basic")
            .unwrap()
            .unwrap()
            .id;
        let nt = self.col.get_notetype(ntid).unwrap().unwrap();
        let mut note = nt.new_note();
        note.set_field(0, front).unwrap();
        note.set_field(1, back).unwrap();
        self.col.add_note(&mut note, DeckId(1)).unwrap();
        note.id.0
    }

    /// Modify a note out of band (simulating another writer between plan and
    /// commit). update_note sets mtime=now; stale tests sleep past a
    /// second boundary first so the mtime is guaranteed to differ from the
    /// planned one.
    pub fn modify_note_out_of_band(&mut self, nid: i64, front: &str) {
        let mut note = self
            .col
            .storage
            .get_note(NoteId(nid))
            .unwrap()
            .expect("note exists");
        note.set_field(0, front).unwrap();
        self.col.update_note(&mut note).unwrap();
    }
}

/// Sleep past a second boundary so TimestampSecs::now() differs.
pub fn cross_second_boundary() {
    std::thread::sleep(std::time::Duration::from_millis(1100));
}

pub fn req(tool: &str, args: Value, tier: Tier) -> CallRequest {
    CallRequest {
        tool: tool.to_string(),
        args,
        tier,
        commit: false,
        plan_token: None,
        backup_dir: None,
    }
}

pub fn call(store: &mut dyn ColStore, tool: &str, args: Value, tier: Tier) -> Result<CallResponse, ToolError> {
    ijuka_tools::call(store, req(tool, args, tier))
}

pub fn call_ok(store: &mut dyn ColStore, tool: &str, args: Value, tier: Tier) -> CallResponse {
    call(store, tool, args, tier).unwrap_or_else(|e| panic!("{tool} unexpectedly failed: {e:?}"))
}

pub fn call_err(store: &mut dyn ColStore, tool: &str, args: Value, tier: Tier) -> ToolError {
    call(store, tool, args, tier).expect_err(&format!("{tool} unexpectedly succeeded"))
}

/// Plan phase of a write tool: returns the proposed response (with token).
pub fn plan(store: &mut dyn ColStore, tool: &str, args: Value, tier: Tier) -> CallResponse {
    let resp = call_ok(store, tool, args, tier);
    assert_eq!(resp.status, ijuka_tools::Status::Proposed, "{tool} should propose");
    assert!(resp.plan_token.is_some(), "{tool} proposal must carry a plan token");
    resp
}

/// Commit phase of a write tool.
pub fn commit(
    store: &mut dyn ColStore,
    tool: &str,
    args: Value,
    tier: Tier,
    token: &str,
) -> Result<CallResponse, ToolError> {
    let mut r = req(tool, args, tier);
    r.commit = true;
    r.plan_token = Some(token.to_string());
    ijuka_tools::call(store, r)
}

pub fn commit_ok(store: &mut dyn ColStore, tool: &str, args: Value, tier: Tier, token: &str) -> CallResponse {
    commit(store, tool, args, tier, token)
        .unwrap_or_else(|e| panic!("{tool} commit unexpectedly failed: {e:?}"))
}

/// Assert the error is InvalidInput on `field` (field may be empty = any).
pub fn assert_invalid_input(e: &ToolError, field: &str) {
    match e {
        ToolError::InvalidInput { field: f, .. } => assert!(field.is_empty() || f == field, "expected field {field}, got {f} in {e:?}"),
        other => panic!("expected InvalidInput, got {other:?}"),
    }
}
