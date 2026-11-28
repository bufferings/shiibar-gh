//! GitHub answers to `Ingest` values. Every table reads GraphQL or REST JSON
//! and checks the `Ingest` piece it becomes. docs/tasks/M2.md, "PR values",
//! "Failed check names", "Event kinds" and "Collecting a newly found PR";
//! DESIGN.md (M4), "Row kind decisions".

use serde_json::{Value, json};
use shiibar_gh_proto::{BaseStatus, Checks, IngestKind as EventKind, Review, SearchHit};
use shiibar_ghd::convert::{self, Ctx, EventInput, StatusExtra};
use shiibar_ghd::model::{self, OwnComment, TeamRec, ThreadRec};
use std::collections::{BTreeMap, BTreeSet};

const ME: &str = "me";
/// 2027-01-15T08:00:00Z
const T0: i64 = 1_800_000_000;

fn iso(at: i64) -> String {
    shiibar_ghd::github::format_time(at)
}

fn teams() -> Vec<TeamRec> {
    vec![TeamRec {
        database_id: 42,
        slug: "core".into(),
        org: Some("org".into()),
    }]
}

fn ctx(teams: &[TeamRec]) -> Ctx<'_> {
    Ctx { viewer: ME, teams }
}

fn user(login: &str) -> Value {
    json!({"__typename":"User","login":login})
}

fn bot(login: &str) -> Value {
    json!({"__typename":"Bot","login":login})
}

fn reviews(list: &[(&str, &str)]) -> Value {
    json!({"nodes": list.iter().map(|(state, who)| json!({"state":state,"author":{"login":who}})).collect::<Vec<_>>()})
}

// ------------------------------------------------------------- PR values

#[test]
fn changes_requested_by_names_the_first_reviewer_and_counts_the_rest() {
    let cases = [
        (vec![], None),
        (vec![("APPROVED", "a")], None),
        (vec![("CHANGES_REQUESTED", "alice")], Some("alice")),
        (
            vec![
                ("CHANGES_REQUESTED", "alice"),
                ("APPROVED", "x"),
                ("CHANGES_REQUESTED", "bob"),
            ],
            Some("alice +1"),
        ),
        (
            vec![
                ("CHANGES_REQUESTED", "a"),
                ("CHANGES_REQUESTED", "b"),
                ("CHANGES_REQUESTED", "c"),
            ],
            Some("a +2"),
        ),
    ];
    for (list, expect) in cases {
        assert_eq!(
            convert::changes_requested_by(&reviews(&list)).as_deref(),
            expect,
            "{list:?}"
        );
    }
}

#[test]
fn review_comes_from_the_decision_else_from_the_latest_reviews() {
    let cases = [
        (json!("APPROVED"), vec![], Review::Approved),
        (json!("CHANGES_REQUESTED"), vec![], Review::ChangesRequested),
        (
            json!("REVIEW_REQUIRED"),
            vec![("APPROVED", "a")],
            Review::ReviewRequired,
        ),
        (json!(null), vec![], Review::None),
        (json!(null), vec![("APPROVED", "a")], Review::Approved),
        (
            json!(null),
            vec![("APPROVED", "a"), ("CHANGES_REQUESTED", "b")],
            Review::ChangesRequested,
        ),
        (json!(null), vec![("COMMENTED", "a")], Review::None),
    ];
    for (decision, list, expect) in cases {
        assert_eq!(
            convert::review_value(&decision, &reviews(&list)),
            expect,
            "{decision} {list:?}"
        );
    }
}

#[test]
fn checks_follow_the_rollup_state() {
    let cases = [
        (json!({"state":"SUCCESS"}), Checks::Passed),
        (json!({"state":"PENDING"}), Checks::InProgress),
        (json!({"state":"EXPECTED"}), Checks::InProgress),
        (json!({"state":"FAILURE"}), Checks::Failed),
        (json!({"state":"ERROR"}), Checks::Failed),
        (json!(null), Checks::None),
    ];
    for (rollup, expect) in cases {
        assert_eq!(convert::checks_value(&rollup), expect, "{rollup}");
    }
}

#[test]
fn base_and_mergeable_from_mergeable_merge_state_and_behind_by() {
    use model::BaseStatus as Stored;
    type Case = (
        &'static str,
        &'static str,
        Option<i64>,
        Option<(Stored, bool)>,
        (BaseStatus, bool),
    );
    let cases: [Case; 10] = [
        (
            "MERGEABLE",
            "CLEAN",
            Some(0),
            None,
            (BaseStatus::UpToDate, true),
        ),
        (
            "MERGEABLE",
            "BEHIND",
            Some(3),
            None,
            (BaseStatus::Behind, false),
        ),
        (
            "MERGEABLE",
            "BLOCKED",
            Some(0),
            None,
            (BaseStatus::UpToDate, false),
        ),
        (
            "CONFLICTING",
            "DIRTY",
            Some(2),
            None,
            (BaseStatus::Conflicts, false),
        ),
        (
            "CONFLICTING",
            "DIRTY",
            None,
            None,
            (BaseStatus::Conflicts, false),
        ),
        // behindBy unreadable: Conflicts or blank.
        ("MERGEABLE", "CLEAN", None, None, (BaseStatus::None, true)),
        // UNKNOWN keeps both previous values.
        (
            "UNKNOWN",
            "UNKNOWN",
            Some(0),
            Some((Stored::Behind, true)),
            (BaseStatus::Behind, true),
        ),
        (
            "UNKNOWN",
            "UNKNOWN",
            None,
            Some((Stored::Conflicts, false)),
            (BaseStatus::Conflicts, false),
        ),
        // UNKNOWN on a PR seen for the first time: blank and not mergeable.
        (
            "UNKNOWN",
            "UNKNOWN",
            Some(0),
            None,
            (BaseStatus::None, false),
        ),
        ("UNKNOWN", "CLEAN", Some(0), None, (BaseStatus::None, false)),
    ];
    for (mergeable, state, behind, previous, expect) in cases {
        assert_eq!(
            convert::base_values(mergeable, state, behind, previous),
            expect,
            "{mergeable} {state} {behind:?} {previous:?}"
        );
    }
}

fn status_node(patch: Value) -> Value {
    let mut node = json!({
        "id":"PR_1","number":7,"url":"https://github.com/org/app/pull/7","title":"Fix",
        "state":"OPEN","isDraft":false,"updatedAt":iso(T0),"isCrossRepository":false,
        "author":user(ME),"repository":{"name":"app","isPrivate":true,"owner":{"login":"Org"}},
        "baseRefName":"main","headRefName":"fix","headRefOid":"abc",
        "reviewDecision":null,"latestOpinionatedReviews":{"nodes":[]},
        "statusCheckRollup":{"state":"FAILURE"},"mergeable":"MERGEABLE","mergeStateStatus":"BLOCKED",
        "reviewRequests":{"nodes":[]}
    });
    for (key, value) in patch.as_object().unwrap() {
        node[key] = value.clone();
    }
    node
}

#[test]
fn a_status_node_becomes_an_ingest_pr() {
    let t = teams();
    let extra = StatusExtra {
        behind_by: Some(2),
        failed_check: Some("build +1".into()),
        ..StatusExtra::default()
    };
    let pr = convert::pr_values(&status_node(json!({})), &extra, ctx(&t)).unwrap();
    assert_eq!(pr.id, "PR_1");
    assert_eq!(
        (pr.owner.as_str(), pr.repo.as_str(), pr.number),
        ("Org", "app", 7)
    );
    assert_eq!(pr.author, "me");
    assert_eq!(pr.author_avatar_url, None, "no avatarUrl in the answer");
    assert_eq!((pr.base.as_str(), pr.head.as_str()), ("main", "fix"));
    assert_eq!(pr.state, shiibar_gh_proto::PrState::Open);
    assert_eq!(pr.checks, Checks::Failed);
    assert_eq!(pr.base_status, BaseStatus::Behind);
    assert!(!pr.mergeable);
    assert_eq!(pr.failed_check.as_deref(), Some("build +1"));
    assert_eq!(pr.updated_at, T0);
    assert!(pr.is_private);
    assert_eq!(pr.links.checks, "https://github.com/org/app/pull/7/checks");
    assert_eq!(pr.links.review, pr.url);
    assert_eq!(pr.links.base, pr.url);
}

/// DESIGN.md, "Card", "GitHub labels": the labels in the order GitHub gave
/// them (by name), their colors as given, and how many more there are.
#[test]
fn labels_come_from_the_labels_connection() {
    let t = teams();
    let names = |pr: &shiibar_gh_proto::IngestPr| -> Vec<(String, String)> {
        pr.labels
            .clone()
            .unwrap()
            .into_iter()
            .map(|l| (l.name, l.color))
            .collect()
    };
    let node = status_node(json!({"labels":{"totalCount":2,"nodes":[
        {"name":"bug","color":"d73a4a"},{"name":"good first issue","color":"7057FF"}]}}));
    let pr = convert::pr_values(&node, &StatusExtra::default(), ctx(&t)).unwrap();
    assert_eq!(
        names(&pr),
        [
            ("bug".to_string(), "d73a4a".to_string()),
            ("good first issue".to_string(), "7057FF".to_string())
        ]
    );
    assert_eq!(pr.labels_more, Some(0));
    // More than the 20 fetched.
    let twenty: Vec<Value> = (0..20)
        .map(|i| json!({"name":format!("area-{i:02}"),"color":"ededed"}))
        .collect();
    let node = status_node(json!({"labels":{"totalCount":23,"nodes":twenty}}));
    let pr = convert::pr_values(&node, &StatusExtra::default(), ctx(&t)).unwrap();
    assert_eq!(pr.labels.as_ref().unwrap().len(), 20);
    assert_eq!(pr.labels_more, Some(3));
    // None at all.
    let node = status_node(json!({"labels":{"totalCount":0,"nodes":[]}}));
    let pr = convert::pr_values(&node, &StatusExtra::default(), ctx(&t)).unwrap();
    assert_eq!(pr.labels, Some(vec![]));
    // A connection without its list keeps the saved labels.
    for nodes in [json!(null), json!({}), json!("bug")] {
        let node = status_node(json!({"labels":{"totalCount":2,"nodes":nodes}}));
        let pr = convert::pr_values(&node, &StatusExtra::default(), ctx(&t)).unwrap();
        assert_eq!((pr.labels, pr.labels_more), (None, None), "{node}");
    }
    // An answer without the connection keeps the saved labels.
    let pr = convert::pr_values(&status_node(json!({})), &StatusExtra::default(), ctx(&t)).unwrap();
    assert_eq!((pr.labels, pr.labels_more), (None, None));
}

#[test]
fn a_deleted_author_is_an_empty_login() {
    let t = teams();
    let pr = convert::pr_values(
        &status_node(json!({"author":null})),
        &StatusExtra::default(),
        ctx(&t),
    )
    .unwrap();
    assert_eq!(pr.author, "");
    assert_eq!(pr.author_avatar_url, None);
}

#[test]
fn the_author_avatar_comes_from_avatar_url() {
    let t = teams();
    let author = json!({"__typename":"User","login":"alice",
        "avatarUrl":"https://avatars.githubusercontent.com/u/1?s=32&v=4"});
    let pr = convert::pr_values(
        &status_node(json!({ "author": author })),
        &StatusExtra::default(),
        ctx(&t),
    )
    .unwrap();
    assert_eq!(
        pr.author_avatar_url.as_deref(),
        Some("https://avatars.githubusercontent.com/u/1?s=32&v=4")
    );
}

#[test]
fn states_become_lowercase() {
    let t = teams();
    for (state, expect) in [
        ("OPEN", shiibar_gh_proto::PrState::Open),
        ("MERGED", shiibar_gh_proto::PrState::Merged),
        ("CLOSED", shiibar_gh_proto::PrState::Closed),
    ] {
        let pr = convert::pr_values(
            &status_node(json!({"state":state})),
            &StatusExtra::default(),
            ctx(&t),
        )
        .unwrap();
        assert_eq!(pr.state, expect);
    }
}

#[test]
fn review_requests_split_the_viewer_and_the_viewers_teams() {
    let t = teams();
    let request = |reviewer: Value| json!({"requestedReviewer": reviewer});
    let cases = [
        (vec![request(user("ME"))], (true, false)),
        (vec![request(user("alice"))], (false, false)),
        (
            vec![request(
                json!({"__typename":"Team","databaseId":42,"slug":"core"}),
            )],
            (false, true),
        ),
        (
            vec![request(
                json!({"__typename":"Team","databaseId":7,"slug":"other"}),
            )],
            (false, false),
        ),
        (
            vec![request(json!({"__typename":"Bot","login":"x"}))],
            (false, false),
        ),
        (vec![request(json!(null))], (false, false)),
    ];
    for (nodes, (me, team)) in cases {
        let r = convert::requested(&json!({"nodes": nodes}), ctx(&t));
        assert_eq!((r.me, r.team), (me, team), "{nodes:?}");
    }
}

#[test]
fn assignees_come_from_the_assignees_connection() {
    let t = teams();
    let node =
        status_node(json!({"assignees":{"nodes":[{"login":"me"},{"login":"bob"},{"login":null}]}}));
    let pr = convert::pr_values(&node, &StatusExtra::default(), ctx(&t)).unwrap();
    assert_eq!(pr.assignees, ["me", "bob"]);
    let none =
        convert::pr_values(&status_node(json!({})), &StatusExtra::default(), ctx(&t)).unwrap();
    assert!(none.assignees.is_empty());
}

// ------------------------------------------------------ failed check names

fn job(name: &str, conclusion: Value) -> Value {
    json!({"name":name,"status":"completed","conclusion":conclusion})
}

#[test]
fn failed_check_names_come_from_jobs_then_commit_statuses() {
    let runs = json!({"workflow_runs":[
        {"id":1,"event":"pull_request"},
        {"id":2,"event":"dynamic"},
        {"id":3,"event":"push"}
    ]});
    let jobs = vec![
        (
            1,
            json!({"jobs":[
                job("lint", json!("success")),
                job("build", json!("failure")),
                job("docs", json!("skipped")),
                job("slow", json!(null)),
                job("flaky", json!("neutral")),
            ]}),
        ),
        (2, json!({"jobs":[job("Copilot review", json!("failure"))]})),
        (
            3,
            json!({"jobs":[job("deploy", json!("cancelled")), job("e2e", json!("timed_out"))]}),
        ),
    ];
    let contexts = json!({"nodes":[
        {"__typename":"StatusContext","context":"ci/legacy","state":"FAILURE"},
        {"__typename":"StatusContext","context":"ci/pending","state":"PENDING"},
        {"__typename":"StatusContext","context":"ci/expected","state":"EXPECTED"},
        {"__typename":"StatusContext","context":"ci/error","state":"ERROR"},
        null
    ]});
    assert_eq!(
        convert::failed_check_name(&runs, &jobs, &contexts).as_deref(),
        Some("build +4"),
        "build, deploy, e2e, ci/legacy, ci/error; dynamic left out"
    );
    assert_eq!(convert::runs_to_read(&runs), [1, 3]);
}

#[test]
fn failed_check_name_cases() {
    let none = json!(null);
    let cases = [
        // Only a Commit status failed.
        (
            json!({"workflow_runs":[]}),
            vec![],
            json!({"nodes":[{"context":"ci/x","state":"ERROR"}]}),
            Some("ci/x"),
        ),
        // One job, nothing else.
        (
            json!({"workflow_runs":[{"id":9,"event":"pull_request"}]}),
            vec![(9, json!({"jobs":[job("test", json!("action_required"))]}))],
            none.clone(),
            Some("test"),
        ),
        // Nothing named: no text.
        (json!(null), vec![], none.clone(), None),
        (
            json!({"workflow_runs":[{"id":9,"event":"pull_request"}]}),
            vec![(9, json!({"jobs":[job("test", json!("success"))]}))],
            none.clone(),
            None,
        ),
    ];
    for (runs, jobs, contexts, expect) in cases {
        assert_eq!(
            convert::failed_check_name(&runs, &jobs, &contexts).as_deref(),
            expect,
            "{runs}"
        );
    }
}

// ---------------------------------------------------------------- events

struct Pr {
    node: Value,
    timeline: Vec<Value>,
    threads: Vec<Value>,
    queue: Option<Vec<Value>>,
    since: i64,
    recorded: BTreeMap<String, ThreadRec>,
}

impl Pr {
    /// Record a thread: the time of my first comment, of the first mention.
    fn record(&mut self, id: &str, mine_at: Option<i64>, mention_at: Option<i64>) {
        self.recorded.insert(
            id.into(),
            ThreadRec {
                id: id.into(),
                pr_id: "PR_1".into(),
                mine_at,
                mention_at,
            },
        );
    }

    fn new(author: Value) -> Self {
        Self {
            node: json!({"id":"PR_1","url":"https://github.com/o/r/pull/1","author":author,
                         "bodyHTML":"","bodyText":"","createdAt":iso(T0 - 86_400)}),
            timeline: vec![],
            threads: vec![],
            queue: None,
            since: T0,
            recorded: BTreeMap::new(),
        }
    }

    fn mine() -> Self {
        Self::new(user(ME))
    }

    fn others() -> Self {
        Self::new(user("alice"))
    }

    fn run(&self) -> convert::EventOutput {
        let t = teams();
        convert::events(
            &EventInput {
                pr: &self.node,
                timeline: &self.timeline,
                threads: &self.threads,
                merge_queue: self.queue.as_deref(),
                since: self.since,
                zero_after: T0,
                recorded: &self.recorded,
            },
            ctx(&t),
        )
    }

    fn kinds(&self) -> Vec<(String, EventKind)> {
        self.run()
            .events
            .into_iter()
            .map(|e| (e.id, e.kind))
            .collect()
    }
}

/// A conversation comment, published when it is created.
fn comment(id: &str, author: Value, at: i64, html: &str) -> Value {
    json!({"__typename":"IssueComment","id":id,"url":format!("https://c/{id}"),
           "createdAt":iso(at),"publishedAt":iso(at),"bodyText":format!("text {id}"),
           "bodyHTML":html,"author":author})
}

/// A review drafted 30 seconds before it was submitted at `at`: its
/// `createdAt` and `publishedAt` are the time it was drafted.
fn review(id: &str, author: Value, at: i64, state: &str, body: &str) -> Value {
    json!({"__typename":"PullRequestReview","id":id,"url":format!("https://r/{id}"),
           "createdAt":iso(at - 30),"publishedAt":iso(at - 30),"submittedAt":iso(at),
           "state":state,"bodyText":body,"bodyHTML":body,"author":author})
}

fn thread(id: &str, comments: Vec<Value>) -> Value {
    json!({"id":id,"comments":{"nodes":comments}})
}

/// A review comment of a review submitted at once: drafted and published
/// at `at`.
fn inline(id: &str, author: Value, at: i64, html: &str) -> Value {
    drafted(id, author, at, Some(at), html)
}

/// A review comment drafted at `at` and published at `published`, or still
/// pending (`publishedAt` null, `state` `PENDING`).
fn drafted(id: &str, author: Value, at: i64, published: Option<i64>, html: &str) -> Value {
    json!({"id":id,"url":format!("https://i/{id}"),"createdAt":iso(at),
           "publishedAt":published.map(iso),
           "state":if published.is_some() { "SUBMITTED" } else { "PENDING" },
           "bodyText":format!("text {id}"),"bodyHTML":html,"author":author})
}

fn mention_link(login: &str) -> String {
    format!(
        "<p>hi <a class=\"user-mention notranslate\" data-hovercard-type=\"user\" href=\"https://github.com/{login}\">@{login}</a></p>"
    )
}

fn team_link(id: i64) -> String {
    format!(
        "<p><a class=\"team-mention js-team-mention notranslate\" data-id=\"{id}\" href=\"https://github.com/orgs/o/teams/core\">@o/core</a></p>"
    )
}

#[test]
fn comment_kinds_by_author_and_pr() {
    use EventKind::*;
    // (PR is mine, author, row)
    let cases = [
        (true, user("alice"), Some(Comment)),
        // DESIGN.md: a bot is judged like anyone.
        (true, bot("ci[bot]"), Some(Comment)),
        (true, user(ME), None),
        (true, user("Me"), None),
        // DESIGN.md, "Comment and Reply sources": Comment on other PRs.
        (false, user("alice"), Some(CommentOther)),
        (false, bot("ci[bot]"), Some(CommentOther)),
        (false, user(ME), None),
    ];
    for (mine, author, expect) in cases {
        let mut pr = if mine { Pr::mine() } else { Pr::others() };
        pr.timeline = vec![comment("C_1", author.clone(), T0 + 10, "")];
        let got: Vec<EventKind> = pr.kinds().into_iter().map(|(_, k)| k).collect();
        assert_eq!(
            got,
            expect.into_iter().collect::<Vec<_>>(),
            "{mine} {author}"
        );
    }
}

#[test]
fn review_bodies_on_my_pr() {
    use EventKind::*;
    let cases: [(&str, &str, &[EventKind]); 6] = [
        ("APPROVED", "LGTM", &[Approved, Comment]),
        ("APPROVED", "", &[Approved]),
        ("CHANGES_REQUESTED", "Please fix", &[Comment]),
        ("CHANGES_REQUESTED", "  ", &[]),
        ("COMMENTED", "Hm", &[Comment]),
        ("PENDING", "draft", &[]),
    ];
    for (state, body, expect) in cases {
        let mut pr = Pr::mine();
        pr.timeline = vec![review("R_1", user("alice"), T0 + 10, state, body)];
        let got: Vec<EventKind> = pr.kinds().into_iter().map(|(_, k)| k).collect();
        assert_eq!(got, expect, "{state} {body:?}");
    }
}

#[test]
fn an_approved_row_per_approving_review_by_someone_else_on_my_pr() {
    // (PR is mine, reviewer, approved rows)
    let cases = [
        (true, user("alice"), 1),
        (true, bot("ci[bot]"), 1),
        (true, user(ME), 0),
        (false, user("alice"), 0),
    ];
    for (mine, author, expect) in cases {
        let mut pr = if mine { Pr::mine() } else { Pr::others() };
        pr.timeline = vec![
            review("R_1", author.clone(), T0 + 10, "APPROVED", ""),
            review("R_2", author.clone(), T0 + 20, "APPROVED", ""),
        ];
        let events = pr.run().events;
        let approved: Vec<_> = events
            .iter()
            .filter(|e| e.kind == EventKind::Approved)
            .collect();
        assert_eq!(approved.len(), expect * 2, "{mine} {author}");
        if let Some(first) = approved.first() {
            assert_eq!(first.id, "R_1");
            assert_eq!(first.url, "https://r/R_1");
            assert_eq!(first.text, None, "an Approved row has no body");
            assert_eq!(first.actor.as_deref(), author["login"].as_str());
        }
    }
}

#[test]
fn inline_comments_on_my_pr_are_comments_one_row_each() {
    let mut pr = Pr::mine();
    pr.threads = vec![thread(
        "T_1",
        vec![
            inline("I_1", user("alice"), T0 + 10, ""),
            inline("I_2", user("bob"), T0 + 20, ""),
        ],
    )];
    assert_eq!(
        pr.kinds(),
        [
            ("I_1".to_string(), EventKind::Comment),
            ("I_2".to_string(), EventKind::Comment)
        ]
    );
}

#[test]
fn events_before_since_make_no_row() {
    let mut pr = Pr::mine();
    pr.timeline = vec![
        comment("OLD", user("alice"), T0 - 1, ""),
        comment("NEW", user("alice"), T0, ""),
    ];
    pr.threads = vec![thread(
        "T",
        vec![inline("I_OLD", user("alice"), T0 - 5, "")],
    )];
    assert_eq!(pr.kinds(), [("NEW".to_string(), EventKind::Comment)]);
}

#[test]
fn a_team_mention_link_of_my_team_is_a_mention() {
    let mut pr = Pr::others();
    pr.timeline = vec![
        comment("C_1", user("alice"), T0 + 10, &team_link(42)),
        comment("C_2", user("alice"), T0 + 20, &team_link(7)),
        comment(
            "C_3",
            user("alice"),
            T0 + 30,
            "<p>@o/core in plain text</p>",
        ),
    ];
    pr.threads = vec![thread(
        "T_1",
        vec![inline("I_1", user("bob"), T0 + 40, &team_link(42))],
    )];
    assert_eq!(
        pr.kinds(),
        [
            ("C_1".to_string(), EventKind::TeamMentioned),
            ("C_2".to_string(), EventKind::CommentOther),
            ("C_3".to_string(), EventKind::CommentOther),
            ("I_1".to_string(), EventKind::TeamMentioned)
        ],
        "another team's link and plain text are plain comments"
    );
}

#[test]
fn a_mention_of_me_and_my_team_is_mentioned_only() {
    let mut pr = Pr::others();
    let html = format!("{}{}", mention_link(ME), team_link(42));
    pr.timeline = vec![comment("C_1", user("alice"), T0 + 10, &html)];
    assert_eq!(pr.kinds(), [("C_1".to_string(), EventKind::Mentioned)]);
}

#[test]
fn a_team_mention_in_the_body_of_a_new_pr_is_a_mention() {
    let mut pr = Pr::others();
    pr.node["createdAt"] = json!(iso(T0 + 5));
    pr.node["bodyHTML"] = json!(team_link(42));
    pr.node["bodyText"] = json!("cc team");
    let e = pr.run().events.remove(0);
    assert_eq!(e.id, "PR_1:mention");
    assert_eq!(e.kind, EventKind::TeamMentioned);
    assert_eq!(e.text.as_deref(), Some("cc team"));
    pr.node["createdAt"] = json!(iso(T0 - 5));
    assert!(
        pr.run().events.is_empty(),
        "an older PR body is outside the window"
    );
}

#[test]
fn mention_links_are_read_from_the_html() {
    assert!(convert::mentions_user(&mention_link("Me"), "me"));
    assert!(!convert::mentions_user(&mention_link("meme"), "me"));
    assert!(!convert::mentions_user("<p>@me</p>", "me"));
    assert!(!convert::mentions_user(&mention_link("me"), ""));
    assert_eq!(convert::mentioned_teams(&team_link(42)), [42]);
    assert!(convert::mentioned_teams("<a class=\"user-mention\" data-id=\"3\">x</a>").is_empty());
}

#[test]
fn replies_count_in_recorded_threads_after_their_start() {
    use EventKind::*;
    // (my first comment, first mention, reply time, PR is mine, row)
    let cases = [
        (None, None, T0 + 10, false, None),
        (None, None, T0 + 10, true, Some(Comment)),
        (Some(T0 - 100), None, T0 + 10, false, Some(Reply)),
        (Some(T0 - 100), None, T0 + 10, true, Some(Reply)),
        (None, Some(T0 - 100), T0 + 10, false, Some(ReplyMentioned)),
        (None, Some(T0 - 100), T0 + 10, true, Some(ReplyMentioned)),
        // Both: a thread I commented in wins.
        (Some(T0 - 50), Some(T0 - 100), T0 + 10, false, Some(Reply)),
        // Only comments after the start count.
        (None, Some(T0 + 10), T0 + 10, false, None),
        (Some(T0 + 20), None, T0 + 10, false, None),
        (
            Some(T0 + 20),
            Some(T0 - 100),
            T0 + 10,
            false,
            Some(ReplyMentioned),
        ),
    ];
    for (mine_at, mention_at, at, mine, expect) in cases {
        let mut pr = if mine { Pr::mine() } else { Pr::others() };
        if mine_at.is_some() || mention_at.is_some() {
            pr.record("T_1", mine_at, mention_at);
        }
        pr.threads = vec![thread("T_1", vec![inline("I_1", user("alice"), at, "")])];
        let got: Vec<EventKind> = pr.kinds().into_iter().map(|(_, k)| k).collect();
        assert_eq!(
            got,
            expect.into_iter().collect::<Vec<_>>(),
            "{mine_at:?} {mention_at:?} {at} {mine}"
        );
    }
}

#[test]
fn a_mention_and_a_reply_at_once_is_a_mention() {
    let mut pr = Pr::others();
    pr.record("T_1", Some(T0 - 100), None);
    pr.threads = vec![thread(
        "T_1",
        vec![inline("I_1", user("alice"), T0 + 10, &mention_link(ME))],
    )];
    assert_eq!(pr.kinds(), [("I_1".to_string(), EventKind::Mentioned)]);
}

#[test]
fn threads_are_recorded_when_i_comment_or_am_mentioned() {
    let mut pr = Pr::others();
    pr.threads = vec![
        thread(
            "T_MINE",
            vec![
                inline("A", user("alice"), T0 + 5, ""),
                inline("B", user(ME), T0 + 10, ""),
                inline("C", user("alice"), T0 + 20, ""),
            ],
        ),
        thread(
            "T_MENTION",
            vec![
                inline("D", user("bob"), T0 + 30, &mention_link(ME)),
                inline("E", user("bob"), T0 + 40, ""),
            ],
        ),
        thread("T_OTHER", vec![inline("F", user("bob"), T0 + 50, "")]),
    ];
    let out = pr.run();
    let recorded: BTreeMap<&str, (Option<i64>, Option<i64>)> = out
        .threads
        .iter()
        .map(|t| (t.id.as_str(), (t.mine_at, t.mention_at)))
        .collect();
    assert_eq!(
        recorded,
        BTreeMap::from([
            ("T_MENTION", (None, Some(T0 + 30))),
            ("T_MINE", (Some(T0 + 10), None))
        ])
    );
    let kinds: Vec<(String, EventKind)> = out.events.into_iter().map(|e| (e.id, e.kind)).collect();
    assert_eq!(
        kinds,
        [
            ("C".to_string(), EventKind::Reply),
            ("D".to_string(), EventKind::Mentioned),
            ("E".to_string(), EventKind::ReplyMentioned)
        ],
        "A came before my comment; F is in a thread I am not in"
    );
    assert_eq!(out.own.len(), 1);
    assert_eq!(out.own[0].id, "B");
}

// ---------------------------------------------------------- comment times

#[test]
fn a_review_comment_takes_the_time_it_was_published() {
    let mut pr = Pr::mine();
    // Drafted before the window, submitted inside it.
    pr.threads = vec![thread(
        "T_1",
        vec![drafted("I_1", user("alice"), T0 - 500, Some(T0 + 40), "")],
    )];
    let events = pr.run().events;
    assert_eq!(events.len(), 1);
    assert_eq!(events[0].kind, EventKind::Comment);
    assert_eq!(events[0].occurred_at, T0 + 40);
    // Drafted inside the window, submitted before it.
    pr.threads = vec![thread(
        "T_1",
        vec![drafted("I_1", user("alice"), T0 + 10, Some(T0 - 1), "")],
    )];
    assert!(pr.run().events.is_empty());
}

#[test]
fn a_review_body_takes_its_submitted_time_not_its_published_time() {
    let mut pr = Pr::mine();
    // `publishedAt` of a review is the time it was drafted, before the
    // window; `submittedAt` is inside it.
    let mut body = review("R_1", user("alice"), T0 + 40, "COMMENTED", "nit");
    body["createdAt"] = json!(iso(T0 - 500));
    body["publishedAt"] = json!(iso(T0 - 500));
    pr.timeline = vec![body.clone()];
    let events = pr.run().events;
    assert_eq!(events.len(), 1);
    assert_eq!(events[0].occurred_at, T0 + 40);
    // Without `submittedAt`, `createdAt`.
    body["submittedAt"] = json!(null);
    body["createdAt"] = json!(iso(T0 + 5));
    pr.timeline = vec![body];
    assert_eq!(pr.run().events[0].occurred_at, T0 + 5);
}

#[test]
fn a_conversation_comment_without_published_at_takes_created_at() {
    let mut pr = Pr::mine();
    let mut plain = comment("C_1", user("alice"), T0 + 20, "");
    plain.as_object_mut().unwrap().remove("publishedAt");
    let mut null = comment("C_2", user("alice"), T0 + 30, "");
    null["publishedAt"] = json!(null);
    let mut later = comment("C_3", user("alice"), T0 + 40, "");
    later["publishedAt"] = json!(iso(T0 + 45));
    pr.timeline = vec![plain, null, later];
    let times: Vec<(String, i64)> = pr
        .run()
        .events
        .into_iter()
        .map(|e| (e.id, e.occurred_at))
        .collect();
    assert_eq!(
        times,
        [
            ("C_1".to_string(), T0 + 20),
            ("C_2".to_string(), T0 + 30),
            ("C_3".to_string(), T0 + 45)
        ]
    );
}

#[test]
fn my_review_comments_count_from_their_published_time() {
    let mut pr = Pr::others();
    pr.since = T0 - 1000;
    pr.threads = vec![thread(
        "T_1",
        vec![drafted("I_ME", user(ME), T0 - 100, Some(T0 + 50), "")],
    )];
    let out = pr.run();
    assert_eq!(out.own.len(), 1);
    assert_eq!(out.own[0].created_at, T0 + 50);
    assert!(out.own[0].baseline_done, "published after the last fetch");
    assert_eq!(out.threads[0].mine_at, Some(T0 + 50));
}

#[test]
fn a_pending_review_comment_is_not_collected_by_the_events() {
    let mut pr = Pr::others();
    pr.threads = vec![thread(
        "T_1",
        vec![
            inline("I_A", user("alice"), T0 + 5, ""),
            drafted("I_ME", user(ME), T0 + 10, None, ""),
            inline("I_B", user("alice"), T0 + 20, ""),
            drafted("I_AT", user("bob"), T0 + 25, None, &mention_link(ME)),
        ],
    )];
    let out = pr.run();
    assert!(out.own.is_empty(), "no Reaction baseline");
    assert!(out.threads.is_empty(), "no thread record");
    assert!(out.events.is_empty(), "I_B is no reply");
}

#[test]
fn a_pending_review_comment_is_not_collected_from_a_found_pr() {
    let pr = json!({
        "id":"PR_1","url":"https://github.com/o/r/pull/1","createdAt":iso(T0 - 1000),
        "author":user("alice"),"bodyHTML":"","bodyText":"",
        "comments":{"nodes":[]},"reviews":{"nodes":[]},
        "reviewThreads":{"nodes":[
            thread("T_1", vec![inline("I_1", user("alice"), T0 - 500, ""), drafted("I_ME", user(ME), T0 - 400, None, "")]),
            thread("T_2", vec![drafted("I_AT", user("bob"), T0 - 300, None, &mention_link(ME))]),
            thread("T_3", vec![drafted("I_MINE", user(ME), T0 - 300, Some(T0 - 200), "")])
        ]},
        "reviewRequests":{"nodes":[]},"requestEvents":{"nodes":[]}
    });
    let t = teams();
    let found = convert::collect(&pr, T0 - 250, ctx(&t));
    let own: Vec<(&str, i64, bool)> = found
        .own
        .iter()
        .map(|o| (o.id.as_str(), o.created_at, o.baseline_done))
        .collect();
    assert_eq!(
        own,
        [("I_MINE", T0 - 200, true)],
        "only the published comment, at its published time"
    );
    let threads: Vec<(&str, Option<i64>)> = found
        .threads
        .iter()
        .map(|t| (t.id.as_str(), t.mine_at))
        .collect();
    assert_eq!(threads, [("T_3", Some(T0 - 200))]);
}

/// DESIGN.md, "Comment times": the comments of one review share their
/// time; in a thread, a comment further down is after one further up.
#[test]
fn a_tie_of_times_in_a_thread_is_decided_by_the_place_in_the_thread() {
    use EventKind::*;
    let at = T0 + 40;
    // alice's mention and her follow-up in one review.
    let mut pr = Pr::others();
    pr.threads = vec![thread(
        "T_1",
        vec![
            drafted("I_AT", user("alice"), T0 + 10, Some(at), &mention_link(ME)),
            drafted("I_MORE", user("alice"), T0 + 20, Some(at), ""),
        ],
    )];
    assert_eq!(
        pr.kinds(),
        [
            ("I_AT".to_string(), Mentioned),
            ("I_MORE".to_string(), ReplyMentioned)
        ]
    );
    // A follow-up above the mention is not after it.
    pr.threads = vec![thread(
        "T_1",
        vec![
            drafted("I_MORE", user("alice"), T0 + 10, Some(at), ""),
            drafted("I_AT", user("alice"), T0 + 20, Some(at), &mention_link(ME)),
        ],
    )];
    assert_eq!(pr.kinds(), [("I_AT".to_string(), Mentioned)]);
    // The account's comment and a reply at the same time.
    pr.threads = vec![thread(
        "T_1",
        vec![
            drafted("I_ME", user(ME), T0 + 10, Some(at), ""),
            drafted("I_B", user("alice"), T0 + 20, Some(at), ""),
        ],
    )];
    assert_eq!(pr.kinds(), [("I_B".to_string(), Reply)]);
    pr.threads = vec![thread(
        "T_1",
        vec![
            drafted("I_B", user("alice"), T0 + 10, Some(at), ""),
            drafted("I_ME", user(ME), T0 + 20, Some(at), ""),
        ],
    )];
    assert!(pr.kinds().is_empty(), "a reply above the account's comment");
    // A thread recorded earlier at the same time, the account's comment
    // above the reply.
    let mut pr = Pr::others();
    pr.record("T_1", Some(at), None);
    pr.threads = vec![thread(
        "T_1",
        vec![
            drafted("I_ME", user(ME), T0 + 10, Some(at), ""),
            drafted("I_B", user("alice"), T0 + 20, Some(at), ""),
        ],
    )];
    assert_eq!(pr.kinds(), [("I_B".to_string(), Reply)]);
    // The account's comment at the same time in another thread decides
    // nothing for this one.
    let mut pr = Pr::others();
    pr.record("T_2", Some(at), None);
    pr.threads = vec![
        thread(
            "T_1",
            vec![drafted("I_ME", user(ME), T0 + 10, Some(at), "")],
        ),
        thread(
            "T_2",
            vec![drafted("I_B", user("alice"), T0 + 20, Some(at), "")],
        ),
    ];
    assert!(pr.kinds().is_empty(), "nothing above I_B in its thread");
}

#[test]
fn review_requests_for_me_and_my_teams() {
    let event = |id: &str, reviewer: Value| {
        json!({"__typename":"ReviewRequestedEvent","id":id,"createdAt":iso(T0 + 10),
               "actor":{"login":"alice"},"requestedReviewer":reviewer})
    };
    let mut pr = Pr::others();
    pr.timeline = vec![
        event("RR_1", user(ME)),
        event(
            "RR_2",
            json!({"__typename":"Team","databaseId":42,"slug":"core"}),
        ),
        event(
            "RR_3",
            json!({"__typename":"Team","databaseId":7,"slug":"other"}),
        ),
        event("RR_4", user("bob")),
        event("RR_5", json!(null)),
    ];
    let out = pr.run().events;
    let got: Vec<(&str, Option<&str>, EventKind)> = out
        .iter()
        .map(|e| (e.id.as_str(), e.text.as_deref(), e.kind))
        .collect();
    assert_eq!(
        got,
        [
            ("RR_1", Some("for you"), EventKind::ReviewRequested),
            (
                "RR_2",
                Some("for core team"),
                EventKind::TeamReviewRequested
            )
        ]
    );
    assert!(out.iter().all(|e| e.url == "https://github.com/o/r/pull/1"));
    assert!(out.iter().all(|e| e.actor.as_deref() == Some("alice")));
}

/// DESIGN.md, "Ready for review and Converted to draft rows": rows from
/// READY_FOR_REVIEW_EVENT and CONVERT_TO_DRAFT_EVENT of any PR in the
/// window, without a body, opening the event's `url`.
#[test]
fn ready_for_review_and_converted_to_draft_carry_who_and_the_event_url() {
    for mut pr in [Pr::mine(), Pr::others()] {
        pr.timeline = vec![
            json!({"__typename":"ConvertToDraftEvent","id":"CD_OLD","createdAt":iso(T0 - 1),
                   "url":"https://github.com/o/r/pull/1#event-1","actor":{"login":"bob"}}),
            json!({"__typename":"ReadyForReviewEvent","id":"RR_1","createdAt":iso(T0 + 1),
                   "url":"https://github.com/o/r/pull/1#event-2",
                   "actor":{"__typename":"User","login":"bob","avatarUrl":"https://a/bob"}}),
            json!({"__typename":"ConvertToDraftEvent","id":"CD_1","createdAt":iso(T0 + 2),
                   "url":null,"actor":null}),
        ];
        let out = pr.run().events;
        let got: Vec<_> = out
            .iter()
            .map(|e| {
                (
                    e.id.as_str(),
                    e.kind,
                    e.occurred_at,
                    e.url.as_str(),
                    e.actor.as_deref(),
                    e.text.as_deref(),
                )
            })
            .collect();
        assert_eq!(
            got,
            [
                (
                    "RR_1",
                    EventKind::ReadyForReview,
                    T0 + 1,
                    "https://github.com/o/r/pull/1#event-2",
                    Some("bob"),
                    None
                ),
                (
                    "CD_1",
                    EventKind::ConvertedToDraft,
                    T0 + 2,
                    "https://github.com/o/r/pull/1",
                    None,
                    None
                ),
            ],
            "the event before the window makes none; no URL opens the PR"
        );
        assert_eq!(out[0].actor_avatar_url.as_deref(), Some("https://a/bob"));
    }
}

/// An ASSIGNED_EVENT of `assignee` by `actor`, with the fields the `Events`
/// request reads.
fn assigned_event(id: &str, at: i64, actor: Value, assignee: Value) -> Value {
    json!({"__typename":"AssignedEvent","id":id,"createdAt":iso(at),"actor":actor,
           "assignee":assignee})
}

/// DESIGN.md, "Row kind decisions": an assignment of the account (a `User`
/// with its login, compared without case) to a PR it did not open is an
/// Assigned row. Assignments of anyone else, of a deleted or non-user
/// assignee, before the window, and unassignments make none.
#[test]
fn an_assignment_of_the_account_to_someone_elses_pr_is_an_assigned_row() {
    let alice = json!({"__typename":"User","login":"alice","avatarUrl":"https://a/alice"});
    let mut pr = Pr::others();
    pr.timeline = vec![
        assigned_event("A_1", T0 + 1, alice.clone(), user(ME)),
        assigned_event("A_2", T0 + 2, user(ME), user("Me")),
        assigned_event("A_3", T0 + 3, json!(null), user("ME")),
        assigned_event("A_4", T0 + 4, bot("example-bot"), user(ME)),
        assigned_event("A_OTHER", T0 + 5, alice.clone(), user("bob")),
        assigned_event("A_NULL", T0 + 6, alice.clone(), json!(null)),
        assigned_event("A_BOT", T0 + 7, alice.clone(), bot(ME)),
        assigned_event(
            "A_MANNEQUIN",
            T0 + 8,
            alice.clone(),
            json!({"__typename":"Mannequin"}),
        ),
        assigned_event(
            "A_ORG",
            T0 + 9,
            alice.clone(),
            json!({"__typename":"Organization"}),
        ),
        assigned_event("A_OLD", T0 - 1, alice.clone(), user(ME)),
        json!({"__typename":"UnassignedEvent","id":"U_1","createdAt":iso(T0 + 10),
               "actor":alice,"assignee":user(ME)}),
    ];
    let out = pr.run().events;
    let got: Vec<_> = out
        .iter()
        .map(|e| {
            (
                e.id.as_str(),
                e.kind,
                e.occurred_at,
                e.url.as_str(),
                e.actor.as_deref(),
                e.text.as_deref(),
            )
        })
        .collect();
    let row = |id, at, actor| {
        (
            id,
            EventKind::Assigned,
            at,
            "https://github.com/o/r/pull/1",
            actor,
            None,
        )
    };
    assert_eq!(
        got,
        [
            row("A_1", T0 + 1, Some("alice")),
            row("A_2", T0 + 2, Some(ME)),
            row("A_3", T0 + 3, None),
            row("A_4", T0 + 4, Some("example-bot")),
        ],
        "the PR page as the target, the one who assigned as the actor"
    );
    assert_eq!(out[0].actor_avatar_url.as_deref(), Some("https://a/alice"));
    assert_eq!(out[2].actor_avatar_url, None);
}

/// DESIGN.md, "Row kind decisions": an assignment to a PR the account
/// opened makes no row, whoever assigns.
#[test]
fn an_assignment_to_the_accounts_own_pr_is_no_row() {
    for author in [user(ME), user("ME")] {
        let mut pr = Pr::new(author);
        pr.timeline = vec![
            assigned_event("A_1", T0 + 1, user("alice"), user(ME)),
            assigned_event("A_2", T0 + 2, bot("example-bot"), user(ME)),
            assigned_event("A_3", T0 + 3, user(ME), user(ME)),
            assigned_event("A_4", T0 + 4, json!(null), user(ME)),
        ];
        assert!(pr.run().events.is_empty());
    }
}

/// DESIGN.md, "My review rows": the account's own reviews with a verdict,
/// on any PR, in the window, as GitHub states them at this fetch.
#[test]
fn the_accounts_reviews_with_a_verdict_are_my_review_rows() {
    for mut pr in [Pr::mine(), Pr::others()] {
        let me = json!({"__typename":"User","login":"Me","avatarUrl":"https://a/me"});
        pr.timeline = vec![
            review("R_OK", me.clone(), T0 + 10, "APPROVED", ""),
            review(
                "R_FIX",
                me.clone(),
                T0 + 20,
                "CHANGES_REQUESTED",
                "please fix",
            ),
            review("R_NOTE", me.clone(), T0 + 30, "COMMENTED", "a note"),
            review("R_DRAFT", me.clone(), T0 + 40, "PENDING", "draft"),
            review("R_GONE", me.clone(), T0 + 50, "DISMISSED", ""),
            review("R_OLD", me.clone(), T0 - 10, "APPROVED", ""),
        ];
        let out = pr.run();
        let got: Vec<_> = out
            .events
            .iter()
            .map(|e| {
                (
                    e.id.as_str(),
                    e.kind,
                    e.occurred_at,
                    e.url.as_str(),
                    e.actor.as_deref(),
                    e.actor_avatar_url.as_deref(),
                    e.text.as_deref(),
                )
            })
            .collect();
        assert_eq!(
            got,
            [
                (
                    "R_OK",
                    EventKind::MyReviewApproved,
                    T0 + 10,
                    "https://r/R_OK",
                    Some("Me"),
                    Some("https://a/me"),
                    None
                ),
                (
                    "R_FIX",
                    EventKind::MyReviewChangesRequested,
                    T0 + 20,
                    "https://r/R_FIX",
                    Some("Me"),
                    Some("https://a/me"),
                    None
                ),
            ],
            "no row for a comment-only, pending, dismissed or older review"
        );
        // The reviews with a body stay the account's comments for reactions.
        let own: Vec<&str> = out.own.iter().map(|o| o.id.as_str()).collect();
        assert!(own.contains(&"R_FIX") && own.contains(&"R_NOTE"), "{own:?}");
    }
}

#[test]
fn the_newest_verdict_comes_from_my_review() {
    use shiibar_gh_proto::ReviewVerdict as V;
    let t = teams();
    let cases = [
        (json!({"nodes":[{"state":"APPROVED"}]}), Some(V::Approved)),
        (
            json!({"nodes":[{"state":"CHANGES_REQUESTED"}]}),
            Some(V::ChangesRequested),
        ),
        (json!({"nodes":[{"state":"DISMISSED"}]}), Some(V::Dismissed)),
        (json!({"nodes":[]}), Some(V::None)),
        (json!({"nodes":null}), None),
        (json!(null), None),
    ];
    for (connection, want) in cases {
        let node = status_node(json!({ "myReview": connection.clone() }));
        let pr = convert::pr_values(&node, &StatusExtra::default(), ctx(&t)).unwrap();
        assert_eq!(pr.my_review, want, "{connection}");
    }
}

#[test]
fn merged_and_closed_carry_who_and_no_text() {
    let mut pr = Pr::others();
    pr.timeline = vec![
        json!({"__typename":"MergedEvent","id":"ME_1","createdAt":iso(T0 + 2),"url":"https://m","actor":{"login":"bob"}}),
        json!({"__typename":"ClosedEvent","id":"CE_1","createdAt":iso(T0 + 1),"url":"https://c","actor":{"login":"me"}}),
    ];
    let out = pr.run().events;
    assert_eq!(out[0].kind, EventKind::Merged);
    assert_eq!(
        (out[0].actor.as_deref(), out[0].text.as_deref()),
        (Some("bob"), None)
    );
    assert_eq!(out[0].url, "https://m");
    assert_eq!(out[1].kind, EventKind::Closed, "a close before the merge");
    assert_eq!(
        out[1].actor.as_deref(),
        Some("me"),
        "who did it does not matter"
    );
}

#[test]
fn the_closed_event_paired_with_a_merge_makes_no_row() {
    // DESIGN.md, "Merged, Closed and Reopened rows": GitHub makes both at
    // the same time for a merge.
    let mut pr = Pr::others();
    pr.timeline = vec![
        json!({"__typename":"ClosedEvent","id":"CE_0","createdAt":iso(T0 + 1),"url":"https://c0","actor":{"login":"bob"}}),
        json!({"__typename":"ReopenedEvent","id":"RE_1","createdAt":iso(T0 + 2),"actor":{"login":"me"}}),
        json!({"__typename":"MergedEvent","id":"ME_1","createdAt":iso(T0 + 3),"url":"https://m","actor":{"login":"bob"}}),
        json!({"__typename":"ClosedEvent","id":"CE_1","createdAt":iso(T0 + 3),"url":"https://c","actor":{"login":"bob"}}),
    ];
    assert_eq!(
        pr.kinds(),
        [
            ("CE_0".to_string(), EventKind::Closed),
            ("RE_1".to_string(), EventKind::Reopened),
            ("ME_1".to_string(), EventKind::Merged),
        ]
    );
    let reopened = pr.run().events.remove(1);
    assert_eq!(
        reopened.url, "https://github.com/o/r/pull/1",
        "no URL of its own"
    );
    assert_eq!(reopened.actor.as_deref(), Some("me"));
    assert_eq!(reopened.text, None);
}

#[test]
fn conversation_comments_on_other_prs_are_comment_other() {
    // DESIGN.md, "Comment and Reply sources": conversation comments only,
    // by anyone but me; a mention or a reply wins.
    let mut pr = Pr::others();
    pr.record("T_1", Some(T0), None);
    pr.timeline = vec![
        comment("C_1", user("alice"), T0 + 10, ""),
        comment("C_2", bot("example-bot"), T0 + 20, ""),
        comment("C_3", user(ME), T0 + 30, ""),
        comment("C_4", user("bob"), T0 + 40, &mention_link(ME)),
        review("R_1", user("bob"), T0 + 50, "COMMENTED", "a review body"),
    ];
    pr.threads = vec![thread("T_2", vec![inline("I_1", user("bob"), T0 + 60, "")])];
    assert_eq!(
        pr.kinds(),
        [
            ("C_1".to_string(), EventKind::CommentOther),
            ("C_2".to_string(), EventKind::CommentOther),
            ("C_4".to_string(), EventKind::Mentioned),
        ]
    );
    let mut mine = Pr::mine();
    mine.timeline = vec![comment("C_1", user("alice"), T0 + 10, "")];
    assert_eq!(mine.kinds(), [("C_1".to_string(), EventKind::Comment)]);
}

/// A check of `beforeCommit` as bevyengine/bevy#26450 answered (2026-11-13).
fn run_check(name: &str, conclusion: Option<&str>, required: bool) -> Value {
    json!({"__typename":"CheckRun","name":name,"conclusion":conclusion,
           "detailsUrl":format!("https://run/{name}"),"isRequired":required})
}

fn status_check(name: &str, state: &str, required: bool) -> Value {
    json!({"__typename":"StatusContext","context":name,"state":state,
           "targetUrl":format!("https://status/{name}"),"isRequired":required})
}

#[test]
fn a_removal_for_failed_checks_opens_the_failed_required_check() {
    let removal = |reason: &str, checks: Vec<Value>| {
        json!({"__typename":"RemovedFromMergeQueueEvent","id":"X","reason":reason,
               "beforeCommit":{"statusCheckRollup":{"contexts":{"nodes":checks}}}})
    };
    let pr = "https://github.com/o/r/pull/1";
    // DESIGN.md, "Row text and targets": a failed required CheckRun, a
    // failed required StatusContext, the first failed check, the Checks
    // page; any other reason opens the PR.
    let cases = [
        (
            "failed_checks",
            vec![
                status_check("ci/status", "FAILURE", true),
                run_check("lint", Some("FAILURE"), false),
                run_check("pending", None, true),
                run_check("ok", Some("SUCCESS"), true),
                run_check("skipped", Some("SKIPPED"), true),
                run_check("build", Some("TIMED_OUT"), true),
            ],
            "https://run/build",
        ),
        (
            "failed_checks",
            vec![
                run_check("lint", Some("FAILURE"), false),
                status_check("ci/pending", "PENDING", true),
                status_check("ci/status", "ERROR", true),
            ],
            "https://status/ci/status",
        ),
        (
            "failed_checks",
            vec![
                run_check("ok", Some("NEUTRAL"), true),
                status_check("ci/optional", "FAILURE", false),
                run_check("lint", Some("FAILURE"), false),
            ],
            "https://status/ci/optional",
        ),
        (
            "failed_checks",
            vec![run_check("ok", Some("SUCCESS"), true)],
            "https://github.com/o/r/pull/1/checks",
        ),
        (
            "failed_checks",
            vec![],
            "https://github.com/o/r/pull/1/checks",
        ),
        (
            "merge_conflict",
            vec![run_check("build", Some("FAILURE"), true)],
            pr,
        ),
        ("manual", vec![], pr),
    ];
    for (reason, checks, expect) in cases {
        assert_eq!(
            convert::removal_url(&removal(reason, checks.clone()), pr),
            expect,
            "{reason} {checks:?}"
        );
    }
    let conflict = json!({"__typename":"RemovedFromMergeQueueEvent","id":"X",
                          "reason":"merge_conflict","beforeCommit":null});
    assert_eq!(convert::removal_url(&conflict, pr), pr);
}

#[test]
fn merge_queue_removals_name_the_reason_and_who_added_the_pr() {
    let added = |id: &str, at: i64, who: &str| json!({"__typename":"AddedToMergeQueueEvent","id":id,"createdAt":iso(at),"actor":{"login":who}});
    let removed = |id: &str, at: i64, who: &str, reason: &str| json!({"__typename":"RemovedFromMergeQueueEvent","id":id,"createdAt":iso(at),"actor":{"login":who},"reason":reason});
    let queue = vec![
        added("A_1", T0 - 50, "alice"),
        removed("X_1", T0 - 40, "github-merge-queue", "failed_checks"),
        added("A_2", T0 + 10, "bob"),
        removed("X_2", T0 + 20, "bob", "manual"),
        added("A_3", T0 + 30, "carol"),
        removed("X_3", T0 + 40, "github-merge-queue", "merged"),
        added("A_4", T0 + 50, "dave"),
        removed("X_4", T0 + 60, "github-merge-queue", "something_new"),
    ];
    let mut pr = Pr::mine();
    pr.timeline = queue
        .iter()
        .filter(|e| e["createdAt"].as_str() >= Some(&iso(T0)))
        .cloned()
        .collect();
    let first = pr.run();
    assert!(first.needs_merge_queue, "the adders need every queue event");
    pr.queue = Some(queue);
    let out = pr.run();
    assert!(!out.needs_merge_queue);
    let got: Vec<(&str, EventKind, Option<&str>, Option<&str>)> = out
        .events
        .iter()
        .map(|e| (e.id.as_str(), e.kind, e.actor.as_deref(), e.text.as_deref()))
        .collect();
    assert_eq!(
        got,
        [
            ("A_2", EventKind::MergeQueueAdded, Some("bob"), None),
            (
                "X_2",
                EventKind::MergeQueueRemoved,
                Some("bob"),
                Some("Removed manually · added by bob")
            ),
            ("A_3", EventKind::MergeQueueAdded, Some("carol"), None),
            ("A_4", EventKind::MergeQueueAdded, Some("dave"), None),
            (
                "X_4",
                EventKind::MergeQueueRemoved,
                Some("github-merge-queue"),
                Some("something_new · added by dave")
            ),
        ],
        "a merged removal makes no row"
    );
    assert!(
        out.events
            .iter()
            .all(|e| e.url == "https://github.com/o/r/pull/1")
    );
    assert_eq!(
        convert::enqueuer(pr.queue.as_ref().unwrap(), "X_1").as_deref(),
        Some("alice")
    );
}

#[test]
fn my_own_posts_are_collected_for_reactions() {
    let mut pr = Pr::others();
    pr.timeline = vec![
        comment("C_OLD", user(ME), T0 - 10, ""),
        comment("C_NEW", user(ME), T0 + 10, ""),
        review("R_EMPTY", user(ME), T0 + 20, "APPROVED", ""),
        review("R_BODY", user(ME), T0 + 30, "COMMENTED", "nit"),
    ];
    let own: Vec<(String, bool)> = pr
        .run()
        .own
        .into_iter()
        .map(|o| (o.id, o.baseline_done))
        .collect();
    assert_eq!(
        own,
        [
            ("C_OLD".to_string(), false),
            ("C_NEW".to_string(), true),
            ("R_BODY".to_string(), true)
        ],
        "after the last fetch a comment starts from zero"
    );
}

// ------------------------------------------------ collecting a found PR

fn collected_pr() -> Value {
    json!({
        "id":"PR_1","url":"https://github.com/o/r/pull/1","createdAt":iso(T0 - 1000),
        "author":user(ME),"bodyHTML":"","bodyText":"body",
        "comments":{"nodes":[comment("C_1", user(ME), T0 - 900, ""), comment("C_2", user("alice"), T0 - 800, "")]},
        "reviews":{"nodes":[review("R_1", user(ME), T0 - 700, "COMMENTED", "x"), review("R_2", user(ME), T0 - 600, "APPROVED", "")]},
        "reviewThreads":{"nodes":[
            thread("T_1", vec![inline("I_1", user("alice"), T0 - 500, ""), inline("I_2", user(ME), T0 - 400, "")]),
            thread("T_2", vec![inline("I_3", user("bob"), T0 - 300, &mention_link(ME))]),
            thread("T_3", vec![inline("I_4", user("bob"), T0 - 200, &team_link(42))]),
            thread("T_4", vec![inline("I_5", user("bob"), T0 - 100, "")])
        ]},
        "reviewRequests":{"nodes":[
            {"requestedReviewer":user(ME)},
            {"requestedReviewer":{"__typename":"Team","databaseId":42,"slug":"core"}},
            {"requestedReviewer":user("bob")}
        ]},
        "requestEvents":{"nodes":[
            {"id":"RR_OLD","createdAt":iso(T0 - 5000),"actor":{"login":"x"},"requestedReviewer":user(ME)},
            {"id":"RR_NEW","createdAt":iso(T0 - 3000),"actor":{"login":"y"},"requestedReviewer":user(ME)},
            {"id":"RR_TEAM","createdAt":iso(T0 - 4000),"actor":{"login":"z"},"requestedReviewer":{"__typename":"Team","databaseId":42,"slug":"core"}},
            {"id":"RR_BOB","createdAt":iso(T0 - 4000),"actor":{"login":"z"},"requestedReviewer":user("bob")}
        ]}
    })
}

#[test]
fn collecting_records_my_comments_threads_and_open_requests() {
    let t = teams();
    let found = convert::collect(&collected_pr(), T0 - 650, ctx(&t));
    let own: Vec<(&str, bool)> = found
        .own
        .iter()
        .map(|o| (o.id.as_str(), o.baseline_done))
        .collect();
    assert_eq!(
        own,
        [
            ("PR_1", false),
            ("C_1", false),
            ("R_1", false),
            ("I_2", true)
        ],
        "my PR body, comment, review with a body and review comment"
    );
    let threads: BTreeMap<&str, (Option<i64>, Option<i64>)> = found
        .threads
        .iter()
        .map(|t| (t.id.as_str(), (t.mine_at, t.mention_at)))
        .collect();
    assert_eq!(
        threads,
        BTreeMap::from([
            ("T_1", (Some(T0 - 400), None)),
            ("T_2", (None, Some(T0 - 300))),
            ("T_3", (None, Some(T0 - 200)))
        ])
    );
    let ongoing: Vec<(&str, i64, Option<&str>, EventKind)> = found
        .ongoing
        .iter()
        .map(|e| (e.id.as_str(), e.occurred_at, e.actor.as_deref(), e.kind))
        .collect();
    assert_eq!(
        ongoing,
        [
            ("RR_NEW", T0 - 3000, Some("y"), EventKind::ReviewRequested),
            (
                "RR_TEAM",
                T0 - 4000,
                Some("z"),
                EventKind::TeamReviewRequested
            )
        ],
        "each open request with its newest event, of any age"
    );
}

// ---------------------------------------------------------------- reactions

#[test]
fn reaction_counts_leave_out_my_own() {
    let own = OwnComment {
        id: "C_1".into(),
        pr_id: "PR_1".into(),
        url: "https://c/1".into(),
        text: "my comment".into(),
        created_at: T0,
        baseline_done: true,
    };
    let node = json!({"__typename":"IssueComment","id":"C_1","reactionGroups":[
        {"content":"THUMBS_UP","viewerHasReacted":true,"reactors":{"totalCount":3}},
        {"content":"HEART","viewerHasReacted":true,"reactors":{"totalCount":1}},
        {"content":"ROCKET","viewerHasReacted":false,"reactors":{"totalCount":2}},
        {"content":"EYES","viewerHasReacted":false,"reactors":{"totalCount":0}}
    ]});
    let reaction = convert::reaction(&node, &own, true);
    assert_eq!(
        reaction.counts,
        BTreeMap::from([("ROCKET".to_string(), 2), ("THUMBS_UP".to_string(), 2)])
    );
    assert!(reaction.watching);
    assert_eq!(reaction.comment_created_at, T0);
    assert_eq!(reaction.text, "my comment");
    assert!(!convert::reaction(&node, &own, false).watching);
}

// ---------------------------------------------------------- notifications

#[test]
fn notified_prs_and_the_newest_update() {
    let body = json!([
        {"updated_at":"2027-01-15T08:00:00Z","reason":"mention","subject":{"type":"PullRequest","url":"https://api.github.com/repos/Org/App/pulls/12"}},
        {"updated_at":"2027-01-15T09:00:00Z","reason":"team_mention","subject":{"type":"Issue","url":"https://api.github.com/repos/o/r/issues/3"}},
        {"updated_at":"2027-01-15T08:30:00Z","reason":"subscribed","subject":{"type":"PullRequest","url":"https://api.github.com/repos/o/r/pulls/4"}}
    ]);
    let (prs, newest) = convert::notified_prs(&body);
    assert_eq!(
        prs,
        [
            ("Org".to_string(), "App".to_string(), 12),
            ("o".to_string(), "r".to_string(), 4)
        ]
    );
    assert_eq!(newest.as_deref(), Some("2027-01-15T09:00:00Z"));
    assert_eq!(
        convert::next_link("<https://api.github.com/notifications?page=2>; rel=\"next\", <https://x?page=9>; rel=\"last\"").as_deref(),
        Some("https://api.github.com/notifications?page=2")
    );
    assert_eq!(convert::next_link("<https://x?page=1>; rel=\"prev\""), None);
}

// ------------------------------------------------------------------ search

#[test]
fn the_six_searches_of_an_owner() {
    // DESIGN.md, "API usage": D is a date, T the start of the owner's event
    // window to the second.
    assert_eq!(
        convert::search_queries("org:acme", "2027-01-01", "2027-01-15T07:55:00Z", true),
        [
            "is:pr is:open involves:@me updated:>=2027-01-01 org:acme",
            "is:pr is:open reviewed-by:@me updated:>=2027-01-01 org:acme",
            "is:pr is:open author:@me org:acme",
            "is:pr is:open review-requested:@me org:acme",
            "is:pr is:closed involves:@me updated:>=2027-01-15T07:55:00Z org:acme",
            "is:pr is:closed reviewed-by:@me updated:>=2027-01-15T07:55:00Z org:acme",
        ]
    );
    assert_eq!(
        convert::search_queries("is:public", "2027-01-01", "2027-01-15T07:55:00Z", false)[3],
        "is:pr is:open user-review-requested:@me is:public"
    );
}

#[test]
fn search_hits_carry_updated_at_and_state_and_public_leaves_out_registered_owners() {
    let connection = json!({"nodes":[
        {"id":"A","updatedAt":iso(T0),"state":"OPEN","repository":{"owner":{"login":"Acme"}}},
        {"id":"B","updatedAt":iso(T0 + 5),"state":"MERGED","repository":{"owner":{"login":"other"}}},
        {}
    ]});
    let exclude = BTreeSet::from(["acme".to_string()]);
    let hit = |id: &str, at: i64, open: bool| SearchHit {
        id: id.into(),
        updated_at: at,
        open,
        events_fetched: false,
    };
    assert_eq!(
        convert::search_hits(&connection, &exclude),
        [hit("B", T0 + 5, false)]
    );
    assert_eq!(
        convert::search_hits(&connection, &BTreeSet::new()),
        [hit("A", T0, true), hit("B", T0 + 5, false)]
    );
}

// ------------------------------------------- mentions from bodyHTML links

/// The quote of a mention, as GitHub renders it in a Quote reply: no class.
fn quoted_link(login: &str) -> String {
    format!(
        "<blockquote><p><a href=\"https://github.com/{login}\">@{login}</a> test</p></blockquote>"
    )
}

#[test]
fn a_link_to_me_in_any_post_is_one_mentioned_row() {
    let mut pr = Pr::others();
    let mut body = review("R_1", user("carol"), T0 + 20, "COMMENTED", "see");
    body["bodyHTML"] = json!(mention_link(ME));
    pr.timeline = vec![
        comment("C_1", user("alice"), T0 + 10, &mention_link(ME)),
        body,
    ];
    pr.threads = vec![thread(
        "T_1",
        vec![inline("I_1", user("bob"), T0 + 30, &mention_link(ME))],
    )];
    let out = pr.run();
    let got: Vec<(&str, EventKind, Option<&str>)> = out
        .events
        .iter()
        .map(|e| (e.id.as_str(), e.kind, e.actor.as_deref()))
        .collect();
    assert_eq!(
        got,
        [
            ("C_1", EventKind::Mentioned, Some("alice")),
            ("R_1", EventKind::Mentioned, Some("carol")),
            ("I_1", EventKind::Mentioned, Some("bob"))
        ]
    );
    assert_eq!(out.events[0].url, "https://c/C_1");
    assert_eq!(out.events[0].text.as_deref(), Some("text C_1"));
    assert_eq!(out.events[0].comment_id.as_deref(), Some("C_1"));
}

#[test]
fn a_mention_on_my_pr_is_mentioned_not_comment_or_reply() {
    let mut pr = Pr::mine();
    pr.record("T_1", Some(T0 - 100), None);
    pr.timeline = vec![comment("C_1", user("alice"), T0 + 10, &mention_link(ME))];
    pr.threads = vec![thread(
        "T_1",
        vec![inline("I_1", user("bob"), T0 + 20, &mention_link(ME))],
    )];
    assert_eq!(
        pr.kinds(),
        [
            ("C_1".to_string(), EventKind::Mentioned),
            ("I_1".to_string(), EventKind::Mentioned)
        ]
    );
}

#[test]
fn a_link_to_me_in_the_body_of_a_new_pr_is_a_mention() {
    let mut pr = Pr::others();
    pr.node["createdAt"] = json!(iso(T0 + 5));
    pr.node["bodyHTML"] = json!(mention_link(ME));
    pr.node["bodyText"] = json!("ping @me");
    let e = pr.run().events.remove(0);
    assert_eq!(
        (e.id.as_str(), e.kind),
        ("PR_1:mention", EventKind::Mentioned)
    );
    assert_eq!(e.actor.as_deref(), Some("alice"));
    assert_eq!(e.text.as_deref(), Some("ping @me"));
    assert_eq!(e.url, "https://github.com/o/r/pull/1");
    let mut mine = Pr::mine();
    mine.node["createdAt"] = json!(iso(T0 + 5));
    mine.node["bodyHTML"] = json!(mention_link(ME));
    assert!(mine.run().events.is_empty(), "my own PR body");
}

#[test]
fn what_is_not_a_mention_of_me() {
    use EventKind::*;
    // (author, bodyHTML, PR is mine, row)
    let cases = [
        // A quote reply keeps the link but loses the class.
        (user("bob"), quoted_link(ME), false, Some(CommentOther)),
        (user("bob"), quoted_link(ME), true, Some(Comment)),
        // My own post linking to me.
        (user(ME), mention_link(ME), false, None),
        // A link to someone else.
        (
            user("bob"),
            mention_link("someone"),
            false,
            Some(CommentOther),
        ),
        (user("bob"), mention_link("meme"), false, Some(CommentOther)),
        // The login compares without case.
        (user("bob"), mention_link("ME"), false, Some(Mentioned)),
        // A bot is not special: its mention of me is a mention.
        (bot("ci[bot]"), mention_link(ME), false, Some(Mentioned)),
        (bot("ci[bot]"), mention_link(ME), true, Some(Mentioned)),
        // Plain text `@me` is no link.
        (
            user("bob"),
            "<p>@me</p>".to_string(),
            false,
            Some(CommentOther),
        ),
    ];
    for (author, html, mine, expect) in cases {
        let mut pr = if mine { Pr::mine() } else { Pr::others() };
        pr.timeline = vec![comment("C_1", author.clone(), T0 + 10, &html)];
        let got: Vec<EventKind> = pr.kinds().into_iter().map(|(_, k)| k).collect();
        assert_eq!(
            got,
            expect.into_iter().collect::<Vec<_>>(),
            "{author} {html} {mine}"
        );
    }
}

#[test]
fn a_user_mention_link_points_at_the_user_page() {
    let link = |href: &str| format!("<a class=\"user-mention notranslate\" href=\"{href}\">@x</a>");
    assert!(convert::mentions_user(&link("https://github.com/me"), "me"));
    assert!(convert::mentions_user(
        &link("https://github.com/Me/"),
        "ME"
    ));
    assert!(convert::mentions_user(&link("/me"), "me"));
    assert!(!convert::mentions_user(
        &link("https://github.com/me/repo"),
        "me"
    ));
    assert!(!convert::mentions_user(
        &link("https://github.com/someone"),
        "me"
    ));
    assert!(!convert::mentions_user(&quoted_link("me"), "me"));
}

/// DESIGN.md, "Awaiting review": the newest review the account submitted,
/// a pending one left out; and `createdAt`.
#[test]
fn the_account_s_newest_submitted_review_and_the_created_time() {
    let t = teams();
    let review = |who: &str, state: &str, submitted: Option<i64>, created: i64| {
        json!({"state":state,"author":{"login":who},
               "submittedAt":submitted.map(iso),"createdAt":iso(created)})
    };
    let cases = [
        (json!({"nodes":[]}), None),
        (json!(null), None),
        (
            json!({"nodes":[review("alice", "APPROVED", Some(T0), T0)]}),
            None,
        ),
        (
            json!({"nodes":[
                review("ME", "COMMENTED", Some(T0 + 5), T0),
                review("me", "CHANGES_REQUESTED", Some(T0 + 9), T0 + 1),
                review("me", "PENDING", None, T0 + 20),
            ]}),
            Some(T0 + 9),
        ),
        (
            json!({"nodes":[review("me", "DISMISSED", None, T0 + 3)]}),
            Some(T0 + 3),
        ),
    ];
    for (reviews, want) in cases {
        assert_eq!(convert::my_review_at(&reviews, ctx(&t)), want, "{reviews}");
    }
    let node = status_node(json!({
        "createdAt": iso(T0 - 86_400),
        "reviews": {"nodes":[review("me", "APPROVED", Some(T0 + 1), T0 + 1)]}
    }));
    let pr = convert::pr_values(&node, &StatusExtra::default(), ctx(&t)).unwrap();
    assert_eq!(pr.created_at, T0 - 86_400);
    assert_eq!(pr.my_review_at, Some(T0 + 1));
}

#[test]
fn an_addition_to_the_merge_queue_by_the_account_is_an_event_inside_the_window() {
    // DESIGN.md, "Row kinds": ADDED_TO_MERGE_QUEUE_EVENT makes the row
    // whoever acted, the account included. DESIGN.md, "Events before the
    // watch started": the timeline is read from the window start (`since`),
    // so an addition before it is not an event of this fetch.
    let added = |id: &str, at: i64| json!({"__typename":"AddedToMergeQueueEvent","id":id,"createdAt":iso(at),"actor":{"login":ME}});
    let mut pr = Pr::mine();
    pr.timeline = vec![added("A_0", T0 - 10), added("A_1", T0 + 5)];
    let out = pr.run();
    let got: Vec<(&str, EventKind, Option<&str>)> = out
        .events
        .iter()
        .map(|e| (e.id.as_str(), e.kind, e.actor.as_deref()))
        .collect();
    assert_eq!(got, [("A_1", EventKind::MergeQueueAdded, Some(ME))]);
}

#[test]
fn the_timeline_time_comes_from_timeline_items() {
    // DESIGN.md, "API usage": `timelineItems { updatedAt }` the Timeline
    // request put into the status node; none when it did not answer.
    let t = teams();
    let pr = convert::pr_values(
        &status_node(json!({"timelineItems":{"updatedAt":iso(T0 + 30)}})),
        &StatusExtra::default(),
        ctx(&t),
    )
    .unwrap();
    assert_eq!(pr.timeline_updated_at, Some(T0 + 30));
    assert_eq!(pr.updated_at, T0, "`updatedAt` stays its own value");
    let pr = convert::pr_values(&status_node(json!({})), &StatusExtra::default(), ctx(&t)).unwrap();
    assert_eq!(pr.timeline_updated_at, None);
}

fn with_avatar(login: &str) -> Value {
    json!({"__typename":"User","login":login,
           "avatarUrl":format!("https://avatars.example/{login}")})
}

#[test]
fn every_row_takes_its_actors_avatar() {
    // DESIGN.md, "API usage": the row's actor (an event's `actor`, a
    // comment's or review's `author`) with `avatarUrl(size: 32)`; the
    // mention in the PR body uses the PR author's.
    let mut pr = Pr::new(with_avatar("alice"));
    pr.node["createdAt"] = json!(iso(T0 + 1));
    pr.node["bodyHTML"] = json!(mention_link(ME));
    pr.timeline = vec![
        comment("C_1", with_avatar("bob"), T0 + 10, &mention_link(ME)),
        comment("C_2", user("carol"), T0 + 11, &mention_link(ME)),
        json!({"__typename":"MergedEvent","id":"M_1","createdAt":iso(T0 + 20),
               "url":"https://m/M_1","actor":with_avatar("dave")}),
        json!({"__typename":"ReopenedEvent","id":"RO_1","createdAt":iso(T0 + 15),
               "actor":with_avatar("erin")}),
        json!({"__typename":"AddedToMergeQueueEvent","id":"MQ_1","createdAt":iso(T0 + 16),
               "actor":with_avatar("frank")}),
        json!({"__typename":"ReviewRequestedEvent","id":"RR_1","createdAt":iso(T0 + 17),
               "actor":with_avatar("grace"),
               "requestedReviewer":{"__typename":"User","login":ME}}),
    ];
    pr.threads = vec![thread(
        "T_1",
        vec![inline(
            "I_1",
            with_avatar("heidi"),
            T0 + 12,
            &mention_link(ME),
        )],
    )];
    let avatars: BTreeMap<String, Option<String>> = pr
        .run()
        .events
        .into_iter()
        .map(|e| (e.id, e.actor_avatar_url))
        .collect();
    let url = |login: &str| Some(format!("https://avatars.example/{login}"));
    assert_eq!(avatars["PR_1:mention"], url("alice"));
    assert_eq!(avatars["C_1"], url("bob"));
    assert_eq!(avatars["C_2"], None, "no avatarUrl in the answer");
    assert_eq!(avatars["M_1"], url("dave"));
    assert_eq!(avatars["RO_1"], url("erin"));
    assert_eq!(avatars["MQ_1"], url("frank"));
    assert_eq!(avatars["RR_1"], url("grace"));
    assert_eq!(avatars["I_1"], url("heidi"));

    // An approval on the account's PR.
    let mut mine = Pr::mine();
    mine.timeline = vec![review("R_1", with_avatar("ivan"), T0 + 10, "APPROVED", "")];
    let approved = mine.run().events.remove(0);
    assert_eq!(approved.kind, EventKind::Approved);
    assert_eq!(approved.actor_avatar_url, url("ivan"));
}

#[test]
fn the_rows_that_show_their_actor_on_line_1_have_no_text() {
    // DESIGN.md, "Row text and targets" and "Wire format": Merged, Closed,
    // Reopened, Approved and Added to merge queue have no body; who caused
    // them is the actor.
    let mut pr = Pr::others();
    pr.timeline = vec![
        json!({"__typename":"ClosedEvent","id":"CL_1","createdAt":iso(T0 + 10),
               "url":"https://c/CL_1","actor":user("example-user")}),
        json!({"__typename":"ReopenedEvent","id":"RO_1","createdAt":iso(T0 + 20),
               "actor":user("example-user")}),
        json!({"__typename":"AddedToMergeQueueEvent","id":"MQ_1","createdAt":iso(T0 + 30),
               "actor":user("example-user")}),
        json!({"__typename":"MergedEvent","id":"M_1","createdAt":iso(T0 + 40),
               "url":"https://m/M_1","actor":user("example-user")}),
    ];
    let mut mine = Pr::mine();
    mine.timeline = vec![review("R_1", user("example-user"), T0 + 10, "APPROVED", "")];
    let events: Vec<_> = pr
        .run()
        .events
        .into_iter()
        .chain(mine.run().events)
        .collect();
    let kinds: Vec<(String, EventKind)> = events.iter().map(|e| (e.id.clone(), e.kind)).collect();
    assert_eq!(
        kinds,
        [
            ("CL_1".to_string(), EventKind::Closed),
            ("RO_1".to_string(), EventKind::Reopened),
            ("MQ_1".to_string(), EventKind::MergeQueueAdded),
            ("M_1".to_string(), EventKind::Merged),
            ("R_1".to_string(), EventKind::Approved),
        ]
    );
    for e in &events {
        assert_eq!(e.text, None, "{}", e.id);
        assert_eq!(e.actor.as_deref(), Some("example-user"), "{}", e.id);
    }
}

/// DESIGN.md, "Auto-merge enabled and Auto-merge disabled rows" and "Row
/// kind decisions": the three enablings (one per merge method) are one kind
/// without a body; the disabling carries `reason` as it is, none when null
/// or empty. Both open the PR page (the types have no URL) and name their
/// `actor`, null included, on any PR in the window.
#[test]
fn auto_merge_events_are_one_enabled_kind_and_a_disabled_kind_with_its_reason() {
    let alice = json!({"__typename":"User","login":"alice","avatarUrl":"https://a/alice"});
    let event = |kind: &str, id: &str, at: i64, actor: Value| json!({"__typename":kind,"id":id,"createdAt":iso(at),"actor":actor});
    let disabled = |id: &str, at: i64, actor: Value, reason: Value| {
        json!({"__typename":"AutoMergeDisabledEvent","id":id,"createdAt":iso(at),
               "actor":actor,"reason":reason})
    };
    for mut pr in [Pr::mine(), Pr::others()] {
        pr.timeline = vec![
            event("AutoMergeEnabledEvent", "AM_OLD", T0 - 1, alice.clone()),
            event("AutoMergeEnabledEvent", "AM_1", T0 + 1, alice.clone()),
            event("AutoSquashEnabledEvent", "AS_1", T0 + 2, user(ME)),
            event("AutoRebaseEnabledEvent", "AR_1", T0 + 3, json!(null)),
            disabled(
                "AD_1",
                T0 + 4,
                bot("renovate-sh-app"),
                json!("Pull request was closed"),
            ),
            disabled(
                "AD_2",
                T0 + 5,
                alice.clone(),
                json!("Head branch was pushed to by a user without write access"),
            ),
            disabled("AD_3", T0 + 6, user(ME), json!(null)),
            disabled("AD_4", T0 + 7, json!(null), json!("")),
        ];
        let out = pr.run().events;
        let got: Vec<_> = out
            .iter()
            .map(|e| {
                (
                    e.id.as_str(),
                    e.kind,
                    e.occurred_at,
                    e.url.as_str(),
                    e.actor.as_deref(),
                    e.text.as_deref(),
                )
            })
            .collect();
        let page = "https://github.com/o/r/pull/1";
        assert_eq!(
            got,
            [
                (
                    "AM_1",
                    EventKind::AutoMergeEnabled,
                    T0 + 1,
                    page,
                    Some("alice"),
                    None
                ),
                (
                    "AS_1",
                    EventKind::AutoMergeEnabled,
                    T0 + 2,
                    page,
                    Some(ME),
                    None
                ),
                (
                    "AR_1",
                    EventKind::AutoMergeEnabled,
                    T0 + 3,
                    page,
                    None,
                    None
                ),
                (
                    "AD_1",
                    EventKind::AutoMergeDisabled,
                    T0 + 4,
                    page,
                    Some("renovate-sh-app"),
                    Some("Pull request was closed")
                ),
                (
                    "AD_2",
                    EventKind::AutoMergeDisabled,
                    T0 + 5,
                    page,
                    Some("alice"),
                    Some("Head branch was pushed to by a user without write access")
                ),
                (
                    "AD_3",
                    EventKind::AutoMergeDisabled,
                    T0 + 6,
                    page,
                    Some(ME),
                    None
                ),
                (
                    "AD_4",
                    EventKind::AutoMergeDisabled,
                    T0 + 7,
                    page,
                    None,
                    None
                ),
            ],
            "the event before the window makes none"
        );
        assert_eq!(out[0].actor_avatar_url.as_deref(), Some("https://a/alice"));
        assert_eq!(out[2].actor_avatar_url, None);
    }
}
