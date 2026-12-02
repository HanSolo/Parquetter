import SwiftUI

struct DataTableView: View {
    @Bindable var model: ViewerModel

    var body: some View {
        if model.visibleColumns.isEmpty {
            ContentUnavailableView(
                "No fields selected", systemImage: "checkmark.square",
                description: Text("Tick fields in the sidebar to show them here."))
        } else if model.rows.isEmpty, !model.activeQuery.isEmpty, model.matchCount == 0 {
            ContentUnavailableView.search(text: model.activeQuery)
        } else {
            Table(model.rows, sortOrder: $model.sortOrder) {
                TableColumnForEach(model.visibleColumns) { column in
                    TableColumn("\(column.name): \(column.shortTypeName)", sortUsing: ColumnSort(columnIndex: column.id)) { row in
                        CellText(value: model.cell(column.id, row.id), kind: column.kind, query: model.activeQuery)
                    }
                    .width(min: 80, ideal: 170)
                    .alignment(column.isNumeric ? .numeric : .leading)
                }
            }
            .onChange(of: model.sortOrder) { model.applySort() }
        }
    }
}

struct CellText: View {
    let value: CellValue?
    let kind: FieldKind
    let query: String

    var body: some View {
        switch value {
        case .none:
            Text("…").foregroundStyle(.tertiary)
        case .some(.null):
            Text("NULL").italic().foregroundStyle(.tertiary)
        case .some(.bool(let flag)):
            Label(flag ? "true" : "false", systemImage: flag ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(flag ? Color.green : Color.red)
                .lineLimit(1)
        case .some(let v):
            Text(highlighted(v.displayString))
                .foregroundStyle(kind.valueColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(v.displayString)
        }
    }

    /// Marks the first occurrence of the search text.
    private func highlighted(_ text: String) -> AttributedString {
        var attributed = AttributedString(text)
        guard !query.isEmpty,
            let range = attributed.range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
        else { return attributed }
        attributed[range].backgroundColor = Color.yellow.opacity(0.55)
        attributed[range].foregroundColor = Color.black
        return attributed
    }
}
