import AppKit
import SwiftUI

/// Name, version and icon of the running app, read from the bundle (Xcode: target → General → Identity).
enum AppInfo {
    static var name: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String) ?? "Parquetter"
    }

    /// "Version 1.2 (34)": marketing version and build number.
    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version: String = (info?["CFBundleShortVersionString"] as? String) ?? "?"
        let build: String? = info?["CFBundleVersion"] as? String
        if let build, build != version { return "Version \(version) (\(build))" }
        return "Version \(version)"
    }

    static var icon: NSImage { NSApplication.shared.applicationIconImage }
}

/// Start screen while no file is open: app icon, name and version, and how to open a file.
struct WelcomeView: View {
    let open: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: AppInfo.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
            VStack(spacing: 3) {
                Text(AppInfo.name)
                    .font(.largeTitle.weight(.semibold))
                Text(AppInfo.versionText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Text("Drop a Parquet file here or press ⌘O.")
                .foregroundStyle(.secondary)
                .padding(.top, 6)
            Button("Open…", action: open)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
