import Foundation

enum AiProvider: String, CaseIterable, Codable, Identifiable {
    case gemini = "GEMINI"
    case openai = "OPENAI"
    case deepseek = "DEEPSEEK"
    case ollama = "OLLAMA"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openai: return "OpenAI / ChatGPT"
        case .deepseek: return "DeepSeek"
        case .ollama: return "Ollama / Tùy chỉnh"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .gemini: return "https://generativelanguage.googleapis.com"
        case .openai: return "https://api.openai.com/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .ollama: return "http://192.168.1.100:11434/v1"
        }
    }

    var defaultModel: String {
        switch self {
        case .gemini: return "gemini-3.5-flash-lite"
        case .openai: return "gpt-5.6-terra"
        case .deepseek: return "deepseek-chat"
        case .ollama: return "llama3.3"
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .gemini:
            return [
                "gemini-3.5-flash-lite",
                "gemini-3.5-flash",
                "gemini-3.8-flash",
                "gemini-4-neon",
                "gemini-4-carbon",
                "gemini-4-hydrogen"
            ]
        case .openai:
            return [
                "gpt-6.1-terra",
                "gpt-6-luna",
                "gpt-6.2-sol",
                "gpt-5.6-terra",
                "gpt-5.6-luna",
                "gpt-4.1-mini"
            ]
        case .deepseek:
            return ["deepseek-chat", "deepseek-reasoner", "deepseek-flash", "deepseek-pro"]
        case .ollama:
            return ["llama3.3", "qwen2.5", "gemma3", "deepseek-r1"]
        }
    }

    var requiresApiKey: Bool {
        self != .ollama
    }

    var apiKeyHint: String {
        switch self {
        case .gemini: return "AIza... (lấy miễn phí tại aistudio.google.com)"
        case .openai: return "sk-... (từ platform.openai.com)"
        case .deepseek: return "sk-... (từ platform.deepseek.com)"
        case .ollama: return "Để trống nếu dùng Ollama nội bộ"
        }
    }

    static func isDeprecatedGeminiModel(_ model: String) -> Bool {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "models/", with: "")
        return m.hasPrefix("gemini-1.") ||
            m.hasPrefix("gemini-2.0") ||
            m.hasPrefix("gemini-2.5") ||
            m == "gemini-pro" ||
            m == "gemini-pro-vision" ||
            m == "gemini-4-argon"
    }
}

enum AssistantPersona: String, CaseIterable, Identifiable {
    case general
    case voiceConcise
    case tutor
    case coder
    case translator

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return "Trợ lý tổng hợp"
        case .voiceConcise: return "Gọn nhẹ cho giọng nói"
        case .tutor: return "Gia sư giải thích"
        case .coder: return "Lập trình viên"
        case .translator: return "Dịch thuật Việt–Anh"
        }
    }

    var systemPrompt: String {
        switch self {
        case .general:
            return "Bạn là Nova, trợ lý AI thông minh, thân thiện và ngắn gọn trên iPhone. Hãy trả lời bằng tiếng Việt tự nhiên, rõ ràng, dễ hiểu và hữu ích."
        case .voiceConcise:
            return "Bạn là trợ lý giọng nói Nova. Hãy trả lời ngắn gọn trong 2–4 câu, ngôn ngữ nói tự nhiên như giao tiếp đời thường, tránh dùng bảng biểu hay ký hiệu phức tạp để đọc thành tiếng nghe mượt mà."
        case .tutor:
            return "Bạn là gia sư kiên nhẫn, giải thích từng bước từ cơ bản đến nâng cao bằng ví dụ thực tế, dễ nhớ bằng tiếng Việt."
        case .coder:
            return "Bạn là kỹ sư phần mềm cao cấp. Đưa ra giải pháp chuẩn xác, mã nguồn sạch kèm giải thích ngắn gọn."
        case .translator:
            return "Bạn là chuyên gia dịch thuật Anh–Việt tự nhiên. Nếu người dùng nhập tiếng Việt hãy dịch sang tiếng Anh tự nhiên; nếu nhập tiếng Anh hãy dịch sang tiếng Việt sát nghĩa kèm giải thích từ vựng nổi bật."
        }
    }
}

enum VoiceLanguage: String, CaseIterable, Codable, Identifiable {
    case vietnamese = "vi-VN"
    case english = "en-US"

    var id: String { rawValue }
    var localeTag: String { rawValue }
    var label: String {
        self == .vietnamese ? "Tiếng Việt" : "English (US)"
    }
}

enum MusicAppTarget: String, CaseIterable, Codable, Identifiable {
    case playbgBrowser = "PLAYBG_BROWSER"
    case auto = "AUTO"
    case youtube = "YOUTUBE"
    case youtubeMusic = "YOUTUBE_MUSIC"
    case spotify = "SPOTIFY"
    case zingMp3 = "ZING_MP3"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .playbgBrowser: return "PlayBg Browser"
        case .auto: return "Tự động"
        case .youtube: return "YouTube"
        case .youtubeMusic: return "YT Music"
        case .spotify: return "Spotify"
        case .zingMp3: return "Zing MP3"
        }
    }
}

enum MessageRole: String, Codable {
    case user
    case assistant
}

struct ChatMessage: Identifiable, Codable, Equatable {
    let id: UUID
    let role: MessageRole
    var content: String
    let timestamp: Date
    var isError: Bool

    init(
        id: UUID = UUID(),
        role: MessageRole,
        content: String,
        timestamp: Date = Date(),
        isError: Bool = false
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.isError = isError
    }
}

struct Conversation: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var messages: [ChatMessage]
    let createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String = "Cuộc trò chuyện mới",
        messages: [ChatMessage] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.messages = messages
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct ProviderSlot: Codable, Equatable {
    var apiKey: String
    var baseURL: String
    var model: String
}

struct ProviderConfig {
    let provider: AiProvider
    let apiKey: String
    let baseURL: String
    let model: String
    let systemPrompt: String
    let temperature: Double
}
