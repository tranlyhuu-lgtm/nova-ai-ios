import SwiftUI
import UIKit

struct ChatView: View {
    @EnvironmentObject var store: AssistantStore
    @State private var inputText: String = ""
    @State private var showSettings = false
    @State private var showConversations = false
    @FocusState private var inputFocused: Bool

    private let accent = Color(red: 0.42, green: 0.45, blue: 0.98)

    private let welcomePrompts = [
        "Mở nhạc Tết 2027 remix",
        "Mở bài Nơi này có anh có lời",
        "Hôm nay là ngày mấy?",
        "Gợi ý thực đơn bữa tối nhanh gọn cho 2 người",
        "Lập kế hoạch học tiếng Anh 15 phút mỗi ngày"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                messagesArea
                if store.voiceManager.isListening || store.voiceManager.isTranscribing {
                    listeningBar
                }
                inputBar
            }
            .background(Color(red: 0.06, green: 0.06, blue: 0.09).ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showConversations = true } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("Nova AI v1.4.2").font(.headline)
                        Text("\(store.selectedProvider.displayName) • \(store.currentConfig.model)")
                            .font(.caption2)
                            .foregroundColor(accent)
                            .lineLimit(1)
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { store.isVoiceModePresented = true } label: {
                        Image(systemName: "waveform")
                    }
                    Button { store.createNewConversation() } label: {
                        Image(systemName: "plus")
                    }
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape.fill")
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showSettings) {
                SettingsView().environmentObject(store)
            }
            .sheet(isPresented: $showConversations) {
                ConversationsSheet(isPresented: $showConversations).environmentObject(store)
            }
            .fullScreenCover(isPresented: $store.isVoiceModePresented) {
                VoiceModeView().environmentObject(store)
            }
            .alert(
                "Thông báo",
                isPresented: Binding(
                    get: { store.voiceManager.errorMessage != nil && !store.isVoiceModePresented },
                    set: { if !$0 { store.voiceManager.errorMessage = nil } }
                )
            ) {
                Button("Dùng Micro AI") {
                    store.voiceManager.errorMessage = nil
                    store.preferAiDirectMic = true
                    store.saveSettings()
                    store.startVoiceInput(fromVoiceMode: false)
                }
                Button("Đóng", role: .cancel) { store.voiceManager.errorMessage = nil }
            } message: {
                Text(store.voiceManager.errorMessage ?? "")
            }
        }
    }

    // MARK: - Messages

    private var messagesArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if store.activeConversation.messages.isEmpty {
                        welcomeView
                    } else {
                        ForEach(store.activeConversation.messages) { msg in
                            MessageBubble(
                                message: msg,
                                isLast: msg.id == store.activeConversation.messages.last?.id,
                                isStreaming: store.isStreaming
                            )
                            .id(msg.id)
                        }
                    }
                    Color.clear.frame(height: 4).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: store.activeConversation.messages.last?.content) { _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onChange(of: store.activeConversation.messages.count) { _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var welcomeView: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Color(red: 0.28, green: 0.3, blue: 0.85), Color(red: 0.2, green: 0.65, blue: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 96, height: 96)
                Image(systemName: "sparkles")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundColor(.white)
            }
            .padding(.top, 40)

            Text("Xin chào! Tôi là Nova AI")
                .font(.title2.bold())
            Text("Trợ lý giọng nói & trò chuyện thông minh trên iPhone. Nói \"Mở nhạc ...\" để phát qua PlayBg Browser.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Button {
                store.isVoiceModePresented = true
            } label: {
                Label("Trò chuyện bằng giọng nói", systemImage: "mic.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(accent.opacity(0.85))
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 24)

            VStack(spacing: 10) {
                ForEach(welcomePrompts, id: \.self) { prompt in
                    Button {
                        store.sendMessage(prompt)
                    } label: {
                        Text(prompt)
                            .font(.subheadline)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.18)))
                    }
                    .foregroundColor(.primary)
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Listening Bar

    private var listeningBar: some View {
        HStack(spacing: 10) {
            if store.voiceManager.isTranscribing {
                ProgressView()
            } else {
                Image(systemName: "waveform")
                    .foregroundColor(.red)
                    .scaleEffect(1.0 + CGFloat(store.voiceManager.rmsLevel) * 0.6)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(store.voiceManager.partialText.isEmpty ? "Đang lắng nghe..." : store.voiceManager.partialText)
                    .font(.subheadline)
                    .lineLimit(2)
                Text(store.voiceManager.engineLabel)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if store.voiceManager.isListening {
                Button("Gửi") { store.voiceManager.finishAndSubmitNow() }
                    .buttonStyle(.borderedProminent)
                Button { store.voiceManager.stopListening() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                }
                .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.06))
    }

    // MARK: - Input Bar

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Button {
                if store.voiceManager.isListening {
                    store.voiceManager.finishAndSubmitNow()
                } else {
                    inputFocused = false
                    store.startVoiceInput(fromVoiceMode: false)
                }
            } label: {
                Image(systemName: store.voiceManager.isListening ? "stop.fill" : "mic.fill")
                    .font(.title3)
                    .frame(width: 46, height: 46)
                    .background(store.voiceManager.isListening ? Color.red.opacity(0.8) : Color.white.opacity(0.1))
                    .foregroundColor(.white)
                    .clipShape(Circle())
            }

            TextField("Hỏi Nova bất cứ điều gì...", text: $inputText, axis: .vertical)
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.25)))

            if store.isStreaming {
                Button { store.stopStreaming() } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 40))
                        .foregroundColor(.red)
                }
            } else if !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    let text = inputText
                    inputText = ""
                    store.sendMessage(text)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 40))
                        .foregroundColor(accent)
                }
            } else {
                Button { store.isVoiceModePresented = true } label: {
                    Image(systemName: "waveform")
                        .font(.title3)
                        .frame(width: 46, height: 46)
                        .background(accent)
                        .foregroundColor(.white)
                        .clipShape(Circle())
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(red: 0.09, green: 0.09, blue: 0.12))
    }
}

// MARK: - Message Bubble

struct MessageBubble: View {
    @EnvironmentObject var store: AssistantStore
    let message: ChatMessage
    let isLast: Bool
    let isStreaming: Bool

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 50)
                Text(message.content)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(Color(red: 0.32, green: 0.35, blue: 0.55))
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .textSelection(.enabled)
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    Circle().fill(message.isError ? Color.red.opacity(0.7) : Color(red: 0.6, green: 0.62, blue: 0.95))
                        .frame(width: 32, height: 32)
                    Image(systemName: "sparkles").font(.caption).foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Group {
                        if message.content.isEmpty && isLast && isStreaming {
                            HStack(spacing: 6) {
                                ProgressView()
                                Text("Nova đang suy nghĩ...").foregroundColor(.secondary)
                            }
                        } else {
                            Text(markdown(message.content))
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(message.isError ? Color.red.opacity(0.25) : Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 18))

                    if !(isLast && isStreaming) && !message.content.isEmpty {
                        HStack(spacing: 18) {
                            Button { store.speakReply(message.content) } label: {
                                Image(systemName: "speaker.wave.2.fill")
                            }
                            Button { UIPasteboard.general.string = message.content } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            if isLast {
                                Button { store.regenerateLastReply() } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                            }
                        }
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .padding(.leading, 6)
                    }
                }
                Spacer(minLength: 10)
            }
        }
    }

    private func markdown(_ raw: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: raw, options: opts)) ?? AttributedString(raw)
    }
}

// MARK: - Conversations Sheet

struct ConversationsSheet: View {
    @EnvironmentObject var store: AssistantStore
    @Binding var isPresented: Bool

    var body: some View {
        NavigationStack {
            List {
                Button {
                    store.createNewConversation()
                    isPresented = false
                } label: {
                    Label("Cuộc trò chuyện mới", systemImage: "plus.bubble")
                }
                Section("Lịch sử trò chuyện") {
                    ForEach(store.conversations) { conv in
                        Button {
                            store.selectConversation(conv.id)
                            isPresented = false
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(conv.title).lineLimit(1)
                                    .fontWeight(conv.id == store.activeConversationId ? .bold : .regular)
                                Text(conv.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2).foregroundColor(.secondary)
                            }
                        }
                        .foregroundColor(.primary)
                    }
                    .onDelete { idx in
                        let ids = idx.map { store.conversations[$0].id }
                        ids.forEach { store.deleteConversation($0) }
                    }
                }
            }
            .navigationTitle("Cuộc trò chuyện")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { isPresented = false }
                }
            }
        }
    }
}
