//! Rule table: when a card shows. DESIGN.md, sections "Overview and scope"
//! (the basic idea), "When cards show, and watching", "Card states" and the
//! card header.

mod support;

use shiibar_gh_proto::*;
use shiibar_ghd::engine::{ActivityArgs, ListArgs};
use shiibar_ghd::model::OwnerKind;
use support::*;

#[derive(Clone, Copy)]
struct Case {
    name: &'static str,
    mine: bool,
    state: PrState,
    draft: bool,
    /// Days since the PR was last updated.
    age: i64,
    /// Make a row of this kind, read unless `unread`.
    row: Option<IngestKind>,
    unread: bool,
    requested: bool,
    dismissed: bool,
    unreadable: bool,
    disabled: bool,
    /// In All.
    want: bool,
}

const BASE: Case = Case {
    name: "",
    mine: false,
    state: PrState::Open,
    draft: false,
    age: 0,
    row: None,
    unread: false,
    requested: false,
    dismissed: false,
    unreadable: false,
    disabled: false,
    want: true,
};

fn run(c: Case) {
    let mut h = H::new();
    let base = if c.mine { pr("PR_1") } else { other("PR_1") };
    h.prs(vec![base.clone()]);
    if let Some(kind) = c.row {
        let e = h.ev("E_1", "PR_1", kind);
        h.events(vec![e]);
    }
    if c.row.is_some() && !c.unread {
        h.read(&["E_1"]);
    }
    if c.dismissed {
        h.dismiss(&key("PR_1")).unwrap();
    }
    h.prs(vec![IngestPr {
        state: c.state,
        is_draft: c.draft,
        requested_me: c.requested,
        updated_at: T0 - c.age * DAY,
        ..base
    }]);
    if c.unreadable {
        h.missing("PR_1");
    }
    if c.disabled {
        let owner = h.owner_id(ORG);
        h.engine.owner_enable(&owner, false, &h.now);
    }
    h.advance(c.age.max(1) * DAY / 2);
    let shown = h.visible("PR_1");
    assert_eq!(shown, c.want, "{}", c.name);
    // DESIGN.md, "Dismissed list": only a dismissed card that can show.
    let listed = h
        .dismissed_cards()
        .iter()
        .any(|card| short(&card.id) == "PR_1");
    assert_eq!(
        listed,
        c.dismissed && !c.unreadable && !c.disabled,
        "{} in the Dismissed list",
        c.name
    );
}

#[test]
fn card_table() {
    // DESIGN.md, "Overview and scope": only a Dismiss takes a card out of the
    // lists; reading, age, Draft and the state do not.
    let cases = [
        Case {
            name: "own open PR",
            mine: true,
            ..BASE
        },
        Case {
            name: "someone else's open PR, old and read",
            age: 60,
            row: Some(IngestKind::Comment),
            ..BASE
        },
        Case {
            name: "someone else's Draft",
            draft: true,
            ..BASE
        },
        Case {
            name: "merged, every row read",
            state: PrState::Merged,
            row: Some(IngestKind::Merged),
            ..BASE
        },
        Case {
            name: "closed, no rows",
            state: PrState::Closed,
            ..BASE
        },
        Case {
            name: "awaiting review",
            requested: true,
            ..BASE
        },
        Case {
            name: "unread row",
            row: Some(IngestKind::Mentioned),
            unread: true,
            ..BASE
        },
        Case {
            name: "dismissed",
            dismissed: true,
            want: false,
            ..BASE
        },
        Case {
            name: "dismissed with an unread row",
            dismissed: true,
            row: Some(IngestKind::Comment),
            unread: true,
            want: false,
            ..BASE
        },
        Case {
            name: "unreadable",
            unreadable: true,
            row: Some(IngestKind::Mentioned),
            unread: true,
            want: false,
            ..BASE
        },
        Case {
            name: "unreadable and dismissed",
            unreadable: true,
            dismissed: true,
            want: false,
            ..BASE
        },
        Case {
            name: "disabled owner",
            disabled: true,
            want: false,
            ..BASE
        },
        Case {
            name: "disabled owner, dismissed",
            disabled: true,
            dismissed: true,
            want: false,
            ..BASE
        },
    ];
    for case in cases {
        run(case);
    }
}

#[test]
fn state_label_table() {
    let cases = [
        (PrState::Merged, true, true, StateLabel::Merged),
        (PrState::Closed, true, true, StateLabel::Closed),
        (PrState::Open, true, true, StateLabel::Draft),
        (PrState::Open, false, true, StateLabel::Mergeable),
        (PrState::Open, false, false, StateLabel::Open),
    ];
    for (state, is_draft, mergeable, want) in cases {
        let mut h = H::new();
        h.prs(vec![pr("PR_1")]);
        let e = h.ev("E_1", "PR_1", IngestKind::Merged);
        h.push(
            vec![IngestPr {
                state,
                is_draft,
                mergeable,
                ..pr("PR_1")
            }],
            vec![e],
            vec![],
        );
        let card = h.card(&key("PR_1")).unwrap();
        assert_eq!(card.state_label, Lenient::Known(want), "{state:?}");
    }
}

#[test]
fn list_all_is_in_recent_activity_order_with_ties_by_id() {
    // DESIGN.md, "All", "Order" and "CLI": `Recent activity` within an
    // owner. The newest row of a kind whose List is on and that is not
    // muted, read or not; else the time the card was added. `updatedAt`
    // does not count, and a merged or closed card does not go last.
    let mut h = H::new();
    let added = h.at();
    h.prs(vec![
        IngestPr {
            updated_at: T0 + 999,
            ..other("PR_1")
        },
        other("PR_2"),
        other("PR_3"),
        IngestPr {
            author: "dave".into(),
            ..pr("PR_4")
        },
        IngestPr {
            author: "mallory".into(),
            ..pr("PR_5")
        },
        other("PR_6"),
    ]);
    h.table(EventKind::Reply, EventColumn::List, false);
    h.mute(MuteKind::User, "eve");
    h.mute(MuteKind::User, "mallory");
    h.set_time(T0 + 100);
    let by = |e: IngestEvent, actor: &str| IngestEvent {
        actor: Some(actor.into()),
        ..e
    };
    let events = vec![
        h.ev_at("E_2", "PR_2", IngestKind::CommentOther, T0 + 50),
        h.ev_at("M_2", "PR_2", IngestKind::Merged, T0 + 60),
        // List off: not counted.
        h.ev_at("E_3", "PR_3", IngestKind::Reply, T0 + 70),
        // A muted actor: not counted.
        by(
            h.ev_at("E_4", "PR_4", IngestKind::CommentOther, T0 + 80),
            "eve",
        ),
        // A muted card: only its mention counts.
        h.ev_at("E_5", "PR_5", IngestKind::CommentOther, T0 + 90),
        h.ev_at("N_5", "PR_5", IngestKind::Mentioned, T0 + 40),
        // The account's own close: a read row, counted.
        by(h.ev_at("C_6", "PR_6", IngestKind::Closed, T0 + 55), ME),
    ];
    h.push(
        vec![
            IngestPr {
                state: PrState::Merged,
                ..other("PR_2")
            },
            IngestPr {
                state: PrState::Closed,
                ..other("PR_6")
            },
        ],
        events,
        vec![],
    );
    assert!(!h.row("C_6").unread);
    assert!(added < T0 + 40);
    assert_eq!(
        h.card_ids(ListArgs::default()),
        ["PR_2", "PR_6", "PR_5", "PR_1", "PR_3", "PR_4"]
    );
    // Reading rows does not move a card.
    h.read_all();
    assert_eq!(
        h.card_ids(ListArgs::default()),
        ["PR_2", "PR_6", "PR_5", "PR_1", "PR_3", "PR_4"]
    );
    // Turning List back on counts the row again.
    h.table(EventKind::Reply, EventColumn::List, true);
    assert_eq!(
        h.card_ids(ListArgs::default()),
        ["PR_3", "PR_2", "PR_6", "PR_5", "PR_1", "PR_4"]
    );
}

#[test]
fn added_at_is_when_the_card_first_showed_and_never_moves() {
    // DESIGN.md, "When cards show, and watching": Restore and a return do
    // not change it.
    let mut h = H::new();
    let added = h.at();
    let draft = IngestPr {
        is_draft: true,
        ..other("PR_1")
    };
    h.prs(vec![draft]);
    assert!(h.visible("PR_1"), "a Draft of someone else shows too");
    assert_eq!(h.card(&key("PR_1")).unwrap().added_at, Some(added));

    let e = h.ev("E_1", "PR_1", IngestKind::Comment);
    h.push(vec![other("PR_1")], vec![e], vec![]);
    assert_eq!(h.card(&key("PR_1")).unwrap().added_at, Some(added));

    h.dismiss(&key("PR_1")).unwrap();
    h.restore(&key("PR_1")).unwrap();
    assert_eq!(h.card(&key("PR_1")).unwrap().added_at, Some(added));
    h.dismiss(&key("PR_1")).unwrap();
    let mention = h.ev("E_2", "PR_1", IngestKind::Mentioned);
    h.events(vec![mention]);
    assert!(h.visible("PR_1"), "back by a mention");
    assert_eq!(h.card(&key("PR_1")).unwrap().added_at, Some(added));
}

#[test]
fn an_old_pr_never_drops_out() {
    // DESIGN.md, "Dismiss": the 0.3 rule of 14 days without an update is
    // gone.
    let mut h = H::new();
    h.prs(vec![other("PR_1")]);
    h.advance(90 * DAY);
    h.tick();
    assert!(h.visible("PR_1"));
}

#[test]
fn an_unreadable_pr_comes_back_with_its_state() {
    let mut h = H::new();
    let e = h.ev("E_1", "PR_1", IngestKind::Comment);
    h.push(vec![pr("PR_1")], vec![e], vec![]);
    let added = h.card(&key("PR_1")).unwrap().added_at;
    h.read(&["E_1"]);
    h.missing("PR_1");
    assert!(!h.visible("PR_1"));
    assert!(not_found(h.engine.status(ME, &key("PR_1"), &h.now)));
    assert!(not_found(h.dismiss(&key("PR_1"))));
    h.prs(vec![pr("PR_1")]);
    assert!(h.visible("PR_1"));
    let card = h.card(&key("PR_1")).unwrap();
    assert_eq!(card.added_at, added);
    assert!(!card.rows[0].unread);
}

#[test]
fn a_pr_absent_from_an_ingest_is_unchanged() {
    let mut h = H::new();
    h.prs(vec![pr("PR_1")]);
    h.prs(vec![pr("PR_2")]);
    assert!(h.visible("PR_1"));
}

#[test]
fn activity_shows_only_rows_of_shown_cards_newest_first_ties_by_id() {
    let mut h = H::new();
    let at = h.at();
    let a = h.ev_at("E_2", "PR_1", IngestKind::Comment, at);
    let b = h.ev_at("E_1", "PR_2", IngestKind::Comment, at);
    let c = h.ev_at("E_3", "PR_1", IngestKind::Comment, at + 5);
    h.push(vec![pr("PR_1"), pr("PR_2")], vec![a, b, c], vec![]);
    let rows = h.activity(ActivityArgs::default());
    assert_eq!(ids(&rows), ["E_3", "E_1", "E_2"]);
    let card = h.card(&key("PR_1")).unwrap();
    assert_eq!(ids(&card.rows), ["E_3", "E_2"]);

    // DESIGN.md, "CLI activity": no rows of a dismissed PR.
    h.dismiss(&key("PR_1")).unwrap();
    let rows = h.activity(ActivityArgs::default());
    assert_eq!(ids(&rows), ["E_1"]);
}

#[test]
fn the_authored_by_me_filter() {
    let mut h = H::new();
    h.prs(vec![pr("PR_1"), other("PR_2")]);
    let authored = ListArgs {
        filter: PrFilter::Authored,
        ..ListArgs::default()
    };
    assert_eq!(h.card_ids(authored), ["PR_1"]);
    assert_eq!(h.card_ids(ListArgs::default()).len(), 2);
}

#[test]
fn sections_follow_the_registration_order_with_public_last() {
    let mut h = H::new();
    h.engine
        .owner_add(ACCOUNT, "later", OwnerKind::Org, None, &h.now)
        .unwrap();
    let public = IngestPr {
        owner: "elsewhere".into(),
        ..other("PR_1")
    };
    let later = IngestPr {
        owner: "later".into(),
        ..other("PR_2")
    };
    h.prs(vec![public]);
    h.prs(vec![later]);
    h.prs(vec![other("PR_3")]);
    // org, later, then Public, whatever the order the cards came in.
    assert_eq!(h.card_ids(ListArgs::default()), ["PR_3", "PR_2", "PR_1"]);
    let names: Vec<String> = h.account().owners.into_iter().map(|o| o.name).collect();
    assert_eq!(names, ["org", "later", "Public"]);
}

// ---------------------------------------------------------------- search

/// DESIGN.md, "What the filters mean": the examples the Swift tests share.
#[test]
fn search_follows_the_examples_of_the_design() {
    let mut h = H::new();
    let example = IngestPr {
        owner: "example-org".into(),
        repo: "api".into(),
        number: 407,
        title: "Retry the upload".into(),
        author: "alice".into(),
        base: "main".into(),
        head: "fix/retry".into(),
        ..other("PR_407")
    };
    let mut row = h.ev("E_1", "PR_407", IngestKind::Comment);
    row.actor = Some("bob".into());
    row.text = Some("Looks good to me".into());
    h.push(vec![example, other("PR_2")], vec![row], vec![]);
    let found = |h: &H, text: &str| {
        let mut ids = h.card_ids(ListArgs {
            search: Some(text.into()),
            ..ListArgs::default()
        });
        ids.sort();
        ids
    };
    // (text, matches example-org/api#407)
    let cases = [
        ("api 407", true),
        ("#407", true),
        ("api #407", true),
        ("API", true),
        ("example-org/api#407", true),
        ("retry upload", true),
        ("ALICE", true),
        ("fix/retry", true),
        ("good bob", true),
        ("api #408", false),
        ("nobody", false),
    ];
    for (text, matches) in cases {
        assert_eq!(
            found(&h, text).contains(&"PR_407".to_string()),
            matches,
            "{text}"
        );
    }
    assert_eq!(found(&h, "  "), ["PR_2", "PR_407"], "blank is no search");
    assert_eq!(found(&h, ""), ["PR_2", "PR_407"]);
    // Activity hides rows: the PR's fields or the row's own text and actor.
    let rows = |text: &str| {
        ids(&h.activity(ActivityArgs {
            search: Some(text.into()),
            ..ActivityArgs::default()
        }))
    };
    assert_eq!(rows("api #407"), ["E_1"]);
    assert_eq!(rows("bob"), ["E_1"]);
    assert!(rows("bob PR_2").is_empty());
}

#[test]
fn ties_go_by_the_key_as_a_string() {
    // DESIGN.md, "All", "Order": cards added at once without rows go by
    // their PR key as a string (`PR_10` before `PR_9`), as the app sorts
    // them (ShiibarGhCoreTests, RecentActivityTests, the same values).
    let mut h = H::new();
    h.prs(vec![other("PR_9"), other("PR_10"), other("PR_2")]);
    assert_eq!(h.card_ids(ListArgs::default()), ["PR_10", "PR_2", "PR_9"]);
}

/// DESIGN.md, "Wire format": `list`'s `hidden` names the PRs the daemon
/// keeps but does not list (an unreadable PR, a disabled owner's PR) with
/// every row they hold, so the app keeps their cards' memories; a listed
/// PR is not in it.
#[test]
fn hidden_names_the_unreadable_and_the_disabled_owners_prs_with_their_rows() {
    let mut h = H::new();
    let e = h.ev("E_1", "PR_1", IngestKind::Comment);
    h.push(vec![pr("PR_1"), pr("PR_2")], vec![e], vec![]);
    let card = h.card(&key("PR_1")).unwrap();
    let one = card.id.clone();
    let two = h.card(&key("PR_2")).unwrap().id;
    let row_ids: Vec<String> = card.rows.iter().map(|r| r.id.clone()).collect();
    assert_eq!(row_ids.len(), 1);
    assert!(
        h.engine.hidden_cards(Some(ME)).unwrap().is_empty(),
        "all listed"
    );

    h.missing("PR_1");
    assert!(!h.visible("PR_1"));
    assert_eq!(
        h.engine.hidden_cards(Some(ME)).unwrap(),
        vec![HiddenCard {
            id: one.clone(),
            row_ids: row_ids.clone(),
        }],
        "unreadable"
    );

    let owner = h.owner_id(ORG);
    h.engine.owner_enable(&owner, false, &h.now);
    let hidden = h.engine.hidden_cards(Some(ME)).unwrap();
    let ids: Vec<&str> = hidden.iter().map(|c| c.id.as_str()).collect();
    assert_eq!(
        ids,
        [one.as_str(), two.as_str()],
        "the disabled owner's PRs"
    );
    assert_eq!(hidden[0].row_ids, row_ids);
    assert!(hidden[1].row_ids.is_empty());
    assert!(
        h.engine.hidden_cards(None).unwrap().len() == 2,
        "every account"
    );
}

/// DESIGN.md, "Wire format", "Row body": `held_rows` names every row of the
/// listed PRs, a row of a kind whose List is off included (the card's
/// `rows` leaves it out), so the app keeps that row's memories.
#[test]
fn held_rows_name_the_rows_a_list_off_kind_hides() {
    let mut h = H::new();
    let a = h.ev("E_1", "PR_1", IngestKind::Comment);
    let b = h.ev("E_2", "PR_1", IngestKind::Approved);
    h.push(vec![pr("PR_1")], vec![a, b], vec![]);
    h.table(EventKind::Approved, EventColumn::List, false);
    let card = h.card(&key("PR_1")).unwrap();
    let shown: Vec<String> = card.rows.iter().map(|r| r.id.clone()).collect();
    let (hidden, held) = h.engine.kept_rows(Some(ME)).unwrap();
    assert!(hidden.is_empty());
    assert!(held.len() > shown.len(), "held {held:?}, shown {shown:?}");
    for id in &shown {
        assert!(held.contains(id), "{id}");
    }
    // Unreadable: the PR's rows move to `hidden`, none stays in `held_rows`.
    h.missing("PR_1");
    let (hidden, held) = h.engine.kept_rows(Some(ME)).unwrap();
    assert!(held.is_empty());
    assert_eq!(hidden.len(), 1);
    assert_eq!(hidden[0].row_ids.len(), 2);
}
