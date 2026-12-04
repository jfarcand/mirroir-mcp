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
// ABOUTME: Tests that every API-mode agent diagnoses through one /v1/chat/completions request.
// ABOUTME: The sender is a recording closure standing in for the network; the provider and request builder are real.

import Foundation
import Testing

@testable import HelperLib
@testable import mirroir_mcp

@Suite("ChatCompletionProvider", .serialized)
struct ChatCompletionProviderTests {

    /// What one request carried.
    final class Sent: @unchecked Sendable {
        var url: URL?
        var headers: [String: String] = [:]
        var body: [String: Any] = [:]
        var timeoutSeconds = 0
        var count = 0
    }

    private static let keyVariable = "MIRROIR_TEST_CHAT_COMPLETION_KEY"

    private let payload = DiagnosticPayload(
        skillName: "login", skillFilePath: "login.md",
        failedSteps: [.init(stepIndex: 0, stepType: "tap", label: "Sign In",
                            deterministicDiagnosis: "not found", patches: [])])

    private func config(_ provider: ProviderType, baseURL: String? = nil, model: String? = nil,
                        apiKeyEnv: String? = keyVariable, maxTokens: Int = 1024) -> AgentConfig {
        AgentConfig(name: "test-\(provider.rawValue)", mode: .api, provider: provider,
                    model: model, apiKeyEnvVar: apiKeyEnv, baseURL: baseURL, systemPrompt: "Diagnose.",
                    maxTokens: maxTokens, command: nil, args: nil)
    }

    private func diagnose(_ config: AgentConfig, _ provider: ProviderType) -> (AIDiagnosis?, Sent) {
        let sent = Sent()
        let reply = #"{"model":"m","choices":[{"message":{"content":"{\"analysis\":\"moved\",\"suggested_fixes\":[],\"confidence\":\"high\"}"}}]}"#
        var chat = ChatCompletionProvider(config: config, provider: provider)
        chat.send = { _, url, headers, body, timeout in
            sent.url = url
            sent.headers = headers
            sent.body = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
            sent.timeoutSeconds = timeout
            sent.count += 1
            return Data(reply.utf8)
        }
        return (chat.diagnose(payload: payload), sent)
    }

    private func withKey<T>(_ body: () -> T) -> T {
        setenv(Self.keyVariable, "sk-test", 1)
        defer { unsetenv(Self.keyVariable) }
        return body()
    }

    @Test("Each provider posts to its default host's /v1/chat/completions with its default model",
          arguments: [ProviderType.anthropic, .openai, .ollama, .embacle])
    func defaultHostAndModel(provider: ProviderType) {
        let (diagnosis, sent) = withKey { diagnose(config(provider), provider) }
        #expect(diagnosis?.analysis == "moved")
        #expect(sent.url?.absoluteString == provider.defaultBaseURL + "/v1/chat/completions")
        #expect(sent.body["model"] as? String == provider.defaultModel)
        #expect(sent.headers["Authorization"] == "Bearer sk-test")
        let messages = sent.body["messages"] as? [[String: Any]]
        #expect(messages?.first?["content"] as? String == "Diagnose.")
    }

    @Test("base_url is a host the chat-completions path is appended to")
    func baseURLIsAHost() {
        let (_, sent) = diagnose(config(.ollama, baseURL: "http://gpu-box:11434", model: "qwen3"), .ollama)
        #expect(sent.url?.absoluteString == "http://gpu-box:11434/v1/chat/completions")
        #expect(sent.body["model"] as? String == "qwen3")
    }

    @Test("A hosted provider without its key sends nothing", arguments: [ProviderType.anthropic, .openai])
    func hostedProviderNeedsItsKey(provider: ProviderType) {
        let (missingVariable, unsent) = diagnose(config(provider, apiKeyEnv: nil), provider)
        #expect(missingVariable == nil)
        #expect(unsent.count == 0)
        let (emptyVariable, stillUnsent) = diagnose(config(provider), provider)
        #expect(emptyVariable == nil)
        #expect(stillUnsent.count == 0)
    }

    @Test("A local provider sends without a key", arguments: [ProviderType.ollama, .embacle])
    func localProviderNeedsNoKey(provider: ProviderType) {
        let (diagnosis, sent) = diagnose(config(provider, apiKeyEnv: nil), provider)
        #expect(diagnosis != nil)
        #expect(sent.headers["Authorization"] == nil)
    }

    @Test("The Anthropic deadline follows the profile's own max_tokens")
    func anthropicTimeoutFollowsProfileMaxTokens() {
        let (_, small) = withKey { diagnose(config(.anthropic, maxTokens: 8000), .anthropic) }
        let (_, large) = withKey { diagnose(config(.anthropic, maxTokens: 19200), .anthropic) }
        // Compared through the resolver so a local `anthropicTimeoutSeconds` setting cannot fail this test.
        #expect(small.timeoutSeconds == EnvConfig.anthropicTimeoutSeconds(forMaxTokens: 8000))
        #expect(large.timeoutSeconds == EnvConfig.anthropicTimeoutSeconds(forMaxTokens: 19200))
        #expect(EnvConfig.plannedAnthropicTimeoutSeconds(forMaxTokens: 19200)
            > EnvConfig.plannedAnthropicTimeoutSeconds(forMaxTokens: 8000))
    }

    @Test("An absurd profile max_tokens plans to the cap instead of overflowing",
          arguments: [Int.max, Int.max / 3600, -1, Int.min])
    func plannedTimeoutNeverTraps(maxTokens: Int) {
        let planned = EnvConfig.plannedAnthropicTimeoutSeconds(forMaxTokens: maxTokens)
        #expect(planned >= TimingConstants.anthropicMinTimeoutSeconds)
        #expect(planned <= TimingConstants.anthropicMaxNonStreamingSeconds)
    }
}
