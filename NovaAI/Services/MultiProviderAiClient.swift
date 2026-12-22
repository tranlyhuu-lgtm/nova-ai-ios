import Foundation

enum AiClientError: LocalizedError {
    case missingApiKey(AiProvider)
    case invalidURL(String)
    case httpError(Int, String)
    case emptyResponse
    case unsupportedTranscription(AiProvider)

    var errorDescription: String? {
        switch self {
        case .missingApiKey(let provider):
            return "Chưa nhập API Key cho \(provider.displayName). Hãy mở Cài đặt (biểu tượng bánh răng) để nhập API Key."
        case .invalidURL(let raw):
            return "Địa chỉ máy chủ API không hợp lệ: \(raw)"
        case .httpError(let code, let detail):
            if code == 401 || code == 403 {
                return "API Key không hợp lệ hoặc chưa được cấp quyền (HTTP \(code)). \(detail)"
            }
            if code == 429 {
                return "Đã vượt giới hạn lượt gọi miễn phí (HTTP 429). Vui lòng thử lại sau vài giây."
            }
            if code == 503 {
                return "Máy chủ AI đang quá tải tạm thời (HTTP 503). Vui lòng thử lại."
            }
            return "Lỗi máy chủ AI (HTTP \(code)): \(detail)"
        case .emptyResponse:
            return "AI không trả về nội dung nào."
        case .unsupportedTranscription(let provider):
            return "Chế độ Micro AI trực tiếp hỗ trợ Google Gemini hoặc OpenAI. Hiện đang chọn \(provider.displayName)."
        }
    }
}

final class EmitFlag: @unchecked Sendable {
    var value = false
}

actor MultiProviderAiClient {
    static let shared = MultiProviderAiClient()

    private let session: URLSession
    private var skipThinkingModels: Set<String> = []
    private var liveGeminiModels: [String] = []

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 35
        cfg.timeoutIntervalForResource = 120
        cfg.waitsForConnectivity = true
        self.session = URLSession(configuration: cfg)
    }

    func updateLiveGeminiModels(_ models: [String]) {
        liveGeminiModels = models
    }

    func buildEffectiveSystemPrompt(_ base: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateFormat = "EEEE, 'ngày' dd/MM/yyyy, 'lúc' HH:mm"
        let nowString = formatter.string(from: Date())
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmed.isEmpty ? AssistantPersona.general.systemPrompt : trimmed
        return """
        \(prefix)

        Thông tin thời gian thực của thiết bị người dùng: Hôm nay là \(nowString) (giờ địa phương của thiết bị). Khi người dùng hỏi ngày, thứ, giờ hiện tại hãy trả lời chính xác theo mốc thời gian này.
        """
    }

    func streamChat(
        config: ProviderConfig,
        history: [ChatMessage],
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        if config.provider.requiresApiKey && config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AiClientError.missingApiKey(config.provider)
        }

        switch config.provider {
        case .gemini:
            return try await streamGeminiWithFailover(config: config, history: history, onChunk: onChunk)
        case .openai, .deepseek, .ollama:
            return try await streamOpenAICompatible(config: config, history: history, onChunk: onChunk)
        }
    }

    private func geminiCandidateModels(preferred: String) -> [String] {
        var ordered: [String] = []
        let cleanPreferred = normalizeGeminiModel(preferred)
        if !cleanPreferred.isEmpty && !AiProvider.isDeprecatedGeminiModel(cleanPreferred) {
            ordered.append(cleanPreferred)
        }
        let pool = liveGeminiModels + [
            "gemini-3.5-flash-lite",
            "gemini-3.5-flash",
            "gemini-3.8-flash",
            "gemini-4-neon",
            "gemini-4-carbon",
            "gemini-4-hydrogen",
            "gemini-3-flash-preview",
            "gemini-2.5-flash-lite"
        ]
        for model in pool {
            let norm = normalizeGeminiModel(model)
            if !norm.isEmpty && !ordered.contains(norm) {
                ordered.append(norm)
            }
        }
        return ordered
    }

    private func normalizeGeminiModel(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "models/", with: "")
    }

    private func shouldTryZeroThinking(for model: String) -> Bool {
        let lower = model.lowercased()
        guard !skipThinkingModels.contains(lower) else { return false }
        return lower.contains("flash") || lower.contains("lite")
    }

    private func streamGeminiWithFailover(
        config: ProviderConfig,
        history: [ChatMessage],
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let candidates = geminiCandidateModels(preferred: config.model)
        var lastError: Error = AiClientError.emptyResponse

        for (idx, modelName) in candidates.enumerated() {
            let emitted = EmitFlag()
            do {
                let text = try await streamGeminiSingle(
                    config: config,
                    modelName: modelName,
                    history: history,
                    includeZeroThinking: shouldTryZeroThinking(for: modelName),
                    onChunk: { chunk in
                        emitted.value = true
                        onChunk(chunk)
                    }
                )
                return text
            } catch let err as AiClientError {
                lastError = err
                if case .httpError(let code, _) = err, !emitted.value {
                    if code == 400 && shouldTryZeroThinking(for: modelName) {
                        skipThinkingModels.insert(modelName.lowercased())
                        do {
                            let retryText = try await streamGeminiSingle(
                                config: config,
                                modelName: modelName,
                                history: history,
                                includeZeroThinking: false,
                                onChunk: { chunk in
                                    emitted.value = true
                                    onChunk(chunk)
                                }
                            )
                            return retryText
                        } catch {
                            lastError = error
                        }
                    }
                    if (code == 503 || code == 429 || code == 404) && idx < min(candidates.count - 1, 4) {
                        continue
                    }
                }
                throw lastError
            } catch {
                throw error
            }
        }
        throw lastError
    }

    private func streamGeminiSingle(
        config: ProviderConfig,
        modelName: String,
        history: [ChatMessage],
        includeZeroThinking: Bool,
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlString = "\(base)/v1beta/models/\(modelName):streamGenerateContent?alt=sse&key=\(apiKey)"
        guard let url = URL(string: urlString) else {
            throw AiClientError.invalidURL(urlString)
        }

        let recentHistory = Array(history.filter { !$0.isError && !$0.content.isEmpty }.suffix(24))
        let contents: [[String: Any]] = recentHistory.map { msg in
            [
                "role": msg.role == .user ? "user" : "model",
                "parts": [["text": msg.content]]
            ]
        }

        var generationConfig: [String: Any] = [
            "temperature": config.temperature,
            "maxOutputTokens": 2048
        ]
        if includeZeroThinking {
            generationConfig["thinkingConfig"] = ["thinkingBudget": 0]
        }

        let bodyObj: [String: Any] = [
            "systemInstruction": [
                "parts": [["text": buildEffectiveSystemPrompt(config.systemPrompt)]]
            ],
            "contents": contents,
            "generationConfig": generationConfig
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AiClientError.emptyResponse
        }

        if !(200...299).contains(http.statusCode) {
            var errData = Data()
            for try await b in bytes {
                errData.append(b)
                if errData.count > 4096 { break }
            }
            let detail = extractErrorMessage(from: errData)
            throw AiClientError.httpError(http.statusCode, detail)
        }

        var fullText = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty || payload == "[DONE]" { continue }

            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let first = candidates.first,
                  let content = first["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else {
                continue
            }

            for part in parts {
                if let isThought = part["thought"] as? Bool, isThought { continue }
                if let delta = part["text"] as? String, !delta.isEmpty {
                    fullText += delta
                    onChunk(delta)
                }
            }
        }

        if fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AiClientError.emptyResponse
        }
        return fullText
    }

    private func streamOpenAICompatible(
        config: ProviderConfig,
        history: [ChatMessage],
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let urlString = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: urlString) else {
            throw AiClientError.invalidURL(urlString)
        }

        var messages: [[String: Any]] = [
            ["role": "system", "content": buildEffectiveSystemPrompt(config.systemPrompt)]
        ]
        for msg in history.filter({ !$0.isError && !$0.content.isEmpty }).suffix(24) {
            messages.append([
                "role": msg.role == .user ? "user" : "assistant",
                "content": msg.content
            ])
        }

        let bodyObj: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "messages": messages,
            "temperature": config.temperature,
            "stream": true
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AiClientError.emptyResponse
        }

        if !(200...299).contains(http.statusCode) {
            var errData = Data()
            for try await b in bytes {
                errData.append(b)
                if errData.count > 4096 { break }
            }
            let detail = extractErrorMessage(from: errData)
            throw AiClientError.httpError(http.statusCode, detail)
        }

        var fullText = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty || payload == "[DONE]" { continue }

            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let chunk = delta["content"] as? String,
                  !chunk.isEmpty else {
                continue
            }
            fullText += chunk
            onChunk(chunk)
        }

        if fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AiClientError.emptyResponse
        }
        return fullText
    }

    func fetchAvailableModels(config: ProviderConfig) async throws -> [String] {
        if config.provider.requiresApiKey && config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AiClientError.missingApiKey(config.provider)
        }

        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        switch config.provider {
        case .gemini:
            let urlString = "\(base)/v1beta/models?key=\(apiKey)&pageSize=100"
            guard let url = URL(string: urlString) else { throw AiClientError.invalidURL(urlString) }
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else { throw AiClientError.emptyResponse }
            guard (200...299).contains(http.statusCode) else {
                throw AiClientError.httpError(http.statusCode, extractErrorMessage(from: data))
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else {
                return AiProvider.gemini.suggestedModels
            }
            var parsed: [String] = []
            for item in models {
                guard let rawName = item["name"] as? String else { continue }
                let methods = item["supportedGenerationMethods"] as? [String] ?? []
                guard methods.contains("generateContent") else { continue }
                let name = normalizeGeminiModel(rawName)
                let lower = name.lowercased()
                if lower.contains("embed") || lower.contains("imagen") || lower.contains("veo") || lower.contains("aqa") || lower.contains("tts") {
                    continue
                }
                if AiProvider.isDeprecatedGeminiModel(name) { continue }
                if !parsed.contains(name) {
                    parsed.append(name)
                }
            }
            let sorted = parsed.sorted { a, b in
                geminiRank(a) < geminiRank(b)
            }
            if !sorted.isEmpty {
                liveGeminiModels = sorted
            }
            return sorted.isEmpty ? AiProvider.gemini.suggestedModels : sorted

        case .openai, .deepseek, .ollama:
            let urlString = "\(base)/models"
            guard let url = URL(string: urlString) else { throw AiClientError.invalidURL(urlString) }
            var req = URLRequest(url: url)
            if !apiKey.isEmpty {
                req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw AiClientError.emptyResponse }
            guard (200...299).contains(http.statusCode) else {
                throw AiClientError.httpError(http.statusCode, extractErrorMessage(from: data))
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = json["data"] as? [[String: Any]] else {
                return config.provider.suggestedModels
            }
            let ids = list.compactMap { $0["id"] as? String }.filter {
                let l = $0.lowercased()
                return !l.contains("embedding") && !l.contains("whisper") && !l.contains("dall-e") && !l.contains("tts") && !l.contains("moderation")
            }
            return ids.isEmpty ? config.provider.suggestedModels : Array(ids.prefix(30))
        }
    }

    private func geminiRank(_ name: String) -> (Int, String) {
        let l = name.lowercased()
        if l == "gemini-3.5-flash-lite" { return (0, l) }
        if l.hasPrefix("gemini-3.5-flash") { return (1, l) }
        if l.hasPrefix("gemini-3.8-flash") { return (2, l) }
        if l.hasPrefix("gemini-4-") { return (3, l) }
        if l.hasPrefix("gemini-3") { return (4, l) }
        return (10, l)
    }

    func testConnection(config: ProviderConfig) async throws -> String {
        let models = try await fetchAvailableModels(config: config)
        return "Kết nối thành công! Tìm thấy \(models.count) mô hình khả dụng."
    }

    func transcribeAudio(
        config: ProviderConfig,
        wavData: Data,
        languageTag: String
    ) async throws -> String {
        if config.provider.requiresApiKey && config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AiClientError.missingApiKey(config.provider)
        }

        switch config.provider {
        case .gemini:
            return try await transcribeWithGemini(config: config, wavData: wavData, languageTag: languageTag)
        case .openai:
            return try await transcribeWithOpenAI(config: config, wavData: wavData, languageTag: languageTag)
        case .deepseek, .ollama:
            throw AiClientError.unsupportedTranscription(config.provider)
        }
    }

    private func transcribeWithGemini(
        config: ProviderConfig,
        wavData: Data,
        languageTag: String
    ) async throws -> String {
        let langName = languageTag.hasPrefix("en") ? "tiếng Anh" : "tiếng Việt"
        let base64Audio = wavData.base64EncodedString()
        let base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let candidates = geminiCandidateModels(preferred: config.model)
        var lastError: Error = AiClientError.emptyResponse

        for (idx, modelName) in candidates.prefix(5).enumerated() {
            let urlString = "\(base)/v1beta/models/\(modelName):generateContent?key=\(apiKey)"
            guard let url = URL(string: urlString) else { continue }

            let prompt = "Hãy nghe đoạn ghi âm và chép lại CHÍNH XÁC từng từ người nói bằng \(langName). Chỉ xuất nguyên văn lời nói, không thêm lời giải thích, không thêm dấu ngoặc kép. Nếu không có tiếng người nói rõ ràng, trả về chuỗi rỗng."
            let bodyObj: [String: Any] = [
                "contents": [
                    [
                        "role": "user",
                        "parts": [
                            ["text": prompt],
                            [
                                "inlineData": [
                                    "mimeType": "audio/wav",
                                    "data": base64Audio
                                ]
                            ]
                        ]
                    ]
                ],
                "generationConfig": [
                    "temperature": 0.0,
                    "maxOutputTokens": 512
                ]
            ]

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else { continue }
                if !(200...299).contains(http.statusCode) {
                    let detail = extractErrorMessage(from: data)
                    lastError = AiClientError.httpError(http.statusCode, detail)
                    if (http.statusCode == 503 || http.statusCode == 429 || http.statusCode == 404 || http.statusCode == 400) && idx < 4 {
                        continue
                    }
                    throw lastError
                }

                if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let cands = json["candidates"] as? [[String: Any]],
                   let content = cands.first?["content"] as? [String: Any],
                   let parts = content["parts"] as? [[String: Any]] {
                    let text = parts.compactMap { part -> String? in
                        if let isThought = part["thought"] as? Bool, isThought { return nil }
                        return part["text"] as? String
                    }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    return text
                }
            } catch {
                lastError = error
                if idx < 4 { continue }
                throw error
            }
        }
        throw lastError
    }

    private func transcribeWithOpenAI(
        config: ProviderConfig,
        wavData: Data,
        languageTag: String
    ) async throws -> String {
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let urlString = "\(base)/audio/transcriptions"
        guard let url = URL(string: urlString) else { throw AiClientError.invalidURL(urlString) }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        appendField("model", "whisper-1")
        appendField("language", languageTag.hasPrefix("en") ? "en" : "vi")

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw AiClientError.emptyResponse }
        guard (200...299).contains(http.statusCode) else {
            throw AiClientError.httpError(http.statusCode, extractErrorMessage(from: data))
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private func extractErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
                return msg
            }
            if let msg = json["message"] as? String {
                return msg
            }
        }
        if let raw = String(data: data, encoding: .utf8), !raw.isEmpty {
            return String(raw.prefix(240))
        }
        return "Không có chi tiết lỗi."
    }

    nonisolated static func cleanMarkdownForSpeech(_ raw: String) -> String {
        var text = raw
        // Remove fenced code blocks
        if let regex = try? NSRegularExpression(pattern: "```[\\s\\S]*?```", options: []) {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " đoạn mã ")
        }
        // Remove URLs
        if let regex = try? NSRegularExpression(pattern: "https?://\\S+", options: []) {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        // Strip markdown formatting symbols
        let replacements: [(String, String)] = [
            ("**", ""), ("__", ""), ("`", ""), ("###", ""), ("##", ""), ("#", ""),
            ("---", ""), ("***", ""), ("•", ", "), ("\n- ", "\n"), ("\n* ", "\n")
        ]
        for (target, rep) in replacements {
            text = text.replacingOccurrences(of: target, with: rep)
        }
        // Collapse extra whitespace
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
