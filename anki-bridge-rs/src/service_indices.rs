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

// ---------------------------------------------------------------------------
// Swift ServiceCatalog parity
//
// Parses ../Sources/AnkiProtoBridge/ServiceCatalog.swift as text and checks
// every `ServiceID` / `*Method` constant against the same `get_services()`
// oracle as the test above. Name mapping:
//   ServiceID.<id>        -> "Backend" + PascalCase(<id>) + "Service"
//   <Enum>Method          -> ServiceID.<camelFirst(Enum minus "Method")>
//   <const> (lowerCamel)  -> proto rpc matched case-insensitively against
//                            BackendService::all_methods() (handles CSV/Csv,
//                            JSON/Json, FSRS/Fsrs acronym spelling)
// Exceptions (listed explicitly below): ServiceID aux/tools (Amgi-local,
// checked against this crate's own dispatch) and CollectionOpsMethod.
// ---------------------------------------------------------------------------

struct SwiftConst {
    name: String,
    value: u32,
}

struct SwiftEnum {
    name: String,
    /// `///` doc lines that preceded the `enum` keyword.
    doc: String,
    consts: Vec<SwiftConst>,
}

fn parse_swift_catalog(src: &str) -> Vec<SwiftEnum> {
    use regex::Regex;
    let enum_re = Regex::new(r"^enum\s+(\w+)\s*\{").unwrap();
    let const_re = Regex::new(r"^static\s+let\s+(\w+)\s*:\s*UInt32\s*=\s*(\d+)\s*$").unwrap();
    let mut enums = Vec::new();
    let mut pending_doc = String::new();
    let mut cur: Option<SwiftEnum> = None;
    let mut const_doc = String::new();
    for line in src.lines() {
        let t = line.trim();
        if let Some(caps) = enum_re.captures(t) {
            cur = Some(SwiftEnum {
                name: caps[1].to_string(),
                doc: pending_doc.trim().to_string(),
                consts: Vec::new(),
            });
            pending_doc.clear();
            const_doc.clear();
        } else if t.starts_with("///") {
            let line_doc = t.trim_start_matches("///").trim();
            if cur.is_some() {
                const_doc.push_str(line_doc);
                const_doc.push(' ');
            } else {
                pending_doc.push_str(line_doc);
                pending_doc.push(' ');
            }
        } else if let Some(caps) = const_re.captures(t) {
            if let Some(e) = cur.as_mut() {
                e.consts.push(SwiftConst {
                    name: caps[1].to_string(),
                    value: caps[2].parse().expect("u32 literal"),
                });
            }
            const_doc.clear();
        } else if t == "}" {
            if let Some(e) = cur.take() {
                enums.push(e);
            }
            const_doc.clear();
        }
    }
    enums
}

fn pascal_first(s: &str) -> String {
    let mut chars = s.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
        None => String::new(),
    }
}

fn camel_first(s: &str) -> String {
    let mut chars = s.chars();
    match chars.next() {
        Some(first) => first.to_lowercase().collect::<String>() + chars.as_str(),
        None => String::new(),
    }
}

#[test]
fn swift_service_catalog_constants_match_upstream_proto_indices() {
    use regex::Regex;

    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let swift_path = manifest.join("../Sources/AnkiProtoBridge/ServiceCatalog.swift");
    let swift_src = std::fs::read_to_string(&swift_path)
        .unwrap_or_else(|e| panic!("cannot read {}: {e}", swift_path.display()));
    let enums = parse_swift_catalog(&swift_src);
    let services = backend_services();

    // --- explicit name-mapping exceptions ---
    // Method enums whose ServiceID key is not the mechanical
    // "<Enum>Method -> ServiceID.<camelFirst(Enum - Method)>" rule:
    //   CollectionOpsMethod -> ServiceID.collection (doc comment names
    //   BackendCollectionService; the FFI addresses it through the backend
    //   service so the delegated methods sit past its backend-native ones).
    let method_enum_service_override: &[(&str, &str)] = &[("CollectionOpsMethod", "collection")];
    // Method constants whose lowerCamel name does not PascalCase to the proto
    // rpc name (explicit exceptions; matched by exact proto name instead):
    //   DecksMethod.getDeckTree -> DeckTree (proto has DeckTree/DeckTreeLegacy, no GetDeckTree)
    //   SchedulerMethod.restoreBuriedAndSuspended -> RestoreBuriedAndSuspendedCards
    let method_rpc_override: &[(&str, &str)] = &[
        ("DecksMethod.getDeckTree", "DeckTree"),
        ("SchedulerMethod.restoreBuriedAndSuspended", "RestoreBuriedAndSuspendedCards"),
    ];
    // src/lib.rs handle_aux_method dispatch arms, by handler path, mapped to
    // the Swift AuxMethod constant they serve (checked against the crate's
    // own dispatch, not the proto pool).
    let aux_handler_to_swift: &[(&str, &str)] = &[
        ("aux_find_dupes_exact", "findDupesExact"),
        ("package::inspect", "inspectAnkiPackage"),
        ("mnemosyne::inspect", "inspectMnemosyne"),
        ("mnemosyne::import_mnemosyne", "importMnemosyne"),
        ("reader_notes::reader_notes", "readerNotes"),
        ("review_times::review_times", "reviewTimes"),
        ("study_ledger::study_ledger", "studyLedger"),
        ("review_ahead::review_ahead", "reviewAhead"),
    ];

    let service_id = enums
        .iter()
        .find(|e| e.name == "ServiceID")
        .expect("enum ServiceID in ServiceCatalog.swift");
    let mut id_value: std::collections::HashMap<&str, u32> = std::collections::HashMap::new();
    for c in &service_id.consts {
        id_value.insert(c.name.as_str(), c.value);
    }

    let mut failures: Vec<String> = Vec::new();
    let mut ok: Vec<String> = Vec::new();
    let mut name_exceptions: Vec<String> = Vec::new();

    let service_at = |idx: u32| -> String {
        services
            .iter()
            .find(|s| s.index as u32 == idx)
            .map(|s| s.name.clone())
            .unwrap_or_else(|| format!("no backend service at pool index {idx}"))
    };
    let describe_dispatch = |service: u32, method: u32| -> String {
        match services.iter().find(|s| s.index as u32 == service) {
            None => format!("no backend service at pool index {service}"),
            Some(svc) => match svc.all_methods().find(|m| m.index as u32 == method) {
                Some(m) => format!("{}.{}", svc.name, m.proto.name()),
                None => format!("{} (it has no method at index {method})", svc.name),
            },
        }
    };

    // 1) every ServiceID constant: value must equal the pool index of the
    //    upstream Backend*Service it names (aux/tools: the crate's own id).
    for c in &service_id.consts {
        if c.name == "aux" || c.name == "tools" {
            let (expected, label) = if c.name == "aux" {
                (crate::AUX_SERVICE_ID, "crate::AUX_SERVICE_ID")
            } else {
                (crate::TOOLS_SERVICE_ID, "crate::TOOLS_SERVICE_ID")
            };
            name_exceptions.push(format!(
                "ServiceID.{} is not an upstream RPC; checked against {label} in src/lib.rs",
                c.name
            ));
            if c.value == expected {
                ok.push(format!(
                    "ServiceID.{} = {} -> {label} (Amgi-local service, not in the proto pool)",
                    c.name, c.value
                ));
            } else {
                failures.push(format!(
                    "ServiceID.{} = {} but anki-bridge-rs intercepts this service at {label} = {expected}; service {} never reaches the engine",
                    c.name, c.value, c.value
                ));
            }
            continue;
        }
        let svc_name = format!("Backend{}Service", pascal_first(&c.name));
        match services.iter().find(|s| s.name == svc_name) {
            None => failures.push(format!(
                "ServiceID.{} = {}: no backend service named {svc_name} exists in the upstream descriptor pool",
                c.name, c.value
            )),
            Some(svc) => {
                if svc.index as u32 == c.value {
                    ok.push(format!(
                        "ServiceID.{} = {} -> {svc_name} (pool index {})",
                        c.name, c.value, svc.index
                    ));
                } else {
                    failures.push(format!(
                        "ServiceID.{} = {} but {svc_name} has pool index {}; a call with service {} dispatches into {}",
                        c.name,
                        c.value,
                        svc.index,
                        c.value,
                        service_at(c.value)
                    ));
                }
            }
        }
    }

    // 2) every *Method enum: service from the override table or the
    //    mechanical rule (cross-checked against the enum's doc comment);
    //    method value must equal the upstream rpc index.
    for e in enums.iter().filter(|e| e.name != "ServiceID") {
        let mechanical = camel_first(e.name.strip_suffix("Method").unwrap_or(&e.name));
        let svc_key = match method_enum_service_override.iter().find(|(n, _)| *n == e.name) {
            Some((_, key)) => {
                name_exceptions.push(format!(
                    "{} -> ServiceID.{key} (explicit override; mechanical rule would give ServiceID.{mechanical})",
                    e.name
                ));
                (*key).to_string()
            }
            None => mechanical.clone(),
        };
        // cross-check a doc comment that names a Backend*Service
        if let Some(caps) = Regex::new(r"Backend(\w+)Service").unwrap().captures(&e.doc) {
            let doc_svc = format!("Backend{}Service", &caps[1]);
            let derived = format!("Backend{}Service", pascal_first(&svc_key));
            if doc_svc != derived {
                failures.push(format!(
                    "{} doc comment names {} but the enum maps to ServiceID.{} = {}",
                    e.name, doc_svc, svc_key, derived
                ));
            }
        }
        let svc_id = *id_value
            .get(svc_key.as_str())
            .unwrap_or_else(|| panic!("enum {}: no ServiceID.{svc_key} constant", e.name));

        if svc_key == "aux" {
            // Amgi-local aux service: check against this crate's own dispatch
            // (src/lib.rs handle_aux_method match arms).
            let lib_rs = std::fs::read_to_string(manifest.join("src/lib.rs")).expect("read src/lib.rs");
            let start = lib_rs.find("fn handle_aux_method").expect("handle_aux_method");
            let body_end = lib_rs[start..]
                .find("\n}\n")
                .map(|i| start + i)
                .unwrap_or(lib_rs.len());
            let arm_re = Regex::new(r"(\d+)\s*=>\s*([A-Za-z_][A-Za-z0-9_:]*)\(").unwrap();
            let arms: Vec<(u32, String)> = arm_re
                .captures_iter(&lib_rs[start..body_end])
                .map(|c| (c[1].parse().unwrap(), c[2].to_string()))
                .collect();
            for c in &e.consts {
                let Some((handler, _)) = aux_handler_to_swift
                    .iter()
                    .find(|(_, swift)| *swift == c.name)
                else {
                    failures.push(format!(
                        "{}.{}: no entry in aux_handler_to_swift, cannot check against src/lib.rs",
                        e.name, c.name
                    ));
                    continue;
                };
                match arms.iter().find(|(_, h)| h.as_str() == *handler) {
                    None => failures.push(format!(
                        "{}.{} = {}: src/lib.rs handle_aux_method has no arm for handler {handler}",
                        e.name, c.name, c.value
                    )),
                    Some((num, _)) => {
                        if *num == c.value {
                            ok.push(format!(
                                "{}.{} = {} -> handle_aux_method arm {} => {} (Amgi-local aux service {})",
                                e.name, c.name, c.value, num, handler, crate::AUX_SERVICE_ID
                            ));
                        } else {
                            failures.push(format!(
                                "{}.{} = {} but src/lib.rs handle_aux_method dispatches {} at method {}; (aux {}, {}) runs {}, the intended call is (aux {}, {})",
                                e.name, c.name, c.value, handler, num, crate::AUX_SERVICE_ID, c.value, handler, crate::AUX_SERVICE_ID, num
                            ));
                        }
                    }
                }
            }
            continue;
        }
        if svc_key == "tools" {
            // Amgi-local tools service: check against src/tools_service.rs.
            for c in &e.consts {
                let expected = match c.name.as_str() {
                    "list" => crate::tools_service::TOOLS_METHOD_LIST,
                    "call" => crate::tools_service::TOOLS_METHOD_CALL,
                    other => {
                        failures.push(format!(
                            "{}.{}: no mapping to a TOOLS_METHOD_* const in src/tools_service.rs",
                            e.name, other
                        ));
                        continue;
                    }
                };
                if c.value == expected {
                    ok.push(format!(
                        "{}.{} = {} -> src/tools_service.rs method {expected} (Amgi-local tools service {})",
                        e.name, c.name, c.value, crate::TOOLS_SERVICE_ID
                    ));
                } else {
                    failures.push(format!(
                        "{}.{} = {} but src/tools_service.rs dispatches this method at {expected}; ({}, {}) falls into its unknown-method arm",
                        e.name, c.name, c.value, crate::TOOLS_SERVICE_ID, c.value
                    ));
                }
            }
            continue;
        }

        let svc_name = format!("Backend{}Service", pascal_first(&svc_key));
        let Some(svc) = services.iter().find(|s| s.name == svc_name) else {
            failures.push(format!(
                "{}: backend service {svc_name} (from ServiceID.{svc_key} = {svc_id}) not in the pool",
                e.name
            ));
            continue;
        };
        for c in &e.consts {
            let key = format!("{}.{}", e.name, c.name);
            if let Some((_, proto_override)) = method_rpc_override.iter().find(|(k, _)| *k == key) {
                name_exceptions.push(format!(
                    "{} -> {}.{} (explicit override; naive PascalCase would be {})",
                    key, svc_name, proto_override, pascal_first(&c.name)
                ));
                let Some(m) = svc.all_methods().find(|m| m.proto.name() == *proto_override) else {
                    failures.push(format!(
                        "{} = {}: override target {}.{} not in the pool",
                        key, c.value, svc_name, proto_override
                    ));
                    continue;
                };
                let proto = m.proto.name();
                if m.index as u32 == c.value {
                    ok.push(format!(
                        "{}.{} = {} -> {}.{} (upstream index {})",
                        e.name, c.name, c.value, svc_name, proto, m.index
                    ));
                } else {
                    failures.push(format!(
                        "{}.{} = {} (ServiceID.{} = {}): {}.{} has upstream index {}; ({}, {}) actually dispatches to {}",
                        e.name, c.name, c.value, svc_key, svc_id, svc_name, proto, m.index, svc_id, c.value,
                        describe_dispatch(svc_id, c.value)
                    ));
                }
                continue;
            }
            let want = c.name.to_lowercase();
            let matches: Vec<_> = svc
                .all_methods()
                .filter(|m| m.proto.name().to_lowercase() == want)
                .collect();
            match matches.as_slice() {
                [] => {
                    let rpcs: Vec<&str> = svc.all_methods().map(|m| m.proto.name()).collect();
                    failures.push(format!(
                        "{}.{} = {} (ServiceID.{} = {}): no rpc of {} matches '{}' case-insensitively; {} rpcs: {}",
                        e.name, c.name, c.value, svc_key, svc_id, svc_name, want, svc_name, rpcs.join(", ")
                    ));
                }
                [m] => {
                    let proto = m.proto.name();
                    if proto != pascal_first(&c.name) {
                        name_exceptions.push(format!(
                            "{}.{} -> {}.{} (differs from naive PascalCase {})",
                            e.name, c.name, svc_name, proto, pascal_first(&c.name)
                        ));
                    }
                    if m.index as u32 == c.value {
                        ok.push(format!(
                            "{}.{} = {} -> {svc_name}.{proto} (upstream index {})",
                            e.name, c.name, c.value, m.index
                        ));
                    } else {
                        failures.push(format!(
                            "{}.{} = {} (ServiceID.{} = {}): {}.{} has upstream index {}; ({}, {}) actually dispatches to {}",
                            e.name, c.name, c.value, svc_key, svc_id, svc_name, proto, m.index, svc_id, c.value,
                            describe_dispatch(svc_id, c.value)
                        ));
                    }
                }
                _ => failures.push(format!(
                    "{}.{} = {}: ambiguous rpc match in {svc_name}",
                    e.name, c.name, c.value
                )),
            }
        }
    }

    println!("parsed {} enums / {} ServiceID + method constants from {}",
        enums.len(),
        enums.iter().map(|e| e.consts.len()).sum::<usize>(),
        swift_path.display());
    for line in &ok {
        println!("ok    {line}");
    }
    for line in &name_exceptions {
        println!("name-exception  {line}");
    }
    assert!(
        failures.is_empty(),
        "{} Swift ServiceCatalog constant(s) do not match the upstream proto indices / crate dispatch:\n{}",
        failures.len(),
        failures.join("\n")
    );
}
