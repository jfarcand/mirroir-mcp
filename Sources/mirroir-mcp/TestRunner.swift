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
// ABOUTME: Top-level orchestrator for the `mirroir test` CLI subcommand.
// ABOUTME: Parses CLI args, discovers skills, executes them, and reports results.

import Darwin
import Foundation
import HelperLib

/// Configuration parsed from CLI arguments.
struct TestRunConfig {
    let skillArgs: [String]
    let junitPath: String?
    let screenshotDir: String
    let timeoutSeconds: Int
    let verbose: Bool
    let dryRun: Bool
    let noCompiled: Bool
    /// Agent mode: nil = no agent, "" = deterministic only, non-empty = AI model name.
    let agent: String?
    /// Allow steps with real-world consequences to execute. Off by default so a
    /// skill cannot send, delete, or buy anything without an explicit say-so.
    let confirmDestructive: Bool
    /// Write the run as a Playwright JSON-reporter document here — the shape
    /// mirroir-run already ingests for its web leg.
    let reportJSONPath: String?
    /// Attach each skill's final-screen OCR text to that report under this
    /// `cross_surface` key, for a paired surface to be compared against.
    let captureKey: String?
    /// After the one skill passes, write its compiled skill here: each step that
    /// ran, with the screen it left. Set together with `compiledSourcePath`.
    let compiledOutPath: String?
    /// The file whose SHA-256 the `compiledOutPath` skill records as its source.
    let compiledSourcePath: String?
}

/// Orchestrates skill test execution from the CLI.
enum TestRunner {

    /// Warm text recognition up, then make sure the target is connected, freeing
    /// a paused session. The first read of a new process compiles Vision's text
    /// model, close to a minute on macOS 27; read here, before Resume is pressed,
    /// it no longer separates a resumed session from the first step's screen read,
    /// which would then judge a frame taken while the session was reconnecting.
    /// Returns the connection refusal, or nil when the target takes input.
    static func preflight(
        input: any InputProviding,
        recognizer: any TextRecognizing,
        gate: VisionReadGate = .shared,
        report: (String) -> Void = { DebugLog.persist("startup", $0) }
    ) -> String? {
        warmUpTextRecognition(recognizer: recognizer, gate: gate, report: report)
        return input.ensureConnected(tag: "test")
    }

    /// Warm text recognition up for a command that reads the screen and then
    /// exits (`test`, `compile`, `record`): read a probe, then wait for the
    /// model compile that read started, so the command's own reads are made
    /// at the configured level and the compiled model outlives the process.
    static func warmUpTextRecognition(
        recognizer: any TextRecognizing, gate: VisionReadGate = .shared,
        report: (String) -> Void = { DebugLog.persist("startup", $0) }
    ) {
        fputs("Warming up text recognition...\n", stderr)
        switch TextRecognitionSelfTest.run(using: recognizer) {
        case .passed(let milliseconds):
            report("OCR warm-up read the probe in \(milliseconds) ms")
        case .failed(let reason):
            report("OCR warm-up failed: \(reason)")
        }
        waitForModelCompile(gate: gate, report: report)
    }

    /// Wait for a Vision read the warm-up stopped waiting for. It is compiling
    /// this build's text model; a run that exits first loses that work, and
    /// every later run would start cold again and read at the fast level.
    static func waitForModelCompile(gate: VisionReadGate, report: (String) -> Void) {
        guard gate.isBusy else { return }
        let bound = TimingConstants.ocrAccurateCompileTimeoutSeconds
        fputs("Vision is compiling its text model for this build (about a minute, once)...\n", stderr)
        let started = Date()
        if gate.waitUntilIdle(atMost: bound) {
            report("Vision's text model compiled in \(Int(Date().timeIntervalSince(started))) s more")
        } else {
            report("Vision's text model is still compiling after \(Int(bound)) s more: reads use the fast level")
        }
    }

    /// Parse CLI arguments and run tests. Returns exit code (0 = all pass, 1 = any
    /// fail, 2 = refused arguments).
    static func run(arguments: [String]) -> Int32 {
        let config: TestRunConfig
        do {
            config = try parseArguments(arguments)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }

        // Ctrl-C, or the runner ending a run that overran its budget, must not
        // leave a modifier or a touch held on the Mac.
        HeldInputReleaseOnExit.install()

        // Resolve skill files
        let skillFiles: [String]
        do {
            skillFiles = try resolveSkillFiles(config.skillArgs)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }

        if skillFiles.isEmpty {
            fputs("No skills found.\n", stderr)
            fputs("Place skills in .mirroir-mcp/skills/ or specify paths.\n", stderr)
            return 1
        }

        if config.compiledOutPath != nil, skillFiles.count != 1 {
            fputs("Error: \(TestRunnerArgumentError.compiledOutNeedsOneSkill(count: skillFiles.count).localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        }

        fputs("mirroir test: \(skillFiles.count) skill(s) to run\n", stderr)

        // Parse all skills upfront to catch errors early
        var skills: [SkillDefinition] = []
        for filePath in skillFiles {
            do {
                let skill = try SkillFileLoader.load(filePath: filePath)
                // A scene skill is played only by a `scene:` step; run directly,
                // it has no steps, and skipping it would let the run pass.
                if skill.isGame {
                    fputs("Refusing \(skill.name): kind:game is model-interpreted — "
                        + "play it through a scene: step, never directly.\n", stderr)
                    return 1
                }
                skills.append(skill)
            } catch {
                fputs("Error loading \(filePath): \(error.localizedDescription)\n", stderr)
                return 1
            }
        }

        if let refusal = InvalidStepGate.refuse(skills: skills) {
            return refusal
        }

        // A scene plays with the configured scene agent; it is resolved only when
        // a skill holds a scene, and every scene is checked before any step runs.
        let holdsScene = skills.contains { $0.holdsScene }
        let vision: (any VisionCompleting)? = holdsScene ? AgentVisionClient.configured() : nil
        if let refusal = SceneStepGate.refuse(
            skills: skills, dryRun: config.dryRun, visionAvailable: vision != nil) {
            return refusal
        }

        if let refusal = DestructiveStepGate.refuse(
            skills: skills, dryRun: config.dryRun, confirmed: config.confirmDestructive) {
            return refusal
        }

        // Initialize subsystems (skip for dry run — no system access needed)
        let bridge = MirroringBridge()
        let capture = ScreenCapture(bridge: bridge)
        let describer = ScreenDescriber(
            bridge: bridge, capture: capture, textRecognizer: TargetAssembly.textRecognizer())
        let input = IPhoneMirroringTarget.input(bridge: bridge, pasteVerifier: describer, launchPolicy: nil)

        // Pre-flight check: verify mirroring is connected (unless dry run),
        // freeing a paused session first the way every MCP input tool does.
        if !config.dryRun, let refusal = preflight(input: input, recognizer: describer.recognizer) {
            fputs("Error: \(refusal)\n", stderr)
            fputs("Start iPhone Mirroring and connect your device before running tests.\n", stderr)
            return 1
        }

        // Every step's input is judged for focus steals; the summary prints the totals.
        let observedInput = FocusObservingInput(wrapping: input, bridge: bridge)

        let executorConfig = StepExecutorConfig(
            waitForTimeoutSeconds: config.timeoutSeconds,
            settlingDelayMs: 500,
            screenshotDir: config.screenshotDir,
            dryRun: config.dryRun
        )

        // The registry resolves `target:` steps; without it the first one fails.
        // Live and compiled-passthrough executors share it.
        let registry = TargetAssembly.registry(launchPolicy: nil)
        let executor = StepExecutor(
            bridge: bridge, input: observedInput,
            describer: describer, capture: capture,
            config: executorConfig,
            registry: registry,
            ocrDescriber: describer,
            vision: vision
        )

        // Load compiled skills if available. Only read: a test run writes one only
        // where --compiled-out names it.
        var compiledMap: [String: CompiledSkill] = [:]
        if !config.noCompiled {
            let windowInfo = bridge.getWindowInfo()
            compiledMap = freshCompiledSkills(
                for: skills,
                windowWidth: windowInfo.map { Double($0.size.width) } ?? 0,
                windowHeight: windowInfo.map { Double($0.size.height) } ?? 0)
        }

        // Execute skills
        var allResults: [ConsoleReporter.SkillResult] = []
        var screenCaptures: [Int: String] = [:]
        // The screens each skill left: reported under --capture, recorded by --compiled-out.
        let recordsScreens = !config.dryRun
            && (config.captureKey != nil || config.compiledOutPath != nil)
        let device = recordsScreens ? CompileCommand.deviceInfo(of: bridge) : nil
        var stepScreens: [Int: StepScreens] = [:]
        var totalCompiledSteps = 0
        var totalNormalSteps = 0

        for skill in skills {
            let recorder = recordsScreens
                ? StepScreenRecorder(describer: { executor.describer }) : nil
            recorder?.recordStart()
            let result: ConsoleReporter.SkillResult
            if let compiled = compiledMap[skill.filePath] {
                let compiledExecutor = CompiledStepExecutor(
                    bridge: bridge, input: observedInput,
                    describer: describer, capture: capture,
                    config: executorConfig,
                    registry: registry
                )
                result = executeCompiledSkill(
                    skill: skill, compiled: compiled,
                    compiledExecutor: compiledExecutor,
                    normalExecutor: executor,
                    describer: describer, agent: config.agent,
                    verbose: config.verbose, recorder: recorder)
                totalCompiledSteps += compiled.steps.filter {
                    $0.hints?.compiledAction != .passthrough
                }.count
                totalNormalSteps += compiled.steps.filter {
                    $0.hints?.compiledAction == .passthrough || $0.hints == nil
                }.count
            } else {
                result = executeSkill(skill: skill, executor: executor,
                                      verbose: config.verbose, recorder: recorder)
                totalNormalSteps += skill.steps.count
            }
            if config.captureKey != nil, !config.dryRun,
               let screen = executor.describer.describe() {
                screenCaptures[allResults.count] =
                    ScenarioStepFormatter.screenText(elements: screen.elements)
            }
            if let recorder {
                stepScreens[allResults.count] = recorder.snapshot()
            }
            allResults.append(result)
        }

        if totalCompiledSteps > 0 {
            fputs("\nCompiled: \(totalCompiledSteps) step(s) from compiled hints, \(totalNormalSteps) normal\n", stderr)
        }

        // Print summary
        ConsoleReporter.reportSummary(
            results: allResults, captures: CaptureStats.shared.snapshot(),
            focus: FocusStats.shared.snapshot())

        // Write JUnit XML if requested
        if let junitPath = config.junitPath {
            do {
                try JUnitReporter.writeXML(results: allResults, to: junitPath)
                fputs("\nJUnit XML written to: \(junitPath)\n", stderr)
            } catch {
                fputs("\nWarning: Failed to write JUnit XML: \(error.localizedDescription)\n", stderr)
            }
        }

        // The compiled skill is a contract too: a caller that asked for one and
        // finds none must hear why, and no report then stands in for the run.
        if let outputPath = config.compiledOutPath, let sourcePath = config.compiledSourcePath,
           let skill = skills.first, let result = allResults.first {
            do {
                try CompiledRunRecord.write(
                    skill: skill, result: result, screens: stepScreens[0] ?? StepScreens(),
                    device: device, sourcePath: sourcePath, outputPath: outputPath)
                fputs("\nCompiled skill written to: \(outputPath)\n", stderr)
            } catch CompiledRunRecordError.runFailed(let name) {
                fputs("\nNo compiled skill written: "
                    + "\(CompiledRunRecordError.runFailed(skill: name).localizedDescription)\n", stderr)
            } catch {
                fputs("\nError: failed to write compiled skill to \(outputPath): "
                    + "\(error.localizedDescription)\n", stderr)
                return 1
            }
        }

        // The JSON report is a contract a caller reads for the verdict, so
        // failing to write it fails the run rather than warning.
        if let reportPath = config.reportJSONPath {
            do {
                try PlaywrightReportWriter.write(
                    results: allResults, screenCaptures: screenCaptures,
                    captureKey: config.captureKey,
                    stepScreens: config.captureKey == nil ? [:] : stepScreens,
                    device: device, to: reportPath)
                fputs("\nJSON report written to: \(reportPath)\n", stderr)
            } catch {
                fputs("\nError: failed to write JSON report: \(error.localizedDescription)\n", stderr)
                return 1
            }
        }

        // Exit code
        return allResults.allSatisfy(\.passed) ? 0 : 1
    }

    /// Execute a single skill and return results. `recorder`, when given, reads
    /// the settled screen after each step that ran.
    static func executeSkill(skill: SkillDefinition,
                             executor: StepExecutor,
                             verbose: Bool,
                             recorder: StepScreenRecorder? = nil) -> ConsoleReporter.SkillResult {
        let stepCount = skill.steps.count
        ConsoleReporter.reportSkillStart(
            name: skill.name, filePath: skill.filePath, stepCount: stepCount)

        let startTime = CFAbsoluteTimeGetCurrent()
        var stepResults: [StepResult] = []
        var stopOnFailure = false

        for (index, step) in skill.steps.enumerated() {
            if stopOnFailure {
                // Skip remaining steps after a failure
                let skippedResult = StepResult(
                    step: step, status: .skipped,
                    message: "Skipped due to previous failure",
                    durationSeconds: 0)
                stepResults.append(skippedResult)
                ConsoleReporter.reportStep(index: index, total: stepCount,
                                           result: skippedResult, verbose: verbose)
                continue
            }

            let result = executor.execute(step: step, stepIndex: index,
                                          skillName: skill.name)
            recorder?.recordStep(index, result: result)
            stepResults.append(result)
            ConsoleReporter.reportStep(index: index, total: stepCount,
                                       result: result, verbose: verbose)

            if result.status.isFailure {
                stopOnFailure = true
            }
        }

        let totalDuration = CFAbsoluteTimeGetCurrent() - startTime
        let skillResult = ConsoleReporter.SkillResult(
            name: skill.name,
            filePath: skill.filePath,
            stepResults: stepResults,
            durationSeconds: totalDuration
        )
        ConsoleReporter.reportSkillEnd(result: skillResult)
        return skillResult
    }
}
