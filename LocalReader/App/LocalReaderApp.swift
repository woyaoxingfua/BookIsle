import SwiftUI

@main
struct LocalReaderApp: App {
    @UIApplicationDelegateAdaptor(LocalReaderAppDelegate.self) private var appDelegate
    @StateObject private var environment = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(environment)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-uiTestSeed") {
                        await environment.seedDemoLibraryIfNeeded()
                    }
                    #endif
                }
        }
    }
}
