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
// ABOUTME: Tests that ocrBackend and screenDescriberMode parse once into their enums, case-insensitively,
// ABOUTME: and that a value outside the accepted ones reads as the default instead of failing.

import Testing
@testable import mirroir_mcp

@Suite("SettingChoice")
struct SettingChoiceTests {

    @Test("each accepted ocrBackend value parses", arguments: OCRBackend.allCases)
    func ocrBackendValues(backend: OCRBackend) {
        #expect(OCRBackend.configured(backend.rawValue) == backend)
        #expect(OCRBackend.configured(backend.rawValue.uppercased()) == backend)
    }

    /// "both" built what "auto" builds; it is no longer a value of its own.
    @Test("an unknown ocrBackend reads as auto", arguments: ["both", "", "tesseract"])
    func unknownBackend(value: String) {
        #expect(OCRBackend.configured(value) == .auto)
    }

    @Test("screenDescriberMode is ocr unless it says vision")
    func describerMode() {
        #expect(ScreenDescriberMode.configured("vision") == .vision)
        #expect(ScreenDescriberMode.configured("Vision") == .vision)
        #expect(ScreenDescriberMode.configured("ocr") == .ocr)
        #expect(ScreenDescriberMode.configured("auto") == .ocr, "auto always meant ocr")
    }
}
