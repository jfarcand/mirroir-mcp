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
// ABOUTME: Emits a runnable .mirroir/apps/<slug>/ iOS leg from a finished exploration.
// ABOUTME: Writes one ios scenario per replayable flow, declares each in SAMPLE.md and the plan; never web files.

import Foundation
import HelperLib

/// Emits the iOS leg of the shared `.mirroir/apps/<slug>/` contract from a finished
/// `generate_skill` capture. The web leg (real DOM selectors, runnable) is authored
/// separately by the maintainers' `mirroir-onboard` agent skill (kept in Async-IO/savoir),
/// which drives the running web app through chrome-devtools-mcp. This emitter is
/// purely additive — it writes one `.ios.yaml` scenario per flow, declares each
/// in `SAMPLE.md` and a `must_pass` plan entry, and never overwrites a file the
/// web leg owns.
enum MirroirAppTreeEmitter {

    /// One captured walk to emit as its own `scenarios/<flow>.ios.yaml`.
    struct Flow: Sendable {
        /// Human name of the flow; its slug names the scenario file.
        let name: String
        /// The linear walk: the launch screen, then each screen an action reached.
        let screens: [ExploredScreen]
    }

    /// Paths written by an emit, surfaced to the caller for the MCP result text.
    struct EmitResult: Sendable {
        let appDir: URL
        /// One scenario per emitted flow, in the order SAMPLE.md declares them.
        let scenarioPaths: [URL]
        /// Human-readable note: SAMPLE.md was created, extended, or already declared every flow.
        let sampleNote: String
        /// Human-readable note: the plan was created/updated, or a copy-paste snippet.
        let planNote: String
        /// Flows left out because their walk cannot replay, in name order.
        let dropped: [DroppedFlow]
        /// Human-readable note: `.mirroir/drift-defaults.yaml` was created or kept.
        let driftDefaultsNote: String
    }

    /// A flow the emit left out, and the formatter's reason it cannot replay.
    struct DroppedFlow: Sendable, Equatable {
        let flow: String
        let reason: String
    }

    /// Errors the emitter surfaces to the caller.
    enum EmitError: LocalizedError, Equatable {
        /// The resolved `.mirroir/` would be the runner's `~/.mirroir` pack home.
        case noConsumerRoot
        /// The exploration produced no walk to emit.
        case noFlows(appName: String)
        /// A flow holds no screen at all, not even the launch.
        case emptyWalk(flow: String)
        /// The exploration stopped before finishing (paused, trapped, or could
        /// not relaunch), so it produced no graph to emit flows from.
        case explorationUnfinished(appName: String, outcome: String)
        /// Every flow's walk holds a step a replay cannot perform, so no
        /// scenario was written. `dropped` names each flow and why.
        case noReplayableFlow(appName: String, dropped: [DroppedFlow])
        /// The scenarios were written, but the existing, human-owned `SAMPLE.md`
        /// does not declare `undeclared` of them, so `mirroir-run` would never
        /// replay those. `snippet` is the exact text to paste under
        /// `session.scenarios.must_pass`; `stale` names declared iOS flows this
        /// emit did not produce; `dropped` names the flows left out because
        /// their walk cannot replay, and why. An owned `SAMPLE.md` whose
        /// `must_pass` list cannot be located unambiguously raises it too.
        /// `planError` describes the plan entry's failure when `mirroir.yaml`
        /// could not be updated either, with the entry to paste.
        case undeclaredFlows(
            sample: String, undeclared: [String], snippet: String, stale: [String],
            dropped: [DroppedFlow], planError: String?)
        /// The emitter owns `mirroir.yaml` but cannot locate its
        /// `plan.must_pass` list unambiguously, so the `slug` entry was not
        /// added; `snippet` is the entry to paste there.
        case unplacedPlanEntry(plan: String, slug: String, snippet: String)
        /// The tree has no `drift-defaults.yaml` and no mirroir-skills copy
        /// exists at any of `searched`, so the global threshold layer
        /// `mirroir-run` requires cannot be seeded. Nothing was emitted.
        case driftDefaultsMissing(searched: [String])
        /// No `text-cleanup.md` exists at any of `searched`, so landmarks would
        /// keep OCR markers and merged lines a replay's read does not
        /// reproduce. Nothing was emitted.
        case textCleanupMissing(searched: [String])
        var errorDescription: String? {
            switch self {
            case .noConsumerRoot:
                return "no .mirroir/ found by walking up from the working directory — " +
                    "pass output_dir or run the MCP from your consumer repo " +
                    "(refusing to emit into ~/.mirroir)"
            case .noFlows(let appName):
                return "emit requested but the exploration of \(appName) produced no walk " +
                    "to write; nothing was emitted"
            case .emptyWalk(let flow):
                return "emit requested but flow \"\(flow)\" captured no screen; nothing was emitted"
            case .explorationUnfinished(let appName, let outcome):
                return "emit requested but the exploration of \(appName) did not finish " +
                    "(\(outcome)); nothing was emitted"
            case .noReplayableFlow(let appName, let dropped):
                return "emit requested but no flow of \(appName) can replay; nothing was " +
                    "emitted:\n" + MirroirAppTreeEmitter.droppedList(dropped)
            case .undeclaredFlows(
                let sample, let undeclared, let snippet, let stale, let dropped, let planError):
                let droppedNote = dropped.isEmpty ? "" :
                    "\nalso dropped (a step no replay can perform; no scenario written):\n" +
                    MirroirAppTreeEmitter.droppedList(dropped)
                let planNote = planError.map { "\nthe plan was not updated either: \($0)" } ?? ""
                return "wrote \(undeclared.joined(separator: ", ")) but \(sample) does not " +
                    "declare them, so mirroir-run will not replay them; add these lines to " +
                    "SAMPLE.md under session.scenarios.must_pass:\n\(snippet)" +
                    MirroirManifestUpsert.staleNote(stale) + droppedNote + planNote
            case .unplacedPlanEntry(let plan, let slug, let snippet):
                return "\(plan) has no single plan.must_pass block list to add '\(slug)' to; " +
                    "add this entry under plan.must_pass:\n\(snippet)"
            case .driftDefaultsMissing(let searched):
                return "no \(DriftDefaultsSeeder.fileName) in the mirroir-skills checkout " +
                    "(searched: \(searched.joined(separator: ", "))); mirroir-run requires " +
                    "the global threshold layer, so nothing was emitted — install mirroir-skills " +
                    "or add .mirroir/\(DriftDefaultsSeeder.fileName)"
            case .textCleanupMissing(let searched):
                return "no \(ComponentLoader.textCleanupFileName) in the mirroir-skills checkout " +
                    "(searched: \(searched.joined(separator: ", "))); without it the emitted " +
                    "landmarks keep OCR markers a replay does not read, so nothing was emitted " +
                    "— install mirroir-skills (clone it into ~/.mirroir-mcp/skills)"
            }
        }
    }

    /// Emit the iOS oracle leg for `appName`: one scenario per replayable
    /// flow, every one declared under `must_pass` in `SAMPLE.md`, plus the
    /// plan entry.
    ///
    /// Flows are written in slug order — the order a graph walk produced them
    /// in is not stable — and two flows whose names slug alike are told apart
    /// by a numeric suffix. Every flow is rendered before anything is written.
    /// A flow whose walk holds a step the scenario grammar cannot express, or
    /// a label a replay could not find, is dropped and named in
    /// `EmitResult.dropped`; only when every flow is dropped is the emit
    /// refused, leaving the tree untouched. The emitter owns each `.ios.yaml`
    /// it writes and overwrites it on re-emit; `APP.md` is created when
    /// absent and never rewritten. `.mirroir/drift-defaults.yaml` — the
    /// global threshold layer `mirroir-run` requires — is copied from the
    /// first of `driftDefaultsCandidates` that exists when the tree has none,
    /// and an existing one is never overwritten; with neither, the emit is
    /// refused before anything is written. So is an emit that finds
    /// `text-cleanup.md` at none of `textCleanupCandidates`: landmarks are
    /// taken from cleaned OCR segments, and without the rules they would be
    /// raw lines a replay's read does not reproduce. Each wait takes a
    /// `landmarks` anchor the arrival screen shows before any other text, and
    /// never a text the policy excludes.
    ///
    /// `SAMPLE.md` and `mirroir.yaml` are created with an ownership marker
    /// and kept current by later emits (`MirroirManifestUpsert`), which insert
    /// into their `must_pass` lists in place. A `SAMPLE.md` without that
    /// marker is a human's and is checked last: a written flow it does not
    /// declare is an `undeclaredFlows` error carrying the lines to paste and
    /// the flows dropped as unreplayable — `mirroir-run` replays only what SAMPLE.md
    /// declares, so a flow written but undeclared is not emitted in any sense
    /// that matters. Declared iOS flows this emit did not produce are named,
    /// in that error or in the success note; they stay on disk and declared.
    ///
    /// - Throws: `EmitError` when there is nothing to emit, no replayable
    ///   flow, no consumer root, no text cleanup rules, no drift-defaults layer to seed, a written flow SAMPLE.md does not declare and
    ///   the emitter cannot add, a plan entry it cannot place, or a
    ///   file-system error.
    static func emit(
        appName: String,
        flows: [Flow],
        outputDir: String? = nil,
        root: URL? = nil,
        driftDefaultsCandidates: [String] = DriftDefaultsSeeder.candidatePaths(),
        textCleanupCandidates: [String] = ComponentLoader.textCleanupCandidates(),
        landmarks: ScenarioStepFormatter.LandmarkPolicy = ScenarioStepFormatter.LandmarkPolicy()
    ) throws -> EmitResult {
        guard !flows.isEmpty else { throw EmitError.noFlows(appName: appName) }
        guard textCleanupCandidates.contains(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw EmitError.textCleanupMissing(searched: textCleanupCandidates)
        }
        if let empty = flows.first(where: { $0.screens.isEmpty }) {
            throw EmitError.emptyWalk(flow: empty.name)
        }
        guard let mirroirRoot = root ?? MirroirRootLocator.resolve(explicitDir: outputDir) else {
            throw EmitError.noConsumerRoot
        }
        let (scenarios, dropped) = try renderScenarios(
            appName: appName, flows: flows, landmarks: landmarks)
        guard !scenarios.isEmpty else {
            throw EmitError.noReplayableFlow(appName: appName, dropped: dropped)
        }
        let driftDefaults = try DriftDefaultsSeeder.plan(
            mirroirRoot: mirroirRoot, candidates: driftDefaultsCandidates)

        let slug = slugify(appName)
        let appDir = mirroirRoot.appendingPathComponent("apps/\(slug)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(
            at: appDir.appendingPathComponent("scenarios", isDirectory: true),
            withIntermediateDirectories: true)

        var scenarioPaths: [URL] = []
        for scenario in scenarios {
            let path = appDir.appendingPathComponent(scenario.file)
            try scenario.yaml.write(to: path, atomically: true, encoding: .utf8)
            scenarioPaths.append(path)
        }

        // APP.md is the shared contract's human doc — the web leg owns the canonical
        // one, so only seed a banner when the dir doesn't already have it.
        let appMd = appDir.appendingPathComponent("APP.md")
        if !fm.fileExists(atPath: appMd.path) {
            try appMdBanner(appName: appName).write(to: appMd, atomically: true, encoding: .utf8)
        }

        let driftDefaultsNote = try DriftDefaultsSeeder.apply(driftDefaults)

        // The plan's error is raised after SAMPLE.md is brought current, and
        // SAMPLE.md goes last, so either error leaves every other file in place.
        // When both fail, SAMPLE.md's error carries the plan's, so one result
        // names every line to paste.
        let plan = Result { try MirroirManifestUpsert.upsertPlan(mirroirRoot: mirroirRoot, slug: slug) }
        let sampleNote: String
        do {
            sampleNote = try MirroirManifestUpsert.upsertSample(
                appDir: appDir, appName: appName, scenarios: scenarios.map(\.file))
        } catch EmitError.undeclaredFlows(let sample, let undeclared, let snippet, let stale, _, _) {
            var planError: String?
            if case .failure(let error) = plan {
                planError = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
            throw EmitError.undeclaredFlows(
                sample: sample, undeclared: undeclared, snippet: snippet, stale: stale,
                dropped: dropped, planError: planError)
        }
        let planNote = try plan.get()
        return EmitResult(
            appDir: appDir, scenarioPaths: scenarioPaths,
            sampleNote: sampleNote, planNote: planNote, dropped: dropped,
            driftDefaultsNote: driftDefaultsNote
        )
    }

    /// One line per dropped flow: its name and why it cannot replay.
    static func droppedList(_ dropped: [DroppedFlow]) -> String {
        dropped.map { "    \($0.flow): \($0.reason)" }.joined(separator: "\n")
    }

    // MARK: - Private

    /// One rendered scenario: its path under the app dir and its YAML.
    private struct RenderedScenario {
        let file: String
        let yaml: String
    }

    /// Render every flow, ordered by slug (then by its steps, so equal slugs
    /// order the same way on every run). A repeated slug takes the first
    /// suffix `-2`, `-3`… that no other flow's slug — its own or suffixed —
    /// holds, so "Foo", "Foo" and "Foo 2" write three distinct files. A flow
    /// the formatter refuses is dropped, with its reason, before slugs are
    /// assigned, so it takes none.
    private static func renderScenarios(
        appName: String, flows: [Flow], landmarks: ScenarioStepFormatter.LandmarkPolicy
    ) throws -> (scenarios: [RenderedScenario], dropped: [DroppedFlow]) {
        var dropped: [DroppedFlow] = []
        let keyed = flows.compactMap { flow -> (slug: String, flow: Flow, body: String)? in
            let slug = slugify(flow.name.isEmpty ? "capture" : flow.name)
            do {
                let body = try ScenarioStepFormatter.scenarioYAML(
                    name: slug, appName: appName, screens: flow.screens, landmarks: landmarks)
                return (slug, flow, body)
            } catch {
                dropped.append(DroppedFlow(
                    flow: flow.name.isEmpty ? slug : flow.name,
                    reason: error.localizedDescription))
                return nil
            }
        }
        let ordered = keyed.sorted { ($0.slug, $0.body) < ($1.slug, $1.body) }
        var taken = Set(ordered.map(\.slug))
        var used: Set<String> = []
        let scenarios = try ordered.map { entry -> RenderedScenario in
            var slug = entry.slug
            if used.contains(slug) {
                var suffix = 2
                while taken.contains("\(entry.slug)-\(suffix)") { suffix += 1 }
                slug = "\(entry.slug)-\(suffix)"
                taken.insert(slug)
            }
            used.insert(slug)
            let yaml = slug == entry.slug ? entry.body : try ScenarioStepFormatter.scenarioYAML(
                name: slug, appName: appName, screens: entry.flow.screens, landmarks: landmarks)
            return RenderedScenario(file: "scenarios/\(slug).ios.yaml", yaml: yaml)
        }
        let byName = dropped.sorted { ($0.flow, $0.reason) < ($1.flow, $1.reason) }
        return (scenarios, byName)
    }

    /// Lowercase, collapse non-alphanumerics to single dashes, trim. Never empty.
    static func slugify(_ value: String) -> String {
        var out = ""
        var lastDash = false
        for c in value.lowercased() {
            if c.isLetter || c.isNumber {
                out.append(c)
                lastDash = false
            } else if !out.isEmpty && !lastDash {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "app" : out
    }

    private static func appMdBanner(appName: String) -> String {
        """
        # \(appName) — iOS capture (mirroir-mcp)

        The **iOS leg** of this app dir is emitted by mirroir-mcp from an
        iPhone Mirroring walk: `generate_skill` (explore, or start/capture/finish),
        `save_compiled` (a skill run step by step), or `mirroir-mcp record` (a
        hand-driven session). Each `scenarios/<flow>.ios.yaml` is a faithful
        **linear** record of the walk, opened by
        `target: { kind: ios }`, waiting for each screen a tap reaches.
        The emitter owns those files: re-emitting a flow overwrites its
        `.ios.yaml`, so record a changed walk rather than edit one by hand.
        `mirroir-run` hands that block to
        `mirroir-mcp test` on a macOS host with iPhone Mirroring connected, and
        refuses it by name on any other host. `SAMPLE.md` declares every flow
        under `must_pass`.

        To hold the app's **web leg** to the same screen, add this flow's iOS
        block to the web scenario and end it with a `cross_surface:` step that
        captures both surfaces live — a web `selector` scrape and the iOS
        block's final screen — and compares them.

        This `.mirroir/` directory is the runner's consumer dotfile, distinct from
        the Swift MCP's `~/.mirroir-mcp/` home.
        """
    }
}
