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
// ABOUTME: Reads the notifications the iPhone has delivered to this Mac, from the store macOS keeps for them only.
// ABOUTME: A banner is shown as an iPhone notification only when this store holds one with the same text.

import Foundation

/// One notification the iPhone delivered to the Mac, as the store keeps it.
public struct StoredIPhoneNotification: Equatable, Sendable {
    public let title: String
    public let sender: String
    public let message: String

    public init(title: String, sender: String, message: String) {
        self.title = title
        self.sender = sender
        self.message = message
    }
}

/// The store macOS keeps for notifications that came from the iPhone:
/// `<root>/<app folder>/DeliveredNotifications.plist`, one keyed archive per
/// app. The Mac's own notifications are kept elsewhere, so a banner matched
/// here came from the iPhone. A delivered notification leaves the store when
/// it is dismissed.
///
/// The archives hold private classes, so they are read as plain property
/// lists, not unarchived: every archived object whose fields name
/// `AppNotificationTitle` or `AppNotificationMessage` is one notification.
public enum IPhoneNotificationStore {

    public static let titleKey = "AppNotificationTitle"
    public static let messageKey = "AppNotificationMessage"
    public static let senderKey = "CommunicationContextSender"
    public static let fileName = "DeliveredNotifications.plist"

    public enum ReadError: Error, Equatable, CustomStringConvertible {
        /// The store's folder cannot be listed (missing, or no permission to read it).
        case unreadableFolder(String)
        public var description: String {
            switch self {
            case .unreadableFolder(let why): return why
            }
        }
    }

    /// Every notification in the store under `root`. An app file that is not a
    /// keyed archive is skipped; a folder that cannot be listed throws, since
    /// "cannot read the store" is not "no iPhone notifications".
    public static func delivered(under root: URL, fileManager: FileManager = .default) throws -> [StoredIPhoneNotification] {
        let folders: [URL]
        do {
            folders = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        } catch {
            throw ReadError.unreadableFolder((error as NSError).localizedDescription)
        }
        return folders.sorted { $0.path < $1.path }.flatMap { folder -> [StoredIPhoneNotification] in
            guard let data = fileManager.contents(atPath: folder.appendingPathComponent(fileName).path) else { return [] }
            return notifications(inArchive: data)
        }
    }

    /// The notifications in one keyed archive.
    public static func notifications(inArchive data: Data) -> [StoredIPhoneNotification] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let archive = plist as? [String: Any],
              let objects = archive["$objects"] as? [Any] else { return [] }
        func string(_ value: Any?) -> String? {
            if let text = value as? String { return text }
            guard let value, let index = uidValue(value), objects.indices.contains(index) else { return nil }
            return objects[index] as? String
        }
        return objects.compactMap { object -> StoredIPhoneNotification? in
            guard let fields = object as? [String: Any] else { return nil }
            var named: [String: String] = [:]
            if let keys = fields["NS.keys"] as? [Any], let values = fields["NS.objects"] as? [Any] {
                for (key, value) in zip(keys, values) {
                    if let name = string(key), let text = string(value) { named[name] = text }
                }
            } else {
                for (name, value) in fields where !name.hasPrefix("$") {
                    if let text = string(value) { named[name] = text }
                }
            }
            guard named[titleKey] != nil || named[messageKey] != nil else { return nil }
            return StoredIPhoneNotification(title: named[titleKey] ?? "", sender: named[senderKey] ?? "",
                                            message: named[messageKey] ?? "")
        }
    }

    /// The index a keyed archive's UID refers to. Property-list parsing gives
    /// UIDs as an opaque `CFKeyedArchiverUID`; its description carries the value.
    static func uidValue(_ value: Any) -> Int? {
        let text = String(describing: value)
        guard text.contains("CFKeyedArchiverUID"),
              let range = text.range(of: #"value = (\d+)"#, options: .regularExpression) else { return nil }
        return Int(text[range].split(separator: " ").last ?? "")
    }

    /// Whether a banner reading `title` and `body` is one of `stored`: the same
    /// text, with the title matching the stored title, sender, or (for a
    /// notification with neither) nothing. Whitespace runs compare as one space.
    public static func matches(title: String, body: String, in stored: [StoredIPhoneNotification]) -> Bool {
        let bannerTitle = squeezed(title)
        let bannerBody = squeezed(body)
        guard !bannerTitle.isEmpty || !bannerBody.isEmpty else { return false }
        return stored.contains { note in
            guard squeezed(note.message) == bannerBody else { return false }
            let names = [note.title, note.sender].map(squeezed).filter { !$0.isEmpty }
            return names.isEmpty ? bannerTitle.isEmpty : names.contains(bannerTitle)
        }
    }

    static func squeezed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Where macOS keeps the iPhone's notifications for the signed-in user.
    public static var defaultRoot: String {
        NSHomeDirectory() + "/Library/Group Containers/group.com.apple.UserNotifications/Library/"
            + "UserNotifications/Remote/default"
    }
}
