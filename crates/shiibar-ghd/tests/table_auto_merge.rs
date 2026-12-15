//! Rule table: the Auto-merge enabled and Auto-merge disabled rows in the
//! core. DESIGN.md: "Row kinds and states"; "Auto-merge enabled and
//! Auto-merge disabled rows"; "Rows of the account's own events"; "Dismiss";
//! "Mute"; "macOS notifications". Which timeline items become these events
//! is the converter's part (`table_convert.rs`); here the events arrive as
//! the fetcher hands them over.

mod support;

use shiibar_gh_proto::*;
use shiibar_ghd::model::NotifyState;
use support::*;

/// An auto-merge event of PR_1 now by `actor`, as the converter hands it
/// over: the PR page as its target; `reason` as the text of a disabling.
fn auto_merge(
    h: &H,
    id: &str,
    kind: IngestKind,
    actor: Option<&str>,
    reason: Option<&str>,
) -> IngestEvent {
    IngestEvent {
        url: "https://github.example/PR_1".into(),
        actor: actor.map(str::to_string),
        actor_avatar_url: actor.map(|a| format!("https://avatars.example/{a}")),
        text: reason.map(str::to_string),
        ..h.ev(id, "PR_1", kind)
    }
}

const KINDS: [(IngestKind, EventKind, &str); 2] = [
    (
        IngestKind::AutoMergeEnabled,
        EventKind::AutoMergeEnabled,
        "Auto-merge enabled",
    ),
    (
        IngestKind::AutoMergeDisabled,
        EventKind::AutoMergeDisabled,
        "Auto-merge disabled",
    ),
];

#[test]
fn the_rows_carry_the_actor_the_reason_and_the_pr_page() {
    let mut h = H::new();
    h.prs(vec![other("PR_1")]);
    let enabled = auto_merge(
        &h,
        "AE_1",
        IngestKind::AutoMergeEnabled,
        Some("alice"),
        None,
    );
    let disabled = auto_merge(
        &h,
        "AD_1",
        IngestKind::AutoMergeDisabled,
        Some("bob"),
        Some("Manually disabled by user"),
    );
    let bare = auto_merge(&h, "AD_2", IngestKind::AutoMergeDisabled, None, None);
    h.events(vec![enabled, disabled, bare]);
    let row = h.wire_row("AE_1").unwrap();
    assert_eq!(row.kind.as_text(), "auto_merge_enabled");
    assert_eq!(row.text, None);
    assert_eq!(row.actor.as_deref(), Some("alice"));
    assert_eq!(
        row.actor_avatar_url.as_deref(),
        Some("https://avatars.example/alice")
    );
    assert_eq!(row.url, "https://github.example/PR_1");
    let row = h.wire_row("AD_1").unwrap();
    assert_eq!(row.kind.as_text(), "auto_merge_disabled");
    assert_eq!(row.text.as_deref(), Some("Manually disabled by user"));
    assert_eq!(row.actor.as_deref(), Some("bob"));
    let row = h.wire_row("AD_2").unwrap();
    assert_eq!((row.text, row.actor), (None, None));
}

#[test]
fn notify_is_off_by_default_and_the_list_on() {
    for (ingest, _, label) in KINDS {
        let mut h = H::new();
        h.prs(vec![other("PR_1")]);
        let e = auto_merge(&h, "E_1", ingest, Some("alice"), None);
        h.events(vec![e]);
        assert!(h.row("E_1").unread, "{label}: unread");
        assert_eq!(h.row("E_1").notify, NotifyState::None, "{label}");
        assert!(h.delivered().is_empty(), "{label}: not notified");
    }
}

#[test]
fn who_caused_it_decides_read_and_notification() {
    // (name, actor, want unread and notified), with Notify on.
    let cases = [
        ("someone else", Some("alice"), true),
        ("me", Some(ME), false),
        ("me, spelled in another case", Some("ME"), false),
        ("a bot", Some("renovate-sh-app"), true),
        ("no actor", None, true),
    ];
    for (ingest, event, label) in KINDS {
        for (name, actor, want) in cases {
            let mut h = H::new();
            h.table(event, EventColumn::Notify, true);
            h.prs(vec![other("PR_1")]);
            let e = auto_merge(&h, "E_1", ingest, actor, None);
            h.events(vec![e]);
            assert_eq!(h.row("E_1").unread, want, "{label}, {name}: unread");
            let out = h.delivered();
            assert_eq!(out.len(), usize::from(want), "{label}, {name}: notified");
            if want {
                assert_eq!(out[0].title, format!("me · {label}"), "{label}, {name}");
            }
        }
    }
}

#[test]
fn a_dismissed_card_records_the_row_read_and_does_not_come_back() {
    for (ingest, _, label) in KINDS {
        let mut h = H::new();
        h.prs(vec![other("PR_1")]);
        h.dismiss(&key("PR_1")).unwrap();
        let e = auto_merge(&h, "E_1", ingest, Some("alice"), None);
        h.events(vec![e.clone()]);
        // DESIGN.md, "Dismiss": recorded for the CLI, read and silent.
        assert!(!h.row("E_1").unread, "{label}: read");
        assert!(h.delivered().is_empty(), "{label}: not notified");
        assert!(h.dismissed("PR_1"), "{label}: stays dismissed");
        // The next fetch after a return sends it again: still one row.
        h.restore(&key("PR_1")).unwrap();
        h.events(vec![e]);
        assert!(!h.row("E_1").unread, "{label}: still read after the return");
    }
}

#[test]
fn mute_skip_draft_and_the_list_apply_as_for_merged() {
    type Setup = fn(&mut H);
    // (name, setup, PR is a draft, want a row listed, want a blue row)
    let cases: [(&str, Setup, bool, bool, bool); 5] = [
        ("defaults", |_| {}, false, true, true),
        (
            "the one who caused it muted",
            |h| h.mute(MuteKind::User, "alice"),
            false,
            true,
            false,
        ),
        (
            "the repository muted",
            |h| h.mute(MuteKind::Repo, "org/app"),
            false,
            true,
            false,
        ),
        // Skip draft pull requests (on by default) holds the notification
        // back; the row stays blue.
        ("a draft", |_| {}, true, true, true),
        (
            "the List off",
            |h| {
                h.table(EventKind::AutoMergeEnabled, EventColumn::List, false);
                h.table(EventKind::AutoMergeDisabled, EventColumn::List, false);
            },
            false,
            false,
            false,
        ),
    ];
    for (ingest, event, label) in KINDS {
        for (name, setup, draft, listed, blue) in cases {
            let mut h = H::new();
            h.table(event, EventColumn::Notify, true);
            setup(&mut h);
            h.prs(vec![IngestPr {
                is_draft: draft,
                ..other("PR_1")
            }]);
            let e = auto_merge(&h, "E_1", ingest, Some("alice"), None);
            h.events(vec![e]);
            assert_eq!(h.wire_row("E_1").is_some(), listed, "{label}, {name}");
            let colored = h.wire_row("E_1").is_some_and(|r| r.unread && !r.muted);
            assert_eq!(colored, blue, "{label}, {name}: colored unread");
            let notified = name == "defaults";
            assert_eq!(
                h.delivered().len(),
                usize::from(notified),
                "{label}, {name}: notified"
            );
        }
    }
}

#[test]
fn neither_is_a_return_trigger_nor_places_the_card() {
    for (ingest, _, label) in KINDS {
        let mut h = H::new();
        h.prs(vec![other("PR_1")]);
        let e = auto_merge(&h, "E_1", ingest, Some("alice"), None);
        h.events(vec![e]);
        assert_eq!(h.placement("PR_1"), None, "{label}: not placed");
        assert!(h.visible("PR_1"), "{label}");
    }
}
