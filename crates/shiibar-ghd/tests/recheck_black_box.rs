//! A 401 from a request other than the run's first `Viewer`, against the
//! real daemon and the fake GitHub: the run asks `Viewer` once to check the
//! token, stops only when that answers 401 too, and otherwise treats the
//! request like the same request answered with a 5xx. DESIGN.md, "Fetch
//! success and failure" (the 401 item), "Tokens", "API usage" and "Logs";
//! docs/tasks/M14.md, "How to test".
#![cfg(feature = "dev-ingest")]

mod common;
mod fake_github;

use common::*;
use fake_github::*;
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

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

/// A daemon whose log at `info` goes to `daemon.log`.
fn start(dir: &Path, github: &FakeGitHub) -> (TestDaemon, PathBuf) {
    let log = dir.join("daemon.log");
    let mut command = command(dir);
    command
        .env("SHIIBAR_GH_DEV_NOW", T0.to_string())
        .env("SHIIBAR_GH_DEV_TZ", TZ)
        .env("SHIIBAR_GH_DEV_KEYCHAIN", dir.join("keychain.json"))
        .env("SHIIBAR_GH_DEV_GITHUB_URL", &github.url)
        .env("SHIIBAR_GH_LOG", "info")
        .stderr(Stdio::from(std::fs::File::create(&log).unwrap()));
    (TestDaemon::spawn(dir, command), log)
}

/// `me` with its token, the `org` owner and Public.
fn setup(daemon: &TestDaemon) {
    daemon.ok(json!({"cmd":"dev_account_add","id":ACCOUNT,"login":ME,"token":TOKEN}));
    daemon
        .ok(json!({"cmd":"dev_owner_add","account":ME,"owner":"org","kind":"org","github_id":100}));
    daemon.ok(json!({"cmd":"dev_owner_add","account":ME,"owner":"public","kind":"public"}));
}

fn ops(github: &FakeGitHub, op: &str) -> Vec<Req> {
    github
        .requests()
        .into_iter()
        .filter(|r| r.op.as_deref() == Some(op))
        .collect()
}

fn kinds(daemon: &TestDaemon) -> Vec<String> {
    daemon.account(ME)["warnings"]
        .as_array()
        .unwrap()
        .iter()
        .map(|w| w["kind"].as_str().unwrap().to_string())
        .collect()
}

fn has(daemon: &TestDaemon, kind: &str) -> bool {
    kinds(daemon).iter().any(|k| k == kind)
}

/// The lines of the log that report a check of the token.
fn rechecks(log: &Path) -> Vec<String> {
    std::fs::read_to_string(log)
        .unwrap()
        .lines()
        .filter_map(|l| l.split_once(" token of ").map(|(_, rest)| rest.to_string()))
        .collect()
}

/// Answers 401 to the requests of `op`.
fn unauthorized(github: &FakeGitHub, op: &'static str) {
    github.intercept(move |req| {
        (req.op.as_deref() == Some(op))
            .then(|| Resp::json(401, json!({"message":"Bad credentials"})))
    });
}

/// Every second `Viewer` (the check of each run, after its first `Viewer`)
/// answers with `answer`; the others are left to the world.
fn every_second_viewer(github: &FakeGitHub, answer: impl Fn() -> Resp + Send + 'static) {
    let seen = Arc::new(AtomicUsize::new(0));
    github.intercept(move |req| {
        if req.op.as_deref() != Some("Viewer") {
            return None;
        }
        let n = seen.fetch_add(1, Ordering::SeqCst);
        (n % 2 == 1).then(&answer)
    });
}

#[test]
fn an_events_401_with_a_valid_token_is_handled_like_a_5xx() {
    let github = world();
    github.with(|w| w.prs.push(pr_node("PR_1", "org", 1, "me", json!({}))));
    let dir = tempfile::tempdir().unwrap();
    let (daemon, log) = start(dir.path(), &github);
    setup(&daemon);
    daemon.clock(T0 + 100);
    unauthorized(&github, "Events");
    // The check answers another login and avatar: the account keeps its own.
    every_second_viewer(&github, || {
        Resp::json(
            200,
            json!({"data":{"viewer":{"databaseId":1001,"login":"someone-else",
                   "avatarUrl":"https://avatars.example/someone-else"}}}),
        )
    });
    github.with(|w| {
        w.prs[0]["updatedAt"] = json!(iso(T0 + 150));
        w.timeline.insert(
            "PR_1".into(),
            vec![issue_comment("C_1", "alice", T0 + 150, "")],
        );
    });
    for (i, at) in [T0 + 1000, T0 + 2000, T0 + 3000].into_iter().enumerate() {
        github.clear_requests();
        daemon.clock(at);
        assert_eq!(ops(&github, "Viewer").len(), 2, "+{}: once more", at - T0);
        let k = kinds(&daemon);
        assert!(!k.contains(&"token_invalid".to_string()), "{k:?}");
        assert!(!k.contains(&"fetch_failed".to_string()), "{k:?}");
        // DESIGN.md, "Fetch success and failure": a failed Events request
        // does not fail the account fetch.
        assert_eq!(daemon.account(ME)["updated_at"], at, "+{}", at - T0);
        assert_eq!(
            k.contains(&"events_fetch_failed".to_string()),
            i == 2,
            "{k:?}"
        );
    }
    let account = daemon.account(ME);
    assert_eq!(account["login"], ME, "the check does not follow the login");
    assert_eq!(account["avatar_url"], "https://avatars.example/me");
    assert!(daemon.row("C_1").is_none());

    // Fetched again from the window of the first failure.
    github.clear_overrides();
    github.clear_requests();
    daemon.clock(T0 + 4000);
    let events = ops(&github, "Events");
    assert_eq!(events.len(), 1);
    assert_eq!(events[0].vars()["since"], iso(T0));
    assert!(daemon.row("C_1").is_some(), "nothing was lost");
    assert!(!has(&daemon, "events_fetch_failed"));
    daemon.stop();
    let lines = rechecks(&log);
    assert_eq!(
        lines,
        vec!["me rechecked after 401 from GraphQL Events: valid".to_string(); 3]
    );
    let text = std::fs::read_to_string(&log).unwrap();
    assert!(
        text.lines()
            .any(|l| l.contains("request of me failed after ")
                && l.contains(" ms: GraphQL Events (ids: 1): the token was rejected (401)")),
        "the 401 itself is logged: {text}"
    );
}

#[test]
fn a_search_401_with_a_valid_token_fails_the_account_fetch_once_checked() {
    let github = world();
    let dir = tempfile::tempdir().unwrap();
    let (daemon, log) = start(dir.path(), &github);
    setup(&daemon);
    unauthorized(&github, "Search");
    daemon.clock(T0 + 100);
    // Both owners' searches answer 401; the token is checked once.
    assert_eq!(ops(&github, "Search").len(), 2, "every owner is searched");
    assert_eq!(ops(&github, "Viewer").len(), 2);
    assert!(!has(&daemon, "token_invalid"));
    assert_eq!(daemon.account(ME)["updated_at"], Value::Null, "failed");
    // The short retries, as after a 5xx.
    github.clear_requests();
    daemon.clock(T0 + 105);
    assert_eq!(ops(&github, "Search").len(), 2, "retried after 5 seconds");
    assert!(!has(&daemon, "fetch_failed"));
    daemon.clock(T0 + 400);
    assert!(has(&daemon, "fetch_failed"), "{:?}", kinds(&daemon));
    assert!(!has(&daemon, "token_invalid"));
    daemon.stop();
    let lines = rechecks(&log);
    assert!(!lines.is_empty());
    assert!(
        lines
            .iter()
            .all(|l| l == "me rechecked after 401 from GraphQL Search: valid"),
        "{lines:?}"
    );
}

#[test]
fn a_401_the_check_confirms_stops_the_account() {
    let github = world();
    let dir = tempfile::tempdir().unwrap();
    let (daemon, log) = start(dir.path(), &github);
    setup(&daemon);
    unauthorized(&github, "Search");
    every_second_viewer(&github, || {
        Resp::json(401, json!({"message":"Bad credentials"}))
    });
    daemon.clock(T0 + 100);
    assert_eq!(kinds(&daemon), ["token_invalid"]);
    assert_eq!(ops(&github, "Viewer").len(), 2);
    assert_eq!(ops(&github, "Search").len(), 1, "the run stops there");
    github.clear_requests();
    daemon.clock(T0 + 200);
    assert!(
        github.requests().is_empty(),
        "stopped until the token changes"
    );
    daemon.stop();
    assert_eq!(
        rechecks(&log),
        ["me rechecked after 401 from GraphQL Search: invalid"]
    );
}

#[test]
fn a_check_that_fails_another_way_goes_on_with_the_run() {
    let github = world();
    let dir = tempfile::tempdir().unwrap();
    let (daemon, log) = start(dir.path(), &github);
    setup(&daemon);
    github.intercept(|req| {
        req.path
            .starts_with("/notifications")
            .then(|| Resp::json(401, json!({"message":"Bad credentials"})))
    });
    every_second_viewer(&github, || Resp::json(502, json!({})));
    daemon.clock(T0 + 100);
    assert_eq!(ops(&github, "Viewer").len(), 2);
    assert_eq!(
        ops(&github, "Search").len(),
        2,
        "the owners are fetched after the check"
    );
    assert!(!has(&daemon, "token_invalid"));
    // The notifications request fails the account fetch, as a 5xx would.
    assert_eq!(daemon.account(ME)["updated_at"], Value::Null);
    daemon.stop();
    assert_eq!(
        rechecks(&log),
        [
            "me rechecked after 401 from GET /notifications?all=true&per_page=50: \
          unknown: network: GitHub answered 502"
        ]
    );
}

#[test]
fn a_reaction_401_with_a_valid_token_keeps_the_reaction_rules() {
    let github = world();
    github.with(|w| {
        w.prs.push(pr_node("PR_1", "org", 1, "alice", json!({})));
        w.threads.insert(
            "PR_1".into(),
            vec![
                json!({"id":"T_1","comments":[{"id":"C_ME","url":"https://github.com/c/C_ME",
                "createdAt":iso(T0 - 1000),"bodyText":"mine","bodyHTML":"",
                "author":{"__typename":"User","login":"me"}}]}),
            ],
        );
        w.reactables.insert(
            "C_ME".into(),
            json!({"__typename":"PullRequestReviewComment","id":"C_ME","reactionGroups":[
                {"content":"THUMBS_UP","viewerHasReacted":false,"reactors":{"totalCount":1}}]}),
        );
    });
    let dir = tempfile::tempdir().unwrap();
    let (daemon, log) = start(dir.path(), &github);
    setup(&daemon);
    daemon.ok(json!({"cmd":"config_set","key":"status_interval_minutes","value":10}));
    daemon.ok(json!({"cmd":"config_set","key":"reactions_interval_minutes","value":1}));
    daemon.clock(T0 + 100);
    assert_eq!(daemon.account(ME)["updated_at"], T0 + 100);
    unauthorized(&github, "Reactions");
    // Reaction-only runs: no first `Viewer`, one check each.
    for at in [T0 + 160, T0 + 220] {
        github.clear_requests();
        daemon.clock(at);
        assert!(!ops(&github, "Reactions").is_empty(), "+{}", at - T0);
        assert!(ops(&github, "Search").is_empty(), "+{}", at - T0);
        assert_eq!(ops(&github, "Viewer").len(), 1, "+{}", at - T0);
        assert!(
            kinds(&daemon).is_empty(),
            "+{}: {:?}",
            at - T0,
            kinds(&daemon)
        );
        assert_eq!(daemon.account(ME)["updated_at"], T0 + 100);
    }
    daemon.stop();
    assert_eq!(
        rechecks(&log),
        vec!["me rechecked after 401 from GraphQL Reactions: valid".to_string(); 2]
    );
}

#[test]
fn several_401s_in_one_run_ask_viewer_once_and_log_one_check() {
    let github = world();
    github.with(|w| w.prs.push(pr_node("PR_1", "org", 1, "me", json!({}))));
    let dir = tempfile::tempdir().unwrap();
    let (daemon, log) = start(dir.path(), &github);
    setup(&daemon);
    daemon.clock(T0 + 100);
    assert_eq!(daemon.account(ME)["updated_at"], T0 + 100);
    // Two kinds of request answer 401 in the next run: the PR's Events and
    // the notifications.
    unauthorized(&github, "Events");
    github.intercept(|req| {
        req.path
            .starts_with("/notifications")
            .then(|| Resp::json(401, json!({"message":"Bad credentials"})))
    });
    github.with(|w| {
        w.prs[0]["updatedAt"] = json!(iso(T0 + 150));
        w.timeline.insert(
            "PR_1".into(),
            vec![issue_comment("C_1", "alice", T0 + 150, "")],
        );
    });
    github.clear_requests();
    daemon.clock(T0 + 1000);
    assert!(!ops(&github, "Events").is_empty());
    assert!(
        github
            .requests()
            .iter()
            .any(|r| r.path.starts_with("/notifications")),
        "both were asked"
    );
    assert_eq!(ops(&github, "Viewer").len(), 2, "the first and one check");
    assert!(!has(&daemon, "token_invalid"));
    // The notifications request fails the account fetch, as a 5xx would.
    assert_eq!(daemon.account(ME)["updated_at"], T0 + 100);
    daemon.stop();
    let lines = rechecks(&log);
    // The check follows the first 401 of the run, whichever it is.
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert!(
        [
            "me rechecked after 401 from GraphQL Events: valid",
            "me rechecked after 401 from GET /notifications?all=true&per_page=50: valid",
        ]
        .contains(&lines[0].as_str()),
        "{lines:?}"
    );
    let text = std::fs::read_to_string(&log).unwrap();
    let failed = text
        .lines()
        .filter(|l| l.contains("request of me failed after ") && l.contains("(401)"))
        .count();
    assert_eq!(failed, 2, "each 401 is logged: {text}");
}
