import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AssistantStore
    @Environment(\.dismiss) private var dismiss

    @State private var apiKey: String = ""
    @State private var baseURL: String = ""
    @State private var model: String = ""
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Nhà cung cấp AI") {
                    Picker("Nhà cung cấp", selection: Binding(
                        get: { store.selectedProvider },
                        set: { newValue in
                            saveSlot()
                            store.selectedProvider = newValue
                            store.saveSettings()
                            loadSlot()
                        }
                    )) {
                        ForEach(AiProvider.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }

                    SecureField(store.selectedProvider.apiKeyHint, text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Base URL", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.footnote)
                }

                Section {
                    HStack {
                        TextField("Mô hình", text: $model)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button {
                            saveSlot()
                            store.fetchModelsFromApi()
                        } label: {
                            if store.isFetchingModels {
                                ProgressView()
                            } else {
                                Label("Tải từ API", systemImage: "arrow.down.circle")
                                    .font(.footnote)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.availableModelsForSelectedProvider, id: \.self) { m in
                                Button {
                                    model = m
                                    saveSlot()
                                } label: {
                                    Text(m)
                                        .font(.caption)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(m == model ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.08))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Button {
                        saveSlot()
                        store.testApiConnection()
                    } label: {
                        HStack {
                            if store.isTestingConnection { ProgressView() }
                            Text("Lưu & Kiểm tra kết nối")
                        }
                    }
                    if let msg = store.settingsStatusMessage {
                        Text(msg)
                            .font(.footnote)
                            .foregroundColor(store.settingsStatusIsError ? .red : .green)
                    }
                } header: {
                    Text("Mô hình")
                } footer: {
                    Text("Gemini 2.0/2.5 đã ngừng hỗ trợ. Mặc định dùng gemini-3.5-flash-lite (nhanh nhất), tự chuyển mô hình khác khi máy chủ quá tải.")
                }

                Section("Giọng nói") {
                    Picker("Ngôn ngữ", selection: $store.voiceLanguage) {
                        ForEach(VoiceLanguage.allCases) { l in
                            Text(l.label).tag(l)
                        }
                    }
                    Toggle("Tự đọc câu trả lời", isOn: $store.autoSpeakReplies)
                    Toggle("Hội thoại liên tục", isOn: $store.continuousVoiceMode)
                    Toggle("Ưu tiên Micro AI trực tiếp (Gemini/OpenAI)", isOn: $store.preferAiDirectMic)
                    VStack(alignment: .leading) {
                        Text("Tốc độ đọc: \(String(format: "%.2f", store.ttsRate))x").font(.footnote)
                        Slider(value: $store.ttsRate, in: 0.7...1.6, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("Cao độ giọng (giọng dự phòng): \(String(format: "%.2f", store.ttsPitch))").font(.footnote)
                        Slider(value: $store.ttsPitch, in: 0.8...1.3, step: 0.05)
                    }
                    Button("Nghe thử giọng đọc") {
                        store.speakReply(store.voiceLanguage == .vietnamese
                                         ? "Xin chào, tôi là Nova, trợ lý giọng nói tiếng Việt của bạn."
                                         : "Hello, I am Nova, your voice assistant.")
                    }
                }

                Section {
                    Picker("Ứng dụng mặc định", selection: $store.musicAppTarget) {
                        ForEach(MusicAppTarget.allCases) { t in
                            Text(t.label).tag(t)
                        }
                    }
                } header: {
                    Text("Ứng dụng phát nhạc & video mặc định")
                } footer: {
                    Text("Nói \"Mở nhạc ...\", \"Mở bài ... có lời\" hoặc \"Hát karaoke bài ...\". PlayBg Browser sẽ mở thẳng video và phát nền khi tắt màn hình.")
                }

                Section("Tính cách trợ lý") {
                    Picker("Mẫu", selection: Binding(
                        get: { store.selectedPersona },
                        set: { store.applyPersona($0) }
                    )) {
                        ForEach(AssistantPersona.allCases) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    TextEditor(text: $store.systemPrompt)
                        .frame(minHeight: 90)
                        .font(.footnote)
                    VStack(alignment: .leading) {
                        Text("Độ sáng tạo (Temperature): \(String(format: "%.1f", store.temperature))").font(.footnote)
                        Slider(value: $store.temperature, in: 0...1.5, step: 0.1)
                    }
                }

                Section {
                    Button("Xóa toàn bộ lịch sử trò chuyện", role: .destructive) {
                        showClearConfirm = true
                    }
                } footer: {
                    Text("Nova AI Assistant v1.4.3 (build 2) • iOS • Giọng nữ miền Bắc (Hoài My Neural)")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        saveSlot()
                        store.saveSettings()
                        dismiss()
                    }
                }
            }
            .confirmationDialog("Xóa toàn bộ lịch sử?", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Xóa", role: .destructive) { store.clearAllConversations() }
            }
            .onAppear { loadSlot() }
            .onDisappear {
                saveSlot()
                store.saveSettings()
            }
            .onChange(of: store.currentSlot.model) { newModel in
                if !newModel.isEmpty { model = newModel }
            }
        }
    }

    private func loadSlot() {
        let slot = store.currentSlot
        apiKey = slot.apiKey
        baseURL = slot.baseURL.isEmpty ? store.selectedProvider.defaultBaseURL : slot.baseURL
        model = slot.model.isEmpty ? store.selectedProvider.defaultModel : slot.model
    }

    private func saveSlot() {
        store.updateSlot(apiKey: apiKey, baseURL: baseURL, model: model)
    }
}
