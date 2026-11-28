//! `dismissed_remove` over the socket: the answer, the error codes, the
//! `account_changed` it sends, and that it runs while the popover is open.
//! DESIGN.md, "Wire format" (`dismissed_remove`), "Dismissed list" (Remove
//! from Dismissed) and "Card states"; docs/tasks/M14.md, "How to test".
#![cfg(feature = "dev-ingest")]

mod common;

use common::*;
use serde_json::{Value, json};

fn dismissed(daemon: &TestDaemon) -> Vec<String> {
    let mut prs: Vec<String> = daemon.ok(json!({"cmd":"list","dismissed":"only"}))["cards"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| c["pr"].as_str().unwrap().to_string())
        .collect();
    prs.sort();
    prs
}

#[test]
fn dismissed_remove_answers_the_removed_prs_and_tells_the_app() {
    let dir = tempfile::tempdir().unwrap();
    let daemon = TestDaemon::start(dir.path());
    daemon.setup_account();
    daemon.ingest(
        vec![
            pr("PR_1", "alice"),
            pr("PR_2", "alice"),
            pr("PR_3", "alice"),
        ],
        vec![],
        vec![],
    );
    for n in 1..=3 {
        daemon.ok(json!({"cmd":"dismiss","account":"me","pr":format!("org/app#{n}")}));
    }
    // The popover is open: the Remove still runs at once.
    daemon.ok(json!({"cmd":"popover_opened","account":"me"}));
    let mut app = daemon.subscribe("app");
    app.snapshot();
    let answer = daemon.ok(json!({"cmd":"dismissed_remove","account":"me",
        "prs":["org/app#2","org/app#1","org/app#2"]}));
    assert_eq!(
        answer,
        json!({"ok":true,"removed":["org/app#2","org/app#1"]})
    );
    assert_eq!(dismissed(&daemon), ["org/app#3"]);
    let changed = app.until(|e| e["event"] == "account_changed");
    assert_eq!(changed["account"]["login"], "me");
    // A second Remove: the open PR has only its Remove record left.
    let again =
        daemon.request(json!({"cmd":"dismissed_remove","account":"me","prs":["org/app#1"]}));
    assert_eq!(
        again,
        json!({"ok":false,"code":"not_found","error":"org/app#1 is not in the Dismissed list"})
    );
    daemon.stop();
}

#[test]
fn dismissed_remove_changes_nothing_unless_every_pr_is_dismissed() {
    let dir = tempfile::tempdir().unwrap();
    let daemon = TestDaemon::start(dir.path());
    daemon.setup_account();
    daemon.ingest(
        vec![pr("PR_1", "alice"), pr("PR_2", "alice")],
        vec![],
        vec![],
    );
    daemon.ok(json!({"cmd":"dismiss","account":"me","pr":"org/app#1"}));
    // (request prs, code)
    let cases: [(Value, &str); 4] = [
        (json!(["org/app#1", "org/app#2"]), "not_found"),
        (json!(["org/app#1", "org/app#9"]), "not_found"),
        (json!([]), "invalid"),
        (json!("org/app#1"), "invalid"),
    ];
    for (prs, code) in cases {
        assert_eq!(
            daemon.code(json!({"cmd":"dismissed_remove","account":"me","prs":prs})),
            code,
            "{prs}"
        );
        assert_eq!(dismissed(&daemon), ["org/app#1"], "{prs}: nothing changed");
    }
    assert_eq!(
        daemon.code(json!({"cmd":"dismissed_remove","account":"nobody","prs":["org/app#1"]})),
        "not_found"
    );
    daemon.stop();
}
