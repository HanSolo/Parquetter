import SwiftUI

struct DataTableView: View {
    @Bindable var model: ViewerModel

    var body: some View {
        VStack(spacing: 0) {
            FilterBar(model: model)
            Divider()
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.visibleColumns.isEmpty {
            ContentUnavailableView(
                "No fields selected", systemImage: "checkmark.square",
                description: Text("Tick fields in the sidebar to show them here."))
        } else if model.isLoading {
            // A file is being opened: the window already shows a spinner. Building the table only after all
            // fields are loaded keeps the first column from taking the whole width.
            Color.clear
        } else if model.tableColumns.isEmpty {
            ProgressView("Loading fields…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.rows.isEmpty, model.matchCount == 0 {
            if model.activeQuery.isEmpty {
                ContentUnavailableView {
                    Label("No matching rows", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No row passes all \(model.filters.count) filter(s).")
                } actions: {
                    Button("Clear filters") { model.clearFilters() }
                }
            } else {
                ContentUnavailableView.search(text: model.activeQuery)
            }
        } else {
            table
        }
    }

    // The table is split into small pieces with explicit types. As one nested expression
    // (Table > TableColumnForEach > TableColumn with a label closure) the compiler has to infer four generic
    // parameters through several closures and gives up ("unable to type-check this expression in reasonable time").

    private var table: some View {
        let rows: [DataRow] = model.rows
        let columns: [ColumnDescriptor] = model.tableColumns
        return Table(of: DataRow.self, sortOrder: $model.sortOrder) {
            TableColumnForEach(columns) { (column: ColumnDescriptor) in
                tableColumn(for: column)
            }
        } rows: {
            ForEach(rows) { (row: DataRow) in
                TableRow(row)
            }
        }
        .id(model.fitGeneration)
        .onChange(of: model.sortOrder) { model.applySort() }
    }

    private func tableColumn(for column: ColumnDescriptor) -> some TableColumnContent<DataRow, ColumnSort> {
        let sort: ColumnSort = ColumnSort(columnIndex: column.id)
        let idealWidth: CGFloat = model.columnWidths[column.id] ?? 170
        // Headers always centered: SwiftUI aligns a column's header and cells the same way, so the column is
        // centered and DataCell moves its content back to the leading (text) or trailing (numbers) edge.
        let alignment: TableColumnAlignment = .center
        let title: Text = ColumnHeaderLabel.title(for: column)
        return TableColumn(title, sortUsing: sort) { (row: DataRow) -> DataCell in
            DataCell(model: model, column: column, rowID: row.id)
        }
        .width(min: 60, ideal: idealWidth)
        .alignment(alignment)
    }
}

/// One table cell with its context menu ("Show only rows with this value" / "Hide rows with this value").
struct DataCell: View {
    let model: ViewerModel
    let column: ColumnDescriptor
    let rowID: Int

    var body: some View {
        let value: CellValue? = model.cell(column.id, rowID)
        let edge: Alignment = column.isNumeric ? .trailing : .leading
        CellText(value: value, kind: column.kind, query: model.activeQuery)
            .frame(maxWidth: .infinity, alignment: edge)
            .contentShape(Rectangle())
            .contextMenu { menu(for: value) }
    }

    @ViewBuilder
    private func menu(for value: CellValue?) -> some View {
        if let value {
            if let filter: ColumnFilter = ColumnFilter.equality(column: column, value: value, negated: false) {
                Button("Show only rows with this value", systemImage: "line.3.horizontal.decrease.circle") {
                    model.addFilter(filter)
                }
            }
            if let filter: ColumnFilter = ColumnFilter.equality(column: column, value: value, negated: true) {
                Button("Hide rows with this value", systemImage: "minus.circle") {
                    model.addFilter(filter)
                }
            }
        }
    }
}

/// Column header: the field name, and below it the type in brackets in a smaller, lighter font.
///
/// `TableColumn` only accepts a custom label view when it is not sortable; a sortable column takes a `Text`.
/// So the header is a single `Text` built from two styled parts with a line break between them.
enum ColumnHeaderLabel {
    static func title(for column: ColumnDescriptor) -> Text {
        let type: Text = Text(column.typeLabel)
            .font(.system(size: ColumnSizer.typeFontSize, weight: .light))
            .foregroundStyle(.secondary)
        return Text("\(column.name)\n\(type)")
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
                .foregroundStyle(flag ? Hue.green.ink : Hue.rose.ink)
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
        attributed[range].backgroundColor = Highlight.background
        attributed[range].foregroundColor = Color.primary
        return attributed
    }
}
