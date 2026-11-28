//! The Auto-merge enabled and Auto-merge disabled rows against the real
//! daemon: the `Events` request asks for the four auto-merge timeline types,
//! and the fake GitHub's answers become rows, read or unread. An enabling
//! moves only the timeline time, which is enough to fetch the events.
//! DESIGN.md, "API usage", "Row kind decisions", "Auto-merge enabled and
//! Auto-merge disabled rows" and "Rows of the account's own events";
//! docs/tasks/M14.md, "How to test".
#![cfg(feature = "dev-ingest")]

mod common;
mod fake_github;

use common::*;
use fake_github::*;
use serde_json::{Value, json};
use std::path::Path;

const TOKEN: &str = "ghp_me_SECRET_1";

fn world() -> FakeGitHub {
    let github = FakeGitHub::start();
    github.with(|w| {
        w.logins.insert(TOKEN.into(), ME.into());
        w.owners.insert("org".into(), "Organization".into());
        w.owner_ids.insert("org".into(), 100);
    });
    github
}

fn start(dir: &Path, github: &FakeGitHub) -> TestDaemon {
    let mut command = command(dir);
    command
        .env("SHIIBAR_GH_DEV_NOW", T0.to_string())
        .env("SHIIBAR_GH_DEV_TZ", TZ)
        .env("SHIIBAR_GH_DEV_KEYCHAIN", dir.join("keychain.json"))
        .env("SHIIBAR_GH_DEV_GITHUB_URL", &github.url);
    TestDaemon::spawn(dir, command)
}

fn setup(daemon: &TestDaemon) {
    daemon.ok(json!({"cmd":"dev_account_add","id":ACCOUNT,"login":ME,"token":TOKEN}));
    daemon
        .ok(json!({"cmd":"dev_owner_add","account":ME,"owner":"org","kind":"org","github_id":100}));
}

#[test]
fn the_events_fetch_makes_auto_merge_rows() {
    let github = world();
    github.with(|w| {
        w.prs.push(pr_node("PR_1", "org", 1, "alice", json!({})));
        w.prs.push(pr_node("PR_2", "org", 2, "me", json!({})));
    });
    let dir = tempfile::tempdir().unwrap();
    let daemon = start(dir.path(), &github);
    setup(&daemon);
    let f = T0 + 100;
    daemon.clock(f);
    github.with(|w| {
        for pr in w.prs.iter_mut() {
            pr["updatedAt"] = json!(iso(f + 60));
        }
        w.timeline.insert(
            "PR_1".into(),
            vec![
                auto_merge_enabled_event("AutoMergeEnabledEvent", "AE_1", f + 10, user_node("bob")),
                auto_merge_enabled_event("AutoSquashEnabledEvent", "AS_1", f + 20, Value::Null),
                auto_merge_enabled_event("AutoRebaseEnabledEvent", "AR_1", f + 30, user_node("me")),
            ],
        );
        w.timeline.insert(
            "PR_2".into(),
            vec![
                auto_merge_disabled_event(
                    "AD_1",
                    f + 40,
                    user_node("bob"),
                    json!("Pull request was converted to draft"),
                ),
                auto_merge_disabled_event("AD_2", f + 50, user_node("me"), Value::Null),
                // An empty reason is no text, as null is.
                auto_merge_disabled_event("AD_3", f + 55, user_node("bob"), json!("")),
            ],
        );
    });
    daemon.clock(f + 100);
    let events = github
        .requests()
        .into_iter()
        .find(|r| r.op.as_deref() == Some("Events"))
        .unwrap();
    for item_type in [
        "AUTO_MERGE_ENABLED_EVENT",
        "AUTO_SQUASH_ENABLED_EVENT",
        "AUTO_REBASE_ENABLED_EVENT",
        "AUTO_MERGE_DISABLED_EVENT",
    ] {
        assert!(events.query().contains(item_type), "{item_type}");
    }

    let row = |id: &str| daemon.row(id).unwrap_or_else(|| panic!("no row {id}"));
    let page1 = "https://github.com/org/app/pull/1";
    let page2 = "https://github.com/org/app/pull/2";
    // (id, kind, actor, text, url, unread)
    let want = [
        (
            "AE_1",
            "auto_merge_enabled",
            json!("bob"),
            Value::Null,
            page1,
            true,
        ),
        (
            "AS_1",
            "auto_merge_enabled",
            Value::Null,
            Value::Null,
            page1,
            true,
        ),
        (
            "AR_1",
            "auto_merge_enabled",
            json!("me"),
            Value::Null,
            page1,
            false,
        ),
        (
            "AD_1",
            "auto_merge_disabled",
            json!("bob"),
            json!("Pull request was converted to draft"),
            page2,
            true,
        ),
        (
            "AD_2",
            "auto_merge_disabled",
            json!("me"),
            Value::Null,
            page2,
            false,
        ),
        (
            "AD_3",
            "auto_merge_disabled",
            json!("bob"),
            Value::Null,
            page2,
            true,
        ),
    ];
    for (id, kind, actor, text, url, unread) in want {
        let r = row(id);
        assert_eq!(r["kind"], kind, "{id}");
        assert_eq!(r["actor"], actor, "{id}");
        assert_eq!(r["text"], text, "{id}");
        assert_eq!(r["url"], url, "{id}");
        assert_eq!(r["unread"], unread, "{id}");
    }
    assert_eq!(
        row("AE_1")["actor_avatar_url"],
        "https://avatars.example/bob"
    );
    daemon.stop();
}

/// DESIGN.md, "Auto-merge enabled and Auto-merge disabled rows": enabling
/// auto-merge leaves `updatedAt` and moves the timeline time only.
#[test]
fn an_enabling_that_moves_only_the_timeline_time_makes_its_row() {
    let github = world();
    github.with(|w| {
        w.prs.push(pr_node(
            "PR_1",
            "org",
            1,
            "alice",
            json!({"timelineItems":{"updatedAt":iso(T0)}}),
        ));
    });
    let dir = tempfile::tempdir().unwrap();
    let daemon = start(dir.path(), &github);
    setup(&daemon);
    daemon.clock(T0 + 100);
    github.with(|w| {
        w.prs[0]["timelineItems"] = json!({"updatedAt": iso(T0 + 150)});
        w.timeline.insert(
            "PR_1".into(),
            vec![auto_merge_enabled_event(
                "AutoMergeEnabledEvent",
                "AE_1",
                T0 + 150,
                user_node("bob"),
            )],
        );
    });
    daemon.clock(T0 + 200);
    let row = daemon.row("AE_1").expect("the Auto-merge enabled row");
    assert_eq!(row["kind"], "auto_merge_enabled");
    daemon.stop();
}

/// DESIGN.md, "Wire format": `dev_ingest` takes the three kinds, and the
/// rows carry them on the wire; an Auto-merge disabled row's empty text is
/// `null`, as from a fetch.
#[test]
fn dev_ingest_takes_the_auto_merge_kinds() {
    let dir = tempfile::tempdir().unwrap();
    let daemon = TestDaemon::start(dir.path());
    daemon.setup_account();
    daemon.ingest(
        vec![pr("PR_1", "alice")],
        vec![
            with(
                event("AE_1", "PR_1", "auto_merge_enabled", T0 + 1),
                json!({"text": null}),
            ),
            with(
                event("AD_1", "PR_1", "auto_merge_disabled", T0 + 2),
                json!({"actor": "me", "text": "Manually disabled by user"}),
            ),
            // An empty `reason` is no body, as the fetch stores it; other
            // kinds keep an empty text as given.
            with(
                event("AD_2", "PR_1", "auto_merge_disabled", T0 + 3),
                json!({"text": ""}),
            ),
            with(
                event("C_1", "PR_1", "comment_other", T0 + 4),
                json!({"text": ""}),
            ),
        ],
        vec![],
    );
    assert_eq!(daemon.row("AD_2").expect("the row")["text"], Value::Null);
    assert_eq!(daemon.row("C_1").expect("the row")["text"], "");
    let row = daemon.row("AE_1").expect("the row");
    assert_eq!(row["kind"], "auto_merge_enabled");
    assert_eq!(row["unread"], true);
    let own = daemon.row("AD_1").expect("the row");
    assert_eq!(own["kind"], "auto_merge_disabled");
    assert_eq!(own["text"], "Manually disabled by user");
    assert_eq!(own["unread"], false);
    // `conflicts_resolved` is made by the core from the status, not
    // ingested as an event.
    assert_eq!(
        daemon.code(
            json!({"cmd":"dev_ingest","account":"me","ingest":{"events":[
            event("X_1", "PR_1", "conflicts_resolved", T0 + 3)]}})
        ),
        "invalid"
    );
    daemon.stop();
}

/// DESIGN.md, "State change rows": a card whose Base was `conflicts` makes a
/// Conflicts resolved row through `dev_ingest` too, with no text, opening
/// Base.
#[test]
fn dev_ingest_makes_conflicts_resolved_from_two_status_values() {
    let dir = tempfile::tempdir().unwrap();
    let daemon = TestDaemon::start(dir.path());
    daemon.setup_account();
    let conflicted = with(pr("PR_1", "me"), json!({"base_status":"conflicts"}));
    daemon.ingest(vec![conflicted], vec![], vec![]);
    let fine = with(pr("PR_1", "me"), json!({"base_status":"up_to_date"}));
    daemon.ingest(vec![fine], vec![], vec![]);
    let card = daemon.card("PR_1").expect("the card");
    let rows = card["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 1, "{rows:?}");
    assert_eq!(rows[0]["kind"], "conflicts_resolved");
    assert_eq!(rows[0]["text"], Value::Null);
    assert_eq!(rows[0]["actor"], Value::Null);
    assert_eq!(rows[0]["url"], card["links"]["base"]);
    daemon.stop();
}
