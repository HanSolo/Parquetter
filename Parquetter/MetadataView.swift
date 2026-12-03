import Foundation
import SwiftUI

/// File-level metadata: footer info, row groups and the key/value metadata (e.g. the Avro/Arrow schema).
struct MetadataView: View {
    let model: ViewerModel

    var body: some View {
        if let file = model.file {
            let meta = file.metadata
            Form {
                Section {
                    LabeledContent("Name", value: model.fileName)
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(file.fileSize), countStyle: .file))
                    LabeledContent("Created by", value: meta.createdBy ?? "–")
                    LabeledContent("Format version", value: String(meta.version))
                    LabeledContent("Rows", value: meta.numRows.formatted())
                    LabeledContent("Fields (leaf columns)", value: String(file.columns.count))
                    LabeledContent("Row groups", value: String(meta.rowGroups.count))
                    LabeledContent("Footer size", value: ByteCountFormatter.string(fromByteCount: Int64(meta.footerLength), countStyle: .file))
                } header: {
                    Label("File", systemImage: "doc.fill").foregroundStyle(Hue.blue.ink)
                }

                Section {
                    ForEach(Array(meta.rowGroups.enumerated()), id: \.offset) { index, group in
                        LabeledContent(
                            "Row group \(index)",
                            value: "\(group.numRows.formatted()) rows · \(ByteCountFormatter.string(fromByteCount: Int64(group.totalByteSize), countStyle: .file)) uncompressed"
                        )
                    }
                } header: {
                    Label("Row groups", systemImage: "square.stack.3d.up.fill").foregroundStyle(Hue.orange.ink)
                }

                Section {
                    if meta.keyValues.isEmpty {
                        Text("None").foregroundStyle(.secondary)
                    }
                    ForEach(meta.keyValues) { kv in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(kv.key).font(.headline).foregroundStyle(Hue.indigo.ink)
                            Text(Self.prettyPrinted(kv.value ?? ""))
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Label("Key/value metadata", systemImage: "tag.fill").foregroundStyle(Hue.purple.ink)
                }
            }
            .formStyle(.grouped)
        }
    }

    /// Pretty-prints JSON values (such as `parquet.avro.schema`); returns other text unchanged.
    private static func prettyPrinted(_ text: String) -> String {
        guard text.first == "{" || text.first == "[",
            let data = text.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data),
            let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
            let result = String(data: pretty, encoding: .utf8)
        else { return text }
        return result
    }
}
