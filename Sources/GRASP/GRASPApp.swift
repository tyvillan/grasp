import SwiftUI
import GRASPCore

@main
struct GRASPApp: App {
    @State private var store: AppStore?

    /// Skips the profile picker straight to the first existing profile --
    /// only when `GRASP_SKIP_PICKER=1` is explicitly set in the
    /// environment. Exists for screenshotting/QA where clicking through
    /// the picker isn't possible; off unless that variable is set, so it
    /// never affects a normal launch.
    private func autoSelectedProfile() -> Profile? {
        guard ProcessInfo.processInfo.environment["GRASP_SKIP_PICKER"] == "1" else { return nil }
        let support = (try? GRASPDatabase.supportDirectory()) ?? FileManager.default.temporaryDirectory
        return (try? ProfileStore.loadOrMigrate(supportDirectory: support))?.first
    }

    init() {
        _ = GRASPFonts.available
        StubHooks.installCloudStub()
        #if DEBUG && os(macOS)
        ChartSnapshots.renderIfAsked()
        #endif
    }

    var body: some Scene {
        // A stable id, so the saved window size survives changes to the view
        // tree (the autosave name is otherwise derived from its type).
        WindowGroup(id: "main") {
            Group {
                if let store {
                    ContentView()
                        .environment(store)
                        .defaultAppStorage(store.preferences)
                        .environment(\.switchProfile) { self.store = nil }
                        .frame(minWidth: 800, minHeight: 500)
                        .font(.graspBody)
                } else {
                    ProfilePickerView { profile in
                        store = AppStore(profile: profile)
                    }
                    .task {
                        if let profile = autoSelectedProfile() { store = AppStore(profile: profile) }
                    }
                }
            }
            // grasp:// links -- an emailed sign-in link or confirmation, or a
            // widget tap -- land in the window that's already open instead
            // of a new one.
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onOpenURL { url in
                if let link = WidgetLink(url: url) {
                    WidgetRouter.shared.pending = link
                } else {
                    Task { await AccountService.shared.handle(url: url) }
                }
            }
        }
        // The title bar is hidden: GRASP draws its own 60pt top bar (the
        // wordmark, the acronym, the global actions) across the window.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)

        .commands {
            // Help > GRASP tutorial replaces the empty system Help item.
            CommandGroup(replacing: .help) {
                Button("GRASP tutorial") {
                    if let store { TutorialLauncher.replay(store.tutorial) }
                }
                .disabled(store == nil)
                Button("Send feedback") { FeedbackLauncher.open() }
                    .disabled(store == nil)
            }
        }

        Settings {
            if let store {
                SettingsView()
                    .environment(store)
                    .defaultAppStorage(store.preferences)
                    .environment(\.switchProfile) { self.store = nil }
            }
        }
    }
}
