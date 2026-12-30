import SwiftUI

@main
@MainActor
struct OrbitScanApp: App {
    @State private var library = ScanLibrary()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(library)
        }
    }
}
