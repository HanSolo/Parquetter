import SwiftUI

/// Field names, types and per-field statistics (aggregated over all row groups).
struct SchemaView: View {
    let model: ViewerModel

    var body: some View {
        let summaries = model.filteredSummaries
        if summaries.isEmpty, !model.activeQuery.isEmpty {
            ContentUnavailableView.search(text: model.activeQuery)
        } else {
            table(summaries)
        }
    }

    private func table(_ summaries: [ColumnSummary]) -> some View {
        Table(summaries) {
            TableColumn("Field") { s in
                Label {
                    Text(s.column.name).fontWeight(.medium)
                } icon: {
                    Image(systemName: s.column.kind.symbol).foregroundStyle(s.column.kind.color)
                }
            }
            .width(min: 140, ideal: 220)
            TableColumn("Physical type") { s in
                Text(s.column.physicalType.displayName).foregroundStyle(s.column.kind.color)
            }
            .width(min: 90, ideal: 130)
            TableColumn("Logical type") { s in
                Text(s.column.logicalType.displayName ?? "–")
                    .foregroundStyle(s.column.logicalType.displayName == nil ? Color.secondary : s.column.kind.color)
            }
            .width(min: 90, ideal: 160)
            TableColumn("Repetition") { s in
                Text(s.column.repetition.displayName)
                    .foregroundStyle(s.column.isOptional ? Color.primary : Color.secondary)
            }
            .width(min: 80, ideal: 100)
            TableColumn("Compression") { s in
                HStack(spacing: 4) {
                    ForEach(s.codecs, id: \.self) { codec in
                        Text(codec.displayName).foregroundStyle(codec.color)
                    }
                }
            }
            .width(min: 90, ideal: 110)
            TableColumn("Encodings") { s in
                Text(s.encodings.map(\.displayName).joined(separator: ", "))
                    .foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 240)
            TableColumn("Min") { s in StatText(value: s.minValue, color: s.column.kind.valueColor) }
                .width(min: 80, ideal: 180)
            TableColumn("Max") { s in StatText(value: s.maxValue, color: s.column.kind.valueColor) }
                .width(min: 80, ideal: 180)
            TableColumn("Nulls") { s in
                Text(s.nullCount.map { $0.formatted() } ?? "–")
                    .monospacedDigit()
                    .foregroundStyle((s.nullCount ?? 0) > 0 ? Color.orange : Color.secondary)
            }
            .width(min: 60, ideal: 80)
            TableColumn("Size") { s in
                Text(Int64(s.compressedSize), format: .byteCount(style: .file))
                    .help("Compressed. Uncompressed: \(ByteCountFormatter.string(fromByteCount: Int64(s.uncompressedSize), countStyle: .file))")
            }
            .width(min: 70, ideal: 90)
        }
    }
}

private struct StatText: View {
    let value: CellValue?
    let color: Color

    var body: some View {
        Text(value?.displayString ?? "–")
            .foregroundStyle(value == nil ? Color.secondary : color)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(value?.displayString ?? "")
    }
}
