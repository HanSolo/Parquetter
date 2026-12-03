import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Toolbar menu "Export": writes the rows and fields the table currently shows (after search, filters and sorting).
struct ExportMenu: View {
    let model: ViewerModel

    var body: some View {
        Menu {
            Button("Export as CSV…") { choose(.csv) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Export as Parquet…") { choose(.parquet) }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(model.visibleColumns.contains { $0.isRepeated })
            if model.visibleColumns.contains(where: { $0.isRepeated }) {
                Text("Parquet export needs list and map fields hidden")
            }
        } label: {
            Label("Export", systemImage: model.isExporting ? "hourglass" : "square.and.arrow.up")
        }
        .disabled(!model.canExport)
        .help(helpText)
    }

    private var helpText: String {
        let rows: Int = model.rows.count
        let fields: Int = model.visibleColumns.count
        return "Export \(rows.formatted()) rows and \(fields) fields as shown in the table"
    }

    private func choose(_ format: ViewerModel.ExportFormat) {
        let panel = NSSavePanel()
        panel.title = "Export as \(format.title)"
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        let base: String = (model.fileName as NSString).deletingPathExtension
        panel.nameFieldStringValue = (base.isEmpty ? "Export" : base + " (filtered)") + "." + format.fileExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.export(format, to: url)
    }
}
