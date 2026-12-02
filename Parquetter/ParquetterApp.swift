import AppKit
import SwiftUI

@main
struct ParquetViewerApp: App {
    @State private var model = ViewerModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .frame(minWidth: 900, minHeight: 520)
                .onOpenURL { model.open($0) }
                .onAppear {
                    // Needed when launched as a bare Swift package executable (no app bundle).
                    NSApplication.shared.setActivationPolicy(.regular)
                    NSApplication.shared.activate()
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { model.showImporter = true }
                    .keyboardShortcut("o")
            }
        }
    }
}
