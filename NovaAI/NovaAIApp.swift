import SwiftUI

@main
struct NovaAIApp: App {
    @StateObject private var store = AssistantStore()

    var body: some Scene {
        WindowGroup {
            ChatView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}
