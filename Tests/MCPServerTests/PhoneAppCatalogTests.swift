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
// ABOUTME: Tests the iPhone apps read from the Launch Services dump, what typing suggests, and every name a listed app is closed by.
// ABOUTME: The records are cut from a real dump of a Mac whose iPhone is in French (macOS 27.2, 2026-12-29).

import HelperLib
import XCTest
@testable import mirroir_mcp

final class PhoneAppCatalogTests: XCTestCase {

    private static let dump = """
        Checking data integrity......done.
        --------------------------------------------------------------------------------
        bundle id:                  Calculator (0x14a8)
        name:                       Calculator
        displayName:                Calculator
        localizedNames:             "de" = "Rechner", "en" = ?, "en_CA" = "Calculator", "fr" = "Calculatrice", "fr_CA" = "Calculatrice", "LSDefaultLocalizedValue" = "Calculator", "nl" = "Reken\u{00AD}machine"
        identifier:                 com.apple.calculator
        infoDictionary:             {
            identifier: "not.a.field";
        }
        class:                      kLSBundleClassRemotePlaceholder (0x10)
        --------------------------------------------------------------------------------
        bundle id:                  Calculator (0x1)
        name:                       Calculator
        identifier:                 com.apple.calculator
        class:                      kLSBundleClassApplication (0x2)
        --------------------------------------------------------------------------------
        name:                       FindMy
        displayName:                FindMy
        localizedNames:             "en" = "Find My", "fr" = "Localiser", "LSDefaultLocalizedValue" = "FindMy"
        identifier:                 com.apple.findmy
        class:                      kLSBundleClassRemotePlaceholder (0x10)
        --------------------------------------------------------------------------------
        name:                       WhatsApp
        displayName:                \u{200E}WhatsApp
        localizedNames:             "LSDefaultLocalizedValue" = "\u{200E}WhatsApp"
        identifier:                 net.whatsapp.WhatsApp
        class:                      kLSBundleClassRemotePlaceholder (0x10)
        --------------------------------------------------------------------------------
        name:                       Google Maps
        identifier:                 com.google.Maps
        class:                      kLSBundleClassRemotePlaceholder (0x10)
        --------------------------------------------------------------------------------
        identifier:                 com.example.nameless
        class:                      kLSBundleClassRemotePlaceholder (0x10)
        """

    private let apps = PhoneAppCatalog.parse(dump, languages: ["en-CA", "fr"])
    private func labels(_ typed: String) -> [String] { PhoneAppCatalog.suggestions(typed, among: apps).map(\.label) }

    func testOnlyTheIPhonesNamedAppsAreReadUnderTheOwnersOwnLanguage() {
        XCTAssertEqual(apps.map(\.name), ["Calculator", "Find My", "Google Maps", "WhatsApp"])
        XCTAssertEqual(apps.first?.names, ["Calculator", "Calculatrice", "Rechner", "Rekenmachine"])
        XCTAssertEqual(PhoneAppCatalog.parse(Self.dump, languages: ["fr-CA", "en"]).map(\.name),
                       ["Calculatrice", "Google Maps", "Localiser", "WhatsApp"])
        XCTAssertEqual(PhoneAppCatalog.parse("lsregister: no such option", languages: ["en"]), [])
    }

    func testTypingFindsAnAppByAWordOfItsNameOrByItsNameInAnotherLanguage() {
        XCTAssertEqual(labels(""), apps.map(\.name))
        XCTAssertEqual(labels("calcul"), ["Calculator"])
        XCTAssertEqual(labels("Calculatr"), ["Calculatrice"])
        XCTAssertEqual(labels("maps"), ["Google Maps"])
        XCTAssertEqual(labels("Lo"), ["Localiser"])
        XCTAssertEqual(labels("Rech"), [], "the start of a name in a language the owner does not use")
        XCTAssertEqual(labels("rechner"), ["Rechner"], "the whole of it")
        XCTAssertEqual(labels("zz"), [])
    }

    func testTheNameAsTypedIsOfferedOnlyWhenTheMacDoesNotKnowIt() throws {
        let calculator = try XCTUnwrap(PhoneAppCatalog.suggestions("Calculator", among: apps).first)
        XCTAssertEqual(MenuBarAppList.choices("Calculator", among: apps, listed: []), [.known(calculator)])
        XCTAssertEqual(MenuBarAppList.choices("Calc", among: apps, listed: []), [.known(calculator), .typed("Calc")])
        XCTAssertEqual(MenuBarAppList.choices(" Banque ", among: apps, listed: []), [.typed("Banque")])
        XCTAssertEqual(MenuBarAppList.choices("App Store", among: apps, listed: []), [])
        let listed = [CallerRules.ListedApp("Calculatrice", opens: false)]
        XCTAssertFalse(MenuBarAppList.choices("", among: apps, listed: listed).contains(.known(calculator)))
    }

    /// Measured on an iPhone in French: "Calculator" was refused and "Calculatrice" opened it.
    func testAnAppSwitchedOffIsClosedUnderItsNameInEveryLanguage() throws {
        let typed = CallerRules(level: .chosen, apps: [.init("Calculator", opens: false)])
        XCTAssertNil(typed.refusal(app: "Calculatrice", settingsNames: []))
        var rules = typed
        rules.apps = PhoneAppCatalog.completing(typed.apps, among: apps)
        for name in ["Calculator", "Calculatrice", "calculatrice", "Rechner"] {
            XCTAssertNotNil(rules.refusal(app: name, settingsNames: []), name)
            XCTAssertTrue(rules.closes(named: name, settingsNames: []), name)
        }
        XCTAssertNil(rules.refusal(app: "WhatsApp", settingsNames: []))
        let read = try JSONDecoder().decode(CallerRules.self, from: JSONEncoder().encode(rules))
        XCTAssertEqual(read, rules)
    }

    func testAnAppIsListedOnceWhateverNameItIsAddedUnder() {
        let calculator = PhoneAppCatalog.completing([.init("Calculator", opens: true)], among: apps)
        XCTAssertNil(MenuBarAppList.adding("Calculatrice", to: calculator, otherApps: true))
        XCTAssertNil(MenuBarAppList.adding("Rechner", otherNames: ["Calculator"], to: [.init("Calculator", opens: true)], otherApps: true))
    }

    func testANameTwoAppsShareInOtherLanguagesCompletesNeither() {
        let home = PhoneApp(id: "a", ownNames: ["Home"], names: ["Home", "Casa"])
        let shop = PhoneApp(id: "b", ownNames: ["Shop"], names: ["Shop", "Casa"])
        XCTAssertNil(PhoneAppCatalog.app(named: "Casa", among: [home, shop]))
        XCTAssertEqual(PhoneAppCatalog.app(named: "home", among: [home, shop]), home)
    }

    /// The picker searches the list at each letter: 200 apps in 40 languages, three of them listed.
    func testSearchingALongListIsQuickEnoughToTypeOver() {
        let apps = (0..<200).map { app in
            PhoneApp(id: "app\(app)", ownNames: ["Name \(app)"], names: ["Name \(app)"] + (0..<40).map { "Name \(app) in \($0)" })
        }
        let listed = apps.prefix(3).map { CallerRules.ListedApp($0.name, opens: false, otherNames: $0.names) }
        var found: [MenuBarAppChoice] = []
        let took = ContinuousClock().measure { found = MenuBarAppList.choices("name", among: apps, listed: listed) }
        XCTAssertEqual(found.count, 198, "the 197 apps not listed, and the name as typed")
        XCTAssertLessThan(took, .milliseconds(250))
    }
}
