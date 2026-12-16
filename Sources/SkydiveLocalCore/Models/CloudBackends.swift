import Foundation

/// Any OpenAI-compatible chat completions API: OpenAI, Gemini's OpenAI endpoint,
/// OpenRouter, or a local LM Studio / vLLM server.
/// Screens are sent to whoever runs `baseURL`.
public struct OpenAICompatBackend: ModelBackend {
    public let model: String
    public let baseURL: String
    let apiKey: String?

    public var name: String { "openai-compat/\(model)" }
    public var isLocal: Bool { baseURL.contains("127.0.0.1") || baseURL.contains("localhost") }

    public init(model: String, baseURL: String, apiKey: String?) {
        self.model = model
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.apiKey = apiKey
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        var messages: [[String: Any]] = [["role": "system", "content": request.system]]
        for m in request.messages {
            if let img = m.image {
                messages.append(["role": m.role.rawValue, "content": [
                    ["type": "text", "text": m.text],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + img.base64EncodedString()]],
                ]])
            } else {
                messages.append(["role": m.role.rawValue, "content": m.text])
            }
        }
        // OpenAI itself wants max_completion_tokens and supports JSON mode; other
        // compatible servers vary, so they get the older, more widely accepted fields.
        let isOpenAI = baseURL.contains("api.openai.com")
        var body: [String: Any] = ["model": model, "messages": messages]
        body[isOpenAI ? "max_completion_tokens" : "max_tokens"] = request.maxTokens
        if request.wantJSON && isOpenAI { body["response_format"] = ["type": "json_object"] }
        var headers: [String: String] = [:]
        if let apiKey { headers["Authorization"] = "Bearer \(apiKey)" }

        let started = Date()
        let obj = try await HTTP.postJSON(URL(string: baseURL + "/chat/completions")!, body: body, headers: headers)
        guard let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = message["content"] as? String else {
            throw ModelError.badResponse("no choices[0].message.content")
        }
        let usage = obj["usage"] as? [String: Any]
        return ModelResponse(text: text, seconds: Date().timeIntervalSince(started),
                             promptTokens: usage?["prompt_tokens"] as? Int,
                             outputTokens: usage?["completion_tokens"] as? Int, promptSeconds: nil)
    }
}

/// Anthropic Messages API. Screens are sent to Anthropic.
public struct AnthropicBackend: ModelBackend {
    public static let defaultModel = "claude-sonnet-5-5"

    public let model: String
    public let baseURL: String
    let apiKey: String

    public var name: String { "anthropic/\(model)" }
    public var isLocal: Bool { false }

    public init(model: String, baseURL: String = "https://api.anthropic.com", apiKey: String) {
        self.model = model
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.apiKey = apiKey
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        var messages: [[String: Any]] = []
        for m in request.messages {
            var content: [[String: Any]] = []
            if let img = m.image {
                content.append(["type": "image", "source": [
                    "type": "base64", "media_type": "image/jpeg", "data": img.base64EncodedString(),
                ]])
            }
            content.append(["type": "text", "text": m.text])
            messages.append(["role": m.role.rawValue, "content": content])
        }
        // The system prompt never changes between steps, so mark it cacheable.
        let body: [String: Any] = [
            "model": model,
            "max_tokens": request.maxTokens,
            "system": [["type": "text", "text": request.system, "cache_control": ["type": "ephemeral"]]],
            "messages": messages,
        ]
        let headers = ["x-api-key": apiKey, "anthropic-version": "2023-06-01"]
        let started = Date()
        let obj = try await HTTP.postJSON(URL(string: baseURL + "/v1/messages")!, body: body, headers: headers)
        guard let content = obj["content"] as? [[String: Any]] else {
            throw ModelError.badResponse("no content")
        }
        let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        let usage = obj["usage"] as? [String: Any]
        return ModelResponse(text: text, seconds: Date().timeIntervalSince(started),
                             promptTokens: usage?["input_tokens"] as? Int,
                             outputTokens: usage?["output_tokens"] as? Int, promptSeconds: nil)
    }
}
