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
// ABOUTME: The `mirroir-mcp share` command: share the iPhone's picture with a person, let them in, and end it.
// ABOUTME: Asks the running serve through its local socket; without serve it reads and ends shares in the files.

import Darwin
import Foundation
import HelperLib

enum ShareCommand {

    static let commandName = "share"
    static let durationOption = "--for"

    enum Action: Equatable {
        case add(name: String, seconds: Int)
        case admit(name: String)
        case list
        case link(name: String)
        case extend(name: String, seconds: Int)
        case end(name: String)
        case stop
    }

    enum Failure: LocalizedError, Equatable {
        case noSuchPerson(String)
        case refused(String)

        var errorDescription: String? {
            switch self {
            case .noSuchPerson(let name):
                return "The iPhone is not shared with \(name). `mirroir-mcp share list` shows with whom it is."
            case .refused(let text): return text
            }
        }
    }

    private static let units: [Character: Int] = ["m": 60, "h": 3_600, "d": 24 * 3_600]

    static var usage: String {
        """
        Usage: mirroir-mcp share <command>

        Lets a person watch this Mac's iPhone in their browser. They can only watch, and they
        see everything on the screen, messages and codes included. Needs a running serve that
        is reached through a relay or a public address.

          add <name> [\(durationOption) <time>]   Share with someone and print their private link. Send
                                      it to them yourself, then run admit.
          admit <name>                Wait for that person, and show the code to read to them
                                      on a call. The code works only while this runs.
          list                        List the people it is shared with, and who is watching.
          link <name>                 Make a new link. Once it is used, the browser that
                                      person uses now is disconnected.
          extend <name> [\(durationOption) <time>]  Give more time, counted from now.
          end <name>                  End one share: the person is disconnected at once.
          stop                        End every share.

          \(durationOption) <time>                A number and m, h or d, such as 2h. Without it, \(defaultTime);
                                      at most \(longestTime).

        The mirroir menu bar app does the same with windows.
        """
    }

    private static let defaultTime = SharingText.span(TimingConstants.sharingDefaultLifetimeSeconds)
    private static let longestTime = SharingText.span(TimingConstants.sharingMaxLifetimeSeconds)

    // MARK: - Parsing

    /// - Throws: `CLIArgumentError` for a command line the command refuses.
    static func parse(_ args: [String]) throws -> Action {
        guard let verb = args.first, verb != durationOption else {
            throw CLIArgumentError.missingArgument("a command: add, admit, list, link, extend, end or stop", command: commandName)
        }
        let rest = Array(args.dropFirst())
        switch verb {
        case "add":
            let (name, seconds) = try nameAndTime(rest)
            return .add(name: name, seconds: seconds)
        case "extend":
            let (name, seconds) = try nameAndTime(rest)
            return .extend(name: name, seconds: seconds)
        case "admit": return .admit(name: try onlyName(rest))
        case "link": return .link(name: try onlyName(rest))
        case "end": return .end(name: try onlyName(rest))
        case "list", "stop":
            if let stray = rest.first { throw CLIArguments.unrecognized(stray, command: commandName) }
            return verb == "list" ? .list : .stop
        default: throw CLIArguments.unrecognized(verb, command: commandName)
        }
    }

    private static func onlyName(_ args: [String]) throws -> String {
        if let option = args.first(where: { $0.hasPrefix("-") }) { throw CLIArguments.unrecognized(option, command: commandName) }
        guard let name = args.first else { throw CLIArgumentError.missingArgument("the person's name", command: commandName) }
        guard args.count == 1 else {
            throw CLIArgumentError.invalidValue(flag: "name", value: args.joined(separator: " "),
                                                expected: "one name; put a name of several words in quotes")
        }
        return name
    }

    private static func nameAndTime(_ args: [String]) throws -> (String, Int) {
        var (words, seconds) = ([String](), TimingConstants.sharingDefaultLifetimeSeconds)
        var index = 0
        while index < args.count {
            if args[index] == durationOption {
                seconds = try time(try CLIArguments.value(after: durationOption, in: args, at: &index))
            } else {
                words.append(args[index])
            }
            index += 1
        }
        return (try onlyName(words), seconds)
    }

    /// "8h" in seconds.
    static func time(_ raw: String) throws -> Int {
        let refusal = CLIArgumentError.invalidValue(flag: durationOption, value: raw,
                                                    expected: "a number and m, h or d, such as 8h, at most 30d")
        guard let unit = raw.last.flatMap({ units[$0] }), let number = Int(raw.dropLast()), number > 0,
              number <= TimingConstants.sharingMaxLifetimeSeconds / unit else { throw refusal }
        return number * unit
    }

    /// The seconds `typed` stands for, in a field.
    ///
    /// - Throws: what to type instead.
    static func typedTime(_ typed: String) throws -> Int {
        guard let seconds = try? time(typed.trimmingCharacters(in: .whitespaces)) else {
            let longest = SharingText.span(TimingConstants.sharingMaxLifetimeSeconds)
            throw Failure.refused("Type a number and m, h or d, such as 2h or 3d, at most \(longest).")
        }
        return seconds
    }

    // MARK: - Running

    /// Returns 0, 1 when it was not done, or the usage exit code.
    static func run(arguments: [String], directory: String = SharingStateFile.defaultDirectory) -> Int32 {
        do {
            let action = try parse(arguments)
            if case .admit(let name) = action { return try ShareAdmitTerminal.run(name: name, directory: directory) }
            print(try perform(action, directory: directory))
            return 0
        } catch let error as CLIArgumentError {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return CLIDispatch.usageExitCode
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    /// Carry out `action`, but for `admit`, and return what to print.
    ///
    /// - Throws: `Failure`, or why neither serve nor the files could be used.
    static func perform(_ action: Action, directory: String, clock: SharingText.Clock = .init(now: Date())) throws -> String {
        let control = ShareOwnerControl(directory: directory)
        switch action {
        case .list: return ShareCommandText.list(try view(control).list, clock)
        case .add(let name, let seconds):
            return try link(control.perform(.share(name: name, seconds: seconds)), replaces: nil, clock)
        case .link(let name):
            let share = try live(name, in: control)
            return try link(control.perform(.newLink(share.id)), replaces: share.admittedAt == nil ? nil : share.name, clock)
        case .extend(let name, let seconds):
            guard case .moreTime(let name, let end) = try done(control.perform(.moreTime(try live(name, in: control).id,
                                                                                         seconds: seconds))) else { break }
            return "\(name) can watch until \(clock.text(end)). They need no new link and no new code."
        case .end(let name):
            // One whose end was not saved can bear the name of a live one: both are ended.
            let shares = try readable(control).shares.filter { ShareRules.sameName($0.name, name) }
            guard !shares.isEmpty else { throw Failure.noSuchPerson(name) }
            return try shares.map { try ended(control.perform(.end($0.id)), asked: $0.name) }.joined(separator: "\n")
        case .stop: return try ended(control.perform(.endAll), asked: nil)
        case .admit: break
        }
        throw ApprovalSocketError.malformed
    }

    static func view(_ control: ShareOwnerControl) throws -> SharingView {
        guard case .view(let view) = try done(control.perform(.list)) else { throw ApprovalSocketError.malformed }
        return view
    }

    /// The list, to find somebody in.
    ///
    /// - Throws: when it cannot be read: nobody in it is not the same as shared with nobody.
    private static func readable(_ control: ShareOwnerControl) throws -> SharingList {
        let list = try view(control).list
        guard !list.isUnreadable else { throw Failure.refused(ShareCommandText.notDone) }
        return list
    }

    /// The live share of `name`.
    static func live(_ name: String, in control: ShareOwnerControl) throws -> SharedWith {
        let found = try readable(control).shares.first {
            if case .endNotSaved = $0.state { return false }
            return ShareRules.sameName($0.name, name)
        }
        guard let found else { throw Failure.noSuchPerson(name) }
        return found
    }

    private static func done(_ reply: ShareReply) throws -> ShareReply {
        switch reply {
        case .refused(let text): throw Failure.refused(text)
        case .gone: throw Failure.refused("That share has ended.")
        case .busy: throw Failure.refused(SharingText.busy)
        default: return reply
        }
    }

    private static func link(_ reply: ShareReply, replaces name: String?, _ clock: SharingText.Clock) throws -> String {
        guard case .link(let person, let url, let end) = try done(reply) else { throw ApprovalSocketError.malformed }
        return ShareCommandText.link(to: person, url: url, until: end, replacesBrowser: name != nil, clock)
    }

    private static func ended(_ reply: ShareReply, asked name: String?) throws -> String {
        guard case .ended(let result) = try done(reply) else { throw ApprovalSocketError.malformed }
        let text = SharingText.ended(result, asked: name)
        if result.outcome == .notSaved { throw Failure.refused(text) }
        return text
    }
}
