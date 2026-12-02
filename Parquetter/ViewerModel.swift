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
    var rows: [DataRow] = []
    var summaries: [ColumnSummary] = []
    var errorMessage: String?
    var isLoading = false
    var showImporter = false
    private(set) var columnData: [Int: [CellValue]] = [:]
    /// Number of rows matching the current search, or nil when no search is active.
    private(set) var matchCount: Int?

    @ObservationIgnored private var scopedURL: URL?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var sortTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Row indices in display order (sorted, but not yet filtered).
    @ObservationIgnored private var sortedOrder: [Int] = []
    /// `matchMask[row]` is true when the row matches the search; nil when no search is active.
    @ObservationIgnored private var matchMask: [Bool]?

    var visibleColumns: [ColumnDescriptor] {
        file?.columns.filter { selectedColumnIDs.contains($0.id) } ?? []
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
                sortOrder = []
                searchText = ""
                sortedOrder = []
                matchMask = nil
                matchCount = nil
                rows = []
                summaries = parsed.columnSummaries()
                selectedColumnIDs = Set(parsed.columns.filter(\.isReadable).map(\.id))
                await loadMissingColumns(gen)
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
        Task { [self] in await loadMissingColumns(gen) }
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
        let wanted = selectedColumnIDs.sorted().filter { columnData[$0] == nil }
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
            } catch {
                guard gen == generation else { return }
                errorMessage = "Field “\(file.columns[id].name)”: \(error.localizedDescription)"
                selectedColumnIDs.remove(id)
            }
        }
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

    /// Applies the current sort order and search filter to produce the table rows.
    private func refreshRows() {
        if let mask = matchMask {
            let matching = sortedOrder.filter { $0 < mask.count && mask[$0] }
            matchCount = matching.count
            rows = matching.map(DataRow.init)
        } else {
            matchCount = nil
            rows = sortedOrder.map(DataRow.init)
        }
    }

    // MARK: Cells

    func cell(_ column: Int, _ row: Int) -> CellValue? {
        guard let values = columnData[column], row < values.count else { return nil }
        return values[row]
    }
}
