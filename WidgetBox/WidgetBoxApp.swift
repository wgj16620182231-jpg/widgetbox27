import SwiftUI

@main
struct WidgetBoxApp: App {
    @StateObject private var state = AppState()
    @StateObject private var catalog = AppCatalog()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .environmentObject(catalog)
        }
    }
}
