import Foundation

/// A decoded cell. Logical types (dates, timestamps, decimals, ...) are already applied.
public enum CellValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int64)
    case uint(UInt64)
    /// 32-bit FLOAT. Kept as `Float` so it prints as the shortest text that maps back to the stored value
    /// (`0.1`, not `0.10000000149011612`).
    case float(Float)
    case double(Double)
    case decimal(Double, scale: Int)
    case string(String)
    case bytes([UInt8])
    case uuid([UInt8])
    case date(days: Int32)
    case timestamp(Int64, TimeUnit)
    case time(Int64, TimeUnit)
    /// A LIST field (elements may be lists again).
    case list([CellValue])
    /// A MAP field: keys and values at the same positions.
    case map(keys: [CellValue], values: [CellValue])

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// Human-readable text. `.null` renders as "NULL".
    public var displayString: String {
        switch self {
        case .null: return "NULL"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .uint(let u): return String(u)
        case .float(let f): return String(f)
        case .double(let d): return String(d)
        case .decimal(let d, let scale): return String(format: "%.\(max(0, scale))f", d)
        case .string(let s): return s
        case .bytes(let b): return Self.hex(b, limit: 32)
        case .uuid(let b): return Self.formatUUID(b)
        case .date(let days): return Self.formatDate(days: Int64(days))
        case .timestamp(let v, let unit): return Self.formatTimestamp(v, unit: unit)
        case .time(let v, let unit): return Self.formatTime(v, unit: unit)
        case .list, .map: return collectionText(limit: Self.displayedElements)
        }
    }

    /// Lists and maps show at most this many elements per level in the table.
    public static let displayedElements = 50

    /// `["a", "b", null]` or `{"a": 1, "b": 2}`. Strings are quoted inside lists and maps so that commas in
    /// values stay readable. `limit` = nil writes every element (exports).
    func collectionText(limit: Int?) -> String {
        func element(_ v: CellValue) -> String {
            switch v {
            case .null: return "null"
            case .string(let s): return "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\""
            case .list, .map: return v.collectionText(limit: limit)
            case .bytes(let b): return limit == nil ? Self.hex(b, limit: Int.max) : v.displayString
            default: return v.displayString
            }
        }
        func more(_ count: Int) -> String {
            guard let limit, count > limit else { return "" }
            return ", … (\(count) items)"
        }
        switch self {
        case .list(let items):
            let shown = limit.map { Array(items.prefix($0)) } ?? items
            return "[" + shown.map(element).joined(separator: ", ") + more(items.count) + "]"
        case .map(let keys, let values):
            let count = limit.map { min($0, keys.count) } ?? keys.count
            var parts: [String] = []
            parts.reserveCapacity(count)
            for i in 0..<count { parts.append(element(keys[i]) + ": " + element(values[i])) }
            return "{" + parts.joined(separator: ", ") + more(keys.count) + "}"
        default:
            return displayString
        }
    }

    /// Number of elements of a list or entries of a map; nil for other values.
    public var elementCount: Int? {
        switch self {
        case .list(let items): return items.count
        case .map(let keys, _): return keys.count
        default: return nil
        }
    }

    // MARK: Comparison

    /// Three-way comparison of two non-null values of the same column (-1, 0, 1).
    /// Nulls must be handled by the caller (the viewer always sorts them last).
    public static func compare(_ a: CellValue, _ b: CellValue) -> Int {
        switch (a, b) {
        case (.bool(let x), .bool(let y)): return order(x ? 1 : 0, y ? 1 : 0)
        case (.int(let x), .int(let y)): return order(x, y)
        case (.uint(let x), .uint(let y)): return order(x, y)
        case (.float(let x), .float(let y)): return order(x, y)
        case (.double(let x), .double(let y)): return order(x, y)
        case (.decimal(let x, _), .decimal(let y, _)): return order(x, y)
        case (.string(let x), .string(let y)): return order(x, y)
        case (.date(let x), .date(let y)): return order(x, y)
        case (.timestamp(let x, _), .timestamp(let y, _)): return order(x, y)
        case (.time(let x, _), .time(let y, _)): return order(x, y)
        case (.list(let x), .list(let y)):
            return compareElements(x, y)
        case (.map(let kx, let vx), .map(let ky, let vy)):
            let c = compareElements(kx, ky)
            return c != 0 ? c : compareElements(vx, vy)
        case (.bytes(let x), .bytes(let y)), (.uuid(let x), .uuid(let y)):
            if x.lexicographicallyPrecedes(y) { return -1 }
            if y.lexicographicallyPrecedes(x) { return 1 }
            return 0
        default: return 0
        }
    }

    /// Row indices ordered by `values`. Nulls always come last (in both directions); ties keep file order.
    public static func sortedIndices(_ values: [CellValue], ascending: Bool) -> [Int] {
        var indices = Array(values.indices)
        indices.sort { a, b in
            let va = values[a], vb = values[b]
            if va.isNull != vb.isNull { return vb.isNull }
            if va.isNull { return a < b }
            let c = compare(va, vb)
            if c == 0 { return a < b }
            return ascending ? c < 0 : c > 0
        }
        return indices
    }

    /// `mask[row]` is true when any of the given columns has a cell containing `query`
    /// (case- and diacritic-insensitive). Nulls never match.
    public static func searchMask(_ columns: [[CellValue]], query: String, rowCount: Int) -> [Bool] {
        var mask = [Bool](repeating: false, count: rowCount)
        for values in columns {
            for row in 0..<min(rowCount, values.count) where !mask[row] {
                let text: String
                switch values[row] {
                case .null: continue
                case .string(let s): text = s
                default: text = values[row].displayString
                }
                if text.localizedStandardContains(query) { mask[row] = true }
            }
        }
        return mask
    }

    /// Element by element (NULL elements first), then by length.
    private static func compareElements(_ x: [CellValue], _ y: [CellValue]) -> Int {
        for (a, b) in zip(x, y) {
            if a.isNull != b.isNull { return a.isNull ? -1 : 1 }
            let c = compare(a, b)
            if c != 0 { return c }
        }
        return order(x.count, y.count)
    }

    private static func order<T: Comparable>(_ x: T, _ y: T) -> Int {
        x < y ? -1 : (x > y ? 1 : 0)
    }

    // MARK: Formatting helpers

    static func hex(_ bytes: [UInt8], limit: Int) -> String {
        let digits = Array("0123456789abcdef")
        var s = "0x"
        for b in bytes.prefix(limit) {
            s.append(digits[Int(b >> 4)])
            s.append(digits[Int(b & 0x0f)])
        }
        if bytes.count > limit { s += "… (\(bytes.count) bytes)" }
        return s
    }

    static func formatUUID(_ b: [UInt8]) -> String {
        guard b.count == 16 else { return hex(b, limit: 32) }
        let h = hex(b, limit: 16).dropFirst(2)
        let c = Array(h)
        func part(_ r: Range<Int>) -> String { String(c[r]) }
        return [part(0..<8), part(8..<12), part(12..<16), part(16..<20), part(20..<32)].joined(separator: "-")
    }

    private static func pad(_ v: Int64, _ width: Int) -> String {
        let s = String(v)
        return String(repeating: "0", count: max(0, width - s.count)) + s
    }

    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    /// Civil date from days since 1970-01-01 (Howard Hinnant's algorithm).
    private static func civil(fromDays days: Int64) -> (year: Int64, month: Int64, day: Int64) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    static func formatDate(days: Int64) -> String {
        let c = civil(fromDays: days)
        return "\(pad(c.year, 4))-\(pad(c.month, 2))-\(pad(c.day, 2))"
    }

    static func formatTime(_ value: Int64, unit: TimeUnit) -> String {
        let perSecond = unit.unitsPerSecond
        let secs = floorDiv(value, perSecond)
        let frac = value - secs * perSecond
        let sod = ((secs % 86_400) + 86_400) % 86_400
        return "\(pad(sod / 3600, 2)):\(pad((sod / 60) % 60, 2)):\(pad(sod % 60, 2)).\(pad(frac, unit.fractionDigits))"
    }

    static func formatTimestamp(_ value: Int64, unit: TimeUnit) -> String {
        let perSecond = unit.unitsPerSecond
        let secs = floorDiv(value, perSecond)
        let days = floorDiv(secs, 86_400)
        let timePart = formatTime(value, unit: unit)
        return "\(formatDate(days: days)) \(timePart)"
    }
}

// MARK: - Logical type conversion

extension ColumnDescriptor {
    /// True when raw PLAIN values of this column must be converted before display.
    var needsLogicalConversion: Bool {
        switch (physicalType, logicalType) {
        case (.byteArray, .string), (.byteArray, .enumeration), (.byteArray, .json): return false
        case (_, .unannotated): return physicalType == .byteArray
        case (.int32, .integer(_, true)), (.int64, .integer(_, true)): return false
        case (_, .list), (_, .map), (_, .bson), (_, .unknown): return false
        default: return true
        }
    }

    /// Decode BYTE_ARRAY straight into Strings (avoids an intermediate byte array).
    var decodesAsString: Bool {
        guard physicalType == .byteArray else { return false }
        switch logicalType {
        case .string, .enumeration, .json: return true
        default: return false
        }
    }

    func logicalize(_ values: [CellValue]) -> [CellValue] {
        guard needsLogicalConversion else { return values }
        return values.map(logicalize)
    }

    func logicalize(_ v: CellValue) -> CellValue {
        switch (logicalType, v) {
        case (.integer(_, false), .int(let x)):
            return physicalType == .int32
                ? .uint(UInt64(UInt32(truncatingIfNeeded: x)))
                : .uint(UInt64(bitPattern: x))
        case (.date, .int(let x)):
            return .date(days: Int32(truncatingIfNeeded: x))
        case (.timestamp(let unit, _), .int(let x)):
            return .timestamp(x, unit)
        case (.time(let unit), .int(let x)):
            return .time(x, unit)
        case (.decimal(_, let scale), .int(let x)):
            return .decimal(Double(x) / pow(10, Double(scale)), scale: scale)
        case (.decimal(_, let scale), .bytes(let b)):
            return .decimal(Self.bigEndianTwosComplement(b) / pow(10, Double(scale)), scale: scale)
        case (.uuid, .bytes(let b)) where b.count == 16:
            return .uuid(b)
        case (.unannotated, .bytes(let b)):
            // Unannotated BYTE_ARRAY: show as text when it is valid UTF-8 (older writers omit the annotation).
            if let s = String(bytes: b, encoding: .utf8) { return .string(s) }
            return v
        case (_, .bytes(let b)) where decodesAsString:
            return .string(String(decoding: b, as: UTF8.self))
        default:
            return v
        }
    }

    static func bigEndianTwosComplement(_ b: [UInt8]) -> Double {
        guard let first = b.first else { return 0 }
        var v = 0.0
        for byte in b { v = v * 256 + Double(byte) }
        if first & 0x80 != 0 { v -= pow(2, Double(8 * b.count)) }
        return v
    }
}
