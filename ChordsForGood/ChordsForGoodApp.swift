import SwiftUI
import FirebaseCore

@main
struct ChordsForGoodApp: App {
    init() {
        FirebaseApp.configure()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
