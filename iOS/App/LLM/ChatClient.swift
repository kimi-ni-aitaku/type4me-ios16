import Foundation
import Type4MeTransferCore

/// Shared persistent URLSession pool for low-latency TLS 1.3 & HTTP/2 reuse,
/// plus background socket pre-warming while the user is speaking.
enum SharedHTTPPool {
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.timeoutIntervalForRequest = 30
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static let asrConfiguration: URLSessionConfiguration = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 4
        return cfg
    }()

    private static let warmLock = NSLock()
    nonisolated(unsafe) private static var lastWarmed: [String: Date] = [:]

    /// Pre-opens TCP + TLS 1.3 + HTTP/2 socket to the LLM host while the user speaks
    /// (throttled to once every 45 s per host), shaving 150–350 ms off release-to-polish.
    static func warmUp(baseURL: String) {
        guard let url = URL(string: baseURL), let host = url.host, !host.isEmpty else { return }
        let now = Date()
        warmLock.lock()
        if let prev = lastWarmed[host], now.timeIntervalSince(prev) < 45 {
            warmLock.unlock()
            return
        }
        lastWarmed[host] = now
        warmLock.unlock()

        var comps = URLComponents()
        comps.scheme = url.scheme ?? "https"
        comps.host = host
        comps.port = url.port
        comps.path = "/"
        guard let origin = comps.url else { return }

        var req = URLRequest(url: origin, timeoutInterval: 4)
        req.httpMethod = "HEAD"
        Task.detached(priority: .utility) {
            _ = try? await session.data(for: req)
        }
    }
}

struct LLMEndpointConfig: Sendable, Equatable {
    let provider: String
    let apiKey: String
    let model: String
    let baseURL: String
    let reasoningEffort: String?
    let thinkingOff: String?
    let reasoningSplit: Bool

    init?(endpoint: Type4MeTransferPayload.Endpoint) {
        let fields = endpoint.fields
        func value(_ key: String) -> String? {
            let trimmed = fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let baseURL = value("baseURL"), let model = value("model") else { return nil }
        provider = endpoint.provider
        apiKey = value("apiKey") ?? ""
        self.model = model
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        reasoningEffort = value("reasoningEffort")
        // Automatically infer fast thinking-off strategy for known cloud providers
        // so voice polishing never stalls 3–5 s on chain-of-thought tokens.
        let explicitThinkingOff = value(Type4MeTransferSupport.LLMHint.thinkingOff)
        thinkingOff = explicitThinkingOff ?? LLMProviderPreset.preset(for: provider).thinkingOff(for: model)
        reasoningSplit = value(Type4MeTransferSupport.LLMHint.reasoningSplit) == "1"
            || LLMProviderPreset.preset(for: provider).reasoningSplit
    }
}

enum ChatClientError: LocalizedError {
    case invalidURL
    case http(Int, String?)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return L("处理模型的地址无效", "The text model's URL is invalid")
        case .http(let code, let detail):
            return detail.map { L("处理模型返回 \(code)：\($0)", "The text model returned \(code): \($0)") }
                ?? L("处理模型返回 \(code)", "The text model returned \(code)")
        case .emptyResponse:
            return L("处理模型没有返回内容", "The text model returned nothing")
        }
    }
}

/// Caches winning parameter fallback strategies per `(baseURL, model)` so models
/// that require `"minimal"` thinking or reject `temperature` never repeat HTTP 400.
private enum ChatCompatibilityCache {
    struct Strategy: Sendable {
        var thinkingOverride: String?
        var includeTemperature: Bool
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Strategy] = [:]

    static func get(for key: String) -> Strategy? {
        lock.lock()
        let v = cache[key]
        lock.unlock()
        return v
    }

    static func set(_ strategy: Strategy, for key: String) {
        lock.lock()
        cache[key] = strategy
        lock.unlock()
    }
}

/// Unified OpenAI-compatible (`/chat/completions`) and Anthropic (`/messages`) client.
/// Features:
/// - Prompt-prefix caching (`system` role + Anthropic `cache_control: ephemeral`)
/// - Auto thinking-off with cached HTTP 400/422 fallback retry for reasoning/new models
/// - Crisp deterministic decoding (`temperature: 0.2`) for non-reasoning models
struct ChatClient: Sendable {
    let config: LLMEndpointConfig

    private var cacheKey: String { "\(config.baseURL)|\(config.model)" }

    /// Reasoning-only models (OpenAI o1/o3/o4/gpt-5, Kimi K3, GLM-5.3, Claude Opus 5.5)
    /// reject explicit non-1.0 `temperature` with HTTP 400.
    private var defaultIncludeTemperature: Bool {
        let lower = config.model.lowercased()
        let isReasoningOnly = lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4")
            || lower.contains("kimi-k3") || lower.contains("kimi-k2.7")
            || lower.contains("glm-5.3") || lower.contains("claude-opus-5")
            || (lower.hasPrefix("gpt-5") && config.thinkingOff == nil)
        return !isReasoningOnly
    }

    func complete(system: String?, user: String, timeout: TimeInterval = 20) async throws -> String {
        if let cached = ChatCompatibilityCache.get(for: cacheKey) {
            return try await send(
                system: system,
                user: user,
                timeout: timeout,
                thinkingOverride: cached.thinkingOverride,
                includeTemperature: cached.includeTemperature
            )
        }

        let initialTemp = defaultIncludeTemperature
        do {
            return try await send(
                system: system,
                user: user,
                timeout: timeout,
                thinkingOverride: nil,
                includeTemperature: initialTemp
            )
        } catch ChatClientError.http(let code, _) where code == 400 || code == 422 {
            // 1. Gemini 3.x Flash models require `"minimal"` instead of `"none"`.
            if config.provider == LLMProvider.gemini.rawValue && hasOptionalThinkingControls {
                if let minimal = try? await send(
                    system: system,
                    user: user,
                    timeout: timeout,
                    thinkingOverride: "minimal",
                    includeTemperature: initialTemp
                ) {
                    ChatCompatibilityCache.set(.init(thinkingOverride: "minimal", includeTemperature: initialTemp), for: cacheKey)
                    return minimal
                }
            }
            // 2. Fallback: omit optional thinking controls AND explicit temperature for strict endpoints.
            let fallback = try await send(
                system: system,
                user: user,
                timeout: timeout,
                thinkingOverride: "omit",
                includeTemperature: false
            )
            ChatCompatibilityCache.set(.init(thinkingOverride: "omit", includeTemperature: false), for: cacheKey)
            return fallback
        }
    }

    private var hasOptionalThinkingControls: Bool {
        config.thinkingOff != nil || config.reasoningEffort != nil || config.reasoningSplit
    }

    private func send(
        system: String?,
        user: String,
        timeout: TimeInterval,
        thinkingOverride: String?,
        includeTemperature: Bool
    ) async throws -> String {
        let includeThinkingControls = (thinkingOverride != "omit")
        let isClaude = LLMProvider(rawValue: config.provider) == .claude
        let path = isClaude ? "/messages" : "/chat/completions"
        guard let url = URL(string: config.baseURL + path), url.host != nil else {
            throw ChatClientError.invalidURL
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any]
        if isClaude {
            request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = [
                "model": config.model,
                "max_tokens": 2048,
                "messages": [["role": "user", "content": user]],
            ]
            if includeTemperature {
                body["temperature"] = 0.2
            }
            if let system, !system.isEmpty {
                body["system"] = [[
                    "type": "text",
                    "text": system,
                    "cache_control": ["type": "ephemeral"],
                ]]
            }
            if includeThinkingControls,
               config.thinkingOff != nil,
               let type = LLMProvider.claudeThinkingOffType(for: config.model) {
                body["thinking"] = ["type": type]
            }
        } else {
            if !config.apiKey.isEmpty {
                request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
            }
            var messages: [[String: String]] = []
            if let system, !system.isEmpty {
                messages.append(["role": "system", "content": system])
            }
            messages.append(["role": "user", "content": user])
            body = [
                "model": config.model,
                "messages": messages,
                "stream": false,
            ]
            if includeTemperature {
                body["temperature"] = 0.2
            }

            if includeThinkingControls {
                var effort = thinkingOverride ?? config.reasoningEffort
                if thinkingOverride == nil {
                    switch config.thinkingOff {
                    case "thinking": body["thinking"] = ["type": "disabled"]
                    case "enableThinking": body["enable_thinking"] = false
                    case "reasoning": body["reasoning"] = ["effort": "none"]
                    case "reasoningEffort": effort = "none"
                    default: break
                    }
                }
                if let effort { body["reasoning_effort"] = effort }
                if config.reasoningSplit { body["reasoning_split"] = true }
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await SharedHTTPPool.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ChatClientError.http(status, Self.errorDetail(data))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ChatClientError.emptyResponse
        }

        let rawText: String
        if isClaude {
            guard let blocks = json["content"] as? [[String: Any]] else { throw ChatClientError.emptyResponse }
            rawText = blocks.compactMap { ($0["type"] as? String == "text") ? ($0["text"] as? String) : nil }.joined()
        } else {
            guard let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String
            else { throw ChatClientError.emptyResponse }
            rawText = content
        }

        let cleaned = Self.stripThinking(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw ChatClientError.emptyResponse }
        return cleaned
    }

    /// Strips all `<think>...</think>` blocks as well as any unclosed `<think>` tail.
    static func stripThinking(_ text: String) -> String {
        var result = text
        while let open = result.range(of: "<think>") {
            if let close = result.range(of: "</think>", range: open.upperBound..<result.endIndex) {
                result.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                result.removeSubrange(open.lowerBound..<result.endIndex)
                break
            }
        }
        if let strayClose = result.range(of: "</think>") {
            result = String(result[strayClose.upperBound...])
        }
        return result
    }

    static func errorDetail(_ data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let msg = error["message"] as? String {
                return String(msg.prefix(160))
            }
            if let msg = json["message"] as? String { return String(msg.prefix(160)) }
        }
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return String(text.prefix(160))
    }
}

/// Presets for manual text model setup, backed directly by shared `LLMProvider`.
struct LLMProviderPreset: Identifiable, Hashable {
    let provider: LLMProvider

    var id: String { provider.rawValue }
    var name: String { provider.displayName }
    var baseURL: String { provider.defaultBaseURL }
    var models: [String] { provider.modelOptions.map(\.value) }
    var reasoningSplit: Bool { provider.needsReasoningSplit }
    var isCustom: Bool { provider == .custom }
    var usesMessagesAPI: Bool { !provider.isOpenAICompatible }

    static let all: [LLMProviderPreset] = {
        let cloud = Type4MeTransferSupport.llmProviders.compactMap(LLMProvider.init(rawValue:))
        let recommended: [LLMProvider] = [.doubao, .bailian, .deepseek, .gemini, .kimi, .openai]
        let rest = cloud.filter { !recommended.contains($0) && $0 != .custom }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        return (recommended.filter(cloud.contains) + rest + [.custom]).map(LLMProviderPreset.init(provider:))
    }()

    static func preset(for id: String) -> LLMProviderPreset {
        all.first { $0.id == id } ?? all.last!
    }

    func thinkingOff(for model: String) -> String? {
        guard provider != .openrouter else { return nil }
        if provider == .gemini {
            // Google's OpenAI-compatible endpoint supports `reasoning_effort: "none"` (2.5 Flash)
            // with automatic fallback to `"minimal"` (3.x Flash) or omit if rejected.
            return "reasoningEffort"
        }
        switch provider.thinkingDisableField(for: model) {
        case .thinking: return "thinking"
        case .enableThinking: return "enableThinking"
        case .reasoningEffort: return "reasoningEffort"
        case .reasoning: return "reasoning"
        case .think, .lowestReasoningEffort, nil: return nil
        }
    }

    func endpoint(apiKey: String, model: String, baseURL: String) -> Type4MeTransferPayload.Endpoint {
        var fields = [
            "apiKey": apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            "model": model.trimmingCharacters(in: .whitespacesAndNewlines),
            "baseURL": baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        if let hint = thinkingOff(for: fields["model"] ?? "") {
            fields[Type4MeTransferSupport.LLMHint.thinkingOff] = hint
        }
        if reasoningSplit { fields[Type4MeTransferSupport.LLMHint.reasoningSplit] = "1" }
        return .init(provider: id, fields: fields)
    }
}
