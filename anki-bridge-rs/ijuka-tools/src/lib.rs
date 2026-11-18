//! Ijuka tool core — one Rust implementation of every agent tool, shared by
//! the in-app assistant, the MCP server, and (via `portable`) a future
//! ijuka-server.
//!
//! * [`core`] — the `Tool` abstraction, policy (one place), plan/commit
//!   semantics with stale-note protection, and the manifest export.
//! * [`store`] — the [`store::ColStore`] collection-access trait.
//! * [`store_collection`] — direct rslib `Collection` backend (tests,
//!   server).
//! * [`store_backend`] — `Backend` (run_service_method) backend, used by the
//!   FFI tools service so tools run on the app's live collection.
//! * [`tools`] — the 28 ported MCP tools.
//! * [`guidance`] — the `ijuka` / `ijuka_guide` texts.
//!
//! The FFI surface lives in `anki-bridge-rs` (service id 201 on
//! `anki_run_method`): `list` returns [`core::manifest_json`], `call` runs
//! [`core::call`].

pub mod core;
pub mod error;
pub mod guidance;
#[cfg(test)]
mod service_indices;
pub mod store;
pub mod store_backend;
pub mod store_collection;
pub mod tools;

pub use core::{
    call, manifest, manifest_json, min_tier, registry, CallRequest, CallResponse, Effect, Phase,
    Status, Tier, ToolEntry,
};
pub use error::ToolError;
pub use store::ColStore;
pub use store_backend::BackendStore;
pub use store_collection::CollectionStore;
