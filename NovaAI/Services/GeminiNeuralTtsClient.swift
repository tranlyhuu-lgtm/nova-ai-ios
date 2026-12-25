import Foundation

/// Tổng hợp giọng nói tự nhiên bằng Google Gemini Native TTS:
/// - Giọng nữ miền Bắc Việt Nam (chuẩn Hà Nội), nhẹ nhàng, ấm áp, truyền cảm.
/// - Tự động chọn model khả dụng (gemini-3.8-flash-lite-tts -> gemini-3.8-flash-tts -> gemini-2.5-flash-preview-tts)
///   và đóng gói sẵn chuẩn WAV 24kHz 16-bit mono cho AVAudioPlayer.
actor GeminiNeuralTtsClient {
    static let shared = GeminiNeuralTtsClient()

    private let candidateModels = [
        "gemini-3.8-flash-lite-tts",
        "gemini-3.8-flash-tts",
        "gemini-2.5-flash-preview-tts"
    ]
    private var cachedWorkingModel: String?
    private let session: URLSession

    private let styleViNorthFemale =
        "Giọng nữ miền Bắc Việt Nam chuẩn Hà Nội, phát âm chuẩn sắc nét, nhẹ nhàng, ấm áp, tự nhiên và truyền cảm."
    private let styleEnFemale =
        "Warm, clear, natural friendly female voice."

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        self.session = URLSession(configuration: cfg)
    }

    func synthesizeWav(
        apiKey: String,
        baseURL: String,
        text: String,
        isVietnamese: Bool
    ) async -> Data? {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty, !cleanText.isEmpty else { return nil }

        var cleanBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleanBase.hasSuffix("/") { cleanBase.removeLast() }
        if cleanBase.isEmpty { cleanBase = "https://generativelanguage.googleapis.com" }

        var ordered: [String] = []
        if let cached = cachedWorkingModel { ordered.append(cached) }
        for m in candidateModels where !ordered.contains(m) { ordered.append(m) }

        for model in ordered {
            if Task.isCancelled { return nil }
            if let wav = await synthesizeWithModel(
                apiKey: cleanKey,
                baseURL: cleanBase,
                model: model,
                text: cleanText,
                isVietnamese: isVietnamese
            ), wav.count > 1024 {
                cachedWorkingModel = model
                return wav
            }
        }
        return nil
    }

    private func synthesizeWithModel(
        apiKey: String,
        baseURL: String,
        model: String,
        text: String,
        isVietnamese: Bool
    ) async -> Data? {
        let urlStr = "\(baseURL)/v1beta/models/\(model):generateContent?key=\(apiKey)"
        guard let url = URL(string: urlStr) else { return nil }

        let style = isVietnamese ? styleViNorthFemale : styleEnFemale
        let isV38 = model.contains("3.8")

        let partObj: [String: Any] = isV38
            ? ["text": text, "speechMetadata": ["style": style]]
            : ["text": "Đọc nguyên văn đoạn sau bằng \(style):\n\(text)"]

        let bodyObj: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": [partObj]
                ]
            ],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    "voiceConfig": [
                        "prebuiltVoiceConfig": [
                            "voiceName": "Aoede"
                        ]
                    ]
                ]
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else { return nil }
        req.httpBody = bodyData

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else {
                return nil
            }

            for part in parts {
                guard let inline = part["inlineData"] as? [String: Any],
                      let b64 = inline["data"] as? String,
                      let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                      decoded.count >= 256 else {
                    continue
                }
                if decoded.count >= 4,
                   decoded[0] == 0x52, decoded[1] == 0x49, decoded[2] == 0x46, decoded[3] == 0x46 {
                    return decoded
                }
                let mime = (inline["mimeType"] as? String ?? "").lowercased()
                let sampleRate = parseSampleRate(mime)
                return wrapPcm16MonoAsWav(decoded, sampleRate: sampleRate)
            }
            return nil
        } catch {
            return nil
        }
    }

    private func parseSampleRate(_ mime: String) -> UInt32 {
        if let range = mime.range(of: "rate=") {
            let suffix = mime[range.upperBound...]
            let digits = suffix.prefix { $0.isNumber }
            if let val = UInt32(digits), val >= 8000, val <= 96000 {
                return val
            }
        }
        return 24000
    }

    private func wrapPcm16MonoAsWav(_ pcm: Data, sampleRate: UInt32 = 24000) -> Data {
        let dataSize = UInt32(pcm.count)
        let chunkSize = 36 &+ dataSize
        let byteRate = sampleRate &* 2
        var header = Data(capacity: 44 + pcm.count)

        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }

        header.append(contentsOf: "RIFF".utf8)
        appendLE32(chunkSize)
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(sampleRate)
        appendLE32(byteRate)
        appendLE16(2)
        appendLE16(16)
        header.append(contentsOf: "data".utf8)
        appendLE32(dataSize)
        header.append(pcm)
        return header
    }
}
