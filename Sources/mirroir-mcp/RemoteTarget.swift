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
// ABOUTME: A target that is another Mac's `mirroir-mcp serve` (carnet#102): its phone, driven from here.
// ABOUTME: Tool calls aimed at it are forwarded over HTTP with a bearer token: a static one, or a client-credentials one.

import Foundation
import os
import HelperLib

/// Another Mac's `mirroir-mcp serve`, configured in targets.json either with a
/// static token, `{"type": "mirroir-remote", "url": "http://127.0.0.1:8765/mcp", "token_env": "DOUCHE_TOKEN"}`,
/// or, for a serve in public mode, with a machine client made there by `auth client add`:
/// `{"type": "mirroir-remote", "url": "https://phone.example.com/mcp", "client_id_env": "XR_ID", "client_secret_env": "XR_SECRET"}`.
/// The phone paired with that Mac is driven by forwarding each tool call to it; the
/// screen is read there, and the reply comes back as that server wrote it.
struct RemoteTarget: Sendable, Equatable {
    static let configTypeName = "mirroir-remote"

    /// Where the bearer token comes from. Only environment variable names are
    /// configured, so no secret sits in targets.json.
    enum Credential: Sendable, Equatable {
        /// The serve's token, read from `env` at each call.
        case token(env: String)
        /// A machine client's id and secret, traded for an access token at the
        /// serve's authorization server (OAuth `client_credentials`).
        case clientCredentials(idEnv: String, secretEnv: String)
    }

    let name: String
    let url: URL
    let credential: Credential
    /// The access token a client-credentials target holds between calls.
    /// Shared by every copy of this target, which is a value type.
    let tokens = RemoteAccessTokens()

    static func == (lhs: RemoteTarget, rhs: RemoteTarget) -> Bool {
        lhs.name == rhs.name && lhs.url == rhs.url && lhs.credential == rhs.credential
    }

    /// Hosts plain HTTP is accepted for: this Mac, as an SSH port forward reaches another.
    static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]

    /// The remote target `config` describes, or why it is refused.
    static func make(config: TargetConfig, name: String) -> Result<RemoteTarget, RemoteTargetError> {
        guard let raw = config.url, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            return .failure(.config("target '\(name)' needs \"url\", the address of the other Mac's mirroir-mcp serve, e.g. http://127.0.0.1:8765/mcp"))
        }
        switch scheme {
        case "https":
            break
        case "http" where loopbackHosts.contains(host):
            break
        case "http":
            return .failure(.config("target '\(name)' sends its token in the clear to \(host). Use https, or reach that Mac through an SSH port forward to 127.0.0.1"))
        default:
            return .failure(.config("target '\(name)' has a \(scheme) url; it must be http to 127.0.0.1 or https"))
        }
        switch credential(config: config, name: name, scheme: scheme) {
        case .failure(let error): return .failure(error)
        case .success(let credential): return .success(RemoteTarget(name: name, url: url, credential: credential))
        }
    }

    /// The credential `config` names: `token_env`, or the pair `client_id_env`
    /// and `client_secret_env` for an https serve. Naming both kinds is refused,
    /// so which one a call uses is never a guess.
    private static func credential(config: TargetConfig, name: String, scheme: String)
        -> Result<Credential, RemoteTargetError> {
        func named(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
            return trimmed
        }
        let token = named(config.tokenEnv)
        let clientID = named(config.clientIDEnv)
        let secret = named(config.clientSecretEnv)
        switch (token, clientID, secret) {
        case (let token?, nil, nil):
            return .success(.token(env: token))
        case (nil, let id?, let secret?):
            guard scheme == ResourceIdentifier.scheme else {
                return .failure(.config("target '\(name)' uses client credentials, which only a serve in public "
                    + "mode accepts: its url must be https"))
            }
            return .success(.clientCredentials(idEnv: id, secretEnv: secret))
        case (nil, nil, nil):
            return .failure(.config("target '\(name)' needs \"token_env\", the environment variable holding that "
                + "serve's token, or \"client_id_env\" and \"client_secret_env\" for a machine client of a serve "
                + "in public mode"))
        case (nil, _, _):
            return .failure(.config("target '\(name)' needs both \"client_id_env\" and \"client_secret_env\""))
        case (.some, _, _):
            return .failure(.config("target '\(name)' names both \"token_env\" and client credentials; keep one"))
        }
    }

    /// Tools that stay on this Mac whatever the target: the target list itself, and
    /// tools that only read or write files here.
    static let localTools: Set<String> = PermissionPolicy.closedWorldTools.union(["list_targets", "switch_target"])

    /// The JSON-RPC body that calls `tool` with `arguments` on the remote. Its own
    /// active target answers: `target` names a target here, not there.
    func requestBody(tool: String, arguments: [String: JSONValue], id: Int) -> Data? {
        var forwarded = arguments
        forwarded.removeValue(forKey: "target")
        return requestBody(method: "tools/call", params: ["name": .string(tool), "arguments": .object(forwarded)],
                           id: id)
    }

    /// The JSON-RPC body of `method` with `params`.
    func requestBody(method: String, params: [String: JSONValue], id: Int) -> Data? {
        let request: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .number(Double(id)),
            "method": .string(method),
            "params": .object(params),
        ])
        return try? JSONEncoder().encode(request)
    }
}

/// Why a remote target could not be configured or called.
enum RemoteTargetError: Error, Equatable {
    case config(String)
    case call(String)

    var message: String {
        switch self {
        case .config(let text), .call(let text): return text
        }
    }
}

/// The transport over URLSession. A redirect is never followed: the 3xx is
/// the reply, which every caller refuses, so a bearer token, a client secret
/// or a request body never travels to a URL other than the one named.
///
/// A request ends at its deadline however the remote behaves (URLSession's
/// own timeout counts only silence), and as soon as `isCancelled` says the
/// call that sent it was cancelled.
struct URLSessionRemoteTransport: RemoteTransport {
    /// The session requests go through: the shared one, whose trust is the system's.
    let session: URLSession
    /// Whether the call this request serves was cancelled.
    let isCancelled: @Sendable () -> Bool

    /// How often a waiting request looks at `isCancelled`.
    static let cancelCheckInterval: DispatchTimeInterval = .milliseconds(200)

    init(session: URLSession = .shared, isCancelled: @escaping @Sendable () -> Bool = { false }) {
        self.session = session
        self.isCancelled = isCancelled
    }

    func send(_ remote: RemoteRequest, timeoutSeconds: Double) -> Result<RemoteReply, RemoteTargetError> {
        let url = remote.url
        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = remote.method
        request.httpBody = remote.body
        for (field, value) in remote.headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let box = OSAllocatedUnfairLock<Result<RemoteReply, RemoteTargetError>?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { data, response, error in
            let outcome: Result<RemoteReply, RemoteTargetError>
            if let error {
                outcome = .failure(.call("cannot reach \(url.absoluteString): \(error.localizedDescription). "
                    + "Is mirroir-mcp serve running on that Mac, and its SSH port forward open?"))
            } else {
                outcome = .success(RemoteReply(status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                                               body: data ?? Data()))
            }
            box.withLock { $0 = outcome }
            done.signal()
        }
        task.delegate = RedirectRefusal()
        task.resume()
        let deadline = DispatchTime.now() + .milliseconds(Int(timeoutSeconds * 1000))
        while done.wait(timeout: min(.now() + Self.cancelCheckInterval, deadline)) == .timedOut {
            if isCancelled() {
                task.cancel()
                return .failure(.call("the call to \(url.absoluteString) was cancelled"))
            }
            if DispatchTime.now() >= deadline {
                task.cancel()
                return .failure(.call("\(url.absoluteString) did not answer within \(Int(timeoutSeconds)) s"))
            }
        }
        return box.withLock { $0 } ?? .failure(.call("no answer from \(url.absoluteString)"))
    }
}

/// Answers every redirect of the task it is set on with "do not follow".
private final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension RemoteTarget {
    /// How long one forwarded call may take: a remote screen read or a run of steps is slow.
    static let callTimeoutSeconds: Double = 600

    /// Call `tool` on the remote and return its `result` object, which this server
    /// passes on as is, or why the call failed.
    func call(
        tool: String, arguments: [String: JSONValue],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        transport: any RemoteTransport = URLSessionRemoteTransport()
    ) -> Result<[String: JSONValue], RemoteTargetError> {
        guard let body = requestBody(tool: tool, arguments: arguments, id: 1) else {
            return .failure(.call("the arguments of \(tool) could not be encoded"))
        }
        return send(body, environment: environment, transport: transport)
    }

    /// Send the JSON-RPC request `method` with `params` to the remote, e.g.
    /// `tools/list`, and return its `result` object, or why there is none.
    func request(
        method: String, params: [String: JSONValue] = [:],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        transport: any RemoteTransport = URLSessionRemoteTransport()
    ) -> Result<[String: JSONValue], RemoteTargetError> {
        guard let body = requestBody(method: method, params: params, id: 1) else {
            return .failure(.call("the params of \(method) could not be encoded"))
        }
        return send(body, environment: environment, transport: transport)
    }

    /// POST `body` with a bearer token. A client-credentials target whose
    /// token is refused gets a new one and sends once more: the serve may
    /// have restarted, or the owner rotated something, since it was issued.
    private func send(_ body: Data, environment: [String: String],
                      transport: any RemoteTransport) -> Result<[String: JSONValue], RemoteTargetError> {
        var refreshed = false
        while true {
            let token: String
            switch bearer(environment: environment, transport: transport) {
            case .failure(let error): return .failure(error)
            case .success(let value): token = value
            }
            let request = RemoteRequest(url: url, headers: [
                "Content-Type": "application/json", "Accept": "application/json", "Authorization": "Bearer \(token)",
            ], body: body)
            let reply: RemoteReply
            switch transport.send(request, timeoutSeconds: Self.callTimeoutSeconds) {
            case .failure(let error): return .failure(error)
            case .success(let value): reply = value
            }
            if reply.status == 401, case .clientCredentials = credential, !refreshed {
                tokens.discard(token)
                refreshed = true
                continue
            }
            return Self.result(status: reply.status, body: reply.body, target: name)
        }
    }

    /// The token to send: the static one, or a cached or newly issued access token.
    private func bearer(environment: [String: String],
                        transport: any RemoteTransport) -> Result<String, RemoteTargetError> {
        switch credential {
        case .token(let env):
            guard let token = environment[env], !token.isEmpty else {
                return .failure(.call("target '\(name)' reads its token from \(env), which is not set "
                    + "in this server's environment. Set it to the token of the serve at \(url.absoluteString)."))
            }
            return .success(token)
        case .clientCredentials(let idEnv, let secretEnv):
            guard let clientID = environment[idEnv], !clientID.isEmpty,
                  let secret = environment[secretEnv], !secret.isEmpty else {
                let missing = [idEnv, secretEnv].filter { environment[$0]?.isEmpty ?? true }
                return .failure(.call("target '\(name)' reads its client credentials from \(idEnv) and "
                    + "\(secretEnv); \(missing.joined(separator: " and ")) not set in this server's environment. "
                    + "`mirroir-mcp auth client add` on the serve's Mac prints both."))
            }
            return tokens.current {
                RemoteClientCredentials.issue(for: self, clientID: clientID, secret: secret, transport: transport)
            }
        }
    }

    /// The `result` of a JSON-RPC reply, or why there is none.
    static func result(status: Int, body: Data, target: String) -> Result<[String: JSONValue], RemoteTargetError> {
        let text = String(decoding: body.prefix(500), as: UTF8.self)
        if status == 401 {
            return .failure(.call("target '\(target)' refused the token: \(text)"))
        }
        guard let reply = try? JSONDecoder().decode(JSONValue.self, from: body),
              case .object(let fields) = reply else {
            return .failure(.call("target '\(target)' answered HTTP \(status): \(text)"))
        }
        if case .object(let error)? = fields["error"] {
            let message = error["message"]?.asString() ?? "unknown error"
            return .failure(.call("target '\(target)' refused the call: \(message)"))
        }
        guard case .object(let result)? = fields["result"] else {
            return .failure(.call("target '\(target)' answered HTTP \(status) without a result: \(text)"))
        }
        return .success(result)
    }
}
