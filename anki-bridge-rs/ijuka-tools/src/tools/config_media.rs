//! Collection-config access and media tools (ported from
//! `Tools/ConfigMediaTools.swift`).

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;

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


/// Largest single file `add_media_data` accepts and `view_media` returns.
pub const MAX_MEDIA_BYTES: usize = 20 * 1024 * 1024;
/// Most bytes one `view_media` call returns across all files.
pub const MAX_VIEW_TOTAL_BYTES: usize = 30 * 1024 * 1024;

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AddMediaDataIn {
    /// Filename to store under, e.g. "diagram.png". A bare name, no folders.
    /// If a different file already has this name, the stored name gets a
    /// suffix: always reference the returned `filename`.
    pub filename: String,
    /// The file's bytes, base64-encoded (standard alphabet). At most 20 MB decoded.
    pub data_base64: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TrashMediaIn {
    /// Media filenames to move to the media trash. Each must be unused:
    /// remove its references from note fields first (update_note_fields).
    pub filenames: Vec<String>,
    /// Must be true.
    pub confirm: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct TrashMediaOut {
    pub trashed: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ViewMediaIn {
    /// Return every media file the note's fields reference.
    pub note_id: Option<i64>,
    /// Or name the files directly (bare media filenames).
    pub filenames: Option<Vec<String>>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct MediaFileOut {
    pub filename: String,
    /// "image", "audio", "video", "pdf" or "other".
    pub kind: String,
    pub mime_type: String,
    /// Size on disk; absent when the file is missing.
    pub bytes: Option<u64>,
    /// The file's bytes, base64-encoded; absent when skipped.
    pub data_base64: Option<String>,
    /// Why the data was left out (missing, too large, over the call budget).
    pub skipped: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, JsonSchema)]
pub struct ViewMediaOut {
    pub files: Vec<MediaFileOut>,
}

/// A media filename is a bare name inside the media folder: no separators,
/// no parent references, nothing empty or hidden.
fn check_media_name(field: &str, name: &str) -> Result<(), ToolError> {
    let bad = name.trim().is_empty()
        || name.contains('/')
        || name.contains('\\')
        || name.contains('\0')
        || name == "."
        || name == ".."
        || name.starts_with('.');
    if bad {
        return Err(ToolError::invalid(
            field,
            format!("'{name}' is not a bare media filename"),
        ));
    }
    Ok(())
}

/// (kind, mime type) from a filename's extension.
pub fn media_kind(name: &str) -> (&'static str, &'static str) {
    let ext = name.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
    match ext.as_str() {
        "png" => ("image", "image/png"),
        "jpg" | "jpeg" => ("image", "image/jpeg"),
        "gif" => ("image", "image/gif"),
        "webp" => ("image", "image/webp"),
        "svg" => ("image", "image/svg+xml"),
        "bmp" => ("image", "image/bmp"),
        "tif" | "tiff" => ("image", "image/tiff"),
        "heic" => ("image", "image/heic"),
        "avif" => ("image", "image/avif"),
        "mp3" => ("audio", "audio/mpeg"),
        "wav" => ("audio", "audio/wav"),
        "m4a" => ("audio", "audio/mp4"),
        "aac" => ("audio", "audio/aac"),
        "ogg" | "oga" => ("audio", "audio/ogg"),
        "opus" => ("audio", "audio/opus"),
        "flac" => ("audio", "audio/flac"),
        "mp4" | "m4v" => ("video", "video/mp4"),
        "mov" => ("video", "video/quicktime"),
        "webm" => ("video", "video/webm"),
        "pdf" => ("pdf", "application/pdf"),
        _ => ("other", "application/octet-stream"),
    }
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
            "add_media_data",
            "Stores a media file sent as base64 bytes (use this from agents whose files Ijuka cannot read by path). Returns the canonical filename to reference in note fields (<img src=\"…\"> / [sound:…]). At most 20 MB per file.",
            Effect::Write,
            true,
            |store: &mut dyn ColStore, input: AddMediaDataIn, phase: Phase, _tier: Tier| {
                check_media_name("filename", &input.filename)?;
                let data = BASE64
                    .decode(input.data_base64.trim().as_bytes())
                    .map_err(|e| ToolError::invalid("data_base64", format!("not valid base64: {e}")))?;
                if data.is_empty() {
                    return Err(ToolError::invalid("data_base64", "the file is empty"));
                }
                if data.len() > MAX_MEDIA_BYTES {
                    return Err(ToolError::invalid(
                        "data_base64",
                        format!("{} bytes is over the 20 MB limit", data.len()),
                    ));
                }
                let bytes = data.len() as u64;
                match phase {
                    Phase::Plan => Ok((
                        AddMediaFileOut { filename: None, bytes: Some(bytes) },
                        format!("will store '{}' ({bytes} bytes) as media", input.filename),
                    )),
                    Phase::Commit => {
                        let canonical = store.add_media(&input.filename, &data)?;
                        Ok((
                            AddMediaFileOut { filename: Some(canonical.clone()), bytes: Some(bytes) },
                            format!("stored as '{canonical}' ({bytes} bytes)"),
                        ))
                    }
                }
            },
        ),
        typed(
            "trash_media",
            "Moves unused media files to the media trash (recoverable from Check Media until the trash is emptied). Refuses any file a note still references: remove the reference with update_note_fields first. Destructive; requires confirm=true and the full tier.",
            Effect::Destructive,
            true,
            |store: &mut dyn ColStore, input: TrashMediaIn, phase: Phase, _tier: Tier| {
                if !input.confirm {
                    return Err(ToolError::invalid("confirm", "must be true — this removes media files"));
                }
                let mut names: Vec<String> = Vec::new();
                for name in &input.filenames {
                    check_media_name("filenames", name)?;
                    if !names.contains(name) {
                        names.push(name.clone());
                    }
                }
                if names.is_empty() {
                    return Ok((TrashMediaOut { trashed: vec![] }, "nothing to trash".to_string()));
                }
                // Only files the media check calls unused: never pull an
                // image out from under a card.
                let unused = store.check_media()?.unused;
                for name in &names {
                    if !unused.contains(name) {
                        if store.read_media(name)?.is_none() {
                            return Err(ToolError::NotFound);
                        }
                        return Err(ToolError::invalid(
                            "filenames",
                            format!("'{name}' is still referenced by a note; remove it from the note's fields first"),
                        ));
                    }
                }
                match phase {
                    Phase::Plan => Ok((
                        TrashMediaOut { trashed: vec![] },
                        format!(
                            "will move {} unused media file(s) to the media trash: {} — destructive, recoverable from Check Media",
                            names.len(),
                            names.join(", ")
                        ),
                    )),
                    Phase::Commit => {
                        store.trash_media(&names)?;
                        Ok((
                            TrashMediaOut { trashed: names.clone() },
                            format!("moved {} file(s) to the media trash: {}", names.len(), names.join(", ")),
                        ))
                    }
                }
            },
        ),
        typed(
            "view_media",
            "Returns media files' bytes so you can look at or listen to them: every file a note references (note_id), or the files you name (filenames). Images, audio and PDFs come back as content you can perceive; other kinds as base64. Up to 20 MB per file and 30 MB per call.",
            Effect::Read,
            false,
            |store: &mut dyn ColStore, input: ViewMediaIn, _phase: Phase, _tier: Tier| {
                let mut names: Vec<String> = Vec::new();
                match (&input.note_id, &input.filenames) {
                    (Some(_), Some(_)) | (None, None) => {
                        return Err(ToolError::invalid("args", "give exactly one of note_id or filenames"));
                    }
                    (Some(nid), None) => {
                        let note = store.get_note(*nid)?;
                        for field in &note.fields {
                            for name in store.media_refs(field)? {
                                if !names.contains(&name) {
                                    names.push(name);
                                }
                            }
                        }
                    }
                    (None, Some(list)) => {
                        for name in list {
                            check_media_name("filenames", name)?;
                            if !names.contains(name) {
                                names.push(name.clone());
                            }
                        }
                    }
                }
                let mut budget = MAX_VIEW_TOTAL_BYTES;
                let mut files = Vec::new();
                let mut lines = Vec::new();
                for name in names {
                    let (kind, mime) = media_kind(&name);
                    // Names a note references may still be odd; never
                    // resolve one outside the media folder.
                    let data = if check_media_name("filenames", &name).is_ok() {
                        store.read_media(&name)?
                    } else {
                        None
                    };
                    let mut out = MediaFileOut {
                        filename: name.clone(),
                        kind: kind.to_string(),
                        mime_type: mime.to_string(),
                        bytes: data.as_ref().map(|d| d.len() as u64),
                        data_base64: None,
                        skipped: None,
                    };
                    match data {
                        None => out.skipped = Some("missing from the media folder".into()),
                        Some(d) if d.len() > MAX_MEDIA_BYTES => out.skipped = Some("over 20 MB".into()),
                        Some(d) if d.len() > budget => out.skipped = Some("over this call's 30 MB budget; ask for it alone".into()),
                        Some(d) => {
                            budget -= d.len();
                            out.data_base64 = Some(BASE64.encode(&d));
                        }
                    }
                    lines.push(match (&out.skipped, out.bytes) {
                        (Some(why), _) => format!("{name} ({kind}): not returned — {why}"),
                        (None, Some(b)) => format!("{name} ({kind}, {mime}, {b} bytes)"),
                        (None, None) => format!("{name} ({kind})"),
                    });
                    files.push(out);
                }
                let text = if lines.is_empty() {
                    "no media referenced".to_string()
                } else {
                    lines.join("\n")
                };
                Ok((ViewMediaOut { files }, text))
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
