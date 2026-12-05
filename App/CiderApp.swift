import SwiftUI

@main
struct CiderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = ProjectStore()
    @StateObject private var router = AppRouter.shared

    var body: some Scene {
        WindowGroup {
            ProjectListView()
                .environmentObject(store)
                .environmentObject(router)
                .tint(.orange)
                .onOpenURL { router.handle(url: $0, store: store) }
                .onReceive(NotificationCenter.default.publisher(for: .ciderQuickAction)) { _ in openPendingQuickAction() }
                .onAppear { openPendingQuickAction() }
        }
    }

    private func openPendingQuickAction() {
        guard let name = QuickActions.pending else { return }
        QuickActions.pending = nil
        _ = router.open(named: name, in: store, run: true)
    }
}
