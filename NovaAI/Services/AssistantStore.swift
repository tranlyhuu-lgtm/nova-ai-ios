import Foundation
import SwiftUI
import Combine

@MainActor
final class AssistantStore: ObservableObject {
    // Conversations
    @Published var conversations: [Conversation] = []
    @Published var activeConversationId: UUID
    @Published var isStreaming: Bool = false
    @Published var liveAssistantTranscript: String = ""
    @Published var lastUserVoiceText: String = ""
    @Published var isVoiceModePresented: Bool = false

    // Settings
    @Published var selectedProvider: AiProvider = .gemini
    @Published var providerSlots: [AiProvider: ProviderSlot] = [:]
    @Published var selectedPersona: AssistantPersona = .general
    @Published var systemPrompt: String = AssistantPersona.general.systemPrompt
    @Published var temperature: Double = 0.7
    @Published var voiceLanguage: VoiceLanguage = .vietnamese
    @Published var autoSpeakReplies: Bool = true
    @Published var continuousVoiceMode: Bool = true
    @Published var preferAiDirectMic: Bool = false
    @Published var ttsRate: Float = 1.05
    @Published var ttsPitch: Float = 1.0
    @Published var musicAppTarget: MusicAppTarget = .playbgBrowser

    // Live Models & Status
    @Published var fetchedModels: [AiProvider: [String]] = [:]
    @Published var isFetchingModels: Bool = false
    @Published var isTestingConnection: Bool = false
    @Published var settingsStatusMessage: String?
    @Published var settingsStatusIsError: Bool = false

    let voiceManager = VoiceAssistantManager()
    private var activeStreamTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private let defaults = UserDefaults.standard
    private let conversationsURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.conversationsURL = docs.appendingPathComponent("nova_ai_conversations.json")

        let initialConv = Conversation()
        self.activeConversationId = initialConv.id
        self.conversations = [initialConv]

        loadSettings()
        loadConversations()

        voiceManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Pre-fetch live Gemini models in background if API key is present
        Task {
            await prewarmModelsIfConfigured()
        }
    }

    var activeConversation: Conversation {
        conversations.first(where: { $0.id == activeConversationId }) ?? conversations[0]
    }

    var currentSlot: ProviderSlot {
        providerSlots[selectedProvider] ?? ProviderSlot(
            apiKey: "",
            baseURL: selectedProvider.defaultBaseURL,
            model: selectedProvider.defaultModel
        )
    }

    var currentConfig: ProviderConfig {
        let slot = currentSlot
        return ProviderConfig(
            provider: selectedProvider,
            apiKey: slot.apiKey,
            baseURL: slot.baseURL.isEmpty ? selectedProvider.defaultBaseURL : slot.baseURL,
            model: slot.model.isEmpty ? selectedProvider.defaultModel : slot.model,
            systemPrompt: systemPrompt,
            temperature: temperature
        )
    }

    var availableModelsForSelectedProvider: [String] {
        let live = fetchedModels[selectedProvider] ?? []
        return live.isEmpty ? selectedProvider.suggestedModels : live
    }

    // MARK: - Conversation Actions

    func createNewConversation() {
        stopStreaming()
        let conv = Conversation()
        conversations.insert(conv, at: 0)
        activeConversationId = conv.id
        saveConversations()
    }

    func selectConversation(_ id: UUID) {
        stopStreaming()
        activeConversationId = id
    }

    func deleteConversation(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        if conversations.isEmpty {
            let fresh = Conversation()
            conversations = [fresh]
            activeConversationId = fresh.id
        } else if activeConversationId == id {
            activeConversationId = conversations[0].id
        }
        saveConversations()
    }

    func clearAllConversations() {
        stopStreaming()
        let fresh = Conversation()
        conversations = [fresh]
        activeConversationId = fresh.id
        saveConversations()
    }

    func stopStreaming() {
        activeStreamTask?.cancel()
        activeStreamTask = nil
        isStreaming = false
    }

    func sendMessage(_ rawText: String, fromVoice: Bool = false) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        stopStreaming()
        voiceManager.stopSpeaking()

        if fromVoice {
            lastUserVoiceText = text
            liveAssistantTranscript = ""
        }

        let userMsg = ChatMessage(role: .user, content: text)
        appendMessage(userMsg)
        updateConversationTitleIfNeeded(from: text)

        activeStreamTask = Task { [weak self] in
            guard let self = self else { return }

            // 1. Check local voice/music/PlayBg commands first
            if let outcome = await VoiceCommandEngine.tryExecute(text: text, musicTarget: self.musicAppTarget), outcome.handled {
                let replyMsg = ChatMessage(role: .assistant, content: outcome.replyText)
                self.appendMessage(replyMsg)
                self.liveAssistantTranscript = outcome.replyText
                self.saveConversations()
                if fromVoice || self.autoSpeakReplies {
                    self.speakReply(outcome.replyText, restartVoiceAfter: false)
                }
                return
            }

            // 2. Stream from AI provider
            self.isStreaming = true
            let assistantId = UUID()
            let placeholder = ChatMessage(id: assistantId, role: .assistant, content: "")
            self.appendMessage(placeholder)

            let cfg = self.currentConfig
            let history = self.activeConversation.messages.filter { $0.id != assistantId }

            do {
                let fullReply = try await MultiProviderAiClient.shared.streamChat(
                    config: cfg,
                    history: history,
                    onChunk: { chunk in
                        Task { @MainActor [weak self] in
                            self?.appendChunk(chunk, toMessageId: assistantId)
                        }
                    }
                )
                self.isStreaming = false
                self.liveAssistantTranscript = fullReply
                self.saveConversations()

                if fromVoice || self.autoSpeakReplies {
                    let shouldContinue = fromVoice && self.continuousVoiceMode && self.isVoiceModePresented
                    self.speakReply(fullReply, restartVoiceAfter: shouldContinue)
                }
            } catch is CancellationError {
                self.isStreaming = false
                self.saveConversations()
            } catch {
                self.isStreaming = false
                self.replaceMessage(
                    id: assistantId,
                    content: error.localizedDescription,
                    isError: true
                )
                self.liveAssistantTranscript = error.localizedDescription
                self.saveConversations()
            }
        }
    }

    func regenerateLastReply() {
        guard !isStreaming,
              let idx = conversations.firstIndex(where: { $0.id == activeConversationId }) else { return }
        var msgs = conversations[idx].messages
        if msgs.last?.role == .assistant {
            msgs.removeLast()
        }
        guard let lastUser = msgs.last(where: { $0.role == .user }) else { return }
        if msgs.last?.id == lastUser.id {
            msgs.removeLast()
        }
        conversations[idx].messages = msgs
        saveConversations()
        sendMessage(lastUser.content, fromVoice: false)
    }

    // MARK: - Voice Helpers

    func startVoiceInput(fromVoiceMode: Bool) {
        let cfg = currentConfig
        voiceManager.startListening(
            language: voiceLanguage,
            preferAiMic: preferAiDirectMic,
            aiConfig: cfg
        ) { [weak self] spokenText in
            self?.sendMessage(spokenText, fromVoice: fromVoiceMode)
        }
    }

    func speakReply(_ text: String, restartVoiceAfter: Bool = false) {
        let geminiSlot = providerSlots[.gemini]
        voiceManager.speak(
            text,
            language: voiceLanguage,
            rate: ttsRate,
            pitch: ttsPitch,
            geminiApiKey: geminiSlot?.apiKey ?? "",
            geminiBaseURL: geminiSlot?.baseURL ?? AiProvider.gemini.defaultBaseURL
        ) { [weak self] in
            guard let self = self else { return }
            if restartVoiceAfter && self.isVoiceModePresented && self.continuousVoiceMode && !self.isStreaming {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    if self.isVoiceModePresented && !self.voiceManager.isListening && !self.isStreaming {
                        self.startVoiceInput(fromVoiceMode: true)
                    }
                }
            }
        }
    }

    // MARK: - Settings & Model Fetching

    func updateSlot(apiKey: String, baseURL: String, model: String) {
        providerSlots[selectedProvider] = ProviderSlot(
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        saveSettings()
    }

    func applyPersona(_ persona: AssistantPersona) {
        selectedPersona = persona
        systemPrompt = persona.systemPrompt
        saveSettings()
    }

    func fetchModelsFromApi() {
        isFetchingModels = true
        settingsStatusMessage = nil
        let cfg = currentConfig
        Task {
            do {
                let models = try await MultiProviderAiClient.shared.fetchAvailableModels(config: cfg)
                self.fetchedModels[cfg.provider] = models
                if !models.isEmpty && (cfg.model.isEmpty || AiProvider.isDeprecatedGeminiModel(cfg.model)) {
                    self.updateSlot(apiKey: cfg.apiKey, baseURL: cfg.baseURL, model: models[0])
                }
                self.settingsStatusIsError = false
                self.settingsStatusMessage = "Đã tải \(models.count) mô hình từ \(cfg.provider.displayName)."
            } catch {
                self.settingsStatusIsError = true
                self.settingsStatusMessage = error.localizedDescription
            }
            self.isFetchingModels = false
        }
    }

    func testApiConnection() {
        isTestingConnection = true
        settingsStatusMessage = nil
        let cfg = currentConfig
        Task {
            do {
                let msg = try await MultiProviderAiClient.shared.testConnection(config: cfg)
                let models = try await MultiProviderAiClient.shared.fetchAvailableModels(config: cfg)
                self.fetchedModels[cfg.provider] = models
                self.settingsStatusIsError = false
                self.settingsStatusMessage = msg
            } catch {
                self.settingsStatusIsError = true
                self.settingsStatusMessage = error.localizedDescription
            }
            self.isTestingConnection = false
        }
    }

    private func prewarmModelsIfConfigured() async {
        let cfg = currentConfig
        guard cfg.provider == .gemini, !cfg.apiKey.isEmpty else { return }
        if let models = try? await MultiProviderAiClient.shared.fetchAvailableModels(config: cfg), !models.isEmpty {
            fetchedModels[.gemini] = models
        }
    }

    // MARK: - Persistence

    func saveSettings() {
        defaults.set(selectedProvider.rawValue, forKey: "nova_provider")
        defaults.set(selectedPersona.rawValue, forKey: "nova_persona")
        defaults.set(systemPrompt, forKey: "nova_system_prompt")
        defaults.set(temperature, forKey: "nova_temperature")
        defaults.set(voiceLanguage.rawValue, forKey: "nova_voice_lang")
        defaults.set(autoSpeakReplies, forKey: "nova_auto_speak")
        defaults.set(continuousVoiceMode, forKey: "nova_continuous_voice")
        defaults.set(preferAiDirectMic, forKey: "nova_prefer_ai_mic")
        defaults.set(ttsRate, forKey: "nova_tts_rate")
        defaults.set(ttsPitch, forKey: "nova_tts_pitch")
        defaults.set(musicAppTarget.rawValue, forKey: "nova_music_target")

        for provider in AiProvider.allCases {
            if let slot = providerSlots[provider] {
                defaults.set(slot.apiKey, forKey: "nova_key_\(provider.rawValue)")
                defaults.set(slot.baseURL, forKey: "nova_url_\(provider.rawValue)")
                defaults.set(slot.model, forKey: "nova_model_\(provider.rawValue)")
            }
        }
    }

    private func loadSettings() {
        if let rawP = defaults.string(forKey: "nova_provider"), let p = AiProvider(rawValue: rawP) {
            selectedProvider = p
        }
        if let rawPersona = defaults.string(forKey: "nova_persona"), let per = AssistantPersona(rawValue: rawPersona) {
            selectedPersona = per
        }
        if let prompt = defaults.string(forKey: "nova_system_prompt"), !prompt.isEmpty {
            systemPrompt = prompt
        }
        if defaults.object(forKey: "nova_temperature") != nil {
            temperature = defaults.double(forKey: "nova_temperature")
        }
        if let rawLang = defaults.string(forKey: "nova_voice_lang"), let lang = VoiceLanguage(rawValue: rawLang) {
            voiceLanguage = lang
        }
        if defaults.object(forKey: "nova_auto_speak") != nil {
            autoSpeakReplies = defaults.bool(forKey: "nova_auto_speak")
        }
        if defaults.object(forKey: "nova_continuous_voice") != nil {
            continuousVoiceMode = defaults.bool(forKey: "nova_continuous_voice")
        }
        if defaults.object(forKey: "nova_prefer_ai_mic") != nil {
            preferAiDirectMic = defaults.bool(forKey: "nova_prefer_ai_mic")
        }
        if defaults.object(forKey: "nova_tts_rate") != nil {
            ttsRate = defaults.float(forKey: "nova_tts_rate")
        }
        if defaults.object(forKey: "nova_tts_pitch") != nil {
            ttsPitch = defaults.float(forKey: "nova_tts_pitch")
        }
        if let rawTarget = defaults.string(forKey: "nova_music_target"), let t = MusicAppTarget(rawValue: rawTarget) {
            musicAppTarget = t
        }

        for provider in AiProvider.allCases {
            let key = defaults.string(forKey: "nova_key_\(provider.rawValue)") ?? ""
            let url = defaults.string(forKey: "nova_url_\(provider.rawValue)") ?? provider.defaultBaseURL
            var model = defaults.string(forKey: "nova_model_\(provider.rawValue)") ?? provider.defaultModel
            if provider == .gemini && (model.isEmpty || AiProvider.isDeprecatedGeminiModel(model)) {
                model = AiProvider.gemini.defaultModel
            }
            providerSlots[provider] = ProviderSlot(apiKey: key, baseURL: url, model: model)
        }
    }

    private func loadConversations() {
        guard let data = try? Data(contentsOf: conversationsURL),
              let decoded = try? JSONDecoder().decode([Conversation].self, from: data),
              !decoded.isEmpty else {
            return
        }
        conversations = decoded
        activeConversationId = decoded[0].id
    }

    private func saveConversations() {
        guard let data = try? JSONEncoder().encode(conversations) else { return }
        try? data.write(to: conversationsURL, options: .atomic)
    }

    // MARK: - Private Message Mutations

    private func appendMessage(_ msg: ChatMessage) {
        guard let idx = conversations.firstIndex(where: { $0.id == activeConversationId }) else { return }
        conversations[idx].messages.append(msg)
        conversations[idx].updatedAt = Date()
    }

    private func appendChunk(_ chunk: String, toMessageId id: UUID) {
        guard let cIdx = conversations.firstIndex(where: { $0.id == activeConversationId }),
              let mIdx = conversations[cIdx].messages.firstIndex(where: { $0.id == id }) else { return }
        conversations[cIdx].messages[mIdx].content += chunk
        conversations[cIdx].updatedAt = Date()
        liveAssistantTranscript = conversations[cIdx].messages[mIdx].content
    }

    private func replaceMessage(id: UUID, content: String, isError: Bool) {
        guard let cIdx = conversations.firstIndex(where: { $0.id == activeConversationId }),
              let mIdx = conversations[cIdx].messages.firstIndex(where: { $0.id == id }) else { return }
        conversations[cIdx].messages[mIdx].content = content
        conversations[cIdx].messages[mIdx].isError = isError
        conversations[cIdx].updatedAt = Date()
    }

    private func updateConversationTitleIfNeeded(from firstPrompt: String) {
        guard let idx = conversations.firstIndex(where: { $0.id == activeConversationId }) else { return }
        if conversations[idx].title == "Cuộc trò chuyện mới" {
            let clean = firstPrompt.replacingOccurrences(of: "\n", with: " ")
            conversations[idx].title = String(clean.prefix(38))
        }
    }
}
