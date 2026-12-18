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
// ABOUTME: Formatted dump of all effective EnvConfig values, grouped by section.
// ABOUTME: Used at startup to log the active configuration for debugging.

import Foundation

extension EnvConfig {

    /// Returns a formatted two-column dump of all effective configuration values,
    /// grouped by section. Suitable for startup logging.
    ///
    /// - Parameter overrides: values a command took from its own command line, by
    ///   setting key; each replaces the value settings.json and the environment give.
    public static func formattedConfigDump(overrides: [String: String] = [:]) -> String {
        let settingsSections: [(String, [(String, String)])] = [
            ("Cursor & Input", [
                ("cursorSettleUs", "\(cursorSettleUs)"),
                ("clickHoldUs", "\(clickHoldUs)"),
                ("keystrokeDelayUs", "\(keystrokeDelayUs)"),
                ("pasteboardSyncUs", "\(pasteboardSyncUs)"),
                ("pasteVerifyTimeoutUs", "\(pasteVerifyTimeoutUs)"),
                ("pasteVerifyPollUs", "\(pasteVerifyPollUs)"),
                ("pasteVerifyWindowChars", "\(pasteVerifyWindowChars)"),
            ]),
            ("App Switching", [
                ("spaceSwitchSettleUs", "\(spaceSwitchSettleUs)"),
                ("windowGeometryRecheckUs", "\(windowGeometryRecheckUs)"),
                ("activationConfirmTimeoutUs", "\(activationConfirmTimeoutUs)"),
                ("overlayClearTimeoutUs", "\(overlayClearTimeoutUs)"),
                ("spotlightAppearanceUs", "\(spotlightAppearanceUs)"),
                ("searchResultsPopulateUs", "\(searchResultsPopulateUs)"),
                ("launchVerifySettleUs", "\(launchVerifySettleUs)"),
                ("macSpotlightResultsTimeoutUs", "\(macSpotlightResultsTimeoutUs)"),
                ("macSpotlightOpenTimeoutUs", "\(macSpotlightOpenTimeoutUs)"),
                ("safariLoadUs", "\(safariLoadUs)"),
                ("addressBarActivateUs", "\(addressBarActivateUs)"),
                ("preReturnUs", "\(preReturnUs)"),
            ]),
            ("Process & Polling", [
                ("processPollUs", "\(processPollUs)"),
                ("earlyFailureDetectUs", "\(earlyFailureDetectUs)"),
                ("resumeFromPausedUs", "\(resumeFromPausedUs)"),
                ("launchConnectTimeoutUs", "\(launchConnectTimeoutUs)"),
                ("launchConnectPollUs", "\(launchConnectPollUs)"),
            ]),
            ("Server Process", [
                ("debugLogging", "\(debugLogging)"),
                ("debugLogMaxBytes", "\(debugLogMaxBytes)"),
                ("activityLog", "\(activityLog)"),
                ("activityLogRetentionDays", "\(activityLogRetentionDays)"),
                ("keepDisplayAwake", "\(keepDisplayAwake)"),
                ("windowInput", windowInput),
                ("grantPollUs", "\(grantPollUs)"),
                ("grantWaitUs", "\(grantWaitUs)"),
            ]),
            ("Listen", [
                ("listenSilencePeak", "\(listenSilencePeak)"),
                ("listenSilentStartSeconds", "\(listenSilentStartSeconds)"),
                ("listenTrailingSilenceSeconds", "\(listenTrailingSilenceSeconds)"),
            ]),
            ("Viewer", [
                ("viewer", "\(viewer)"),
                ("viewerPort", "\(viewerPort)"),
                ("vncPort", "\(vncPort)"),
                ("viewerDragMode", viewerDragMode),
                ("viewerMaxFps", "\(viewerMaxFps)"),
                ("viewerVideoBitrate", "\(viewerVideoBitrate)"),
            ]),
            ("Serve Public Mode", [
                ("servePublicURL", servePublicURL.isEmpty ? "(off)" : servePublicURL),
                ("servePublicPort", "\(servePublicPort)"),
                ("serveTLSCertificate", serveTLSCertificate),
                ("serveTLSKey", serveTLSKey),
                ("servePublicHandshakeTimeoutSeconds", "\(servePublicHandshakeTimeoutSeconds)"),
                ("servePublicIdleTimeoutSeconds", "\(servePublicIdleTimeoutSeconds)"),
                ("servePublicHeadTimeoutSeconds", "\(servePublicHeadTimeoutSeconds)"),
                ("servePublicMinimumBodyBytesPerSecond", "\(servePublicMinimumBodyBytesPerSecond)"),
                ("servePublicMaxConnections", "\(servePublicMaxConnections)"),
                ("servePublicMaxConnectionsPerAddress", "\(servePublicMaxConnectionsPerAddress)"),
            ]),
            ("Relay", [
                ("serveRelay", "\(serveRelay)"),
                ("relayCAFile", relayCAFile.isEmpty ? "(system roots)" : relayCAFile),
                ("certSpotterAPIKey", certSpotterAPIKey.isEmpty ? "(none)" : "(set)"),
                ("acmeAgreeTOS", "\(acmeAgreeTOS)"),
                ("acmeDirectoryURL", acmeDirectoryURL),
                ("acmeContactEmail", acmeContactEmail.isEmpty ? "(none)" : acmeContactEmail),
                ("acmeCAFile", acmeCAFile.isEmpty ? "(system roots)" : acmeCAFile),
            ]),
            ("Keyboard", [
                ("deadKeyDelayUs", "\(deadKeyDelayUs)"),
                ("keyboardLayout", keyboardLayouts.joined(separator: ", ")),
            ]),
            ("Drag & Swipe", [
                ("swipeDistanceFraction", "\(swipeDistanceFraction)"),
                ("scrollSwipeFromYFraction", "\(scrollSwipeFromYFraction)"),
                ("scrollSwipeToYFraction", "\(scrollSwipeToYFraction)"),
                ("defaultSwipeDurationMs", "\(defaultSwipeDurationMs)"),
                ("defaultDragDurationMs", "\(defaultDragDurationMs)"),
                ("defaultLongPressDurationMs", "\(defaultLongPressDurationMs)"),
                ("defaultScrollMaxAttempts", "\(defaultScrollMaxAttempts)"),
                ("scrollEndConfirmations", "\(scrollEndConfirmations)"),
                ("scrollUnchangedTextShare", "\(scrollUnchangedTextShare)"),
                ("scrollRevisitDepth", "\(scrollRevisitDepth)"),
                ("scrollUnchangedPositionTolerance", "\(scrollUnchangedPositionTolerance)"),
                ("axTreeMaxNodes", "\(axTreeMaxNodes)"),
                ("axTreeMessagingTimeoutMs", "\(axTreeMessagingTimeoutMs)"),
            ]),
            ("OCR", [
                ("ocrBackend", ocrBackend),
                ("ocrRecognitionLevel", ocrRecognitionLevel),
                ("ocrReadTimeoutSeconds", "\(ocrReadTimeoutSeconds)"),
                ("ocrLanguageCorrection", "\(ocrLanguageCorrection)"),
            ]),
            ("YOLO", [
                ("yoloModelURL", yoloModelURL.isEmpty ? "(none)" : yoloModelURL),
                ("yoloModelSHA256", yoloModelSHA256.isEmpty ? "(none)" : yoloModelSHA256),
                ("yoloModelPath", yoloModelPath.isEmpty ? "(none)" : yoloModelPath),
                ("yoloConfidenceThreshold", "\(yoloConfidenceThreshold)"),
            ]),
            ("Scroll Dedup", [
                ("scrollDedupStrategy", scrollDedupStrategy),
                ("scrollDedupLevenshteinMax", "\(scrollDedupLevenshteinMax)"),
                ("scrollDedupProximityPt", "\(scrollDedupProximityPt)"),
            ]),
            ("Content Bounds", [
                ("brightnessThreshold", "\(brightnessThreshold)"),
            ]),
            ("Tap Point", [
                ("tapMaxLabelLength", "\(tapMaxLabelLength)"),
                ("tapMaxLabelWidthFraction", "\(tapMaxLabelWidthFraction)"),
                ("tapMinGapForOffset", "\(tapMinGapForOffset)"),
                ("tapIconRowMinLabels", "\(tapIconRowMinLabels)"),
                ("tapIconOffset", "\(tapIconOffset)"),
                ("tapTabBarIconOffset", "\(tapTabBarIconOffset)"),
                ("tapRowTolerance", "\(tapRowTolerance)"),
                ("tapBottomZoneFraction", "\(tapBottomZoneFraction)"),
            ]),
            ("Safe Area", [
                ("safeBottomMarginPt", "\(TimingConstants.safeBottomMarginPt)"),
            ]),
            ("Grid Overlay", [
                ("gridSpacing", "\(gridSpacing)"),
                ("gridLineAlpha", "\(gridLineAlpha)"),
                ("gridLabelFontSize", "\(gridLabelFontSize)"),
                ("gridLabelEveryN", "\(gridLabelEveryN)"),
            ]),
            ("Event Classification", [
                ("eventTapDistanceThreshold", "\(eventTapDistanceThreshold)"),
                ("eventSwipeDistanceThreshold", "\(eventSwipeDistanceThreshold)"),
                ("eventLongPressThreshold", "\(eventLongPressThreshold)"),
                ("eventLabelMaxDistance", "\(eventLabelMaxDistance)"),
            ]),
            ("Step Execution", [
                ("waitForTimeoutSeconds", "\(waitForTimeoutSeconds)"),
                ("stepSettlingDelayMs", "\(stepSettlingDelayMs)"),
                ("compiledSleepBufferMs", "\(compiledSleepBufferMs)"),
                ("waitForPollIntervalUs", "\(waitForPollIntervalUs)"),
                ("measurePollIntervalUs", "\(measurePollIntervalUs)"),
                ("defaultMeasureTimeoutSeconds", "\(defaultMeasureTimeoutSeconds)"),
                ("settingsLoadUs", "\(settingsLoadUs)"),
            ]),
            ("App Switcher", [
                ("appSwitcherCardYFraction", "\(appSwitcherCardYFraction)"),
                ("appSwitcherSwipeDistance", "\(appSwitcherSwipeDistance)"),
                ("appSwitcherSwipeDurationMs", "\(appSwitcherSwipeDurationMs)"),
                ("networkChangeTimeoutUs", "\(networkChangeTimeoutUs)"),
            ]),
            ("Icon Detection", [
                ("iconOcrProximityFilter", "\(iconOcrProximityFilter)"),
                ("iconMinZoneHeight", "\(iconMinZoneHeight)"),
                ("iconSaliencyMinZone", "\(iconSaliencyMinZone)"),
                ("iconBottomZoneFraction", "\(iconBottomZoneFraction)"),
                ("iconTopZoneFraction", "\(iconTopZoneFraction)"),
                ("iconMaxZoneElements", "\(iconMaxZoneElements)"),
                ("iconNoiseMaxLength", "\(iconNoiseMaxLength)"),
                ("iconMaxSaliencySize", "\(iconMaxSaliencySize)"),
                ("iconMinForInterpolation", "\(iconMinForInterpolation)"),
                ("iconSpacingTolerance", "\(iconSpacingTolerance)"),
                ("iconDeduplicationRadius", "\(iconDeduplicationRadius)"),
            ]),
            ("Icon Clusters", [
                ("iconColorThreshold", "\(iconColorThreshold)"),
                ("iconMinColumnDensity", "\(iconMinColumnDensity)"),
                ("iconMinClusterWidth", "\(iconMinClusterWidth)"),
                ("iconMaxClusterWidth", "\(iconMaxClusterWidth)"),
                ("iconSmoothingWindow", "\(iconSmoothingWindow)"),
                ("iconCornerInsetPixels", "\(iconCornerInsetPixels)"),
                ("iconBarRowBgFraction", "\(iconBarRowBgFraction)"),
            ]),
            ("AI Provider", [
                ("openAITimeoutSeconds", "\(openAITimeoutSeconds)"),
                ("ollamaTimeoutSeconds", "\(ollamaTimeoutSeconds)"),
                ("anthropicTimeoutSeconds", "\(anthropicTimeoutSeconds)"),
                ("embacleTimeoutSeconds", "\(embacleTimeoutSeconds)"),
                ("commandTimeoutSeconds", "\(commandTimeoutSeconds)"),
                ("defaultAIMaxTokens", "\(defaultAIMaxTokens)"),
                ("anthropicMaxTokens", "\(anthropicMaxTokens)"),
            ]),
            ("Exploration", [
                ("explorationMaxDepth", "\(explorationMaxDepth)"),
                ("explorationMaxScreens", "\(explorationMaxScreens)"),
                ("explorationMaxTimeSeconds", "\(explorationMaxTimeSeconds)"),
            ]),
            ("Screen Describer", [
                ("screenDescriberMode", screenDescriberMode),
                ("visionImageWidth", "\(visionImageWidth)"),
                ("visionMaxTokens", "\(visionMaxTokens)"),
                ("agent", agent.isEmpty ? "(none)" : agent),
                ("sceneAgent", sceneAgent),
                ("sceneCellTapGapMs", "\(sceneCellTapGapMs)"),
                ("agentTransport", agentTransport),
            ]),
            ("Compiled Safety", [
                ("compiledTapPositionTolerance", "\(compiledTapPositionTolerance)"),
                ("compiledTapArrivalMinTexts", "\(compiledTapArrivalMinTexts)"),
            ]),
            ("Component Detection", [
                ("componentDetection", componentDetection),
            ]),
            ("App Identity", [
                ("mirroringBundleID", mirroringBundleID),
                ("notificationCenterBundleID", notificationCenterBundleID),
                ("iphoneNotificationStore", iphoneNotificationStore),
            ]),
        ]

        let sections = settingsSections.map { section, entries in
            (section, entries.map { key, value in (key, overrides[key] ?? value) })
        }
        var lines = [String]()
        let keyWidth = 30
        let columnWidth = 60

        for (section, entries) in sections {
            lines.append("  [\(section)]")
            // Lay out entries in two columns
            var i = 0
            while i < entries.count {
                let (k1, v1) = entries[i]
                let left = "    \(k1.padding(toLength: keyWidth, withPad: " ", startingAt: 0)) \(v1)"
                if i + 1 < entries.count {
                    let (k2, v2) = entries[i + 1]
                    // Pad with spaces; never truncate long values
                    let gap = max(columnWidth - left.count, 2)
                    let padding = String(repeating: " ", count: gap)
                    lines.append("\(left)\(padding)\(k2.padding(toLength: keyWidth, withPad: " ", startingAt: 0)) \(v2)")
                    i += 2
                } else {
                    lines.append(left)
                    i += 1
                }
            }
        }

        return lines.joined(separator: "\n")
    }
}
