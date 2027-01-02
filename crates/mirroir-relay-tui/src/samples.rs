/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */
// ABOUTME: Realistic sample snapshots of every screen, for the preview binary and the rendering tests.
// ABOUTME: relay.mirroir.dev, a 16-character host, a Claude and a ChatGPT request, two allowed clients.

//! Sample snapshots of every screen.

use std::cmp::Ordering;

use crate::state::{
    Allowed, Check, Confirm, GuestKey, GuestLine, Guests, Listening, Message, MessageKind, Pair,
    Panel, Pending, RailStep, Row, Screen, Start, State, Status, StepStatus, Terms,
};

/// A fixed "now" for the tests: 2026-12-18 12:00:00 UTC.
pub const NOW: u64 = 1_797_595_200;
/// The sample Mac's relay host.
pub const HOST: &str = "4sesembvkosw6o3t.relay.mirroir.dev";
/// The sample connector address.
pub const MCP_URL: &str = "https://4sesembvkosw6o3t.relay.mirroir.dev/mcp";
/// The sample pairing code.
pub const PAIR_CODE: &str = "WDJB-MJHT";
/// The sample Claude request's approval code.
pub const CLAUDE_CODE: &str = "K7QF-3WNA";
/// The sample `ChatGPT` request's approval code.
pub const CHATGPT_CODE: &str = "P2XM-8RDC";
/// The sample terms URL.
pub const TERMS_URL: &str = "https://letsencrypt.org/documents/LE-SA-v1.5.pdf";
/// The screens in setup order, then the panel.
pub const SCREENS: [Screen; 8] = [
    Screen::Checks,
    Screen::Pair,
    Screen::Confirm,
    Screen::Terms,
    Screen::Start,
    Screen::Connect,
    Screen::Panel,
    Screen::Guests,
];

/// The name of a screen, as the preview takes it on its command line.
#[must_use]
pub const fn name(screen: Screen) -> &'static str {
    match screen {
        Screen::Checks => "checks",
        Screen::Pair => "pair",
        Screen::Confirm => "confirm",
        Screen::Terms => "terms",
        Screen::Start => "start",
        Screen::Connect => "connect",
        Screen::Panel => "panel",
        Screen::Guests => "guests",
    }
}

/// The sample snapshot of a screen, its countdowns counted from `now`.
#[must_use]
pub fn sample(screen: Screen, now: u64) -> State {
    let mut state = base(screen);
    match screen {
        Screen::Checks => state.checks = mac_checks(),
        Screen::Pair => {
            state.pair = Some(Pair {
                uri: "https://relay.mirroir.dev/pair".to_owned(),
                code: PAIR_CODE.to_owned(),
                expires_at: now + 581,
                fingerprint: "SHA256:q3Vx9mT2rL8kP4wN7cJ1hF6yB0dZ5sA".to_owned(),
                notice: None,
                approved_by: None,
            });
        }
        Screen::Confirm => {
            state.confirm = Some(Confirm {
                account: "ada@example.com".to_owned(),
                provider: "GitHub".to_owned(),
                host: "relay.mirroir.dev".to_owned(),
                expires_at: now + 120,
            });
        }
        Screen::Terms => {
            state.terms = Some(Terms {
                hostname: HOST.to_owned(),
                terms_url: TERMS_URL.to_owned(),
            });
        }
        Screen::Start => {
            state.start = Some(Start {
                agent: row(Status::Ok, "Background agent installed", None),
                tunnel: row(Status::Ok, "Connected to relay.mirroir.dev", None),
                certificate: row(Status::Wait, "Getting the certificate", None),
            });
            state.checks = agent_checks();
        }
        Screen::Connect => state.mcp_url = Some(MCP_URL.to_owned()),
        Screen::Guests => {
            state.rail = Vec::new();
            state.mcp_url = Some(MCP_URL.to_owned());
            state.guests = Some(guests());
        }
        Screen::Panel => {
            state.rail = Vec::new();
            state.mcp_url = Some(MCP_URL.to_owned());
            state.panel = Some(Panel {
                phone: row(Status::Ok, "connected", None),
                relay: row(Status::Ok, "online", Some("relay.mirroir.dev")),
                certificate: row(Status::Ok, "valid", Some("renews in 61 days")),
                listening: Listening::On,
                guests: None,
            });
            state.pending = pending();
            state.allowed = vec![
                Allowed {
                    id: "grant-chatgpt".to_owned(),
                    client: "ChatGPT".to_owned(),
                    host: "chatgpt.com".to_owned(),
                    since: "Dec 16".to_owned(),
                    created: "Dec 16, 16:07".to_owned(),
                    renewed: "Dec 18, 11:42".to_owned(),
                    ends: "Jan 15, 16:07".to_owned(),
                },
                Allowed {
                    id: "grant-claude".to_owned(),
                    client: "Claude".to_owned(),
                    host: "claude.ai".to_owned(),
                    since: "Dec 3".to_owned(),
                    created: "Dec 3, 10:30".to_owned(),
                    renewed: "Dec 18, 09:15".to_owned(),
                    ends: "Jan 2, 10:30".to_owned(),
                },
            ];
        }
    }
    state
}

/// The sample list of guests: one watching, one waiting and selected, one away.
#[must_use]
pub fn guests() -> Guests {
    let person =
        |selected, status, name: &str, state: &str, since: &str, until: &str| GuestLine::Row {
            selected,
            status,
            name: name.to_owned(),
            state: state.to_owned(),
            since: since.to_owned(),
            until: until.to_owned(),
        };
    let key = |key: &str, label: &str| GuestKey {
        key: key.to_owned(),
        label: label.to_owned(),
        short: label.to_owned(),
    };
    Guests {
        lines: vec![
            GuestLine::Heading {
                text: "Guests".to_owned(),
            },
            GuestLine::Text {
                text: "Robin is watching. Priya is waiting: select them and press enter."
                    .to_owned(),
            },
            GuestLine::Blank,
            person(
                false,
                Status::Ok,
                "Robin",
                "watching now",
                "since 13:50",
                "until Dec 31, 18:00",
            ),
            person(
                true,
                Status::Wait,
                "Priya",
                "waiting for you",
                "opened the link 14:30",
                "until 22:20",
            ),
            GuestLine::Note {
                text: "1 wrong code, 14:31".to_owned(),
            },
            person(
                false,
                Status::Info,
                "Marcus",
                "not watching",
                "last seen 14:05",
                "until 14:50",
            ),
        ],
        keys: vec![
            key("updown", "select"),
            key("enter", "open"),
            key("esc", "back"),
            key("q", "quit"),
        ],
        link: None,
    }
}

/// Every sample, in [`SCREENS`] order.
#[must_use]
pub fn all(now: u64) -> Vec<State> {
    SCREENS.iter().map(|screen| sample(*screen, now)).collect()
}

/// A one-line message, for the screens that show one.
#[must_use]
pub fn message(kind: MessageKind, text: &str) -> Message {
    Message {
        kind,
        text: text.to_owned(),
    }
}

/// The two sample requests: Claude, then `ChatGPT`.
#[must_use]
pub fn pending() -> Vec<Pending> {
    vec![
        Pending {
            client: "Claude".to_owned(),
            host: "claude.ai".to_owned(),
            age_s: 2,
            code: CLAUDE_CODE.to_owned(),
            address: "203.0.113.7".to_owned(),
        },
        Pending {
            client: "ChatGPT".to_owned(),
            host: "chatgpt.com".to_owned(),
            age_s: 74,
            code: CHATGPT_CODE.to_owned(),
            address: "203.0.113.7".to_owned(),
        },
    ]
}

fn base(screen: Screen) -> State {
    State {
        screen,
        version: Some("0.56.0".to_owned()),
        rail: rail(screen),
        checks: Vec::new(),
        pair: None,
        confirm: None,
        terms: None,
        start: None,
        mcp_url: None,
        panel: None,
        pending: Vec::new(),
        allowed: Vec::new(),
        guests: None,
        message: None,
    }
}

/// The rail with the step of `screen` current (Confirm is part of Pair).
fn rail(screen: Screen) -> Vec<RailStep> {
    let current = match screen {
        Screen::Checks => 0,
        Screen::Pair | Screen::Confirm => 1,
        Screen::Terms => 2,
        Screen::Start => 3,
        Screen::Connect | Screen::Panel | Screen::Guests => 4,
    };
    ["This Mac", "Pair", "Certificate", "Start", "Connect"]
        .into_iter()
        .enumerate()
        .map(|(position, label)| RailStep {
            label: label.to_owned(),
            status: match position.cmp(&current) {
                Ordering::Less => StepStatus::Done,
                Ordering::Equal => StepStatus::Current,
                Ordering::Greater => StepStatus::Todo,
            },
        })
        .collect()
}

fn row(status: Status, detail: &str, note: Option<&str>) -> Row {
    Row {
        status,
        detail: detail.to_owned(),
        note: note.map(str::to_owned),
    }
}

fn check(
    name: &str,
    status: Status,
    detail: &str,
    fix_hint: Option<&str>,
    fix_url: Option<&str>,
) -> Check {
    Check {
        name: name.to_owned(),
        status,
        detail: detail.to_owned(),
        fix_hint: fix_hint.map(str::to_owned),
        fix_url: fix_url.map(str::to_owned),
    }
}

fn mac_checks() -> Vec<Check> {
    vec![
        check("mirroir-mcp", Status::Ok, "0.56.0", None, None),
        check("macOS", Status::Ok, "27.2.1", None, None),
        check("iPhone Mirroring", Status::Ok, "installed", None, None),
        check(
            "Relay",
            Status::Info,
            "not paired: the next step pairs it",
            None,
            None,
        ),
    ]
}

fn agent_checks() -> Vec<Check> {
    vec![
        check("Accessibility", Status::Ok, "allowed", None, None),
        check(
            "Screen Recording",
            Status::Fail,
            "not allowed",
            Some("Open System Settings > Privacy > Screen Recording, turn on mirroir-mcp."),
            Some("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"),
        ),
        check(
            "iPhone",
            Status::Wait,
            "waiting for iPhone Mirroring",
            None,
            None,
        ),
    ]
}
