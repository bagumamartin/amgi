//! Collection-config access and media tools (ported from
//! `Tools/ConfigMediaTools.swift`).

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::core::{typed, Effect, Phase, Tier, ToolEntry};
use crate::error::ToolError;
use crate::store::ColStore;
use crate::tools::decks::EmptyIn;

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ConfigKeyIn {
    /// Existing collection config key.
    pub key: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct GetConfigJsonOut {
    pub key: String,
    /// The raw JSON value, or null when the key was never set.
    pub value: Option<Value>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetConfigJsonIn {
    /// Config key.
    pub key: String,
    /// Raw JSON document.
    pub value_json: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct SetConfigJsonOut {
    pub key: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AddMediaFileIn {
    /// Absolute path of the source file (on the device).
    pub file_path: String,
    /// Optional target filename.
    pub desired_name: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct AddMediaFileOut {
    /// Canonical filename to reference in note fields.
    pub filename: Option<String>,
    pub bytes: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct CheckMediaOut {
    pub missing: Vec<String>,
    pub unused: Vec<String>,
    pub have_trash: bool,
}

pub fn config_media_tools() -> Vec<ToolEntry> {
    vec![
        typed(
            "get_config_json",
            "Reads a collection-config value as raw JSON (col.conf escape hatch). Returns null when the key was never set.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, input: ConfigKeyIn, _phase: Phase, _tier: Tier| {
                let value = store.get_config_json(&input.key)?;
                let text = match &value {
                    Some(v) => v.to_string(),
                    None => "(unset)".to_string(),
                };
                Ok((
                    GetConfigJsonOut {
                        key: input.key.clone(),
                        value,
                    },
                    text,
                ))
            },
        ),
        typed(
            "set_config_json",
            "Writes a collection-config value from raw JSON. For blob keys, always get the existing value first and merge — the whole blob is replaced last-writer-wins.",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: SetConfigJsonIn, phase: Phase, _tier: Tier| {
                // Validate before dispatch so agents get a precise error
                // instead of an engine failure (mirrors the Swift tool).
                let value: Value = serde_json::from_str(&input.value_json).map_err(|e| {
                    ToolError::invalid("value_json", format!("invalid JSON: {e}"))
                })?;
                match phase {
                    Phase::Plan => Ok((
                        SetConfigJsonOut {
                            key: input.key.clone(),
                        },
                        format!("will set config '{}' to {}", input.key, value),
                    )),
                    Phase::Commit => {
                        store.set_config_json(&input.key, &value)?;
                        Ok((
                            SetConfigJsonOut {
                                key: input.key.clone(),
                            },
                            format!("set config '{}'", input.key),
                        ))
                    }
                }
            },
        ),
        // Device-only: the input is a file path on the device's filesystem.
        // A server replica cannot read the agent's local files; the future
        // remote variant would take media bytes instead of a path.
        typed(
            "add_media_file",
            "Copies a media file from a device path into the collection's media folder. Returns the canonical filename to reference in note fields (<img src=\"…\"> / [sound:…]).",
            Effect::Write,
            false,
            |store: &mut dyn ColStore, input: AddMediaFileIn, phase: Phase, _tier: Tier| {
                let desired = input
                    .desired_name
                    .clone()
                    .unwrap_or_else(|| {
                        std::path::Path::new(&input.file_path)
                            .file_name()
                            .map(|n| n.to_string_lossy().into_owned())
                            .unwrap_or_else(|| "media".to_string())
                    });
                let data = std::fs::read(&input.file_path).map_err(|e| {
                    if e.kind() == std::io::ErrorKind::NotFound {
                        ToolError::NotFound
                    } else {
                        ToolError::Engine {
                            code: "io_error".into(),
                            message: format!("cannot read {}: {e}", input.file_path),
                        }
                    }
                })?;
                let bytes = data.len() as u64;
                match phase {
                    Phase::Plan => Ok((
                        AddMediaFileOut {
                            filename: None,
                            bytes: Some(bytes),
                        },
                        format!("will store '{}' ({bytes} bytes) as media", input.file_path),
                    )),
                    Phase::Commit => {
                        let canonical = store.add_media(&desired, &data)?;
                        Ok((
                            AddMediaFileOut {
                                filename: Some(canonical.clone()),
                                bytes: Some(bytes),
                            },
                            format!("stored as '{canonical}' ({bytes} bytes)"),
                        ))
                    }
                }
            },
        ),
        typed(
            "check_media",
            "Runs the media integrity check; reports missing/unused files.",
            Effect::Read,
            true,
            |store: &mut dyn ColStore, _in: EmptyIn, _phase: Phase, _tier: Tier| {
                let r = store.check_media()?;
                let out = CheckMediaOut {
                    missing: r.missing.clone(),
                    unused: r.unused.clone(),
                    have_trash: r.have_trash,
                };
                let mut lines = Vec::new();
                if r.missing.is_empty() && r.unused.is_empty() {
                    lines.push("media OK — nothing missing or unused".to_string());
                } else {
                    if !r.missing.is_empty() {
                        lines.push(format!(
                            "missing files ({}): {}",
                            r.missing.len(),
                            r.missing.iter().take(30).cloned().collect::<Vec<_>>().join(", ")
                        ));
                    }
                    if !r.unused.is_empty() {
                        lines.push(format!(
                            "unused files ({}): {}",
                            r.unused.len(),
                            r.unused.iter().take(30).cloned().collect::<Vec<_>>().join(", ")
                        ));
                    }
                    if r.have_trash {
                        lines.push("(media trash contains recoverable files)".to_string());
                    }
                }
                Ok((out, lines.join("\n")))
            },
        ),
    ]
}
