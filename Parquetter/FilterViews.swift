import SwiftUI

/// Strip above the table: "Add filter" button, one chip per active filter, "Clear".
struct FilterBar: View {
    @Bindable var model: ViewerModel
    @State private var showEditor = false

    var body: some View {
        HStack(spacing: 10) {
            Button {
                showEditor = true
            } label: {
                Label("Add filter", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(model.filterableColumns.isEmpty)
            .popover(isPresented: $showEditor, arrowEdge: .bottom) {
                FilterEditor(model: model, isPresented: $showEditor)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.filters) { filter in
                        FilterChip(model: model, filter: filter)
                    }
                }
            }

            if !model.filters.isEmpty {
                Button("Clear") { model.clearFilters() }
                    .buttonStyle(.borderless)
            }

            Button {
                model.fitColumns()
            } label: {
                Label("Fit columns", systemImage: "arrow.left.and.right.square")
            }
            .buttonStyle(.borderless)
            .help("Resize all columns to fit their content")
            .disabled(model.tableColumns.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

struct FilterChip: View {
    let model: ViewerModel
    let filter: ColumnFilter

    private var column: ColumnDescriptor? {
        guard let file = model.file, file.columns.indices.contains(filter.columnID) else { return nil }
        return file.columns[filter.columnID]
    }

    var body: some View {
        let kind = column?.kind ?? .text
        HStack(spacing: 5) {
            Image(systemName: kind.symbol)
            Text(filter.summary(columnName: column?.name ?? "?"))
                .lineLimit(1)
            Button {
                model.removeFilter(filter.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .help("Remove this filter")
        }
        .font(.callout)
        .foregroundStyle(kind.ink)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(kind.color.opacity(0.28), in: Capsule())
    }
}

/// Popover for building one filter. The offered conditions depend on the type of the chosen field.
struct FilterEditor: View {
    @Bindable var model: ViewerModel
    @Binding var isPresented: Bool

    @State private var columnID: Int?
    @State private var op: FilterOperator
    @State private var operand = ""
    @State private var ignoreCase = true

    init(model: ViewerModel, isPresented: Binding<Bool>) {
        self.model = model
        self._isPresented = isPresented
        let column = model.defaultFilterColumn
        self._columnID = State(initialValue: column?.id)
        self._op = State(initialValue: column?.filterDomain?.operators.first ?? .contains)
    }

    private var column: ColumnDescriptor? {
        model.filterableColumns.first { $0.id == columnID }
    }

    private var candidate: ColumnFilter {
        ColumnFilter(columnID: columnID ?? -1, op: op, operand: operand, ignoreCase: ignoreCase)
    }

    /// Why the filter can't be added yet, if it can't.
    private var problem: String? {
        guard let column else { return "Pick a field." }
        return candidate.validationError(for: column)
    }

    /// Don't scold before the user typed anything.
    private var visibleProblem: String? {
        if op.needsOperand, operand.isEmpty, op != .equals, op != .notEquals { return nil }
        return problem
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add filter").font(.headline)

            Picker("Field", selection: $columnID) {
                ForEach(model.filterableColumns) { field in
                    Label("\(field.name)  ·  \(field.shortTypeName)", systemImage: field.kind.symbol)
                        .tag(Optional(field.id))
                }
            }

            if let domain = column?.filterDomain {
                Picker("Condition", selection: $op) {
                    ForEach(domain.operators) { Text($0.title).tag($0) }
                }

                if op.needsOperand {
                    TextField("Value", text: $operand, prompt: Text(domain.placeholder(for: op)))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { add() }
                }

                if op.isTextOperator {
                    Toggle("Ignore case", isOn: $ignoreCase)
                }
            }

            Group {
                if let message = visibleProblem {
                    Text(message).foregroundStyle(Hue.rose.ink)
                } else if op == .between {
                    Text("Both ends are included. Leave one side empty for an open range, e.g. 5.. or ..9.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("NULL cells only match “is NULL”. Several filters are combined with AND.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Cancel") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add") { add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(16)
        .frame(width: 380)
        .onChange(of: columnID) {
            guard let domain = column?.filterDomain else { return }
            if !domain.operators.contains(op), let first = domain.operators.first { op = first }
            operand = ""
            ignoreCase = true
        }
    }

    private func add() {
        guard problem == nil else { return }
        model.addFilter(candidate)
        isPresented = false
    }
}
