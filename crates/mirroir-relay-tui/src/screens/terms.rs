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
// ABOUTME: Setup step 3, "Certificate": the hostname and the certificate authority's terms to accept.
// ABOUTME: `a` accepts them for this run only; `t` opens them.

//! Setup step 3: the certificate terms.

use ratatui::text::Line;

use crate::screens::text::{plain, value};
use crate::screens::{Body, View};

/// Columns before the hostname and the URL.
const VALUE_INDENT: usize = 4;

/// The body: what the certificate is for and whose terms it needs.
#[must_use]
pub fn body(view: &View) -> Body {
    let theme = view.theme;
    let mut lines = Vec::new();
    if let Some(terms) = &view.state.terms {
        lines.push(plain("Your Mac gets its own certificate for", theme));
        lines.push(Line::default());
        lines.push(value(&terms.hostname, VALUE_INDENT, theme));
        lines.push(Line::default());
        lines.push(plain(
            "from Let's Encrypt, so traffic is encrypted end to end:",
            theme,
        ));
        lines.push(plain(
            "the relay passes it along but cannot read it.",
            theme,
        ));
        lines.push(Line::default());
        lines.push(plain("Let's Encrypt asks you to accept its terms:", theme));
        lines.push(value(&terms.terms_url, 0, theme));
    }
    Body {
        lines,
        wrap: true,
        focus: None,
        fixed: 0,
    }
}
