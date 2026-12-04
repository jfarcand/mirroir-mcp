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
// ABOUTME: Tests for the per-step Playwright emitter: each verb's statement, the literals it encodes,
// ABOUTME: and the comments it writes for steps that run outside the browser.

use std::error::Error as StdError;
use std::result::Result as StdResult;

use super::*;

type TestResult = StdResult<(), Box<dyn StdError>>;

fn emit(step: &SkillStep, ctx: &mut EmitContext) -> StdResult<String, Box<dyn StdError>> {
    let mut out = String::new();
    emit_step(step, ctx, &mut out)?;
    Ok(out)
}

#[test]
fn js_string_literal_escapes_special_chars() -> TestResult {
    assert_eq!(js_string_literal("hello", "ctx")?, "\"hello\"");
    assert_eq!(js_string_literal("a\"b", "ctx")?, "\"a\\\"b\"");
    assert_eq!(js_string_literal("line\nfeed", "ctx")?, "\"line\\nfeed\"");
    Ok(())
}

#[test]
fn bare_type_fills_the_element_the_preceding_tap_touched() -> TestResult {
    let mut ctx = EmitContext::default();
    let tapped = emit(&SkillStep::Tap(TapArgs::new("email".to_owned())), &mut ctx)?;
    assert_eq!(
        tapped,
        "  await _by(page, \"email\").click({ timeout: 30000 });\n"
    );
    let typed = emit(
        &SkillStep::Type(TypeArgs::new("ada@example.com".to_owned())),
        &mut ctx,
    )?;
    assert_eq!(
        typed,
        "  await _by(page, \"email\").fill(\"ada@example.com\", { timeout: 30000 });\n"
    );
    Ok(())
}

#[test]
fn type_with_no_preceding_touch_falls_back_to_the_focused_element() -> TestResult {
    let mut ctx = EmitContext::default();
    let typed = emit(&SkillStep::Type(TypeArgs::new("hi".to_owned())), &mut ctx)?;
    assert_eq!(
        typed,
        "  await page.locator(\":focus\").fill(\"hi\", { timeout: 30000 });\n"
    );
    Ok(())
}

#[test]
fn type_into_overrides_the_preceding_touch() -> TestResult {
    let mut ctx = EmitContext::default();
    let _ = emit(&SkillStep::Tap(TapArgs::new("send".to_owned())), &mut ctx)?;
    let typed = emit(
        &SkillStep::Type(TypeArgs {
            text: "hello".to_owned(),
            into: Some("prompt-input".to_owned()),
            last: false,
            timeout_s: Some(5),
        }),
        &mut ctx,
    )?;
    assert_eq!(
        typed,
        "  await _by(page, \"prompt-input\").fill(\"hello\", { timeout: 5000 });\n"
    );
    Ok(())
}

#[test]
fn assert_visible_gains_contains_and_last() -> TestResult {
    let mut ctx = EmitContext::default();
    let plain = emit(
        &SkillStep::AssertVisible(AssertArgs::new("welcome".to_owned())),
        &mut ctx,
    )?;
    assert_eq!(
        plain,
        "  await expect(_by(page, \"welcome\")).toBeVisible({ timeout: 30000 });\n"
    );
    let contains = emit(
        &SkillStep::AssertVisible(AssertArgs {
            label: "message-agent".to_owned(),
            contains: Some("4".to_owned()),
            last: true,
            timeout_s: None,
        }),
        &mut ctx,
    )?;
    assert_eq!(
        contains,
        "  await expect(_by(page, \"message-agent\").last()).toContainText(\"4\", { timeout: 30000 });\n"
    );
    Ok(())
}

#[test]
fn assert_not_visible_inverts_whichever_matcher_the_arguments_select() -> TestResult {
    let mut ctx = EmitContext::default();
    let hidden = emit(
        &SkillStep::AssertNotVisible(AssertArgs::new("error-toast".to_owned())),
        &mut ctx,
    )?;
    assert_eq!(
        hidden,
        "  await expect(_by(page, \"error-toast\")).toBeHidden({ timeout: 30000 });\n"
    );
    let lacks = emit(
        &SkillStep::AssertNotVisible(AssertArgs {
            label: "status".to_owned(),
            contains: Some("Error".to_owned()),
            last: false,
            timeout_s: None,
        }),
        &mut ctx,
    )?;
    assert_eq!(
        lacks,
        "  await expect(_by(page, \"status\")).not.toContainText(\"Error\", { timeout: 30000 });\n"
    );
    Ok(())
}

#[test]
fn swipe_parks_the_pointer_before_it_scrolls() -> TestResult {
    let mut ctx = EmitContext::default();
    let swiped = emit(&SkillStep::Swipe("down".to_owned()), &mut ctx)?;
    assert_eq!(
        swiped,
        "  await _center(page);\n  await page.mouse.wheel(0, 300);\n"
    );
    Ok(())
}

/// A line or paragraph separator in a `remember:` note would end the `//`
/// comment it is written into, and the rest would run as code.
#[test]
fn a_remember_note_cannot_break_out_of_its_comment() -> TestResult {
    let mut out = String::new();
    let note = "seen\u{2028}await page.close();\u{2029}x\u{0085}y".to_owned();
    emit_step(
        &SkillStep::Remember(note),
        &mut EmitContext::default(),
        &mut out,
    )?;
    for raw in ['\u{2028}', '\u{2029}', '\u{0085}'] {
        assert!(!out.contains(raw), "raw {raw:?} in {out:?}");
    }
    assert!(
        out.contains("seen\\u2028await page.close();\\u2029x\\u0085y"),
        "{out}"
    );
    assert_eq!(out.lines().count(), 1, "{out}");
    Ok(())
}
