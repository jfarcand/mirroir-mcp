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
// ABOUTME: Tests for VerifiedTextEntry and PasteNeedle: keyed runs, OCR-confirmed pastes, and honest failures.
// ABOUTME: A scripted screen stands in for OCR so paste arrival, loss, and ordering are deterministic.

import XCTest
import HelperLib
@testable import mirroir_mcp

final class VerifiedTextEntryTests: XCTestCase {

    /// A field on a scripted screen. Keystrokes land in it immediately; a paste
    /// lands only when `pasteArrives` says so, mirroring Universal Clipboard
    /// that either delivers or silently does not. Every effect is logged in
    /// order so tests can check that no clipboard write overtakes a check.
    private final class ScriptedField {
        var field = ""
        var log: [String] = []
        var pasteArrives: (String) -> Bool = { _ in true }
        /// Screen reads a pasted run takes to appear, by run; absent means at once.
        var readsBeforeArrival: [String: Int] = [:]
        var pending: (run: String, reads: Int)?
        var screenReadable = true
        var otherLines: [String] = []
        /// What the iPhone does to keystrokes as they land, as autocorrect does.
        var autocorrect: (String) -> String = { $0 }

        func entry(timeoutUs: UInt32 = 1_000, pollUs: UInt32 = 250) -> VerifiedTextEntry {
            VerifiedTextEntry(
                typeKeys: { run in
                    self.log.append("keys:\(run)")
                    self.field += self.autocorrect(run)
                    return nil
                },
                paste: { run in
                    self.log.append("paste:\(run)")
                    guard self.pasteArrives(run) else {
                        return TypeResult(success: true, error: nil)
                    }
                    if let reads = self.readsBeforeArrival[run] {
                        self.pending = (run, reads)
                    } else {
                        self.field += run
                    }
                    return TypeResult(success: true, error: nil)
                },
                readScreen: {
                    self.log.append("read")
                    if let pending = self.pending {
                        if pending.reads <= 1 {
                            self.field += pending.run
                            self.pending = nil
                        } else {
                            self.pending = (pending.run, pending.reads - 1)
                        }
                    }
                    return self.screenReadable ? self.otherLines + [self.field] : nil
                },
                sleep: { _ in },
                verifyTimeoutUs: timeoutUs,
                verifyPollUs: pollUs,
                windowChars: TimingConstants.pasteVerifyWindowChars
            )
        }
    }

    private func segments(_ parts: [(String, InputSimulation.TypeMethod)]) -> [InputSimulation.TypeSegment] {
        parts.map { InputSimulation.TypeSegment(text: $0.0, method: $0.1) }
    }

    // MARK: - Entry

    func testAllKeyedTextNeverTouchesTheClipboardAndIsReadBackOnce() {
        let screen = ScriptedField()
        let result = screen.entry().enter(segments([("hello world", .keyEvent)]))
        XCTAssertTrue(result.success, result.error ?? "")
        XCTAssertNil(result.notice)
        XCTAssertEqual(screen.log, ["read", "keys:hello world", "read"], "one read before the keys, one after")
        XCTAssertEqual(screen.field, "hello world")
    }

    func testAViewerCallTypesKeysWithoutReadingTheScreen() {
        let screen = ScriptedField()
        let result = ViewerCallScope.$current.withValue(ViewerCallScope.Call(frameWindowSize: nil)) {
            screen.entry().enter(segments([("hello", .keyEvent)]))
        }
        XCTAssertTrue(result.success, result.error ?? "")
        XCTAssertNil(result.notice)
        XCTAssertEqual(screen.log, ["keys:hello"], "the person typing watches the screen; no OCR read slows the keys")
    }

    func testAViewerCallStillConfirmsAPaste() {
        let screen = ScriptedField()
        let result = ViewerCallScope.$current.withValue(ViewerCallScope.Call(frameWindowSize: nil)) {
            screen.entry().enter(segments([("日本", .paste)]))
        }
        XCTAssertTrue(result.success, result.error ?? "")
        XCTAssertTrue(screen.log.contains("read"), "a paste is still confirmed on screen: \(screen.log)")
    }

    // MARK: - Keyed read-back

    /// Measured in Notes on an XR: "Thu teh adress is 12 Main st." landed as
    /// "They the adress is 12 Main st." five times out of five.
    func testAutocorrectedKeyedTextSucceedsWithANotice() {
        let screen = ScriptedField()
        screen.autocorrect = {
            $0.replacingOccurrences(of: "Thu", with: "They").replacingOccurrences(of: "teh", with: "the")
        }
        let result = screen.entry().enter(segments([("Thu teh adress is 12 Main st.", .keyEvent)]))
        XCTAssertTrue(result.success, "every keystroke was sent")
        let notice = result.notice ?? ""
        XCTAssertTrue(notice.contains("Thu teh adress is 12 Main st."), notice)
        XCTAssertTrue(notice.contains("autocorrect"), notice)
    }

    /// Measured in Notes on an XR (A/B run, 2026-11-04): "mirroir test" landed as
    /// "Mirroir test", and the agents spent 15-20 calls on it without being told.
    func testACapitalizedEntryIsReportedAsACaseChange() {
        let screen = ScriptedField()
        screen.autocorrect = { $0.prefix(1).uppercased() + $0.dropFirst() }
        let result = screen.entry().enter(segments([("mirroir test", .keyEvent)]))
        XCTAssertTrue(result.success)
        let notice = result.notice ?? ""
        XCTAssertTrue(notice.contains("changed the capitalization of \"mirroir test\""), notice)
        XCTAssertFalse(notice.contains("autocorrect"), "a case change is not a rewrite: \(notice)")
    }

    /// carnet#84, measured 2026-11-17 on an iOS 27 iPhone: "horloge" typed into
    /// Spotlight never landed, and the Home Screen's "Horloge" label behind it
    /// passed for the typed text, case aside.
    func testTextAlreadyOnScreenIsNotTakenForTheTypedText() {
        let screen = ScriptedField()
        screen.otherLines = ["Horloge", "Calendrier"]
        screen.autocorrect = { _ in "" }
        let result = screen.entry().enter(segments([("horloge", .keyEvent)]))
        XCTAssertTrue(result.success, "every keystroke was sent")
        let notice = result.notice ?? ""
        XCTAssertTrue(notice.contains("\"horloge\" is not what the screen shows"), notice)
    }

    func testTypedTextAlsoShownElsewhereIsSeenWhenItLands() {
        let screen = ScriptedField()
        screen.otherLines = ["horloge"]
        let result = screen.entry().enter(segments([("horloge", .keyEvent)]))
        XCTAssertNil(result.notice, result.notice ?? "")
    }

    func testTextShownWithItsOwnCaseGetsNoNotice() {
        let screen = ScriptedField()
        let result = screen.entry().enter(segments([("Bonjour le Monde", .keyEvent)]))
        XCTAssertNil(result.notice)
    }

    func testAnUnreadableScreenGivesNoNotice() {
        let screen = ScriptedField()
        screen.screenReadable = false
        let result = screen.entry().enter(segments([("a long line that wraps", .keyEvent)]))
        XCTAssertNil(result.notice, "an unreadable screen is no evidence of a mismatch")
    }

    func testKeyedTextTheFieldWrappedOverTwoLinesIsShown() {
        let wrapped = ScriptedField()
        wrapped.otherLines = ["a long line"]
        wrapped.autocorrect = { _ in "that wraps" }
        let shown = wrapped.entry().enter(segments([("a long line that wraps", .keyEvent)]))
        XCTAssertNil(shown.notice, "lines are read in order, so a wrapped line still matches")
    }

    func testEntryWithAPasteIsNotReadBackAsKeyedText() {
        let screen = ScriptedField()
        let result = screen.entry().enter(segments([("caf", .keyEvent), ("é", .paste)]))
        XCTAssertTrue(result.success, result.error ?? "")
        XCTAssertNil(result.notice)
    }

    func testPasteThatArrivesIsConfirmedAndTypingContinues() {
        let screen = ScriptedField()
        let result = screen.entry().enter(segments([
            ("a ", .keyEvent), ("<", .paste), (" b", .keyEvent),
        ]))
        XCTAssertTrue(result.success, result.error ?? "")
        XCTAssertEqual(screen.field, "a < b")
        XCTAssertEqual(screen.log, ["keys:a ", "read", "paste:<", "read", "keys: b"])
    }

    func testMissingPasteFailsAndNamesWhatWasNotConfirmed() {
        let screen = ScriptedField()
        screen.pasteArrives = { _ in false }
        let result = screen.entry(timeoutUs: 1_000, pollUs: 250).enter(segments([
            ("hi ", .keyEvent), ("\u{4e16}\u{754c}", .paste), (" ok", .keyEvent),
        ]))
        XCTAssertFalse(result.success, "a paste never seen must not pass")
        let error = result.error ?? ""
        XCTAssertTrue(error.contains("not seen on screen"), error)
        XCTAssertTrue(error.contains("Universal Clipboard"), error)
        XCTAssertTrue(error.contains("confirmed 3 character(s) \"hi \""), error)
        XCTAssertTrue(error.contains("not confirmed: \"\u{4e16}\u{754c} ok\""), error)
        XCTAssertFalse(screen.log.contains("keys: ok"), "entry stops at the lost paste")
        XCTAssertEqual(screen.log.filter { $0 == "read" }.count, 1 + 4,
                       "one baseline read, then one read per poll until the bounded wait ends")
    }

    func testAPasteHeldByThePastePermissionAlertNamesTheAlert() {
        let screen = ScriptedField()
        let alert = ["\u{201C}Muse\u{201D} would like to paste from \u{201C}MacBook Pro\u{201D}",
                     "Do you want to allow this?", "Don\u{2019}t Allow Paste", "Allow Paste"]
        // The paste brings up the alert instead of the text.
        screen.pasteArrives = { _ in screen.otherLines = alert; return false }
        let result = screen.entry().enter(segments([("\u{4e16}\u{754c}", .paste)]))
        XCTAssertFalse(result.success, "a held paste is not delivered")
        let error = result.error ?? ""
        XCTAssertTrue(error.contains("\"Allow Paste\" alert is on screen"), error)
        XCTAssertTrue(error.contains("Ask the user before tapping Allow Paste"), error)
        XCTAssertFalse(error.contains("Universal Clipboard"), "the alert, not the sync, held it: \(error)")
        XCTAssertFalse(screen.log.contains { $0.hasPrefix("tap") }, "nothing answers the prompt")
    }

    func testTheAlertsWordsAlreadyOnScreenDoNotHideAClipboardFailure() {
        // "Allow paste " is typed into the field, then the paste never arrives.
        let screen = ScriptedField()
        screen.pasteArrives = { _ in false }
        let result = screen.entry().enter(segments([("Allow paste ", .keyEvent), ("\u{4e16}\u{754c}", .paste)]))
        let error = result.error ?? ""
        XCTAssertTrue(error.contains("Universal Clipboard"), error)
        XCTAssertFalse(error.contains("alert is on screen"), error)
    }

    func testThePastePermissionAlertIsReadInEveryLineButNotInOrdinaryText() {
        XCTAssertEqual(VerifiedTextEntry.pastePermissionLines(in: ["Allow Paste"]), 1)
        XCTAssertEqual(VerifiedTextEntry.pastePermissionLines(
            in: ["\u{201C}Notes\u{201D} would like to paste from \u{201C}iPad\u{201D}", "Allow Paste"]), 2)
        XCTAssertEqual(VerifiedTextEntry.pastePermissionLines(in: ["Paste", "Copy", "Select All"]), 0)
        XCTAssertEqual(VerifiedTextEntry.pastePermissionLines(in: []), 0)
    }

    func testTheLoggedShapeOfTypedTextHoldsNoLetterOfIt() {
        XCTAssertEqual(VerifiedTextEntry.shape("Ail 2é!"), "Aaa.9a.")
        XCTAssertEqual(VerifiedTextEntry.shape(""), "")
    }

    func testAMissingPasteNamesAStaleLinkAsAFix() {
        let screen = ScriptedField()
        screen.pasteArrives = { _ in false }
        let error = screen.entry().enter(segments([("\u{4e16}\u{754c}", .paste)])).error ?? ""
        XCTAssertTrue(error.contains("lock and unlock the iPhone, or turn Handoff off and on"), error)
    }

    func testStalePasteOfAnotherValueIsNotMistakenForDelivery() {
        // A lagging sync pastes the device's previous clipboard: something
        // arrives, but not the run that was sent.
        let screen = ScriptedField()
        var firstPaste = true
        let entry = VerifiedTextEntry(
            typeKeys: { run in screen.field += run; return nil },
            paste: { run in
                screen.field += firstPaste ? run : "\u{4e16}\u{754c}"
                firstPaste = false
                return TypeResult(success: true, error: nil)
            },
            readScreen: { return [screen.field] },
            sleep: { _ in },
            verifyTimeoutUs: 1_000, verifyPollUs: 250,
            windowChars: TimingConstants.pasteVerifyWindowChars)
        let result = entry.enter(segments([
            ("\u{4e16}\u{754c}", .paste), (" ", .keyEvent), ("\u{3053}\u{3093}", .paste),
        ]))
        XCTAssertFalse(result.success, "the stale value re-pasted must fail the second run")
        XCTAssertTrue(result.error?.contains("not confirmed: \"\u{3053}\u{3093}\"") ?? false,
                      result.error ?? "")
    }

    func testSecondPasteIsWrittenOnlyAfterTheFirstIsSeen() {
        let screen = ScriptedField()
        screen.readsBeforeArrival = ["\u{4e16}": 2]
        let result = screen.entry().enter(segments([
            ("\u{4e16}", .paste), (" ", .keyEvent), ("\u{754c}", .paste),
        ]))
        XCTAssertTrue(result.success, result.error ?? "")
        XCTAssertEqual(screen.field, "\u{4e16} \u{754c}")
        XCTAssertEqual(screen.log, [
            "read", "paste:\u{4e16}", "read", "read",
            "keys: ",
            "read", "paste:\u{754c}", "read",
        ], "the second clipboard write waits until the first paste is seen")
    }

    func testEmojiPasteIsUnverifiableAndNeverReportedAsSuccess() {
        let screen = ScriptedField()
        let result = screen.entry().enter(segments([("party ", .keyEvent), ("\u{1f389}", .paste)]))
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.error?.contains("OCR cannot read them back") ?? false,
                      result.error ?? "")
        XCTAssertEqual(screen.log, ["keys:party ", "paste:\u{1f389}"],
                       "the emoji is still sent, then reported unverified")
    }

    func testUnreadableScreenFailsBeforePasting() {
        let screen = ScriptedField()
        screen.screenReadable = false
        let result = screen.entry().enter(segments([("\u{4e16}", .paste)]))
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.error?.contains("Could not read the screen") ?? false,
                      result.error ?? "")
        XCTAssertFalse(screen.log.contains { $0.hasPrefix("paste:") },
                       "no clipboard write when the result could never be confirmed")
    }

    func testRunAlreadyOnScreenElsewhereStillNeedsANewOccurrence() {
        // A label already showing the same text must not confirm the paste.
        let screen = ScriptedField()
        screen.otherLines = ["Search \u{4e16}\u{754c}"]
        screen.pasteArrives = { _ in false }
        let result = screen.entry().enter(segments([("\u{4e16}\u{754c}", .paste)]))
        XCTAssertFalse(result.success)
    }

    // MARK: - PasteNeedle

    func testNeedleIncludesTheTextTypedJustBeforeALoneGlyph() {
        XCTAssertEqual(PasteNeedle.make(entered: "if a ", run: "<", windowChars: 6), "ifa<")
        XCTAssertEqual(PasteNeedle.make(entered: "value is ", run: "<", windowChars: 6), "lueis<")
    }

    func testNeedleKeepsOnlyTheTailOfALongRun() {
        let run = "\u{3053}\u{3093}\u{306b}\u{3061}\u{306f}\u{4e16}\u{754c}"
        XCTAssertEqual(PasteNeedle.make(entered: "", run: run, windowChars: 6),
                       String(run.suffix(6)))
    }

    func testNeedleStopsAtTheLastNewline() {
        XCTAssertEqual(PasteNeedle.make(entered: "first\nx", run: "<", windowChars: 6), "x<")
    }

    func testNeedleIsNilForEmojiOnlyRuns() {
        XCTAssertNil(PasteNeedle.make(entered: "abc", run: "\u{1f389}\u{1f600}", windowChars: 6))
    }

    func testNeedleIsNilWhenARunMixesReadableAndEmoji() {
        // "完了🎉": a stale clipboard holding "完了" would match a needle of the
        // readable part alone, so the run as a whole is unverifiable.
        XCTAssertNil(PasteNeedle.make(entered: "", run: "\u{5b8c}\u{4e86}\u{1f389}", windowChars: 6))
    }

    func testStaleReadablePartOfAMixedRunIsNotReportedAsSuccess() {
        let screen = ScriptedField()
        screen.pasteArrives = { _ in false }
        screen.field = "\u{5b8c}\u{4e86}"
        let result = screen.entry().enter(segments([("\u{5b8c}\u{4e86}\u{1f389}", .paste)]))
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.error?.contains("OCR cannot read them back") ?? false,
                      result.error ?? "")
    }

    func testTypedSpotlightQueryAppearsAgain() {
        // Spotlight's recent searches may already list the name; typing must add one.
        let before = ["Recherches récentes", "Horloge"]
        XCTAssertTrue(PasteNeedle.appearedAgain(
            "Horloge", before: before, after: before + ["Horloge — Ouvrir"]))
    }

    func testStaleSpotlightQueryIsNotTakenForTheTypedName() {
        // The previous query swallowed the keystrokes: only "Safari" is shown.
        let stale = ["Safari — Ouvrir", "Meilleur résultat", "Safari"]
        XCTAssertFalse(PasteNeedle.appearedAgain("Horloge", before: stale, after: stale))
        XCTAssertFalse(PasteNeedle.appearedAgain(
            "Horloge", before: ["Horloge"], after: ["Horloge"]),
            "a name already on screen does not prove the keystrokes landed")
    }

    func testOccurrencesIgnoreSpacingAndCase() {
        XCTAssertEqual(PasteNeedle.occurrences(of: "ifa<", in: ["If a <", "if  A<b"]), 2)
        XCTAssertEqual(PasteNeedle.occurrences(of: "ifa<", in: ["nothing"]), 0)
    }
}
