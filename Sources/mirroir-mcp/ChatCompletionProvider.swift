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
// ABOUTME: The diagnosis provider of every API-mode agent: one /v1/chat/completions call through requestChatCompletion.
// ABOUTME: Anthropic, OpenAI, Ollama and embacle differ only in their default host, model, deadline and key rule.

import Foundation
import HelperLib

extension ProviderType {

    /// The host a profile of this provider talks to when it names no `base_url`.
    var defaultBaseURL: String {
        switch self {
        case .anthropic: return "https://api.anthropic.com"
        case .openai: return "https://api.openai.com"
        case .ollama: return "http://localhost:11434"
        case .embacle: return defaultAgentBaseURL
        }
    }

    /// The model a profile of this provider asks for when it names none.
    var defaultModel: String {
        switch self {
        case .anthropic: return defaultAnthropicModel
        case .openai: return "gpt-5.3"
        case .ollama: return "llama3"
        case .embacle: return defaultAgentModel
        }
    }

    /// Whether a call is refused without the key the profile's `api_key_env`
    /// names: hosted APIs answer nothing without one; local servers need none.
    var requiresAPIKey: Bool {
        switch self {
        case .anthropic, .openai: return true
        case .ollama, .embacle: return false
        }
    }

    /// The deadline of one diagnosis call asking for `maxTokens`.
    func timeoutSeconds(maxTokens: Int) -> Int {
        switch self {
        case .anthropic: return EnvConfig.anthropicTimeoutSeconds(forMaxTokens: maxTokens)
        case .openai: return EnvConfig.openAITimeoutSeconds
        case .ollama: return EnvConfig.ollamaTimeoutSeconds
        case .embacle: return EnvConfig.embacleTimeoutSeconds
        }
    }
}

/// Diagnoses a failed skill through an OpenAI-compatible chat completion: the
/// system prompt, then the diagnostic payload as JSON, one reply parsed as an
/// `AIDiagnosis`.
struct ChatCompletionProvider: AIAgentProviding {
    let config: AgentConfig
    let provider: ProviderType
    /// How the request travels; tests replace it.
    var send: AgentRequestSending = liveAgentRequestSender

    func diagnose(payload: DiagnosticPayload) -> AIDiagnosis? {
        if provider.requiresAPIKey {
            guard let apiKeyEnv = config.apiKeyEnvVar else {
                fputs("Warning: AI agent '\(config.name)' has no API key env var configured\n", stderr)
                return nil
            }
            guard let apiKey = ProcessInfo.processInfo.environment[apiKeyEnv], !apiKey.isEmpty else {
                fputs("Warning: AI agent '\(config.name)' requires \(apiKeyEnv) env var\n", stderr)
                return nil
            }
        }

        guard let payloadJSON = try? JSONEncoder().encode(payload),
              let payloadText = String(data: payloadJSON, encoding: .utf8) else {
            return nil
        }

        guard let reply = requestChatCompletion(
            systemPrompt: config.systemPrompt ?? loadSystemPrompt(),
            userText: payloadText,
            model: config.model ?? provider.defaultModel,
            maxTokens: config.maxTokens,
            agentConfig: config,
            defaultBaseURL: provider.defaultBaseURL,
            transport: config.transport(),
            timeoutSeconds: provider.timeoutSeconds(maxTokens: config.maxTokens),
            send: send
        ) else {
            return nil
        }

        let usageNote = reply.usage.map {
            "tokens prompt=\($0.promptTokens) completion=\($0.completionTokens) total=\($0.totalTokens)"
        } ?? "tokens not reported by provider"
        DebugLog.log("diagnosis", "\(provider.rawValue): \(usageNote)")

        return parseAIDiagnosisResponse(
            data: Data(reply.text.utf8),
            modelUsed: config.model ?? config.name)
    }
}
