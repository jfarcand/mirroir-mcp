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
// ABOUTME: Tests the reader of the iPhone's notification store on the Mac (carnet#94), on synthetic archives.
// ABOUTME: A banner counts as the iPhone's only when the store holds its text; an unreadable store is an error.

import Foundation
import Testing
@testable import HelperLib

/// An archived object that keeps its fields as its own keys, the way a private class does.
@objc(MirroirFakeStoredRequest) private final class FakeStoredRequest: NSObject, NSCoding {
    let fields: [String: String]
    init(_ fields: [String: String]) { self.fields = fields }
    func encode(with coder: NSCoder) { for (key, value) in fields { coder.encode(value as NSString, forKey: key) } }
    init?(coder: NSCoder) { nil }
}

@Suite("IPhoneNotificationStore")
struct IPhoneNotificationStoreTests {

    private func archive(_ root: Any) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: false)
    }

    @Test("a notification archived as a dictionary is read")
    func dictionaryArchive() throws {
        let data = try archive([["AppNotificationTitle": "Alex", "AppNotificationMessage": "On my way",
                                 "Other": "x"] as NSDictionary] as NSArray)
        #expect(IPhoneNotificationStore.notifications(inArchive: data)
                == [StoredIPhoneNotification(title: "Alex", sender: "", message: "On my way")])
    }

    @Test("a notification archived as an object with its own fields is read")
    func objectArchive() throws {
        let data = try archive(FakeStoredRequest(["AppNotificationMessage": "liked your reel",
                                                  "CommunicationContextSender": "alex.photo"]))
        #expect(IPhoneNotificationStore.notifications(inArchive: data)
                == [StoredIPhoneNotification(title: "", sender: "alex.photo", message: "liked your reel")])
    }

    @Test("an empty archive and a file that is not one hold nothing")
    func emptyAndGarbage() throws {
        #expect(IPhoneNotificationStore.notifications(inArchive: try archive(NSArray())).isEmpty)
        #expect(IPhoneNotificationStore.notifications(inArchive: Data("not a plist".utf8)).isEmpty)
    }

    @Test("every app folder under the store is read")
    func folders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (folder, message) in [("A", "one"), ("B", "two")] {
            let dir = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try archive([["AppNotificationMessage": message] as NSDictionary] as NSArray)
                .write(to: dir.appendingPathComponent(IPhoneNotificationStore.fileName))
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        #expect(try IPhoneNotificationStore.delivered(under: root).map(\.message) == ["one", "two"])
    }

    @Test("a store folder that cannot be listed is an error, not an empty store")
    func unreadable() {
        let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        #expect(throws: IPhoneNotificationStore.ReadError.self) {
            try IPhoneNotificationStore.delivered(under: missing)
        }
    }

    @Test("a banner matches on its text and its title, sender or nothing")
    func matching() {
        let stored = [StoredIPhoneNotification(title: "Alex", sender: "", message: "On my  way"),
                      StoredIPhoneNotification(title: "", sender: "alex.photo", message: "liked your reel"),
                      StoredIPhoneNotification(title: "", sender: "", message: "Your code is 1234")]
        #expect(IPhoneNotificationStore.matches(title: "Alex", body: "On my way", in: stored))
        #expect(IPhoneNotificationStore.matches(title: "alex.photo", body: "liked your reel", in: stored))
        #expect(IPhoneNotificationStore.matches(title: "", body: "Your code is 1234", in: stored))
        #expect(!IPhoneNotificationStore.matches(title: "Bob", body: "On my way", in: stored))
        #expect(!IPhoneNotificationStore.matches(title: "Alex", body: "See you", in: stored))
        #expect(!IPhoneNotificationStore.matches(title: "Mail", body: "Your code is 1234", in: stored))
        #expect(!IPhoneNotificationStore.matches(title: "", body: "", in: stored))
    }
}
