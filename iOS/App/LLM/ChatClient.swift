import Foundation
import Type4MeTransferCore

/// Shared persistent URLSession pool for low-latency TLS 1.3 & HTTP/2 reuse.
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
        thinkingOff = value(Type4MeTransferSupport.LLMHint.thinkingOff)
        reasoningSplit = value(Type4MeTransferSupport.LLMHint.reasoningSplit) == "1"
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

/// Unified OpenAI-compatible (`/chat/completions`) and Anthropic (`/messages`) client.
struct ChatClient: Sendable {
    let config: LLMEndpointConfig

    func complete(system: String?, user: String, timeout: TimeInterval = 20) async throws -> String {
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
                "max_tokens": 4096,
                "messages": [["role": "user", "content": user]],
            ]
            if let system { body["system"] = system }
            if config.thinkingOff != nil,
               let type = LLMProvider.claudeThinkingOffType(for: config.model) {
                body["thinking"] = ["type": type]
            }
        } else {
            if !config.apiKey.isEmpty {
                request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
            }
            var messages: [[String: String]] = []
            if let system { messages.append(["role": "system", "content": system]) }
            messages.append(["role": "user", "content": user])
            body = ["model": config.model, "messages": messages, "stream": false]

            var effort = config.reasoningEffort
            switch config.thinkingOff {
            case "thinking": body["thinking"] = ["type": "disabled"]
            case "enableThinking": body["enable_thinking"] = false
            case "reasoning": body["reasoning"] = ["effort": "none"]
            case "reasoningEffort": effort = "none"
            default: break
            }
            if let effort { body["reasoning_effort"] = effort }
            if config.reasoningSplit { body["reasoning_split"] = true }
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

    /// Strips all `<think>...</think>` blocks as well as any unclosed `<think>` tail
    /// (e.g., if a model stopped early on token limit).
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
        let recommended: [LLMProvider] = [.bailian, .doubao, .deepseek, .kimi, .openai, .gemini]
        let rest = cloud.filter { !recommended.contains($0) && $0 != .custom }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        return (recommended.filter(cloud.contains) + rest + [.custom]).map(LLMProviderPreset.init(provider:))
    }()

    static func preset(for id: String) -> LLMProviderPreset {
        all.first { $0.id == id } ?? all.last!
    }

    func thinkingOff(for model: String) -> String? {
        guard provider != .openrouter else { return nil }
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
