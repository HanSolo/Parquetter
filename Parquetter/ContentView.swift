import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var model: ViewerModel

    var body: some View {
        NavigationSplitView {
            FieldListView(model: model)
                .navigationSplitViewColumnWidth(min: 230, ideal: 290, max: 420)
        } detail: {
            detail
                .searchable(
                    text: $model.searchText,
                    prompt: model.tab == .schema ? "Filter fields" : "Search visible fields"
                )
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Picker("View", selection: $model.tab) {
                            ForEach(ViewerModel.Tab.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .disabled(model.file == nil)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Open", systemImage: "folder") { model.showImporter = true }
                    }
                }
        }
        .tint(.indigo)
        .onChange(of: model.searchText) { model.scheduleSearch() }
        .navigationTitle(model.fileName.isEmpty ? "Parquet Viewer" : model.fileName)
        .navigationSubtitle(subtitle)
        .fileImporter(isPresented: $model.showImporter, allowedContentTypes: [.parquet, .data]) { result in
            switch result {
            case .success(let url): model.open(url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        }
        .overlay { if model.isLoading { ProgressView().controlSize(.large) } }
        .alert(
            "Couldn't read the file",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var subtitle: String {
        guard let file = model.file else { return "" }
        let rows = model.matchCount.map { "\($0.formatted()) of \(file.metadata.numRows.formatted()) rows" }
            ?? "\(file.metadata.numRows.formatted()) rows"
        return "\(rows) · \(file.columns.count) fields · \(file.metadata.rowGroups.count) row group(s)"
    }

    @ViewBuilder
    private var detail: some View {
        if model.file == nil {
            ContentUnavailableView {
                Label("No file open", systemImage: "tablecells")
            } description: {
                Text("Drop a Parquet file here or press ⌘O.")
            } actions: {
                Button("Open…") { model.showImporter = true }
            }
        } else {
            switch model.tab {
            case .data: DataTableView(model: model)
            case .schema: SchemaView(model: model)
            case .metadata: MetadataView(model: model)
            }
        }
    }
}


struct FieldListView: View {
    @Bindable var model: ViewerModel

    var body: some View {
        if let file = model.file {
            List(file.columns) { column in
                Toggle(isOn: model.binding(for: column.id)) {
                    HStack(spacing: 8) {
                        Image(systemName: column.kind.symbol)
                            .foregroundStyle(column.kind.color)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(column.name)
                            Text(
                                column.isReadable
                                    ? column.typeDescription + (column.isOptional ? ", optional" : "")
                                    : "\(column.typeDescription) — repeated, not shown yet"
                            )
                            .font(.caption)
                            .foregroundStyle(column.kind.color.opacity(0.9))
                        }
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(!column.isReadable)
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Button("All") { model.selectAll() }
                    Button("None") { model.selectNone() }
                    Spacer()
                    Text("\(model.selectedColumnIDs.count) of \(file.columns.count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(10)
                .background(.bar)
            }
        } else {
            ContentUnavailableView("Fields", systemImage: "list.bullet", description: Text("Open a file to see its fields."))
        }
    }
}
