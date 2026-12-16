import Foundation

/// Local brain through Ollama's /api/chat. Nothing leaves the Mac.
public struct OllamaBackend: ModelBackend {
    /// Default local model: the best scorer measured so far on a 16 GB Mac (docs/BENCHMARKS.md).
    /// It also reads screenshots. qwen2.5:7b is smaller and a little faster, but reads text only.
    public static let defaultModel = "qwen3-vl:8b"

    public let model: String
    public let baseURL: String
    /// Keep the model in memory between steps so each step skips loading.
    public var keepAlive = "30m"
    public var contextTokens = 8192

    public var name: String { "ollama/\(model)" }
    public var isLocal: Bool { true }

    public init(model: String, baseURL: String = "http://127.0.0.1:11434") {
        self.model = model
        self.baseURL = baseURL
    }

    public func complete(_ request: ModelRequest) async throws -> ModelResponse {
        var messages: [[String: Any]] = [["role": "system", "content": request.system]]
        for m in request.messages {
            var msg: [String: Any] = ["role": m.role.rawValue, "content": m.text]
            if let img = m.image { msg["images"] = [img.base64EncodedString()] }
            messages.append(msg)
        }
        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": false,
            "keep_alive": keepAlive,
            // Thinking mode is slow and not needed for picking the next click.
            "think": false,
            "options": ["temperature": 0, "num_ctx": contextTokens, "num_predict": request.maxTokens],
        ]
        if request.wantJSON { body["format"] = "json" }

        // Some models reason at length even when asked not to, which makes every step 10 times
        // slower. Starting the answer for them skips it.
        var opening = ""
        if request.wantJSON, await ignoresThinkSwitch() {
            opening = "{"
            body.removeValue(forKey: "format")
            messages.append(["role": "assistant", "content": "</think>\n\n" + opening])
            body["messages"] = messages
        }

        let started = Date()
        let url = URL(string: baseURL + "/api/chat")!
        var obj: [String: Any] = [:]
        var hasImages = request.messages.contains { $0.image != nil }
        while true {
            do {
                obj = try await HTTP.postJSON(url, body: body)
                break
            } catch ModelError.http(_, let text) where hasImages && Self.refusesImages(text) {
                // Text-only model: drop the screenshot and say so, rather than failing the step.
                hasImages = false
                body["messages"] = messages.map { m -> [String: Any] in
                    guard m["images"] != nil else { return m }
                    var t = m
                    t.removeValue(forKey: "images")
                    t["content"] = (m["content"] as? String ?? "") + "\n(A screenshot was taken but this model cannot see images. Use the element list.)"
                    return t
                }
            } catch ModelError.http(_, let text) where body["think"] != nil && text.lowercased().contains("think") {
                // Models without a thinking switch reject the "think" field; retry without it.
                body.removeValue(forKey: "think")
            }
        }
        let seconds = Date().timeIntervalSince(started)
        guard let message = obj["message"] as? [String: Any], let content = message["content"] as? String else {
            throw ModelError.badResponse("no message.content")
        }
        let text = opening + content
        let promptNs = obj["prompt_eval_duration"] as? Double ?? (obj["prompt_eval_duration"] as? Int).map(Double.init)
        return ModelResponse(text: text, seconds: seconds,
                             promptTokens: obj["prompt_eval_count"] as? Int,
                             outputTokens: obj["eval_count"] as? Int,
                             promptSeconds: promptNs.map { $0 / 1e9 })
    }

    private static let knownThinkers = KnownThinkers()

    /// Whether the model keeps reasoning with thinking switched off. Found out once per model,
    /// with a request of a few tokens, and only for models that can think at all.
    func ignoresThinkSwitch() async -> Bool {
        let key = baseURL + "|" + model
        if let known = await Self.knownThinkers.get(key) { return known }
        var ignores = false
        if await capabilities()?.contains("thinking") == true, let url = URL(string: baseURL + "/api/chat") {
            let probe: [String: Any] = [
                "model": model, "stream": false, "think": false, "keep_alive": keepAlive,
                "messages": [["role": "user", "content": "Say ok."]],
                "options": ["temperature": 0, "num_ctx": contextTokens, "num_predict": 8],
            ]
            let reply = try? await HTTP.postJSON(url, body: probe)
            let thinking = (reply?["message"] as? [String: Any])?["thinking"] as? String
            ignores = !(thinking ?? "").isEmpty
        }
        await Self.knownThinkers.set(key, ignores)
        return ignores
    }

    private func capabilities() async -> [String]? {
        guard let url = URL(string: baseURL + "/api/show"),
              let obj = try? await HTTP.postJSON(url, body: ["model": model]) else { return nil }
        return obj["capabilities"] as? [String]
    }

    /// Ollama's wording for "this model can't see" has changed between versions.
    static func refusesImages(_ error: String) -> Bool {
        let e = error.lowercased()
        return ["image", "vision", "multimodal"].contains { e.contains($0) }
    }

    /// Asks Ollama whether the model can see. If it doesn't say, assume it can:
    /// `complete` still drops the screenshot when the model refuses it.
    public func supportsImages() async -> Bool {
        await capabilities()?.contains("vision") ?? true
    }

    /// Names of models installed in this Ollama, for `skydivelocal doctor`.
    public static func installedModels(baseURL: String = "http://127.0.0.1:11434") async -> [String]? {
        guard let url = URL(string: baseURL + "/api/tags"),
              let (data, _) = try? await HTTP.session.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else { return nil }
        return models.compactMap { $0["name"] as? String }
    }
}

private actor KnownThinkers {
    private var models: [String: Bool] = [:]
    func get(_ key: String) -> Bool? { models[key] }
    func set(_ key: String, _ value: Bool) { models[key] = value }
}
