//! The tool core: one `Tool` abstraction, one policy check, plan/commit
//! semantics, and the manifest export.
//!
//! Every tool is a [`ToolEntry`] with a name, description, serde input/output
//! types (JSON Schema generated from the types via schemars), an [`Effect`],
//! a `portable` flag, and a typed handler. Policy lives here and only here:
//!
//! * effect → minimum tier (`read`/`write`/`full`);
//! * destructive commits require the `full` tier, a `confirm: true` argument,
//!   and a snapshot/undo checkpoint taken *before* the change;
//! * writes never touch the collection in the plan phase — they return a
//!   proposal with a human-readable preview plus a plan token; only a commit
//!   call (carrying that token) changes the collection;
//! * the plan token pins the note identities (id + mtime) the write was
//!   planned against; commit re-reads them and returns [`ToolError::Conflict`]
//!   if any note changed since.

use std::sync::OnceLock;

use schemars::{schema_for, JsonSchema};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::error::ToolError;
use crate::store::ColStore;

/// What a tool does to the collection.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Effect {
    /// No mutation; runs immediately.
    Read,
    /// Mutates on commit only (plan returns a proposal).
    Write,
    /// Mutates destructively on commit; needs the `full` tier and a
    /// snapshot/undo checkpoint first.
    Destructive,
}

/// Capability tier of the calling surface, ordered.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Tier {
    Read,
    Write,
    Full,
}

/// Which phase of a write call is running.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phase {
    /// Compute the proposal; must not mutate.
    Plan,
    /// Apply the change.
    Commit,
}

/// Minimum tier an effect requires — the single effect→tier mapping.
pub fn min_tier(effect: Effect) -> Tier {
    match effect {
        Effect::Read => Tier::Read,
        Effect::Write => Tier::Write,
        Effect::Destructive => Tier::Full,
    }
}

/// One tool call's request, as exchanged over the FFI (JSON).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CallRequest {
    pub tool: String,
    #[serde(default)]
    pub args: Value,
    pub tier: Tier,
    /// Write/destructive tools: false (or absent) = plan, true = commit.
    #[serde(default)]
    pub commit: bool,
    /// The plan token returned by the plan phase of the same tool+args.
    #[serde(default)]
    pub plan_token: Option<String>,
    /// Optional backup folder for the pre-destructive snapshot (the app
    /// knows the profile paths).
    #[serde(default)]
    pub backup_dir: Option<String>,
}

/// Outcome status of a call.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    /// A read finished.
    Ok,
    /// A write was planned; nothing changed yet.
    Proposed,
    /// A write/destructive change was applied.
    Committed,
}

/// One tool call's response, as exchanged over the FFI (JSON).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CallResponse {
    pub status: Status,
    pub tool: String,
    /// Present on `proposed` responses.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub plan_token: Option<String>,
    /// The typed tool output (mirrors the tool's outputSchema).
    pub structured: Value,
    /// Short human-readable rendering of the same result.
    pub text: String,
    /// Present on destructive commits: the snapshot/undo checkpoint taken.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub checkpoint: Option<String>,
}

/// What a tool handler produced.
pub struct Outcome {
    pub structured: Value,
    pub text: String,
}

/// Handler context: the collection plus the caller's tier.
pub struct Exec<'a> {
    pub store: &'a mut dyn ColStore,
    pub tier: Tier,
}

type RunFn = Box<
    dyn Fn(&mut dyn ColStore, Tier, &Value, Phase) -> Result<Outcome, ToolError> + Send + Sync,
>;

/// One registered tool.
pub struct ToolEntry {
    pub name: &'static str,
    pub description: &'static str,
    pub effect: Effect,
    pub portable: bool,
    pub input_schema: Value,
    pub output_schema: Value,
    pub run: RunFn,
}

/// Register a tool with typed serde input `I` and output `O`. Schemas are
/// generated from the types, so adapters and the manifest cannot drift from
/// the implementation.
pub fn typed<I, O>(
    name: &'static str,
    description: &'static str,
    effect: Effect,
    portable: bool,
    f: fn(&mut dyn ColStore, I, Phase, Tier) -> Result<(O, String), ToolError>,
) -> ToolEntry
where
    I: for<'de> Deserialize<'de> + JsonSchema + 'static,
    O: Serialize + JsonSchema + 'static,
{
    ToolEntry {
        name,
        description,
        effect,
        portable,
        input_schema: serde_json::to_value(schema_for!(I)).expect("input schema"),
        output_schema: serde_json::to_value(schema_for!(O)).expect("output schema"),
        run: Box::new(move |store, tier, args, phase| {
            let input: I = serde_json::from_value(args.clone()).map_err(|e| {
                ToolError::invalid(
                    "args",
                    format!("invalid arguments for tool '{name}': {e}"),
                )
            })?;
            let (out, text) = f(store, input, phase, tier)?;
            Ok(Outcome {
                structured: serde_json::to_value(out).expect("output serializes"),
                text,
            })
        }),
    }
}

/// The tool registry, built once.
pub fn registry() -> &'static [ToolEntry] {
    static REGISTRY: OnceLock<Vec<ToolEntry>> = OnceLock::new();
    REGISTRY.get_or_init(crate::tools::all_tools)
}

/// One manifest entry: everything a client or the server needs to know
/// about a tool without running it.
#[derive(Debug, Clone, Serialize)]
pub struct ManifestEntry {
    pub name: String,
    pub description: String,
    pub input_schema: Value,
    pub output_schema: Value,
    pub effect: Effect,
    /// True = a server can run this tool with the same name/input/output.
    pub portable: bool,
    /// Minimum tier required to call it.
    pub tier: Tier,
}

/// The full tool manifest: `[{"tools": [...]}]`.
pub fn manifest() -> Value {
    let tools: Vec<ManifestEntry> = registry()
        .iter()
        .map(|t| ManifestEntry {
            name: t.name.to_string(),
            description: t.description.to_string(),
            input_schema: t.input_schema.clone(),
            output_schema: t.output_schema.clone(),
            effect: t.effect,
            portable: t.portable,
            tier: min_tier(t.effect),
        })
        .collect();
    serde_json::json!({ "tools": tools })
}

/// Manifest as pretty-printed JSON (what the FFI `list` method returns).
pub fn manifest_json() -> Vec<u8> {
    serde_json::to_vec_pretty(&manifest()).expect("manifest serializes")
}

/// The single policy check, run for every call before anything else.
fn check_policy(entry: &ToolEntry, tier: Tier, args: &Value, commit: bool) -> Result<(), ToolError> {
    let min = min_tier(entry.effect);
    if tier < min {
        return Err(ToolError::Denied {
            reason: format!(
                "tool '{}' requires at least the '{:?}' tier (effect '{:?}'); caller tier is '{:?}'",
                entry.name,
                min,
                entry.effect,
                tier
            )
            .to_lowercase(),
        });
    }
    if entry.effect == Effect::Destructive && commit {
        // Destructive commits need an explicit confirm argument.
        match args.get("confirm") {
            Some(Value::Bool(true)) => {}
            _ => {
                return Err(ToolError::invalid(
                    "confirm",
                    "must be true — this tool is destructive",
                ))
            }
        }
    }
    Ok(())
}

/// A note identity (id + mtime) a write was planned against.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
struct Stamp {
    note_id: i64,
    mtime_secs: i64,
}

/// The plan token: binds tool + args + the note stamps the plan saw.
/// Stateless by design — commit re-reads the stamps from the collection, so
/// no server-side plan storage is needed (a server can serve many clients).
/// It is a consistency token, not a security boundary.
#[derive(Debug, Clone, Serialize, Deserialize)]
struct PlanToken {
    v: u8,
    tool: String,
    args: Value,
    stamps: Vec<Stamp>,
}

/// Note ids addressed by a call's args (`note_id` / `note_ids` keys) — the
/// stale-note watch targets.
fn watched_note_ids(args: &Value) -> Vec<i64> {
    let mut ids = Vec::new();
    if let Some(n) = args.get("note_id").and_then(Value::as_i64) {
        ids.push(n);
    }
    if let Some(arr) = args.get("note_ids").and_then(Value::as_array) {
        for v in arr {
            if let Some(n) = v.as_i64() {
                ids.push(n);
            }
        }
    }
    ids.sort_unstable();
    ids.dedup();
    ids
}

fn make_plan_token(
    entry: &ToolEntry,
    args: &Value,
    store: &mut dyn ColStore,
) -> Result<String, ToolError> {
    let mut stamps = Vec::new();
    for nid in watched_note_ids(args) {
        let note = store.get_note(nid)?;
        stamps.push(Stamp {
            note_id: nid,
            mtime_secs: note.mtime_secs,
        });
    }
    let token = PlanToken {
        v: 1,
        tool: entry.name.to_string(),
        args: args.clone(),
        stamps,
    };
    serde_json::to_string(&token).map_err(|e| ToolError::Engine {
        code: "json_error".into(),
        message: e.to_string(),
    })
}

/// Verify a commit's plan token against current collection state.
/// Returns Conflict if any watched note changed (or vanished).
fn verify_plan_token(
    entry: &ToolEntry,
    args: &Value,
    plan_token: &str,
    store: &mut dyn ColStore,
) -> Result<(), ToolError> {
    let token: PlanToken = serde_json::from_str(plan_token).map_err(|e| {
        ToolError::invalid("plan_token", format!("malformed plan token: {e}"))
    })?;
    if token.v != 1 || token.tool != entry.name || token.args != *args {
        return Err(ToolError::invalid(
            "plan_token",
            "plan token does not match this call's tool and arguments",
        ));
    }
    for stamp in &token.stamps {
        match store.get_note(stamp.note_id) {
            Ok(note) if note.mtime_secs == stamp.mtime_secs => {}
            _ => return Err(ToolError::Conflict),
        }
    }
    Ok(())
}

fn run_entry(
    entry: &ToolEntry,
    store: &mut dyn ColStore,
    tier: Tier,
    args: &Value,
    phase: Phase,
) -> Result<Outcome, ToolError> {
    (entry.run)(store, tier, args, phase)
}

/// Execute one tool call. This is the only entry point adapters use.
pub fn call(store: &mut dyn ColStore, req: CallRequest) -> Result<CallResponse, ToolError> {
    let entry = registry()
        .iter()
        .find(|t| t.name == req.tool)
        .ok_or_else(|| {
            ToolError::invalid("tool", format!("unknown tool '{}'", req.tool))
        })?;

    check_policy(entry, req.tier, &req.args, req.commit)?;

    match entry.effect {
        Effect::Read => {
            let outcome = run_entry(entry, store, req.tier, &req.args, Phase::Commit)?;
            Ok(CallResponse {
                status: Status::Ok,
                tool: entry.name.to_string(),
                plan_token: None,
                structured: outcome.structured,
                text: outcome.text,
                checkpoint: None,
            })
        }
        Effect::Write | Effect::Destructive => {
            if req.commit {
                let token = req.plan_token.as_deref().ok_or_else(|| {
                    ToolError::invalid(
                        "plan_token",
                        "missing plan token; call with commit=false first to get a proposal",
                    )
                })?;
                verify_plan_token(entry, &req.args, token, store)?;
                let checkpoint = if entry.effect == Effect::Destructive {
                    Some(store.snapshot(req.backup_dir.as_deref())?)
                } else {
                    None
                };
                let outcome = run_entry(entry, store, req.tier, &req.args, Phase::Commit)?;
                Ok(CallResponse {
                    status: Status::Committed,
                    tool: entry.name.to_string(),
                    plan_token: None,
                    structured: outcome.structured,
                    text: outcome.text,
                    checkpoint,
                })
            } else {
                let outcome = run_entry(entry, store, req.tier, &req.args, Phase::Plan)?;
                let token = make_plan_token(entry, &req.args, store)?;
                Ok(CallResponse {
                    status: Status::Proposed,
                    tool: entry.name.to_string(),
                    plan_token: Some(token),
                    structured: outcome.structured,
                    text: outcome.text,
                    checkpoint: None,
                })
            }
        }
    }
}
