//! Manifest snapshot test: `manifest.json` (checked in next to this crate) is
//! the exported tool manifest. The test fails when the manifest drifts from
//! the code. Regenerate with `IJUKA_UPDATE_MANIFEST=1 cargo test -p ijuka-tools`.

use std::path::PathBuf;

#[test]
fn manifest_matches_checked_in_snapshot() {
    let manifest = ijuka_tools::manifest_json();
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("manifest.json");
    if std::env::var("IJUKA_UPDATE_MANIFEST").is_ok() {
        std::fs::write(&path, &manifest).unwrap();
    }
    let expected = std::fs::read(&path).expect("manifest.json missing; run with IJUKA_UPDATE_MANIFEST=1");
    assert_eq!(
        String::from_utf8(manifest.clone()).unwrap(),
        String::from_utf8(expected).unwrap(),
        "manifest.json drifted from the tool registry; run with IJUKA_UPDATE_MANIFEST=1 to regenerate"
    );

    // sanity: 28 tools, each with the required manifest fields
    let v: serde_json::Value = serde_json::from_slice(&manifest).unwrap();
    let tools = v["tools"].as_array().unwrap();
    assert_eq!(tools.len(), 28);
    for t in tools {
        for key in ["name", "description", "input_schema", "output_schema", "effect", "portable", "tier"] {
            assert!(t.get(key).is_some(), "tool {} missing {key}", t["name"]);
        }
    }
}
