import Foundation

/// One message to the model. `image` is an optional JPEG screenshot.
public struct ChatMessage: Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var text: String
    public var image: Data?

    public init(role: Role, text: String, image: Data? = nil) {
        self.role = role; self.text = text; self.image = image
    }
}

public struct ModelRequest: Sendable {
    public var system: String
    public var messages: [ChatMessage]
    public var maxTokens: Int
    /// Ask the backend to force JSON output when it supports it.
    public var wantJSON: Bool

    public init(system: String, messages: [ChatMessage], maxTokens: Int = 700, wantJSON: Bool = true) {
        self.system = system; self.messages = messages; self.maxTokens = maxTokens; self.wantJSON = wantJSON
    }
}

public struct ModelResponse: Sendable {
    public var text: String
    public var seconds: Double
    public var promptTokens: Int?
    public var outputTokens: Int?
    /// Seconds spent reading the prompt (Ollama reports this; cloud APIs don't).
    public var promptSeconds: Double?
}

public enum ModelError: Error, CustomStringConvertible {
    case http(Int, String)
    case badResponse(String)
    case missingKey(String)
    case unreachable(String)

    public var description: String {
        switch self {
        case .http(let code, let body): return "HTTP \(code): \(body.prefix(300))"
        case .badResponse(let m): return "unexpected reply from model: \(m)"
        case .missingKey(let env): return "no API key: set \(env)"
        case .unreachable(let m): return "cannot reach model: \(m)"
        }
    }
}

/// The model switch. Every brain SkydiveLocal can use implements this.
public protocol ModelBackend: Sendable {
    /// e.g. "ollama/qwen2.5:7b" or "anthropic/claude-sonnet-5-5"
    var name: String { get }
    /// True if nothing leaves the Mac.
    var isLocal: Bool { get }
    func complete(_ request: ModelRequest) async throws -> ModelResponse
    /// False for text-only models, so SkydiveLocal doesn't take screenshots they can't read.
    func supportsImages() async -> Bool
    /// True if the model gives points on a 0–1000 scale instead of screenshot pixels.
    var pointsPerThousand: Bool { get }
}

public extension ModelBackend {
    func supportsImages() async -> Bool { true }
    var pointsPerThousand: Bool { Self.usesThousandScale(name) }

    /// Qwen3-VL was trained to give points on a 0–1000 scale, whatever the prompt asks for.
    static func usesThousandScale(_ model: String) -> Bool { model.lowercased().contains("qwen3-vl") }
}

/// Which backend to build, from flags or environment variables.
public struct BackendConfig: Sendable {
    public enum Kind: String, Sendable, CaseIterable { case ollama, openai, anthropic }

    public var kind: Kind
    public var model: String?
    public var baseURL: String?
    public var apiKey: String?

    public init(kind: Kind, model: String? = nil, baseURL: String? = nil, apiKey: String? = nil) {
        self.kind = kind; self.model = model; self.baseURL = baseURL; self.apiKey = apiKey
    }

    /// Reads SKYDIVELOCAL_BACKEND, SKYDIVELOCAL_MODEL, SKYDIVELOCAL_BASE_URL and SKYDIVELOCAL_API_KEY
    /// (falling back to OPENAI_API_KEY / ANTHROPIC_API_KEY).
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> BackendConfig {
        let kind = Kind(rawValue: env["SKYDIVELOCAL_BACKEND"]?.lowercased() ?? "") ?? .ollama
        return BackendConfig(kind: kind, model: env["SKYDIVELOCAL_MODEL"], baseURL: env["SKYDIVELOCAL_BASE_URL"],
                             apiKey: env["SKYDIVELOCAL_API_KEY"])
    }

    public func makeBackend(env: [String: String] = ProcessInfo.processInfo.environment) throws -> ModelBackend {
        switch kind {
        case .ollama:
            return OllamaBackend(model: model ?? OllamaBackend.defaultModel,
                                 baseURL: baseURL ?? env["OLLAMA_HOST"].map(Self.normalizeHost) ?? "http://127.0.0.1:11434")
        case .openai:
            guard let key = apiKey ?? env["OPENAI_API_KEY"] else {
                // Local OpenAI-compatible servers (LM Studio, vLLM) don't need a key.
                if let base = baseURL, base.contains("127.0.0.1") || base.contains("localhost") {
                    return OpenAICompatBackend(model: model ?? "local-model", baseURL: base, apiKey: nil)
                }
                throw ModelError.missingKey("SKYDIVELOCAL_API_KEY or OPENAI_API_KEY")
            }
            guard let model else { throw ModelError.badResponse("--model is required for the openai backend") }
            return OpenAICompatBackend(model: model, baseURL: baseURL ?? "https://api.openai.com/v1", apiKey: key)
        case .anthropic:
            guard let key = apiKey ?? env["ANTHROPIC_API_KEY"] else {
                throw ModelError.missingKey("SKYDIVELOCAL_API_KEY or ANTHROPIC_API_KEY")
            }
            return AnthropicBackend(model: model ?? AnthropicBackend.defaultModel,
                                    baseURL: baseURL ?? "https://api.anthropic.com", apiKey: key)
        }
    }

    static func normalizeHost(_ h: String) -> String {
        h.hasPrefix("http") ? h : "http://\(h)"
    }
}

// MARK: - Shared HTTP helper

enum HTTP {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral   // no disk cache: screens never touch disk
        c.timeoutIntervalForRequest = 180
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    static func postJSON(_ url: URL, body: [String: Any], headers: [String: String] = [:]) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw ModelError.unreachable("\(url.host ?? url.absoluteString): \(error.localizedDescription)")
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw ModelError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ModelError.badResponse("not a JSON object")
        }
        return obj
    }
}
