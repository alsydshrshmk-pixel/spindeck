import SwiftUI

@main
struct SpinDeckApp: App {
    @StateObject private var engine = DJEngine()

    init() {
        // Prevent AsyncImage cover downloads from bloating disk cache
        URLCache.shared = URLCache(
            memoryCapacity: 16 * 1024 * 1024,
            diskCapacity: 24 * 1024 * 1024
        )
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
        }
    }
}
