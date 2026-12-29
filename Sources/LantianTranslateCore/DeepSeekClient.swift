import Foundation

public enum TranslationError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidBaseURL(String)
    case emptyInput
    case httpError(statusCode: Int, message: String)
    case networkError(String)
    case emptyResponse
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "尚未填写 API 密钥，请先在设置中填入 DeepSeek 密钥。"
        case .invalidBaseURL(let url):
            return "API 地址无效：\(url)"
        case .emptyInput:
            return "没有可翻译的文字。"
        case .httpError(let statusCode, let message):
            let hint: String
            switch statusCode {
            case 401:
                hint = "API 密钥无效或已过期，请检查设置中的密钥。"
            case 402:
                hint = "账户余额不足，请检查 DeepSeek 开放平台余额。"
            case 404:
                hint = "接口地址或模型名不存在，请核对 Base URL 与模型 ID。"
            case 429:
                hint = "请求过于频繁或触发限流，请稍后再试。"
            case 500...599:
                hint = "翻译服务端暂时异常（HTTP \(statusCode)），请稍后重试。"
            default:
                hint = "接口返回错误（HTTP \(statusCode)）。"
            }
            if message.isEmpty {
                return hint
            }
            return "\(hint)\n详情：\(message)"
        case .networkError(let desc):
            return "网络请求失败：\(desc)"
        case .emptyResponse:
            return "模型未返回有效译文，请重试。"
        case .cancelled:
            return "已取消翻译。"
        }
    }
}

public enum SSEStreamParser {
    /// Parses a single `data: ...` SSE line from an OpenAI-compatible chat completion stream.
    /// Returns:
    /// - `.delta(text)` when incremental content is present
    /// - `.done` when `[DONE]` is received
    /// - `.ignore` for comments, empty lines, keep-alives, or metadata-only frames
    public enum Event: Equatable, Sendable {
        case delta(String)
        case done
        case ignore
    }

    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
            }
            let delta: Delta?
        }
        let choices: [Choice]?
    }

    public static func parseLine(_ rawLine: String) -> Event {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(":") else {
            return .ignore
        }
        guard trimmed.hasPrefix("data:") else {
            return .ignore
        }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        if payload == "[DONE]" {
            return .done
        }
        guard let data = payload.data(using: .utf8) else {
            return .ignore
        }
        guard let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data) else {
            return .ignore
        }
        if let content = chunk.choices?.first?.delta?.content, !content.isEmpty {
            return .delta(content)
        }
        return .ignore
    }
}

public struct DeepSeekClient: Sendable {
    public static let systemPrompt = """
    你是「岚天翻译」内置的专业实时翻译引擎。无论用户输入的是英文、日文、韩文、其他外语、多语混排，还是中文，都请直接输出自然、准确、通顺的简体中文译文。
    要求：
    1. 只输出最终译文，不要加开场白、说明、注释、原文复述或外层引号。
    2. 忠实保留原意、术语、数字、代码符号与合理分段；无通用译名的专有名词或代码标识符可保留原样。
    3. 若输入含中英/中日等混排，将外文自然融入通顺中文；若输入已是繁体中文、生硬机翻或普通中文，也直接输出清晰自然的简体中文。
    """

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.waitsForConnectivity = false
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    /// Streams translated Simplified Chinese text incrementally via SSE.
    public func streamTranslate(
        text: String,
        config: AppConfig,
        onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        let trimmedInput = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            throw TranslationError.emptyInput
        }
        guard config.hasAPIKey else {
            throw TranslationError.missingAPIKey
        }

        let endpointURL: URL
        do {
            endpointURL = try config.chatCompletionsURL()
        } catch {
            throw TranslationError.invalidBaseURL(config.effectiveBaseURL)
        }

        let request = try buildChatRequest(
            url: endpointURL,
            apiKey: config.trimmedAPIKey,
            model: config.effectiveModel,
            systemPrompt: Self.systemPrompt,
            userText: trimmedInput,
            stream: true,
            maxTokens: nil,
            timeout: max(20, config.timeoutSeconds)
        )

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch is CancellationError {
            throw TranslationError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw TranslationError.cancelled
        } catch {
            throw TranslationError.networkError(friendlyNetworkMessage(error))
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.networkError("服务器未返回有效的 HTTP 响应。")
        }

        if !(200...299).contains(httpResponse.statusCode) {
            var errorBody = Data()
            for try await byte in bytes {
                errorBody.append(byte)
                if errorBody.count >= 16_384 { break }
            }
            let message = extractAPIErrorMessage(from: errorBody)
            throw TranslationError.httpError(statusCode: httpResponse.statusCode, message: message)
        }

        var accumulated = ""
        do {
            streamLoop: for try await line in bytes.lines {
                try Task.checkCancellation()
                switch SSEStreamParser.parseLine(line) {
                case .delta(let fragment):
                    accumulated += fragment
                    await onDelta(fragment)
                case .done:
                    break streamLoop
                case .ignore:
                    continue
                }
            }
        } catch is CancellationError {
            throw TranslationError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw TranslationError.cancelled
        } catch {
            if !accumulated.isEmpty {
                return accumulated
            }
            throw TranslationError.networkError(friendlyNetworkMessage(error))
        }

        let finalResult = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
        if finalResult.isEmpty {
            throw TranslationError.emptyResponse
        }
        return finalResult
    }

    /// Lightweight connectivity & credential test used in Settings.
    public func testConnection(config: AppConfig) async throws -> (reply: String, elapsedMilliseconds: Int) {
        guard config.hasAPIKey else {
            throw TranslationError.missingAPIKey
        }
        let endpointURL: URL
        do {
            endpointURL = try config.chatCompletionsURL()
        } catch {
            throw TranslationError.invalidBaseURL(config.effectiveBaseURL)
        }

        let request = try buildChatRequest(
            url: endpointURL,
            apiKey: config.trimmedAPIKey,
            model: config.effectiveModel,
            systemPrompt: "Translate the user text into Simplified Chinese. Output only the translation.",
            userText: "Hello",
            stream: false,
            maxTokens: 64,
            timeout: 25
        )

        let start = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw TranslationError.cancelled
        } catch {
            throw TranslationError.networkError(friendlyNetworkMessage(error))
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.networkError("服务器未返回有效的 HTTP 响应。")
        }

        if !(200...299).contains(httpResponse.statusCode) {
            throw TranslationError.httpError(
                statusCode: httpResponse.statusCode,
                message: extractAPIErrorMessage(from: data)
            )
        }

        struct NonStreamResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                }
                let message: Message?
            }
            let choices: [Choice]?
        }

        let decoded = try? JSONDecoder().decode(NonStreamResponse.self, from: data)
        let reply = decoded?.choices?.first?.message?.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if reply.isEmpty {
            throw TranslationError.emptyResponse
        }

        let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
        return (reply, elapsedMs)
    }

    internal func buildChatRequest(
        url: URL,
        apiKey: String,
        model: String,
        systemPrompt: String,
        userText: String,
        stream: Bool,
        maxTokens: Int?,
        timeout: TimeInterval
    ) throws -> URLRequest {
        struct ThinkingConfig: Encodable {
            let type: String
        }

        struct Payload: Encodable {
            struct Message: Encodable {
                let role: String
                let content: String
            }
            let model: String
            let messages: [Message]
            let stream: Bool
            let max_tokens: Int?
            let temperature: Double?
            let thinking: ThinkingConfig?
        }

        let isDeepSeek = url.host?.lowercased().contains("deepseek") == true
            || model.lowercased().contains("deepseek")

        let payload = Payload(
            model: model,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: userText)
            ],
            stream: stream,
            max_tokens: maxTokens,
            temperature: isDeepSeek ? nil : 0.2,
            // DeepSeek-V4.1-Flash enables high-effort thinking mode by default, which causes
            // 15s+ stalls on simple translations. Explicitly disable thinking for instant replies.
            thinking: isDeepSeek ? ThinkingConfig(type: "disabled") : nil
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(payload)
        return request
    }

    private func extractAPIErrorMessage(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            struct InnerError: Decodable {
                let message: String?
                let type: String?
                let code: String?
            }
            let error: InnerError?
            let message: String?
        }

        if let decoded = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            if let msg = decoded.error?.message, !msg.isEmpty {
                return msg
            }
            if let msg = decoded.message, !msg.isEmpty {
                return msg
            }
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return String(raw.prefix(240))
    }

    private func friendlyNetworkMessage(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return "请求超时，请检查网络或代理设置。"
            case .notConnectedToInternet:
                return "当前无网络连接。"
            case .cannotFindHost, .dnsLookupFailed:
                return "无法解析接口域名，请检查 API 地址或网络。"
            case .cannotConnectToHost:
                return "无法连接到翻译服务器。"
            case .secureConnectionFailed:
                return "HTTPS 安全连接失败，请检查代理或证书设置。"
            default:
                return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
