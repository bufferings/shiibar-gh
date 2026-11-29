//! GitHub answers to `Ingest` values: pure functions over the JSON GitHub
//! returns, so the rule tables in `tests/` feed them responses directly.
//!
//! Spec: docs/tasks/M2.md, "PR values", "Failed check names", "Event kinds"
//! and "Collecting a newly found PR"; DESIGN.md, "Row kind decisions".

use crate::github::parse_time;
use crate::model::{BaseStatus, OwnComment, TeamRec, ThreadRec};
use serde_json::Value;
use shiibar_gh_proto as proto;
use shiibar_gh_proto::{IngestEvent, IngestKind, IngestPr, IngestReaction};
use std::collections::{BTreeMap, BTreeSet};

/// Who is asking: the account's login and its teams.
#[derive(Debug, Clone, Copy)]
pub struct Ctx<'a> {
    pub viewer: &'a str,
    pub teams: &'a [TeamRec],
}

impl Ctx<'_> {
    pub fn is_me(&self, login: &str) -> bool {
        !login.is_empty() && login.eq_ignore_ascii_case(self.viewer)
    }

    fn my_team(&self, database_id: i64) -> Option<&TeamRec> {
        self.teams.iter().find(|t| t.database_id == database_id)
    }

    pub fn mentions_my_team(&self, html: &str) -> bool {
        mentioned_teams(html)
            .into_iter()
            .any(|id| self.my_team(id).is_some())
    }
}

fn text(value: &Value) -> &str {
    value.as_str().unwrap_or_default()
}

fn time(value: &Value) -> i64 {
    value.as_str().and_then(parse_time).unwrap_or(0)
}

/// The login of an `Actor`, empty for a deleted account.
fn login(actor: &Value) -> &str {
    text(&actor["login"])
}

/// The `avatarUrl(size: 32)` of an `Actor`, `None` for a deleted account or
/// an answer without it.
fn avatar(actor: &Value) -> Option<String> {
    actor["avatarUrl"]
        .as_str()
        .filter(|u| !u.is_empty())
        .map(str::to_string)
}

fn nodes(connection: &Value) -> &[Value] {
    connection["nodes"].as_array().map_or(&[], Vec::as_slice)
}

/// The first name and how many more: `build +2`.
fn first_and_more(names: &[String]) -> Option<String> {
    let first = names.first()?;
    Some(if names.len() > 1 {
        format!("{first} +{}", names.len() - 1)
    } else {
        first.clone()
    })
}

// ---------------------------------------------------------------- PR values

/// `reviewDecision`, or from `latestOpinionatedReviews` when it is null.
pub fn review_value(decision: &Value, latest: &Value) -> proto::Review {
    match decision.as_str() {
        Some("APPROVED") => proto::Review::Approved,
        Some("CHANGES_REQUESTED") => proto::Review::ChangesRequested,
        Some("REVIEW_REQUIRED") => proto::Review::ReviewRequired,
        _ => {
            let states: Vec<&str> = nodes(latest).iter().map(|r| text(&r["state"])).collect();
            if states.contains(&"CHANGES_REQUESTED") {
                proto::Review::ChangesRequested
            } else if states.contains(&"APPROVED") {
                proto::Review::Approved
            } else {
                proto::Review::None
            }
        }
    }
}

/// `statusCheckRollup.state`.
pub fn checks_value(rollup: &Value) -> proto::Checks {
    match rollup["state"].as_str() {
        Some("SUCCESS") => proto::Checks::Passed,
        Some("PENDING" | "EXPECTED") => proto::Checks::InProgress,
        Some("FAILURE" | "ERROR") => proto::Checks::Failed,
        _ => proto::Checks::None,
    }
}

/// `base_status` and `mergeable` from `mergeable`, `mergeStateStatus` and
/// `behindBy`. `UNKNOWN` keeps the previous values, or gives none and false
/// for a PR seen for the first time.
pub fn base_values(
    mergeable: &str,
    merge_state: &str,
    behind_by: Option<i64>,
    previous: Option<(BaseStatus, bool)>,
) -> (proto::BaseStatus, bool) {
    if mergeable == "UNKNOWN" {
        return match previous {
            Some((base, clean)) => (base.into(), clean),
            None => (proto::BaseStatus::None, false),
        };
    }
    let base = if mergeable == "CONFLICTING" {
        proto::BaseStatus::Conflicts
    } else {
        match behind_by {
            Some(n) if n > 0 => proto::BaseStatus::Behind,
            Some(_) => proto::BaseStatus::UpToDate,
            None => proto::BaseStatus::None,
        }
    };
    (base, merge_state == "CLEAN")
}

/// The reviewers asking for changes: the first login and `+N`.
pub fn changes_requested_by(latest: &Value) -> Option<String> {
    let names: Vec<String> = nodes(latest)
        .iter()
        .filter(|r| r["state"] == "CHANGES_REQUESTED")
        .map(|r| login(&r["author"]).to_string())
        .filter(|name| !name.is_empty())
        .collect();
    first_and_more(&names)
}

/// Who a review is requested from now.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Requested {
    pub me: bool,
    pub team: bool,
}

pub fn requested(review_requests: &Value, ctx: Ctx<'_>) -> Requested {
    let mut out = Requested::default();
    for request in nodes(review_requests) {
        let reviewer = &request["requestedReviewer"];
        match reviewer["__typename"].as_str() {
            Some("User") if ctx.is_me(login(reviewer)) => out.me = true,
            Some("Team")
                if reviewer["databaseId"]
                    .as_i64()
                    .is_some_and(|id| ctx.my_team(id).is_some()) =>
            {
                out.team = true
            }
            _ => {}
        }
    }
    out
}

/// What the status of a PR needs beyond its node.
#[derive(Debug, Clone, Default)]
pub struct StatusExtra {
    pub behind_by: Option<i64>,
    pub previous: Option<(BaseStatus, bool)>,
    pub failed_check: Option<String>,
}

/// DESIGN.md, "Awaiting review": the newest review the account submitted,
/// from `reviews` of the status query. A pending review is not submitted.
pub fn my_review_at(reviews: &Value, ctx: Ctx<'_>) -> Option<i64> {
    nodes(reviews)
        .iter()
        .filter(|r| ctx.is_me(login(&r["author"])) && text(&r["state"]) != "PENDING")
        .filter_map(|r| {
            r["submittedAt"]
                .as_str()
                .or_else(|| r["createdAt"].as_str())
                .and_then(parse_time)
        })
        .max()
}

/// DESIGN.md, "Card", "GitHub labels": the labels of
/// `labels(first: 20, orderBy: {field: NAME, direction: ASC})` in the order
/// GitHub gave them, and how many more the PR has. `None` for a node
/// without the connection or without its `nodes` list, which keeps the
/// saved labels.
pub fn labels_of(connection: &Value) -> Option<(Vec<proto::Label>, u32)> {
    // A connection without its `nodes` list says nothing about the labels.
    let list: Vec<proto::Label> = connection["nodes"]
        .as_array()?
        .iter()
        .map(|label| proto::Label {
            name: text(&label["name"]).to_string(),
            color: text(&label["color"]).to_string(),
        })
        .collect();
    let total = connection["totalCount"].as_u64().unwrap_or(0);
    let more = total.saturating_sub(list.len() as u64);
    Some((list, u32::try_from(more).unwrap_or(u32::MAX)))
}

/// DESIGN.md, "My review mark": the state of the account's newest review
/// with a verdict, from `myReview` (`reviews(author:, states: [APPROVED,
/// CHANGES_REQUESTED, DISMISSED], last: 1)`); `none` without such a review.
/// `None` for a node without the connection or its `nodes` list, which keeps
/// the saved value.
pub fn my_review_of(connection: &Value) -> Option<proto::ReviewVerdict> {
    let list = connection["nodes"].as_array()?;
    Some(
        match list.last().and_then(|review| review["state"].as_str()) {
            Some("APPROVED") => proto::ReviewVerdict::Approved,
            Some("CHANGES_REQUESTED") => proto::ReviewVerdict::ChangesRequested,
            Some("DISMISSED") => proto::ReviewVerdict::Dismissed,
            _ => proto::ReviewVerdict::None,
        },
    )
}

/// A PR node from the status query as an `IngestPr`.
pub fn pr_values(node: &Value, extra: &StatusExtra, ctx: Ctx<'_>) -> Option<IngestPr> {
    let id = node["id"].as_str()?.to_string();
    let url = text(&node["url"]).to_string();
    let latest = &node["latestOpinionatedReviews"];
    let (base_status, mergeable) = base_values(
        text(&node["mergeable"]),
        text(&node["mergeStateStatus"]),
        extra.behind_by,
        extra.previous,
    );
    let asked = requested(&node["reviewRequests"], ctx);
    let labels = labels_of(&node["labels"]);
    let state = match text(&node["state"]) {
        "MERGED" => proto::PrState::Merged,
        "CLOSED" => proto::PrState::Closed,
        _ => proto::PrState::Open,
    };
    Some(IngestPr {
        id,
        owner: text(&node["repository"]["owner"]["login"]).to_string(),
        repo: text(&node["repository"]["name"]).to_string(),
        number: node["number"].as_u64().unwrap_or(0),
        title: text(&node["title"]).to_string(),
        author: login(&node["author"]).to_string(),
        author_avatar_url: node["author"]["avatarUrl"].as_str().map(str::to_string),
        base: text(&node["baseRefName"]).to_string(),
        head: text(&node["headRefName"]).to_string(),
        head_oid: node["headRefOid"].as_str().map(str::to_string),
        state,
        is_draft: node["isDraft"].as_bool().unwrap_or(false),
        review: review_value(&node["reviewDecision"], latest),
        checks: checks_value(&node["statusCheckRollup"]),
        base_status,
        mergeable,
        failed_check: extra.failed_check.clone(),
        changes_requested_by: changes_requested_by(latest),
        updated_at: time(&node["updatedAt"]),
        timeline_updated_at: node["timelineItems"]["updatedAt"]
            .as_str()
            .and_then(parse_time),
        created_at: time(&node["createdAt"]),
        my_review_at: my_review_at(&node["reviews"], ctx),
        is_private: node["repository"]["isPrivate"].as_bool().unwrap_or(false),
        requested_me: asked.me,
        requested_team: asked.team,
        assignees: nodes(&node["assignees"])
            .iter()
            .map(|a| login(a).to_string())
            .filter(|a| !a.is_empty())
            .collect(),
        labels: labels.as_ref().map(|(list, _)| list.clone()),
        labels_more: labels.map(|(_, more)| more),
        my_review: my_review_of(&node["myReview"]),
        links: proto::Links {
            review: url.clone(),
            checks: format!("{url}/checks"),
            base: url.clone(),
        },
        url,
    })
}

// ------------------------------------------------------- failed check names

/// The failed checks of a head commit: GitHub Actions jobs first, then
/// Commit statuses. Runs outside `statusCheckRollup` (event `dynamic`) are
/// left out. `jobs` holds the `jobs` answer of each run, in run order.
pub fn failed_check_name(runs: &Value, jobs: &[(i64, Value)], contexts: &Value) -> Option<String> {
    let mut names = Vec::new();
    for run in runs["workflow_runs"].as_array().into_iter().flatten() {
        if run["event"] == "dynamic" {
            continue;
        }
        let Some(run_id) = run["id"].as_i64() else {
            continue;
        };
        let Some((_, answer)) = jobs.iter().find(|(id, _)| *id == run_id) else {
            continue;
        };
        for job in answer["jobs"].as_array().into_iter().flatten() {
            let failed = match job["conclusion"].as_str() {
                None => false,
                Some(c) => !matches!(c, "success" | "neutral" | "skipped"),
            };
            if failed && let Some(name) = job["name"].as_str() {
                names.push(name.to_string());
            }
        }
    }
    for context in nodes(contexts) {
        if matches!(context["state"].as_str(), Some("FAILURE" | "ERROR"))
            && let Some(name) = context["context"].as_str()
        {
            names.push(name.to_string());
        }
    }
    first_and_more(&names)
}

/// The workflow runs whose jobs are worth reading.
pub fn runs_to_read(runs: &Value) -> Vec<i64> {
    runs["workflow_runs"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|run| run["event"] != "dynamic")
        .filter_map(|run| run["id"].as_i64())
        .collect()
}

// ------------------------------------------------------------- bodyHTML

/// The attributes of one `<a ...>` of rendered HTML.
struct Anchor<'a> {
    attrs: &'a str,
}

fn anchors(html: &str) -> Vec<Anchor<'_>> {
    let mut out = Vec::new();
    let mut rest = html;
    while let Some(start) = rest.find("<a ") {
        let after = &rest[start + 3..];
        let Some(close) = after.find('>') else { break };
        out.push(Anchor {
            attrs: &after[..close],
        });
        rest = &after[close + 1..];
    }
    out
}

fn attr<'a>(attrs: &'a str, name: &str) -> Option<&'a str> {
    let key = format!("{name}=\"");
    let start = attrs.find(&key)? + key.len();
    let end = attrs[start..].find('"')? + start;
    Some(&attrs[start..end])
}

fn has_class(attrs: &str, class: &str) -> bool {
    attr(attrs, "class").is_some_and(|c| c.split_whitespace().any(|c| c == class))
}

/// A `user-mention` link to `login`: an `a` element with `user-mention` in
/// its class and an href pointing at the user's page, the login compared
/// without case. A quote of a mention renders without the class and does
/// not count (DESIGN.md, "Needs action decisions"; checked on
/// a pull request of a test repository, 2026-11-05). The markup is not an
/// API contract (DESIGN.md, open questions).
pub fn mentions_user(html: &str, login: &str) -> bool {
    if login.is_empty() {
        return false;
    }
    anchors(html).iter().any(|a| {
        has_class(a.attrs, "user-mention")
            && attr(a.attrs, "href").is_some_and(|href| user_page_of(href, login))
    })
}

/// `https://github.com/<login>` or `/<login>`, with nothing after the login.
fn user_page_of(href: &str, login: &str) -> bool {
    let path = match href.split_once("://") {
        Some((_, rest)) => rest.split_once('/').map_or("", |(_, path)| path),
        None => href.trim_start_matches('/'),
    };
    let path = path.trim_end_matches('/');
    !path.contains(['/', '?', '#']) && path.eq_ignore_ascii_case(login)
}

/// The `data-id` of every `team-mention` link: the team's databaseId
/// (docs/tasks/M2.md, "Team mentions").
pub fn mentioned_teams(html: &str) -> Vec<i64> {
    anchors(html)
        .iter()
        .filter(|a| has_class(a.attrs, "team-mention"))
        .filter_map(|a| attr(a.attrs, "data-id")?.parse().ok())
        .collect()
}

// ---------------------------------------------------------------- events

/// Where a post comes from. DESIGN.md, "Comment times": each takes its time
/// from a different field.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Source {
    /// A conversation comment (`IssueComment`): `publishedAt`, else
    /// `createdAt`.
    Conversation,
    /// A review body (`PullRequestReview`): `submittedAt`, else `createdAt`.
    /// A review's `publishedAt` is the time it was drafted.
    Review,
    /// A review comment of a review thread: `publishedAt`, the time its
    /// review was submitted. `createdAt` is the time it was drafted.
    Thread,
    /// The PR body: `createdAt`.
    PrBody,
}

/// A comment, review body or review comment, flattened.
#[derive(Debug, Clone)]
struct Post<'a> {
    id: &'a str,
    url: &'a str,
    /// The time the post was published (DESIGN.md, "Comment times").
    at: i64,
    author: &'a str,
    /// The author's avatar URL.
    avatar: Option<String>,
    html: &'a str,
    body: &'a str,
    /// The review thread of a review comment.
    thread: Option<&'a str>,
    /// The place of a review comment in its thread, from 0. The comments of
    /// one review share their time, so a tie is decided by this place.
    pos: usize,
    /// A review body: one without text makes no row.
    review: bool,
    /// The review's `state`, for a review.
    state: &'a str,
}

impl<'a> Post<'a> {
    /// `None` for a review comment not published yet (`publishedAt` null: a
    /// comment of the account's own pending review), which is not collected
    /// until its review is submitted.
    fn from(node: &'a Value, source: Source) -> Option<Self> {
        let published = node["publishedAt"].as_str().and_then(parse_time);
        let at = match source {
            Source::Conversation => published.unwrap_or_else(|| time(&node["createdAt"])),
            Source::Review => node["submittedAt"]
                .as_str()
                .and_then(parse_time)
                .unwrap_or_else(|| time(&node["createdAt"])),
            Source::Thread => published?,
            Source::PrBody => time(&node["createdAt"]),
        };
        let review = source == Source::Review;
        Some(Post {
            id: text(&node["id"]),
            url: text(&node["url"]),
            at,
            author: login(&node["author"]),
            avatar: avatar(&node["author"]),
            html: text(&node["bodyHTML"]),
            body: text(&node["bodyText"]),
            thread: None,
            pos: 0,
            review,
            state: if review { text(&node["state"]) } else { "" },
        })
    }

    /// The published review comments of a review thread, in thread order.
    fn of_thread(thread: &'a Value) -> Vec<Self> {
        let thread_id = text(&thread["id"]);
        nodes(&thread["comments"])
            .iter()
            .filter_map(|comment| Post::from(comment, Source::Thread))
            .enumerate()
            .map(|(pos, post)| Post {
                thread: Some(thread_id),
                pos,
                ..post
            })
            .collect()
    }
}

/// What the events of one PR fetch need besides GitHub's answer.
#[derive(Debug, Clone)]
pub struct EventInput<'a> {
    /// The PR node: `id`, `url`, `author`, `bodyHTML`, `bodyText`, `createdAt`.
    pub pr: &'a Value,
    /// `timelineItems` nodes in timeline order.
    pub timeline: &'a [Value],
    /// `reviewThreads` nodes, each with `comments.nodes`.
    pub threads: &'a [Value],
    /// Every ADDED_TO_ and REMOVED_FROM_MERGE_QUEUE_EVENT of the PR, when
    /// they were read regardless of `since`; empty when that read was
    /// refused, which makes a removal row from the timeline item alone.
    pub merge_queue: Option<&'a [Value]>,
    pub since: i64,
    /// Comments of the viewer published after this start from zero.
    pub zero_after: i64,
    /// Threads recorded earlier.
    pub recorded: &'a BTreeMap<String, ThreadRec>,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct EventOutput {
    pub events: Vec<IngestEvent>,
    pub threads: Vec<ThreadRec>,
    pub own: Vec<OwnComment>,
    /// A removal from the merge queue needs every queue event of the PR.
    pub needs_merge_queue: bool,
}

/// Merge what a post adds to a thread's record: the account's first comment
/// and the first mention of the account or its team.
fn note_thread(
    recorded: &mut BTreeMap<String, ThreadRec>,
    thread: &str,
    pr_id: &str,
    mine: bool,
    mentioned: bool,
    at: i64,
) {
    if !mine && !mentioned {
        return;
    }
    let entry = recorded.entry(thread.to_string()).or_insert(ThreadRec {
        id: thread.to_string(),
        pr_id: pr_id.to_string(),
        mine_at: None,
        mention_at: None,
    });
    let earliest = |old: Option<i64>| Some(old.map_or(at, |o| o.min(at)));
    if mine {
        entry.mine_at = earliest(entry.mine_at);
    }
    if mentioned {
        entry.mention_at = earliest(entry.mention_at);
    }
}

/// The mention kind of a post: the account itself, else one of its teams.
fn mention_kind(html: &str, ctx: Ctx<'_>) -> Option<IngestKind> {
    if mentions_user(html, ctx.viewer) {
        Some(IngestKind::Mentioned)
    } else if ctx.mentions_my_team(html) {
        Some(IngestKind::TeamMentioned)
    } else {
        None
    }
}

/// DESIGN.md, "Row kind decisions" and "Comment and Reply sources", for the
/// events of one PR since `since`. Bots are not special: their posts are
/// judged like anyone's.
pub fn events(input: &EventInput<'_>, ctx: Ctx<'_>) -> EventOutput {
    let pr = input.pr;
    let pr_id = text(&pr["id"]).to_string();
    let pr_url = text(&pr["url"]).to_string();
    let mine = ctx.is_me(login(&pr["author"]));
    let mut out = EventOutput::default();

    // Posts in timeline order, review comments after the timeline.
    let mut posts: Vec<Post<'_>> = Vec::new();
    for item in input.timeline {
        let source = match item["__typename"].as_str() {
            Some("IssueComment") => Source::Conversation,
            Some("PullRequestReview") if item["state"] != "PENDING" => Source::Review,
            _ => continue,
        };
        posts.extend(Post::from(item, source));
    }
    for thread in input.threads {
        posts.extend(Post::of_thread(thread));
    }

    // Threads: those the account commented in, and those it was mentioned in.
    let mut recorded: BTreeMap<String, ThreadRec> = input.recorded.clone();
    for post in &posts {
        let Some(thread) = post.thread else { continue };
        let mentioned = mention_kind(post.html, ctx).is_some() && !ctx.is_me(post.author);
        note_thread(
            &mut recorded,
            thread,
            &pr_id,
            ctx.is_me(post.author),
            mentioned,
            post.at,
        );
    }
    for (id, thread) in &recorded {
        if input.recorded.get(id) != Some(thread) {
            out.threads.push(thread.clone());
        }
    }

    let mut seen: BTreeSet<String> = BTreeSet::new();
    for (index, post) in posts.iter().enumerate() {
        if post.id.is_empty() || !seen.insert(post.id.to_string()) {
            continue;
        }
        if ctx.is_me(post.author) {
            // DESIGN.md, "My review rows": the account's own review with a
            // verdict, as GitHub states it at this fetch (a review dismissed
            // before it makes none), with or without a body.
            let verdict = match post.state {
                "APPROVED" if post.review => Some(IngestKind::MyReviewApproved),
                "CHANGES_REQUESTED" if post.review => Some(IngestKind::MyReviewChangesRequested),
                _ => None,
            };
            if let Some(kind) = verdict
                && post.at >= input.since
            {
                out.events.push(IngestEvent {
                    id: post.id.to_string(),
                    pr_id: pr_id.clone(),
                    kind,
                    occurred_at: post.at,
                    url: post.url.to_string(),
                    actor: Some(post.author.to_string()),
                    actor_avatar_url: post.avatar.clone(),
                    text: None,
                    comment_id: None,
                });
            }
            if !post.review || !post.body.trim().is_empty() {
                out.own.push(OwnComment {
                    id: post.id.to_string(),
                    pr_id: pr_id.clone(),
                    url: post.url.to_string(),
                    text: post.body.to_string(),
                    created_at: post.at,
                    baseline_done: post.at > input.zero_after,
                });
            }
            continue;
        }
        if post.at < input.since {
            continue;
        }
        let actor = Some(post.author.to_string()).filter(|a| !a.is_empty());
        // DESIGN.md, "Approved rows": one row per approving review on the
        // account's PR, without a body; the body makes a Comment row too.
        if mine && post.review && post.state == "APPROVED" {
            out.events.push(IngestEvent {
                id: post.id.to_string(),
                pr_id: pr_id.clone(),
                kind: IngestKind::Approved,
                occurred_at: post.at,
                url: post.url.to_string(),
                actor: actor.clone(),
                actor_avatar_url: post.avatar.clone(),
                text: None,
                comment_id: None,
            });
        }
        if post.review && post.body.trim().is_empty() {
            continue;
        }
        let thread = post.thread.and_then(|t| recorded.get(t));
        // DESIGN.md, "Comment times": later than the account's comment or
        // the mention, or at the same time (one review) and further down
        // the thread than such a comment.
        let by_me = |p: &Post<'_>| ctx.is_me(p.author);
        let mentioning = |p: &Post<'_>| !ctx.is_me(p.author) && mention_kind(p.html, ctx).is_some();
        // The comments above this one in its thread: `Post::of_thread`
        // adds a thread's comments together, in order, with `pos` from 0.
        let above = if post.thread.is_some() {
            &posts[index - post.pos..index]
        } else {
            &posts[..0]
        };
        let after = |from: Option<i64>, starts: &dyn Fn(&Post<'_>) -> bool| {
            from.is_some_and(|from| {
                post.at > from
                    || (post.at == from && above.iter().any(|p| p.at == from && starts(p)))
            })
        };
        let kind = mention_kind(post.html, ctx)
            .or_else(|| {
                thread
                    .filter(|t| after(t.mine_at, &by_me))
                    .map(|_| IngestKind::Reply)
            })
            .or_else(|| {
                thread
                    .filter(|t| after(t.mention_at, &mentioning))
                    .map(|_| IngestKind::ReplyMentioned)
            })
            .or_else(|| mine.then_some(IngestKind::Comment))
            // DESIGN.md, "Comment and Reply sources": a conversation comment
            // on someone else's PR; review bodies and review comments are
            // not sources.
            .or_else(|| {
                (!mine && !post.review && post.thread.is_none()).then_some(IngestKind::CommentOther)
            });
        if let Some(kind) = kind {
            out.events.push(IngestEvent {
                id: post.id.to_string(),
                pr_id: pr_id.clone(),
                kind,
                occurred_at: post.at,
                url: post.url.to_string(),
                actor,
                actor_avatar_url: post.avatar.clone(),
                text: Some(post.body.to_string()),
                comment_id: Some(post.id.to_string()),
            });
        }
    }

    // A mention in the body of a PR opened in the window.
    let opened = time(&pr["createdAt"]);
    if opened >= input.since
        && !mine
        && let Some(kind) = mention_kind(text(&pr["bodyHTML"]), ctx)
    {
        out.events.push(IngestEvent {
            id: format!("{pr_id}:mention"),
            pr_id: pr_id.clone(),
            kind,
            occurred_at: opened,
            url: pr_url.clone(),
            actor: Some(login(&pr["author"]).to_string()).filter(|a| !a.is_empty()),
            // DESIGN.md, "API usage": the mention in the PR body shows the
            // PR author's avatar.
            actor_avatar_url: avatar(&pr["author"]),
            text: Some(text(&pr["bodyText"]).to_string()),
            comment_id: None,
        });
    }

    let merged_at = input
        .timeline
        .iter()
        .filter(|item| item["__typename"] == "MergedEvent")
        .map(|item| time(&item["createdAt"]))
        .min();
    for item in input.timeline {
        let at = time(&item["createdAt"]);
        if at < input.since {
            continue;
        }
        let id = text(&item["id"]).to_string();
        let actor = Some(login(&item["actor"]).to_string()).filter(|a| !a.is_empty());
        let actor_avatar_url = avatar(&item["actor"]);
        let event = |kind, url: String, actor: Option<String>, body: Option<String>| IngestEvent {
            id: id.clone(),
            pr_id: pr_id.clone(),
            kind,
            occurred_at: at,
            url,
            actor,
            actor_avatar_url: actor_avatar_url.clone(),
            text: body,
            comment_id: None,
        };
        match item["__typename"].as_str() {
            Some("ReviewRequestedEvent") => {
                if let Some(e) = review_request_event(item, &pr_id, &pr_url, ctx) {
                    out.events.push(e);
                }
            }
            // DESIGN.md, "Row kind decisions": an assignment of the account
            // (a `User` with its login) to a PR it did not open. Assignments
            // to its own PRs make no row, whoever assigns: repositories that
            // assign the author automatically would notify on every new PR.
            // `AssignedEvent` has no URL: the row opens the PR page.
            Some("AssignedEvent") => {
                let assignee = &item["assignee"];
                if !mine && assignee["__typename"] == "User" && ctx.is_me(login(assignee)) {
                    out.events
                        .push(event(IngestKind::Assigned, pr_url.clone(), actor, None));
                }
            }
            Some("MergedEvent") => out.events.push(event(
                IngestKind::Merged,
                text(&item["url"]).to_string(),
                actor,
                None,
            )),
            // DESIGN.md, "Merged, Closed and Reopened rows": the
            // CLOSED_EVENT paired with a MERGED_EVENT (at or after it) makes
            // no row; one before it does.
            Some("ClosedEvent") if merged_at.is_some_and(|m| at >= m) => {}
            Some("ClosedEvent") => out.events.push(event(
                IngestKind::Closed,
                text(&item["url"]).to_string(),
                actor,
                None,
            )),
            // DESIGN.md, "Ready for review and Converted to draft rows":
            // without a body, opening the event's place on the PR page.
            Some(kind @ ("ReadyForReviewEvent" | "ConvertToDraftEvent")) => {
                let kind = if kind == "ReadyForReviewEvent" {
                    IngestKind::ReadyForReview
                } else {
                    IngestKind::ConvertedToDraft
                };
                let url = item["url"]
                    .as_str()
                    .filter(|u| !u.is_empty())
                    .map_or_else(|| pr_url.clone(), str::to_string);
                out.events.push(event(kind, url, actor, None));
            }
            // DESIGN.md, "Auto-merge enabled and Auto-merge disabled rows":
            // the three enablings (one per merge method) are one kind; the
            // disabling carries `reason` as its body, none when null or
            // empty. The four types have no URL: the rows open the PR page.
            Some("AutoMergeEnabledEvent" | "AutoSquashEnabledEvent" | "AutoRebaseEnabledEvent") => {
                out.events.push(event(
                    IngestKind::AutoMergeEnabled,
                    pr_url.clone(),
                    actor,
                    None,
                ))
            }
            Some("AutoMergeDisabledEvent") => {
                let reason = item["reason"]
                    .as_str()
                    .filter(|r| !r.is_empty())
                    .map(str::to_string);
                out.events.push(event(
                    IngestKind::AutoMergeDisabled,
                    pr_url.clone(),
                    actor,
                    reason,
                ))
            }
            // `ReopenedEvent` has no URL: the row opens the PR page.
            Some("ReopenedEvent") => {
                out.events
                    .push(event(IngestKind::Reopened, pr_url.clone(), actor, None))
            }
            Some("AddedToMergeQueueEvent") => out.events.push(event(
                IngestKind::MergeQueueAdded,
                pr_url.clone(),
                actor,
                None,
            )),
            Some("RemovedFromMergeQueueEvent") => {
                let reason = item["reason"].as_str();
                if reason == Some("merged") {
                    continue;
                }
                let Some(queue) = input.merge_queue else {
                    out.needs_merge_queue = true;
                    continue;
                };
                let adder = enqueuer(queue, &id);
                // The queue read carries `beforeCommit`; the timeline item
                // may not.
                let removal = queue
                    .iter()
                    .find(|q| q["id"] == id.as_str())
                    .unwrap_or(item);
                let url = removal_url(removal, &pr_url);
                let reason = reason.map(|r| match r {
                    "failed_checks" => "Checks failed".to_string(),
                    "manual" => "Removed manually".to_string(),
                    "merge_conflict" => "Merge conflict".to_string(),
                    other => other.to_string(),
                });
                let body = match (reason, adder) {
                    (Some(r), Some(a)) => Some(format!("{r} · added by {a}")),
                    (Some(r), None) => Some(r),
                    (None, Some(a)) => Some(format!("added by {a}")),
                    (None, None) => None,
                };
                out.events
                    .push(event(IngestKind::MergeQueueRemoved, url, actor, body));
            }
            _ => {}
        }
    }
    out
}

/// DESIGN.md, "Row text and targets": where a removal from the merge queue
/// opens. For `failed_checks`, from the checks of `beforeCommit` (the commit
/// the queue made): the `detailsUrl` of a failed required CheckRun, else the
/// `targetUrl` of a failed required StatusContext, else the URL of the first
/// failed check, else the PR's Checks page. Every other reason opens the PR
/// page (`beforeCommit` is null for `merge_conflict`).
pub fn removal_url(removal: &Value, pr_url: &str) -> String {
    if removal["reason"] != "failed_checks" {
        return pr_url.to_string();
    }
    let contexts = nodes(&removal["beforeCommit"]["statusCheckRollup"]["contexts"]);
    // A CheckRun failed once it completed (a conclusion) with anything but
    // SUCCESS, NEUTRAL or SKIPPED; a StatusContext with FAILURE or ERROR.
    let failed_run = |c: &&Value| {
        c["__typename"] == "CheckRun"
            && c["conclusion"]
                .as_str()
                .is_some_and(|s| !matches!(s, "SUCCESS" | "NEUTRAL" | "SKIPPED"))
    };
    let failed_status = |c: &&Value| {
        c["__typename"] == "StatusContext"
            && matches!(c["state"].as_str(), Some("FAILURE" | "ERROR"))
    };
    let required = |c: &&Value| c["isRequired"] == true;
    let url_of = |c: &Value| {
        let field = if c["__typename"] == "CheckRun" {
            "detailsUrl"
        } else {
            "targetUrl"
        };
        c[field]
            .as_str()
            .filter(|u| !u.is_empty())
            .map(str::to_string)
    };
    contexts
        .iter()
        .filter(failed_run)
        .filter(required)
        .find_map(url_of)
        .or_else(|| {
            contexts
                .iter()
                .filter(failed_status)
                .filter(required)
                .find_map(url_of)
        })
        .or_else(|| {
            contexts
                .iter()
                .filter(|c| failed_run(c) || failed_status(c))
                .find_map(url_of)
        })
        .unwrap_or_else(|| format!("{pr_url}/checks"))
}

/// The person who added the PR to the queue for one removal: each removal,
/// in time order, takes the oldest addition not taken yet. GitHub's
/// `enqueuer` of a removal is not used: it names the one who removed the PR
/// (DESIGN.md, "Row text and targets").
pub fn enqueuer(queue: &[Value], removal_id: &str) -> Option<String> {
    let mut items: Vec<(i64, usize, &Value)> = queue
        .iter()
        .enumerate()
        .map(|(i, item)| (time(&item["createdAt"]), i, item))
        .collect();
    items.sort_by_key(|(at, i, _)| (*at, *i));
    let mut waiting: std::collections::VecDeque<&Value> = Default::default();
    for (_, _, item) in items {
        match item["__typename"].as_str() {
            Some("AddedToMergeQueueEvent") => waiting.push_back(item),
            Some("RemovedFromMergeQueueEvent") => {
                let added = waiting.pop_front();
                if item["id"] == removal_id {
                    return added
                        .map(|a| login(&a["actor"]).to_string())
                        .filter(|a| !a.is_empty());
                }
            }
            _ => {}
        }
    }
    None
}

/// A REVIEW_REQUESTED_EVENT for the account or one of its teams.
fn review_request_event(
    item: &Value,
    pr_id: &str,
    pr_url: &str,
    ctx: Ctx<'_>,
) -> Option<IngestEvent> {
    let reviewer = &item["requestedReviewer"];
    let (body, kind) = match reviewer["__typename"].as_str() {
        Some("User") if ctx.is_me(login(reviewer)) => {
            ("for you".to_string(), IngestKind::ReviewRequested)
        }
        Some("Team") => {
            let team = ctx.my_team(reviewer["databaseId"].as_i64()?)?;
            let slug = reviewer["slug"].as_str().unwrap_or(&team.slug);
            (format!("for {slug} team"), IngestKind::TeamReviewRequested)
        }
        _ => return None,
    };
    Some(IngestEvent {
        id: text(&item["id"]).to_string(),
        pr_id: pr_id.to_string(),
        kind,
        occurred_at: time(&item["createdAt"]),
        url: pr_url.to_string(),
        actor: Some(login(&item["actor"]).to_string()).filter(|a| !a.is_empty()),
        actor_avatar_url: avatar(&item["actor"]),
        text: Some(body),
        comment_id: None,
    })
}

// ------------------------------------------------ collecting a found PR

/// Everything read without `since` for a newly found or returning PR: the
/// PR node with `comments`, `reviews`, `reviewThreads` (pages merged),
/// `reviewRequests` and `requestEvents` (the newest REVIEW_REQUESTED_EVENTs).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Collection {
    pub own: Vec<OwnComment>,
    pub threads: Vec<ThreadRec>,
    /// Review requests still open, as review requested events of any age.
    pub ongoing: Vec<IngestEvent>,
}

pub fn collect(pr: &Value, zero_after: i64, ctx: Ctx<'_>) -> Collection {
    let pr_id = text(&pr["id"]).to_string();
    let pr_url = text(&pr["url"]).to_string();
    let mut out = Collection::default();
    let own = |post: &Post<'_>, out: &mut Collection| {
        out.own.push(OwnComment {
            id: post.id.to_string(),
            pr_id: pr_id.clone(),
            url: post.url.to_string(),
            text: post.body.to_string(),
            created_at: post.at,
            baseline_done: post.at > zero_after,
        });
    };
    if ctx.is_me(login(&pr["author"]))
        && let Some(post) = Post::from(pr, Source::PrBody)
    {
        own(&post, &mut out);
    }
    for comment in nodes(&pr["comments"]) {
        if let Some(post) = Post::from(comment, Source::Conversation)
            && ctx.is_me(post.author)
        {
            own(&post, &mut out);
        }
    }
    for review in nodes(&pr["reviews"]) {
        if let Some(post) = Post::from(review, Source::Review)
            && ctx.is_me(post.author)
            && !post.body.trim().is_empty()
            && review["state"] != "PENDING"
        {
            own(&post, &mut out);
        }
    }
    // DESIGN.md, "Comment times": a review comment not published yet makes
    // neither a record of the account's comments nor of the thread.
    for thread in nodes(&pr["reviewThreads"]) {
        let thread_id = text(&thread["id"]);
        let mut recorded = BTreeMap::new();
        for post in Post::of_thread(thread) {
            let me = ctx.is_me(post.author);
            if me {
                own(&post, &mut out);
            }
            let mentioned = !me && mention_kind(post.html, ctx).is_some();
            note_thread(&mut recorded, thread_id, &pr_id, me, mentioned, post.at);
        }
        out.threads.extend(recorded.into_values());
    }

    // Open requests, each with the newest event that asked that reviewer.
    let events = nodes(&pr["requestEvents"]);
    for request in nodes(&pr["reviewRequests"]) {
        let reviewer = &request["requestedReviewer"];
        let same = |event: &&Value| {
            let other = &event["requestedReviewer"];
            match reviewer["__typename"].as_str() {
                Some("User") => {
                    other["__typename"] == "User"
                        && login(other).eq_ignore_ascii_case(login(reviewer))
                }
                Some("Team") => {
                    other["__typename"] == "Team" && other["databaseId"] == reviewer["databaseId"]
                }
                _ => false,
            }
        };
        let newest = events
            .iter()
            .filter(same)
            .max_by_key(|event| time(&event["createdAt"]));
        if let Some(event) = newest
            && let Some(e) = review_request_event(event, &pr_id, &pr_url, ctx)
        {
            out.ongoing.push(e);
        }
    }
    out
}

// ---------------------------------------------------------------- reactions

/// DESIGN.md, "Reaction rows": counts per `ReactionContent`, the viewer's
/// own reaction left out. `watching` false sets the baseline without rows.
pub fn reaction(node: &Value, own: &OwnComment, watching: bool) -> IngestReaction {
    let mut counts = BTreeMap::new();
    for group in node["reactionGroups"].as_array().into_iter().flatten() {
        let Some(content) = group["content"].as_str() else {
            continue;
        };
        let total = group["reactors"]["totalCount"].as_u64().unwrap_or(0);
        let mine = u64::from(group["viewerHasReacted"].as_bool().unwrap_or(false));
        let count = total.saturating_sub(mine);
        if count > 0 {
            counts.insert(content.to_string(), count as u32);
        }
    }
    IngestReaction {
        comment_id: own.id.clone(),
        pr_id: own.pr_id.clone(),
        url: own.url.clone(),
        text: own.text.clone(),
        comment_created_at: own.created_at,
        counts,
        watching,
    }
}

// ---------------------------------------------------------- notifications

/// A notified PR as `(owner, repo, number)`.
pub type Notified = (String, String, u64);

/// The PRs of a `/notifications` page and the newest `updated_at` on it.
/// Threads that are not PRs are left out; `reason` is never read.
pub fn notified_prs(body: &Value) -> (Vec<Notified>, Option<String>) {
    let mut prs = Vec::new();
    let mut newest: Option<(i64, String)> = None;
    for thread in body.as_array().into_iter().flatten() {
        if let Some(updated) = thread["updated_at"].as_str() {
            let at = parse_time(updated).unwrap_or(0);
            if newest.as_ref().is_none_or(|(t, _)| at > *t) {
                newest = Some((at, updated.to_string()));
            }
        }
        if thread["subject"]["type"] != "PullRequest" {
            continue;
        }
        if let Some(pr) = pull_from_url(text(&thread["subject"]["url"])) {
            prs.push(pr);
        }
    }
    (prs, newest.map(|(_, text)| text))
}

/// `…/repos/{owner}/{repo}/pulls/{number}`.
pub fn pull_from_url(url: &str) -> Option<Notified> {
    let path = url.split("/repos/").nth(1)?;
    let mut parts = path.split('/');
    let owner = parts.next()?;
    let repo = parts.next()?;
    (parts.next()? == "pulls").then_some(())?;
    let number = parts.next()?.parse().ok()?;
    Some((owner.to_string(), repo.to_string(), number))
}

/// The `next` URL of a `Link` header.
pub fn next_link(header: &str) -> Option<String> {
    header.split(',').find_map(|part| {
        let (url, rel) = part.split_once(';')?;
        rel.contains("rel=\"next\"").then(|| {
            url.trim()
                .trim_start_matches('<')
                .trim_end_matches('>')
                .to_string()
        })
    })
}

// ------------------------------------------------------------------ search

/// The six searches of an owner. DESIGN.md, "API usage". `qualifier` is
/// `org:x`, `user:x` or `is:public`; `since` is the `YYYY-MM-DD` of D;
/// `window` the start of the owner's event window as `2026-11-12T14:30:00Z`
/// (the T of the closed PR searches); `team_requests` is the List of Review
/// requested to my team.
pub fn search_queries(
    qualifier: &str,
    since: &str,
    window: &str,
    team_requests: bool,
) -> [String; 6] {
    let requested = if team_requests {
        "review-requested:@me"
    } else {
        "user-review-requested:@me"
    };
    [
        format!("is:pr is:open involves:@me updated:>={since} {qualifier}"),
        format!("is:pr is:open reviewed-by:@me updated:>={since} {qualifier}"),
        format!("is:pr is:open author:@me {qualifier}"),
        format!("is:pr is:open {requested} {qualifier}"),
        format!("is:pr is:closed involves:@me updated:>={window} {qualifier}"),
        format!("is:pr is:closed reviewed-by:@me updated:>={window} {qualifier}"),
    ]
}

/// The two team mention searches of one team of an organization owner.
/// DESIGN.md, "API usage": `team:ORG/TEAM`, ORG the owner's login and TEAM
/// the team's slug, with the owner qualifier `org:ORG` like the other
/// searches of the owner; the open PRs from D (`since`) and the closed ones
/// from T (`window`). `team:` does not join teams with `OR`, so each team
/// has its own two searches. `org:` together with `team:` was checked
/// read-only with GraphQL `search(type: ISSUE)` on 2026-11-15: GitHub
/// accepts it and returned the same count as `team:` alone (2 and 2, for one
/// real team).
pub fn team_search_queries(org: &str, slug: &str, since: &str, window: &str) -> [String; 2] {
    [
        format!("is:pr is:open org:{org} team:{org}/{slug} updated:>={since}"),
        format!("is:pr is:closed org:{org} team:{org}/{slug} updated:>={window}"),
    ]
}

/// A search text [`team_search_queries`] makes.
pub fn is_team_query(query: &str) -> bool {
    team_of_query(query).is_some()
}

/// The `org/team` (lowercase) of a team mention search, whatever its time.
pub fn team_of_query(query: &str) -> Option<String> {
    if !(query.starts_with("is:pr is:open ") || query.starts_with("is:pr is:closed ")) {
        return None;
    }
    query
        .split_whitespace()
        .find_map(|w| w.strip_prefix("team:"))
        .map(str::to_lowercase)
}

/// The search is one of closed PRs (`is:closed`), whose window is T.
pub fn is_closed_query(query: &str) -> bool {
    query.starts_with("is:pr is:closed ")
}

/// The PRs of a search answer with their `updatedAt` and state. Public
/// leaves out registered owners. `events_fetched` is left false.
pub fn search_hits(connection: &Value, exclude_owners: &BTreeSet<String>) -> Vec<proto::SearchHit> {
    nodes(connection)
        .iter()
        .filter(|node| {
            let owner = text(&node["repository"]["owner"]["login"]).to_lowercase();
            !exclude_owners.contains(&owner)
        })
        .filter_map(|node| {
            Some(proto::SearchHit {
                id: node["id"].as_str()?.to_string(),
                updated_at: time(&node["updatedAt"]),
                open: node["state"] == "OPEN",
                events_fetched: false,
            })
        })
        .collect()
}
