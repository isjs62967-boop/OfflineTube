import Foundation

enum AIMatchConfidence: String, Codable {
    case high
    case medium
    case low
}

struct AIMatchDecision: Codable, Equatable {
    let bestIndex: Int?
    let confidence: AIMatchConfidence
    let reason: String?
}

enum AIServiceError: LocalizedError {
    case notConfigured
    case invalidURL
    case httpError(statusCode: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "ИИ-модель не выбрана или API-ключ не указан в Настройках."
        case .invalidURL:
            return "Некорректный адрес API."
        case .httpError(let code, let message):
            return "Ошибка API (\(code)): \(message)"
        case .invalidResponse:
            return "Не удалось разобрать ответ ИИ."
        }
    }
}

actor AIService {
    static let shared = AIService()

    private init() {}

    // MARK: - 1. Clean & Refine YouTube Search Query from Filename

    func refineSearchQuery(fileName: String, config: AIConfigSnapshot? = nil) async -> String? {
        let cfg = config ?? PlayerSettingsManager.readAIConfigSnapshot()
        guard cfg.isConfigured else { return nil }

        let stem = YouTubeIDParser.stripVideoExtension(from: fileName)
        let prompt = """
        Ты помогаешь найти точный ролик на YouTube по имени локального видеофайла.
        Имя файла: "\(stem)"
        Верни ТОЛЬКО короткий чистый поисковый запрос для YouTube (убери технические суффиксы вроде 1080p, 60fps, final, copy, даты скачивания, скобки, но сохрани название видео и автора, если они есть).
        Если имя файла похоже на случайный код камеры/скриншота без смысла, верни слово NONE.
        Без кавычек и пояснений.
        """

        guard let reply = try? await generateText(prompt: prompt, config: cfg, expectJSON: false) else {
            return nil
        }
        let cleaned = reply
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if cleaned.isEmpty || cleaned.uppercased() == "NONE" {
            return nil
        }
        return cleaned
    }

    // MARK: - 2. Pick the Most Accurate YouTube Candidate Among Search Results

    func chooseBestCandidate(
        fileName: String,
        durationSeconds: Double?,
        candidates: [YouTubeSearchCandidate],
        config: AIConfigSnapshot? = nil
    ) async -> AIMatchDecision? {
        let cfg = config ?? PlayerSettingsManager.readAIConfigSnapshot()
        guard cfg.isConfigured, !candidates.isEmpty else { return nil }

        let stem = YouTubeIDParser.cleanSearchTitle(from: fileName)
        let durationHint = FormattingHelper.formatDuration(durationSeconds) ?? "неизвестно"

        var candidateLines: [String] = []
        for (idx, item) in candidates.prefix(8).enumerated() {
            let dur = item.durationText ?? "?"
            candidateLines.append("\(idx): title=\"\(item.title)\" | channel=\"\(item.authorName)\" | duration=\"\(dur)\"")
        }

        let prompt = """
        Определи, какой из найденных роликов YouTube точно соответствует локальному видеофайлу.
        Файл: "\(stem)"
        Длительность локального файла: \(durationHint)

        Кандидаты YouTube:
        \(candidateLines.joined(separator: "\n"))

        Верни строго JSON без markdown-обертки вида:
        {"bestIndex": 0, "confidence": "high", "reason": "кратко почему"}
        Правила:
        - bestIndex: номер кандидата (0..\(min(candidates.count, 8) - 1)) или null, если ни один не подходит.
        - confidence: "high" (почти 100% совпадение названия и/или длительности), "medium" (вероятно этот ролик), "low" (сомнительно, лучше спросить пользователя).
        """

        guard let reply = try? await generateText(prompt: prompt, config: cfg, expectJSON: true),
              let decision = decodeDecision(from: reply, candidateCount: min(candidates.count, 8)) else {
            return nil
        }

        return decision
    }

    // MARK: - 3. Test Connection (Settings Button)

    func testConnection(config: AIConfigSnapshot) async -> Result<String, Error> {
        guard config.isConfigured else {
            return .failure(AIServiceError.notConfigured)
        }
        do {
            let text = try await generateText(
                prompt: "Ответь одним словом: OK",
                config: config,
                expectJSON: false
            )
            let shortReply = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return .success("Подключено (\(config.provider.shortBadge)): \(shortReply.prefix(24))")
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Provider Dispatch (Gemini / DeepSeek)

    private func generateText(prompt: String, config: AIConfigSnapshot, expectJSON: Bool) async throws -> String {
        switch config.provider {
        case .none:
            throw AIServiceError.notConfigured
        case .gemini:
            return try await callGeminiWithFallback(
                prompt: prompt,
                apiKey: config.geminiAPIKey,
                preferredModel: config.geminiModel,
                expectJSON: expectJSON
            )
        case .deepseek:
            return try await callDeepSeekWithFallback(
                prompt: prompt,
                apiKey: config.deepseekAPIKey,
                preferredModel: config.deepseekModel,
                expectJSON: expectJSON
            )
        }
    }

    private func callGeminiWithFallback(
        prompt: String,
        apiKey: String,
        preferredModel: String,
        expectJSON: Bool
    ) async throws -> String {
        var modelsToTry: [String] = []
        let primary = preferredModel.isEmpty ? "gemini-3.5-flash" : preferredModel
        modelsToTry.append(primary)
        for fallback in ["gemini-3.5-flash-lite", "gemini-2.5-flash"] where !modelsToTry.contains(fallback) {
            modelsToTry.append(fallback)
        }

        var lastError: Error = AIServiceError.invalidResponse

        for model in modelsToTry {
            let encodedModel = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
            let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? apiKey
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent?key=\(encodedKey)") else {
                throw AIServiceError.invalidURL
            }

            var genConfig: [String: Any] = [
                "temperature": 0.1,
                "maxOutputTokens": 256
            ]
            if expectJSON {
                genConfig["responseMimeType"] = "application/json"
            }

            let body: [String: Any] = [
                "contents": [
                    ["parts": [["text": prompt]]]
                ],
                "generationConfig": genConfig
            ]

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 18
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIServiceError.invalidResponse
            }

            if (200...299).contains(http.statusCode) {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let candidates = json["candidates"] as? [[String: Any]],
                   let first = candidates.first,
                   let content = first["content"] as? [String: Any],
                   let parts = content["parts"] as? [[String: Any]],
                   let text = parts.compactMap({ $0["text"] as? String }).first,
                   !text.isEmpty {
                    return text
                }
                throw AIServiceError.invalidResponse
            } else {
                let errText = extractErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
                lastError = AIServiceError.httpError(statusCode: http.statusCode, message: errText)
                // Only retry next fallback model on 404 (model name unavailable)
                if http.statusCode != 404 {
                    throw lastError
                }
            }
        }

        throw lastError
    }

    private func callDeepSeekWithFallback(
        prompt: String,
        apiKey: String,
        preferredModel: String,
        expectJSON: Bool
    ) async throws -> String {
        guard let url = URL(string: "https://api.deepseek.com/chat/completions") else {
            throw AIServiceError.invalidURL
        }

        var modelsToTry: [String] = []
        let primary = preferredModel.isEmpty ? "deepseek-flash" : preferredModel
        modelsToTry.append(primary)
        if !modelsToTry.contains("deepseek-chat") {
            modelsToTry.append("deepseek-chat")
        }

        var lastError: Error = AIServiceError.invalidResponse

        for model in modelsToTry {
            var body: [String: Any] = [
                "model": model,
                "temperature": 0.1,
                "max_tokens": 256,
                "messages": [
                    ["role": "system", "content": "Ты точный помощник для сопоставления видеофайлов с роликами YouTube."],
                    ["role": "user", "content": prompt]
                ]
            ]
            if expectJSON {
                body["response_format"] = ["type": "json_object"]
            }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 18
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIServiceError.invalidResponse
            }

            if (200...299).contains(http.statusCode) {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let choices = json["choices"] as? [[String: Any]],
                   let first = choices.first,
                   let message = first["message"] as? [String: Any],
                   let content = message["content"] as? String,
                   !content.isEmpty {
                    return content
                }
                throw AIServiceError.invalidResponse
            } else {
                let errText = extractErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
                lastError = AIServiceError.httpError(statusCode: http.statusCode, message: errText)
                if http.statusCode != 400 && http.statusCode != 404 {
                    throw lastError
                }
            }
        }

        throw lastError
    }

    // MARK: - Parsing Helpers

    private func decodeDecision(from rawText: String, candidateCount: Int) -> AIMatchDecision? {
        var cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var idx: Int? = nil
        if let intVal = dict["bestIndex"] as? Int, intVal >= 0, intVal < candidateCount {
            idx = intVal
        }
        let confRaw = (dict["confidence"] as? String)?.lowercased() ?? "low"
        let conf = AIMatchConfidence(rawValue: confRaw) ?? .low
        let reason = dict["reason"] as? String

        return AIMatchDecision(bestIndex: idx, confidence: conf, reason: reason)
    }

    private func extractErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(data: data, encoding: .utf8)?.prefix(140).description
        }
        if let errorObj = json["error"] as? [String: Any], let msg = errorObj["message"] as? String {
            return msg
        }
        if let msg = json["message"] as? String {
            return msg
        }
        return nil
    }
}
