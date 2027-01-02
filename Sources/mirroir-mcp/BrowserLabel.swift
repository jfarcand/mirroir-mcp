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
// ABOUTME: Names a browser from its User-Agent header, as "Safari on iPhone", for the owner to compare with who called.
// ABOUTME: The header is the browser's own claim: it is shown, and decides nothing.

/// Pure. Only names from these lists are ever shown, never text of the header.
enum BrowserLabel {

    /// In the order they are looked for: most browsers also name the ones they imitate.
    private static let browsers = [
        ("Edg", "Edge"), ("OPR/", "Opera"), ("SamsungBrowser/", "Samsung Internet"), ("Firefox/", "Firefox"),
        ("FxiOS/", "Firefox"), ("CriOS/", "Chrome"), ("Chrome/", "Chrome"), ("Safari/", "Safari"),
    ]
    private static let systems = [
        ("iPhone", "iPhone"), ("iPad", "iPad"), ("Android", "Android"), ("Macintosh", "Mac"), ("Windows", "Windows"),
        ("CrOS", "ChromeOS"), ("Linux", "Linux"),
    ]

    static let unknown = "Unknown browser"

    static func describe(_ userAgent: String?) -> String {
        guard let userAgent else { return unknown }
        let browser = browsers.first { userAgent.contains($0.0) }?.1
        let system = systems.first { userAgent.contains($0.0) }?.1
        switch (browser, system) {
        case (let browser?, let system?): return browser + " on " + system
        case (let browser?, nil): return browser
        case (nil, let system?): return "A browser on " + system
        case (nil, nil): return unknown
        }
    }
}
