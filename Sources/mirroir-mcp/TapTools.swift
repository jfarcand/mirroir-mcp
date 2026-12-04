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
// ABOUTME: Registers the tap MCP tool: by visible text, by window point, or by a point read off a screenshot.
// ABOUTME: The handler parses arguments; text taps go to InlineStepRunner and image points are converted by ScreenshotGeometry.

import CoreGraphics
import Foundation
import HelperLib

extension MirroirMCP {

    static func registerTapTools(
        server: MCPServer,
        registry: TargetRegistry,
        policy: PermissionPolicy
    ) {
        server.registerTool(MCPToolDefinition(
            name: "tap",
            description: """
                Tap on the mirrored iPhone screen, either on visible text or at a \
                position. With `text`, the text is found by OCR and tapped; when \
                it is not on screen, the reply lists the text that is. With `x` \
                and `y`, the point is relative to the iPhone Mirroring window \
                (0,0 is the top-left of the mirrored content); take coordinates \
                from describe_screen, which reports each element's tap point. \
                For something only a screenshot shows, give its position in that \
                image as `x` and `y` with `image_size`: the point is converted to \
                window points for you. \
                Give `expect` with the text the tap should lead to: the call waits for it \
                and fails when it never shows; `expect_change: true` instead fails when \
                the action does not lead to another screen.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object(ActionExpectation.properties.merging([
                    "x": .object([
                        "type": .string("number"),
                        "description": .string(
                            "X coordinate relative to the mirroring window (0 = left edge)"),
                    ]),
                    "y": .object([
                        "type": .string("number"),
                        "description": .string(
                            "Y coordinate relative to the mirroring window (0 = top edge)"),
                    ]),
                    "text": .object([
                        "type": .string("string"),
                        "description": .string(
                            "Visible text to tap, matched by OCR (exact, then case- and "
                            + "accent-insensitive, then substring). Use instead of x and y."),
                    ]),
                    "index": indexSchema,
                    "image_size": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("number")]),
                        "description": .string(
                            "Give this when x and y were read off a screenshot: [width, height] "
                            + "of that image as you see it. x and y are then converted to window points."),
                    ]),
                    "image_region": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("number")]),
                        "description": .string(
                            "With image_size: the region [x, y, width, height] in window points "
                            + "that screenshot was taken with. Omit for a full-frame screenshot."),
                    ]),
                    "cursor_mode": cursorModeSchema,
                ]) { $1 }),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                let input = ctx.input
                let expectation: ActionExpectation?
                switch ActionExpectation.parse(args, ctx: ctx) {
                case .success(let parsed): expectation = parsed
                case .failure(let refusal): return .error(refusal.message)
                }

                if let text = args["text"]?.asString() {
                    return tapText(text, args: args, expectation: expectation,
                                   ctx: ctx, registry: registry, policy: policy)
                }
                guard let x = args["x"]?.asNumber(), let y = args["y"]?.asNumber() else {
                    return .error("Missing parameters: give text (string), or x and y (numbers)")
                }

                let cursorMode: CursorMode?
                switch parseCursorMode(args) {
                case .ok(let mode): cursorMode = mode
                case .invalid(let msg): return .error(msg)
                }

                let point: CGPoint
                let origin: String
                switch tapPoint(x: x, y: y, args: args, windowSize: ctx.bridge.getWindowInfo()?.size) {
                case .success(let resolved):
                    point = resolved.point
                    origin = resolved.origin
                case .failure(let refusal):
                    return .error(refusal.message)
                }

                if let refusal = BlockedAppTapGuard.refusal(at: point, ctx: ctx, policy: policy) {
                    return .error(refusal)
                }
                // Checked before the read this tap takes for its own report, which would
                // record the new size and hide the resize from the input path (carnet#106).
                if args["image_size"] == nil, let size = ctx.bridge.getWindowInfo()?.size,
                   let resized = WindowSizeLedger.refusal(target: ctx.name, current: size) {
                    return .error(resized)
                }
                // The viewer's next frame is its report: a click reads nothing.
                let viewerCall = ViewerCallScope.current != nil
                let outcome = PointTapReport.run(
                    described: "Tapped at (\(ScreenshotGeometry.whole(point.x)), "
                        + "\(ScreenshotGeometry.whole(point.y)))\(origin)",
                    tapped: InlineStepRunner.pointName((Double(point.x), Double(point.y))),
                    read: { viewerCall ? nil : ctx.ocrDescriber.describe(settleTimeoutUs: 0) },
                    tap: { input.tap(x: point.x, y: point.y, cursorMode: cursorMode) },
                    wait: { if !viewerCall { usleep(EnvConfig.stepSettlingDelayMs * 1000) } })
                switch outcome {
                case .success(let reply):
                    guard let expectation else { return .text(reply) }
                    return ActionExpectation.check(
                        expectation, after: reply, ctx: ctx, registry: registry, policy: policy)
                case .failure(let error): return .error(error.message)
                }
            }
        ))
    }

    /// The `index` argument of a text tap.
    private static let indexSchema: JSONValue = .object([
        "type": .string("integer"),
        "description": .string(
            "With text: which match to tap when the text shows more than once, "
            + "counted in reading order (1 = the first, the default). "
            + "The step grammar spells it \"tap: Edit [2]\"."),
    ])

    /// Tap `text` found by OCR, as a tap step run through the step runner, so
    /// the permission policy and the blocked-app check apply as for run_steps.
    private static func tapText(
        _ text: String, args: [String: JSONValue], expectation: ActionExpectation?,
        ctx: TargetContext, registry: TargetRegistry, policy: PermissionPolicy
    ) -> MCPToolResult {
        guard args["image_size"] == nil, args["image_region"] == nil else {
            return .error("image_size needs x and y: it converts a point, not text")
        }
        let label: String
        switch tapLabel(text: text, index: args["index"]) {
        case .success(let resolved): label = resolved
        case .failure(let refusal): return .error(refusal.message)
        }
        let executor = InlineStepRunner.executor(for: ctx, registry: registry)
        let steps: [SkillStep] = [.tap(label: label)] + (expectation?.textStep.map { [$0] } ?? [])
        let report = InlineStepRunner.run(steps, executor: executor, policy: policy)
        if report.failed { return .error(report.text) }
        // A change has no step: it is checked once the tap has passed.
        guard let expectation, expectation.textStep == nil else { return .text(report.text) }
        return ActionExpectation.check(expectation, after: report.text, ctx: ctx, registry: registry, policy: policy)
    }

    /// The step label for tapping `text`, carrying `index` as an occurrence
    /// suffix (`TapStepOccurrence`) when it is greater than 1.
    static func tapLabel(text: String, index: JSONValue?) -> Result<String, TapPointRefusal> {
        guard let index else { return .success(text) }
        guard let number = index.asNumber(), number >= 1, number == number.rounded(),
              number <= Double(Int32.max) else {
            return .failure(TapPointRefusal(message: "index must be a whole number of at least 1"))
        }
        return .success(TapStepOccurrence.format(label: text, occurrence: Int(number)))
    }

    /// Why image arguments do not name a point.
    struct TapPointRefusal: Error, Equatable {
        let message: String
    }

    /// The window point to tap: `x`, `y` as given, or converted from an image
    /// point when `image_size` is present. `origin` is appended to the reply
    /// so the caller sees the conversion that was made.
    static func tapPoint(
        x: Double, y: Double, args: [String: JSONValue], windowSize: CGSize?
    ) -> Result<(point: CGPoint, origin: String), TapPointRefusal> {
        guard args["index"] == nil else {
            return .failure(TapPointRefusal(
                message: "index needs text: it picks among the elements that read that text"))
        }
        guard let imageSizeArgument = args["image_size"] else {
            guard args["image_region"] == nil else {
                return .failure(TapPointRefusal(message: "image_region needs image_size"))
            }
            return .success((CGPoint(x: x, y: y), ""))
        }
        guard let size = numbers(imageSizeArgument, count: 2), size[0] > 0, size[1] > 0 else {
            return .failure(TapPointRefusal(
                message: "image_size must be [width, height], both greater than 0"))
        }
        let shown: CGRect
        if let regionArgument = args["image_region"] {
            guard let r = numbers(regionArgument, count: 4), r[2] > 0, r[3] > 0 else {
                return .failure(TapPointRefusal(
                    message: "image_region must be [x, y, width, height] in window points"))
            }
            shown = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
        } else {
            guard let windowSize else {
                return .failure(TapPointRefusal(
                    message: "The target window was not found, so the image point cannot be placed"))
            }
            shown = CGRect(origin: .zero, size: windowSize)
        }
        let imageSize = CGSize(width: size[0], height: size[1])
        let point = ScreenshotGeometry.windowPoint(
            imagePoint: CGPoint(x: x, y: y), imageSize: imageSize, shownRect: shown)
        let whole = ScreenshotGeometry.whole
        return .success((point, " (from image point (\(whole(x)), \(whole(y))) in a "
            + "\(whole(size[0]))x\(whole(size[1])) image)"))
    }

    /// The numbers of a JSON array of exactly `count` numbers, or nil.
    private static func numbers(_ value: JSONValue, count: Int) -> [Double]? {
        guard case .array(let items) = value, items.count == count else { return nil }
        let numbers = items.compactMap { $0.asNumber() }
        return numbers.count == count ? numbers : nil
    }
}
