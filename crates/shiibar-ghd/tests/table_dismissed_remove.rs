//! Rule table: `dismissed_remove`, the Remove from Dismissed of the
//! Dismissed list. DESIGN.md: "Dismissed list" (Remove from Dismissed),
//! "Remove record", "Card states" and "Wire format" (`dismissed_remove`).

mod support;

use shiibar_gh_proto::*;
use shiibar_ghd::engine::CmdError;
use support::*;

fn merged(pr: IngestPr) -> IngestPr {
    IngestPr {
        state: PrState::Merged,
        ..pr
    }
}

fn remove(h: &mut H, names: &[&str]) -> Result<Vec<String>, CmdError> {
    let names: Vec<String> = names.iter().map(|n| n.to_string()).collect();
    h.engine.set_clock(&h.now.clone());
    h.engine.dismissed_remove(ME, &names)
}

fn search(h: &mut H, id: &str, updated_at: i64, open: bool) {
    let ingest = Ingest {
        search: vec![SearchHit {
            id: id.into(),
            updated_at,
            open,
            events_fetched: true,
        }],
        ..Ingest::default()
    };
    h.engine.ingest(ACCOUNT, ingest, &h.now.clone()).unwrap();
    h.advance(1);
}

fn dismissed_ids(h: &H) -> Vec<String> {
    h.dismissed_cards().iter().map(|c| short(&c.id)).collect()
}

fn not_listed(result: Result<Vec<String>, CmdError>, shown: &str) {
    match result {
        Err(CmdError::NotFound(text)) => {
            assert_eq!(text, format!("{shown} is not in the Dismissed list"))
        }
        other => panic!("{shown}: {other:?}"),
    }
}

#[test]
fn an_open_pr_leaves_a_record_like_the_automatic_remove() {
    let mut h = H::new();
    let e = h.ev("E_1", "PR_1", IngestKind::Comment);
    h.push(vec![other("PR_1")], vec![e], vec![]);
    h.place(
        &key("PR_1"),
        PlaceTab::Review,
        Some(Section::Doing),
        None,
        None,
    )
    .unwrap();
    h.dismiss(&key("PR_1")).unwrap();
    let removed = remove(&mut h, &[&key("PR_1")]).unwrap();
    assert_eq!(removed, [key("PR_1")]);
    assert!(h.engine.pr_record(&full("PR_1")).is_none(), "card gone");
    assert!(!h.has_row("E_1"), "rows gone");
    assert!(dismissed_ids(&h).is_empty());
    let record = h.engine.record(&full("PR_1")).expect("a record");
    assert_eq!(record.updated_at, T0);
    // Found again with a comment: not shown; with a mention: back as a newly
    // found PR, without its old place.
    let later = IngestPr {
        updated_at: T0 + 100,
        ..other("PR_1")
    };
    let comment = h.ev("E_2", "PR_1", IngestKind::Comment);
    h.push(vec![later.clone()], vec![comment], vec![]);
    assert!(h.engine.pr_record(&full("PR_1")).is_none());
    let mention = h.ev("E_3", "PR_1", IngestKind::Mentioned);
    h.push(vec![later], vec![mention], vec![]);
    assert!(h.visible("PR_1"));
    assert_eq!(h.placement("PR_1"), None);
    assert!(h.engine.record(&full("PR_1")).is_none());
}

#[test]
fn a_closed_pr_leaves_nothing_and_shows_only_through_a_return_trigger() {
    let mut h = H::new();
    h.prs(vec![other("PR_1"), other("PR_2")]);
    h.prs(vec![merged(other("PR_1"))]);
    h.dismiss(&key("PR_1")).unwrap();
    h.dismiss(&key("PR_2")).unwrap();
    h.advance(DAY);
    assert_eq!(remove(&mut h, &[&key("PR_1")]).unwrap(), [key("PR_1")]);
    assert!(h.engine.pr_record(&full("PR_1")).is_none(), "card gone");
    assert!(h.engine.record(&full("PR_1")).is_none(), "no record");
    assert_eq!(dismissed_ids(&h), ["PR_2"], "out of the list and its count");
    // A closed PR search brings it with an event that is no return trigger:
    // not taken.
    let comment = h.ev("E_1", "PR_1", IngestKind::CommentOther);
    h.push(vec![merged(other("PR_1"))], vec![comment], vec![]);
    assert!(h.engine.pr_record(&full("PR_1")).is_none(), "not taken");
    // A mention brings it back.
    let mention = h.ev("M_1", "PR_1", IngestKind::Mentioned);
    h.push(vec![merged(other("PR_1"))], vec![mention], vec![]);
    assert!(h.visible("PR_1"), "back through the mention");
    assert!(h.has_row("M_1"));
}

#[test]
fn a_pr_seen_closed_while_dismissed_counts_as_closed() {
    let mut h = H::new();
    h.prs(vec![other("PR_1")]);
    h.dismiss(&key("PR_1")).unwrap();
    search(&mut h, "PR_1", T0 + 50, false);
    remove(&mut h, &[&key("PR_1")]).unwrap();
    assert!(h.engine.record(&full("PR_1")).is_none(), "a closed PR");
}

#[test]
fn every_pr_is_checked_before_any_is_removed() {
    type Check = fn(&Result<Vec<String>, CmdError>) -> bool;
    // (name, names, the error wanted)
    let cases: [(&str, &[&str], Check); 4] = [
        ("one not dismissed", &["org/app#1", "org/app#3"], |r| {
            matches!(r, Err(CmdError::NotFound(_)))
        }),
        ("one unknown", &["org/app#1", "org/app#99"], |r| {
            matches!(r, Err(CmdError::NotFound(_)))
        }),
        ("not a PR name", &["org/app#1", "nonsense"], |r| {
            matches!(r, Err(CmdError::Invalid(_)))
        }),
        ("none", &[], |r| matches!(r, Err(CmdError::Invalid(_)))),
    ];
    for (name, names, check) in cases {
        let mut h = H::new();
        h.prs(vec![other("PR_1"), other("PR_2"), other("PR_3")]);
        h.dismiss(&key("PR_1")).unwrap();
        h.dismiss(&key("PR_2")).unwrap();
        let result = remove(&mut h, names);
        assert!(check(&result), "{name}: {result:?}");
        let mut left = dismissed_ids(&h);
        left.sort();
        assert_eq!(left, ["PR_1", "PR_2"], "{name}: nothing changed");
        assert!(h.visible("PR_3"), "{name}");
        assert!(h.engine.records_of(ACCOUNT).is_empty(), "{name}");
    }
}

#[test]
fn the_answer_names_each_pr_once() {
    let mut h = H::new();
    h.prs(vec![other("PR_1"), other("PR_2")]);
    h.dismiss(&key("PR_1")).unwrap();
    h.dismiss(&key("PR_2")).unwrap();
    let removed = remove(
        &mut h,
        &["org/app#2", "org/app#1", "ORG/APP#2", "org/app#1"],
    )
    .unwrap();
    assert_eq!(removed, ["org/app#2", "org/app#1"]);
    assert!(dismissed_ids(&h).is_empty());
}

#[test]
fn it_runs_while_the_popover_is_open() {
    let mut h = H::new();
    h.prs(vec![other("PR_1")]);
    h.dismiss(&key("PR_1")).unwrap();
    h.open();
    remove(&mut h, &[&key("PR_1")]).unwrap();
    assert!(h.engine.pr_record(&full("PR_1")).is_none());
    assert!(dismissed_ids(&h).is_empty());
}

#[test]
fn another_accounts_pr_is_not_found() {
    let mut h = H::new();
    h.add_other();
    h.push_to(OTHER, vec![other("PR_9")], vec![], vec![])
        .unwrap();
    let now = h.now.clone();
    h.engine.dismiss(YOU, &key("PR_9"), &now).unwrap();
    assert!(not_found(remove(&mut h, &[&key("PR_9")])));
    assert!(h.engine.pr_record(&format!("{OTHER}:PR_9")).is_some());
}

#[test]
fn the_first_problem_in_order_answers_with_the_design_text() {
    let mut h = H::new();
    h.prs(vec![other("PR_1"), other("PR_3")]);
    h.dismiss(&key("PR_1")).unwrap();
    not_listed(
        remove(&mut h, &["org/app#1", "ORG/APP#3", "org/app#99"]),
        "org/app#3",
    );
    not_listed(remove(&mut h, &["org/app#99", "org/app#3"]), "org/app#99");
    assert!(invalid(remove(&mut h, &["nonsense", "org/app#99"])));
    assert!(h.dismissed("PR_1"), "nothing changed");
}

/// DESIGN.md, "Wire format": every PR outside the Dismissed list is
/// `not_found`: one with only its Remove record left (by Remove or by the
/// automatic Remove), and the cards of a disabled owner and unreadable PRs
/// even while dismissed.
#[test]
fn a_pr_outside_the_dismissed_list_is_not_found() {
    let mut h = H::new();
    h.prs(vec![other("PR_1"), other("PR_2"), other("PR_3")]);
    h.dismiss(&key("PR_1")).unwrap();
    h.dismiss(&key("PR_2")).unwrap();
    remove(&mut h, &[&key("PR_1")]).unwrap();
    assert!(h.engine.record(&full("PR_1")).is_some());
    not_listed(remove(&mut h, &[&key("PR_1")]), "org/app#1");
    // The automatic Remove leaves the same record.
    h.set_time(T0 + 8 * DAY);
    h.tick();
    assert!(h.engine.record(&full("PR_2")).is_some());
    not_listed(remove(&mut h, &[&key("PR_2")]), "org/app#2");
    // Dismissed, but of a disabled owner, or no longer readable.
    h.dismiss(&key("PR_3")).unwrap();
    let org = h.owner_id(ORG);
    h.engine.owner_enable(&org, false, &h.now.clone());
    not_listed(remove(&mut h, &[&key("PR_3")]), "org/app#3");
    h.engine.owner_enable(&org, true, &h.now.clone());
    h.missing("PR_3");
    not_listed(remove(&mut h, &[&key("PR_3")]), "org/app#3");
    assert!(h.dismissed("PR_3"), "nothing changed");
}
