import Foundation

/// Rebuilds LIST and MAP cells from a leaf column's repetition and definition levels (record assembly as
/// described in the Dremel paper, for a single column).
///
/// Every entry of a repeated column has a repetition level (0 = a new row starts, k = a new element of the list
/// at nesting depth k) and a definition level (how far down the path is defined). For the repeated field at depth k,
/// `repetitionDefinitionLevels[k - 1]` is the definition level at which that list has an element:
/// one less means the list is empty, anything lower means the list (or something above it) is NULL.
/// This only looks at the repetition structure, so the standard 3-level LIST layout and the older 2-level layouts
/// (Avro, Thrift, protobuf writers) are handled the same way.
enum NestedAssembler {
    static func rows(
        values: [CellValue], definitionLevels def: [UInt32], repetitionLevels rep: [UInt32], column: ColumnDescriptor
    ) throws -> [CellValue] {
        let maxRep = column.maxRepetitionLevel
        let maxDef = column.maxDefinitionLevel
        let present = column.repetitionDefinitionLevels
        guard present.count == maxRep else { throw ParquetError.corrupt("Inconsistent repetition levels in schema") }
        guard def.count == values.count, rep.count == values.count else {
            throw ParquetError.corrupt("Level and value counts differ")
        }
        var i = 0
        let n = values.count

        /// Builds the list at depth `k` (or the leaf value when k > maxRep), starting at entry `i`.
        /// Always consumes at least one entry.
        func build(_ k: Int) -> CellValue {
            if k > maxRep {
                let value: CellValue = Int(def[i]) == maxDef ? values[i] : .null
                i += 1
                return value
            }
            let level = Int(def[i])
            let hasElement = present[k - 1]
            if level < hasElement - 1 {
                i += 1
                return .null
            }
            if level == hasElement - 1 {
                i += 1
                return .list([])
            }
            var elements: [CellValue] = []
            repeat {
                elements.append(build(k + 1))
            } while i < n && Int(rep[i]) == k
            return .list(elements)
        }

        var rows: [CellValue] = []
        while i < n {
            rows.append(build(1))
        }
        return rows
    }

    /// Combines the rows of a MAP's key column and value column into `.map` cells.
    /// The map is the innermost repeated level of both columns; outer lists (a list of maps) are kept.
    static func mergeMap(keys: [CellValue], values: [CellValue], column: ColumnDescriptor) throws -> [CellValue] {
        guard keys.count == values.count else { throw ParquetError.corrupt("Map keys and values have different row counts") }

        func merge(_ k: CellValue, _ v: CellValue, depth: Int) throws -> CellValue {
            switch (k, v) {
            case (.null, _), (_, .null):
                return .null
            case (.list(let ks), .list(let vs)):
                guard ks.count == vs.count else { throw ParquetError.corrupt("Map with unequal numbers of keys and values") }
                if depth == column.maxRepetitionLevel { return .map(keys: ks, values: vs) }
                var merged: [CellValue] = []
                merged.reserveCapacity(ks.count)
                for (a, b) in zip(ks, vs) { merged.append(try merge(a, b, depth: depth + 1)) }
                return .list(merged)
            default:
                throw ParquetError.corrupt("Map keys and values don't line up")
            }
        }

        var out: [CellValue] = []
        out.reserveCapacity(values.count)
        for (k, v) in zip(keys, values) { out.append(try merge(k, v, depth: 1)) }
        return out
    }
}
