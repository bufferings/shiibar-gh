//! Rule table: the Conflicts resolved row in the core. DESIGN.md: "Row kinds
//! and states"; "State change rows"; "Events before the watch started";
//! "Dismiss"; "Row text and targets"; "macOS notifications". The fetcher
//! keeps the last Base value while `mergeable` is UNKNOWN (`convert.rs`,
//! `table_convert.rs`), so the core sees the kept value again.

mod support;

use shiibar_gh_proto::*;
use support::*;

fn base(status: BaseStatus) -> IngestPr {
    IngestPr {
        base_status: status,
        ..pr("PR_1")
    }
}

/// The kinds of the rows of PR_1, oldest first.
fn kinds(h: &H) -> Vec<String> {
    let mut rows = h.engine.status(ME, &key("PR_1"), &h.now).unwrap().rows;
    rows.sort_by_key(|r| r.occurred_at);
    rows.iter().map(|r| r.kind.as_text()).collect()
}

#[test]
fn base_leaving_conflicts_makes_the_row() {
    for to in [BaseStatus::UpToDate, BaseStatus::Behind, BaseStatus::None] {
        let mut h = H::new();
        h.prs(vec![base(BaseStatus::Behind)]);
        h.prs(vec![base(BaseStatus::Conflicts)]);
        h.close();
        h.delivered();
        let detected = h.at();
        h.prs(vec![base(to)]);
        let rows = h.engine.status(ME, &key("PR_1"), &h.now).unwrap().rows;
        let row = rows
            .iter()
            .find(|r| r.kind.is(RowKind::ConflictsResolved))
            .unwrap_or_else(|| panic!("{to:?}: {rows:?}"));
        assert_eq!(row.text, None, "{to:?}: no text");
        assert_eq!(row.actor, None, "{to:?}: no actor");
        assert_eq!(row.url, "https://github.example/PR_1/b", "{to:?}: Base");
        assert_eq!(row.occurred_at, detected, "{to:?}");
        assert!(row.unread, "{to:?}");
        // DESIGN.md, "macOS notifications": Notify is off by default.
        assert!(h.delivered().is_empty(), "{to:?}: not notified");
        assert_eq!(kinds(&h), ["conflicts", "conflicts_resolved"], "{to:?}");
    }
}

#[test]
fn the_row_is_notified_when_the_table_says_so() {
    let mut h = H::new();
    h.table(EventKind::ConflictsResolved, EventColumn::Notify, true);
    h.prs(vec![base(BaseStatus::Conflicts)]);
    h.close();
    h.prs(vec![base(BaseStatus::UpToDate)]);
    let out = h.delivered();
    assert_eq!(out.len(), 1);
    assert_eq!(out[0].title, "me · Conflicts resolved");
}

#[test]
fn no_row_without_a_change_from_conflicts() {
    type Steps = &'static [BaseStatus];
    // (name, Base values fetched in turn)
    let cases: [(&str, Steps); 4] = [
        (
            "still conflicting",
            &[BaseStatus::Conflicts, BaseStatus::Conflicts],
        ),
        ("first detection", &[BaseStatus::UpToDate]),
        (
            "behind, then up to date",
            &[BaseStatus::Behind, BaseStatus::UpToDate],
        ),
        (
            "another value to another",
            &[BaseStatus::Behind, BaseStatus::None, BaseStatus::UpToDate],
        ),
    ];
    for (name, steps) in cases {
        let mut h = H::new();
        for status in steps {
            h.prs(vec![base(*status)]);
        }
        assert!(
            !kinds(&h).contains(&"conflicts_resolved".to_string()),
            "{name}: {:?}",
            kinds(&h)
        );
    }
}

#[test]
fn unknown_keeps_the_value_and_the_change_makes_one_row() {
    // While `mergeable` is UNKNOWN the fetcher hands the kept value
    // (`conflicts`) again; the row comes once, with the change.
    let mut h = H::new();
    h.prs(vec![base(BaseStatus::Conflicts)]);
    h.prs(vec![base(BaseStatus::Conflicts)]);
    h.prs(vec![base(BaseStatus::UpToDate)]);
    h.prs(vec![base(BaseStatus::UpToDate)]);
    assert_eq!(kinds(&h), ["conflicts_resolved"]);
}

#[test]
fn only_an_open_pr_of_the_account_makes_the_row() {
    // Someone else's PR.
    let mut h = H::new();
    let theirs = |status| IngestPr {
        base_status: status,
        ..other("PR_1")
    };
    h.prs(vec![theirs(BaseStatus::Conflicts)]);
    h.prs(vec![theirs(BaseStatus::UpToDate)]);
    assert!(kinds(&h).is_empty(), "someone else's: {:?}", kinds(&h));
    // A closed PR.
    let mut h = H::new();
    h.prs(vec![base(BaseStatus::Conflicts)]);
    h.prs(vec![IngestPr {
        state: PrState::Closed,
        ..base(BaseStatus::UpToDate)
    }]);
    assert!(kinds(&h).is_empty(), "closed: {:?}", kinds(&h));
}

#[test]
fn a_mergeable_row_of_the_same_fetch_stands_for_it() {
    let mut h = H::new();
    h.prs(vec![base(BaseStatus::Conflicts)]);
    h.prs(vec![IngestPr {
        mergeable: true,
        ..base(BaseStatus::UpToDate)
    }]);
    assert_eq!(kinds(&h), ["mergeable"]);
}

#[test]
fn the_list_off_shows_no_row_and_no_dot() {
    let mut h = H::new();
    h.table(EventKind::ConflictsResolved, EventColumn::List, false);
    h.prs(vec![base(BaseStatus::Conflicts)]);
    h.prs(vec![base(BaseStatus::UpToDate)]);
    let rows = h.all_rows();
    let row = rows.iter().find(|r| r.kind.is(RowKind::ConflictsResolved));
    assert!(row.is_none(), "not listed: {rows:?}");
    assert!(!h.dot());
}

#[test]
fn the_first_status_after_a_new_watch_or_a_return_only_saves_the_value() {
    type Step = fn(&mut H);
    // (name, what happens while the PR is in conflict)
    let cases: [(&str, Step); 3] = [
        ("watch start", |h| {
            let owner = h.owner_id(ORG);
            let now = h.now.clone();
            h.engine.owner_enable(&owner, false, &now);
            h.engine.owner_enable(&owner, true, &now);
        }),
        ("restore", |h| {
            h.dismiss(&key("PR_1")).unwrap();
            h.restore(&key("PR_1")).unwrap();
        }),
        ("return by a trigger", |h| {
            h.dismiss(&key("PR_1")).unwrap();
            let e = h.ev("M_1", "PR_1", IngestKind::Mentioned);
            h.events(vec![e]);
            assert!(!h.dismissed("PR_1"));
        }),
    ];
    for (name, step) in cases {
        // Conflicts resolved: in conflict before, fine at the first fetch
        // after; a later change from conflicts makes rows again.
        let mut h = H::new();
        h.prs(vec![base(BaseStatus::Conflicts)]);
        step(&mut h);
        h.prs(vec![base(BaseStatus::UpToDate)]);
        let made = |h: &H, kind: &str| kinds(h).iter().filter(|k| *k == kind).count();
        assert_eq!(made(&h, "conflicts_resolved"), 0, "{name}");
        h.prs(vec![base(BaseStatus::Conflicts)]);
        assert_eq!(made(&h, "conflicts"), 1, "{name}: compared again");
        h.prs(vec![base(BaseStatus::UpToDate)]);
        assert_eq!(made(&h, "conflicts_resolved"), 1, "{name}: compared again");

        // Conflicts: fine before, in conflict at the first fetch after.
        let mut h = H::new();
        h.prs(vec![base(BaseStatus::UpToDate)]);
        step(&mut h);
        h.prs(vec![base(BaseStatus::Conflicts)]);
        assert_eq!(made(&h, "conflicts"), 0, "{name}: Conflicts");
        h.prs(vec![base(BaseStatus::UpToDate)]);
        assert_eq!(
            made(&h, "conflicts_resolved"),
            1,
            "{name}: the saved value is conflicts"
        );
    }
}
