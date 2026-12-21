import SwiftUI

@main
struct SpinDeckApp: App {
    @StateObject private var engine = DJEngine()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
        }
    }
}
