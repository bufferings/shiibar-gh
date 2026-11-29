#!/usr/bin/env python3
"""Load made-up data into a new state directory, through a `dev-ingest`
build of shiibar-ghd. Nothing reaches GitHub (no SHIIBAR_GH_DEV_GITHUB_URL)
and the real Keychain is never read (a dev-ingest daemon has none). The
script refuses a state directory that is not empty, so it never touches a
real one.

Usage:
  make-data.py <shiibar-ghd built with --features dev-ingest> <empty dir> <set>
  make-data.py --notify <state dir of a running sandbox> <set>
  make-data.py --checks <state dir of a running sandbox>

The sets:

measure: the measurement data of docs/tasks/M7.md ("Speed of operation"),
for scripts/perf/measure.sh. One account `me` (id 1001, no token) with the
owner `org` and Public; 200 PRs that are not dismissed, 3 rows each (a
mention with a body long enough for 3 lines on a third of them), spread over
20 repositories so every All group (Group by Repository) folds into "+ N
more PRs"; Review and Mine with Inbox, Doing, Waiting and Done, and the
cards of one muted user. For the Filter the PRs have the four statuses
(open, draft, merged, closed), and a quarter of the cards are read (the rest
have unread rows). 30 more PRs are dismissed, for the Dismissed list by
repository; they are not among the 200. The avatars are PNG files in the
state directory, referenced by file:// URLs: the authors' and the rows'
actors' (every fourth row has no avatar URL, as a row saved before 0.7, and
one actor has a long login). Some cards have GitHub labels, a part of them
enough to wrap to a second line.

edge-cases: the cases the screens must handle, for checking them by hand in
scripts/sandbox-env.sh (and for the measurement mode's
SHIIBAR_GH_PERF_EDGESHOTS): about 200 cards over All, Review and Mine (each
with Inbox, Doing, Waiting, Done and cards to `Dismiss all` in Done),
dismissed cards of several repositories (the Dismissed list by repository),
the account `me` with the color None and a second account with the color
Blue (the dot before the name), many repositories, a muted repository and a
muted user, merged and closed cards (in Done when placed), drafts, read
cards and cards with unread rows (blue, and gray on the muted cards: what
the Filter sorts out), and rows with bodies of every length (unread
mentions of 1, 3, 6 and 12 and more lines, read rows, long single lines,
team mentions, cards with more than three rows), an own PR in the muted
repository, a PR of it taken out of Mute by itself (Unmute), and team
mentions on the muted user's cards. The rows show their actors' avatars,
some without one and some with a long login; the account's own merges,
closes and merge queue additions are read rows, a removal by the merge
queue an unread one, and approvals of your PRs carry no body. Cards carry
GitHub labels (none on most, one or a few on many, enough to wrap on some,
more than 20 with `+N` on one, colors close to white and to black, a
yellow, upper-case colors and one invalid color); Ready for review and
Converted to draft rows (some by the account itself, read); a dismissed
card with a long branch and a long login; the My review mark in its three
states (waiting for your review, a team's request included; approved;
changes requested), a card approved and asked again, My review rows of both
verdicts, and the second account without an avatar. Assigned rows: unread
ones by someone else, read ones the account made itself, one without an
actor, one on a muted card (gray) and one that brought a dismissed card
back. Auto-merge enabled rows (by someone else, by the account itself and
read, without an actor, one on a muted card), Auto-merge disabled rows (the
four `reason` values seen on GitHub and one without a reason) and a
Conflicts resolved row on an own PR. The Dismissed list holds open, draft,
merged and closed cards and muted ones (by user and by repository). A card
without rows (`No activity`), and one opened and updated so long ago by an
author with a long login that its line 4 has to shorten the login. Rows of
every kind a fetch or a status change makes, except Reaction, unread on
some cards and read on others (Comment on my PR, Reply in a thread I was
mentioned in, Reopened, Merged and Closed by someone else, Added to merge
queue by someone else, Changes requested, Checks failed, Checks passed,
Conflicts, Conflicts resolved, Mergeable, Auto-merge disabled). Three
owners with cards for Group by Owner: `org`, a second organization
`example-labs`, whose cards are hours and days old (the short relative
times `2h ago` and `3d ago`), and Public (`example-oss`). An own PR (#209,
checks passed) whose checks --checks flips.

Every row of edge-cases happened before the data is loaded, so the sandbox
app, launched after it, notifies none of them (DESIGN.md, "Notification
decisions": only events from the app's launch on); they are unread rows
only.

screenshots: a small, tidy data set for the README's pictures (see
screenshot_data.py).

edge-cases and screenshots are for the sandbox (scripts/sandbox-env.sh):
their accounts have a made-up token in a test Keychain file under the state
directory (`keychain.json`; the daemon then shows no token warning), a time
of the last update and an API usage, and Launch at login off, so the
sandbox app never registers a login item. The daemon that shows them must
be started with SHIIBAR_GH_DEV_KEYCHAIN set to that file.

--notify sends one new event of the set to the sandbox's running daemon, so
the app shows a notification banner.

--checks (edge-cases) is one status fetch of PR #209 against the sandbox's
running daemon: its checks turn failed when they were passed, and passed
otherwise. The first after the app's launch compares with the status saved
at load (before the launch), so its row is not notified; later ones compare
with a status seen after the launch and notify (DESIGN.md, "Notification
decisions").
"""

import json
import os
import socket
import struct
import subprocess
import sys
import time
import zlib

import screenshot_data
from avatars import avatar

ACCOUNT_ID = "1001"
ME = "me"
OWNER = "org"
REPOS = [f"repo-{i:02d}" for i in range(1, 21)]
USERS = [f"user{i:02d}" for i in range(1, 12)]
MUTED_USER = "example-bot"
# An actor whose login does not fit line 1 of a row: it is cut with "…".
LONG_USER = "a-contributor-with-a-really-long-login-name"
MERGE_QUEUE = "github-merge-queue"
# 200 for the measurement of docs/tasks/M7.md; SHIIBAR_GH_PERF_CARDS for a
# smaller run.
CARDS = int(os.environ.get("SHIIBAR_GH_PERF_CARDS", "200"))
# Dismissed PRs on top of them (the Dismissed list by repository).
DISMISSED = 30
MENTION_BODY = (
    "@me could you take a look at the migration plan before Friday? "
    "The second step rewrites the index of the events table and I am not sure "
    "whether we want to keep the old column around for one more release, "
    "because the CLI of 0.4 still reads it when it lists the rows of a PR. "
    "If we drop it now, the CLI needs a new release at the same time."
)


# GitHub labels, `(name, color)`: GitHub's own defaults, colors close to
# white and to black, a yellow, upper-case colors and long names.
LABEL_SET = [
    ("bug", "d73a4a"), ("documentation", "0075ca"), ("duplicate", "cfd3d7"),
    ("enhancement", "a2eeef"), ("good first issue", "7057ff"), ("help wanted", "008672"),
    ("invalid", "e4e669"), ("question", "d876e3"), ("wontfix", "ffffff"),
    ("needs triage", "FBCA04"), ("blocked", "000000"), ("security", "1B1F23"),
    ("area: cache and storage", "BFD4F2"), ("priority: high", "B60205"),
    ("size: XL", "fef2c0"), ("dependencies", "0366d6"),
    ("breaking change for the public command line interface", "5319e7"),
]


def labels_of(n, wrap):
    """The labels of PR `n`, by name: none on most, one to three on many,
    and, with `wrap`, enough long ones to wrap to a second line."""
    if wrap:
        picked = LABEL_SET[9:17]
    elif n % 3 == 0:
        picked = []
    else:
        picked = [LABEL_SET[(n * k) % len(LABEL_SET)] for k in range(1, 1 + n % 4)]
    unique = {name: color for name, color in picked}
    return [{"name": name, "color": unique[name]} for name in sorted(unique, key=str.lower)]


def png(path, rgb):
    """A 32x32 PNG of one color, written without third-party modules."""
    width = height = 32
    raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(data)


SETS = ("measure", "edge-cases", "screenshots")
# The made-up token of the sandbox sets: never a real one.
SANDBOX_TOKEN = "made-up-token-for-the-sandbox"


def keychain_file(state):
    """The test Keychain of the sandbox sets, under the state directory."""
    return os.path.join(state, "keychain.json")


class Daemon:
    def __init__(self, binary, state, now, keychain=None):
        env = dict(os.environ)
        env.pop("SHIIBAR_GH_DEV_KEYCHAIN", None)
        env.pop("SHIIBAR_GH_DEV_GITHUB_URL", None)
        if keychain:
            env["SHIIBAR_GH_DEV_KEYCHAIN"] = keychain
        env["SHIIBAR_GH_STATE_DIR"] = state
        env["SHIIBAR_GH_LOG"] = "error"
        env["SHIIBAR_GH_DEV_NOW"] = str(now)
        env["SHIIBAR_GH_DEV_TZ"] = "UTC"
        self.socket = os.path.join(state, "shiibar-ghd.sock")
        self.child = subprocess.Popen(
            [binary, "--foreground"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL
        )
        deadline = time.time() + 30
        while True:
            try:
                self.request({"cmd": "info"})
                return
            except OSError:
                if self.child.poll() is not None or time.time() > deadline:
                    raise SystemExit("the daemon did not start")
                time.sleep(0.05)

    def request(self, value):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(60)
            s.connect(self.socket)
            s.sendall((json.dumps(value) + "\n").encode())
            data = b""
            while not data.endswith(b"\n"):
                part = s.recv(65536)
                if not part:
                    break
                data += part
        return json.loads(data)

    def ok(self, value):
        answer = self.request(value)
        if answer.get("ok") is not True:
            raise SystemExit(f"{value.get('cmd')} failed: {answer}")
        return answer

    def stop(self):
        self.ok({"cmd": "shutdown"})
        self.child.wait(timeout=30)


SENTENCES = [
    "Could you take a look at the migration plan before Friday?",
    "The second step rewrites the index of the events table.",
    "I am not sure whether we want to keep the old column around for one more release,",
    "because the CLI of 0.4 still reads it when it lists the rows of a PR.",
    "If we drop it now, the CLI needs a new release at the same time.",
    "The retry path also needs a look: it waits a whole minute after a 502.",
    "Maybe we can split this change into the schema part and the reader part.",
    "I ran the benchmark again and the numbers are in the description.",
]


def body(lines):
    """A comment of about `lines` lines at the list's width (about 60
    characters a line), the longest ones in paragraphs."""
    words = " ".join(SENTENCES[i % len(SENTENCES)] for i in range(max(1, lines * 60 // 55)))
    text = words[: lines * 60]
    if lines >= 12:
        half = len(text) // 2
        text = text[:half] + "\n\n" + text[half:]
    return text


def edge_case_labels(n):
    """The labels of edge-cases PR `n`: more than 20 on PR 2 (with `+5`), every
    color of the set over the others, an invalid color on PR 4."""
    if n == 2:
        names = [(f"area-{i:02d}", LABEL_SET[i % len(LABEL_SET)][1]) for i in range(20)]
        return [{"name": name, "color": color} for name, color in names]
    if n == 4:
        return [{"name": "color not hexadecimal", "color": "not-a-color"}]
    return labels_of(n, n % 10 == 7)


# Assigned to the account besides every thirteenth PR: the muted user's PR
# 89 and the dismissed PR 173 (their Assigned rows).
ASSIGNED_ALSO = (89, 173)
# The edge-cases PRs dismissed alone in their repositories.
DISMISSED_ALONE = (164, 167, 170, 173)
# Dismissed besides: a closed PR (23) and a PR of the muted repository (17).
DISMISSED_ALSO = (17, 23)


def edge_cases(daemon, colors, start, token=None):
    """The edge-cases data (see the module's docstring)."""
    repos = [f"repo-{i:02d}" for i in range(1, 25)]
    muted_repo = "repo-24"
    prs, events, review, done, mine_done, mine_open, assigned, dismissed = [], [], [], [], [], [], [], []
    for n in range(1, 201):
        repo = repos[(n * 7) % len(repos)]
        # 41 is an own PR in the muted repository (repo-24).
        author = ME if n % 6 == 0 or n == 41 else MUTED_USER if n % 17 == 4 else USERS[n % len(USERS)]
        requested = author != ME and n % 3 == 1
        merged = n % 19 == 0
        closed = not merged and n % 23 == 0
        pr_id = f"PR_{n}"
        updated = start + 60 + n * 15
        prs.append({
            "id": pr_id, "owner": OWNER, "repo": repo, "number": n,
            "url": f"https://github.example/{OWNER}/{repo}/pull/{n}",
            "title": [f"Fix {repo} retries", f"Change {n}: update the {repo} handling of rows, events and the cache",
                      f"Add a setting for the {repo} sync interval"][n % 3],
            "author": author, "author_avatar_url": colors[author],
            "base": "main", "head": f"topic/change-{n}" if n % 5 else f"feature/a-much-longer-branch-name-for-change-{n}",
            "state": "merged" if merged else "closed" if closed else "open", "is_draft": n % 11 == 0,
            "review": ["approved", "review_required", "changes_requested", "none"][n % 4],
            "checks": ["passed", "in_progress", "failed", "none"][n % 4],
            "base_status": ["up_to_date", "behind", "conflicts", "none"][n % 4],
            "mergeable": False, "failed_check": None, "changes_requested_by": None,
            "updated_at": updated, "created_at": updated - 86_400 * (1 + n % 9),
            "is_private": False, "requested_me": requested, "assignees": [ME] if n % 13 == 0 or n in ASSIGNED_ALSO else [],
            # A team's request, waiting for your review like your own.
            "requested_team": author != ME and not requested and n % 10 == 5,
            "labels": edge_case_labels(n), "labels_more": 5 if n == 2 else 0,
            "links": {
                "review": f"https://github.example/{OWNER}/{repo}/pull/{n}/files",
                "checks": f"https://github.example/{OWNER}/{repo}/pull/{n}/checks",
                "base": f"https://github.example/{OWNER}/{repo}/pull/{n}",
            },
        })
        actor = USERS[(n + 3) % len(USERS)]
        lines = [1, 3, 6, 12, 16][n % 5]
        kinds = []
        if requested:
            kinds.append(("review_requested", f"{actor} requested your review"))
        if n % 4 == 0:
            kinds.append(("mentioned", body(lines)))
        if n % 9 == 2 or author == MUTED_USER:
            # Team mentions, on the muted user's cards too.
            kinds.append(("team_mentioned", "@org/platform " + body(3)))
        if n % 10 == 5:
            kinds.append(("team_review_requested", "for the platform team"))
        kinds.append(("comment_other", "A single long line: " + " ".join(SENTENCES)))
        kinds.append(("reply", body(2)))
        if n % 3 == 0:
            # More than three rows: "+ N more".
            kinds += [("comment_other", f"Follow-up {k}: " + SENTENCES[k % len(SENTENCES)]) for k in range(1, 4)]
        if author == ME and n % 4 == 0:
            # An approval of your PR: the approver on line 1, no body.
            kinds.append(("approved", None))
        rows = [(kind, text, LONG_USER if n % 8 == 1 and j == 0 else actor) for j, (kind, text) in enumerate(kinds)]
        if author == ME and (merged or closed):
            # Your own merge or close, after your addition to the merge queue:
            # read rows, without a notification.
            rows = [("merged" if merged else "closed", None, ME), ("merge_queue_added", None, ME)] + rows
        elif author == ME and n % 12 == 6:
            # The queue removed your PR: an unread row by the queue.
            rows = [("merge_queue_removed", f"Checks failed · added by {ME}", MERGE_QUEUE), ("merge_queue_added", None, ME)] + rows
        if n % 7 == 3 and not (merged or closed):
            # The draft ended (unread), after it was made a draft; on your
            # own PR both are yours (read rows).
            who = ME if author == ME else actor
            rows = [("ready_for_review", None, who), ("converted_to_draft", None, who)] + rows
        elif n % 11 == 0:
            # Made a draft again.
            rows = [("converted_to_draft", None, ME if author == ME else actor)] + rows
        # Your newest verdict (the My review mark) and the row of that review:
        # approved or changes requested, and approved then asked again (the
        # mark waits for your review again, the row stays).
        verdict = None
        if author != ME and not (merged or closed):
            if n % 5 == 2:
                verdict = "approved"
            elif n % 5 == 4 and not requested:
                verdict = "changes_requested"
        if verdict:
            rows.append((f"my_review_{verdict}", None, ME))
            prs[-1]["my_review"] = verdict
            prs[-1]["my_review_at"] = updated - (len(rows) - 1) * 30
        for j, (kind, text, who) in enumerate(rows):
            events.append({
                "id": f"E_{n}_{j}", "pr_id": pr_id, "kind": kind, "occurred_at": updated - j * 30,
                "url": f"https://github.example/{OWNER}/{repo}/pull/{n}#e{j}",
                "actor": who, "text": text, "comment_id": None,
                # Every fourth row without an avatar, as a row saved before 0.7.
                "actor_avatar_url": None if (n + j) % 4 == 3 else colors.get(who),
            })
        key = f"{OWNER}/{repo}#{n}"
        if requested:
            review.append(key)
        if (merged or closed) and author == ME:
            mine_done.append(key)
        elif (merged or closed) and requested:
            done.append(key)
        elif author == ME:
            mine_open.append(key)
        elif n % 13 == 0 and not requested:
            assigned.append(key)
        # The Dismissed list: five PRs in each of three repositories (n and
        # n + 24 share one) and a few alone. Only PRs nobody asked you to
        # review: n % 3 is 0 or 2. PR 173, alone too, comes back through its
        # Assigned row (see below), so three stay alone.
        if not requested and author != ME and (n % 24 in (9, 11, 14) and n <= 120 or n in DISMISSED_ALONE
                                               or n in DISMISSED_ALSO):
            dismissed.append(key)

    # A dismissed card whose branches and author do not fit its third line.
    long_one = prs[8]
    assert f"{OWNER}/{long_one['repo']}#9" in dismissed
    long_one.update({
        "author": LONG_USER, "author_avatar_url": colors[LONG_USER],
        "base": "release/2027-spring-maintenance-branch",
        "head": f"{LONG_USER}/rework-the-retry-path-of-the-status-fetch",
    })

    # Your merged and closed PRs were seen open first, so their merge or
    # close makes a row.
    finished_own = [dict(p, state="open") for p in prs if p["author"] == ME and p["state"] != "open"]
    daemon.ok({"cmd": "dev_ingest", "account": ME, "ingest": {"prs": finished_own, "events": []}})
    for i in range(0, len(prs), 40):
        ids = {p["id"] for p in prs[i:i + 40]}
        daemon.ok({"cmd": "dev_ingest", "account": ME, "ingest": {
            "prs": prs[i:i + 40], "events": [e for e in events if e["pr_id"] in ids],
        }})
    for index, pr in enumerate(review):
        if pr in done:
            continue
        section = ["doing", "inbox", "waiting", "inbox"][index % 4]
        if section != "inbox":
            daemon.ok({"cmd": "place", "account": ME, "pr": pr, "tab": "review", "section": section})
    for pr in done:
        daemon.ok({"cmd": "place", "account": ME, "pr": pr, "tab": "review", "section": "done"})
    for pr in mine_done:
        daemon.ok({"cmd": "place", "account": ME, "pr": pr, "tab": "mine", "section": "done"})
    # Mine: your own open PRs came to Inbox; spread them over the sections
    # (an open one in Done too), and add assigned PRs (`Add to Mine`).
    for index, pr in enumerate(mine_open):
        section = ["doing", "inbox", "waiting", "inbox", "done", "inbox"][index % 6]
        if section != "inbox":
            daemon.ok({"cmd": "place", "account": ME, "pr": pr, "tab": "mine", "section": section})
    for pr in assigned:
        daemon.ok({"cmd": "place", "account": ME, "pr": pr, "tab": "mine", "section": "inbox"})
    for pr in dismissed:
        daemon.ok({"cmd": "dismiss", "account": ME, "pr": pr})
    # `me` without a color (no dot before its name), a second account with
    # Blue (the dot).
    daemon.ok({"cmd": "account_color", "account": ME, "color": "none"})
    daemon.ok({"cmd": "dev_account_add", "id": "1002", "login": "me-two", **({"token": token} if token else {})})
    daemon.ok({"cmd": "dev_owner_add", "account": "me-two", "owner": "public", "kind": "public"})
    daemon.ok({"cmd": "account_color", "account": "me-two", "color": "blue"})
    daemon.ok({"cmd": "mute", "account": ME, "kind": "user", "name": MUTED_USER})
    daemon.ok({"cmd": "mute", "account": ME, "kind": "repo", "name": f"{OWNER}/{muted_repo}"})
    # A PR of the muted repository taken out of Mute by itself (its own
    # setting becomes Unmute).
    daemon.ok({"cmd": "unmute", "account": ME, "kind": "pr", "name": f"{OWNER}/{muted_repo}#65"})
    # Read rows: every other card's first two rows, and every row of every
    # fifth card (read cards for the Filter's `Unread only`).
    cards = daemon.ok({"cmd": "list", "account": ME})["cards"]
    read = [row["id"] for index, card in enumerate(cards) if index % 2 == 0 or index % 5 == 1
            for row in (card["rows"] if index % 5 == 1 else card["rows"][:2])]
    for i in range(0, len(read), 200):
        daemon.ok({"cmd": "read", "row_ids": read[i:i + 200]})
    # Assigned rows, after the read rows so the unread ones stay unread:
    # by someone else (unread), by the account itself (read), without an
    # actor, on a muted card (the muted user's PR 89, gray), and on the
    # dismissed PR 173, which it brings back. None is on the account's own
    # PRs, which make no Assigned row.
    assignments = [(13, USERS[2]), (52, USERS[5]), (104, LONG_USER), (26, ME), (117, ME), (39, None),
                   (89, USERS[7]), (173, USERS[4])]
    by_number = {p["number"]: p for p in prs}
    rows = []
    for k, (n, who) in enumerate(assignments):
        pr = by_number[n]
        assert pr["author"] != ME and pr["assignees"] == [ME], n
        rows.append({
            "id": f"AS_{n}", "pr_id": pr["id"], "kind": "assigned", "occurred_at": start + 3300 + k * 10,
            "url": pr["url"], "actor": who, "text": None, "comment_id": None,
            "actor_avatar_url": colors.get(who) if who else None,
        })
    daemon.ok({"cmd": "dev_ingest", "account": ME, "ingest": {"prs": [], "events": rows}})
    edge_case_rows_of_0_11(daemon, colors, start, by_number)
    edge_case_device_check_rows(daemon, colors, start)


def plain_pr(n, author, avatar_url, updated, owner=OWNER, repo=None, **fields):
    """An open PR of `author` with passing checks and nothing else, for the
    cards added after the first 200; `fields` changes any field."""
    repo = repo or REPOS[n % len(REPOS)]
    base = f"https://github.example/{owner}/{repo}/pull/{n}"
    pr = {
        "id": f"PR_{n}", "owner": owner, "repo": repo, "number": n, "url": base,
        "title": f"Change {n}: {fields.pop('title')}",
        "author": author, "author_avatar_url": avatar_url,
        "base": "main", "head": f"topic/change-{n}", "state": "open", "is_draft": False,
        "review": "review_required", "checks": "passed", "base_status": "up_to_date",
        "mergeable": False, "failed_check": None, "changes_requested_by": None,
        "updated_at": updated, "created_at": updated - 86_400 * 2, "is_private": False,
        "requested_me": False, "assignees": [], "labels": [],
        "links": {"review": f"{base}/files", "checks": f"{base}/checks", "base": base},
    }
    pr.update(fields)
    return pr


def event_row(pr, row_id, kind, occurred_at, who, colors, text=None):
    """One event of `pr` for `dev_ingest`."""
    return {
        "id": row_id, "pr_id": pr["id"], "kind": kind, "occurred_at": occurred_at, "url": pr["url"],
        "actor": who, "text": text, "comment_id": None,
        "actor_avatar_url": colors.get(who) if who else None,
    }


# The second organization of edge-cases, with cards hours and days old.
SECOND_ORG = "example-labs"
# An owner `me` has not registered: its PRs belong to Public.
PUBLIC_OWNER = "example-oss"
# The own PR whose checks --checks flips, and its repository.
CHECKS_PR = 209


def edge_case_second_org(daemon, start):
    """`example-labs`, added three days before `start`: an owner keeps only
    the events after it was added, and its cards carry older ones."""
    daemon.ok({"cmd": "dev_clock_set", "now": start - 86_400 * 3, "tz": "UTC"})
    daemon.ok({"cmd": "dev_owner_add", "account": ME, "owner": SECOND_ORG, "kind": "org", "github_id": 101})
    daemon.ok({"cmd": "dev_clock_set", "now": start, "tz": "UTC"})


def checks_pr(avatar_url, updated, created, checks):
    """PR #209 (see --checks): the same fields at load and on every flip."""
    return plain_pr(CHECKS_PR, ME, avatar_url, updated, created_at=created, checks=checks,
                    title="a PR whose checks the sandbox flips")


def edge_case_device_check_rows(daemon, colors, start):
    """Rows of the kinds the rest of edge-cases leaves out or keeps only
    unread or only read, each unread on one card and read on another, and
    the cards of `example-labs` and Public (see the module's docstring)."""
    def ingest(prs, events=()):
        daemon.ok({"cmd": "dev_ingest", "account": ME, "ingest": {"prs": prs, "events": list(events)}})

    # Before the load (start + 3600), so none is after the app's launch.
    def at(n, k=0):
        return start + 3450 + (n - 209) * 8 + k * 2

    def pr(n, author, **fields):
        return plain_pr(n, author, colors.get(author), at(n, 4), **fields)

    def row(p, k, kind, who, text=None):
        return event_row(p, f"E_{p['number']}_{kind}_{k}", kind, at(p["number"], k), who, colors, text)

    # PR #209: checks passed, with one comment so its card has a row.
    flip = checks_pr(colors[ME], at(CHECKS_PR, 4), at(CHECKS_PR, 4) - 86_400 * 2, "passed")
    ingest([flip], [row(flip, 0, "comment", USERS[1], "Can you check the failing test on macOS?")])

    # Status changes on own PRs: the first status, then the second (the
    # daemon's clock is `start`, the time of their rows). 210, 212, 214
    # stay unread; 211, 213, 215 are read below.
    changes = [
        (210, "split the retry budget per host", {"checks": "in_progress"}, {"checks": "failed", "failed_check": "test (macos-latest)"}),
        (211, "cache the team lookups", {"checks": "failed"}, {"checks": "passed"}),
        (212, "move the parser into its own crate", {}, {"base_status": "conflicts"}),
        (213, "rename the settings keys", {"base_status": "conflicts"}, {"base_status": "behind"}),
        (214, "drop the old export format", {}, {"review": "changes_requested", "changes_requested_by": USERS[4]}),
        (215, "speed up the first fetch", {"review": "approved"}, {"review": "approved", "mergeable": True}),
    ]
    for n, title, first, second in changes:
        p = pr(n, ME, title=title, **first)
        ingest([p])
        ingest([dict(p, **second, updated_at=p["updated_at"] + 1)])

    # Comment on my PR and Reopened on an own PR; Reply in a thread I was
    # mentioned in, Added to merge queue and Merged by someone else on a PR
    # you were asked to review; Closed by someone else on another.
    own = pr(216, ME, title="keep the window position per account")
    asked = pr(217, USERS[6], title="handle the rate limit headers", requested_me=True)
    other = pr(218, USERS[7], title="remove the legacy token path")
    ingest([own, asked, other], [
        row(own, 0, "comment", USERS[2], "Nice, this fixes the jump after a restart."),
        row(own, 1, "comment", USERS[3], "One nit: the key name has a typo."),
        row(own, 2, "reopened", USERS[3]),
        row(asked, 0, "review_requested", USERS[5], f"{USERS[5]} requested your review"),
        row(asked, 1, "reply_mentioned", USERS[8], "Agreed with @me, the header is optional."),
        row(asked, 2, "reply_mentioned", USERS[9], "Then we keep the fallback."),
        row(other, 0, "comment_other", USERS[0], "Is anything still reading the legacy token?"),
    ])
    ingest([dict(asked, state="merged", updated_at=asked["updated_at"] + 1),
            dict(other, state="closed", updated_at=other["updated_at"] + 1)], [
        row(asked, 3, "merge_queue_added", USERS[6]),
        row(asked, 4, "merged", MERGE_QUEUE),
        row(other, 3, "closed", USERS[7]),
    ])
    # An Auto-merge disabled row and a Conflicts resolved row to read below,
    # beside the unread ones of edge_case_rows_of_0_11.
    auto = pr(219, USERS[1], title="tighten the label colors")
    ingest([auto], [row(auto, 0, "auto_merge_enabled", USERS[1]),
                    row(auto, 1, "auto_merge_disabled", USERS[1], "Base branch was changed")])

    # Hours and days old, in `example-labs` (added three days before
    # `start`): `2h ago`, `1d ago` and `2d ago` on rows and lines 4.
    hour = 3600
    labs = [
        plain_pr(301, USERS[2], colors[USERS[2]], start - 2 * hour, owner=SECOND_ORG, repo="api-server",
                 title="add pagination to the events endpoint", requested_me=True),
        plain_pr(302, USERS[3], colors[USERS[3]], start - 5 * hour, owner=SECOND_ORG, repo="web-client",
                 title="show the owner in the header", is_draft=True),
        plain_pr(303, ME, colors[ME], start - 26 * hour, owner=SECOND_ORG, repo="api-server",
                 title="log the request ids", review="approved"),
        plain_pr(304, USERS[5], colors[USERS[5]], start - 50 * hour, owner=SECOND_ORG, repo="web-client",
                 title="replace the date picker", state="merged", requested_me=True),
    ]
    ingest(labs, [
        event_row(labs[0], "E_301_0", "review_requested", start - 2 * hour - 60, USERS[2], colors,
                  f"{USERS[2]} requested your review"),
        event_row(labs[1], "E_302_0", "mentioned", start - 5 * hour - 60, USERS[3], colors,
                  "@me does the header need the avatar too?"),
        event_row(labs[2], "E_303_0", "approved", start - 26 * hour - 60, USERS[4], colors),
        event_row(labs[3], "E_304_0", "review_requested", start - 51 * hour, USERS[5], colors,
                  f"{USERS[5]} requested your review"),
        event_row(labs[3], "E_304_1", "merged", start - 50 * hour, USERS[5], colors),
    ])
    # Public: PRs of an owner `me` has not registered.
    public = [
        plain_pr(311, USERS[8], colors[USERS[8]], at(220, 4), owner=PUBLIC_OWNER, repo="toolkit",
                 title="support the new config file"),
        plain_pr(312, USERS[9], colors[USERS[9]], at(221, 4), owner=PUBLIC_OWNER, repo="toolkit",
                 title="drop the old build script", state="closed"),
        plain_pr(313, ME, colors[ME], at(222, 4), owner=PUBLIC_OWNER, repo="docs-site",
                 title="fix the broken links in the guide"),
    ]
    ingest(public, [
        event_row(public[0], "E_311_0", "mentioned", at(220), USERS[8], colors, "@me is the YAML form enough?"),
        event_row(public[1], "E_312_0", "team_mentioned", at(221), USERS[9], colors, "@org/platform heads up"),
        event_row(public[1], "E_312_1", "closed", at(221, 1), USERS[9], colors),
        event_row(public[2], "E_313_0", "comment", at(222), USERS[0], colors, "Thanks, the anchors work now."),
    ])

    # Read: the second of each pair above, by card or by row.
    cards = daemon.ok({"cmd": "list", "account": ME})["cards"]
    read_cards = {211, 213, 215, 302, 312}
    read_rows = {"E_216_comment_1", "E_217_reply_mentioned_2", "E_219_auto_merge_disabled_1", "E_301_0"}
    read = [r["id"] for c in cards for r in c["rows"]
            if int(c["pr"].rsplit("#", 1)[1]) in read_cards or r["id"].split(":", 1)[1] in read_rows]
    daemon.ok({"cmd": "read", "row_ids": read})


def edge_case_rows_of_0_11(daemon, colors, start, by_number):
    """The rows and cards 0.11 adds to edge-cases: Auto-merge enabled and
    Auto-merge disabled rows, a Conflicts resolved row, a card without rows
    and a card whose line 4 is too long for its author's login."""
    # Every row before the load (start + 3600), so none is after the
    # sandbox app's launch.
    def at(n):
        return start + 3400 + (n - 200) * 20

    def new_pr(n, author, **fields):
        return plain_pr(n, author, colors.get(author), at(n) + 15, **fields)

    def row(pr, k, kind, who, text=None):
        return event_row(pr, f"E_{pr['number']}_{kind}_{k}", kind, at(pr["number"]) + k * 5, who, colors, text)

    def ingest(prs, events=()):
        daemon.ok({"cmd": "dev_ingest", "account": ME, "ingest": {"prs": prs, "events": list(events)}})

    # Conflicts resolved: an own PR in conflict with its base, then not.
    own = new_pr(201, ME, title="rebase the cache layer on main", base_status="conflicts")
    ingest([own])
    ingest([dict(own, base_status="up_to_date", updated_at=own["updated_at"] + 60)])

    # Auto-merge enabled and disabled, on someone else's PRs and the
    # account's own; the disabled rows carry the reasons seen on GitHub.
    theirs = new_pr(202, USERS[1], title="bump the parser to the next minor")
    mine = new_pr(203, ME, title="split the fetch into smaller requests")
    closed = new_pr(204, USERS[2], title="retire the old export command")
    draft = new_pr(205, USERS[3], title="move the settings to the new table")
    bare = new_pr(206, USERS[4], title="tidy the sandbox scripts")
    ingest([theirs, mine, closed, draft, bare], [
        row(theirs, 0, "auto_merge_enabled", USERS[5]),
        row(theirs, 1, "auto_merge_disabled", USERS[5], "Manually disabled by user"),
        row(mine, 0, "auto_merge_enabled", ME),
        row(mine, 1, "auto_merge_disabled", LONG_USER,
            "Head branch was pushed to by a user without write access"),
        row(draft, 0, "auto_merge_enabled", USERS[6]),
        row(bare, 0, "auto_merge_enabled", None),
        row(bare, 1, "auto_merge_disabled", None),
    ])
    # Closed, and made a draft: each with the disabling it caused.
    ingest([dict(closed, state="closed"), dict(draft, is_draft=True)], [
        row(closed, 0, "closed", "example-renovate"),
        row(closed, 1, "auto_merge_disabled", "example-renovate", "Pull request was closed"),
        row(draft, 1, "converted_to_draft", USERS[3]),
        row(draft, 2, "auto_merge_disabled", USERS[3], "Pull request was converted to draft"),
    ])
    # On a muted card (the muted user's PR 89): gray.
    muted = by_number[89]
    ingest([], [row(muted, 0, "auto_merge_enabled", USERS[8])])

    # A card without rows: `No activity`.
    quiet = new_pr(207, USERS[9], title="document the release steps")
    ingest([quiet])
    # Opened and updated long ago by an author with a long login: line 4
    # shortens the login first.
    old = new_pr(208, LONG_USER, title="keep the old cache format readable",
                 created_at=start - 86_400 * 999, updated_at=start - 86_400 * 400)
    ingest([old])


def sandbox_ready(daemon, logins, now):
    """What the sandbox sets add to their accounts: a time of the last
    update and an API usage (no fetch ever runs in the sandbox), and Launch
    at login off."""
    for index, login in enumerate(logins):
        daemon.ok({"cmd": "dev_account_fetched", "account": login, "at": now - 90 - index * 30,
                   "graphql": {"used": 312 + index * 40, "limit": 5000, "reset_at": now + 2400},
                   "rest": {"used": 48 + index * 9, "limit": 5000, "reset_at": now + 2400}})
    daemon.ok({"cmd": "config_set", "key": "launch_at_login", "value": False})


def send(state, value):
    """One request to the running daemon of `state`."""
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(30)
        s.connect(os.path.join(state, "shiibar-ghd.sock"))
        s.sendall((json.dumps(value) + "\n").encode())
        answer = json.loads(s.makefile().readline())
    if answer.get("ok") is not True:
        raise SystemExit(f"{value.get('cmd')} failed: {answer}")
    return answer


def notify_edge_cases(state):
    """A new mention on a new PR of `me`: one notification."""
    now = int(time.time())
    n = 900 + now % 1000
    pr = {
        "id": f"PR_N{now}", "owner": OWNER, "repo": "repo-01", "number": n,
        "url": f"https://github.example/{OWNER}/repo-01/pull/{n}", "title": f"Change {n}: a new PR for a notification",
        "author": USERS[0], "author_avatar_url": None, "base": "main", "head": f"topic/change-{n}",
        "state": "open", "is_draft": False, "review": "review_required", "checks": "passed",
        "base_status": "up_to_date", "mergeable": False, "failed_check": None, "changes_requested_by": None,
        "updated_at": now, "created_at": now - 600, "is_private": False, "requested_me": False, "assignees": [],
        "labels": [], "links": {"review": "https://github.example/r", "checks": "https://github.example/c",
                                "base": "https://github.example/b"},
    }
    event = {"id": f"E_N{now}", "pr_id": pr["id"], "kind": "mentioned", "occurred_at": now, "url": pr["url"],
             "actor": USERS[0], "text": "@me " + SENTENCES[0], "comment_id": None, "actor_avatar_url": None}
    send(state, {"cmd": "dev_ingest", "account": ME, "ingest": {"prs": [pr], "events": [event]}})


def flip_checks(state):
    """One status fetch of PR #209: failed when its checks were passed,
    passed otherwise (see --checks). Prints the change."""
    cards = send(state, {"cmd": "list", "account": ME})["cards"]
    card = next((c for c in cards if c["pr"] == f"{OWNER}/{REPOS[CHECKS_PR % len(REPOS)]}#{CHECKS_PR}"), None)
    if card is None:
        raise SystemExit(f"PR #{CHECKS_PR} is not in the list of {ME}")
    checks = "failed" if card["checks"] == "passed" else "passed"
    avatar_url = "file://" + os.path.join(state, "avatars", ME + ".png")
    pr = checks_pr(avatar_url, int(time.time()), card["created_at"], checks)
    if checks == "failed":
        pr["failed_check"] = "test (macos-latest)"
    send(state, {"cmd": "dev_ingest", "account": ME, "ingest": {"prs": [pr], "events": []}})
    print(f"{card['pr']}: checks {card['checks']} -> {checks}")


def main():
    argv = sys.argv[1:]
    if len(argv) == 2 and argv[0] == "--checks":
        flip_checks(argv[1])
        return
    if len(argv) == 3 and argv[0] == "--notify" and argv[2] in SETS[1:]:
        if argv[2] == "screenshots":
            send(argv[1], screenshot_data.notification(argv[1]))
        else:
            notify_edge_cases(argv[1])
        return
    if len(argv) != 3 or argv[2] not in SETS:
        raise SystemExit(__doc__)
    binary, state, data_set = argv[0], os.path.abspath(argv[1]), argv[2]
    os.makedirs(state, mode=0o700, exist_ok=True)
    if os.listdir(state):
        raise SystemExit(f"{state} is not empty; give a new empty directory")

    if data_set == "screenshots":
        now = int(time.time())
        # The daemon's clock starts before the oldest event: an owner takes
        # only the events after it was added.
        daemon = Daemon(binary, state, now - screenshot_data.SPAN, keychain_file(state))
        try:
            logins = screenshot_data.load(daemon, state, now, SANDBOX_TOKEN)
            sandbox_ready(daemon, logins, now)
        finally:
            daemon.stop()
        print(json.dumps({"state_dir": state, "set": data_set}))
        return
    sandbox = data_set == "edge-cases"

    avatars = os.path.join(state, "avatars")
    os.makedirs(avatars)
    colors = {}
    for i, user in enumerate(USERS + [MUTED_USER, ME, LONG_USER, MERGE_QUEUE]):
        path = os.path.join(avatars, user + ".png")
        rgb = ((i * 47) % 256, (i * 91 + 60) % 256, (i * 23 + 120) % 256)
        # The measurement keeps its plain squares, so its runs stay
        # comparable; the sandbox's look like avatars.
        if sandbox:
            avatar(path, rgb, i + 1)
        else:
            png(path, rgb)
        colors[user] = "file://" + path

    # The rows happen in the hour before the data is loaded; the daemon that
    # loads them runs at the start of that hour.
    start = int(time.time()) - 3600
    daemon = Daemon(binary, state, start, keychain_file(state) if sandbox else None)
    # `me` with its own avatar (the My review mark); `me-two` of the
    # edge-cases without one.
    token = {"token": SANDBOX_TOKEN} if sandbox else {}
    daemon.ok({"cmd": "dev_account_add", "id": ACCOUNT_ID, "login": ME, "avatar_url": colors[ME], **token})
    daemon.ok({"cmd": "dev_owner_add", "account": ME, "owner": OWNER, "kind": "org", "github_id": 100})
    daemon.ok({"cmd": "dev_owner_add", "account": ME, "owner": "public", "kind": "public"})

    if sandbox:
        edge_case_second_org(daemon, start)
        edge_cases(daemon, colors, start, token=SANDBOX_TOKEN)
        sandbox_ready(daemon, [ME, "me-two"], int(time.time()))
        cards = daemon.ok({"cmd": "list", "account": ME})["cards"]
        daemon.stop()
        shown = [c for c in cards if c.get("dismissed_at") is None]
        print(json.dumps({"state_dir": state, "cards": len(shown), "rows": sum(len(c["rows"]) for c in shown)}, sort_keys=True))
        return

    prs, events, review, muted, own = [], [], [], [], []
    for n in range(1, CARDS + DISMISSED + 1):
        repo = REPOS[(n - 1) % len(REPOS)]
        if n % 7 == 0:
            author = ME
        elif n % 10 == 3:
            author = MUTED_USER
        else:
            author = USERS[n % len(USERS)]
        requested = author != ME and n % 3 == 1
        pr_id = f"PR_{n}"
        updated = start + 60 + n * 10
        prs.append({
            "id": pr_id, "owner": OWNER, "repo": repo, "number": n,
            "url": f"https://github.example/{OWNER}/{repo}/pull/{n}",
            "title": f"Change {n}: update the {repo} handling of rows, events and the cache",
            "author": author, "author_avatar_url": colors[author],
            "base": "main", "head": f"topic/change-{n}",
            # The four statuses for the Filter: merged and closed ones too.
            "state": "merged" if n % 17 == 0 else "closed" if n % 29 == 0 else "open", "is_draft": n % 11 == 0,
            "review": ["approved", "review_required", "changes_requested", "none"][n % 4],
            "checks": ["passed", "in_progress", "failed", "none"][n % 4],
            "base_status": ["up_to_date", "behind", "conflicts", "none"][n % 4],
            "mergeable": False, "failed_check": None, "changes_requested_by": None,
            "updated_at": updated, "created_at": updated - 86_400 * (1 + n % 9),
            "is_private": False, "requested_me": requested, "assignees": [ME] if n % 13 == 0 else [],
            # Labels on some cards, wrapping to a second line on a part.
            "labels": labels_of(n, n % 10 == 5),
            "links": {
                "review": f"https://github.example/{OWNER}/{repo}/pull/{n}/files",
                "checks": f"https://github.example/{OWNER}/{repo}/pull/{n}/checks",
                "base": f"https://github.example/{OWNER}/{repo}/pull/{n}",
            },
        })
        actor = USERS[(n + 3) % len(USERS)]
        first = (
            ("review_requested", f"{actor} requested your review")
            if requested
            else ("mentioned", MENTION_BODY) if n % 3 == 0 else ("comment_other", f"Looks good to me after the rename in {repo}.")
        )
        kinds = [first, ("comment_other", f"Rebased on main; the failing check in {repo} is unrelated."),
                 ("reply", "Agreed, let us keep the old column for one more release.")]
        if prs[-1]["state"] != "open":
            # The daemon keeps no `comment_other` row on a merged or closed
            # PR: replies instead, so every card still has 3 rows.
            kinds = [("reply", text) if kind == "comment_other" else (kind, text) for kind, text in kinds]
            if requested or author == ME:
                # No reply after the merge or close (requests, or reopens of
                # your own PR), so the card in Done has `Dismissed in N days`
                # (DESIGN.md, "Dismiss"; the consistency scene of a Done card
                # moved to an empty Waiting).
                kinds = [first] * 3 if requested else [("reopened", f"{actor} reopened it")] * 3
        for j, (kind, text) in enumerate(kinds):
            who = LONG_USER if n % 8 == 1 and j == 0 else actor
            events.append({
                "id": f"E_{n}_{j}", "pr_id": pr_id, "kind": kind, "occurred_at": updated - j * 5,
                "url": f"https://github.example/{OWNER}/{repo}/pull/{n}#e{j}",
                "actor": who, "text": text, "comment_id": None,
                # Every fourth row without an avatar, as a row saved before 0.7.
                "actor_avatar_url": None if (n + j) % 4 == 3 else colors[who],
            })
        if requested:
            review.append(f"{OWNER}/{repo}#{n}")
        if author == ME and n <= CARDS and prs[-1]["state"] == "open":
            own.append(f"{OWNER}/{repo}#{n}")
        if author == MUTED_USER:
            muted.append(n)

    # In batches, so no single request is large.
    for i in range(0, len(prs), 50):
        ids = {p["id"] for p in prs[i:i + 50]}
        daemon.ok({"cmd": "dev_ingest", "account": ME, "ingest": {
            "prs": prs[i:i + 50], "events": [e for e in events if e["pr_id"] in ids],
        }})

    # Review: the requested PRs went to Inbox; spread some over the other
    # sections. Mine likewise: your own PRs came to its Inbox.
    for index, pr in enumerate(review):
        section = ["doing", "inbox", "waiting", "inbox", "done"][index % 5]
        if section != "inbox":
            daemon.ok({"cmd": "place", "account": ME, "pr": pr, "tab": "review", "section": section})
    for index, pr in enumerate(own):
        section = ["doing", "inbox", "waiting", "inbox", "done"][index % 5]
        if section != "inbox":
            daemon.ok({"cmd": "place", "account": ME, "pr": pr, "tab": "mine", "section": section})
    daemon.ok({"cmd": "mute", "account": ME, "kind": "user", "name": MUTED_USER})
    # The PRs past the 200: dismissed (the Dismissed list).
    for p in prs[CARDS:]:
        daemon.ok({"cmd": "dismiss", "account": ME, "pr": f"{OWNER}/{p['repo']}#{p['number']}"})
    # A quarter of the cards read (for the Filter's `Unread only`).
    cards = daemon.ok({"cmd": "list", "account": ME})["cards"]
    read = [row["id"] for index, card in enumerate(cards) if index % 4 == 0 for row in card["rows"]]
    for i in range(0, len(read), 200):
        daemon.ok({"cmd": "read", "row_ids": read[i:i + 200]})

    cards = daemon.ok({"cmd": "list", "account": ME})["cards"]
    daemon.stop()
    shown = [c for c in cards if c.get("dismissed_at") is None]
    rows = sum(len(c["rows"]) for c in shown)
    placed = {}
    for c in shown:
        p = c.get("placement")
        key = f"{p['tab']}/{p['section']}" if p else "none"
        placed[key] = placed.get(key, 0) + 1
    print(json.dumps({
        "state_dir": state, "cards": len(shown), "rows": rows, "muted_cards": len([c for c in shown if c["muted"]]),
        "placements": placed,
    }, indent=1, sort_keys=True))


if __name__ == "__main__":
    main()
