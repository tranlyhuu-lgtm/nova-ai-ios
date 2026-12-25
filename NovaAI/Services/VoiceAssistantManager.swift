import Foundation
import AVFoundation
import Speech
import Combine

@MainActor
final class VoiceAssistantManager: NSObject, ObservableObject {
    @Published var isListening: Bool = false
    @Published var isTranscribing: Bool = false
    @Published var isSpeaking: Bool = false
    @Published var partialText: String = ""
    @Published var rmsLevel: Float = 0.0
    @Published var engineLabel: String = "Sẵn sàng"
    @Published var errorMessage: String?
    @Published var isUsingAiMic: Bool = false

    // Apple Speech Recognition
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioEngine = AVAudioEngine()
    private var silenceTimer: Timer?
    private var hasHeardSpeech = false
    private var lastFinalCallback: ((String) -> Void)?
    private var currentLanguage: VoiceLanguage = .vietnamese
    private var currentAiConfig: ProviderConfig?

    // Direct 16kHz PCM WAV Recorder for AI Transcription fallback
    private var audioRecorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var meterTimer: Timer?
    private var silenceDuration: TimeInterval = 0
    private var recordingStartTime: Date?

    // Online Vietnamese/English Neural MP3 TTS + AVSpeechSynthesizer fallback
    private var ttsTask: Task<Void, Never>?
    private var activeAudioPlayer: AVAudioPlayer?
    private var audioPlayerContinuation: CheckedContinuation<Void, Never>?
    private let fallbackSynthesizer = AVSpeechSynthesizer()
    private var fallbackContinuation: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        fallbackSynthesizer.delegate = self
    }

    // MARK: - Listening

    func startListening(
        language: VoiceLanguage,
        preferAiMic: Bool,
        aiConfig: ProviderConfig,
        onFinalText: @escaping (String) -> Void
    ) {
        stopSpeaking()
        stopListening()

        self.currentLanguage = language
        self.currentAiConfig = aiConfig
        self.lastFinalCallback = onFinalText
        self.errorMessage = nil
        self.partialText = ""
        self.hasHeardSpeech = false

        Task {
            let micGranted = await requestMicPermission()
            guard micGranted else {
                self.errorMessage = "Chưa có quyền Micro. Hãy vào Cài đặt iPhone -> Nova AI -> bật Micro."
                return
            }

            if preferAiMic {
                startDirectAiWavRecording()
                return
            }

            let speechGranted = await requestSpeechPermission()
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language.localeTag))
            if speechGranted, let rec = recognizer, rec.isAvailable {
                startAppleSpeechRecognition(recognizer: rec)
            } else {
                // Automatic fallback to Direct 16kHz WAV + AI
                startDirectAiWavRecording()
            }
        }
    }

    func switchToAiMicAndRecord() {
        guard let cfg = currentAiConfig, let cb = lastFinalCallback else { return }
        startListening(language: currentLanguage, preferAiMic: true, aiConfig: cfg, onFinalText: cb)
    }

    func finishAndSubmitNow() {
        if isUsingAiMic {
            finishDirectAiWavRecording(shouldTranscribe: true)
        } else {
            let text = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
            let cb = lastFinalCallback
            stopListening()
            if !text.isEmpty {
                cb?(text)
            }
        }
    }

    func stopListening() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        meterTimer?.invalidate()
        meterTimer = nil

        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil

        if let rec = audioRecorder, rec.isRecording {
            rec.stop()
        }
        audioRecorder = nil

        isListening = false
        rmsLevel = 0
    }

    private func startAppleSpeechRecognition(recognizer: SFSpeechRecognizer) {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true

            self.speechRecognizer = recognizer
            self.recognitionRequest = request
            self.isUsingAiMic = false
            self.isListening = true
            self.engineLabel = "Apple Speech (\(currentLanguage.label))"

            let inputNode = audioEngine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self, request] buffer, _ in
                request.append(buffer)
                let rms = VoiceAssistantManager.computeBufferRMS(buffer)
                Task { @MainActor [weak self] in
                    self?.rmsLevel = rms
                }
            }

            audioEngine.prepare()
            try audioEngine.start()

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self = self, self.isListening else { return }
                    if let result = result {
                        let spoken = result.bestTranscription.formattedString
                        if !spoken.isEmpty {
                            self.partialText = spoken
                            self.hasHeardSpeech = true
                            self.resetSpeechSilenceTimer()
                        }
                        if result.isFinal {
                            let finalStr = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
                            let cb = self.lastFinalCallback
                            self.stopListening()
                            if !finalStr.isEmpty {
                                cb?(finalStr)
                            }
                        }
                    }
                    if let error = error {
                        let captured = self.partialText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cb = self.lastFinalCallback
                        self.stopListening()
                        if !captured.isEmpty {
                            cb?(captured)
                        } else {
                            // Auto fallback to AI WAV mic if Apple Speech failed immediately
                            if !self.hasHeardSpeech {
                                self.startDirectAiWavRecording()
                            } else {
                                self.errorMessage = "Lỗi nhận diện giọng nói: \(error.localizedDescription)"
                            }
                        }
                    }
                }
            }

            // Safety timeout if user says nothing for 8 seconds
            silenceTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self, self.isListening else { return }
                    let captured = self.partialText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cb = self.lastFinalCallback
                    self.stopListening()
                    if !captured.isEmpty {
                        cb?(captured)
                    } else {
                        self.errorMessage = "Không nghe thấy giọng nói. Hãy nhấn Micro để thử lại."
                    }
                }
            }
        } catch {
            // Fall back to direct AI WAV recorder
            startDirectAiWavRecording()
        }
    }

    private func resetSpeechSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.7, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isListening else { return }
                let captured = self.partialText.trimmingCharacters(in: .whitespacesAndNewlines)
                let cb = self.lastFinalCallback
                self.stopListening()
                if !captured.isEmpty {
                    cb?(captured)
                }
            }
        }
    }

    // MARK: - Direct 16kHz PCM WAV Recording + AI Transcription

    private func startDirectAiWavRecording() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)

            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("nova_speech_\(UUID().uuidString).wav")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 16000.0,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]

            let recorder = try AVAudioRecorder(url: fileURL, settings: settings)
            recorder.isMeteringEnabled = true
            recorder.prepareToRecord()
            recorder.record()

            self.audioRecorder = recorder
            self.recordingURL = fileURL
            self.isUsingAiMic = true
            self.isListening = true
            self.hasHeardSpeech = false
            self.silenceDuration = 0
            self.recordingStartTime = Date()
            self.engineLabel = "Micro AI trực tiếp (16kHz WAV)"
            self.partialText = "Đang thu âm... Nói xong chờ 1.5s hoặc bấm Gửi ngay"

            meterTimer?.invalidate()
            meterTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.pollRecorderMeters()
                }
            }
        } catch {
            errorMessage = "Không thể khởi động Micro ghi âm: \(error.localizedDescription)"
            isListening = false
        }
    }

    private func pollRecorderMeters() {
        guard let recorder = audioRecorder, recorder.isRecording else { return }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0) // -160 .. 0 dB
        let normalized = max(0.0, min(1.0, (power + 50.0) / 50.0))
        rmsLevel = normalized

        if power > -34.0 {
            hasHeardSpeech = true
            silenceDuration = 0
        } else if hasHeardSpeech {
            silenceDuration += 0.1
            if silenceDuration >= 1.7 {
                finishDirectAiWavRecording(shouldTranscribe: true)
                return
            }
        }

        if let start = recordingStartTime, Date().timeIntervalSince(start) >= 25.0 {
            finishDirectAiWavRecording(shouldTranscribe: true)
        }
    }

    private func finishDirectAiWavRecording(shouldTranscribe: Bool) {
        meterTimer?.invalidate()
        meterTimer = nil
        audioRecorder?.stop()
        audioRecorder = nil
        isListening = false
        rmsLevel = 0

        guard shouldTranscribe, let fileURL = recordingURL, let cfg = currentAiConfig else {
            return
        }
        let cb = lastFinalCallback
        let lang = currentLanguage.localeTag

        isTranscribing = true
        partialText = "Đang nhận diện giọng nói bằng AI..."

        Task {
            defer {
                try? FileManager.default.removeItem(at: fileURL)
                self.isTranscribing = false
            }
            do {
                let data = try Data(contentsOf: fileURL)
                guard data.count > 2000 else {
                    self.errorMessage = "Đoạn ghi âm quá ngắn. Hãy giữ nói rõ hơn rồi thử lại."
                    self.partialText = ""
                    return
                }
                let text = try await MultiProviderAiClient.shared.transcribeAudio(
                    config: cfg,
                    wavData: data,
                    languageTag: lang
                )
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.partialText = cleaned
                if cleaned.isEmpty {
                    self.errorMessage = "AI không nghe rõ lời nói. Hãy thử nói gần Micro hơn."
                } else {
                    cb?(cleaned)
                }
            } catch {
                self.errorMessage = error.localizedDescription
                self.partialText = ""
            }
        }
    }

    // MARK: - Crystal-Clear Vietnamese / English Neural Online TTS

    func speak(
        _ rawText: String,
        language: VoiceLanguage,
        rate: Float,
        pitch: Float,
        geminiApiKey: String = "",
        geminiBaseURL: String = "https://generativelanguage.googleapis.com",
        onComplete: (() -> Void)? = nil
    ) {
        stopSpeaking()
        let cleaned = MultiProviderAiClient.cleanMarkdownForSpeech(rawText)
        guard !cleaned.isEmpty else {
            onComplete?()
            return
        }

        isSpeaking = true
        let chunks = splitIntoSpeechChunks(cleaned, maxLength: 420)
        let preferredLangCode = detectLanguageCode(text: cleaned, fallback: language)
        let isVietnamese = (preferredLangCode == "vi")
        let clampedRate = max(0.65, min(1.75, rate))

        ttsTask = Task { [weak self] in
            guard let self = self else { return }
            defer {
                Task { @MainActor [weak self] in
                    self?.isSpeaking = false
                    onComplete?()
                }
            }

            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                try session.setActive(true)
            } catch {
                // Continue anyway
            }

            for chunk in chunks {
                if Task.isCancelled { return }
                // Ưu tiên 1: Google Gemini Native Neural TTS — Giọng nữ miền Bắc Việt Nam (Hà Nội) siêu tự nhiên
                if !geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if let geminiWav = await GeminiNeuralTtsClient.shared.synthesizeWav(
                        apiKey: geminiApiKey,
                        baseURL: geminiBaseURL,
                        text: chunk,
                        isVietnamese: isVietnamese
                    ) {
                        if Task.isCancelled { return }
                        let playedGemini = await self.playMp3Data(geminiWav, rate: clampedRate)
                        if playedGemini { continue }
                    }
                }
                if Task.isCancelled { return }

                // Ưu tiên 2: Microsoft Edge Neural TTS — vi-VN-HoaiMyNeural (Giọng nữ miền Bắc chuẩn Hà Nội, miễn phí)
                if let neuralData = await EdgeNeuralTtsClient.shared.synthesize(
                    text: chunk,
                    isVietnamese: isVietnamese,
                    rate: clampedRate,
                    pitch: pitch
                ) {
                    if Task.isCancelled { return }
                    let playedNeural = await self.playMp3Data(neuralData, rate: 1.0)
                    if playedNeural { continue }
                }
                if Task.isCancelled { return }

                // Dự phòng 2: Google Translate TTS (giọng nữ miền Bắc)
                let subChunks = self.splitIntoSpeechChunks(chunk, maxLength: 170)
                for sub in subChunks {
                    if Task.isCancelled { return }
                    let playedOnline = await self.playOnlineTtsChunk(sub, langCode: preferredLangCode, rate: clampedRate)
                    if Task.isCancelled { return }
                    if !playedOnline {
                        await self.playOfflineFallbackChunk(sub, langCode: preferredLangCode, rate: clampedRate, pitch: pitch)
                    }
                }
            }
        }
    }

    private func playMp3Data(_ data: Data, rate: Float) async -> Bool {
        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.enableRate = true
            player.rate = rate
            player.prepareToPlay()
            self.activeAudioPlayer = player

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.audioPlayerContinuation = continuation
                if !player.play() {
                    self.audioPlayerContinuation = nil
                    continuation.resume()
                }
            }
            self.activeAudioPlayer = nil
            return true
        } catch {
            return false
        }
    }

    func stopSpeaking() {
        ttsTask?.cancel()
        ttsTask = nil

        activeAudioPlayer?.stop()
        activeAudioPlayer = nil
        audioPlayerContinuation?.resume()
        audioPlayerContinuation = nil

        if fallbackSynthesizer.isSpeaking {
            fallbackSynthesizer.stopSpeaking(at: .immediate)
        }
        fallbackContinuation?.resume()
        fallbackContinuation = nil

        isSpeaking = false
    }

    private func playOnlineTtsChunk(_ text: String, langCode: String, rate: Float) async -> Bool {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?+#")
        guard let encoded = text.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://translate.googleapis.com/translate_tts?ie=UTF-8&client=tw-ob&tl=\(langCode)&q=\(encoded)") else {
            return false
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://translate.google.com/", forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  data.count > 256 else {
                return false
            }

            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.enableRate = true
            player.rate = rate
            player.prepareToPlay()
            self.activeAudioPlayer = player

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.audioPlayerContinuation = continuation
                if !player.play() {
                    self.audioPlayerContinuation = nil
                    continuation.resume()
                }
            }
            self.activeAudioPlayer = nil
            return true
        } catch {
            return false
        }
    }

    private func playOfflineFallbackChunk(_ text: String, langCode: String, rate: Float, pitch: Float) async {
        let utterance = AVSpeechUtterance(string: text)
        let locale = langCode == "vi" ? "vi-VN" : "en-US"
        utterance.voice = AVSpeechSynthesisVoice(language: locale)
        // Map 1.0 user rate -> AVSpeechUtteranceDefaultSpeechRate (~0.5)
        utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * rate))
        utterance.pitchMultiplier = max(0.75, min(1.35, pitch))

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.fallbackContinuation = continuation
            self.fallbackSynthesizer.speak(utterance)
        }
    }

    private func detectLanguageCode(text: String, fallback: VoiceLanguage) -> String {
        let viChars = CharacterSet(charactersIn: "ăâđêôơưàáảãạằắẳẵặầấẩẫậèéẻẽẹềếểễệìíỉĩịòóỏõọồốổỗộờớởỡợùúủũụừứửữựỳýỷỹỵĂÂĐÊÔƠƯ")
        if text.rangeOfCharacter(from: viChars) != nil {
            return "vi"
        }
        return fallback == .english ? "en" : "vi"
    }

    private func splitIntoSpeechChunks(_ text: String, maxLength: Int) -> [String] {
        var result: [String] = []
        let paragraphs = text.components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for para in paragraphs {
            let sentences = para.replacingOccurrences(of: ". ", with: ".\n")
                .replacingOccurrences(of: "! ", with: "!\n")
                .replacingOccurrences(of: "? ", with: "?\n")
                .components(separatedBy: "\n")

            var current = ""
            for rawSentence in sentences {
                let s = rawSentence.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.isEmpty { continue }
                if current.count + s.count + 1 <= maxLength {
                    current = current.isEmpty ? s : "\(current) \(s)"
                } else {
                    if !current.isEmpty {
                        result.append(current)
                        current = ""
                    }
                    if s.count <= maxLength {
                        current = s
                    } else {
                        // Split long sentence by words
                        let words = s.split(separator: " ")
                        var part = ""
                        for w in words {
                            if part.count + w.count + 1 <= maxLength {
                                part = part.isEmpty ? String(w) : "\(part) \(w)"
                            } else {
                                if !part.isEmpty { result.append(part) }
                                part = String(w)
                            }
                        }
                        if !part.isEmpty { current = part }
                    }
                }
            }
            if !current.isEmpty {
                result.append(current)
            }
        }
        return result
    }

    // MARK: - Permissions & Helpers

    private func requestMicPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private func requestSpeechPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private nonisolated static func computeBufferRMS(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<frameLength {
            let v = channelData[i]
            sum += v * v
        }
        let rms = sqrt(sum / Float(frameLength))
        return min(1.0, rms * 10.0)
    }
}

extension VoiceAssistantManager: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.audioPlayerContinuation?.resume()
            self?.audioPlayerContinuation = nil
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            self?.audioPlayerContinuation?.resume()
            self?.audioPlayerContinuation = nil
        }
    }
}

extension VoiceAssistantManager: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.fallbackContinuation?.resume()
            self?.fallbackContinuation = nil
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.fallbackContinuation?.resume()
            self?.fallbackContinuation = nil
        }
    }
}
