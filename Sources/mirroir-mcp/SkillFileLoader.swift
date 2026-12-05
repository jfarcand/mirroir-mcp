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
// ABOUTME: Loads a skill file for the CLI runners: a SKILL.md from its compiled file or its `## Replay` block.
// ABOUTME: A `.yaml` file named by path is the step format itself and loads from its own steps.

import Foundation

/// Why a skill file cannot be loaded for deterministic replay.
enum SkillFileLoaderError: LocalizedError {
    /// A SKILL.md with no `## Replay` block and no `.compiled.json` next to it.
    case noReplaySteps(path: String)
    /// A SKILL.md whose `## Replay` block cannot be replayed.
    case malformedReplay(path: String, reason: String)
    /// A SKILL.md with no `## Replay` block whose `.compiled.json` no longer matches it.
    case staleCompiled(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .noReplaySteps(let path):
            return "\(path) is not replayable: it has no \(SkillMdReplay.heading) section. Add one "
                + "holding a ```yaml block whose content is `steps:` and the step list "
                + "(`- launch: \"App\"`, `- tap: \"Label\"`), or compile it through an MCP client "
                + "(get_skill, record_step after each step, save_compiled)."
        case .malformedReplay(let path, let reason):
            return "\(path) is not replayable: \(reason)."
        case .staleCompiled(let path, let reason):
            return "\(path): \(reason). Run it again through an MCP client "
                + "(get_skill, record_step, save_compiled) to recompile it, or add a "
                + "\(SkillMdReplay.heading) steps block."
        }
    }
}

/// Loads skill files into `SkillDefinition`s the CLI runners (`mirroir test`,
/// `mirroir compile`) can execute, choosing the parser by file format.
enum SkillFileLoader {

    /// Load the skill at `filePath`.
    ///
    /// A `.md` skill is a SKILL.md: its header comes from `SkillMdParser` and its
    /// steps from its fresh `.compiled.json` (the device-specific speed cache, each
    /// step rebuilt from the recorded type and label), else from its `## Replay`
    /// block (`SkillMdReplay`). A `kind: game` SKILL.md is model-interpreted and never
    /// compiled, so it loads with no steps. Any other file is the YAML step format.
    ///
    /// - Throws: `SkillFileLoaderError` when a SKILL.md has neither a fresh compiled
    ///   file nor a replayable `## Replay` block; file read errors otherwise.
    /// - Parameter substitutingEnv: false keeps `${VAR}` placeholders unresolved, the
    ///   form a compiled label is written in so a secret never lands in a compiled file.
    static func load(filePath: String, substitutingEnv: Bool = true) throws -> SkillDefinition {
        let raw = try String(contentsOfFile: filePath, encoding: .utf8)
        let content = substitutingEnv ? EnvPlaceholders.substitute(in: raw) : raw
        guard filePath.hasSuffix(".md") else {
            return SkillParser.parse(content: content, filePath: filePath)
        }

        let fallbackName = ((filePath as NSString).lastPathComponent as NSString)
            .deletingPathExtension
        let header = SkillMdParser.parseHeader(content: content, fallbackName: fallbackName)
        let kind = SkillParser.headerKind(from: content)
        let targets = SkillParser.parseTargets(from: content)

        let steps: [SkillStep]
        if kind == SkillParser.gameKind {
            steps = []
        } else {
            steps = try replaySteps(filePath: filePath, content: content,
                                    substitutingEnv: substitutingEnv)
        }

        return SkillDefinition(
            name: header.name,
            description: header.description,
            filePath: filePath,
            steps: steps,
            targets: targets,
            kind: kind
        )
    }

    /// Rebuild the executable steps of a compiled skill, one per compiled step and in
    /// the same order, since replay pairs them by position. A compiled step's label is
    /// the step's replay value, so type and label parse back as `type: label`. A
    /// scroll's direction lives in its hints, which say which way the recorded run went.
    /// A label keeps the skill's `${VAR}` placeholders. They are resolved after parsing,
    /// field by field (the inverse of how save_compiled put them in), so a value holding
    /// quotes or commas stays one value. A target selector resolves as one map.
    static func steps(from compiled: CompiledSkill, substitutingEnv: Bool = true) -> [SkillStep] {
        compiled.steps.map { compiledStep in
            let label = compiledStep.label ?? ""
            let parsed: SkillStep
            if !substitutingEnv {
                parsed = SkillParser.parseStep(key: compiledStep.type, rawValue: label)
            } else if case .switchTarget = SkillParser.parseStep(key: compiledStep.type, rawValue: label) {
                parsed = SkillParser.parseStep(
                    key: compiledStep.type, rawValue: EnvPlaceholders.substitute(in: label))
            } else {
                parsed = SkillParser.parseStep(key: compiledStep.type, rawValue: label)
                    .mappingValues { EnvPlaceholders.substitute(in: $0) }
            }
            let step = parsed
            // A scene is never compiled: one found in a compiled file did not come
            // from a compile, and is refused rather than played.
            if case .scene = step {
                return .invalid(stepType: compiledStep.type, reason: "a scene step is never compiled")
            }
            if case .scrollTo(let label, _, let maxScrolls) = step,
               let direction = compiledStep.hints?.scrollDirection.flatMap(ScrollDirection.init(rawValue:)) {
                return .scrollTo(label: label, direction: direction, maxScrolls: maxScrolls)
            }
            return step
        }
    }

    /// Whether `filePath` can be replayed by the CLI runners: a YAML file always, a
    /// SKILL.md when it has a compiled file that still matches it or a `## Replay`
    /// block, and is not `kind: game`. Name resolution and discovery skip the others. A step the parser
    /// cannot read does not make a skill unreplayable here: like a YAML skill's, it is
    /// refused by `InvalidStepGate` with its reason rather than silently left out.
    static func isReplayable(filePath: String) -> Bool {
        guard filePath.hasSuffix(".md") else { return true }
        guard let skill = try? load(filePath: filePath) else { return false }
        return !skill.isGame
    }

    /// The first step of a loadable SKILL.md that `mirroir test` cannot replay (a tool
    /// with no skill step type, such as `press_back`), as `step N (type): reason`, or
    /// nil. A run that names the skill is refused for it; a run that only picked the
    /// skill up through discovery or a glob skips it with this reason instead, so one
    /// such skill does not stop every other skill in the directory.
    static func unreadableStep(filePath: String) -> String? {
        guard filePath.hasSuffix(".md"), let skill = try? load(filePath: filePath) else {
            return nil
        }
        for (index, step) in skill.steps.enumerated() {
            if let unreadable = InvalidStepGate.unreadable(step) {
                return "step \(index) (\(unreadable.stepType)): \(unreadable.reason)"
            }
        }
        return nil
    }

    /// Whether `filePath` is a SKILL.md with nothing to replay from: no compiled file
    /// and no `## Replay` section. It is not a CLI skill, so in name resolution it
    /// neither runs nor hides another skill of its name. One whose compiled file is
    /// stale, or whose block is malformed, is a CLI skill whose name stops at its
    /// load error.
    static func hasNoReplaySource(_ filePath: String) -> Bool {
        guard filePath.hasSuffix(".md"),
              !FileManager.default.fileExists(atPath: CompiledSkillIO.compiledPath(for: filePath))
        else { return false }
        guard let content = try? String(contentsOfFile: filePath, encoding: .utf8) else { return true }
        return SkillMdReplay.block(in: content) == .absent
    }

    /// The steps a SKILL.md replays: its compiled file's when that one still matches
    /// the skill (replay pairs its hints with the steps by position), else its
    /// `## Replay` block's, a stale compiled file being only a cache that missed.
    private static func replaySteps(
        filePath: String, content: String, substitutingEnv: Bool
    ) throws -> [SkillStep] {
        let compiled: Result<CompiledSkill, Error>?
        do {
            compiled = try freshCompiled(for: filePath).map { .success($0) }
        } catch {
            compiled = .failure(error)
        }
        if case .success(let fresh) = compiled {
            return steps(from: fresh, substitutingEnv: substitutingEnv)
        }
        switch SkillMdReplay.block(in: content) {
        case .yaml(let yaml):
            return SkillParser.parseSteps(from: yaml)
        case .malformed(let reason):
            throw SkillFileLoaderError.malformedReplay(path: filePath, reason: reason)
        case .absent:
            if case .failure(let error) = compiled { throw error }
            throw SkillFileLoaderError.noReplaySteps(path: filePath)
        }
    }

    /// The compiled skill for a SKILL.md, nil when it has none; refusing one that
    /// no longer matches the source: its steps would replay an older version.
    private static func freshCompiled(for filePath: String) throws -> CompiledSkill? {
        guard let compiled = try CompiledSkillIO.load(for: filePath) else { return nil }
        if let reason = CompiledSkillIO.sourceStaleness(compiled: compiled, skillPath: filePath) {
            throw SkillFileLoaderError.staleCompiled(path: filePath, reason: reason)
        }
        let negative = CompiledSkillIO.negativeIndices(compiled.steps)
        if !negative.isEmpty {
            throw SkillFileLoaderError.staleCompiled(
                path: filePath,
                reason: "step index \(negative.map(String.init).joined(separator: ", ")) is below 0")
        }
        let missing = CompiledSkillIO.missingIndices(compiled.steps)
        if !missing.isEmpty {
            throw SkillFileLoaderError.staleCompiled(
                path: filePath,
                reason: "no step recorded at index \(CompiledSkillIO.describe(missing))")
        }
        return compiled
    }
}
