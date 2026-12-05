import SwiftUI

@main
struct CiderApp: App {
    @StateObject private var store = ProjectStore()

    var body: some Scene {
        WindowGroup {
            ProjectListView()
                .environmentObject(store)
                .tint(.orange)
        }
    }
}
