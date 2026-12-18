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
// ABOUTME: Terminal tests: the tty decision table, the ssh check, OSC 52 and its base64, and the open flags.
// ABOUTME: Pure functions only; the real terminal is exercised through the FFI tests and the preview.

use mirroir_relay_tui::app::{OPEN_FLAG_ASCII, OPEN_FLAG_MONO, apply_flags};
use mirroir_relay_tui::error::{CODE_DUMB_TERMINAL, CODE_NOT_A_TERMINAL};
use mirroir_relay_tui::terminal::{base64, check_terminal, is_ssh, osc52, write_osc52};
use mirroir_relay_tui::theme::{ColorMode, GlyphSet, Theme};

use crate::common::{TRUECOLOR, TestResult};

#[test]
fn the_tty_decision_table() {
    let cases = [
        (true, true, Some("xterm-256color"), None),
        (false, true, Some("xterm"), Some(CODE_NOT_A_TERMINAL)),
        (true, false, Some("xterm"), Some(CODE_NOT_A_TERMINAL)),
        (false, false, None, Some(CODE_NOT_A_TERMINAL)),
        (true, true, Some("dumb"), Some(CODE_DUMB_TERMINAL)),
        (true, true, Some(""), Some(CODE_DUMB_TERMINAL)),
        (true, true, None, Some(CODE_DUMB_TERMINAL)),
    ];
    for (stdin, stdout, term, code) in cases {
        assert_eq!(
            check_terminal(stdin, stdout, term)
                .err()
                .map(|error| error.code()),
            code,
            "{stdin} {stdout} {term:?}"
        );
    }
}

#[test]
fn ssh_is_detected_by_either_variable() {
    let env = |pairs: &'static [(&'static str, &'static str)]| {
        move |name: &str| {
            pairs
                .iter()
                .find(|(key, _)| *key == name)
                .map(|(_, value)| (*value).to_owned())
        }
    };
    assert!(is_ssh(env(&[(
        "SSH_CONNECTION",
        "10.0.0.2 51000 10.0.0.1 22"
    )])));
    assert!(is_ssh(env(&[("SSH_TTY", "/dev/ttys003")])));
    assert!(!is_ssh(env(&[("SSH_TTY", "")])));
    assert!(!is_ssh(env(&[("TERM", "xterm")])));
}

#[test]
fn base64_matches_rfc_4648_vectors() {
    for (input, output) in [
        ("", ""),
        ("f", "Zg=="),
        ("fo", "Zm8="),
        ("foo", "Zm9v"),
        ("foob", "Zm9vYg=="),
        ("fooba", "Zm9vYmE="),
        ("foobar", "Zm9vYmFy"),
    ] {
        assert_eq!(base64(input.as_bytes()), output, "{input}");
    }
    assert_eq!(base64(&[0xff, 0xfe, 0x00]), "//4A");
}

#[test]
fn osc52_sets_the_clipboard_selection() -> TestResult {
    assert_eq!(osc52("K7QF-3WNA"), "\x1b]52;c;SzdRRi0zV05B\x07");
    let mut written = Vec::new();
    write_osc52(&mut written, "WDJB-MJHT")?;
    assert_eq!(String::from_utf8(written)?, osc52("WDJB-MJHT"));
    Ok(())
}

#[test]
fn open_flags_force_ascii_and_mono() {
    assert_eq!(apply_flags(TRUECOLOR, 0), TRUECOLOR);
    assert_eq!(
        apply_flags(TRUECOLOR, OPEN_FLAG_ASCII),
        Theme::new(ColorMode::TrueColor, GlyphSet::Ascii)
    );
    assert_eq!(
        apply_flags(TRUECOLOR, OPEN_FLAG_MONO),
        Theme::new(ColorMode::Mono, GlyphSet::Unicode)
    );
    assert_eq!(
        apply_flags(TRUECOLOR, OPEN_FLAG_ASCII | OPEN_FLAG_MONO),
        Theme::new(ColorMode::Mono, GlyphSet::Ascii)
    );
}
