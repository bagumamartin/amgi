//! Per-tool tests against a fixture collection: happy path, bad input,
//! tier denial (write/destructive tools), and stale-note conflicts (note
//! writes). Run with `cargo test -p ijuka-tools`.

mod common;

use common::*;
use ijuka_tools::{ColStore, Status, Tier, ToolError};
use serde_json::json;

// ---------------------------------------------------------------- guidance

#[test]
fn ijuka_happy_and_bad_input() {
    let mut f = fixture();
    let mut s = f.store();
    let r = call_ok(&mut s, "ijuka", json!({}), Tier::Read);
    assert_eq!(r.status, Status::Ok);
    assert!(r.structured["instructions"].as_str().unwrap().contains("Ijuka"));
    assert!(r.text.contains("Ijuka"));
    assert_invalid_input(&call_err(&mut s, "ijuka", json!({"bogus": 1}), Tier::Read), "");
}

#[test]
fn ijuka_guide_happy_and_bad_input() {
    let mut f = fixture();
    let mut s = f.store();
    let r = call_ok(&mut s, "ijuka_guide", json!({}), Tier::Read);
    assert!(r.structured["guide"].as_str().unwrap().contains("agent guide"));
    assert_invalid_input(&call_err(&mut s, "ijuka_guide", json!({"x": 2}), Tier::Read), "");
}

// ---------------------------------------------------------------- decks

#[test]
fn deck_tree_happy_and_bad_input() {
    let mut f = fixture();
    f.add_basic_note("hello", "world");
    let mut s = f.store();
    let r = call_ok(&mut s, "deck_tree", json!({}), Tier::Read);
    let names: Vec<&str> = r.structured["decks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|d| d["name"].as_str().unwrap())
        .collect();
    assert!(names.contains(&"Default"), "names: {names:?}");
    assert!(r.text.contains("Default"));
    assert_invalid_input(&call_err(&mut s, "deck_tree", json!({"bogus": true}), Tier::Read), "");
}

#[test]
fn collection_status_happy_and_bad_input() {
    let mut f = fixture();
    let mut s = f.store();
    let r = call_ok(&mut s, "collection_status", json!({}), Tier::Read);
    assert_eq!(r.structured["open"], true);
    assert_eq!(r.structured["tier"], "read");
    assert!(r.structured["collection_path"].as_str().unwrap().contains("collection.anki2"));
    assert_invalid_input(&call_err(&mut s, "collection_status", json!({"bogus": 1}), Tier::Read), "");
}

#[test]
fn deck_counts_happy_bad_and_not_found() {
    let mut f = fixture();
    f.add_basic_note("hello", "world");
    let mut s = f.store();
    let r = call_ok(&mut s, "deck_counts", json!({"deck": "Default"}), Tier::Read);
    assert_eq!(r.structured["name"], "Default");
    assert_eq!(r.structured["new_count"], 1);
    // by numeric id
    let r = call_ok(&mut s, "deck_counts", json!({"deck": "1"}), Tier::Read);
    assert_eq!(r.structured["deck_id"], 1);
    // unknown deck → NotFound
    assert_eq!(call_err(&mut s, "deck_counts", json!({"deck": "Nope"}), Tier::Read), ToolError::NotFound);
    // wrong type → invalid input
    assert_invalid_input(&call_err(&mut s, "deck_counts", json!({"deck": 5}), Tier::Read), "args");
}

#[test]
fn create_deck_plan_commit_and_tier_denial() {
    let mut f = fixture();
    let mut s = f.store();
    // tier denial: write tool at read tier
    let e = call_err(&mut s, "create_deck", json!({"name": "New Deck"}), Tier::Read);
    assert!(matches!(e, ToolError::Denied { .. }), "{e:?}");
    // bad input: missing name
    assert_invalid_input(&call_err(&mut s, "create_deck", json!({}), Tier::Write), "args");
    // plan → proposed, no deck yet
    let args = json!({"name": "New Deck"});
    let p = plan(&mut s, "create_deck", args.clone(), Tier::Write);
    assert!(p.structured["deck_id"].is_null());
    assert!(p.text.contains("will create deck 'New Deck'"));
    // commit → deck exists
    let c = commit_ok(&mut s, "create_deck", args.clone(), Tier::Write, &p.plan_token.unwrap());
    assert_eq!(c.status, Status::Committed);
    assert!(c.structured["deck_id"].is_number());
    let r = call_ok(&mut s, "deck_counts", json!({"deck": "New Deck"}), Tier::Read);
    assert_eq!(r.structured["name"], "New Deck");
}

#[test]
fn rename_deck_plan_commit_denial_and_not_found() {
    let mut f = fixture();
    let mut s = f.store();
    let args = json!({"name": "Old"});
    let p = plan(&mut s, "create_deck", args.clone(), Tier::Write);
    commit_ok(&mut s, "create_deck", args, Tier::Write, &p.plan_token.unwrap());

    assert!(matches!(
        call_err(&mut s, "rename_deck", json!({"deck": "Old", "new_name": "New"}), Tier::Read),
        ToolError::Denied { .. }
    ));
    assert_eq!(
        call_err(&mut s, "rename_deck", json!({"deck": "Missing", "new_name": "New"}), Tier::Write),
        ToolError::NotFound
    );
    let args = json!({"deck": "Old", "new_name": "New"});
    let p = plan(&mut s, "rename_deck", args.clone(), Tier::Write);
    assert_eq!(p.structured["old_name"], "Old");
    let c = commit_ok(&mut s, "rename_deck", args, Tier::Write, &p.plan_token.unwrap());
    assert_eq!(c.structured["new_name"], "New");
    let r = call_ok(&mut s, "deck_counts", json!({"deck": "New"}), Tier::Read);
    assert_eq!(r.structured["name"], "New");
}

#[test]
fn delete_deck_destructive_flow() {
    let mut f = fixture();
    let nid = f.add_basic_note("a", "b");
    let mut s = f.store();
    let args = json!({"name": "Doomed"});
    let p = plan(&mut s, "create_deck", args.clone(), Tier::Write);
    let deck_id = commit_ok(&mut s, "create_deck", args, Tier::Write, &p.plan_token.unwrap())
        .structured["deck_id"]
        .as_i64()
        .unwrap();

    // move the note's card into the doomed deck via search+set? simpler: delete by name
    // tier denial: destructive at write tier
    let del = json!({"deck": "Doomed", "confirm": true});
    assert!(matches!(
        call_err(&mut s, "delete_deck", del.clone(), Tier::Write),
        ToolError::Denied { .. }
    ));
    // confirm=false → invalid input (even at full)
    assert_invalid_input(
        &call_err(&mut s, "delete_deck", json!({"deck": "Doomed", "confirm": false}), Tier::Full),
        "confirm",
    );
    // Default deck cannot be deleted
    assert_invalid_input(
        &call_err(&mut s, "delete_deck", json!({"deck": "Default", "confirm": true}), Tier::Full),
        "deck",
    );
    // plan at full tier
    let p = plan(&mut s, "delete_deck", del.clone(), Tier::Full);
    assert!(p.text.contains("destructive"));
    // commit → gone (checkpoint reported)
    let c = commit_ok(&mut s, "delete_deck", del, Tier::Full, &p.plan_token.unwrap());
    assert_eq!(c.status, Status::Committed);
    assert!(c.checkpoint.is_some(), "destructive commit must report a checkpoint");
    assert_eq!(
        call_err(&mut s, "deck_counts", json!({"deck": deck_id.to_string()}), Tier::Read),
        ToolError::NotFound
    );
    // the fixture note itself is untouched (its card is in Default)
    let r = call_ok(&mut s, "get_note", json!({"note_id": nid}), Tier::Read);
    assert_eq!(r.structured["note_id"], nid);
}

// ---------------------------------------------------------------- search & reads

#[test]
fn search_notes_happy_bad_and_invalid_query() {
    let mut f = fixture();
    f.add_basic_note("hello cat", "world");
    f.add_basic_note("dog", "cat");
    let mut s = f.store();
    let r = call_ok(&mut s, "search_notes", json!({"query": ""}), Tier::Read);
    assert_eq!(r.structured["total"], 2);
    // field search is exact-field in rslib; wildcards give substring matching
    let r = call_ok(&mut s, "search_notes", json!({"query": "front:*cat*"}), Tier::Read);
    assert_eq!(r.structured["total"], 1); // only "hello cat" contains cat in Front
    let r = call_ok(&mut s, "search_notes", json!({"query": "front:dog"}), Tier::Read);
    assert_eq!(r.structured["total"], 1);
    assert_eq!(r.structured["notes"][0]["sort_field"], "dog");
    // limit
    let r = call_ok(&mut s, "search_notes", json!({"query": "", "limit": 1}), Tier::Read);
    assert_eq!(r.structured["shown"], 1);
    assert_eq!(r.structured["total"], 2);
    // bad input: wrong type
    assert_invalid_input(&call_err(&mut s, "search_notes", json!({"query": 3}), Tier::Read), "args");
    // invalid search syntax → invalid_input on query (engine SearchError, typed — no string matching)
    let e = call_err(&mut s, "search_notes", json!({"query": "is:"}), Tier::Read);
    assert_invalid_input(&e, "query");
}

#[test]
fn search_cards_happy_and_bad_input() {
    let mut f = fixture();
    let nid = f.add_basic_note("hello", "world");
    let mut s = f.store();
    let r = call_ok(&mut s, "search_cards", json!({"query": "nid:".to_string() + &nid.to_string()}), Tier::Read);
    assert_eq!(r.structured["total"], 1);
    let card = &r.structured["cards"][0];
    assert_eq!(card["state"], "new");
    assert_eq!(card["deck_name"], "Default");
    assert_eq!(card["flag"], 0);
    assert_invalid_input(&call_err(&mut s, "search_cards", json!({"query": []}), Tier::Read), "args");
}

#[test]
fn get_note_happy_not_found_and_bad_input() {
    let mut f = fixture();
    let nid = f.add_basic_note("hello", "world");
    let mut s = f.store();
    let r = call_ok(&mut s, "get_note", json!({"note_id": nid}), Tier::Read);
    assert_eq!(r.structured["notetype_name"], "Basic");
    let fields = r.structured["fields"].as_array().unwrap();
    assert_eq!(fields[0]["name"], "Front");
    assert_eq!(fields[0]["value"], "hello");
    assert_eq!(fields[1]["value"], "world");
    assert_eq!(r.structured["card_ids"].as_array().unwrap().len(), 1);
    assert_eq!(
        call_err(&mut s, "get_note", json!({"note_id": 999999}), Tier::Read),
        ToolError::NotFound
    );
    assert_invalid_input(&call_err(&mut s, "get_note", json!({"note_id": "x"}), Tier::Read), "args");
}

#[test]
fn get_card_happy_not_found_and_bad_input() {
    let mut f = fixture();
    let nid = f.add_basic_note("hello", "world");
    let mut s = f.store();
    let ids = s.search_card_ids(&format!("nid:{nid}")).unwrap();
    let cid = ids[0];
    let r = call_ok(&mut s, "get_card", json!({"card_id": cid}), Tier::Read);
    assert_eq!(r.structured["state"], "new");
    assert_eq!(r.structured["note_id"], nid);
    assert_eq!(r.structured["fields"][0]["value"], "hello");
    assert_eq!(
        call_err(&mut s, "get_card", json!({"card_id": 424242}), Tier::Read),
        ToolError::NotFound
    );
    assert_invalid_input(&call_err(&mut s, "get_card", json!({}), Tier::Read), "args");
}

// ---------------------------------------------------------------- notes

#[test]
fn notetypes_list_happy_and_bad_input() {
    let mut f = fixture();
    let mut s = f.store();
    let r = call_ok(&mut s, "notetypes_list", json!({}), Tier::Read);
    let nts = r.structured["notetypes"].as_array().unwrap();
    let basic = nts.iter().find(|n| n["name"] == "Basic").expect("Basic stock notetype");
    assert_eq!(basic["fields"].as_array().unwrap().len(), 2);
    assert_eq!(basic["is_cloze"], false);
    let cloze = nts.iter().find(|n| n["name"] == "Cloze").expect("Cloze stock notetype");
    assert_eq!(cloze["is_cloze"], true);
    assert_invalid_input(&call_err(&mut s, "notetypes_list", json!({"bogus": 1}), Tier::Read), "");
}

#[test]
fn add_note_plan_commit_denial_and_bad_input() {
    let mut f = fixture();
    let mut s = f.store();
    let args = json!({
        "notetype": "Basic",
        "deck": "Default",
        "fields": {"Front": "Q", "Back": "A"},
        "tags": ["test"]
    });
    // tier denial
    assert!(matches!(
        call_err(&mut s, "add_note", args.clone(), Tier::Read),
        ToolError::Denied { .. }
    ));
    // unknown notetype → NotFound
    assert_eq!(
        call_err(&mut s, "add_note", json!({"notetype": "Nope", "deck": "Default", "fields": {"Front": "x"}}), Tier::Write),
        ToolError::NotFound
    );
    // unknown field → invalid_input on fields
    assert_invalid_input(
        &call_err(&mut s, "add_note", json!({"notetype": "Basic", "deck": "Default", "fields": {"Nope": "x"}}), Tier::Write),
        "fields",
    );
    // all-empty fields → invalid_input
    assert_invalid_input(
        &call_err(&mut s, "add_note", json!({"notetype": "Basic", "deck": "Default", "fields": {"Front": ""}}), Tier::Write),
        "fields",
    );
    // happy: plan then commit
    let p = plan(&mut s, "add_note", args.clone(), Tier::Write);
    assert!(p.structured["note_id"].is_null());
    let c = commit_ok(&mut s, "add_note", args, Tier::Write, &p.plan_token.unwrap());
    let nid = c.structured["note_id"].as_i64().unwrap();
    assert!(nid > 0);
    let r = call_ok(&mut s, "get_note", json!({"note_id": nid}), Tier::Read);
    assert_eq!(r.structured["fields"][0]["value"], "Q");
    assert_eq!(r.structured["tags"][0], "test");
}

#[test]
fn update_note_fields_happy_stale_conflict_and_bad_input() {
    let mut f = fixture();
    let nid = f.add_basic_note("hello", "world");
    let args = json!({"note_id": nid, "fields": {"Back": "WORLD"}});

    let mut s = f.store();
    // tier denial
    assert!(matches!(
        call_err(&mut s, "update_note_fields", args.clone(), Tier::Read),
        ToolError::Denied { .. }
    ));
    // unknown field
    assert_invalid_input(
        &call_err(&mut s, "update_note_fields", json!({"note_id": nid, "fields": {"Nope": "x"}}), Tier::Write),
        "fields",
    );
    // missing note → NotFound
    assert_eq!(
        call_err(&mut s, "update_note_fields", json!({"note_id": 987654, "fields": {"Back": "x"}}), Tier::Write),
        ToolError::NotFound
    );
    // happy plan → commit
    let p = plan(&mut s, "update_note_fields", args.clone(), Tier::Write);
    assert_eq!(p.structured["changed_fields"][0], "Back");
    let c = commit_ok(&mut s, "update_note_fields", args.clone(), Tier::Write, &p.plan_token.unwrap());
    assert_eq!(c.status, Status::Committed);
    assert!(c.structured["mtime_secs"].is_number());
    let r = call_ok(&mut s, "get_note", json!({"note_id": nid}), Tier::Read);
    assert_eq!(r.structured["fields"][1]["value"], "WORLD");
    assert_eq!(r.structured["fields"][0]["value"], "hello", "unrelated field preserved");
    drop(s);

    // stale-note conflict: plan, change the note out of band, commit → Conflict
    let mut s = f.store();
    let p = plan(&mut s, "update_note_fields", args.clone(), Tier::Write);
    drop(s);
    cross_second_boundary();
    f.modify_note_out_of_band(nid, "changed elsewhere");
    let mut s = f.store();
    let e = commit(&mut s, "update_note_fields", args, Tier::Write, &p.plan_token.unwrap()).unwrap_err();
    assert_eq!(e, ToolError::Conflict);
}

#[test]
fn update_note_tags_happy_stale_and_bad_input() {
    let mut f = fixture();
    let nid = f.add_basic_note("hello", "world");
    let args = json!({"note_id": nid, "tags": ["a", "b"]});
    let mut s = f.store();
    assert!(matches!(
        call_err(&mut s, "update_note_tags", args.clone(), Tier::Read),
        ToolError::Denied { .. }
    ));
    let p = plan(&mut s, "update_note_tags", args.clone(), Tier::Write);
    let c = commit_ok(&mut s, "update_note_tags", args.clone(), Tier::Write, &p.plan_token.unwrap());
    assert_eq!(c.structured["tags"].as_array().unwrap().len(), 2);
    let r = call_ok(&mut s, "get_note", json!({"note_id": nid}), Tier::Read);
    assert_eq!(r.structured["tags"].as_array().unwrap().len(), 2);
    drop(s);
    // stale
    let mut s = f.store();
    let p = plan(&mut s, "update_note_tags", args.clone(), Tier::Write);
    drop(s);
    cross_second_boundary();
    f.modify_note_out_of_band(nid, "x");
    let mut s = f.store();
    assert_eq!(
        commit(&mut s, "update_note_tags", args, Tier::Write, &p.plan_token.unwrap()).unwrap_err(),
        ToolError::Conflict
    );
    // bad input
    assert_invalid_input(&call_err(&mut s, "update_note_tags", json!({"note_id": nid}), Tier::Write), "args");
}

#[test]
fn add_tags_happy_stale_denial_and_bad_input() {
    let mut f = fixture();
    let n1 = f.add_basic_note("a", "b");
    let n2 = f.add_basic_note("c", "d");
    let args = json!({"note_ids": [n1, n2], "tags": ["leech"]});
    let mut s = f.store();
    assert!(matches!(call_err(&mut s, "add_tags", args.clone(), Tier::Read), ToolError::Denied { .. }));
    // empty tags → invalid input
    assert_invalid_input(
        &call_err(&mut s, "add_tags", json!({"note_ids": [n1], "tags": []}), Tier::Write),
        "tags",
    );
    let p = plan(&mut s, "add_tags", args.clone(), Tier::Write);
    let c = commit_ok(&mut s, "add_tags", args.clone(), Tier::Write, &p.plan_token.unwrap());
    assert_eq!(c.structured["notes_updated"], 2);
    for nid in [n1, n2] {
        let r = call_ok(&mut s, "get_note", json!({"note_id": nid}), Tier::Read);
        assert!(r.structured["tags"].as_array().unwrap().contains(&json!("leech")));
    }
    drop(s);
    // stale conflict on one of the watched notes
    let mut s = f.store();
    let p = plan(&mut s, "add_tags", args.clone(), Tier::Write);
    drop(s);
    cross_second_boundary();
    f.modify_note_out_of_band(n1, "changed");
    let mut s = f.store();
    assert_eq!(
        commit(&mut s, "add_tags", args, Tier::Write, &p.plan_token.unwrap()).unwrap_err(),
        ToolError::Conflict
    );
}

#[test]
fn remove_tags_happy_stale_and_bad_input() {
    let mut f = fixture();
    let nid = f.add_basic_note("a", "b");
    let mut s = f.store();
    let add_args = json!({"note_ids": [nid], "tags": ["x", "y"]});
    let p = plan(&mut s, "add_tags", add_args.clone(), Tier::Write);
    commit_ok(&mut s, "add_tags", add_args, Tier::Write, &p.plan_token.unwrap());
    let args = json!({"note_ids": [nid], "tags": ["x"]});
    assert!(matches!(call_err(&mut s, "remove_tags", args.clone(), Tier::Read), ToolError::Denied { .. }));
    assert_invalid_input(
        &call_err(&mut s, "remove_tags", json!({"note_ids": [nid], "tags": []}), Tier::Write),
        "tags",
    );
    let p = plan(&mut s, "remove_tags", args.clone(), Tier::Write);
    commit_ok(&mut s, "remove_tags", args.clone(), Tier::Write, &p.plan_token.unwrap());
    let r = call_ok(&mut s, "get_note", json!({"note_id": nid}), Tier::Read);
    let tags = r.structured["tags"].as_array().unwrap();
    assert!(!tags.contains(&json!("x")));
    assert!(tags.contains(&json!("y")));
    // stale
    drop(s);
    let mut s = f.store();
    let p = plan(&mut s, "remove_tags", args.clone(), Tier::Write);
    drop(s);
    cross_second_boundary();
    f.modify_note_out_of_band(nid, "changed");
    let mut s = f.store();
    assert_eq!(
        commit(&mut s, "remove_tags", args, Tier::Write, &p.plan_token.unwrap()).unwrap_err(),
        ToolError::Conflict
    );
}

#[test]
fn set_card_flags_happy_denial_and_bad_input() {
    let mut f = fixture();
    let nid = f.add_basic_note("a", "b");
    let mut s = f.store();
    let cid = s.search_card_ids(&format!("nid:{nid}")).unwrap()[0];
    let args = json!({"card_ids": [cid], "flag": 3});
    assert!(matches!(call_err(&mut s, "set_card_flags", args.clone(), Tier::Read), ToolError::Denied { .. }));
    // flag out of range
    assert_invalid_input(
        &call_err(&mut s, "set_card_flags", json!({"card_ids": [cid], "flag": 9}), Tier::Write),
        "flag",
    );
    let p = plan(&mut s, "set_card_flags", args.clone(), Tier::Write);
    commit_ok(&mut s, "set_card_flags", args.clone(), Tier::Write, &p.plan_token.unwrap());
    let r = call_ok(&mut s, "search_cards", json!({"query": format!("nid:{nid}")}), Tier::Read);
    assert_eq!(r.structured["cards"][0]["flag"], 3);
    // clear with 0
    let args0 = json!({"card_ids": [cid], "flag": 0});
    let p = plan(&mut s, "set_card_flags", args0.clone(), Tier::Write);
    commit_ok(&mut s, "set_card_flags", args0, Tier::Write, &p.plan_token.unwrap());
    let r = call_ok(&mut s, "search_cards", json!({"query": format!("nid:{nid}")}), Tier::Read);
    assert_eq!(r.structured["cards"][0]["flag"], 0);
}

#[test]
fn delete_notes_destructive_stale_denial_and_not_found() {
    let mut f = fixture();
    let nid = f.add_basic_note("a", "b");
    let args = json!({"note_ids": [nid], "confirm": true});
    let mut s = f.store();
    // destructive at write tier → denied
    assert!(matches!(call_err(&mut s, "delete_notes", args.clone(), Tier::Write), ToolError::Denied { .. }));
    // confirm=false → invalid input
    assert_invalid_input(
        &call_err(&mut s, "delete_notes", json!({"note_ids": [nid], "confirm": false}), Tier::Full),
        "confirm",
    );
    // missing note → NotFound
    assert_eq!(
        call_err(&mut s, "delete_notes", json!({"note_ids": [555555], "confirm": true}), Tier::Full),
        ToolError::NotFound
    );
    // happy: plan + commit with checkpoint
    let p = plan(&mut s, "delete_notes", args.clone(), Tier::Full);
    let c = commit_ok(&mut s, "delete_notes", args.clone(), Tier::Full, &p.plan_token.unwrap());
    assert_eq!(c.status, Status::Committed);
    assert!(c.checkpoint.is_some());
    assert_eq!(c.structured["deleted"][0], nid);
    assert_eq!(
        call_err(&mut s, "get_note", json!({"note_id": nid}), Tier::Read),
        ToolError::NotFound
    );
    drop(s);
    // stale: plan, out-of-band change, commit → Conflict
    let nid2 = f.add_basic_note("x", "y");
    let args2 = json!({"note_ids": [nid2], "confirm": true});
    let mut s = f.store();
    let p = plan(&mut s, "delete_notes", args2.clone(), Tier::Full);
    drop(s);
    cross_second_boundary();
    f.modify_note_out_of_band(nid2, "changed");
    let mut s = f.store();
    assert_eq!(
        commit(&mut s, "delete_notes", args2, Tier::Full, &p.plan_token.unwrap()).unwrap_err(),
        ToolError::Conflict
    );
}

#[test]
fn undo_last_action_happy_and_bad_input() {
    let mut f = fixture();
    let mut s = f.store();
    // add a note through the tool so the undo stack has an entry
    let args = json!({"notetype": "Basic", "deck": "Default", "fields": {"Front": "Q", "Back": "A"}});
    let p = plan(&mut s, "add_note", args.clone(), Tier::Write);
    let c = commit_ok(&mut s, "add_note", args, Tier::Write, &p.plan_token.unwrap());
    let nid = c.structured["note_id"].as_i64().unwrap();
    // undo it
    assert!(matches!(
        call_err(&mut s, "undo_last_action", json!({}), Tier::Read),
        ToolError::Denied { .. }
    ));
    let p = plan(&mut s, "undo_last_action", json!({}), Tier::Write);
    assert!(p.structured["label"].is_string());
    let c = commit_ok(&mut s, "undo_last_action", json!({}), Tier::Write, &p.plan_token.unwrap());
    assert_eq!(c.structured["undone"], true);
    assert_eq!(
        call_err(&mut s, "get_note", json!({"note_id": nid}), Tier::Read),
        ToolError::NotFound
    );
    assert_invalid_input(&call_err(&mut s, "undo_last_action", json!({"bogus": 1}), Tier::Write), "");
}

// ---------------------------------------------------------------- render & stats

#[test]
fn render_card_happy_not_found_and_bad_input() {
    let mut f = fixture();
    let nid = f.add_basic_note("What is 2+2?", "4");
    let mut s = f.store();
    let cid = s.search_card_ids(&format!("nid:{nid}")).unwrap()[0];
    let r = call_ok(&mut s, "render_card", json!({"card_id": cid}), Tier::Read);
    assert!(r.structured["question_html"].as_str().unwrap().contains("What is 2+2?"));
    assert!(r.structured["answer_html"].as_str().unwrap().contains("4"));
    assert!(r.structured["css"].as_str().unwrap().contains(".card"));
    assert!(r.text.starts_with("FRONT:"));
    assert_eq!(
        call_err(&mut s, "render_card", json!({"card_id": 777777}), Tier::Read),
        ToolError::NotFound
    );
    assert_invalid_input(&call_err(&mut s, "render_card", json!({"card_id": "x"}), Tier::Read), "args");
}

#[test]
fn collection_stats_happy_and_bad_input() {
    let mut f = fixture();
    f.add_basic_note("a", "b");
    let mut s = f.store();
    let r = call_ok(&mut s, "collection_stats", json!({}), Tier::Read);
    assert_eq!(r.structured["counts"]["new_cards"], 1);
    assert!(r.structured["fsrs"].is_boolean());
    assert!(r.structured["rollover_hour"].is_number());
    // scoped search
    let r = call_ok(&mut s, "collection_stats", json!({"search": "deck:Default"}), Tier::Read);
    assert_eq!(r.structured["counts"]["new_cards"], 1);
    assert_invalid_input(&call_err(&mut s, "collection_stats", json!({"search": 5}), Tier::Read), "args");
}

// ---------------------------------------------------------------- config & media

#[test]
fn get_config_json_unset_and_set_and_bad_input() {
    let mut f = fixture();
    let mut s = f.store();
    // unset key → value null
    let r = call_ok(&mut s, "get_config_json", json!({"key": "never.set.key"}), Tier::Read);
    assert!(r.structured["value"].is_null());
    assert_eq!(r.text, "(unset)");
    assert_invalid_input(&call_err(&mut s, "get_config_json", json!({}), Tier::Read), "args");
}

#[test]
fn set_config_json_plan_commit_denial_and_bad_json() {
    let mut f = fixture();
    let mut s = f.store();
    let args = json!({"key": "customKey", "value_json": "{\"a\": 1}"});
    assert!(matches!(call_err(&mut s, "set_config_json", args.clone(), Tier::Read), ToolError::Denied { .. }));
    // invalid JSON → invalid_input on value_json
    assert_invalid_input(
        &call_err(&mut s, "set_config_json", json!({"key": "k", "value_json": "not json"}), Tier::Write),
        "value_json",
    );
    let p = plan(&mut s, "set_config_json", args.clone(), Tier::Write);
    commit_ok(&mut s, "set_config_json", args, Tier::Write, &p.plan_token.unwrap());
    let r = call_ok(&mut s, "get_config_json", json!({"key": "customKey"}), Tier::Read);
    assert_eq!(r.structured["value"]["a"], 1);
}

#[test]
fn add_media_file_plan_commit_not_found_and_denial() {
    let mut f = fixture();
    let src = f.dir.path().join("pic.png");
    std::fs::write(&src, b"\x89PNG fake").unwrap();
    let media_dir = f.dir.path().join("collection.media");
    let mut s = f.store();
    let args = json!({"file_path": src.display().to_string(), "desired_name": "pic.png"});
    assert!(matches!(call_err(&mut s, "add_media_file", args.clone(), Tier::Read), ToolError::Denied { .. }));
    // missing source file → NotFound
    assert_eq!(
        call_err(&mut s, "add_media_file", json!({"file_path": "/no/such/file.png"}), Tier::Write),
        ToolError::NotFound
    );
    let p = plan(&mut s, "add_media_file", args.clone(), Tier::Write);
    assert_eq!(p.structured["bytes"], 9);
    let c = commit_ok(&mut s, "add_media_file", args, Tier::Write, &p.plan_token.unwrap());
    assert_eq!(c.structured["filename"], "pic.png");
    // the file landed in the media folder
    assert!(media_dir.join("pic.png").exists());
    // check_media sees it as unused
    let r = call_ok(&mut s, "check_media", json!({}), Tier::Read);
    assert!(r.structured["unused"].as_array().unwrap().contains(&json!("pic.png")));
}

#[test]
fn check_media_happy_and_bad_input() {
    let mut f = fixture();
    let mut s = f.store();
    let r = call_ok(&mut s, "check_media", json!({}), Tier::Read);
    assert_eq!(r.structured["missing"].as_array().unwrap().len(), 0);
    assert_eq!(r.structured["have_trash"], false);
    assert!(r.text.contains("media OK"));
    assert_invalid_input(&call_err(&mut s, "check_media", json!({"bogus": 1}), Tier::Read), "");
}

// ---------------------------------------------------------------- review context

#[test]
fn get_review_context_unavailable_in_core_and_bad_input() {
    let mut f = fixture();
    let mut s = f.store();
    // device-only: the Rust core has no live review session
    assert_eq!(
        call_err(&mut s, "get_review_context", json!({}), Tier::Read),
        ToolError::Unavailable
    );
    assert_invalid_input(&call_err(&mut s, "get_review_context", json!({"bogus": 1}), Tier::Read), "");
}

// ---------------------------------------------------------------- core semantics

#[test]
fn core_unknown_tool_and_commit_without_token() {
    let mut f = fixture();
    let mut s = f.store();
    let e = call_err(&mut s, "no_such_tool", json!({}), Tier::Full);
    assert_invalid_input(&e, "tool");
    // write commit without a plan token → invalid_input plan_token
    let mut r = req("create_deck", json!({"name": "X"}), Tier::Write);
    r.commit = true;
    let e = ijuka_tools::call(&mut s, r).unwrap_err();
    assert_invalid_input(&e, "plan_token");
    // token bound to different args → invalid_input plan_token
    let p = plan(&mut s, "create_deck", json!({"name": "X"}), Tier::Write);
    let mut r = req("create_deck", json!({"name": "Y"}), Tier::Write);
    r.commit = true;
    r.plan_token = p.plan_token.clone();
    let e = ijuka_tools::call(&mut s, r).unwrap_err();
    assert_invalid_input(&e, "plan_token");
}

#[test]
fn core_reads_run_at_read_tier() {
    let mut f = fixture();
    f.add_basic_note("a", "b");
    let mut s = f.store();
    for tool in ["deck_tree", "collection_status", "notetypes_list", "check_media", "collection_stats", "ijuka", "ijuka_guide"] {
        let r = call_ok(&mut s, tool, json!({}), Tier::Read);
        assert_eq!(r.status, Status::Ok, "{tool}");
    }
}

#[test]
fn nested_decks_resolve_by_full_path_or_unique_leaf() {
    let mut f = fixture();
    let mut s = f.store();
    for name in ["Chem::Mid I", "Chem::Mid II", "Bio::Mid I"] {
        let args = json!({"name": name});
        let p = plan(&mut s, "create_deck", args.clone(), Tier::Write);
        commit_ok(&mut s, "create_deck", args, Tier::Write, &p.plan_token.unwrap());
    }
    // full path, any case
    let r = call_ok(&mut s, "deck_counts", json!({"deck": "Chem::Mid II"}), Tier::Read);
    assert_eq!(r.structured["name"], "Chem::Mid II");
    let r = call_ok(&mut s, "deck_counts", json!({"deck": "chem::mid i"}), Tier::Read);
    assert_eq!(r.structured["name"], "Chem::Mid I");
    // unique leaf still works
    let r = call_ok(&mut s, "deck_counts", json!({"deck": "Mid II"}), Tier::Read);
    assert_eq!(r.structured["name"], "Chem::Mid II");
    // ambiguous leaf → NotFound, never a guess
    assert_eq!(call_err(&mut s, "deck_counts", json!({"deck": "Mid I"}), Tier::Read), ToolError::NotFound);
    // add_note into a nested deck by full path
    let args = json!({"notetype": "Basic", "deck": "Chem::Mid II", "fields": {"Front": "Q", "Back": "A"}});
    let p = plan(&mut s, "add_note", args.clone(), Tier::Write);
    let c = commit_ok(&mut s, "add_note", args, Tier::Write, &p.plan_token.unwrap());
    assert_eq!(c.structured["deck_name"], "Chem::Mid II");
}

#[test]
fn add_media_data_plan_commit_bad_input_and_denial() {
    let mut f = fixture();
    let media_dir = f.dir.path().join("collection.media");
    let mut s = f.store();
    // "\x89PNG fake" → base64
    let args = json!({"filename": "chart.png", "data_base64": "iVBORyBmYWtl"});
    assert!(matches!(call_err(&mut s, "add_media_data", args.clone(), Tier::Read), ToolError::Denied { .. }));
    assert_invalid_input(
        &call_err(&mut s, "add_media_data", json!({"filename": "../x.png", "data_base64": "iVBORyBmYWtl"}), Tier::Write),
        "filename",
    );
    assert_invalid_input(
        &call_err(&mut s, "add_media_data", json!({"filename": "x.png", "data_base64": "%%%"}), Tier::Write),
        "data_base64",
    );
    let p = plan(&mut s, "add_media_data", args.clone(), Tier::Write);
    assert_eq!(p.structured["bytes"], 9);
    let c = commit_ok(&mut s, "add_media_data", args, Tier::Write, &p.plan_token.unwrap());
    assert_eq!(c.structured["filename"], "chart.png");
    assert_eq!(std::fs::read(media_dir.join("chart.png")).unwrap(), b"\x89PNG fake");
}

#[test]
fn view_media_by_note_and_by_name() {
    let mut f = fixture();
    let nid = f.add_basic_note("<img src=\"pic.png\">", "[sound:word.mp3] [sound:gone.mp3]");
    std::fs::write(f.dir.path().join("collection.media/pic.png"), b"img").unwrap();
    std::fs::write(f.dir.path().join("collection.media/word.mp3"), b"snd").unwrap();
    let mut s = f.store();
    let r = call_ok(&mut s, "view_media", json!({"note_id": nid}), Tier::Read);
    let files = r.structured["files"].as_array().unwrap();
    assert_eq!(files.len(), 3);
    assert_eq!(files[0]["filename"], "pic.png");
    assert_eq!(files[0]["kind"], "image");
    assert_eq!(files[0]["data_base64"], "aW1n");
    assert_eq!(files[1]["mime_type"], "audio/mpeg");
    assert!(files[2]["skipped"].as_str().unwrap().contains("missing"));
    let r = call_ok(&mut s, "view_media", json!({"filenames": ["pic.png"]}), Tier::Read);
    assert_eq!(r.structured["files"].as_array().unwrap().len(), 1);
    assert_invalid_input(&call_err(&mut s, "view_media", json!({}), Tier::Read), "args");
    assert_invalid_input(
        &call_err(&mut s, "view_media", json!({"filenames": ["../../collection.anki2"]}), Tier::Read),
        "filenames",
    );
}

#[test]
fn trash_media_refuses_used_files_and_trashes_unused() {
    let mut f = fixture();
    f.add_basic_note("<img src=\"used.png\">", "b");
    std::fs::write(f.dir.path().join("collection.media/used.png"), b"u").unwrap();
    std::fs::write(f.dir.path().join("collection.media/old.png"), b"o").unwrap();
    let mut s = f.store();
    let args = json!({"filenames": ["old.png"], "confirm": true});
    assert!(matches!(call_err(&mut s, "trash_media", args.clone(), Tier::Write), ToolError::Denied { .. }));
    assert_invalid_input(
        &call_err(&mut s, "trash_media", json!({"filenames": ["old.png"], "confirm": false}), Tier::Full),
        "confirm",
    );
    assert_invalid_input(
        &call_err(&mut s, "trash_media", json!({"filenames": ["used.png"], "confirm": true}), Tier::Full),
        "filenames",
    );
    assert_eq!(
        call_err(&mut s, "trash_media", json!({"filenames": ["nope.png"], "confirm": true}), Tier::Full),
        ToolError::NotFound
    );
    let p = plan(&mut s, "trash_media", args.clone(), Tier::Full);
    assert!(p.text.contains("media trash"));
    let c = commit_ok(&mut s, "trash_media", args, Tier::Full, &p.plan_token.unwrap());
    assert_eq!(c.structured["trashed"], json!(["old.png"]));
    assert!(!f.dir.path().join("collection.media/old.png").exists());
    assert!(f.dir.path().join("collection.media/used.png").exists());
}
