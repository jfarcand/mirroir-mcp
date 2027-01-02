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
// ABOUTME: The JSON snapshot Swift sends on every draw: the screen to show and everything on it.
// ABOUTME: Every type rejects unknown fields, so a Swift/Rust drift fails loudly instead of drawing less.

//! The snapshot Swift sends on every draw.

use serde::Deserialize;

use crate::error::{Result, TuiError};

/// The screen to draw.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Screen {
    /// Setup step 1: this Mac's checks.
    Checks,
    /// Setup step 2: the pairing code to enter on the relay.
    Pair,
    /// Setup step 2, once the relay approved: "is that you?".
    Confirm,
    /// Setup step 3: the certificate authority's terms.
    Terms,
    /// Setup step 4: the background agent starting.
    Start,
    /// Setup step 5: the address to add as a connector.
    Connect,
    /// After setup: the live panel.
    Panel,
    /// Who the iPhone is shared with, and the screens that share it.
    Guests,
}

/// Where a setup step stands in the rail.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StepStatus {
    /// Finished.
    Done,
    /// The step on screen.
    Current,
    /// Not reached.
    Todo,
}

/// One step of the setup rail.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RailStep {
    /// The step's name ("This Mac", "Pair", ...).
    pub label: String,
    /// Where the step stands.
    pub status: StepStatus,
}

/// The outcome of a check or a status row.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    /// It works.
    Ok,
    /// It does not, and something has to be done.
    Fail,
    /// In progress.
    Wait,
    /// Neither good nor bad: a fact.
    Info,
}

/// One check (the `DoctorCheck` shape).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Check {
    /// What is checked ("Screen Recording").
    pub name: String,
    /// The outcome.
    pub status: Status,
    /// What was found.
    pub detail: String,
    /// What to do about a failure.
    #[serde(default)]
    pub fix_hint: Option<String>,
    /// A link that opens the place to fix it; `o` returns `open_fix` for it.
    #[serde(default)]
    pub fix_url: Option<String>,
}

/// The pairing code to enter on the relay's page.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Pair {
    /// The page to open.
    pub uri: String,
    /// The code to type there.
    pub code: String,
    /// When the code stops working, in seconds since the Unix epoch.
    pub expires_at: u64,
    /// The fingerprint of this Mac's key, shown so it can be compared on the relay.
    pub fingerprint: String,
    /// A progress note replacing "Waiting for you to approve it there".
    #[serde(default)]
    pub notice: Option<String>,
    /// The account confirmed here: the code is used, and this Mac is enrolling.
    #[serde(default)]
    pub approved_by: Option<String>,
}

/// The account the relay says approved the pairing.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Confirm {
    /// The account name the relay supplies.
    pub account: String,
    /// The sign-in provider ("GitHub").
    pub provider: String,
    /// The relay's host.
    pub host: String,
    /// When an unanswered question counts as no, in seconds since the Unix epoch.
    pub expires_at: u64,
}

/// The certificate authority's terms.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Terms {
    /// The hostname the certificate is for.
    pub hostname: String,
    /// The terms URL from the ACME directory.
    pub terms_url: String,
}

/// A status row: a coloured mark and a line of text.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Row {
    /// The mark's colour.
    pub status: Status,
    /// The text after the mark.
    pub detail: String,
    /// A muted note in a column to the right.
    #[serde(default)]
    pub note: Option<String>,
}

/// The rows of the Start step.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Start {
    /// The background agent.
    pub agent: Row,
    /// The relay tunnel.
    pub tunnel: Row,
    /// The certificate.
    pub certificate: Row,
}

/// Whether approval requests can reach the panel.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Listening {
    /// The panel is waiting for requests.
    On,
    /// Another `auth approve` holds the one approval wait.
    Busy,
    /// No `serve` is running, so no request can arrive.
    NoServe,
}

/// The panel's status rows and listening state.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Panel {
    /// The iPhone, as the running agent sees it.
    pub phone: Row,
    /// The relay tunnel.
    pub relay: Row,
    /// The certificate.
    pub certificate: Row,
    /// Whether requests can arrive.
    pub listening: Listening,
    /// Who watches or waits; absent when the iPhone is shared with nobody.
    #[serde(default)]
    pub guests: Option<Row>,
}

/// A client asking for access.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Pending {
    /// The client's name.
    pub client: String,
    /// Its redirect host.
    pub host: String,
    /// Seconds since it asked.
    pub age_s: u64,
    /// The code the person types on the client's page.
    pub code: String,
    /// The address the request came from.
    pub address: String,
}

/// A client already allowed.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Allowed {
    /// Its grant: what tells two rows that read the same apart.
    pub id: String,
    /// The client's name.
    pub client: String,
    /// Its redirect host.
    pub host: String,
    /// When it was allowed, already formatted ("Dec 16").
    pub since: String,
    /// When it was allowed, to the minute, already formatted ("Dec 16, 16:07").
    pub created: String,
    /// When it last renewed its access, already formatted.
    pub renewed: String,
    /// When its access ends, already formatted.
    pub ends: String,
}

/// One line of the guests screens. Swift words all of them; the library only lays them out.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum GuestLine {
    /// A section's title, with a rule after it.
    Heading {
        /// The title.
        text: String,
    },
    /// Body text, wrapped at words.
    Text {
        /// The words.
        text: String,
    },
    /// Secondary text, wrapped at words.
    Muted {
        /// The words.
        text: String,
    },
    /// Something to read first, behind the mark of its status.
    Notice {
        /// The mark.
        status: Status,
        /// The words.
        text: String,
    },
    /// One person of the list.
    Row {
        /// Whether the keys act on this one.
        #[serde(default)]
        selected: bool,
        /// The colour of the dot.
        status: Status,
        /// Who it is.
        name: String,
        /// What they do now.
        state: String,
        /// Since when.
        since: String,
        /// When their share ends.
        until: String,
    },
    /// A warning under the person above it.
    Note {
        /// The words.
        text: String,
    },
    /// A label and its value, which is never cut.
    Field {
        /// The label.
        label: String,
        /// The value.
        value: String,
        /// The colour of a dot before the value.
        #[serde(default)]
        status: Option<Status>,
        /// Whether the value is what the keys typed now change.
        #[serde(default)]
        selected: bool,
    },
    /// An instruction and the value to read out, which is never cut.
    Step {
        /// The instruction.
        text: String,
        /// The value.
        value: String,
    },
    /// A value alone, never cut.
    Value {
        /// The value.
        text: String,
    },
    /// An empty line.
    Blank,
}

/// One key of the guests screens.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct GuestKey {
    /// The key's name.
    pub key: String,
    /// What it does.
    pub label: String,
    /// What it does, in a narrow window.
    pub short: String,
}

/// The guests screen on show.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Guests {
    /// Its lines, top to bottom.
    pub lines: Vec<GuestLine>,
    /// Its keys. `q` leaves the app only when it is one of them, so that a name can hold a q.
    pub keys: Vec<GuestKey>,
    /// The private link on show, which `c` copies.
    #[serde(default)]
    pub link: Option<String>,
}

/// Whether a message reports a failure.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MessageKind {
    /// Something failed.
    Error,
    /// A plain note.
    Info,
}

/// A one-line message above the keys.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Message {
    /// Whether it reports a failure.
    pub kind: MessageKind,
    /// The text.
    pub text: String,
}

/// The whole snapshot.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct State {
    /// The screen to draw.
    pub screen: Screen,
    /// mirroir-mcp's version, shown in the frame's title.
    #[serde(default)]
    pub version: Option<String>,
    /// The setup steps.
    #[serde(default)]
    pub rail: Vec<RailStep>,
    /// The checks.
    #[serde(default)]
    pub checks: Vec<Check>,
    /// The pairing code.
    #[serde(default)]
    pub pair: Option<Pair>,
    /// The pairing question.
    #[serde(default)]
    pub confirm: Option<Confirm>,
    /// The certificate terms.
    #[serde(default)]
    pub terms: Option<Terms>,
    /// The Start rows.
    #[serde(default)]
    pub start: Option<Start>,
    /// The connector address.
    #[serde(default)]
    pub mcp_url: Option<String>,
    /// The panel rows.
    #[serde(default)]
    pub panel: Option<Panel>,
    /// The clients asking for access.
    #[serde(default)]
    pub pending: Vec<Pending>,
    /// The clients already allowed.
    #[serde(default)]
    pub allowed: Vec<Allowed>,
    /// The guests screen.
    #[serde(default)]
    pub guests: Option<Guests>,
    /// A one-line message.
    #[serde(default)]
    pub message: Option<Message>,
}

impl State {
    /// Parses a snapshot from JSON.
    ///
    /// # Errors
    /// [`TuiError::BadState`] when the text is not JSON of this shape, an unknown field included.
    pub fn from_json(json: &str) -> Result<Self> {
        serde_json::from_str(json).map_err(|source| TuiError::BadState { source })
    }
}
