//! The row stream of `subscribe` (DESIGN.md, "Row stream") and `activity`
//! with the Dismissed list, on the daemon itself.
#![cfg(feature = "dev-ingest")]

use serde_json::{Value, json};
use shiibar_gh_proto::Request;
use shiibar_gh_proto::paths::StateDir;
use shiibar_ghd::clock::{Clock, Now};
use shiibar_ghd::daemon::{Daemon, Subscribed};

const T0: i64 = 1_800_000_000;

fn request(daemon: &mut Daemon, value: Value) -> Value {
    let request: Request = serde_json::from_value(value).unwrap();
    let response: Value = serde_json::from_str(&daemon.handle(request)).unwrap();
    assert_eq!(response["ok"], true, "{response}");
    response
}

fn pr() -> Value {
    json!({
        "id":"PR_1","owner":"stranger","repo":"app","number":1,"url":"https://github.example/1",
        "title":"T","author":"someone","base":"main","head":"topic","state":"open","is_draft":false,
        "review":"none","checks":"none","base_status":"none","mergeable":false,
        "failed_check":null,"changes_requested_by":null,"updated_at":T0,"created_at":T0 - 100,"is_private":false,
        "requested_me":false,"assignees":[],"links":{"review":"r","checks":"c","base":"b"}
    })
}

fn event(id: &str, kind: &str, at: i64) -> Value {
    json!({"id":id,"pr_id":"PR_1","kind":kind,"occurred_at":at,"url":"u",
           "actor":"alice","text":"hi","comment_id":null})
}

fn start(dir: &tempfile::TempDir) -> Daemon {
    let mut clock = Clock::system();
    clock.fix(Now::fixed(T0, "Asia/Tokyo").unwrap());
    let mut daemon = Daemon::start(
        StateDir::new(dir.path()),
        clock,
        std::sync::Arc::new(shiibar_ghd::keychain::NoKeychain),
    )
    .unwrap();
    request(
        &mut daemon,
        json!({"cmd":"dev_account_add","id":"1001","login":"me"}),
    );
    request(
        &mut daemon,
        json!({"cmd":"dev_owner_add","account":"me","owner":"public","kind":"public"}),
    );
    daemon
}

fn ingest(daemon: &mut Daemon, prs: Vec<Value>, events: Vec<Value>) {
    request(
        daemon,
        json!({"cmd":"dev_ingest","account":"me","ingest":{
            "missing_pr_ids":[],"prs":prs,"events":events,"reactions":[]
        }}),
    );
}

fn set_time(daemon: &mut Daemon, now: i64) {
    request(
        daemon,
        json!({"cmd":"dev_clock_set","now":now,"tz":"Asia/Tokyo"}),
    );
}

/// The queued items so far, each split into its lines.
fn queued(subscribed: &mut Subscribed) -> Vec<Vec<Value>> {
    let mut items = Vec::new();
    while let Ok(outgoing) = subscribed.rx.try_recv() {
        items.push(
            outgoing
                .line
                .lines()
                .map(|line| serde_json::from_str(line).unwrap())
                .collect(),
        );
    }
    items
}

fn row_ids(items: &[Vec<Value>]) -> Vec<String> {
    items
        .iter()
        .flatten()
        .filter(|line| line["event"] == "row")
        .map(|line| line["row"]["id"].as_str().unwrap().to_string())
        .collect()
}

/// Every recorded row goes out, Notify or not, the rows of one fetch as one
/// queued item in id order, and only to a connection that asked.
#[test]
fn every_recorded_row_goes_out_once_to_a_rows_connection() {
    let dir = tempfile::tempdir().unwrap();
    let mut daemon = start(&dir);
    let mut rows = daemon.subscribe(None, Vec::new(), true, None);
    let mut plain = daemon.subscribe(None, Vec::new(), false, None);
    queued(&mut rows);
    queued(&mut plain);

    // Merged is not notified by default; the mention is.
    ingest(
        &mut daemon,
        vec![pr()],
        vec![
            event("MG_1", "merged", T0 + 2),
            event("E_1", "mentioned", T0 + 1),
        ],
    );
    let items = queued(&mut rows);
    let batch: Vec<&Vec<Value>> = items
        .iter()
        .filter(|item| item.iter().any(|line| line["event"] == "row"))
        .collect();
    assert_eq!(batch.len(), 1, "one queued item: {items:?}");
    assert_eq!(row_ids(&items), ["1001:E_1", "1001:MG_1"]);
    let merged = batch[0]
        .iter()
        .find(|line| line["row"]["id"] == "1001:MG_1")
        .unwrap();
    assert_eq!(merged["row"]["kind"], "merged");
    assert_eq!(merged["row"]["pr"], "stranger/app#1");
    assert_eq!(merged["row"]["recorded_at"], T0);
    assert_eq!(merged["row"]["occurred_at"], T0 + 2);
    assert!(row_ids(&queued(&mut plain)).is_empty(), "not asked");

    // The same events again make no new row and send nothing.
    ingest(
        &mut daemon,
        vec![pr()],
        vec![event("MG_1", "merged", T0 + 2)],
    );
    assert!(row_ids(&queued(&mut rows)).is_empty());
}

/// `rows_since` replays the kept rows recorded from that time, by record
/// time, then the live ones, each once.
#[test]
fn the_replay_compares_the_record_time_and_hands_over_to_the_live_rows() {
    let dir = tempfile::tempdir().unwrap();
    let mut daemon = start(&dir);
    ingest(
        &mut daemon,
        vec![pr()],
        vec![event("E_1", "comment", T0 + 1)],
    );
    set_time(&mut daemon, T0 + 100);
    // Happened before E_1 on GitHub, recorded later.
    ingest(&mut daemon, vec![pr()], vec![event("E_0", "comment", T0)]);

    let mut since = daemon.subscribe(None, Vec::new(), true, Some(T0 + 100));
    let items = queued(&mut since);
    assert_eq!(
        row_ids(&items),
        ["1001:E_0"],
        "by recorded_at, not occurred_at"
    );
    assert_eq!(items[0][0]["event"], "snapshot", "the snapshot comes first");

    let mut all = daemon.subscribe(None, Vec::new(), true, Some(0));
    assert_eq!(row_ids(&queued(&mut all)), ["1001:E_1", "1001:E_0"]);

    let mut none = daemon.subscribe(None, Vec::new(), true, None);
    assert!(row_ids(&queued(&mut none)).is_empty(), "no replay");

    set_time(&mut daemon, T0 + 200);
    ingest(
        &mut daemon,
        vec![pr()],
        vec![event("E_2", "comment", T0 + 150)],
    );
    for connection in [&mut since, &mut all, &mut none] {
        assert_eq!(row_ids(&queued(connection)), ["1001:E_2"]);
    }
}

/// A kind whose List is off is still sent: a setting of the screen does not
/// hide an event from a program.
#[test]
fn a_kind_with_its_list_off_is_sent() {
    let dir = tempfile::tempdir().unwrap();
    let mut daemon = start(&dir);
    request(
        &mut daemon,
        json!({"cmd":"owner_events_set","account":"me","owner":"public",
               "event":"merged_closed","column":"list","on":false}),
    );
    let mut rows = daemon.subscribe(None, Vec::new(), true, None);
    ingest(
        &mut daemon,
        vec![pr()],
        vec![event("MG_1", "merged", T0 + 2)],
    );
    assert_eq!(row_ids(&queued(&mut rows)), ["1001:MG_1"]);
    let mut replay = daemon.subscribe(None, Vec::new(), true, Some(0));
    assert_eq!(row_ids(&queued(&mut replay)), ["1001:MG_1"]);
}

/// A card in the Dismissed list records its events read and sends them;
/// `activity` shows them with `include_dismissed`.
#[test]
fn a_dismissed_card_sends_its_rows_and_activity_can_include_them() {
    let dir = tempfile::tempdir().unwrap();
    let mut daemon = start(&dir);
    ingest(
        &mut daemon,
        vec![pr()],
        vec![event("E_1", "comment", T0 + 1)],
    );
    request(
        &mut daemon,
        json!({"cmd":"dismiss","account":"me","pr":"stranger/app#1"}),
    );
    let mut rows = daemon.subscribe(None, Vec::new(), true, None);
    ingest(
        &mut daemon,
        vec![pr()],
        vec![event("MG_1", "merged", T0 + 2)],
    );
    let items = queued(&mut rows);
    assert_eq!(row_ids(&items), ["1001:MG_1"]);
    let row = items
        .iter()
        .flatten()
        .find(|line| line["event"] == "row")
        .unwrap();
    assert_eq!(row["row"]["unread"], false, "recorded read");

    let ids = |value: Value| -> Vec<String> {
        value["rows"]
            .as_array()
            .unwrap()
            .iter()
            .map(|row| row["id"].as_str().unwrap().to_string())
            .collect()
    };
    let without = request(&mut daemon, json!({"cmd":"activity"}));
    assert!(ids(without).is_empty());
    let with = request(
        &mut daemon,
        json!({"cmd":"activity","include_dismissed":true}),
    );
    assert_eq!(ids(with), ["1001:MG_1", "1001:E_1"]);
}
