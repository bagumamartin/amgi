//! Guards the hand-copied numeric `(service, method)` constants in
//! [`crate::store_backend`] against the vendored anki-upstream proto catalog.
//!
//! Upstream derives those indices at build time in `rslib/proto_gen`
//! (`get_services()`): a service's index is its index in the descriptor pool,
//! and a method's index within a `Backend*Service` is its proto index — with
//! collection-service methods delegated onto the backend service shifted past
//! that service's backend-native methods (the "six backend-native methods"
//! offset for `BackendCollectionService`). The generated
//! `run_service_method` match arms use exactly those indices, so this module
//! recomputes them with the very same `get_services()` call over the same
//! `anki_descriptors.bin` the build wrote. If an anki-upstream update shifts
//! any index, the test here fails and names the wrong pair instead of the
//! `rpc()` calls silently dispatching to a neighbouring RPC.

use std::path::PathBuf;
use std::sync::LazyLock;

use anki_proto_gen::get_services;
use anki_proto_gen::BackendService;
use prost_reflect::DescriptorPool;

use crate::store_backend as sb;

/// The `FileDescriptorSet` that anki_proto's build script writes to
/// `OUT_DIR/../../anki_descriptors.bin` (the same file rslib's build script
/// reads to generate `backend.rs`).
fn descriptors_path() -> PathBuf {
    // Test binary: <target>/<profile>/deps/<name>-<hash>.
    if let Some(profile_dir) = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(|deps| deps.to_path_buf()))
        .and_then(|deps| deps.parent().map(|profile| profile.to_path_buf()))
    {
        let candidate = profile_dir.join("build/anki_descriptors.bin");
        if candidate.exists() {
            return candidate;
        }
    }
    if let Ok(path) = std::env::var("DESCRIPTORS_BIN") {
        return PathBuf::from(path);
    }
    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    for rel in [
        "target/debug/build/anki_descriptors.bin",
        "../target/debug/build/anki_descriptors.bin",
    ] {
        let candidate = manifest.join(rel);
        if candidate.exists() {
            return candidate;
        }
    }
    panic!("anki_descriptors.bin not found; build the workspace once so anki_proto's build script writes it");
}

/// The backend services exactly as anki-upstream's build enumerates them.
fn backend_services() -> &'static [BackendService] {
    static SERVICES: LazyLock<Vec<BackendService>> = LazyLock::new(|| {
        let bytes = std::fs::read(descriptors_path()).expect("read anki_descriptors.bin");
        let pool = DescriptorPool::decode(bytes.as_slice()).expect("decode FileDescriptorSet");
        let (_, backend_services) = get_services(&pool);
        backend_services
    });
    &SERVICES
}

/// Check that `Backend::run_service_method(service, method, ..)` dispatches
/// to `backend_service`.`proto_method` — i.e. the numeric pair really is that
/// upstream RPC, and not a neighbouring index that happens to sit there.
/// Returns `Err` with a message naming the wrong pair when it does not.
pub(crate) fn check_resolves_to(
    service: u32,
    method: u32,
    backend_service: &str,
    proto_method: &str,
) -> Result<(), String> {
    let services = backend_services();
    let svc = services
        .iter()
        .find(|s| s.name == backend_service)
        .ok_or_else(|| format!("no backend service named {backend_service} in the descriptor pool"))?;
    if svc.index as u32 != service {
        return Err(format!(
            "service constant {service} is not the pool index of {backend_service} (upstream: {})",
            svc.index
        ));
    }
    let intended = svc
        .all_methods()
        .find(|m| m.proto.name() == proto_method)
        .ok_or_else(|| format!("{backend_service} has no method {proto_method} in the descriptors"))?;
    if intended.index as u32 == method {
        return Ok(());
    }
    let actual = svc.all_methods().find(|m| m.index as u32 == method);
    let detail = match actual {
        Some(m) => format!(
            "({service}, {method}) actually dispatches to {}.{}",
            svc.name,
            m.proto.name()
        ),
        None => format!("({service}, {method}) matches no method of {backend_service}"),
    };
    Err(format!(
        "run_service_method({service}, {method}) does not reach {backend_service}.{proto_method}: \
         upstream index for {backend_service}.{proto_method} is ({}, {}); {detail}",
        svc.index, intended.index
    ))
}

#[test]
fn store_backend_service_method_constants_match_upstream_proto_indices() {
    // One row per numeric constant in store_backend.rs: (service const,
    // method const, backend service, proto rpc name).
    let entries: &[(u32, u32, &str, &str)] = &[
        (sb::COLLECTION, sb::M_CREATE_BACKUP, "BackendCollectionService", "CreateBackup"),
        (sb::COLLECTION, sb::M_GET_UNDO_STATUS, "BackendCollectionService", "GetUndoStatus"),
        (sb::COLLECTION, sb::M_UNDO, "BackendCollectionService", "Undo"),
        (sb::CARDS, sb::M_GET_CARD, "BackendCardsService", "GetCard"),
        (sb::CARDS, sb::M_SET_FLAG, "BackendCardsService", "SetFlag"),
        (sb::DECKS, sb::M_NEW_DECK, "BackendDecksService", "NewDeck"),
        (sb::DECKS, sb::M_ADD_DECK, "BackendDecksService", "AddDeck"),
        (sb::DECKS, sb::M_DECK_TREE, "BackendDecksService", "DeckTree"),
        (sb::DECKS, sb::M_REMOVE_DECKS, "BackendDecksService", "RemoveDecks"),
        (sb::DECKS, sb::M_RENAME_DECK, "BackendDecksService", "RenameDeck"),
        (sb::CONFIG, sb::M_GET_CONFIG_JSON, "BackendConfigService", "GetConfigJson"),
        (
            sb::CONFIG,
            sb::M_SET_CONFIG_JSON_NO_UNDO,
            "BackendConfigService",
            "SetConfigJsonNoUndo",
        ),
        (
            sb::CARD_RENDERING,
            sb::M_RENDER_EXISTING_CARD,
            "BackendCardRenderingService",
            "RenderExistingCard",
        ),
        (sb::NOTES, sb::M_NEW_NOTE, "BackendNotesService", "NewNote"),
        (sb::NOTES, sb::M_ADD_NOTE, "BackendNotesService", "AddNote"),
        (sb::NOTES, sb::M_UPDATE_NOTES, "BackendNotesService", "UpdateNotes"),
        (sb::NOTES, sb::M_GET_NOTE, "BackendNotesService", "GetNote"),
        (sb::NOTES, sb::M_REMOVE_NOTES, "BackendNotesService", "RemoveNotes"),
        (sb::NOTES, sb::M_CARDS_OF_NOTE, "BackendNotesService", "CardsOfNote"),
        (sb::NOTETYPES, sb::M_GET_NOTETYPE, "BackendNotetypesService", "GetNotetype"),
        (
            sb::NOTETYPES,
            sb::M_GET_NOTETYPE_NAMES,
            "BackendNotetypesService",
            "GetNotetypeNames",
        ),
        (
            sb::NOTETYPES,
            sb::M_GET_NOTETYPE_ID_BY_NAME,
            "BackendNotetypesService",
            "GetNotetypeIdByName",
        ),
        (sb::SEARCH, sb::M_SEARCH_CARDS, "BackendSearchService", "SearchCards"),
        (sb::SEARCH, sb::M_SEARCH_NOTES, "BackendSearchService", "SearchNotes"),
        (sb::STATS, sb::M_GRAPHS, "BackendStatsService", "Graphs"),
        (sb::MEDIA, sb::M_CHECK_MEDIA, "BackendMediaService", "CheckMedia"),
        (sb::MEDIA, sb::M_ADD_MEDIA_FILE, "BackendMediaService", "AddMediaFile"),
        (sb::MEDIA, sb::M_TRASH_MEDIA_FILES, "BackendMediaService", "TrashMediaFiles"),
        (sb::MEDIA, sb::M_EXTRACT_MEDIA_FILES, "BackendMediaService", "ExtractMediaFiles"),
        (sb::MEDIA, sb::M_GET_ABSOLUTE_MEDIA_PATH, "BackendMediaService", "GetAbsoluteMediaPath"),
        (sb::TAGS, sb::M_ADD_NOTE_TAGS, "BackendTagsService", "AddNoteTags"),
        (sb::TAGS, sb::M_REMOVE_NOTE_TAGS, "BackendTagsService", "RemoveNoteTags"),
    ];
    let mut failures: Vec<String> = Vec::new();
    for &(service, method, backend_service, proto_method) in entries {
        if let Err(msg) = check_resolves_to(service, method, backend_service, proto_method) {
            failures.push(msg);
        }
    }
    assert!(
        failures.is_empty(),
        "{} of {} run_service_method constants do not resolve to their intended upstream method:\n{}",
        failures.len(),
        entries.len(),
        failures.join("\n")
    );
}
