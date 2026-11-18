//! The one error enum every tool returns.
//!
//! Shape follows the architecture spec ("Results and errors"): NotFound,
//! InvalidInput{field,reason}, Denied{reason}, Conflict, Unavailable,
//! Engine{code,message}. Engine errors keep rslib's error kind as `code`
//! (the `BackendError.Kind` variant name, lowercased, e.g.
//! `"not_found_error"`), so callers never string-match on messages.

use anki::error::AnkiError;
use anki::prelude::I18n;
use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Every failure a tool call can produce. Serialized with a `kind` tag, e.g.
/// `{"kind":"invalid_input","field":"flag","reason":"must be 0-7"}`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Error)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum ToolError {
    /// The addressed deck/note/card/notetype/file does not exist.
    #[error("not found")]
    NotFound,
    /// The caller's arguments failed validation (missing, wrong type, or a
    /// value the tool rejects).
    #[error("invalid input on '{field}': {reason}")]
    InvalidInput { field: String, reason: String },
    /// Policy denied the call (tier too low, destructive without confirm).
    #[error("denied: {reason}")]
    Denied { reason: String },
    /// A write was planned against state that has since changed
    /// (stale-note protection).
    #[error("conflict: the collection changed since the plan was made")]
    Conflict,
    /// The tool cannot run in this context (e.g. no live review session).
    #[error("unavailable in this context")]
    Unavailable,
    /// An engine (rslib) failure. `code` is the rslib error kind.
    #[error("engine error {code}: {message}")]
    Engine { code: String, message: String },
}

impl ToolError {
    pub fn invalid(field: impl Into<String>, reason: impl Into<String>) -> Self {
        ToolError::InvalidInput {
            field: field.into(),
            reason: reason.into(),
        }
    }

    /// Map an rslib error to the typed enum. Enum variants are matched, never
    /// message strings; anything without a dedicated mapping keeps its
    /// engine kind in `Engine`.
    pub fn from_anki(err: AnkiError, tr: &I18n) -> Self {
        match &err {
            AnkiError::NotFound { .. } => ToolError::NotFound,
            AnkiError::InvalidInput { source } => ToolError::InvalidInput {
                field: String::new(),
                reason: source.message(),
            },
            AnkiError::SearchError { source } => ToolError::InvalidInput {
                field: "query".into(),
                reason: format!("{source:?}"),
            },
            _ => {
                let pb = err.into_protobuf(tr);
                ToolError::Engine {
                    code: kind_code(pb.kind),
                    message: pb.message,
                }
            }
        }
    }
}

/// Map a protobuf error to the typed enum (used on the `run_service_method`
/// path, where errors arrive as encoded `BackendError` bytes).
pub fn tool_error_from_backend_error_bytes(bytes: &[u8]) -> ToolError {
    use prost::Message;
    match anki_proto::backend::BackendError::decode(bytes) {
        Ok(pb) => {
            let code = kind_code(pb.kind);
            match code.as_str() {
                "not_found_error" => ToolError::NotFound,
                "invalid_input" => ToolError::InvalidInput {
                    field: String::new(),
                    reason: pb.message,
                },
                "search_error" => ToolError::InvalidInput {
                    field: "query".into(),
                    reason: pb.message,
                },
                _ => ToolError::Engine {
                    code,
                    message: pb.message,
                },
            }
        }
        Err(_) => ToolError::Engine {
            code: "proto_error".into(),
            message: format!("undecodable engine error ({} bytes)", bytes.len()),
        },
    }
}

/// `BackendError.Kind` i32 → stable lowercase code string.
pub fn kind_code(kind: i32) -> String {
    use anki_proto::backend::backend_error::Kind;
    Kind::try_from(kind)
        .map(|k| format!("{k:?}").to_lowercase())
        .unwrap_or_else(|_| format!("unknown_{kind}"))
}
