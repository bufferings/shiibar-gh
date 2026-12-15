//! shiibar-gh: command line client of the daemon. Every command is one request
//! over the socket. DESIGN.md, sections "CLI (AI integration)" and "CLI exit
//! codes".

use shiibar_gh_client::{ClientError, Subscription, request, request_json, socket_path_from_env};
use shiibar_gh_proto::{
    AccountResponse, AccountsResponse, AckResponse, ActivityResponse, At, Card, ConfigResponse,
    DismissedFilter, EventKind, EventsResponse, InfoResponse, ListResponse, MuteKind,
    MutesResponse, MyReview, OpenResponse, OwnerLookupResponse, PlaceTab, PrFilter, PrMute,
    RefreshResponse, RemovedResponse, Request, Row, Section, StatusResponse, SubscribeEvent, Tab,
    TestResult, TokenTestResponse, Warning,
};
use std::collections::{BTreeMap, BTreeSet};
use std::io::{BufRead, IsTerminal, Write};
use std::path::Path;
use std::process::ExitCode;

const OK: u8 = 0;
const ERROR: u8 = 1;
const NOT_FOUND: u8 = 2;

/// `(command words, arguments, what it does)`.
const COMMANDS: [(&str, &str, &str); 35] = [
    (
        "list",
        "[--account <a>] [--tab all|review|mine] [--owner <o>] [--authored|--assigned|--review-requested] [--search <text>] [--dismissed] [--json]",
        "Print the PR cards of a tab (default all). all: by owner, then Recent\n      \
         activity (the newest row shown, else when the card was added, newest\n      \
         first); review and mine: Done, Waiting, Doing, Inbox in order.\n      \
         --dismissed prints the Dismissed list instead, newest first (--tab is\n      \
         ignored). Marks: [review:inbox] or [mine:doing] for the place,\n      \
         [review requested] for a PR awaiting your review, [muted], [unmuted]\n      \
         for a PR whose own setting is Unmute, [my review: approved] or\n      \
         [my review: changes requested] for your newest verdict on a PR that\n      \
         does not await your review, and the days left of a dismissed card.\n      \
         Muted PRs are listed too. With show_labels on, a PR with GitHub labels\n      \
         ends with labels=[bug, good first issue] (by name; +3 for those\n      \
         beyond the first 20), except on the Dismissed list; --json always\n      \
         carries labels and labels_more. --search keeps the PRs where every\n      \
         word of <text> matches (a label's name only with show_labels on, and\n      \
         never on the Dismissed list)",
    ),
    (
        "status",
        "<pr> --account <a> [--json]",
        "Print the state label and Review, Checks and Base of a PR",
    ),
    (
        "activity",
        "[--account <a>] [--owner <o>]... [--authored|--assigned|--review-requested] [--search <text>] [--include-dismissed] [--json]",
        "Print the rows of the cards that are not dismissed, newest first;\n      \
         --include-dismissed adds the cards in the Dismissed list",
    ),
    (
        "read",
        "<row>... [--account <a>] | --tab all|review|mine --account <a> [--json] | --all --account <a>",
        "Mark rows as read. With rows, --account must name their account.\n      \
         --tab marks read the unread rows of the tab's cards except muted (gray)\n      \
         rows, as the app's Mark tab as read (⇧R), and prints each row it\n      \
         marked; --json prints {\"read\":[...]}. --all marks every row of the\n      \
         whole account read, including rows on no card, except rows of\n      \
         dismissed PRs (wider than --tab)",
    ),
    (
        "place",
        "<pr> review|mine inbox|doing|waiting [--top|--bottom|--before <pr>] --account <a> | <pr> review|mine done --account <a> | <pr> none --account <a>",
        "Put a PR in a section of Review or Mine, in the Done of either, or in\n      \
         neither. Both tabs take the same sections, and the section is needed.\n      \
         Without a position it goes to the end, or to the top of inbox from doing\n      \
         or waiting of the same tab. Done takes no position: newest first by the\n      \
         time a card entered it. A merged or closed PR not in Review or Mine\n      \
         goes straight to Done",
    ),
    (
        "dismiss",
        "<pr> --account <a> [--json]",
        "Dismiss a PR: it leaves the lists for the Dismissed list",
    ),
    (
        "restore",
        "<pr> --account <a> [--json]",
        "Bring a dismissed PR back to its place",
    ),
    (
        "dismissed remove",
        "<pr>... --account <a> [--json]",
        "Remove PRs from the Dismissed list now, without waiting for the days\n      \
         left (no confirmation). All of them or none: when any of them is not in\n      \
         the Dismissed list, nothing is removed. A removed PR still comes back\n      \
         on a mention, reply, review request, assignment or reopen. Prints each\n      \
         removed PR; --json prints {\"removed\":[...]}",
    ),
    (
        "mute",
        "pr|repo|user <name> --account <a>",
        "Mute a pull request (owner/repo#number), a repository (owner/repo) or a\n      \
         user (login): its cards are hidden unless Show muted is on, and only\n      \
         mentions of you and your teams notify. A repository or user Mute leaves\n      \
         the cards of your own PRs alone",
    ),
    (
        "unmute",
        "pr|repo|user <name> --account <a>",
        "End a Mute. unmute pr takes the PR out of Mute: when its repository or\n      \
         author still mutes it, its own setting becomes Unmute. A name without a\n      \
         PR record only leaves the Mute list",
    ),
    (
        "mutes",
        "--account <a> [--json]",
        "Print the Mute lists of an account (not the PRs set to Unmute)",
    ),
    (
        "refresh",
        "[--account <a>]",
        "Fetch now and return once applied; reads the Keychain again when it could not be read",
    ),
    (
        "open",
        "<pr|row> [--account <a>]",
        "Print the URL of a PR (needs --account) or of a row; a row stays unread",
    ),
    (
        "config get",
        "<key> [--json]",
        "Print a setting. Keys: launch_at_login, appearance, text_size,\n      \
         status_interval_minutes, reactions_interval_minutes,\n      \
         auto_dismiss_after_days, dismissed_keep_days, confirm_dismiss,\n      \
         show_labels",
    ),
    (
        "config set",
        "<key> <value>",
        "Change a setting (text_size is a whole number from 9 to 18,\n      \
         auto_dismiss_after_days at least 0, dismissed_keep_days at least 1)",
    ),
    (
        "subscribe",
        "[--json] | --rows [--account <a>] [--kinds <kind>,...] [--repo <owner/repo>]...\n      \
         [--pr <owner/repo#123>]... [--since <epoch>] [--until <kind>,...] [--json]",
        "Print what the daemon sends its subscribers, one line each, until\n      \
         stopped with Ctrl-C or kill: the snapshot first, then account_changed,\n      \
         account_removed, keychain_changed, notify and config_changed. Lines:\n      \
         snapshot keychain=ok db_unreadable=false accounts=<login>,...;\n      \
         account_changed <login> warnings=<kind>,...;\n      \
         account_removed <id>; keychain_changed <state>;\n      \
         notify <title> | <subtitle> | <body>; config_changed <key> <value>\n      \
         (- for an empty list). Notifications start when this command\n      \
         subscribes: an event the daemon detects later but that happened\n      \
         before is not printed. --json prints each line as received. Exits 1\n      \
         when the daemon is not running or closes the connection, or when\n      \
         writing to standard output fails (a reader of a pipe that quit is\n      \
         noticed at the next line).\n      \
         --rows prints only the rows the daemon records, as activity prints\n      \
         them, whatever Notify, List, read state, Mute or Dismiss; any of the\n      \
         flags below implies it. --kinds keeps those kinds (merged, closed,\n      \
         checks_failed, ...); --account, --repo and --pr keep those rows\n      \
         (--repo and --pr may repeat). --since first prints the kept rows\n      \
         recorded at or after that time (the row's recorded_at), then waits;\n      \
         to resume, pass the last recorded_at and skip ids already seen.\n      \
         --until exits 0 after printing a row of those kinds, a replayed one\n      \
         included. --json prints each row as activity --json does",
    ),
    (
        "version",
        "[--json]",
        "Print the version of this command and of the running daemon",
    ),
    (
        "reset",
        "",
        "Set aside an unreadable database and start empty",
    ),
    (
        "account list",
        "[--json]",
        "Print the accounts and their owners",
    ),
    (
        "account add",
        "[--json]",
        "Add the account the token on standard input belongs to",
    ),
    (
        "account remove",
        "<account>",
        "Remove an account, its owners, PRs, mutes and its token",
    ),
    (
        "account color",
        "<account> none|red|orange|yellow|green|blue|purple",
        "Set the color of an account",
    ),
    (
        "token set",
        "--account <a>",
        "Replace the token with the one on standard input, if it belongs to the account",
    ),
    (
        "token test",
        "[--account <a>] [--json]",
        "Test the token piped to standard input, or the saved one. Without\n      \
         --account a piped token is required. Without a token to pipe, run it\n      \
         from a terminal or with </dev/null",
    ),
    (
        "token reset",
        "",
        "Delete the Keychain item: every account is left without a token",
    ),
    (
        "owner lookup",
        "<owner> --account <a> [--json]",
        "Print an owner's login, kind (org or user) and id, without adding it",
    ),
    (
        "owner list",
        "[--account <a>] [--json]",
        "Print the owners. With --account, --json prints {\"ok\":true,\"owners\":[...]}\n      \
         for that account; without it, the account_list response",
    ),
    (
        "owner add",
        "<owner>|public --account <a> [--json]",
        "Add an owner (looked up on GitHub), or Public",
    ),
    (
        "owner remove",
        "<owner> --account <a>",
        "Remove an owner and its PRs, places and settings",
    ),
    ("owner enable", "<owner> --account <a>", "Enable an owner"),
    ("owner disable", "<owner> --account <a>", "Disable an owner"),
    (
        "owner notify",
        "<owner> on|off --account <a>",
        "Notify for the owner",
    ),
    (
        "owner skip-drafts",
        "<owner> on|off --account <a>",
        "Skip draft pull requests",
    ),
    (
        "owner events",
        "<owner> --account <a> [--json] | set <owner> <event> list|notify on|off --account <a> | copy <from-owner> <to-owner> --account <a>",
        "Print, change or copy the event table. my_review has no Notify\n      \
         (printed notify=-): its rows are your own reviews, never notified",
    ),
    (
        "help",
        "",
        "--json prints the daemon's response line unchanged (DESIGN.md, Wire format)",
    ),
];

fn usage(prefix: &str) -> String {
    let mut text = String::from("usage:\n");
    for (name, args, about) in COMMANDS {
        if prefix.is_empty() || name == prefix || name.starts_with(&format!("{prefix} ")) {
            text.push_str(&format!("  shiibar-gh {name} {args}\n      {about}\n"));
        }
    }
    text
}

struct UsageError(String);

/// The split of a command's arguments into flags, values and positionals.
#[derive(Default)]
struct Parsed {
    flags: Vec<String>,
    account: Option<String>,
    owners: Vec<String>,
    search: Option<String>,
    /// `--tab` and `--before`.
    values: BTreeMap<String, String>,
    positional: Vec<String>,
}

/// `allowed` lists the bare flags; `--account`, `--owner`, `--search`,
/// `--tab` and `--before` take a value when listed.
fn parse(args: &[String], allowed: &[&str]) -> Result<Parsed, UsageError> {
    let mut parsed = Parsed::default();
    let mut args = args.iter();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--account" | "--owner" | "--search" | "--tab" | "--before"
                if allowed.contains(&arg.as_str()) =>
            {
                let value = args
                    .next()
                    .ok_or_else(|| UsageError(format!("{arg} needs a value")))?
                    .clone();
                match arg.as_str() {
                    "--account" if parsed.account.is_some() => {
                        return Err(UsageError("--account is given twice".into()));
                    }
                    "--account" => parsed.account = Some(value),
                    "--search" if parsed.search.is_some() => {
                        return Err(UsageError("--search is given twice".into()));
                    }
                    "--search" => parsed.search = Some(value),
                    "--tab" | "--before" if parsed.values.contains_key(arg.as_str()) => {
                        return Err(UsageError(format!("{arg} is given twice")));
                    }
                    "--tab" | "--before" => {
                        parsed.values.insert(arg.clone(), value);
                    }
                    _ => parsed.owners.push(value),
                }
            }
            flag if flag.starts_with("--") => {
                if !allowed.contains(&flag) {
                    return Err(UsageError(format!("unknown flag: {flag}")));
                }
                parsed.flags.push(flag.to_string());
            }
            _ => parsed.positional.push(arg.clone()),
        }
    }
    Ok(parsed)
}

impl Parsed {
    fn has(&self, flag: &str) -> bool {
        self.flags.iter().any(|f| f == flag)
    }

    fn json(&self) -> bool {
        self.has("--json")
    }

    /// DESIGN.md, "CLI": commands about an owner or a PR need `--account`.
    fn account(&self) -> Result<String, UsageError> {
        self.account
            .clone()
            .ok_or_else(|| UsageError("--account <account> is required".into()))
    }

    fn args<const N: usize>(&self, names: &str) -> Result<[String; N], UsageError> {
        <[String; N]>::try_from(self.positional.clone())
            .map_err(|_| UsageError(format!("expected {names}")))
    }

    fn none(&self) -> Result<(), UsageError> {
        match self.positional.first() {
            None => Ok(()),
            Some(extra) => Err(UsageError(format!("unexpected argument: {extra}"))),
        }
    }

    fn filter(&self) -> Result<PrFilter, UsageError> {
        let chosen: Vec<PrFilter> = [
            ("--authored", PrFilter::Authored),
            ("--assigned", PrFilter::Assigned),
            ("--review-requested", PrFilter::ReviewRequested),
        ]
        .into_iter()
        .filter(|(flag, _)| self.has(flag))
        .map(|(_, f)| f)
        .collect();
        match chosen.as_slice() {
            [] => Ok(PrFilter::All),
            [one] => Ok(*one),
            _ => Err(UsageError(
                "--authored, --assigned and --review-requested exclude each other".into(),
            )),
        }
    }
}

fn on_off(text: &str) -> Result<bool, UsageError> {
    match text {
        "on" => Ok(true),
        "off" => Ok(false),
        other => Err(UsageError(format!("expected on or off, not {other}"))),
    }
}

/// A wire enum from its text, or a usage error.
fn wire<T: serde::de::DeserializeOwned>(text: &str, what: &str) -> Result<T, UsageError> {
    serde_json::from_value(serde_json::Value::String(text.to_string()))
        .map_err(|_| UsageError(format!("unknown {what}: {text}")))
}

enum Output {
    Nothing,
    /// A card answer (`place`, `dismiss`, `restore`): its PR and place.
    Placed,
    /// `dismissed remove`: the PRs taken out, one a line, or with `--json`
    /// (true) `{"removed":[...]}`.
    Removed(bool),
    Mutes,
    /// `read <row>... --account <a>`: every row has to be the account's.
    ReadAs(String),
    /// `read --tab <t> --account <a>`: the request is the tab's `list`; the
    /// rows marked read print one a line, or with `--json` (true)
    /// `{"read":[...]}`.
    ReadTab(bool),
    Warnings,
    Tests,
    Cards,
    Rows,
    Card,
    Url,
    Value,
    Accounts,
    Account,
    Owners,
    Lookup,
    Events,
}

struct Command {
    request: Request,
    output: Output,
    json: bool,
}

impl Command {
    fn quiet(request: Request) -> Self {
        Self {
            request,
            output: Output::Nothing,
            json: false,
        }
    }

    fn new(request: Request, output: Output, json: bool) -> Self {
        Self {
            request,
            output,
            json,
        }
    }
}

/// The first line of standard input, without its line ending. `None` when
/// nothing came. DESIGN.md, "CLI": tokens come from standard input only.
fn stdin_token() -> Option<String> {
    let mut line = String::new();
    std::io::stdin().lock().read_line(&mut line).ok()?;
    let token = line.trim_end_matches(['\n', '\r']).trim().to_string();
    (!token.is_empty()).then_some(token)
}

fn account_command(sub: &str, rest: &[String]) -> Result<Command, UsageError> {
    Ok(match sub {
        "list" => {
            let p = parse(rest, &["--json"])?;
            p.none()?;
            Command::new(Request::AccountList, Output::Accounts, p.json())
        }
        "add" => {
            let p = parse(rest, &["--json"])?;
            p.none()?;
            let token = stdin_token()
                .ok_or_else(|| UsageError("pipe the token to standard input".into()))?;
            Command::new(Request::AccountAdd { token }, Output::Account, p.json())
        }
        "remove" => {
            let p = parse(rest, &[])?;
            let [account] = p.args("<account>")?;
            Command::quiet(Request::AccountRemove { account })
        }
        "color" => {
            let p = parse(rest, &[])?;
            let [account, color] = p.args("<account> <color>")?;
            Command::quiet(Request::AccountColor {
                account,
                color: wire(&color, "color")?,
            })
        }
        other => return Err(UsageError(format!("unknown command: account {other}"))),
    })
}

fn token_command(sub: &str, rest: &[String]) -> Result<Command, UsageError> {
    Ok(match sub {
        "set" => {
            let p = parse(rest, &["--account"])?;
            p.none()?;
            let account = p.account()?;
            let token = stdin_token()
                .ok_or_else(|| UsageError("pipe the token to standard input".into()))?;
            Command::quiet(Request::TokenSet { account, token })
        }
        "test" => {
            let p = parse(rest, &["--account", "--json"])?;
            p.none()?;
            let token = if std::io::stdin().is_terminal() {
                None
            } else {
                stdin_token()
            };
            if p.account.is_none() && token.is_none() {
                return Err(UsageError(
                    "without --account, pipe the token to standard input".into(),
                ));
            }
            Command::new(
                Request::TokenTest {
                    account: p.account.clone(),
                    token,
                },
                Output::Tests,
                p.json(),
            )
        }
        "reset" => {
            parse(rest, &[])?.none()?;
            Command::quiet(Request::TokenReset)
        }
        other => return Err(UsageError(format!("unknown command: token {other}"))),
    })
}

fn owner_command(sub: &str, rest: &[String]) -> Result<Command, UsageError> {
    let p = parse(rest, &["--account", "--json"])?;
    if sub == "list" {
        p.none()?;
        return Ok(Command::new(Request::AccountList, Output::Owners, p.json()));
    }
    let account = p.account()?;
    let json = p.json();
    Ok(match sub {
        "lookup" => {
            let [owner] = p.args("<owner>")?;
            Command::new(
                Request::OwnerLookup { account, owner },
                Output::Lookup,
                json,
            )
        }
        "add" => {
            let [owner] = p.args("<owner>")?;
            Command::new(Request::OwnerAdd { account, owner }, Output::Account, json)
        }
        "remove" => {
            let [owner] = p.args("<owner>")?;
            Command::quiet(Request::OwnerRemove { account, owner })
        }
        "enable" => {
            let [owner] = p.args("<owner>")?;
            Command::quiet(Request::OwnerEnable { account, owner })
        }
        "disable" => {
            let [owner] = p.args("<owner>")?;
            Command::quiet(Request::OwnerDisable { account, owner })
        }
        "notify" => {
            let [owner, on] = p.args("<owner> on|off")?;
            Command::quiet(Request::OwnerNotify {
                account,
                owner,
                on: on_off(&on)?,
            })
        }
        "skip-drafts" => {
            let [owner, on] = p.args("<owner> on|off")?;
            Command::quiet(Request::OwnerSkipDrafts {
                account,
                owner,
                on: on_off(&on)?,
            })
        }
        "events" => match p.positional.first().map(String::as_str) {
            Some("set") => {
                let [_, owner, event, column, on] =
                    p.args("set <owner> <event> list|notify on|off")?;
                Command::new(
                    Request::OwnerEventsSet {
                        account,
                        owner,
                        event: wire(&event, "event")?,
                        column: wire(&column, "column")?,
                        on: on_off(&on)?,
                    },
                    Output::Events,
                    json,
                )
            }
            Some("copy") => {
                let [_, from_owner, to_owner] = p.args("copy <from-owner> <to-owner>")?;
                Command::new(
                    Request::OwnerEventsCopy {
                        account,
                        from_owner,
                        to_owner,
                    },
                    Output::Events,
                    json,
                )
            }
            _ => {
                let [owner] = p.args("<owner>")?;
                Command::new(
                    Request::OwnerEventsGet { account, owner },
                    Output::Events,
                    json,
                )
            }
        },
        other => return Err(UsageError(format!("unknown command: owner {other}"))),
    })
}

fn dismissed_command(sub: &str, rest: &[String]) -> Result<Command, UsageError> {
    Ok(match sub {
        "remove" => {
            let p = parse(rest, &["--account", "--json"])?;
            if p.positional.is_empty() {
                return Err(UsageError("expected <pr>...".into()));
            }
            let request = Request::DismissedRemove {
                account: p.account()?,
                prs: p.positional.clone(),
            };
            // DESIGN.md, "CLI": `--json` prints only the removed PRs.
            Command::new(request, Output::Removed(p.json()), false)
        }
        other => return Err(UsageError(format!("unknown command: dismissed {other}"))),
    })
}

fn config_command(sub: &str, rest: &[String]) -> Result<Command, UsageError> {
    Ok(match sub {
        "get" => {
            let p = parse(rest, &["--json"])?;
            let [key] = p.args("<key>")?;
            Command::new(Request::ConfigGet { key }, Output::Value, p.json())
        }
        "set" => {
            let p = parse(rest, &[])?;
            let [key, value] = p.args("<key> <value>")?;
            Command::quiet(Request::ConfigSet {
                key,
                value: serde_json::Value::String(value),
            })
        }
        other => return Err(UsageError(format!("unknown command: config {other}"))),
    })
}

const FILTER_FLAGS: [&str; 7] = [
    "--account",
    "--owner",
    "--search",
    "--authored",
    "--assigned",
    "--review-requested",
    "--json",
];

fn command(name: &str, rest: &[String]) -> Result<Command, UsageError> {
    Ok(match name {
        "list" => {
            let mut allowed = FILTER_FLAGS.to_vec();
            allowed.extend(["--tab", "--dismissed"]);
            let p = parse(rest, &allowed)?;
            p.none()?;
            if p.owners.len() > 1 {
                return Err(UsageError("list takes one --owner".into()));
            }
            let tab: Tab = match p.values.get("--tab") {
                Some(tab) => wire(tab, "tab")?,
                None => Tab::All,
            };
            Command::new(
                Request::List {
                    account: p.account.clone(),
                    tab,
                    owner: p.owners.first().cloned(),
                    filter: p.filter()?,
                    search: p.search.clone(),
                    dismissed: if p.has("--dismissed") {
                        DismissedFilter::Only
                    } else {
                        DismissedFilter::Exclude
                    },
                    hidden: false,
                },
                Output::Cards,
                p.json(),
            )
        }
        "activity" => {
            let mut flags = FILTER_FLAGS.to_vec();
            flags.push("--include-dismissed");
            let p = parse(rest, &flags)?;
            p.none()?;
            Command::new(
                Request::Activity {
                    account: p.account.clone(),
                    owners: p.owners.clone(),
                    filter: p.filter()?,
                    search: p.search.clone(),
                    include_dismissed: p.has("--include-dismissed"),
                },
                Output::Rows,
                p.json(),
            )
        }
        "status" => {
            let p = parse(rest, &["--account", "--json"])?;
            let [pr] = p.args("<pr>")?;
            Command::new(
                Request::Status {
                    account: p.account()?,
                    pr,
                },
                Output::Card,
                p.json(),
            )
        }
        "read" => {
            let p = parse(rest, &["--all", "--account", "--tab", "--json"])?;
            if let Some(tab) = p.values.get("--tab") {
                if p.has("--all") {
                    return Err(UsageError("--tab and --all exclude each other".into()));
                }
                p.none()?;
                let tab: Tab = wire(tab, "tab")?;
                // DESIGN.md, "CLI": the rows of the tab's cards as `list`
                // prints them, without a Filter or search, as the app's
                // Mark tab as read ignores both.
                let request = Request::List {
                    account: Some(p.account()?),
                    tab,
                    owner: None,
                    filter: PrFilter::All,
                    search: None,
                    dismissed: DismissedFilter::Exclude,
                    hidden: false,
                };
                return Ok(Command::new(request, Output::ReadTab(p.json()), false));
            }
            if p.json() {
                return Err(UsageError("--json goes with --tab".into()));
            }
            if p.has("--all") {
                p.none()?;
                Command::quiet(Request::ReadAll {
                    account: p.account()?,
                })
            } else {
                if p.positional.is_empty() {
                    return Err(UsageError("expected <row>... or --all".into()));
                }
                let request = Request::Read {
                    row_ids: p.positional.clone(),
                };
                // DESIGN.md, "CLI": `--account` may be left out; when given,
                // it has to name the rows' account, as with `open <row>`.
                match p.account.clone() {
                    Some(login) => Command::new(request, Output::ReadAs(login), false),
                    None => Command::quiet(request),
                }
            }
        }
        "place" => place_command(rest)?,
        "dismiss" | "restore" => {
            let p = parse(rest, &["--account", "--json"])?;
            let [pr] = p.args("<pr>")?;
            let account = p.account()?;
            let request = if name == "dismiss" {
                Request::Dismiss { account, pr }
            } else {
                Request::Restore { account, pr }
            };
            Command::new(request, Output::Placed, p.json())
        }
        "mute" | "unmute" => {
            let p = parse(rest, &["--account", "--json"])?;
            let [kind, name_arg] = p.args("pr|repo|user <name>")?;
            let account = p.account()?;
            let kind: MuteKind = wire(&kind, "kind")?;
            let request = if name == "mute" {
                Request::Mute {
                    account,
                    kind,
                    name: name_arg,
                }
            } else {
                Request::Unmute {
                    account,
                    kind,
                    name: name_arg,
                }
            };
            Command::new(request, Output::Nothing, p.json())
        }
        "mutes" => {
            let p = parse(rest, &["--account", "--json"])?;
            p.none()?;
            Command::new(
                Request::MutesGet {
                    account: p.account()?,
                },
                Output::Mutes,
                p.json(),
            )
        }
        "refresh" => {
            let p = parse(rest, &["--account"])?;
            p.none()?;
            Command::new(
                Request::Refresh {
                    account: p.account.clone(),
                },
                Output::Warnings,
                false,
            )
        }
        "open" => {
            let p = parse(rest, &["--account"])?;
            let [target] = p.args("<pr|row>")?;
            // A `<pr>` is `owner/repo#number`; anything else names a row.
            let request = if target.contains('/') && target.contains('#') {
                Request::Open {
                    account: Some(p.account()?),
                    pr: Some(target),
                    row: None,
                }
            } else {
                Request::Open {
                    account: p.account.clone(),
                    pr: None,
                    row: Some(target),
                }
            };
            Command::new(request, Output::Url, false)
        }
        "reset" => {
            parse(rest, &[])?.none()?;
            Command::quiet(Request::Reset)
        }
        other => return Err(UsageError(format!("unknown command: {other}"))),
    })
}

/// `place <pr> review|mine <section> | none` with an optional position.
/// Review and Mine take the same sections, and the section is needed.
fn place_command(rest: &[String]) -> Result<Command, UsageError> {
    let p = parse(
        rest,
        &["--account", "--top", "--bottom", "--before", "--json"],
    )?;
    let account = p.account()?;
    let (pr, tab, section) = match p.positional.as_slice() {
        [pr, tab, section] if tab == "review" => (pr.clone(), PlaceTab::Review, Some(section)),
        [pr, tab, section] if tab == "mine" => (pr.clone(), PlaceTab::Mine, Some(section)),
        [pr, tab] if tab == "none" => (pr.clone(), PlaceTab::None, None),
        _ => {
            return Err(UsageError(
                "expected <pr> review|mine inbox|doing|waiting|done or <pr> none".into(),
            ));
        }
    };
    let section = match section {
        Some(text) => Some(wire::<Section>(text, "section").map_err(|_| {
            UsageError(format!(
                "review and mine take inbox, doing, waiting or done, not {text}"
            ))
        })?),
        None => None,
    };
    let before = p.values.get("--before").cloned();
    let at = match (p.has("--top"), p.has("--bottom")) {
        (true, true) => return Err(UsageError("--top and --bottom exclude each other".into())),
        (true, false) => Some(At::Top),
        (false, true) => Some(At::Bottom),
        (false, false) => None,
    };
    if before.is_some() && at.is_some() {
        return Err(UsageError("--before excludes --top and --bottom".into()));
    }
    if tab == PlaceTab::None && (before.is_some() || at.is_some()) {
        return Err(UsageError("place none takes no position".into()));
    }
    if section == Some(Section::Done) && (before.is_some() || at.is_some()) {
        return Err(UsageError(
            "done takes no position: it keeps the newest first".into(),
        ));
    }
    Ok(Command::new(
        Request::Place {
            account,
            pr,
            tab,
            section,
            before,
            at,
        },
        Output::Placed,
        p.json(),
    ))
}

fn row_line(row: &Row) -> String {
    let unread = if row.unread { "*" } else { " " };
    let muted = if row.muted { " [muted]" } else { "" };
    let text = row.text.as_deref().unwrap_or_default().replace('\n', " ");
    format!("{unread} {} {}{muted} {text}", row.id, row.kind.as_text())
}

/// `[review:inbox]` or `[mine:doing]`: the tab and the section.
fn place_mark(card: &Card) -> String {
    match &card.placement {
        None => String::new(),
        Some(p) => format!(" [{}:{}]", p.tab.as_text(), p.section.as_text()),
    }
}

/// DESIGN.md, "Dismissed list": whole days left, rounded up; past the end
/// (until the daemon's next periodic pass removes the card), `0 days left`.
fn days_left(expires_at: i64, now: i64) -> String {
    let left = expires_at - now;
    let days = if left <= 0 {
        0
    } else {
        (left + 86_399) / 86_400
    };
    if days == 1 {
        "1 day left".into()
    } else {
        format!("{days} days left")
    }
}

fn now_epoch() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() as i64)
}

/// Whether the text of `list` shows the labels: the `show_labels` setting.
/// The cards are already listed, so an answer that cannot be read takes the
/// setting's default (on) instead of failing the command.
fn show_labels_of(answer: Result<ConfigResponse, ClientError>) -> bool {
    answer.map_or(true, |r| r.value.as_bool().unwrap_or(true))
}

/// DESIGN.md, "CLI (AI integration)": ` labels=[bug, good first issue]`,
/// `+N` last for the labels beyond those fetched; nothing for a PR without
/// labels and for a dismissed card, which shows none.
fn labels_mark(card: &Card) -> String {
    if card.labels.is_empty() || card.dismissed_at.is_some() {
        return String::new();
    }
    let mut names: Vec<String> = card.labels.iter().map(|l| l.name.clone()).collect();
    if card.labels_more > 0 {
        names.push(format!("+{}", card.labels_more));
    }
    format!(" labels=[{}]", names.join(", "))
}

fn card_line(card: &Card, logins: &BTreeMap<String, String>, show_labels: bool) -> String {
    let awaiting = if card.awaiting_review {
        " [review requested]"
    } else {
        ""
    };
    let muted = if !card.muted.is_empty() {
        " [muted]"
    } else if card.pr_mute.is(PrMute::Unmute) {
        " [unmuted]"
    } else {
        ""
    };
    // DESIGN.md, "CLI (AI integration)": the verdict of the My review mark.
    let my_review = match &card.my_review {
        Some(review) if review.is(MyReview::Approved) => " [my review: approved]",
        Some(review) if review.is(MyReview::ChangesRequested) => " [my review: changes requested]",
        _ => "",
    };
    let left = card
        .dismiss_expires_at
        .map(|at| format!(" [{}]", days_left(at, now_epoch())))
        .unwrap_or_default();
    let account = logins.get(&card.account).unwrap_or(&card.account);
    let labels = if show_labels {
        labels_mark(card)
    } else {
        String::new()
    };
    format!(
        "{} [{}]{}{awaiting}{muted}{my_review}{left} review={} checks={} base={} {} ({}) account={account}{labels}",
        card.pr,
        card.state_label.as_text(),
        place_mark(card),
        card.review.as_text(),
        card.checks.as_text(),
        card.base_status.as_text(),
        card.title,
        card.author
    )
}

fn print_card(card: &Card, logins: &BTreeMap<String, String>, show_labels: bool) {
    println!("{}", card_line(card, logins, show_labels));
    for row in &card.rows {
        println!("  {}", row_line(row));
    }
}

fn print_warning(warning: &Warning) {
    let until = warning
        .until
        .map(|at| format!(" (until {at})"))
        .unwrap_or_default();
    eprintln!(
        "warning: {} {}{until}",
        warning.kind.as_text(),
        warning.message
    );
}

/// One `token test` line: the board's mark and text.
fn test_line(result: &TestResult) -> String {
    let text = match (
        result.outcome.as_text().as_str(),
        result.item.as_text().as_str(),
    ) {
        ("ok", "account") => result.text.clone(),
        ("ok", _) => format!("✓ {}", result.text),
        ("failed", _) => format!("✗ {}", result.text),
        _ => result.text.clone(),
    };
    let url = result
        .url
        .as_ref()
        .map(|u| format!(" ({u})"))
        .unwrap_or_default();
    format!("{}: {text}{url}", result.label)
}

fn print_value(value: &serde_json::Value) {
    match value {
        serde_json::Value::String(text) => println!("{text}"),
        other => println!("{other}"),
    }
}

fn logins(socket: &Path) -> BTreeMap<String, String> {
    request::<AccountsResponse>(socket, &Request::AccountList)
        .map(|r| r.accounts.into_iter().map(|a| (a.id, a.login)).collect())
        .unwrap_or_default()
}

fn execute(socket: &Path, command: Command) -> Result<(), ClientError> {
    if command.json {
        println!("{}", request_json(socket, &command.request)?);
        return Ok(());
    }
    match command.output {
        Output::Nothing => {
            request::<AckResponse>(socket, &command.request)?;
        }
        Output::Placed => {
            let response: StatusResponse = request(socket, &command.request)?;
            let card = response.card;
            let place = place_mark(&card);
            let dismissed = if card.dismissed_at.is_some() {
                " [dismissed]"
            } else {
                ""
            };
            println!("{}{place}{dismissed}", card.pr);
        }
        Output::Removed(json) => {
            let response: RemovedResponse = request(socket, &command.request)?;
            if json {
                println!("{}", serde_json::json!({"removed": response.removed}));
            } else {
                for pr in &response.removed {
                    println!("{pr}");
                }
            }
        }
        Output::Mutes => {
            let response: MutesResponse = request(socket, &command.request)?;
            for name in &response.mutes.repos {
                println!("repo {name}");
            }
            for name in &response.mutes.users {
                println!("user {name}");
            }
            for name in &response.mutes.prs {
                println!("pr {name}");
            }
        }
        Output::ReadAs(login) => {
            let accounts: AccountsResponse = request(socket, &Request::AccountList)?;
            let not_found = |message: String| ClientError::Remote {
                code: shiibar_gh_proto::Lenient::Known(shiibar_gh_proto::ErrorCode::NotFound),
                message,
            };
            let id = accounts
                .accounts
                .iter()
                .find(|a| a.login.eq_ignore_ascii_case(&login))
                .map(|a| a.id.clone())
                .ok_or_else(|| not_found(format!("not found: account {login}")))?;
            if let Request::Read { row_ids } = &command.request
                && let Some(other) = row_ids
                    .iter()
                    .find(|row| !row.starts_with(&format!("{id}:")))
            {
                return Err(not_found(format!("not found: row {other}")));
            }
            request::<AckResponse>(socket, &command.request)?;
        }
        Output::ReadTab(json) => {
            let read = read_tab(socket, &command.request)?;
            if json {
                println!("{}", serde_json::json!({ "read": read }));
            } else {
                for id in &read {
                    println!("{id}");
                }
            }
        }
        Output::Warnings => {
            let response: RefreshResponse = request(socket, &command.request)?;
            response.warnings.iter().for_each(print_warning);
        }
        Output::Tests => {
            let response: TokenTestResponse = request(socket, &command.request)?;
            for result in &response.results {
                println!("{}", test_line(result));
            }
        }
        Output::Cards => {
            let response: ListResponse = request(socket, &command.request)?;
            let logins = logins(socket);
            let show_labels = show_labels_of(request::<ConfigResponse>(
                socket,
                &Request::ConfigGet {
                    key: "show_labels".into(),
                },
            ));
            for card in &response.cards {
                print_card(card, &logins, show_labels);
            }
        }
        Output::Rows => {
            let response: ActivityResponse = request(socket, &command.request)?;
            for row in &response.rows {
                println!("{} {}", row.pr, row_line(row));
            }
        }
        Output::Card => {
            let response: StatusResponse = request(socket, &command.request)?;
            let card = response.card;
            println!("{} {}", card.pr, card.state_label.as_text());
            println!("Review: {}", card.review.as_text());
            println!("Checks: {}", card.checks.as_text());
            println!("Base: {}", card.base_status.as_text());
        }
        Output::Url => {
            let response: OpenResponse = request(socket, &command.request)?;
            println!("{}", response.url);
        }
        Output::Value => {
            let response: ConfigResponse = request(socket, &command.request)?;
            print_value(&response.value);
        }
        Output::Accounts => {
            let response: AccountsResponse = request(socket, &command.request)?;
            for a in &response.accounts {
                println!(
                    "{} id={} color={} token={}",
                    a.login,
                    a.id,
                    a.color.as_text(),
                    if a.token.registered { "yes" } else { "no" },
                );
                for w in &a.warnings {
                    println!("  warning: {} {}", w.kind.as_text(), w.message);
                }
                for o in &a.owners {
                    println!("  {} kind={}", o.name, o.kind.as_text());
                }
            }
        }
        Output::Account => {
            let response: AccountResponse = request(socket, &command.request)?;
            println!("{}", response.account.login);
        }
        Output::Owners => {
            let response: AccountsResponse = request(socket, &command.request)?;
            for a in &response.accounts {
                for o in &a.owners {
                    println!(
                        "{} {} id={} kind={} enabled={} notify={} skip_drafts={} prs={}",
                        a.login,
                        o.name,
                        o.id,
                        o.kind.as_text(),
                        o.enabled,
                        o.notify,
                        o.skip_drafts,
                        o.pr_count
                    );
                }
            }
        }
        Output::Lookup => {
            let response: OwnerLookupResponse = request(socket, &command.request)?;
            println!(
                "{} {} {}",
                response.owner,
                response.kind.as_text(),
                response.id
            );
        }
        Output::Events => {
            let response: EventsResponse = request(socket, &command.request)?;
            let mark = |on: bool| if on { "on" } else { "off" };
            for kind in EventKind::ALL {
                let name = shiibar_gh_proto::Lenient::Known(kind).as_text();
                if let Some(cell) = response.events.get(&name) {
                    // DESIGN.md, "Applying the table": My review has no
                    // Notify column.
                    let notify = if kind == EventKind::MyReview {
                        "-"
                    } else {
                        mark(cell.notify)
                    };
                    println!("{name} list={} notify={notify}", mark(cell.list));
                }
            }
        }
    }
    Ok(())
}

/// `read --tab`: lists the tab's cards of the account (`list`) and marks
/// read the unread rows on them that are not muted, and gives those rows.
/// The listed rows are the account's, as `list` names the account; an
/// unknown account is `not_found` from `list`. Nothing to read sends no
/// `read`. `read` is all or nothing, so a row removed between the two
/// requests makes it `not_found` with nothing read: the list is taken
/// again once, and a second failure is the command's error.
fn read_tab(socket: &Path, list: &Request) -> Result<Vec<String>, ClientError> {
    let mut retried = false;
    loop {
        let response: ListResponse = request(socket, list)?;
        let row_ids: Vec<String> = response
            .cards
            .iter()
            .flat_map(|card| &card.rows)
            .filter(|row| row.unread && !row.muted)
            .map(|row| row.id.clone())
            .collect();
        if row_ids.is_empty() {
            return Ok(row_ids);
        }
        let read = Request::Read {
            row_ids: row_ids.clone(),
        };
        match request::<AckResponse>(socket, &read) {
            Ok(_) => return Ok(row_ids),
            Err(e) if e.is_not_found() && !retried => retried = true,
            Err(e) => return Err(e),
        }
    }
}

/// `owner list --account <a>`: the account is a filter of the printout.
fn owner_list_filter(command: &Command, rest: &[String]) -> Option<String> {
    if !matches!(command.output, Output::Owners) {
        return None;
    }
    parse(rest, &["--account", "--json"]).ok()?.account
}

fn run(args: &[String]) -> u8 {
    let (first, rest) = match args {
        [] => {
            eprint!("{}", usage(""));
            return ERROR;
        }
        [first, rest @ ..] => (first.as_str(), rest),
    };
    if first == "--help" || first == "help" {
        print!("{}", usage(""));
        return OK;
    }
    let grouped = matches!(
        first,
        "config" | "account" | "token" | "owner" | "dismissed"
    );
    let sub = rest.first().map(String::as_str);
    let help_name = match (grouped, sub) {
        (true, Some(sub)) if sub != "--help" => format!("{first} {sub}"),
        _ => first.to_string(),
    };
    if !COMMANDS
        .iter()
        .any(|(name, _, _)| *name == help_name || name.starts_with(&format!("{help_name} ")))
    {
        eprintln!("shiibar-gh: unknown command: {help_name}");
        eprint!("{}", usage(""));
        return ERROR;
    }
    if args.iter().any(|arg| arg == "--help") {
        print!("{}", usage(&help_name));
        return OK;
    }
    if first == "subscribe" {
        return match RowsArgs::parse(rest) {
            Ok(None) => match parse(rest, &["--json"]).and_then(|p| p.none().map(|()| p.json())) {
                Ok(json) => subscribe(json),
                Err(UsageError(message)) => {
                    eprintln!("shiibar-gh: {message}");
                    eprint!("{}", usage(first));
                    ERROR
                }
            },
            Ok(Some(args)) => subscribe_rows(&args),
            Err(UsageError(message)) => {
                eprintln!("shiibar-gh: {message}");
                eprint!("{}", usage(first));
                ERROR
            }
        };
    }
    if first == "version" {
        let json = match parse(rest, &["--json"]).and_then(|p| p.none().map(|()| p.json())) {
            Ok(json) => json,
            Err(UsageError(message)) => {
                eprintln!("shiibar-gh: {message}");
                eprint!("{}", usage(first));
                return ERROR;
            }
        };
        return version(json);
    }
    let parsed = match (first, sub) {
        ("account", Some(sub)) => account_command(sub, &rest[1..]),
        ("config", Some(sub)) => config_command(sub, &rest[1..]),
        ("token", Some(sub)) => token_command(sub, &rest[1..]),
        ("owner", Some(sub)) => owner_command(sub, &rest[1..]),
        ("dismissed", Some(sub)) => dismissed_command(sub, &rest[1..]),
        ("config" | "account" | "token" | "owner" | "dismissed", None) => {
            Err(UsageError(format!("{first} needs a subcommand")))
        }
        _ => command(first, rest),
    };
    let command = match parsed {
        Ok(command) => command,
        Err(UsageError(message)) => {
            eprintln!("shiibar-gh: {message}");
            eprint!("{}", usage(&help_name));
            return ERROR;
        }
    };
    let Some(socket) = socket_path_from_env() else {
        eprintln!("shiibar-gh: cannot resolve the state directory");
        return ERROR;
    };
    let result = match owner_list_filter(&command, rest.get(1..).unwrap_or_default()) {
        Some(login) => owner_list(&socket, &login, command.json),
        None => execute(&socket, command),
    };
    match result {
        Ok(()) => OK,
        Err(e) => {
            eprintln!("shiibar-gh: {e}");
            if e.is_not_found() { NOT_FOUND } else { ERROR }
        }
    }
}

/// DESIGN.md, "CLI": this command's version and the daemon's `info`
/// version. A daemon that does not answer is `not running` (`null`), and the
/// exit code stays 0.
fn version(json: bool) -> u8 {
    let cli = env!("CARGO_PKG_VERSION");
    let daemon = socket_path_from_env()
        .and_then(|socket| request::<InfoResponse>(&socket, &Request::Info).ok())
        .map(|info| info.version);
    if json {
        println!("{}", serde_json::json!({"cli": cli, "daemon": daemon}));
    } else {
        println!("cli: {cli}");
        println!("daemon: {}", daemon.as_deref().unwrap_or("not running"));
    }
    OK
}

/// `subscribe`: the daemon's subscribe lines on standard output until the
/// connection ends or writing to standard output fails (exit 1). Ctrl-C and
/// `kill` keep the default signal behavior and end the process by the signal,
/// like other commands that stream without end. Every line is flushed when
/// written, so nothing waits in a buffer. DESIGN.md, "CLI (AI integration)".
fn subscribe(json: bool) -> u8 {
    let Some(socket) = socket_path_from_env() else {
        eprintln!("shiibar-gh: cannot resolve the state directory");
        return ERROR;
    };
    let mut subscription = match Subscription::open(&socket) {
        Ok(subscription) => subscription,
        Err(e @ ClientError::Connect(_)) => {
            eprintln!("shiibar-gh: {e}; open Shiibar GH first");
            return ERROR;
        }
        Err(e) => {
            eprintln!("shiibar-gh: {e}");
            return ERROR;
        }
    };
    let mut out = std::io::stdout().lock();
    loop {
        let line = match subscription.next_line(None) {
            Ok(Some(line)) => line,
            Ok(None) => {
                eprintln!("shiibar-gh: shiibar-ghd closed the connection");
                return ERROR;
            }
            Err(e) => {
                eprintln!("shiibar-gh: {e}");
                return ERROR;
            }
        };
        let text = if json {
            line.trim_end().to_string()
        } else {
            subscribe_line(&line)
        };
        // A reader that went away (`| head`) ends the stream; there is
        // nobody left to tell. The write that fails is the one after the
        // reader quit, so this happens at the next line the daemon sends.
        if writeln!(out, "{text}").and_then(|()| out.flush()).is_err() {
            return ERROR;
        }
    }
}

/// `subscribe --rows` and the flags that imply it (DESIGN.md, "CLI (AI
/// integration)"): the filters run here, on the rows the daemon streams.
#[derive(Debug, Default, PartialEq, Eq)]
struct RowsArgs {
    json: bool,
    account: Option<String>,
    kinds: Option<BTreeSet<String>>,
    until: BTreeSet<String>,
    /// `owner/repo`, lowercased.
    repos: Vec<String>,
    /// `owner/repo#123`, lowercased.
    prs: Vec<String>,
    since: Option<i64>,
}

impl RowsArgs {
    /// `None` when no flag of the row stream is given: the plain form.
    fn parse(args: &[String]) -> Result<Option<Self>, UsageError> {
        let mut out = Self::default();
        let mut rows = false;
        let mut iter = args.iter();
        while let Some(arg) = iter.next() {
            let flag = arg.as_str();
            let mut value = || {
                iter.next()
                    .cloned()
                    .ok_or_else(|| UsageError(format!("{flag} needs a value")))
            };
            match flag {
                "--json" => out.json = true,
                "--rows" => rows = true,
                "--account" if out.account.is_some() => {
                    return Err(UsageError("--account is given twice".into()));
                }
                "--account" => out.account = Some(value()?),
                "--kinds" if out.kinds.is_some() => {
                    return Err(UsageError("--kinds is given twice".into()));
                }
                "--kinds" => out.kinds = Some(kinds(flag, &value()?)?),
                "--until" if !out.until.is_empty() => {
                    return Err(UsageError("--until is given twice".into()));
                }
                "--until" => out.until = kinds(flag, &value()?)?,
                "--repo" => {
                    let repo = value()?;
                    if !owner_repo(&repo) {
                        return Err(UsageError(format!("--repo takes owner/repo: {repo}")));
                    }
                    out.repos.push(repo.to_lowercase());
                }
                "--pr" => {
                    let pr = value()?;
                    let valid = pr.split_once('#').is_some_and(|(repo, number)| {
                        owner_repo(repo) && number.parse::<u64>().is_ok()
                    });
                    if !valid {
                        return Err(UsageError(format!("--pr takes owner/repo#123: {pr}")));
                    }
                    out.prs.push(pr.to_lowercase());
                }
                "--since" if out.since.is_some() => {
                    return Err(UsageError("--since is given twice".into()));
                }
                "--since" => {
                    let since = value()?;
                    let at = since
                        .parse::<i64>()
                        .ok()
                        .filter(|at| *at >= 0)
                        .ok_or_else(|| {
                            UsageError(format!("--since takes epoch seconds: {since}"))
                        })?;
                    out.since = Some(at);
                }
                other if other.starts_with("--") => {
                    return Err(UsageError(format!("unknown flag: {other}")));
                }
                other => return Err(UsageError(format!("unexpected argument: {other}"))),
            }
            if flag != "--json" {
                rows = true;
            }
        }
        Ok(rows.then_some(out))
    }

    /// The account, `--repo` and `--pr` filters, which `--until` also obeys.
    fn place_matches(&self, row: &Row, account_id: Option<&str>) -> bool {
        if account_id.is_some_and(|id| row.account != id) {
            return false;
        }
        if self.repos.is_empty() && self.prs.is_empty() {
            return true;
        }
        let pr = row.pr.to_lowercase();
        let repo = pr.split_once('#').map_or(pr.as_str(), |(repo, _)| repo);
        self.repos.iter().any(|r| r == repo) || self.prs.contains(&pr)
    }

    /// Whether the row is printed, and whether it ends the command.
    fn judge(&self, row: &Row, account_id: Option<&str>) -> (bool, bool) {
        if !self.place_matches(row, account_id) {
            return (false, false);
        }
        let kind = row.kind.as_text();
        let ends = self.until.contains(&kind);
        let listed = self
            .kinds
            .as_ref()
            .is_none_or(|kinds| kinds.contains(&kind));
        (listed || ends, ends)
    }
}

/// `owner/repo` with both parts present.
fn owner_repo(text: &str) -> bool {
    text.split_once('/').is_some_and(|(owner, repo)| {
        !owner.is_empty() && !repo.is_empty() && !repo.contains(['/', '#'])
    })
}

/// A comma-separated list of row kinds, each one this build knows.
fn kinds(flag: &str, text: &str) -> Result<BTreeSet<String>, UsageError> {
    let mut out = BTreeSet::new();
    for kind in text.split(',').map(str::trim).filter(|k| !k.is_empty()) {
        if serde_json::from_value::<shiibar_gh_proto::RowKind>(serde_json::json!(kind)).is_err() {
            return Err(UsageError(format!("{flag}: unknown kind: {kind}")));
        }
        out.insert(kind.to_string());
    }
    if out.is_empty() {
        return Err(UsageError(format!("{flag} needs at least one kind")));
    }
    Ok(out)
}

/// `subscribe --rows`: the rows the daemon records, filtered, until the
/// connection ends (exit 1) or a row of an `--until` kind is printed (exit
/// 0). DESIGN.md, "CLI (AI integration)" and "Row stream".
fn subscribe_rows(args: &RowsArgs) -> u8 {
    let Some(socket) = socket_path_from_env() else {
        eprintln!("shiibar-gh: cannot resolve the state directory");
        return ERROR;
    };
    let mut subscription = match Subscription::open_rows(&socket, true, args.since) {
        Ok(subscription) => subscription,
        Err(e @ ClientError::Connect(_)) => {
            eprintln!("shiibar-gh: {e}; open Shiibar GH first");
            return ERROR;
        }
        Err(e) => {
            eprintln!("shiibar-gh: {e}");
            return ERROR;
        }
    };
    let mut account_id: Option<String> = None;
    let mut out = std::io::stdout().lock();
    loop {
        let line = match subscription.next_line(None) {
            Ok(Some(line)) => line,
            Ok(None) => {
                eprintln!("shiibar-gh: shiibar-ghd closed the connection");
                return ERROR;
            }
            Err(e) => {
                eprintln!("shiibar-gh: {e}");
                return ERROR;
            }
        };
        let Ok(value) = serde_json::from_str::<serde_json::Value>(&line) else {
            continue;
        };
        match value.get("event").and_then(|e| e.as_str()) {
            // The snapshot names the accounts: `--account` is resolved once.
            Some("snapshot") => {
                if let Some(login) = &args.account {
                    let found = value["accounts"].as_array().and_then(|accounts| {
                        accounts.iter().find(|a| {
                            a["login"]
                                .as_str()
                                .is_some_and(|l| l.eq_ignore_ascii_case(login))
                        })
                    });
                    match found.and_then(|a| a["id"].as_str()) {
                        Some(id) => account_id = Some(id.to_string()),
                        None => {
                            eprintln!("shiibar-gh: account {login} not found");
                            return NOT_FOUND;
                        }
                    }
                }
            }
            Some("row") => {
                let Ok(row) = serde_json::from_value::<Row>(value["row"].clone()) else {
                    continue;
                };
                let (print, ends) = args.judge(&row, account_id.as_deref());
                if !print {
                    continue;
                }
                // The decoded row keeps the field order `activity --json` has.
                let text = if args.json {
                    serde_json::to_string(&row).unwrap_or_default()
                } else {
                    format!("{} {}", row.pr, row_line(&row))
                };
                if writeln!(out, "{text}").and_then(|()| out.flush()).is_err() {
                    return ERROR;
                }
                if ends {
                    return OK;
                }
            }
            _ => {}
        }
    }
}

/// The text line of one subscribe line (DESIGN.md, "CLI (AI integration)").
/// An event this build does not know prints its name; a line without an
/// event name prints as received.
fn subscribe_line(line: &str) -> String {
    let dash = |items: Vec<String>| {
        if items.is_empty() {
            "-".to_string()
        } else {
            items.join(",")
        }
    };
    let value: serde_json::Value = match serde_json::from_str(line.trim_end()) {
        Ok(value) => value,
        Err(_) => return line.trim_end().to_string(),
    };
    let name = value
        .get("event")
        .and_then(serde_json::Value::as_str)
        .unwrap_or_default()
        .to_string();
    match serde_json::from_value::<SubscribeEvent>(value) {
        Ok(SubscribeEvent::Snapshot {
            accounts,
            keychain,
            db_unreadable,
        }) => format!(
            "snapshot keychain={} db_unreadable={db_unreadable} accounts={}",
            keychain.as_text(),
            dash(accounts.into_iter().map(|a| a.login).collect())
        ),
        Ok(SubscribeEvent::AccountChanged { account }) => format!(
            "account_changed {} warnings={}",
            account.login,
            dash(account.warnings.iter().map(|w| w.kind.as_text()).collect())
        ),
        Ok(SubscribeEvent::AccountRemoved { id }) => format!("account_removed {id}"),
        Ok(SubscribeEvent::KeychainChanged { keychain }) => {
            format!("keychain_changed {}", keychain.as_text())
        }
        Ok(SubscribeEvent::Notify { notification }) => {
            let mut parts = vec![notification.title];
            parts.extend(notification.subtitle);
            parts.extend(notification.body);
            let parts: Vec<String> = parts
                .iter()
                .map(|part| part.split_whitespace().collect::<Vec<_>>().join(" "))
                .collect();
            format!("notify {}", parts.join(" | "))
        }
        Ok(SubscribeEvent::ConfigChanged { key, value }) => {
            let value = match value {
                serde_json::Value::String(text) => text,
                other => other.to_string(),
            };
            format!("config_changed {key} {value}")
        }
        // Only a `--rows` connection gets these; printed like `activity`.
        Ok(SubscribeEvent::Row { row }) => format!("row {} {}", row.pr, row_line(&row)),
        Ok(SubscribeEvent::Unknown) | Err(_) if name.is_empty() => line.trim_end().to_string(),
        Ok(SubscribeEvent::Unknown) | Err(_) => name,
    }
}

/// The owners of one account. `--json` prints `{"ok":true,"owners":[...]}`.
fn owner_list(socket: &Path, login: &str, json: bool) -> Result<(), ClientError> {
    let response: AccountsResponse = request(socket, &Request::AccountList)?;
    let Some(account) = response
        .accounts
        .into_iter()
        .find(|a| a.login.eq_ignore_ascii_case(login))
    else {
        return Err(ClientError::Remote {
            code: shiibar_gh_proto::Lenient::Known(shiibar_gh_proto::ErrorCode::NotFound),
            message: format!("not found: account {login}"),
        });
    };
    if json {
        println!(
            "{}",
            serde_json::json!({"ok": true, "owners": account.owners})
        );
        return Ok(());
    }
    for o in &account.owners {
        println!(
            "{} {} id={} kind={} enabled={} notify={} skip_drafts={} prs={}",
            account.login,
            o.name,
            o.id,
            o.kind.as_text(),
            o.enabled,
            o.notify,
            o.skip_drafts,
            o.pr_count
        );
    }
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    ExitCode::from(run(&args))
}

#[cfg(test)]
mod tests {
    use super::*;
    use shiibar_gh_proto::{Lenient, TestItem, TestOutcome};

    fn result(item: TestItem, outcome: TestOutcome, text: &str) -> TestResult {
        TestResult {
            item: Lenient::Known(item),
            label: "Scopes".into(),
            owner: None,
            outcome: Lenient::Known(outcome),
            text: text.into(),
            url: None,
        }
    }

    #[test]
    fn a_test_line_shows_the_mark_of_the_board() {
        let cases = [
            (
                result(TestItem::Scopes, TestOutcome::Failed, "Missing (read:org)"),
                "Scopes: ✗ Missing (read:org)",
            ),
            (
                result(TestItem::Scopes, TestOutcome::Ok, "OK"),
                "Scopes: ✓ OK",
            ),
            (
                result(TestItem::Account, TestOutcome::Ok, "example-user"),
                "Scopes: example-user",
            ),
            (
                result(TestItem::Owner, TestOutcome::CantCheck, "Can't check"),
                "Scopes: Can't check",
            ),
        ];
        for (result, line) in cases {
            assert_eq!(test_line(&result), line);
        }
    }

    #[test]
    fn a_command_about_an_owner_needs_the_account() {
        let args = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert!(owner_command("enable", &args(&["org"])).is_err());
        assert!(owner_command("enable", &args(&["org", "--account", "me"])).is_ok());
        assert!(command("dismiss", &args(&["o/r#1"])).is_err());
        assert!(command("dismiss", &args(&["o/r#1", "--account", "me"])).is_ok());
        assert!(command("place", &args(&["o/r#1", "mine"])).is_err());
        assert!(command("read", &args(&["row"])).is_ok());
        assert!(command("read", &args(&["--all"])).is_err());
        assert!(command("read", &args(&["--all", "--account", "me"])).is_ok());
        assert!(command("read", &args(&[])).is_err());
        assert!(command("read", &args(&["--tab", "review"])).is_err());
        assert!(command("read", &args(&["--tab", "review", "--account", "me"])).is_ok());
        assert!(command("list", &args(&["--authored", "--assigned"])).is_err());
    }

    /// DESIGN.md, "CLI": `read --tab` lists the tab of one account with no
    /// Filter, search or Dismissed cards, and takes no rows and no `--all`.
    #[test]
    fn read_tab_lists_the_whole_tab_of_the_account() {
        let args = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let read = command(
            "read",
            &args(&["--tab", "review", "--account", "me", "--json"]),
        )
        .ok()
        .unwrap();
        assert_eq!(
            read.request,
            Request::List {
                account: Some("me".into()),
                tab: Tab::Review,
                owner: None,
                filter: PrFilter::All,
                search: None,
                dismissed: DismissedFilter::Exclude,
                hidden: false,
            }
        );
        assert!(matches!(read.output, Output::ReadTab(true)));
        assert!(!read.json, "the output is not the daemon's line");
        let plain = command("read", &args(&["--tab", "all", "--account", "me"]))
            .ok()
            .unwrap();
        assert!(matches!(plain.output, Output::ReadTab(false)));

        let error = |v: &[&str]| match command("read", &args(v)) {
            Ok(_) => panic!("{v:?} is accepted"),
            Err(UsageError(message)) => message,
        };
        assert_eq!(
            error(&["--tab", "review"]),
            "--account <account> is required"
        );
        assert_eq!(
            error(&["--tab", "done", "--account", "me"]),
            "unknown tab: done"
        );
        assert_eq!(
            error(&["--tab", "review", "--all", "--account", "me"]),
            "--tab and --all exclude each other"
        );
        assert_eq!(
            error(&["--tab", "review", "row", "--account", "me"]),
            "unexpected argument: row"
        );
        assert_eq!(error(&["row", "--json"]), "--json goes with --tab");
        assert_eq!(
            error(&["--all", "--account", "me", "--json"]),
            "--json goes with --tab"
        );
        for flag in [
            &["--search", "x"][..],
            &["--owner", "org"],
            &["--authored"],
            &["--assigned"],
            &["--review-requested"],
            &["--dismissed"],
        ] {
            let mut v = vec!["--tab", "review", "--account", "me"];
            v.extend(flag);
            assert_eq!(error(&v), format!("unknown flag: {}", flag[0]), "{v:?}");
        }
    }

    #[test]
    fn the_0_2_todo_commands_are_gone() {
        let args = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert!(command("done", &args(&["row"])).is_err());
        assert!(command("todo", &args(&["row"])).is_err());
        assert!(command("list", &args(&["--todo"])).is_err());
        assert!(command("activity", &args(&["--todo"])).is_err());
        assert!(
            owner_command(
                "events",
                &args(&["set", "o", "mentioned", "todo", "on", "--account", "me"])
            )
            .is_err()
        );
    }

    #[test]
    fn the_0_3_commands_are_gone() {
        let args = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert!(command("snooze", &args(&["o/r#1", "--account", "me"])).is_err());
        assert!(command("unsnooze", &args(&["o/r#1", "--account", "me"])).is_err());
        assert!(command("list", &args(&["--snoozed"])).is_err());
        assert!(owner_command("exclusions", &args(&["o", "--account", "me"])).is_err());
    }

    #[test]
    fn place_reads_its_section_and_position() {
        let args = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let place = command(
            "place",
            &args(&[
                "o/r#1",
                "review",
                "inbox",
                "--before",
                "o/r#2",
                "--account",
                "me",
            ]),
        )
        .ok()
        .unwrap();
        assert!(matches!(
            place.request,
            Request::Place { tab: PlaceTab::Review, section: Some(Section::Inbox), before: Some(ref b), at: None, .. } if b == "o/r#2"
        ));
        let top = command(
            "place",
            &args(&["o/r#1", "mine", "doing", "--top", "--account", "me"]),
        )
        .ok()
        .unwrap();
        assert!(matches!(
            top.request,
            Request::Place {
                tab: PlaceTab::Mine,
                section: Some(Section::Doing),
                at: Some(At::Top),
                ..
            }
        ));
        for (word, section) in [
            ("doing", Section::Doing),
            ("inbox", Section::Inbox),
            ("waiting", Section::Waiting),
            ("done", Section::Done),
        ] {
            let mine = command("place", &args(&["o/r#1", "mine", word, "--account", "me"]))
                .ok()
                .unwrap();
            assert!(
                matches!(mine.request, Request::Place { tab: PlaceTab::Mine, section: Some(s), before: None, at: None, .. } if s == section),
                "{word}"
            );
        }
        for (words, tab) in [
            (
                &["o/r#1", "review", "done", "--account", "me"][..],
                PlaceTab::Review,
            ),
            (
                &["o/r#1", "mine", "done", "--account", "me"],
                PlaceTab::Mine,
            ),
        ] {
            let done = command("place", &args(words)).ok().unwrap();
            assert!(
                matches!(done.request, Request::Place { tab: t, section: Some(Section::Done), before: None, at: None, .. } if t == tab),
                "{words:?}"
            );
        }
        for bad in [
            &["o/r#1", "review", "done", "--top", "--account", "me"][..],
            &[
                "o/r#1",
                "mine",
                "done",
                "--before",
                "o/r#2",
                "--account",
                "me",
            ],
            &["o/r#1", "mine", "main", "--account", "me"],
            // The section of 0.7 and earlier is no value any more.
            &["o/r#1", "mine", "todo", "--account", "me"],
            &["o/r#1", "review", "todo", "--account", "me"],
            &["o/r#1", "mine", "Todo", "--account", "me"],
            &["o/r#1", "review", "main", "--account", "me"],
            &["o/r#1", "review", "--account", "me"],
            &["o/r#1", "mine", "--account", "me"],
            &["o/r#1", "mine", "--top", "--account", "me"],
            &[
                "o/r#1",
                "mine",
                "inbox",
                "--top",
                "--bottom",
                "--account",
                "me",
            ],
            &["o/r#1", "none", "--top", "--account", "me"],
            &[
                "o/r#1",
                "mine",
                "inbox",
                "--top",
                "--before",
                "o/r#2",
                "--account",
                "me",
            ],
        ] {
            assert!(command("place", &args(bad)).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn list_shows_the_labels_unless_the_setting_says_off() {
        let answer = |value: serde_json::Value| Ok(ConfigResponse { ok: true, value });
        assert!(show_labels_of(answer(serde_json::json!(true))));
        assert!(!show_labels_of(answer(serde_json::json!(false))));
        assert!(
            show_labels_of(answer(serde_json::json!("off"))),
            "a value that is no boolean takes the default"
        );
        assert!(
            show_labels_of(Err(ClientError::Remote {
                code: shiibar_gh_proto::Lenient::Known(shiibar_gh_proto::ErrorCode::Invalid),
                message: "unknown setting: show_labels".into(),
            })),
            "a refused request takes the default"
        );
    }

    /// DESIGN.md, "CLI (AI integration)": the text of the events the
    /// black-box tests do not cause.
    #[test]
    fn subscribe_lines_of_the_other_events() {
        let cases = [
            (
                r#"{"event":"account_removed","id":"1001"}"#,
                "account_removed 1001",
            ),
            (
                r#"{"event":"keychain_changed","keychain":"unavailable"}"#,
                "keychain_changed unavailable",
            ),
            (
                r#"{"event":"snapshot","accounts":[],"keychain":"ok","db_unreadable":true}"#,
                "snapshot keychain=ok db_unreadable=true accounts=-",
            ),
            (
                r#"{"event":"notify","notification":{"id":"n-1","type":"summary","account":"1001","owner":"o2","rows":["1001:A","1001:B"],"pr":null,"url":null,"title":"me · 2 new events","subtitle":"org · in 1 PR","body":null}}"#,
                "notify me · 2 new events | org · in 1 PR",
            ),
            (
                r#"{"event":"notify","notification":{"id":"n-2","type":"single","account":"1001","owner":"o2","rows":["1001:A"],"pr":"org/app#1","url":"u","title":"me · Comment on my PR","subtitle":"org/app #1 · T","body":"two\n  lines"}}"#,
                "notify me · Comment on my PR | org/app #1 · T | two lines",
            ),
            (r#"{"event":"later","x":1}"#, "later"),
            (r#"{"ok":false,"error":"x"}"#, r#"{"ok":false,"error":"x"}"#),
        ];
        for (line, want) in cases {
            assert_eq!(subscribe_line(&format!("{line}\n")), want, "{line}");
        }
    }

    #[test]
    fn days_left_round_up() {
        assert_eq!(days_left(1_000 + 86_400 * 6, 1_000), "6 days left");
        assert_eq!(days_left(1_000 + 86_400 * 5 + 1, 1_000), "6 days left");
        assert_eq!(days_left(1_000 + 10, 1_000), "1 day left");
        assert_eq!(days_left(1_000, 1_000), "0 days left");
        assert_eq!(days_left(900, 1_000), "0 days left");
    }

    #[test]
    fn search_takes_one_value() {
        let args = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let list = command("list", &args(&["--search", "api #407"]))
            .ok()
            .unwrap();
        assert!(matches!(
            list.request,
            Request::List { search: Some(ref s), .. } if s == "api #407"
        ));
        assert!(command("list", &args(&["--search"])).is_err());
        assert!(command("activity", &args(&["--search", "a", "--search", "b"])).is_err());
    }
}
