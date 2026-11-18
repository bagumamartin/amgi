//! Guards the hand-copied numeric `(service, method)` constants passed to
//! `Backend::run_service_method` (directly, or via [`super::engine_call`])
//! against the vendored anki-upstream proto catalog.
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
//! calls silently dispatching to a neighbouring RPC.

use std::path::PathBuf;
use std::sync::LazyLock;

use anki_proto_gen::get_services;
use anki_proto_gen::BackendService;
use prost_reflect::DescriptorPool;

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
fn aux_service_method_constants_match_upstream_proto_indices() {
    // One row per numeric (service, method) pair this crate passes to
    // Backend::run_service_method / engine_call: (service, method,
    // backend service, proto rpc name).
    let entries: &[(u32, u32, &str, &str)] = &[        // src/lib.rs — aux_find_dupes_exact / fetch_field_ord
        (29, 0, "BackendSearchService", "BuildSearchString"),
        (29, 2, "BackendSearchService", "SearchNotes"),
        (25, 6, "BackendNotesService", "GetNote"),
        (23, 6, "BackendNotetypesService", "GetNotetype"),
        // src/study_ledger.rs
        (
            crate::study_ledger::CONFIG,
            crate::study_ledger::GET_CONFIG_JSON,
            "BackendConfigService",
            "GetConfigJson",
        ),
        (
            crate::study_ledger::DECKS,
            crate::study_ledger::GET_DECK,
            "BackendDecksService",
            "GetDeck",
        ),
        (
            crate::study_ledger::DECK_CONFIG,
            crate::study_ledger::GET_DECK_CONFIG,
            "BackendDeckConfigService",
            "GetDeckConfig",
        ),
        (
            crate::study_ledger::DECKS,
            crate::study_ledger::GET_DECK_NAMES,
            "BackendDecksService",
            "GetDeckNames",
        ),
        (
            crate::study_ledger::SCHEDULER,
            crate::study_ledger::SCHED_TIMING_TODAY,
            "BackendSchedulerService",
            "SchedTimingToday",
        ),
        // literals in the study_ledger.rs / reader_notes.rs / tools_service.rs tests
        (3, 0, "BackendCollectionService", "OpenCollection"),
        (25, 0, "BackendNotesService", "NewNote"),
        (25, 1, "BackendNotesService", "AddNote"),
        (13, 3, "BackendSchedulerService", "GetQueuedCards"),
        (13, 4, "BackendSchedulerService", "AnswerCard"),
        (crate::study_ledger::DECKS, 4, "BackendDecksService", "DeckTree"),
        // src/review_times.rs and src/review_ahead.rs
        (29, 1, "BackendSearchService", "SearchCards"),
        // src/reader_notes.rs
        (29, 2, "BackendSearchService", "SearchNotes"),
        (23, 6, "BackendNotetypesService", "GetNotetype"),
        // src/mnemosyne.rs
        (39, 10, "BackendImportExportService", "ImportJsonString"),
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
