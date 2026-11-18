//! The "tools" service: the ijuka-tools core reachable through the existing
//! `anki_run_method` C symbol — no new FFI symbols.
//!
//! Addressing (see `TOOLS_SERVICE_ID` in lib.rs): a dedicated aux service id
//! (201), not more methods on AUX_SERVICE_ID (200). The tools service has its
//! own method space (list/call) and a JSON wire format, and giving it its own
//! id keeps the 200 namespace for the app-specific aux features. Swift-facing
//! constants: `service = 201`; methods `0 = list`, `1 = call`.
//!
//! Wire format (JSON, like the other aux services):
//!
//! * method 0 `list`, empty or `{}` input → the tool manifest:
//!   `{"tools": [{name, description, inputSchema→input_schema,
//!   outputSchema→output_schema, effect, portable, tier}, …]}`.
//! * method 1 `call`, input `{"tool": "…", "args": {…}, "tier": "read"|
//!   "write"|"full", "commit": bool?, "plan_token": "…"?, "backup_dir": "…"?}`
//!   → rc 0 with `{"status": "ok"|"proposed"|"committed", "tool": …,
//!   "plan_token"?, "structured": {…}, "text": "…", "checkpoint"?}`,
//!   or rc 1 with `{"error": {"kind": "not_found"|"invalid_input"|"denied"|
//!   "conflict"|"unavailable"|"engine", …}}` (the typed ToolError).
//!
//! Writes are two-phase: `call` without `commit` returns a `proposed`
//! response with a `plan_token`; the same call with `commit: true` and that
//! `plan_token` applies the change (conflict if a watched note changed).
//!
//! Execution runs on the app's live collection: `Backend::with_col` is
//! crate-private to the vendored `anki` crate, so [`BackendStore`] reaches the
//! open collection through `run_service_method` — one collection owner, the
//! app's backend.

use std::os::raw::c_int;

use anki::backend::Backend;
use ijuka_tools::{BackendStore, CallRequest};
use serde::Serialize;

/// Methods of the tools service.
pub const TOOLS_METHOD_LIST: u32 = 0;
pub const TOOLS_METHOD_CALL: u32 = 1;

#[derive(Serialize)]
struct ErrorBody {
    error: ijuka_tools::ToolError,
}

fn error_json(err: ijuka_tools::ToolError) -> Vec<u8> {
    serde_json::to_vec(&ErrorBody { error: err }).unwrap_or_else(|_| br#"{"error":{"kind":"engine","code":"json_error","message":"serialize"}}"#.to_vec())
}

/// Handle one tools-service call. Returns (ffi return code, response bytes):
/// 0 = ok (body is the JSON response), 1 = typed error (body is the JSON
/// error object), -1 = FFI-level failure.
pub fn handle(backend: &Backend, method: u32, input: &[u8]) -> (c_int, Vec<u8>) {
    match method {
        TOOLS_METHOD_LIST => (0, ijuka_tools::manifest_json()),
        TOOLS_METHOD_CALL => {
            let req: Result<CallRequest, _> = serde_json::from_slice(input);
            match req {
                Ok(req) => {
                    let mut store = BackendStore::new(backend);
                    match ijuka_tools::call(&mut store, req) {
                        Ok(resp) => match serde_json::to_vec(&resp) {
                            Ok(bytes) => (0, bytes),
                            Err(e) => (
                                1,
                                error_json(ijuka_tools::ToolError::Engine {
                                    code: "json_error".into(),
                                    message: e.to_string(),
                                }),
                            ),
                        },
                        Err(e) => (1, error_json(e)),
                    }
                }
                Err(e) => (
                    1,
                    error_json(ijuka_tools::ToolError::invalid(
                        "request",
                        format!("bad call request json: {e}"),
                    )),
                ),
            }
        }
        other => (
            1,
            error_json(ijuka_tools::ToolError::invalid(
                "method",
                format!("unknown tools method {other} (0=list, 1=call)"),
            )),
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use anki_proto::collection::OpenCollectionRequest;
    use prost::Message;

    /// Open a fresh fixture collection on a backend and return the backend.
    fn backend_with_fixture(dir: &std::path::Path) -> Backend {
        let backend = anki::backend::init_backend(&anki_proto::backend::BackendInit::default().encode_to_vec())
            .expect("init backend");
        let col_path = dir.join("collection.anki2");
        let media_folder = dir.join("collection.media");
        let media_db = dir.join("collection.mdb");
        std::fs::create_dir_all(&media_folder).unwrap();
        backend
            .run_service_method(
                3,
                0,
                &OpenCollectionRequest {
                    collection_path: col_path.display().to_string(),
                    media_folder_path: media_folder.display().to_string(),
                    media_db_path: media_db.display().to_string(),
                }
                .encode_to_vec(),
            )
            .expect("open collection");
        backend
    }

    fn run(backend: &Backend, service: u32, method: u32, input: &[u8]) -> (c_int, Vec<u8>) {
        let mut out_data: *mut u8 = std::ptr::null_mut();
        let mut out_len: usize = 0;
        let rc = unsafe {
            crate::anki_run_method(
                backend_ptr(backend),
                service,
                method,
                input.as_ptr(),
                input.len(),
                &mut out_data,
                &mut out_len,
            )
        };
        let bytes = if out_data.is_null() {
            Vec::new()
        } else {
            unsafe { Vec::from_raw_parts(out_data, out_len, out_len) }
        };
        (rc, bytes)
    }

    // The FFI takes a raw pointer; tests keep the Backend alive in a Box and
    // hand out its address.
    fn backend_ptr(backend: &Backend) -> i64 {
        backend as *const Backend as i64
    }

    #[test]
    fn ffi_list_returns_manifest_with_28_tools() {
        let dir = tempfile::tempdir().unwrap();
        let backend = Box::new(backend_with_fixture(dir.path()));
        let (rc, bytes) = run(&backend, 201, TOOLS_METHOD_LIST, b"");
        assert_eq!(rc, 0);
        let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        let tools = v["tools"].as_array().unwrap();
        assert_eq!(tools.len(), 28);
        let names: Vec<&str> = tools.iter().map(|t| t["name"].as_str().unwrap()).collect();
        for expected in [
            "add_media_file", "add_note", "add_tags", "check_media", "collection_stats",
            "collection_status", "create_deck", "deck_counts", "deck_tree", "delete_deck",
            "delete_notes", "get_card", "get_config_json", "get_note", "get_review_context",
            "ijuka", "ijuka_guide", "notetypes_list", "remove_tags", "rename_deck", "render_card",
            "search_cards", "search_notes", "set_card_flags", "set_config_json", "undo_last_action",
            "update_note_fields", "update_note_tags",
        ] {
            assert!(names.contains(&expected), "missing tool {expected}");
        }
        // every entry carries the manifest fields
        for t in tools {
            assert!(t["input_schema"].is_object());
            assert!(t["output_schema"].is_object());
            assert!(t["effect"].is_string());
            assert!(t["portable"].is_boolean());
            assert!(t["tier"].is_string());
        }
    }

    #[test]
    fn ffi_call_read_tool_via_backend_store() {
        let dir = tempfile::tempdir().unwrap();
        let backend = Box::new(backend_with_fixture(dir.path()));
        let req = serde_json::json!({
            "tool": "deck_tree",
            "args": {},
            "tier": "read"
        });
        let (rc, bytes) = run(&backend, 201, TOOLS_METHOD_CALL, req.to_string().as_bytes());
        assert_eq!(rc, 0, "body: {}", String::from_utf8_lossy(&bytes));
        let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(v["status"], "ok");
        assert_eq!(v["tool"], "deck_tree");
        assert!(v["structured"]["decks"].is_array());
    }

    #[test]
    fn ffi_call_write_plan_commit_and_tier_denial() {
        let dir = tempfile::tempdir().unwrap();
        let backend = Box::new(backend_with_fixture(dir.path()));

        // tier denial: write tool at read tier
        let req = serde_json::json!({
            "tool": "create_deck", "args": {"name": "FFI Deck"}, "tier": "read"
        });
        let (rc, bytes) = run(&backend, 201, TOOLS_METHOD_CALL, req.to_string().as_bytes());
        assert_eq!(rc, 1);
        let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(v["error"]["kind"], "denied");

        // plan
        let req = serde_json::json!({
            "tool": "create_deck", "args": {"name": "FFI Deck"}, "tier": "write"
        });
        let (rc, bytes) = run(&backend, 201, TOOLS_METHOD_CALL, req.to_string().as_bytes());
        assert_eq!(rc, 0, "body: {}", String::from_utf8_lossy(&bytes));
        let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(v["status"], "proposed");
        let token = v["plan_token"].as_str().unwrap().to_string();

        // commit without token → invalid_input
        let req = serde_json::json!({
            "tool": "create_deck", "args": {"name": "FFI Deck"}, "tier": "write", "commit": true
        });
        let (rc, bytes) = run(&backend, 201, TOOLS_METHOD_CALL, req.to_string().as_bytes());
        assert_eq!(rc, 1);
        let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(v["error"]["kind"], "invalid_input");
        assert_eq!(v["error"]["field"], "plan_token");

        // commit with token
        let req = serde_json::json!({
            "tool": "create_deck", "args": {"name": "FFI Deck"}, "tier": "write",
            "commit": true, "plan_token": token
        });
        let (rc, bytes) = run(&backend, 201, TOOLS_METHOD_CALL, req.to_string().as_bytes());
        assert_eq!(rc, 0, "body: {}", String::from_utf8_lossy(&bytes));
        let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(v["status"], "committed");
        assert!(v["structured"]["deck_id"].is_number());

        // and the deck now exists
        let req = serde_json::json!({
            "tool": "deck_counts", "args": {"deck": "FFI Deck"}, "tier": "read"
        });
        let (rc, bytes) = run(&backend, 201, TOOLS_METHOD_CALL, req.to_string().as_bytes());
        assert_eq!(rc, 0);
        let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(v["structured"]["name"], "FFI Deck");
    }

    #[test]
    fn ffi_call_unknown_tool_is_typed_error() {
        let dir = tempfile::tempdir().unwrap();
        let backend = Box::new(backend_with_fixture(dir.path()));
        let req = serde_json::json!({"tool": "nope", "args": {}, "tier": "read"});
        let (rc, bytes) = run(&backend, 201, TOOLS_METHOD_CALL, req.to_string().as_bytes());
        assert_eq!(rc, 1);
        let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(v["error"]["kind"], "invalid_input");
        assert_eq!(v["error"]["field"], "tool");
    }
}
