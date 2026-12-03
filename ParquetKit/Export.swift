import Foundation

/// One field to export. `values` are already in output order (sorted and filtered), one per exported row.
public struct ExportColumn: Sendable {
    public let descriptor: ColumnDescriptor
    public let values: [CellValue]

    public init(descriptor: ColumnDescriptor, values: [CellValue]) {
        self.descriptor = descriptor
        self.values = values
    }
}

public struct ExportError: Error, LocalizedError, Sendable {
    public let message: String
    init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension CellValue {
    /// Text for exports: like `displayString`, but binary values are not shortened and NULL is empty.
    public var exportString: String {
        switch self {
        case .null: return ""
        case .bytes(let b): return Self.hex(b, limit: Int.max)
        case .list, .map: return collectionText(limit: nil)
        default: return displayString
        }
    }
}

// MARK: - CSV

/// RFC 4180 CSV: comma separated, CRLF line ends, fields quoted when they contain a comma, quote or line break.
/// The first line holds the field names. NULL becomes an empty field. Numbers always use "." as decimal point.
public enum CSVExport {
    public static func data(columns: [ExportColumn], rowCount: Int) -> Data {
        var out = Data()
        out.reserveCapacity(rowCount * max(1, columns.count) * 8)
        appendLine(columns.map { $0.descriptor.name }, to: &out)
        var fields = [String]()
        fields.reserveCapacity(columns.count)
        for row in 0..<rowCount {
            fields.removeAll(keepingCapacity: true)
            for column in columns {
                fields.append(row < column.values.count ? column.values[row].exportString : "")
            }
            appendLine(fields, to: &out)
        }
        return out
    }

    static func escape(_ field: String) -> String {
        let needsQuotes = field.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
        guard needsQuotes else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func appendLine(_ fields: [String], to out: inout Data) {
        let line: String = fields.map(escape).joined(separator: ",") + "\r\n"
        out.append(contentsOf: Array(line.utf8))
    }
}

// MARK: - Parquet

/// Writes a new Parquet file from the exported rows.
///
/// Layout: one row group, PLAIN encoding, no compression, data pages (v1) of up to `rowsPerPage` rows,
/// definition levels as RLE. Field names, physical and logical types are kept. Nested structs are flattened
/// to top-level fields named with the dotted path (`address.city`). Key/value metadata of the source file is
/// not copied, because entries such as an embedded Arrow or Avro schema would no longer match the fields.
public enum ParquetExport {
    public static let rowsPerPage = 20_000

    public static func data(columns: [ExportColumn], rowCount: Int, createdBy: String = "Parquetter") throws -> Data {
        var file: [UInt8] = Array("PAR1".utf8)
        var chunks: [ChunkInfo] = []

        if rowCount > 0 {
            for column in columns {
                guard !column.descriptor.isRepeated, column.descriptor.isReadable else {
                    throw ExportError(
                        "“\(column.descriptor.name)” is a list or map field. Parquet export supports plain fields only; "
                            + "hide it or export as CSV.")
                }
                let start = file.count
                var info = ChunkInfo(
                    descriptor: column.descriptor, offset: Int64(start), numValues: Int64(rowCount),
                    totalSize: 0)
                var row = 0
                while row < rowCount {
                    let end = min(rowCount, row + rowsPerPage)
                    let page = try encodePage(column: column, rows: row..<end)
                    file += page
                    row = end
                }
                info.totalSize = Int64(file.count - start)
                chunks.append(info)
            }
        }

        let footer = fileMetaData(columns: columns.map(\.descriptor), chunks: chunks, rowCount: rowCount, createdBy: createdBy)
        file += footer
        let length = UInt32(footer.count)
        file += [UInt8(length & 0xFF), UInt8((length >> 8) & 0xFF), UInt8((length >> 16) & 0xFF), UInt8(length >> 24)]
        file += Array("PAR1".utf8)
        return Data(file)
    }

    struct ChunkInfo {
        let descriptor: ColumnDescriptor
        let offset: Int64
        let numValues: Int64
        var totalSize: Int64
    }

    // MARK: Pages

    static func encodePage(column: ColumnDescriptor, values: [CellValue]) throws -> [UInt8] {
        try encodePage(column: ExportColumn(descriptor: column, values: values), rows: 0..<values.count)
    }

    static func encodePage(column: ExportColumn, rows: Range<Int>) throws -> [UInt8] {
        let d = column.descriptor
        let optional = d.isOptional
        var body: [UInt8] = []

        if optional {
            var levels: [UInt8] = []
            levels.reserveCapacity(rows.count)
            for row in rows {
                levels.append(row < column.values.count && !column.values[row].isNull ? 1 : 0)
            }
            let encoded = rleLevels(levels)
            appendU32(UInt32(encoded.count), to: &body)
            body += encoded
        }

        var present: [CellValue] = []
        present.reserveCapacity(rows.count)
        for row in rows {
            let value: CellValue = row < column.values.count ? column.values[row] : .null
            if value.isNull {
                if !optional { throw ExportError("“\(d.name)” is required but has an empty value.") }
                continue
            }
            present.append(value)
        }
        body += try plain(present, column: d)

        var header = ThriftWriter()
        header.i32(1, 0)  // type: DATA_PAGE
        header.i32(2, Int32(body.count))  // uncompressed_page_size
        header.i32(3, Int32(body.count))  // compressed_page_size
        header.beginStruct(5)  // data_page_header
        header.i32(1, Int32(rows.count))  // num_values (including nulls)
        header.i32(2, 0)  // encoding: PLAIN
        header.i32(3, 3)  // definition_level_encoding: RLE
        header.i32(4, 3)  // repetition_level_encoding: RLE
        header.endStruct()
        header.stop()
        return header.out + body
    }

    /// RLE/bit-packing hybrid with bit width 1, using only RLE runs.
    static func rleLevels(_ levels: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        while i < levels.count {
            let value = levels[i]
            var j = i + 1
            while j < levels.count, levels[j] == value { j += 1 }
            appendVarint(UInt64(j - i) << 1, to: &out)
            out.append(value)
            i = j
        }
        return out
    }

    // MARK: Values

    static func plain(_ values: [CellValue], column d: ColumnDescriptor) throws -> [UInt8] {
        var out: [UInt8] = []
        switch d.physicalType {
        case .boolean:
            out = [UInt8](repeating: 0, count: (values.count + 7) / 8)
            for (i, value) in values.enumerated() {
                guard case .bool(let flag) = value else { throw mismatch(d, value) }
                if flag { out[i / 8] |= UInt8(1 << (i % 8)) }
            }
        case .int32:
            out.reserveCapacity(values.count * 4)
            for value in values { appendU32(UInt32(bitPattern: try int32(value, d)), to: &out) }
        case .int64:
            out.reserveCapacity(values.count * 8)
            for value in values { appendU64(UInt64(bitPattern: try int64(value, d)), to: &out) }
        case .int96:
            for value in values {
                guard case .timestamp(let v, let unit) = value else { throw mismatch(d, value) }
                let nanos = try scaleToNanos(v, unit, d)
                let perDay: Int64 = 86_400_000_000_000
                var days = nanos / perDay
                var ofDay = nanos % perDay
                if ofDay < 0 {
                    days -= 1
                    ofDay += perDay
                }
                appendU64(UInt64(bitPattern: ofDay), to: &out)
                appendU32(UInt32(truncatingIfNeeded: days + 2_440_588), to: &out)
            }
        case .float:
            for value in values {
                let f: Float
                switch value {
                case .float(let x): f = x
                case .double(let x): f = Float(x)
                default: throw mismatch(d, value)
                }
                appendU32(f.bitPattern, to: &out)
            }
        case .double:
            for value in values {
                let x: Double
                switch value {
                case .double(let v): x = v
                case .float(let v): x = Double(v)
                default: throw mismatch(d, value)
                }
                appendU64(x.bitPattern, to: &out)
            }
        case .byteArray:
            for value in values {
                let bytes = try byteArray(value, d)
                appendU32(UInt32(bytes.count), to: &out)
                out += bytes
            }
        case .fixedLenByteArray:
            guard let length = d.typeLength, length > 0 else {
                throw ExportError("“\(d.name)” has no fixed length in the schema.")
            }
            for value in values {
                var bytes: [UInt8]
                if case .decimal(let x, let scale) = value {
                    bytes = try twosComplement(try unscaled(x, scale, d), length: length, d)
                } else {
                    bytes = try byteArray(value, d)
                }
                guard bytes.count == length else {
                    throw ExportError("A value of “\(d.name)” has \(bytes.count) bytes instead of \(length).")
                }
                out += bytes
            }
        }
        return out
    }

    private static func mismatch(_ d: ColumnDescriptor, _ value: CellValue) -> ExportError {
        ExportError("Unexpected value “\(value.displayString)” in field “\(d.name)” (\(d.typeDescription)).")
    }

    static func int32(_ value: CellValue, _ d: ColumnDescriptor) throws -> Int32 {
        let wide: Int64
        switch value {
        case .int(let x): wide = x
        case .uint(let u): return Int32(truncatingIfNeeded: u)  // UINT_8/16/32 keep their bit pattern
        case .date(let days): return days
        case .time(let v, _): wide = v
        case .decimal(let x, let scale): wide = try unscaled(x, scale, d)
        default: throw mismatch(d, value)
        }
        guard let narrow = Int32(exactly: wide) else {
            throw ExportError("A value of “\(d.name)” doesn't fit into 32 bits.")
        }
        return narrow
    }

    static func int64(_ value: CellValue, _ d: ColumnDescriptor) throws -> Int64 {
        switch value {
        case .int(let x): return x
        case .uint(let u): return Int64(bitPattern: u)
        case .timestamp(let v, _): return v
        case .time(let v, _): return v
        case .date(let days): return Int64(days)
        case .decimal(let x, let scale): return try unscaled(x, scale, d)
        default: throw mismatch(d, value)
        }
    }

    static func byteArray(_ value: CellValue, _ d: ColumnDescriptor) throws -> [UInt8] {
        switch value {
        case .string(let s): return Array(s.utf8)
        case .bytes(let b), .uuid(let b): return b
        case .decimal(let x, let scale):
            let u = try unscaled(x, scale, d)
            return try twosComplement(u, length: minimalLength(u), d)
        default: throw mismatch(d, value)
        }
    }

    /// DECIMAL values are held as `Double`, so they are exact up to 15 significant digits.
    static func unscaled(_ x: Double, _ scale: Int, _ d: ColumnDescriptor) throws -> Int64 {
        let scaled = (x * pow(10, Double(scale))).rounded()
        guard scaled.isFinite, abs(scaled) < 9.2e18 else {
            throw ExportError("A DECIMAL value of “\(d.name)” is too large to export.")
        }
        return Int64(scaled)
    }

    static func minimalLength(_ v: Int64) -> Int {
        var length = 1
        while length < 8 {
            let bits = Int64(8 * length)
            let low = -(Int64(1) << (bits - 1))
            let high = (Int64(1) << (bits - 1)) - 1
            if v >= low && v <= high { break }
            length += 1
        }
        return length
    }

    /// Big-endian two's complement, sign-extended to `length` bytes.
    static func twosComplement(_ v: Int64, length: Int, _ d: ColumnDescriptor) throws -> [UInt8] {
        guard length >= minimalLength(v) else {
            throw ExportError("A DECIMAL value of “\(d.name)” doesn't fit into \(length) bytes.")
        }
        var bytes = [UInt8](repeating: v < 0 ? 0xFF : 0, count: length)
        var x = UInt64(bitPattern: v)
        for i in 0..<min(8, length) {
            bytes[length - 1 - i] = UInt8(x & 0xFF)
            x >>= 8
        }
        return bytes
    }

    private static func scaleToNanos(_ v: Int64, _ unit: TimeUnit, _ d: ColumnDescriptor) throws -> Int64 {
        let factor = 1_000_000_000 / unit.unitsPerSecond
        let r = v.multipliedReportingOverflow(by: factor)
        if r.overflow { throw ExportError("A timestamp of “\(d.name)” is out of range.") }
        return r.partialValue
    }

    // MARK: Footer

    static func fileMetaData(columns: [ColumnDescriptor], chunks: [ChunkInfo], rowCount: Int, createdBy: String) -> [UInt8] {
        var w = ThriftWriter()
        w.i32(1, 1)  // version

        // schema: root group + one element per (flattened) field
        w.listHeader(2, count: columns.count + 1, elementType: ThriftWriter.structType)
        w.beginListStruct()
        w.string(4, "schema")
        w.i32(5, Int32(columns.count))
        w.endStruct()
        for c in columns {
            w.beginListStruct()
            w.i32(1, Int32(c.physicalType.rawValue))
            if c.physicalType == .fixedLenByteArray, let length = c.typeLength { w.i32(2, Int32(length)) }
            w.i32(3, c.isOptional ? 1 : 0)  // repetition: REQUIRED = 0, OPTIONAL = 1
            w.string(4, c.name)
            if let converted = convertedType(c.logicalType) { w.i32(6, converted) }
            if case .decimal(let precision, let scale) = c.logicalType {
                w.i32(7, Int32(scale))
                w.i32(8, Int32(precision))
            }
            writeLogicalType(c.logicalType, to: &w)
            w.endStruct()
        }

        w.i64(3, Int64(rowCount))

        w.listHeader(4, count: chunks.isEmpty ? 0 : 1, elementType: ThriftWriter.structType)
        if !chunks.isEmpty {
            w.beginListStruct()  // RowGroup
            w.listHeader(1, count: chunks.count, elementType: ThriftWriter.structType)
            for chunk in chunks {
                w.beginListStruct()  // ColumnChunk
                w.i64(2, chunk.offset)  // file_offset
                w.beginStruct(3)  // ColumnMetaData
                w.i32(1, Int32(chunk.descriptor.physicalType.rawValue))
                w.listHeader(2, count: 2, elementType: ThriftWriter.i32Type)
                w.listI32(0)  // PLAIN
                w.listI32(3)  // RLE
                w.listHeader(3, count: 1, elementType: ThriftWriter.binaryType)
                w.listString(chunk.descriptor.name)
                w.i32(4, 0)  // codec: UNCOMPRESSED
                w.i64(5, chunk.numValues)
                w.i64(6, chunk.totalSize)
                w.i64(7, chunk.totalSize)
                w.i64(9, chunk.offset)  // data_page_offset
                w.endStruct()
                w.endStruct()
            }
            w.i64(2, chunks.reduce(0) { $0 + $1.totalSize })  // total_byte_size
            w.i64(3, Int64(rowCount))
            w.endStruct()
        }

        w.string(6, createdBy)
        w.stop()
        return w.out
    }

    static func convertedType(_ logical: LogicalType) -> Int32? {
        switch logical {
        case .string: return 0
        case .enumeration: return 4
        case .decimal: return 5
        case .date: return 6
        case .time(.millis): return 7
        case .time(.micros): return 8
        case .timestamp(.millis, _): return 9
        case .timestamp(.micros, _): return 10
        case .integer(let width, let signed):
            switch (width, signed) {
            case (8, false): return 11
            case (16, false): return 12
            case (32, false): return 13
            case (64, false): return 14
            case (8, true): return 15
            case (16, true): return 16
            case (32, true): return 17
            case (64, true): return 18
            default: return nil
            }
        case .json: return 19
        case .bson: return 20
        default: return nil
        }
    }

    static func writeLogicalType(_ logical: LogicalType, to w: inout ThriftWriter) {
        func unitStruct(_ unit: TimeUnit) {
            w.beginStruct(2)  // unit (union)
            switch unit {
            case .millis: w.beginStruct(1)
            case .micros: w.beginStruct(2)
            case .nanos: w.beginStruct(3)
            }
            w.endStruct()
            w.endStruct()
        }
        func empty(_ id: Int16) {
            w.beginStruct(10)
            w.beginStruct(id)
            w.endStruct()
            w.endStruct()
        }
        switch logical {
        case .string: empty(1)
        case .enumeration: empty(4)
        case .decimal(let precision, let scale):
            w.beginStruct(10)
            w.beginStruct(5)
            w.i32(1, Int32(scale))
            w.i32(2, Int32(precision))
            w.endStruct()
            w.endStruct()
        case .date: empty(6)
        case .time(let unit):
            w.beginStruct(10)
            w.beginStruct(7)
            w.bool(1, true)  // isAdjustedToUTC (not kept by the reader; true is the common case)
            unitStruct(unit)
            w.endStruct()
            w.endStruct()
        case .timestamp(let unit, let utc):
            w.beginStruct(10)
            w.beginStruct(8)
            w.bool(1, utc)
            unitStruct(unit)
            w.endStruct()
            w.endStruct()
        case .integer(let width, let signed):
            w.beginStruct(10)
            w.beginStruct(10)
            w.byte(1, Int8(truncatingIfNeeded: width))
            w.bool(2, signed)
            w.endStruct()
            w.endStruct()
        case .json: empty(12)
        case .bson: empty(13)
        case .uuid: empty(14)
        case .unannotated, .list, .map, .unknown: break
        }
    }
}

// MARK: - Byte helpers

func appendU32(_ v: UInt32, to out: inout [UInt8]) {
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8(v >> 24))
}

func appendU64(_ v: UInt64, to out: inout [UInt8]) {
    for i in 0..<8 { out.append(UInt8((v >> UInt64(8 * i)) & 0xFF)) }
}

func appendVarint(_ value: UInt64, to out: inout [UInt8]) {
    var v = value
    while v >= 0x80 {
        out.append(UInt8(v & 0x7F) | 0x80)
        v >>= 7
    }
    out.append(UInt8(v))
}

// MARK: - Thrift compact protocol writer

struct ThriftWriter {
    static let i32Type: UInt8 = 5
    static let binaryType: UInt8 = 8
    static let structType: UInt8 = 12

    private(set) var out: [UInt8] = []
    private var lastField: [Int16] = [0]

    private mutating func zigzag(_ v: Int64) {
        appendVarint(UInt64(bitPattern: (v << 1) ^ (v >> 63)), to: &out)
    }

    private mutating func fieldHeader(_ id: Int16, _ type: UInt8) {
        let delta = Int(id) - Int(lastField[lastField.count - 1])
        if delta > 0 && delta <= 15 {
            out.append(UInt8(delta << 4) | type)
        } else {
            out.append(type)
            zigzag(Int64(id))
        }
        lastField[lastField.count - 1] = id
    }

    mutating func i32(_ id: Int16, _ v: Int32) {
        fieldHeader(id, 5)
        zigzag(Int64(v))
    }

    mutating func i64(_ id: Int16, _ v: Int64) {
        fieldHeader(id, 6)
        zigzag(v)
    }

    mutating func byte(_ id: Int16, _ v: Int8) {
        fieldHeader(id, 3)
        out.append(UInt8(bitPattern: v))
    }

    mutating func bool(_ id: Int16, _ v: Bool) {
        fieldHeader(id, v ? 1 : 2)
    }

    mutating func string(_ id: Int16, _ s: String) {
        fieldHeader(id, 8)
        let bytes = Array(s.utf8)
        appendVarint(UInt64(bytes.count), to: &out)
        out += bytes
    }

    mutating func beginStruct(_ id: Int16) {
        fieldHeader(id, 12)
        lastField.append(0)
    }

    /// Ends a struct (field stop) that was started with `beginStruct` or `beginListStruct`.
    mutating func endStruct() {
        out.append(0)
        lastField.removeLast()
    }

    /// Field stop of the outermost struct.
    mutating func stop() {
        out.append(0)
    }

    mutating func listHeader(_ id: Int16, count: Int, elementType: UInt8) {
        fieldHeader(id, 9)
        if count < 15 {
            out.append(UInt8(count << 4) | elementType)
        } else {
            out.append(0xF0 | elementType)
            appendVarint(UInt64(count), to: &out)
        }
    }

    /// A struct that is an element of a list (no field header).
    mutating func beginListStruct() {
        lastField.append(0)
    }

    mutating func listI32(_ v: Int32) {
        zigzag(Int64(v))
    }

    mutating func listString(_ s: String) {
        let bytes = Array(s.utf8)
        appendVarint(UInt64(bytes.count), to: &out)
        out += bytes
    }
}
