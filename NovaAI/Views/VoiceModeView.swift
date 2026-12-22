import SwiftUI

struct VoiceModeView: View {
    @EnvironmentObject var store: AssistantStore
    @State private var pulse = false

    private var vm: VoiceAssistantManager { store.voiceManager }

    private var statusText: String {
        if vm.isTranscribing { return "Đang nhận diện bằng AI..." }
        if vm.isListening { return "Đang lắng nghe (\(store.voiceLanguage.label))..." }
        if store.isStreaming { return "Nova đang trả lời..." }
        if vm.isSpeaking { return "Nova đang nói..." }
        return "Nhấn micro để nói"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 22) {
                HStack {
                    Text("Chế độ Giọng nói • \(store.selectedProvider.displayName)")
                        .font(.footnote)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.1))
                        .clipShape(Capsule())
                    Spacer()
                    Button {
                        vm.stopListening()
                        vm.stopSpeaking()
                        store.isVoiceModePresented = false
                    } label: {
                        Image(systemName: "xmark").font(.title2)
                    }
                    .foregroundColor(.white)
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)

                Spacer(minLength: 10)

                orb

                VStack(spacing: 4) {
                    Text(statusText).font(.title3.weight(.semibold))
                        .foregroundColor(Color(red: 0.75, green: 0.78, blue: 1.0))
                    Text("Bộ nhận diện: \(vm.engineLabel)")
                        .font(.caption).foregroundColor(.secondary)
                }

                if let err = vm.errorMessage {
                    Text(err)
                        .font(.footnote)
                        .foregroundColor(.white)
                        .padding(10)
                        .frame(maxWidth: .infinity)
                        .background(Color.red.opacity(0.35))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 20)
                        .onTapGesture { vm.errorMessage = nil }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if vm.isListening && !vm.partialText.isEmpty {
                            transcriptCard(title: "Bạn", text: vm.partialText, color: Color(red: 0.3, green: 0.33, blue: 0.55))
                        } else if !store.lastUserVoiceText.isEmpty {
                            transcriptCard(title: "Bạn", text: store.lastUserVoiceText, color: Color(red: 0.3, green: 0.33, blue: 0.55))
                        }
                        if !store.liveAssistantTranscript.isEmpty {
                            transcriptCard(title: "Nova", text: store.liveAssistantTranscript, color: Color.white.opacity(0.08))
                        }
                        if store.lastUserVoiceText.isEmpty && !vm.isListening {
                            Text("Ví dụ: \"Mở nhạc Tết remix\", \"Mở bài Hãy trao cho anh có lời\", \"Hát karaoke bài Em gái mưa\", \"Hôm nay là thứ mấy?\"")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .frame(maxHeight: 230)

                Spacer(minLength: 0)

                HStack(spacing: 12) {
                    Button {
                        store.continuousVoiceMode.toggle()
                        store.saveSettings()
                    } label: {
                        Label("Liên tục: \(store.continuousVoiceMode ? "BẬT" : "TẮT")", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline)
                            .padding(.horizontal, 14).padding(.vertical, 12)
                            .background(Color.white.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Button {
                        if vm.isListening {
                            vm.finishAndSubmitNow()
                        } else {
                            vm.stopSpeaking()
                            vm.switchToAiMicAndRecordOrStart(store: store)
                        }
                    } label: {
                        Label(vm.isListening ? "Gửi ngay" : "Micro AI trực tiếp", systemImage: vm.isListening ? "paperplane.fill" : "person.wave.2.fill")
                            .font(.subheadline)
                            .padding(.horizontal, 14).padding(.vertical, 12)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.35)))
                    }
                }
                .foregroundColor(.white)

                Button {
                    if vm.isListening {
                        vm.finishAndSubmitNow()
                    } else if vm.isSpeaking || store.isStreaming {
                        vm.stopSpeaking()
                        store.stopStreaming()
                    } else {
                        store.startVoiceInput(fromVoiceMode: true)
                    }
                } label: {
                    Image(systemName: (vm.isListening || vm.isSpeaking || store.isStreaming) ? "stop.fill" : "mic.fill")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 88, height: 88)
                        .background((vm.isListening || vm.isSpeaking || store.isStreaming) ? Color.red.opacity(0.75) : Color(red: 0.42, green: 0.45, blue: 0.98))
                        .clipShape(Circle())
                }
                .padding(.bottom, 24)
            }
        }
        .foregroundColor(.white)
        .onAppear {
            pulse = true
            if !vm.isListening && !store.isStreaming {
                store.startVoiceInput(fromVoiceMode: true)
            }
        }
        .onDisappear {
            vm.stopListening()
        }
    }

    private var orb: some View {
        let level = CGFloat(vm.rmsLevel)
        let active = vm.isListening || vm.isSpeaking || store.isStreaming || vm.isTranscribing
        return ZStack {
            Circle()
                .fill(Color(red: 0.35, green: 0.45, blue: 1.0).opacity(0.25))
                .frame(width: 230, height: 230)
                .scaleEffect(active ? (pulse ? 1.12 : 0.95) + level * 0.3 : 0.9)
                .blur(radius: 18)
                .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: pulse)
            Circle()
                .fill(LinearGradient(colors: [Color(red: 0.3, green: 0.65, blue: 0.95), Color(red: 0.32, green: 0.3, blue: 0.88)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 170, height: 170)
                .scaleEffect(1.0 + level * 0.25)
                .animation(.easeOut(duration: 0.12), value: level)
            Image(systemName: vm.isSpeaking ? "speaker.wave.3.fill" : "waveform")
                .font(.system(size: 54, weight: .semibold))
                .foregroundColor(.white)
        }
        .frame(height: 240)
    }

    private func transcriptCard(title: String, text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.bold()).foregroundColor(.secondary)
            Text(text).font(.body)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

extension VoiceAssistantManager {
    func switchToAiMicAndRecordOrStart(store: AssistantStore) {
        let cfg = store.currentConfig
        startListening(language: store.voiceLanguage, preferAiMic: true, aiConfig: cfg) { [weak store] text in
            store?.sendMessage(text, fromVoice: true)
        }
    }
}
