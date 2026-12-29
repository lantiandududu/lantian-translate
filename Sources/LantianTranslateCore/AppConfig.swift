import Foundation

public struct AppConfig: Codable, Equatable, Sendable {
    public static let defaultBaseURL = "https://api.deepseek.com"
    public static let defaultModel = "deepseek-flash"
    public static let defaultTimeoutSeconds: Double = 25

    public var apiKey: String
    public var baseURL: String
    public var model: String
    public var timeoutSeconds: Double
    public var autoExpandSourceText: Bool
    public var hotkey: HotkeyShortcut

    public init(
        apiKey: String = "",
        baseURL: String = AppConfig.defaultBaseURL,
        model: String = AppConfig.defaultModel,
        timeoutSeconds: Double = AppConfig.defaultTimeoutSeconds,
        autoExpandSourceText: Bool = false,
        hotkey: HotkeyShortcut = .default
    ) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.model = model
        self.timeoutSeconds = timeoutSeconds
        self.autoExpandSourceText = autoExpandSourceText
        self.hotkey = hotkey
    }

    private enum CodingKeys: String, CodingKey {
        case apiKey
        case baseURL
        case model
        case timeoutSeconds
        case autoExpandSourceText
        case hotkey
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        self.baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? Self.defaultBaseURL
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? Self.defaultModel
        self.timeoutSeconds = try container.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? Self.defaultTimeoutSeconds
        self.autoExpandSourceText = try container.decodeIfPresent(Bool.self, forKey: .autoExpandSourceText) ?? false
        let decodedHotkey = try container.decodeIfPresent(HotkeyShortcut.self, forKey: .hotkey) ?? .default
        self.hotkey = decodedHotkey.isValid ? decodedHotkey : .default
    }

    public var trimmedAPIKey: String {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var effectiveBaseURL: String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultBaseURL : trimmed
    }

    public var effectiveModel: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultModel : trimmed
    }

    public var hasAPIKey: Bool {
        !trimmedAPIKey.isEmpty
    }

    /// Normalizes a user-provided OpenAI-compatible base URL into a chat completions endpoint.
    public func chatCompletionsURL() throws -> URL {
        var raw = effectiveBaseURL
        while raw.hasSuffix("/") {
            raw.removeLast()
        }

        guard let base = URL(string: raw),
              let scheme = base.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = base.host,
              !host.isEmpty else {
            throw ConfigError.invalidBaseURL(raw)
        }

        let lower = raw.lowercased()
        if lower.hasSuffix("/chat/completions") {
            return base
        }

        let endpoint: String
        if base.path.isEmpty || base.path == "/" {
            // Bare domain like https://api.deepseek.com or https://api.openai.com
            endpoint = raw + "/v1/chat/completions"
        } else {
            // Versioned path like /v1, /api/v3, /compatible-mode/v1
            endpoint = raw + "/chat/completions"
        }

        guard let finalURL = URL(string: endpoint) else {
            throw ConfigError.invalidBaseURL(raw)
        }
        return finalURL
    }
}

public enum ConfigError: LocalizedError, Equatable {
    case invalidBaseURL(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let value):
            return "API 地址格式无效：\(value)"
        }
    }
}

public final class ConfigStore: @unchecked Sendable {
    public let fileURL: URL
    private let fileManager: FileManager

    public init(fileURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = appSupport
                .appendingPathComponent("LantianTranslate", isDirectory: true)
                .appendingPathComponent("config.json")
        }
    }

    public func load() -> AppConfig {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return AppConfig()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            return try decoder.decode(AppConfig.self, from: data)
        } catch {
            return AppConfig()
        }
    }

    public func save(_ config: AppConfig) throws {
        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
                .posixPermissions: 0o700
            ])
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)

        try data.write(to: fileURL, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
