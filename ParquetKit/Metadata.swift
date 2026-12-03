import Foundation

// MARK: - Enums

public enum PhysicalType: Int, Sendable {
    case boolean = 0, int32, int64, int96, float, double, byteArray, fixedLenByteArray

    public var displayName: String {
        switch self {
        case .boolean: "BOOLEAN"
        case .int32: "INT32"
        case .int64: "INT64"
        case .int96: "INT96"
        case .float: "FLOAT"
        case .double: "DOUBLE"
        case .byteArray: "BYTE_ARRAY"
        case .fixedLenByteArray: "FIXED_LEN_BYTE_ARRAY"
        }
    }
}

public enum CompressionCodec: Int, Sendable {
    case uncompressed = 0, snappy, gzip, lzo, brotli, lz4, zstd, lz4Raw

    public var displayName: String {
        switch self {
        case .uncompressed: "UNCOMPRESSED"
        case .snappy: "SNAPPY"
        case .gzip: "GZIP"
        case .lzo: "LZO"
        case .brotli: "BROTLI"
        case .lz4: "LZ4"
        case .zstd: "ZSTD"
        case .lz4Raw: "LZ4_RAW"
        }
    }
}

public enum Encoding: Int, Sendable {
    case plain = 0
    case plainDictionary = 2
    case rle = 3
    case bitPacked = 4
    case deltaBinaryPacked = 5
    case deltaLengthByteArray = 6
    case deltaByteArray = 7
    case rleDictionary = 8
    case byteStreamSplit = 9

    public var displayName: String {
        switch self {
        case .plain: "PLAIN"
        case .plainDictionary: "PLAIN_DICTIONARY"
        case .rle: "RLE"
        case .bitPacked: "BIT_PACKED"
        case .deltaBinaryPacked: "DELTA_BINARY_PACKED"
        case .deltaLengthByteArray: "DELTA_LENGTH_BYTE_ARRAY"
        case .deltaByteArray: "DELTA_BYTE_ARRAY"
        case .rleDictionary: "RLE_DICTIONARY"
        case .byteStreamSplit: "BYTE_STREAM_SPLIT"
        }
    }
}

public enum Repetition: Int, Sendable {
    case required = 0, optional, repeated

    public var displayName: String {
        switch self {
        case .required: "REQUIRED"
        case .optional: "OPTIONAL"
        case .repeated: "REPEATED"
        }
    }
}

public enum TimeUnit: Sendable, Hashable {
    case millis, micros, nanos

    public var unitsPerSecond: Int64 {
        switch self {
        case .millis: 1_000
        case .micros: 1_000_000
        case .nanos: 1_000_000_000
        }
    }

    public var fractionDigits: Int {
        switch self {
        case .millis: 3
        case .micros: 6
        case .nanos: 9
        }
    }

    public var displayName: String {
        switch self {
        case .millis: "MILLIS"
        case .micros: "MICROS"
        case .nanos: "NANOS"
        }
    }
}

public enum LogicalType: Sendable, Equatable {
    case unannotated
    case string
    case enumeration
    case decimal(precision: Int, scale: Int)
    case date
    case time(TimeUnit)
    case timestamp(TimeUnit, isAdjustedToUTC: Bool)
    case integer(bitWidth: Int, isSigned: Bool)
    case uuid
    case json
    case bson
    case list
    case map
    case unknown

    public var displayName: String? {
        switch self {
        case .unannotated: nil
        case .string: "STRING"
        case .enumeration: "ENUM"
        case .decimal(let p, let s): "DECIMAL(\(p), \(s))"
        case .date: "DATE"
        case .time(let u): "TIME(\(u.displayName))"
        case .timestamp(let u, let utc): "TIMESTAMP(\(u.displayName)\(utc ? ", UTC" : ""))"
        case .integer(let w, let s): (s ? "INT(" : "UINT(") + "\(w))"
        case .uuid: "UUID"
        case .json: "JSON"
        case .bson: "BSON"
        case .list: "LIST"
        case .map: "MAP"
        case .unknown: "UNKNOWN"
        }
    }
}

// MARK: - Schema

struct SchemaElement: Sendable {
    var name = ""
    var type: PhysicalType?
    var typeLength: Int?
    var repetition: Repetition?
    var numChildren: Int?
    var convertedType: Int?
    var scale: Int?
    var precision: Int?
    var logicalType: LogicalType?

    static func parse(_ r: inout ThriftReader) throws -> SchemaElement {
        var e = SchemaElement()
        var last: Int16 = 0
        while let f = try r.nextField(lastId: &last) {
            switch f.id {
            case 1: e.type = PhysicalType(rawValue: try r.readInt())
            case 2: e.typeLength = try r.readInt()
            case 3: e.repetition = Repetition(rawValue: try r.readInt())
            case 4: e.name = try r.readString()
            case 5: e.numChildren = try r.readInt()
            case 6: e.convertedType = try r.readInt()
            case 7: e.scale = try r.readInt()
            case 8: e.precision = try r.readInt()
            case 10: e.logicalType = try parseLogicalType(&r)
            default: try r.skip(f.type)
            }
        }
        return e
    }

    private static func parseTimeUnit(_ r: inout ThriftReader) throws -> TimeUnit {
        var unit = TimeUnit.millis
        var last: Int16 = 0
        while let f = try r.nextField(lastId: &last) {
            switch f.id {
            case 1: unit = .millis
            case 2: unit = .micros
            case 3: unit = .nanos
            default: break
            }
            try r.skip(f.type)
        }
        return unit
    }

    private static func parseLogicalType(_ r: inout ThriftReader) throws -> LogicalType {
        var result = LogicalType.unknown
        var last: Int16 = 0
        while let f = try r.nextField(lastId: &last) {
            switch f.id {
            case 1: result = .string; try r.skip(f.type)
            case 2: result = .map; try r.skip(f.type)
            case 3: result = .list; try r.skip(f.type)
            case 4: result = .enumeration; try r.skip(f.type)
            case 5:
                var scale = 0, precision = 0
                var l2: Int16 = 0
                while let g = try r.nextField(lastId: &l2) {
                    switch g.id {
                    case 1: scale = try r.readInt()
                    case 2: precision = try r.readInt()
                    default: try r.skip(g.type)
                    }
                }
                result = .decimal(precision: precision, scale: scale)
            case 6: result = .date; try r.skip(f.type)
            case 7, 8:
                var utc = false
                var unit = TimeUnit.millis
                var l2: Int16 = 0
                while let g = try r.nextField(lastId: &l2) {
                    switch g.id {
                    case 1: utc = (g.type == 1)
                    case 2: unit = try parseTimeUnit(&r)
                    default: try r.skip(g.type)
                    }
                }
                result = f.id == 7 ? .time(unit) : .timestamp(unit, isAdjustedToUTC: utc)
            case 10:
                var bits = 0
                var signed = true
                var l2: Int16 = 0
                while let g = try r.nextField(lastId: &l2) {
                    switch g.id {
                    case 1: bits = Int(try r.readByte())  // i8 is a single raw byte
                    case 2: signed = (g.type == 1)
                    default: try r.skip(g.type)
                    }
                }
                result = .integer(bitWidth: bits, isSigned: signed)
            case 11: result = .unknown; try r.skip(f.type)
            case 12: result = .json; try r.skip(f.type)
            case 13: result = .bson; try r.skip(f.type)
            case 14: result = .uuid; try r.skip(f.type)
            default: try r.skip(f.type)
            }
        }
        return result
    }

    /// Resolves the logical type, falling back to the legacy converted type.
    var resolvedLogicalType: LogicalType {
        if let logicalType { return logicalType }
        switch convertedType {
        case 0: return .string
        case 1, 2: return .map
        case 3: return .list
        case 4: return .enumeration
        case 5: return .decimal(precision: precision ?? 0, scale: scale ?? 0)
        case 6: return .date
        case 7: return .time(.millis)
        case 8: return .time(.micros)
        case 9: return .timestamp(.millis, isAdjustedToUTC: true)
        case 10: return .timestamp(.micros, isAdjustedToUTC: true)
        case 11: return .integer(bitWidth: 8, isSigned: false)
        case 12: return .integer(bitWidth: 16, isSigned: false)
        case 13: return .integer(bitWidth: 32, isSigned: false)
        case 14: return .integer(bitWidth: 64, isSigned: false)
        case 15: return .integer(bitWidth: 8, isSigned: true)
        case 16: return .integer(bitWidth: 16, isSigned: true)
        case 17: return .integer(bitWidth: 32, isSigned: true)
        case 18: return .integer(bitWidth: 64, isSigned: true)
        case 19: return .json
        case 20: return .bson
        default: return .unannotated
        }
    }
}

/// One leaf column of the schema.
public struct ColumnDescriptor: Sendable, Identifiable, Hashable {
    public let id: Int  // == index of the leaf column
    public let path: [String]
    public let physicalType: PhysicalType
    public let typeLength: Int?
    public let repetition: Repetition
    public let logicalType: LogicalType
    public let maxDefinitionLevel: Int
    public let maxRepetitionLevel: Int

    /// Name parts shown to the user. For LIST and MAP fields the internal wrapper names
    /// (`list`, `element`, `key_value`, ...) are left out: `tags.list.element` is shown as `tags`. nil = `path`.
    public internal(set) var displayPath: [String]? = nil
    /// For each repetition level (1...maxRepetitionLevel), the definition level at which the repeated
    /// field at that level has at least one element. Needed to rebuild lists from the levels.
    public internal(set) var repetitionDefinitionLevels: [Int] = []
    /// Set on the value column of a MAP whose key and value are both plain fields: this column then shows the
    /// whole map, and the key column (`isMapKey`) is read along with it.
    public internal(set) var mapKeyColumn: Int? = nil
    /// Type of the map keys, for the type name (`MAP<STRING, INT64>`).
    public internal(set) var mapKeyTypeName: String? = nil
    /// The key column of such a MAP. It is not shown on its own.
    public internal(set) var isMapKey: Bool = false

    public var index: Int { id }
    public var name: String { (displayPath ?? path).joined(separator: ".") }
    public var isOptional: Bool { maxDefinitionLevel > 0 }

    /// True for LIST and MAP fields (and other repeated fields): a cell holds a list or a map.
    public var isRepeated: Bool { maxRepetitionLevel > 0 }

    /// Map keys are shown as part of their map; every other field can be shown.
    public var isReadable: Bool { !isMapKey }

    public var isNumeric: Bool {
        if isRepeated { return false }
        switch logicalType {
        case .integer, .decimal: return true
        case .unannotated:
            return [.int32, .int64, .float, .double].contains(physicalType)
        default: return false
        }
    }

    /// Compact type for column headers: the logical type if there is one, else the physical type.
    /// Lists and maps wrap the element type: `LIST<STRING>`, `MAP<STRING, INT64>`.
    public var shortTypeName: String {
        let base = logicalType.displayName ?? physicalType.displayName
        if isMapKey { return "\(base), map key" }
        guard isRepeated else { return base }
        var name = base
        var levels = maxRepetitionLevel
        if let key = mapKeyTypeName {
            name = "MAP<\(key), \(name)>"
            levels -= 1
        }
        for _ in 0..<max(0, levels) { name = "LIST<\(name)>" }
        return name
    }

    /// e.g. "STRING (BYTE_ARRAY)" or "INT64".
    public var typeDescription: String {
        if isRepeated { return "\(shortTypeName) (\(physicalType.displayName))" }
        if let logical = logicalType.displayName {
            return "\(logical) (\(physicalType.displayName))"
        }
        return physicalType.displayName
    }

    public static func == (a: ColumnDescriptor, b: ColumnDescriptor) -> Bool { a.id == b.id && a.path == b.path }
    public func hash(into h: inout Hasher) { h.combine(id); h.combine(path) }

    /// Where a schema node sits relative to LIST / MAP groups (only affects names and map detection).
    private enum Context {
        case plain
        case listWrapper  // the repeated child of a LIST group
        case listElement  // the only child of that repeated group (3-level lists)
        case mapEntry(mergeable: Bool)  // the repeated key_value child of a MAP group
        case mapKey(mergeable: Bool)
        case mapValue(mergeable: Bool)
    }

    static func build(from schema: [SchemaElement]) throws -> [ColumnDescriptor] {
        guard let root = schema.first else { throw ParquetError.corrupt("Empty schema") }
        var columns: [ColumnDescriptor] = []
        var cursor = 1

        func visit(
            path: [String], display: [String], maxDef: Int, maxRep: Int, repDefs: [Int], context: Context
        ) throws {
            guard cursor < schema.count else { throw ParquetError.corrupt("Schema ends prematurely") }
            let el = schema[cursor]
            cursor += 1
            var d = maxDef
            var r = maxRep
            var levels = repDefs
            switch el.repetition {
            case .optional: d += 1
            case .repeated:
                d += 1
                r += 1
                levels.append(d)
            default: break
            }
            let p = path + [el.name]

            var shown = display
            switch context {
            case .listWrapper, .listElement, .mapEntry: break  // internal names are not shown
            case .mapValue(let mergeable) where mergeable: break  // the map itself carries the name
            default: shown.append(el.name)
            }

            if let physical = el.type {
                var column = ColumnDescriptor(
                    id: columns.count, path: p, physicalType: physical, typeLength: el.typeLength,
                    repetition: el.repetition ?? .required, logicalType: el.resolvedLogicalType,
                    maxDefinitionLevel: d, maxRepetitionLevel: r)
                column.displayPath = shown.isEmpty ? p : shown
                column.repetitionDefinitionLevels = levels
                switch context {
                case .mapKey(let mergeable) where mergeable:
                    column.isMapKey = true
                case .mapValue(let mergeable) where mergeable:
                    if let key = columns.last, key.isMapKey {
                        column.mapKeyColumn = key.id
                        column.mapKeyTypeName = key.logicalType.displayName ?? key.physicalType.displayName
                    }
                default: break
                }
                columns.append(column)
                return
            }

            let children = el.numChildren ?? 0
            switch context {
            case .mapEntry(let mergeable):
                for i in 0..<children {
                    let child: Context = i == 0 ? .mapKey(mergeable: mergeable) : .mapValue(mergeable: mergeable)
                    try visit(path: p, display: shown, maxDef: d, maxRep: r, repDefs: levels, context: child)
                }
                return
            case .listWrapper:
                let childContext: Context = children == 1 ? .listElement : .plain
                for _ in 0..<children {
                    try visit(path: p, display: shown, maxDef: d, maxRep: r, repDefs: levels, context: childContext)
                }
                return
            default:
                break
            }

            switch el.resolvedLogicalType {
            case .list:
                for _ in 0..<children {
                    try visit(path: p, display: shown, maxDef: d, maxRep: r, repDefs: levels, context: .listWrapper)
                }
            case .map:
                for _ in 0..<children {
                    // Key and value can be shown together when the entry group holds exactly two plain fields.
                    var mergeable = false
                    if cursor + 2 < schema.count, (schema[cursor].numChildren ?? 0) == 2 {
                        mergeable = schema[cursor + 1].type != nil && schema[cursor + 2].type != nil
                    }
                    try visit(
                        path: p, display: shown, maxDef: d, maxRep: r, repDefs: levels,
                        context: .mapEntry(mergeable: mergeable))
                }
            default:
                for _ in 0..<children {
                    try visit(path: p, display: shown, maxDef: d, maxRep: r, repDefs: levels, context: .plain)
                }
            }
        }

        for _ in 0..<(root.numChildren ?? 0) {
            try visit(path: [], display: [], maxDef: 0, maxRep: 0, repDefs: [], context: .plain)
        }
        return columns
    }
}

// MARK: - File / row group / column chunk metadata

public struct ColumnStatistics: Sendable {
    public var minValue: [UInt8]?
    public var maxValue: [UInt8]?
    public var nullCount: Int64?
    public var distinctCount: Int64?

    static func parse(_ r: inout ThriftReader, physical: PhysicalType) throws -> ColumnStatistics {
        var legacyMax: [UInt8]?, legacyMin: [UInt8]?
        var s = ColumnStatistics()
        var last: Int16 = 0
        while let f = try r.nextField(lastId: &last) {
            switch f.id {
            case 1: legacyMax = try r.readBinary()
            case 2: legacyMin = try r.readBinary()
            case 3: s.nullCount = try r.readZigZag()
            case 4: s.distinctCount = try r.readZigZag()
            case 5: s.maxValue = try r.readBinary()
            case 6: s.minValue = try r.readBinary()
            default: try r.skip(f.type)
            }
        }
        // Fields 1/2 are deprecated and used a signed byte order for strings; only trust them for numbers.
        if s.maxValue == nil, physical != .byteArray, physical != .fixedLenByteArray { s.maxValue = legacyMax }
        if s.minValue == nil, physical != .byteArray, physical != .fixedLenByteArray { s.minValue = legacyMin }
        return s
    }
}

public struct ColumnChunkMeta: Sendable {
    public var path: [String] = []
    public var physicalType: PhysicalType = .boolean
    public var codec: CompressionCodec = .uncompressed
    public var encodings: [Encoding] = []
    public var numValues: Int = 0
    public var totalUncompressedSize: Int = 0
    public var totalCompressedSize: Int = 0
    public var dataPageOffset: Int = 0
    public var dictionaryPageOffset: Int?
    public var statistics: ColumnStatistics?

    static func parse(_ r: inout ThriftReader) throws -> ColumnChunkMeta {
        var meta = ColumnChunkMeta()
        var last: Int16 = 0
        while let f = try r.nextField(lastId: &last) {
            switch f.id {
            case 3: try parseColumnMetaData(&r, into: &meta)
            default: try r.skip(f.type)
            }
        }
        return meta
    }

    private static func parseColumnMetaData(_ r: inout ThriftReader, into m: inout ColumnChunkMeta) throws {
        var last: Int16 = 0
        while let f = try r.nextField(lastId: &last) {
            switch f.id {
            case 1: m.physicalType = PhysicalType(rawValue: try r.readInt()) ?? .byteArray
            case 2:
                let (_, n) = try r.readListHeader()
                for _ in 0..<n { if let e = Encoding(rawValue: try r.readInt()) { m.encodings.append(e) } }
            case 3:
                let (_, n) = try r.readListHeader()
                for _ in 0..<n { m.path.append(try r.readString()) }
            case 4: m.codec = CompressionCodec(rawValue: try r.readInt()) ?? .uncompressed
            case 5: m.numValues = try r.readInt()
            case 6: m.totalUncompressedSize = try r.readInt()
            case 7: m.totalCompressedSize = try r.readInt()
            case 9: m.dataPageOffset = try r.readInt()
            case 11: m.dictionaryPageOffset = try r.readInt()
            case 12:
                // Physical type (field 1) always precedes statistics (field 12) in the stream.
                m.statistics = try ColumnStatistics.parse(&r, physical: m.physicalType)
            default: try r.skip(f.type)
            }
        }
    }
}

public struct RowGroupMeta: Sendable {
    public var columns: [ColumnChunkMeta] = []
    public var totalByteSize: Int = 0
    public var numRows: Int = 0
    public var totalCompressedSize: Int?

    static func parse(_ r: inout ThriftReader) throws -> RowGroupMeta {
        var rg = RowGroupMeta()
        var last: Int16 = 0
        while let f = try r.nextField(lastId: &last) {
            switch f.id {
            case 1:
                let (_, n) = try r.readListHeader()
                for _ in 0..<n { rg.columns.append(try ColumnChunkMeta.parse(&r)) }
            case 2: rg.totalByteSize = try r.readInt()
            case 3: rg.numRows = try r.readInt()
            case 6: rg.totalCompressedSize = try r.readInt()
            default: try r.skip(f.type)
            }
        }
        return rg
    }
}

public struct KeyValue: Sendable, Identifiable {
    public var key: String
    public var value: String?
    public var id: String { key }
}

public struct FileMetadata: Sendable {
    public var version: Int = 0
    public var numRows: Int = 0
    public var createdBy: String?
    public var rowGroups: [RowGroupMeta] = []
    public var keyValues: [KeyValue] = []
    public var footerLength: Int = 0
    var schema: [SchemaElement] = []

    static func parse(_ bytes: [UInt8]) throws -> FileMetadata {
        var r = ThriftReader(bytes)
        var m = FileMetadata()
        var last: Int16 = 0
        while let f = try r.nextField(lastId: &last) {
            switch f.id {
            case 1: m.version = try r.readInt()
            case 2:
                let (_, n) = try r.readListHeader()
                for _ in 0..<n { m.schema.append(try SchemaElement.parse(&r)) }
            case 3: m.numRows = try r.readInt()
            case 4:
                let (_, n) = try r.readListHeader()
                for _ in 0..<n { m.rowGroups.append(try RowGroupMeta.parse(&r)) }
            case 5:
                let (_, n) = try r.readListHeader()
                for _ in 0..<n {
                    var kv = KeyValue(key: "", value: nil)
                    var l2: Int16 = 0
                    while let g = try r.nextField(lastId: &l2) {
                        switch g.id {
                        case 1: kv.key = try r.readString()
                        case 2: kv.value = try r.readString()
                        default: try r.skip(g.type)
                        }
                    }
                    m.keyValues.append(kv)
                }
            case 6: m.createdBy = try r.readString()
            default: try r.skip(f.type)
            }
        }
        return m
    }
}

// MARK: - Page headers

struct PageHeader {
    var type = 0  // 0 data v1, 1 index, 2 dictionary, 3 data v2
    var uncompressedSize = 0
    var compressedSize = 0
    var numValues = 0
    var encoding = 0
    var definitionLevelsByteLength = 0
    var repetitionLevelsByteLength = 0
    var isCompressed = true

    static func parse(_ r: inout ThriftReader) throws -> PageHeader {
        var h = PageHeader()
        var last: Int16 = 0
        while let f = try r.nextField(lastId: &last) {
            switch f.id {
            case 1: h.type = try r.readInt()
            case 2: h.uncompressedSize = try r.readInt()
            case 3: h.compressedSize = try r.readInt()
            case 5, 7:  // data page header v1, dictionary page header
                var l2: Int16 = 0
                while let g = try r.nextField(lastId: &l2) {
                    switch g.id {
                    case 1: h.numValues = try r.readInt()
                    case 2: h.encoding = try r.readInt()
                    default: try r.skip(g.type)
                    }
                }
            case 8:  // data page header v2
                var l2: Int16 = 0
                while let g = try r.nextField(lastId: &l2) {
                    switch g.id {
                    case 1: h.numValues = try r.readInt()
                    case 4: h.encoding = try r.readInt()
                    case 5: h.definitionLevelsByteLength = try r.readInt()
                    case 6: h.repetitionLevelsByteLength = try r.readInt()
                    case 7: h.isCompressed = (g.type == 1)
                    default: try r.skip(g.type)
                    }
                }
            default: try r.skip(f.type)
            }
        }
        return h
    }
}
