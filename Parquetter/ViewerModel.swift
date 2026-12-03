import Observation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Resolves to a dynamic type when no app has registered `.parquet`, which is fine for open panels.
    static let parquet = UTType(filenameExtension: "parquet") ?? .data
}

/// One table row. `id` is the row index in the file, so sorting only permutes indices.
struct DataRow: Identifiable, Hashable, Sendable {
    let id: Int
}

/// Sort descriptor for a dynamic column. The actual sorting happens in `ViewerModel`
/// (on index permutations), `compare` only exists to satisfy `SortComparator`.
struct ColumnSort: SortComparator, Hashable, Sendable {
    var columnIndex: Int
    var order: SortOrder = .forward

    func compare(_ lhs: DataRow, _ rhs: DataRow) -> ComparisonResult { .orderedSame }
}

@MainActor
@Observable
final class ViewerModel {
    enum Tab: String, CaseIterable, Identifiable {
        case data, schema, metadata
        var id: String { rawValue }
        var title: String {
            switch self {
            case .data: "Data"
            case .schema: "Schema"
            case .metadata: "Metadata"
            }
        }
    }

    var file: ParquetFile?
    var fileName = ""
    var tab: Tab = .data
    var selectedColumnIDs: Set<Int> = []
    var sortOrder: [ColumnSort] = []
    var searchText = ""
    /// Value filters, combined with AND. They also apply to fields that are not shown.
    private(set) var filters: [ColumnFilter] = []
    var rows: [DataRow] = []
    var summaries: [ColumnSummary] = []
    var errorMessage: String?
    var isLoading = false
    /// True while an export is being written.
    private(set) var isExporting = false
    var showImporter = false
    private(set) var columnData: [Int: [CellValue]] = [:]
    /// Width that fits each loaded field's header and content, see `ColumnSizer`.
    private(set) var columnWidths: [Int: CGFloat] = [:]
    /// Changing this rebuilds the table, which applies `columnWidths` again (the "Fit columns" button).
    private(set) var fitGeneration = 0
    /// Number of rows matching the current search and filters, or nil when neither is active.
    private(set) var matchCount: Int?

    @ObservationIgnored private var scopedURL: URL?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var sortTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var filterTask: Task<Void, Never>?
    /// Row indices in display order (sorted, but not yet filtered).
    @ObservationIgnored private var sortedOrder: [Int] = []
    /// `matchMask[row]` is true when the row matches the search; nil when no search is active.
    @ObservationIgnored private var matchMask: [Bool]?
    /// `filterMask[row]` is true when the row passes all filters; nil when no filter is active.
    @ObservationIgnored private var filterMask: [Bool]?

    var visibleColumns: [ColumnDescriptor] {
        file?.columns.filter { selectedColumnIDs.contains($0.id) } ?? []
    }

    /// Fields a filter can be applied to (everything except repeated LIST/MAP fields).
    var filterableColumns: [ColumnDescriptor] {
        file?.columns.filter { $0.filterDomain != nil } ?? []
    }

    /// Pre-selected field in the "Add filter" popover: the first shown field, else the first filterable one.
    var defaultFilterColumn: ColumnDescriptor? {
        let all = filterableColumns
        return all.first { selectedColumnIDs.contains($0.id) } ?? all.first
    }

    /// Shown fields whose data and width are ready. A field appears in the table only then, so it starts at the right width.
    var tableColumns: [ColumnDescriptor] {
        visibleColumns.filter { columnData[$0.id] != nil && columnWidths[$0.id] != nil }
    }

    var activeQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Schema rows, filtered by the search text (field names only).
    var filteredSummaries: [ColumnSummary] {
        let query = activeQuery
        guard !query.isEmpty else { return summaries }
        return summaries.filter { $0.column.name.localizedStandardContains(query) }
    }

    // MARK: Opening

    func open(_ url: URL) {
        generation += 1
        let gen = generation
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = url.startAccessingSecurityScopedResource() ? url : nil
        isLoading = true

        Task { [self] in
            do {
                let parsed = try await Task.detached(priority: .userInitiated) { try ParquetFile(url: url) }.value
                guard gen == generation else { return }
                file = parsed
                fileName = url.lastPathComponent
                columnData = [:]
                columnWidths = [:]
                sortOrder = []
                searchText = ""
                filters = []
                filterTask?.cancel()
                sortedOrder = []
                matchMask = nil
                filterMask = nil
                matchCount = nil
                rows = []
                summaries = parsed.columnSummaries()
                selectedColumnIDs = Set(parsed.columns.filter(\.isReadable).map(\.id))
                await loadMissingColumns(gen)
                // The table stays hidden while the fields load (see DataTableView). Fitting once all of them are
                // ready means it is first built with every column at its content width, instead of the first
                // column stretching over the whole view.
                if gen == generation { fitColumns() }
            } catch {
                if gen == generation { errorMessage = error.localizedDescription }
            }
            if gen == generation { isLoading = false }
        }
    }

    // MARK: Field selection

    func setColumn(_ id: Int, visible: Bool) {
        if visible {
            selectedColumnIDs.insert(id)
            let gen = generation
            Task { [self] in await loadMissingColumns(gen) }
        } else {
            selectedColumnIDs.remove(id)
            if sortOrder.first?.columnIndex == id { sortOrder = [] }
        }
        if !activeQuery.isEmpty { scheduleSearch() }
    }

    func selectAll() {
        guard let file else { return }
        selectedColumnIDs = Set(file.columns.filter(\.isReadable).map(\.id))
        let gen = generation
        Task { [self] in
            await loadMissingColumns(gen)
            if gen == generation { fitColumns() }
        }
        if !activeQuery.isEmpty { scheduleSearch() }
    }

    func selectNone() {
        selectedColumnIDs = []
        sortOrder = []
        if !activeQuery.isEmpty { scheduleSearch() }
    }

    func binding(for id: Int) -> Binding<Bool> {
        Binding(
            get: { self.selectedColumnIDs.contains(id) },
            set: { self.setColumn(id, visible: $0) })
    }

    // MARK: Loading

    private func loadMissingColumns(_ gen: Int) async {
        guard let file else { return }
        let needed = selectedColumnIDs.union(filters.map(\.columnID))
        let wanted = needed.sorted().filter { columnData[$0] == nil }
        for id in wanted {
            do {
                let values = try await Task.detached(priority: .userInitiated) { try file.readColumn(id) }.value
                guard gen == generation else { return }
                columnData[id] = values
                if sortedOrder.isEmpty, file.metadata.numRows > 0 {
                    sortedOrder = Array(0..<file.metadata.numRows)
                    refreshRows()
                }
                if sortOrder.first?.columnIndex == id { applySort() }
                if !activeQuery.isEmpty { scheduleSearch() }
                if filters.contains(where: { $0.columnID == id }) { scheduleFilterUpdate() }

                let header = file.columns[id].name
                let typeLabel = file.columns[id].typeLabel
                let kind = file.columns[id].kind
                let width = await Task.detached(priority: .utility) {
                    ColumnSizer.fittingWidth(header: header, typeLabel: typeLabel, values: values, kind: kind)
                }.value
                guard gen == generation else { return }
                columnWidths[id] = width
            } catch {
                guard gen == generation else { return }
                errorMessage = "Field “\(file.columns[id].name)”: \(error.localizedDescription)"
                selectedColumnIDs.remove(id)
                if filters.contains(where: { $0.columnID == id }) {
                    filters.removeAll { $0.columnID == id }
                    scheduleFilterUpdate()
                }
            }
        }
    }

    /// Resizes all columns to fit their content again, discarding manual resizing.
    func fitColumns() {
        fitGeneration += 1
    }

    // MARK: Sorting

    func applySort() {
        sortTask?.cancel()
        guard let file else { return }
        guard let sort = sortOrder.first, let values = columnData[sort.columnIndex] else {
            sortedOrder = Array(0..<file.metadata.numRows)
            refreshRows()
            return
        }
        let ascending = sort.order == .forward
        sortTask = Task { [self] in
            let order = await Task.detached(priority: .userInitiated) {
                CellValue.sortedIndices(values, ascending: ascending)
            }.value
            guard !Task.isCancelled else { return }
            sortedOrder = order
            refreshRows()
        }
    }

    // MARK: Searching

    /// Call whenever `searchText` changes. Typing is debounced, clearing the field is immediate.
    func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [self] in
            if !activeQuery.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            await updateSearchMask()
        }
    }

    private func updateSearchMask() async {
        let query = activeQuery
        guard !query.isEmpty, let file else {
            matchMask = nil
            refreshRows()
            return
        }
        let columns = visibleColumns.compactMap { columnData[$0.id] }
        let rowCount = file.metadata.numRows
        let mask = await Task.detached(priority: .userInitiated) {
            CellValue.searchMask(columns, query: query, rowCount: rowCount)
        }.value
        guard !Task.isCancelled else { return }
        matchMask = mask
        refreshRows()
    }

    /// Applies the current sort order, search and filters to produce the table rows.
    private func refreshRows() {
        let search = matchMask
        let filter = filterMask
        if search == nil, filter == nil {
            matchCount = nil
            rows = sortedOrder.map(DataRow.init)
            return
        }
        let matching = sortedOrder.filter { row in
            if let search, !(row < search.count && search[row]) { return false }
            if let filter, !(row < filter.count && filter[row]) { return false }
            return true
        }
        matchCount = matching.count
        rows = matching.map(DataRow.init)
    }

    // MARK: Filtering

    func addFilter(_ filter: ColumnFilter) {
        filters.append(filter)
        filtersChanged()
    }

    func removeFilter(_ id: UUID) {
        filters.removeAll { $0.id == id }
        filtersChanged()
    }

    func clearFilters() {
        filters = []
        filtersChanged()
    }

    /// Loads the filtered fields if necessary, then recomputes the filter mask.
    private func filtersChanged() {
        let gen = generation
        Task { [self] in await loadMissingColumns(gen) }
        scheduleFilterUpdate()
    }

    private func scheduleFilterUpdate() {
        filterTask?.cancel()
        filterTask = Task { [self] in await updateFilterMask() }
    }

    private func updateFilterMask() async {
        guard let file else { return }
        guard !filters.isEmpty else {
            filterMask = nil
            refreshRows()
            return
        }
        var collected: [FilterInput] = []
        for filter in filters {
            // Not loaded yet: loadMissingColumns schedules another update when the field arrives.
            guard let values = columnData[filter.columnID], file.columns.indices.contains(filter.columnID) else { return }
            collected.append(FilterInput(filter: filter, column: file.columns[filter.columnID], values: values))
        }
        let inputs = collected
        let rowCount = file.metadata.numRows
        let mask = await Task.detached(priority: .userInitiated) {
            ColumnFilter.mask(inputs, rowCount: rowCount)
        }.value
        guard !Task.isCancelled else { return }
        filterMask = mask
        refreshRows()
    }

    // MARK: Export

    enum ExportFormat {
        case csv, parquet

        var title: String {
            switch self {
            case .csv: "CSV"
            case .parquet: "Parquet"
            }
        }

        var fileExtension: String {
            switch self {
            case .csv: "csv"
            case .parquet: "parquet"
            }
        }

        var contentType: UTType {
            switch self {
            case .csv: .commaSeparatedText
            case .parquet: .parquet
            }
        }
    }

    /// Something to export: there are rows and every shown field is loaded.
    var canExport: Bool {
        !isExporting && !isLoading && !rows.isEmpty && !visibleColumns.isEmpty
            && visibleColumns.allSatisfy { columnData[$0.id] != nil }
    }

    /// Exports what the table shows: the shown fields, in table order, and the rows that pass search and filters,
    /// in the current sort order.
    func export(_ format: ExportFormat, to url: URL) {
        guard canExport else { return }
        let order: [Int] = rows.map(\.id)
        let sources: [(ColumnDescriptor, [CellValue])] = visibleColumns.compactMap { column in
            columnData[column.id].map { (column, $0) }
        }
        isExporting = true
        Task { [self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    let columns: [ExportColumn] = sources.map { column, values in
                        ExportColumn(descriptor: column, values: order.map { $0 < values.count ? values[$0] : .null })
                    }
                    let data: Data
                    switch format {
                    case .csv: data = CSVExport.data(columns: columns, rowCount: order.count)
                    case .parquet: data = try ParquetExport.data(columns: columns, rowCount: order.count)
                    }
                    try data.write(to: url, options: .atomic)
                }.value
            } catch {
                errorMessage = "Export failed: \(error.localizedDescription)"
            }
            isExporting = false
        }
    }

    // MARK: Cells

    func cell(_ column: Int, _ row: Int) -> CellValue? {
        guard let values = columnData[column], row < values.count else { return nil }
        return values[row]
    }
}
