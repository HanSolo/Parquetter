import Foundation

// MARK: - Operators

/// A condition that can be applied to one field. Which operators are offered depends on the field's `FilterDomain`.
public enum FilterOperator: String, CaseIterable, Identifiable, Sendable, Hashable {
    // Text
    case contains, notContains, equals, notEquals, beginsWith, endsWith, matchesRegex
    // Numbers, dates and times
    case eq, ne, lt, le, gt, ge, between
    // Text and numbers
    case oneOf
    // Booleans
    case isTrue, isFalse
    // Lists and maps
    case hasElement, hasKey, anyElementContains, isEmptyCollection, isNotEmptyCollection, elementCount
    // Every type
    case isNull, isNotNull

    public var id: String { rawValue }

    /// Label for the operator picker.
    public var title: String {
        switch self {
        case .contains: "contains"
        case .notContains: "does not contain"
        case .equals: "equals"
        case .notEquals: "does not equal"
        case .beginsWith: "begins with"
        case .endsWith: "ends with"
        case .matchesRegex: "matches regex"
        case .eq: "=  equals"
        case .ne: "≠  not equal"
        case .lt: "<  less than"
        case .le: "≤  at most"
        case .gt: ">  greater than"
        case .ge: "≥  at least"
        case .between: "x..y  between (inclusive)"
        case .oneOf: "is one of"
        case .isTrue: "is true"
        case .isFalse: "is false"
        case .hasElement: "has element"
        case .hasKey: "has key"
        case .anyElementContains: "an element contains"
        case .isEmptyCollection: "is empty"
        case .isNotEmptyCollection: "is not empty"
        case .elementCount: "number of elements"
        case .isNull: "is NULL"
        case .isNotNull: "is not NULL"
        }
    }

    /// Compact form for filter chips.
    public var shortTitle: String {
        switch self {
        case .eq: "="
        case .ne: "≠"
        case .lt: "<"
        case .le: "≤"
        case .gt: ">"
        case .ge: "≥"
        case .between: "∈"
        default: title
        }
    }

    public var needsOperand: Bool {
        switch self {
        case .isTrue, .isFalse, .isNull, .isNotNull, .isEmptyCollection, .isNotEmptyCollection: false
        default: true
        }
    }

    /// True for the operators on text where "ignore case" is meaningful.
    public var isTextOperator: Bool {
        switch self {
        case .contains, .notContains, .equals, .notEquals, .beginsWith, .endsWith, .matchesRegex: true
        case .hasElement, .hasKey, .anyElementContains: true
        default: false
        }
    }
}

// MARK: - Domains

/// How a field's values are compared. Decides which operators are offered and how the operand is parsed.
public enum FilterDomain: Sendable, Hashable {
    case text
    /// Integers, unsigned integers, floating point and decimals. `float32` marks FLOAT columns: their values
    /// are 32 bit, so operands are rounded to 32 bit before comparing (`= 0.1` finds a stored 0.1).
    case number(float32: Bool)
    case boolean
    case date
    case timestamp(TimeUnit)
    case time(TimeUnit)
    /// LIST fields (`isMap` false) and MAP fields.
    case collection(isMap: Bool)

    public var operators: [FilterOperator] {
        switch self {
        case .text:
            return [.contains, .notContains, .equals, .notEquals, .beginsWith, .endsWith, .oneOf, .matchesRegex, .isNull, .isNotNull]
        case .number, .date, .timestamp, .time:
            return [.eq, .ne, .lt, .le, .gt, .ge, .between, .oneOf, .isNull, .isNotNull]
        case .boolean:
            return [.isTrue, .isFalse, .isNull, .isNotNull]
        case .collection(let isMap):
            return [isMap ? .hasKey : .hasElement, .anyElementContains, .isEmptyCollection, .isNotEmptyCollection,
                    .elementCount, .isNull, .isNotNull]
        }
    }

    public var isText: Bool {
        switch self {
        case .text: return true
        default: return false
        }
    }

    /// Example operand for the value field.
    public func placeholder(for op: FilterOperator) -> String {
        switch op {
        case .elementCount:
            return "3, or a range such as 1..5"
        case .hasElement, .hasKey, .anyElementContains:
            return "text"
        case .matchesRegex:
            return "^prefix.*"
        case .oneOf:
            switch self {
            case .text: return "DE, AT, CH"
            case .date: return "2024-01-01, 2024-02-01"
            default: return "1, 3, 5"
            }
        case .between:
            switch self {
            case .date: return "2024-01-01..2024-03-31"
            case .timestamp: return "2024-01-01..2024-01-31 12:00"
            case .time: return "08:00..17:30"
            default: return "1..3"
            }
        default:
            switch self {
            case .text: return "text"
            case .number: return "42"
            case .boolean: return ""
            case .date: return "2024-05-01"
            case .timestamp: return "2024-05-01 12:30:00"
            case .time: return "12:30:00"
            case .collection: return ""
            }
        }
    }
}

extension ColumnDescriptor {
    /// nil for fields that cannot be filtered on their own (map keys, which are part of their map field).
    public var filterDomain: FilterDomain? {
        guard isReadable else { return nil }
        if isRepeated { return .collection(isMap: mapKeyColumn != nil) }
        switch logicalType {
        case .string, .enumeration, .json, .uuid, .bson: return .text
        case .integer, .decimal: return .number(float32: false)
        case .date: return .date
        case .time(let unit): return .time(unit)
        case .timestamp(let unit, _): return .timestamp(unit)
        case .list, .map: return nil
        case .unannotated, .unknown: break
        }
        switch physicalType {
        case .boolean: return .boolean
        case .int32, .int64, .double: return .number(float32: false)
        case .float: return .number(float32: true)
        case .int96: return .timestamp(.nanos)
        case .byteArray, .fixedLenByteArray: return .text
        }
    }
}

// MARK: - Filter

public struct FilterError: Error, LocalizedError, Sendable {
    public let message: String
    init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// One condition on one field, e.g. `age >= 18` or `name contains "foo"`.
/// Nulls never match, except with `isNull`. All filters of a table are combined with AND.
public struct ColumnFilter: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var columnID: Int
    public var op: FilterOperator
    /// Raw text as typed. Parsing depends on the field type, see `validationError(for:)`.
    public var operand: String
    /// Only used by text operators.
    public var ignoreCase: Bool

    public init(columnID: Int, op: FilterOperator, operand: String = "", ignoreCase: Bool = true, id: UUID = UUID()) {
        self.id = id
        self.columnID = columnID
        self.op = op
        self.operand = operand
        self.ignoreCase = ignoreCase
    }

    /// nil when the filter can be applied to `column`, otherwise a message for the user.
    public func validationError(for column: ColumnDescriptor) -> String? {
        do {
            _ = try makeTest(for: column)
            return nil
        } catch let error as FilterError {
            return error.message
        } catch {
            return error.localizedDescription
        }
    }

    /// Text for a filter chip, e.g. `age ≥ 18`.
    public func summary(columnName: String) -> String {
        var text = "\(columnName) \(op.shortTitle)"
        if op.needsOperand {
            let value = operand.trimmingCharacters(in: .whitespacesAndNewlines)
            text += op.isTextOperator ? " “\(operand)”" : " \(value)"
        }
        if op.isTextOperator, !ignoreCase { text += " (case-sensitive)" }
        return text
    }

    /// "Show only rows with this value" (or, negated, "hide rows with this value") for a cell's context menu.
    /// nil when no sensible filter exists for the value.
    public static func equality(column: ColumnDescriptor, value: CellValue, negated: Bool) -> ColumnFilter? {
        guard let domain = column.filterDomain else { return nil }
        let filter: ColumnFilter
        switch value {
        case .null:
            filter = ColumnFilter(columnID: column.id, op: negated ? .isNotNull : .isNull)
        case .bool(let flag):
            filter = ColumnFilter(columnID: column.id, op: (flag != negated) ? .isTrue : .isFalse)
        case .bytes(let bytes) where bytes.count > 32:
            return nil  // the display text is truncated, so it cannot be matched exactly
        default:
            let op: FilterOperator
            switch domain {
            case .text: op = negated ? .notEquals : .equals
            default: op = negated ? .ne : .eq
            }
            filter = ColumnFilter(columnID: column.id, op: op, operand: value.displayString, ignoreCase: false)
        }
        return filter.validationError(for: column) == nil ? filter : nil
    }
}

// MARK: - Applying filters

/// Everything needed to evaluate one filter. Sendable, so it can be handed to a background task.
public struct FilterInput: Sendable {
    public let filter: ColumnFilter
    public let column: ColumnDescriptor
    public let values: [CellValue]

    public init(filter: ColumnFilter, column: ColumnDescriptor, values: [CellValue]) {
        self.filter = filter
        self.column = column
        self.values = values
    }
}

extension ColumnFilter {
    /// `mask[row]` is true when the row passes every filter.
    public static func mask(_ inputs: [FilterInput], rowCount: Int) -> [Bool] {
        var mask = [Bool](repeating: true, count: rowCount)
        for input in inputs {
            guard let test = try? input.filter.makeTest(for: input.column) else { continue }
            let values = input.values
            for row in 0..<min(rowCount, values.count) where mask[row] {
                if !test(values[row]) { mask[row] = false }
            }
        }
        return mask
    }

    typealias CellTest = (CellValue) -> Bool

    // MARK: Compiling

    func makeTest(for column: ColumnDescriptor) throws -> CellTest {
        guard let domain = column.filterDomain else {
            throw FilterError("This field can't be filtered.")
        }
        guard domain.operators.contains(op) else {
            throw FilterError("“\(op.title)” doesn't apply to \(column.shortTypeName) fields.")
        }
        switch op {
        case .isNull:
            return { $0.isNull }
        case .isNotNull:
            return { !$0.isNull }
        case .isTrue:
            return { value in
                if case .bool(let flag) = value { return flag }
                return false
            }
        case .isFalse:
            return { value in
                if case .bool(let flag) = value { return !flag }
                return false
            }
        default:
            break
        }
        switch domain {
        case .text: return try textTest()
        case .number(let float32): return try numberTest(float32: float32)
        case .date, .timestamp, .time: return try temporalTest(domain: domain)
        case .boolean: throw FilterError("“\(op.title)” doesn't apply to boolean fields.")
        case .collection: return try collectionTest()
        }
    }

    // MARK: Text

    static func text(of value: CellValue) -> String? {
        switch value {
        case .null: return nil
        case .string(let s): return s
        default: return value.displayString
        }
    }

    static func splitList(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func textTest() throws -> CellTest {
        let query = operand
        if query.isEmpty, op != .equals, op != .notEquals {
            throw FilterError("Enter a value.")
        }
        var base: String.CompareOptions = []
        if ignoreCase { base.insert(.caseInsensitive) }
        let options = base
        var anchored = options
        anchored.insert(.anchored)
        let startsWithOptions = anchored
        anchored.insert(.backwards)
        let endsWithOptions = anchored

        switch op {
        case .contains:
            return { value in
                guard let s = Self.text(of: value) else { return false }
                return s.range(of: query, options: options) != nil
            }
        case .notContains:
            return { value in
                guard let s = Self.text(of: value) else { return false }
                return s.range(of: query, options: options) == nil
            }
        case .equals:
            return { value in
                guard let s = Self.text(of: value) else { return false }
                return s.compare(query, options: options) == .orderedSame
            }
        case .notEquals:
            return { value in
                guard let s = Self.text(of: value) else { return false }
                return s.compare(query, options: options) != .orderedSame
            }
        case .beginsWith:
            return { value in
                guard let s = Self.text(of: value) else { return false }
                return s.range(of: query, options: startsWithOptions) != nil
            }
        case .endsWith:
            return { value in
                guard let s = Self.text(of: value) else { return false }
                return s.range(of: query, options: endsWithOptions) != nil
            }
        case .oneOf:
            let items = Self.splitList(query)
            if items.isEmpty { throw FilterError("Enter one or more values separated by commas.") }
            if ignoreCase {
                let set = Set(items.map { $0.lowercased() })
                return { value in
                    guard let s = Self.text(of: value) else { return false }
                    return set.contains(s.lowercased())
                }
            }
            let set = Set(items)
            return { value in
                guard let s = Self.text(of: value) else { return false }
                return set.contains(s)
            }
        case .matchesRegex:
            let regex: NSRegularExpression
            do {
                regex = try NSRegularExpression(pattern: query, options: ignoreCase ? [.caseInsensitive] : [])
            } catch {
                throw FilterError("Not a valid regular expression.")
            }
            return { value in
                guard let s = Self.text(of: value) else { return false }
                return regex.firstMatch(in: s, options: [], range: NSRange(location: 0, length: s.utf16.count)) != nil
            }
        default:
            throw FilterError("“\(op.title)” doesn't apply to text fields.")
        }
    }

    // MARK: Lists and maps

    private func collectionTest() throws -> CellTest {
        func elements(_ value: CellValue) -> [CellValue]? {
            switch value {
            case .list(let items): return items
            case .map(let keys, _): return keys
            default: return nil
            }
        }
        func everything(_ value: CellValue) -> [CellValue]? {
            switch value {
            case .list(let items): return items
            case .map(let keys, let values): return keys + values
            default: return nil
            }
        }
        switch op {
        case .isEmptyCollection:
            return { $0.elementCount == 0 }
        case .isNotEmptyCollection:
            return { ($0.elementCount ?? 0) > 0 }
        case .hasElement, .hasKey:
            if operand.isEmpty { throw FilterError("Enter a value.") }
            let query = operand
            let options: String.CompareOptions = ignoreCase ? [.caseInsensitive] : []
            return { value in
                guard let items = elements(value) else { return false }
                return items.contains { item in
                    guard let s = Self.text(of: item) else { return false }
                    return s.compare(query, options: options) == .orderedSame
                }
            }
        case .anyElementContains:
            if operand.isEmpty { throw FilterError("Enter a value.") }
            let query = operand
            let options: String.CompareOptions = ignoreCase ? [.caseInsensitive] : []
            return { value in
                guard let items = everything(value) else { return false }
                return items.contains { item in
                    guard let s = Self.text(of: item) else { return false }
                    return s.range(of: query, options: options) != nil
                }
            }
        case .elementCount:
            let text = operand.trimmingCharacters(in: .whitespacesAndNewlines)
            func count(_ t: String) throws -> Int {
                guard let n = Int(t), n >= 0 else { throw FilterError("“\(t)” is not a number of elements.") }
                return n
            }
            var low = 0
            var high = Int.max
            if let parts = Self.splitRange(text) {
                if parts.lo.isEmpty, parts.hi.isEmpty { throw FilterError("Enter at least one end of the range.") }
                if !parts.lo.isEmpty { low = try count(parts.lo) }
                if !parts.hi.isEmpty { high = try count(parts.hi) }
                if low > high { throw FilterError("The range starts after it ends.") }
            } else {
                low = try count(text)
                high = low
            }
            let lo = low
            let hi = high
            return { value in
                guard let n = value.elementCount else { return false }
                return n >= lo && n <= hi
            }
        default:
            throw FilterError("“\(op.title)” doesn't apply to list or map fields.")
        }
    }

    // MARK: Ranges and lists (shared by numbers and temporal values)

    /// Splits `lo..hi`, `lo...hi` or `lo…hi`. Either side may be empty (open range).
    static func splitRange(_ text: String) -> (lo: String, hi: String)? {
        for separator in ["...", "..", "…"] {
            if let r = text.range(of: separator, options: .literal) {
                let lo = String(text[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let hi = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (lo, hi)
            }
        }
        return nil
    }

    // MARK: Numbers

    enum Number {
        case int(Int64)
        case uint(UInt64)
        case double(Double)

        var asDouble: Double {
            switch self {
            case .int(let i): return Double(i)
            case .uint(let u): return Double(u)
            case .double(let d): return d
            }
        }

        var cell: CellValue {
            switch self {
            case .int(let i): return .int(i)
            case .uint(let u): return .uint(u)
            case .double(let d): return .double(d)
            }
        }
    }

    private static func isDigit(_ c: Character) -> Bool {
        guard let a = c.asciiValue else { return false }
        return a >= 48 && a <= 57
    }

    /// `[+-]digits[.digits][e[+-]digits]` or `[+-].digits[...]`. Stricter than `Double(_:)`, which would also
    /// accept hex floats, "inf" and "nan".
    static func isPlainNumber(_ text: String) -> Bool {
        let chars = Array(text)
        let n = chars.count
        var i = 0
        if i < n, chars[i] == "+" || chars[i] == "-" { i += 1 }
        var integerDigits = 0
        while i < n, isDigit(chars[i]) {
            i += 1
            integerDigits += 1
        }
        var fractionDigits = 0
        if i < n, chars[i] == "." {
            i += 1
            while i < n, isDigit(chars[i]) {
                i += 1
                fractionDigits += 1
            }
            if fractionDigits == 0 { return false }
        }
        if integerDigits == 0, fractionDigits == 0 { return false }
        if i < n, chars[i] == "e" || chars[i] == "E" {
            i += 1
            if i < n, chars[i] == "+" || chars[i] == "-" { i += 1 }
            var exponentDigits = 0
            while i < n, isDigit(chars[i]) {
                i += 1
                exponentDigits += 1
            }
            if exponentDigits == 0 { return false }
        }
        return i == n
    }

    static func parseNumber(_ text: String, float32: Bool) -> Number? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isPlainNumber(t) else { return nil }
        var number: Number
        if let i = Int64(t) {
            number = .int(i)
        } else if let u = UInt64(t) {
            number = .uint(u)
        } else {
            var normalized = t
            if normalized.hasPrefix(".") {
                normalized = "0" + normalized
            } else if normalized.hasPrefix("-.") || normalized.hasPrefix("+.") {
                normalized.insert("0", at: normalized.index(after: normalized.startIndex))
            }
            guard let d = Double(normalized), d.isFinite else { return nil }
            number = .double(d)
        }
        if float32 {
            let rounded = Double(Float(number.asDouble))
            guard rounded.isFinite else { return nil }  // beyond the range of a 32-bit float
            number = .double(rounded)
        }
        return number
    }

    private static func order<T: Comparable>(_ x: T, _ y: T) -> Int {
        if x < y { return -1 }
        if x > y { return 1 }
        return 0
    }

    /// Three-way comparison of a cell with an operand. nil when unordered (NaN) or not numeric.
    static func compare(_ cell: CellValue, to n: Number) -> Int? {
        switch (cell, n) {
        case (.int(let x), .int(let y)):
            return order(x, y)
        case (.int(let x), .uint(let y)):
            return x < 0 ? -1 : order(UInt64(x), y)
        case (.uint(let x), .int(let y)):
            return y < 0 ? 1 : order(x, UInt64(y))
        case (.uint(let x), .uint(let y)):
            return order(x, y)
        default:
            let a: Double
            switch cell {
            case .int(let x): a = Double(x)
            case .uint(let x): a = Double(x)
            case .float(let x): a = Double(x)
            case .double(let x): a = x
            case .decimal(let x, _): a = x
            default: return nil
            }
            let b = n.asDouble
            if a.isNaN || b.isNaN { return nil }
            return order(a, b)
        }
    }

    private func numberTest(float32: Bool) throws -> CellTest {
        func parse(_ text: String) throws -> Number {
            guard let n = Self.parseNumber(text, float32: float32) else {
                throw FilterError("“\(text.trimmingCharacters(in: .whitespacesAndNewlines))” is not a number.")
            }
            return n
        }
        let comparison = op
        switch op {
        case .eq, .ne, .lt, .le, .gt, .ge:
            let n = try parse(operand)
            return { value in
                if value.isNull { return false }
                guard let c = Self.compare(value, to: n) else { return comparison == .ne }
                switch comparison {
                case .eq: return c == 0
                case .ne: return c != 0
                case .lt: return c < 0
                case .le: return c <= 0
                case .gt: return c > 0
                case .ge: return c >= 0
                default: return false
                }
            }
        case .between:
            guard let parts = Self.splitRange(operand) else {
                throw FilterError("Enter a range such as 1..3 (use 1.. or ..3 for open ranges).")
            }
            var lo: Number?
            var hi: Number?
            if !parts.lo.isEmpty { lo = try parse(parts.lo) }
            if !parts.hi.isEmpty { hi = try parse(parts.hi) }
            if lo == nil, hi == nil { throw FilterError("Enter at least one end of the range.") }
            if let l = lo, let h = hi, (Self.compare(l.cell, to: h) ?? 0) > 0 {
                throw FilterError("The range starts after it ends.")
            }
            let low = lo
            let high = hi
            return { value in
                if value.isNull { return false }
                if let l = low {
                    guard let c = Self.compare(value, to: l), c >= 0 else { return false }
                }
                if let h = high {
                    guard let c = Self.compare(value, to: h), c <= 0 else { return false }
                }
                return true
            }
        case .oneOf:
            let items = Self.splitList(operand)
            if items.isEmpty { throw FilterError("Enter one or more numbers separated by commas.") }
            var numbers: [Number] = []
            for item in items { numbers.append(try parse(item)) }
            let list = numbers
            return { value in
                if value.isNull { return false }
                return list.contains { Self.compare(value, to: $0) == 0 }
            }
        default:
            throw FilterError("“\(op.title)” doesn't apply to number fields.")
        }
    }

    // MARK: Dates, timestamps and times

    /// Closed interval of epoch values (days, or time units of the field).
    /// A date without a time stands for the whole day, `12:30` for the whole minute, and so on.
    struct Span {
        var lo: Int64
        var hi: Int64
    }

    static func temporalValue(_ value: CellValue) -> Int64? {
        switch value {
        case .date(let days): return Int64(days)
        case .timestamp(let v, _): return v
        case .time(let v, _): return v
        default: return nil
        }
    }

    private func temporalTest(domain: FilterDomain) throws -> CellTest {
        let comparison = op
        switch op {
        case .eq, .ne, .lt, .le, .gt, .ge:
            let span = try Self.parseTemporal(operand, domain: domain)
            return { value in
                guard let x = Self.temporalValue(value) else { return false }
                switch comparison {
                case .eq: return x >= span.lo && x <= span.hi
                case .ne: return x < span.lo || x > span.hi
                case .lt: return x < span.lo
                case .le: return x <= span.hi
                case .gt: return x > span.hi
                case .ge: return x >= span.lo
                default: return false
                }
            }
        case .between:
            guard let parts = Self.splitRange(operand) else {
                throw FilterError("Enter a range such as \(domain.placeholder(for: .between)) (open ends are allowed).")
            }
            var lo: Int64?
            var hi: Int64?
            if !parts.lo.isEmpty { lo = try Self.parseTemporal(parts.lo, domain: domain).lo }
            if !parts.hi.isEmpty { hi = try Self.parseTemporal(parts.hi, domain: domain).hi }
            if lo == nil, hi == nil { throw FilterError("Enter at least one end of the range.") }
            if let l = lo, let h = hi, l > h { throw FilterError("The range starts after it ends.") }
            let low = lo
            let high = hi
            return { value in
                guard let x = Self.temporalValue(value) else { return false }
                if let l = low, x < l { return false }
                if let h = high, x > h { return false }
                return true
            }
        case .oneOf:
            let items = Self.splitList(operand)
            if items.isEmpty { throw FilterError("Enter one or more values separated by commas.") }
            var spans: [Span] = []
            for item in items { spans.append(try Self.parseTemporal(item, domain: domain)) }
            let list = spans
            return { value in
                guard let x = Self.temporalValue(value) else { return false }
                return list.contains { x >= $0.lo && x <= $0.hi }
            }
        default:
            throw FilterError("“\(op.title)” doesn't apply to this field.")
        }
    }

    private static func overflow() -> FilterError {
        FilterError("That date is outside the range this field can store.")
    }

    private static func multiply(_ a: Int64, _ b: Int64) throws -> Int64 {
        let result = a.multipliedReportingOverflow(by: b)
        if result.overflow { throw overflow() }
        return result.partialValue
    }

    private static func add(_ a: Int64, _ b: Int64) throws -> Int64 {
        let result = a.addingReportingOverflow(b)
        if result.overflow { throw overflow() }
        return result.partialValue
    }

    /// Digits only (no sign, no spaces).
    private static func digits(_ text: Substring, maxLength: Int) -> Int? {
        guard !text.isEmpty, text.count <= maxLength else { return nil }
        var value = 0
        for ch in text {
            guard let d = ch.asciiValue, d >= 48, d <= 57 else { return nil }
            value = value * 10 + Int(d - 48)
        }
        return value
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        if month == 2 { return leap ? 29 : 28 }
        let table = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return table[month - 1]
    }

    /// Days since 1970-01-01 (Howard Hinnant's algorithm).
    static func daysFromCivil(year: Int64, month: Int64, day: Int64) -> Int64 {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = month > 2 ? month - 3 : month + 9
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func parseDate(_ text: String) -> Int64? {
        let p = text.split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 3, p[0].count == 4,
            let y = digits(p[0], maxLength: 4),
            let m = digits(p[1], maxLength: 2),
            let d = digits(p[2], maxLength: 2)
        else { return nil }
        guard y >= 1, m >= 1, m <= 12, d >= 1, d <= daysInMonth(year: y, month: m) else { return nil }
        return daysFromCivil(year: Int64(y), month: Int64(m), day: Int64(d))
    }

    /// Parses an operand for a date, timestamp or time field into the interval it stands for.
    static func parseTemporal(_ text: String, domain: FilterDomain) throws -> Span {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { throw FilterError("Enter a value.") }

        let unit: TimeUnit
        let withDate: Bool
        switch domain {
        case .date:
            guard let days = parseDate(t) else { throw FilterError("Use the format YYYY-MM-DD.") }
            return Span(lo: days, hi: days)
        case .timestamp(let u):
            unit = u
            withDate = true
        case .time(let u):
            unit = u
            withDate = false
        default:
            throw FilterError("This field has no date or time.")
        }

        // Accept "2024-05-01 12:30:00", "2024-05-01T12:30:00" and a trailing "Z" (values are shown in UTC).
        var s = t
        if s.hasSuffix("Z") || s.hasSuffix("z") { s.removeLast() }
        if withDate { s = s.replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "t", with: " ") }
        let parts = s.split(separator: " ").map(String.init)

        var days: Int64 = 0
        var timeText: String?
        if withDate {
            guard parts.count == 1 || parts.count == 2, let d = parseDate(parts[0]) else {
                throw FilterError("Use the format YYYY-MM-DD or YYYY-MM-DD HH:MM:SS.")
            }
            days = d
            if parts.count == 2 { timeText = parts[1] }
        } else {
            guard parts.count == 1 else { throw FilterError("Use the format HH:MM:SS.") }
            timeText = parts[0]
        }

        let perSecond = unit.unitsPerSecond
        let base = try multiply(try multiply(days, 86_400), perSecond)

        guard let timeText else {
            // Date only: the whole day.
            let width = try multiply(86_400, perSecond)
            let end = try add(base, width - 1)
            return Span(lo: base, hi: end)
        }

        let fields = timeText.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2 || fields.count == 3,
            let hour = digits(fields[0], maxLength: 2), hour <= 23,
            let minute = digits(fields[1], maxLength: 2), minute <= 59
        else {
            throw FilterError("Use the format HH:MM, HH:MM:SS or HH:MM:SS.fff.")
        }

        var seconds = 0
        var fractionDigits = 0
        var fraction = 0
        var precision = 0  // 0 = minute, 1 = second, 2 = fraction
        if fields.count == 3 {
            let secParts = fields[2].split(separator: ".", omittingEmptySubsequences: false)
            guard secParts.count <= 2, let sec = digits(secParts[0], maxLength: 2), sec <= 59 else {
                throw FilterError("Use the format HH:MM:SS or HH:MM:SS.fff.")
            }
            seconds = sec
            precision = 1
            if secParts.count == 2 {
                guard let f = digits(secParts[1], maxLength: 9) else {
                    throw FilterError("Use the format HH:MM:SS.fff.")
                }
                fractionDigits = secParts[1].count
                fraction = f
                precision = 2
            }
        }

        let secondsOfDay = Int64(hour * 3600 + minute * 60 + seconds)
        var lo = try add(base, try multiply(secondsOfDay, perSecond))
        let width: Int64
        switch precision {
        case 0:
            width = try multiply(60, perSecond)
        case 1:
            width = perSecond
        default:
            let unitDigits = unit.fractionDigits
            guard fractionDigits <= unitDigits else {
                throw FilterError("This field stores at most \(unitDigits) fractional digits.")
            }
            var scale: Int64 = 1
            for _ in 0..<(unitDigits - fractionDigits) { scale *= 10 }
            lo = try add(lo, try multiply(Int64(fraction), scale))
            width = scale
        }
        let end = try add(lo, width - 1)
        return Span(lo: lo, hi: end)
    }
}
