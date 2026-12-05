import SwiftUI

@main
struct CiderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = ProjectStore()
    @StateObject private var router = AppRouter.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Runs before the @StateObject store is created, so it loads the demo projects.
        if UITestSupport.isActive { UITestSupport.prepare(store: ProjectStore()) }
    }

    var body: some Scene {
        WindowGroup {
            ProjectListView()
                .environmentObject(store)
                .environmentObject(router)
                .tint(.orange)
                .onOpenURL { router.handle(url: $0, store: store) }
                .onReceive(NotificationCenter.default.publisher(for: .ciderQuickAction)) { _ in openPendingQuickAction() }
                .onAppear { openPendingQuickAction() }
                .onReceive(store.$projects) { SpotlightIndexer.update($0) }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    MLXProvider.releaseMemory()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { MLXProvider.releaseMemory() }
        }
    }

    private func openPendingQuickAction() {
        guard let name = QuickActions.pending else { return }
        QuickActions.pending = nil
        _ = router.open(named: name, in: store, run: true)
    }
}
