import Foundation

/// Per-column overview aggregated over all row groups (used by the schema view).
public struct ColumnSummary: Sendable, Identifiable {
    public var id: Int { column.id }
    public let column: ColumnDescriptor
    public let codecs: [CompressionCodec]
    public let encodings: [Encoding]
    public let compressedSize: Int
    public let uncompressedSize: Int
    public let nullCount: Int64?
    public let minValue: CellValue?
    public let maxValue: CellValue?
}

/// A Parquet file mapped into memory. Column data is decoded lazily, one column at a time.
public struct ParquetFile: Sendable {
    public let url: URL?
    public let metadata: FileMetadata
    public let columns: [ColumnDescriptor]
    public let fileSize: Int
    private let data: Data

    public init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try self.init(data: data, url: url)
    }

    public init(data: Data, url: URL? = nil) throws {
        guard data.count >= 12 else { throw ParquetError.notParquet("File is too small to be a Parquet file.") }
        let head = [UInt8](data.prefix(4))
        let tail = [UInt8](data.suffix(4))
        let par1: [UInt8] = Array("PAR1".utf8)
        guard head == par1 else { throw ParquetError.notParquet("Missing PAR1 magic number at the start of the file.") }
        if tail == Array("PARE".utf8) {
            throw ParquetError.unsupported("Files with encrypted footers are not supported.")
        }
        guard tail == par1 else { throw ParquetError.notParquet("Missing PAR1 magic number at the end of the file.") }

        let lengthBytes = [UInt8](data[(data.count - 8)..<(data.count - 4)])
        let footerLength = Int(readU32(lengthBytes, 0))
        guard footerLength > 0, footerLength + 8 <= data.count - 4 else {
            throw ParquetError.corrupt("Invalid footer length.")
        }
        let footer = [UInt8](data[(data.count - 8 - footerLength)..<(data.count - 8)])
        var metadata = try FileMetadata.parse(footer)
        metadata.footerLength = footerLength

        self.url = url
        self.data = data
        self.fileSize = data.count
        self.metadata = metadata
        self.columns = try ColumnDescriptor.build(from: metadata.schema)
    }

    // MARK: Reading

    /// All values of one column, across all row groups.
    public func readColumn(_ index: Int) throws -> [CellValue] {
        guard columns.indices.contains(index) else { throw ParquetError.corrupt("No such column") }
        var all = [CellValue]()
        all.reserveCapacity(metadata.numRows)
        for g in metadata.rowGroups.indices {
            all.append(contentsOf: try readColumnChunk(rowGroup: g, column: index))
        }
        return all
    }

    /// One cell per row. LIST fields give `.list` cells, MAP fields `.map` cells.
    public func readColumnChunk(rowGroup: Int, column index: Int) throws -> [CellValue] {
        let column = columns[index]
        guard column.isReadable else {
            throw ParquetError.unsupported("Map keys are shown as part of their map field.")
        }
        let rows = try readLeafRows(rowGroup: rowGroup, column: index)
        guard let keyIndex = column.mapKeyColumn else { return rows }
        let keys = try readLeafRows(rowGroup: rowGroup, column: keyIndex)
        return try NestedAssembler.mergeMap(keys: keys, values: rows, column: column)
    }

    /// Rows of one leaf column. Repeated columns are assembled into (nested) lists.
    private func readLeafRows(rowGroup: Int, column index: Int) throws -> [CellValue] {
        let column = columns[index]
        guard metadata.rowGroups.indices.contains(rowGroup),
              metadata.rowGroups[rowGroup].columns.indices.contains(index)
        else { throw ParquetError.corrupt("Missing column chunk") }
        let chunk = metadata.rowGroups[rowGroup].columns[index]

        // Some writers store 0 for "no dictionary page"; only trust positive offsets before the data page.
        var start = chunk.dataPageOffset
        if let dict = chunk.dictionaryPageOffset, dict > 0, dict < start { start = dict }
        let end = start + chunk.totalCompressedSize
        guard start >= 0, end <= data.count else { throw ParquetError.corrupt("Column chunk lies outside the file.") }
        let region = [UInt8](data[start..<end])

        var dictionary: [CellValue]?
        var values = [CellValue]()
        values.reserveCapacity(chunk.numValues)
        // Only for repeated columns: levels of every entry (a row can span pages, so lists are built at the end).
        var definitionLevels = [UInt32]()
        var repetitionLevels = [UInt32]()
        var pos = 0

        while values.count < chunk.numValues {
            guard pos < region.count else { throw ParquetError.corrupt("Column chunk ended before all values were read.") }
            var reader = ThriftReader(region, pos: pos)
            let header = try PageHeader.parse(&reader)
            let bodyStart = reader.pos
            let bodyEnd = bodyStart + header.compressedSize
            guard header.compressedSize >= 0, bodyEnd <= region.count else { throw ParquetError.corrupt("Page exceeds column chunk.") }
            pos = bodyEnd

            switch header.type {
            case 2:  // dictionary page
                let payload = try Decompressor.decompress(
                    region[bodyStart..<bodyEnd], codec: chunk.codec, uncompressedSize: header.uncompressedSize)
                let raw = try PlainDecoder.decode(
                    payload, offset: 0, count: header.numValues, type: column.physicalType,
                    typeLength: column.typeLength, asString: column.decodesAsString)
                dictionary = column.logicalize(raw.values)

            case 0, 3:  // data page v1 / v2
                let page = try decodeDataPage(
                    header: header, body: region[bodyStart..<bodyEnd], codec: chunk.codec,
                    column: column, dictionary: dictionary)
                values.append(contentsOf: page.values)
                if column.isRepeated {
                    guard let def = page.definitionLevels, let rep = page.repetitionLevels else {
                        throw ParquetError.corrupt("Repeated column without levels")
                    }
                    definitionLevels.append(contentsOf: def)
                    repetitionLevels.append(contentsOf: rep)
                }

            default:
                continue  // index pages etc.
            }
        }
        guard column.isRepeated else { return values }
        return try NestedAssembler.rows(
            values: values, definitionLevels: definitionLevels, repetitionLevels: repetitionLevels, column: column)
    }

    /// Values of a data page, one per level entry (`.null` where the entry has no value), plus the levels.
    private struct PageContent {
        var values: [CellValue]
        var definitionLevels: [UInt32]?
        var repetitionLevels: [UInt32]?
    }

    private func decodeDataPage(
        header: PageHeader, body: ArraySlice<UInt8>, codec: CompressionCodec,
        column: ColumnDescriptor, dictionary: [CellValue]?
    ) throws -> PageContent {
        let numValues = header.numValues
        let payload: [UInt8]
        var defLevels: [UInt32]?
        var repLevels: [UInt32]?
        var valuesOffset = 0

        if header.type == 0 {
            // v1: everything (levels + values) is compressed together.
            // Repetition levels come first, then definition levels, each with a 4-byte length.
            payload = try Decompressor.decompress(body, codec: codec, uncompressedSize: header.uncompressedSize)
            if column.maxRepetitionLevel > 0 {
                guard payload.count >= valuesOffset + 4 else { throw ParquetError.corrupt("Page too short for levels") }
                let levelLength = Int(readU32(payload, valuesOffset))
                let start = valuesOffset + 4
                guard start + levelLength <= payload.count else { throw ParquetError.corrupt("Repetition levels truncated") }
                repLevels = try RLEHybrid.decode(
                    payload, offset: start, end: start + levelLength,
                    bitWidth: RLEHybrid.bitWidth(forMaxLevel: column.maxRepetitionLevel), count: numValues)
                valuesOffset = start + levelLength
            }
            if column.maxDefinitionLevel > 0 {
                guard payload.count >= valuesOffset + 4 else { throw ParquetError.corrupt("Page too short for levels") }
                let levelLength = Int(readU32(payload, valuesOffset))
                let start = valuesOffset + 4
                guard start + levelLength <= payload.count else { throw ParquetError.corrupt("Definition levels truncated") }
                defLevels = try RLEHybrid.decode(
                    payload, offset: start, end: start + levelLength,
                    bitWidth: RLEHybrid.bitWidth(forMaxLevel: column.maxDefinitionLevel), count: numValues)
                valuesOffset = start + levelLength
            }
        } else {
            // v2: levels are stored uncompressed in front; only the values section may be compressed.
            let levelBytes = header.repetitionLevelsByteLength + header.definitionLevelsByteLength
            guard levelBytes <= body.count else { throw ParquetError.corrupt("Levels exceed page size") }
            let all = Array(body)
            if column.maxRepetitionLevel > 0 {
                repLevels = try RLEHybrid.decode(
                    all, offset: 0, end: header.repetitionLevelsByteLength,
                    bitWidth: RLEHybrid.bitWidth(forMaxLevel: column.maxRepetitionLevel), count: numValues)
            }
            if column.maxDefinitionLevel > 0 {
                let defStart = header.repetitionLevelsByteLength
                defLevels = try RLEHybrid.decode(
                    all, offset: defStart, end: defStart + header.definitionLevelsByteLength,
                    bitWidth: RLEHybrid.bitWidth(forMaxLevel: column.maxDefinitionLevel), count: numValues)
            }
            let valuesSection = body[(body.startIndex + levelBytes)...]
            if header.isCompressed {
                payload = try Decompressor.decompress(
                    valuesSection, codec: codec, uncompressedSize: header.uncompressedSize - levelBytes)
            } else {
                payload = Array(valuesSection)
            }
            valuesOffset = 0
        }

        let nonNull: Int
        if let defLevels {
            let maxDef = UInt32(column.maxDefinitionLevel)
            nonNull = defLevels.reduce(0) { $0 + ($1 == maxDef ? 1 : 0) }
        } else {
            nonNull = numValues
        }

        let decoded = try decodeValues(
            encoding: Encoding(rawValue: header.encoding), payload: payload, offset: valuesOffset,
            count: nonNull, column: column, dictionary: dictionary)

        guard let defLevels else {
            return PageContent(values: decoded, definitionLevels: nil, repetitionLevels: repLevels)
        }
        let maxDef = UInt32(column.maxDefinitionLevel)
        var result = [CellValue]()
        result.reserveCapacity(numValues)
        var next = 0
        for level in defLevels {
            if level == maxDef {
                result.append(decoded[next])
                next += 1
            } else {
                result.append(.null)
            }
        }
        return PageContent(values: result, definitionLevels: defLevels, repetitionLevels: repLevels)
    }

    private func decodeValues(
        encoding: Encoding?, payload: [UInt8], offset: Int, count: Int,
        column: ColumnDescriptor, dictionary: [CellValue]?
    ) throws -> [CellValue] {
        if count == 0 { return [] }
        guard let encoding else { throw ParquetError.unsupported("Unknown value encoding") }

        switch encoding {
        case .plain:
            let raw = try PlainDecoder.decode(
                payload, offset: offset, count: count, type: column.physicalType,
                typeLength: column.typeLength, asString: column.decodesAsString)
            return column.logicalize(raw.values)

        case .plainDictionary, .rleDictionary:
            guard let dictionary else { throw ParquetError.corrupt("Dictionary-encoded page without dictionary") }
            guard offset < payload.count else { throw ParquetError.corrupt("Dictionary indices missing") }
            let bitWidth = Int(payload[offset])
            let indices = try RLEHybrid.decode(
                payload, offset: offset + 1, end: payload.count, bitWidth: bitWidth, count: count)
            var out = [CellValue]()
            out.reserveCapacity(count)
            for i in indices {
                guard Int(i) < dictionary.count else { throw ParquetError.corrupt("Dictionary index out of range") }
                out.append(dictionary[Int(i)])
            }
            return out

        case .rle where column.physicalType == .boolean:
            guard offset + 4 <= payload.count else { throw ParquetError.corrupt("RLE boolean data truncated") }
            let length = Int(readU32(payload, offset))
            let bits = try RLEHybrid.decode(
                payload, offset: offset + 4, end: min(payload.count, offset + 4 + length), bitWidth: 1, count: count)
            return bits.map { CellValue.bool($0 != 0) }

        case .deltaBinaryPacked:
            let (ints, _) = try DeltaDecoder.decodeBinaryPacked(payload, offset: offset, count: count)
            let raw: [CellValue] =
                column.physicalType == .int32
                ? ints.map { CellValue.int(Int64(Int32(truncatingIfNeeded: $0))) }
                : ints.map { CellValue.int($0) }
            return column.logicalize(raw)

        case .deltaLengthByteArray:
            let (items, _) = try DeltaDecoder.decodeLengthByteArray(payload, offset: offset, count: count)
            return column.logicalize(items.map { column.stringIfNeeded(CellValue.bytes($0)) })

        case .deltaByteArray:
            let items = try DeltaDecoder.decodeByteArray(payload, offset: offset, count: count)
            return column.logicalize(items.map { column.stringIfNeeded(CellValue.bytes($0)) })

        case .byteStreamSplit:
            let raw = try ByteStreamSplit.decode(
                payload, offset: offset, count: count, type: column.physicalType, typeLength: column.typeLength)
            return column.logicalize(raw)

        case .rle, .bitPacked:
            throw ParquetError.unsupported("Value encoding \(encoding.displayName) is not supported for \(column.physicalType.displayName)")
        }
    }

    // MARK: Statistics & summaries

    /// Decodes a min/max statistic (stored as a single PLAIN value without length prefix).
    public func statisticValue(_ bytes: [UInt8], column: ColumnDescriptor) -> CellValue? {
        switch column.physicalType {
        case .boolean:
            return .bool((bytes.first ?? 0) != 0)
        case .int32:
            guard bytes.count >= 4 else { return nil }
            return column.logicalize(.int(Int64(Int32(bitPattern: readU32(bytes, 0)))))
        case .int64:
            guard bytes.count >= 8 else { return nil }
            return column.logicalize(.int(Int64(bitPattern: readU64(bytes, 0))))
        case .float:
            guard bytes.count >= 4 else { return nil }
            return .float(Float(bitPattern: readU32(bytes, 0)))
        case .double:
            guard bytes.count >= 8 else { return nil }
            return .double(Double(bitPattern: readU64(bytes, 0)))
        case .int96:
            return nil
        case .byteArray, .fixedLenByteArray:
            return column.logicalize(column.stringIfNeeded(.bytes(bytes)))
        }
    }

    public func columnSummaries() -> [ColumnSummary] {
        columns.map { column in
            let chunks = metadata.rowGroups.compactMap { $0.columns.indices.contains(column.id) ? $0.columns[column.id] : nil }
            var codecs: [CompressionCodec] = []
            var encodings: [Encoding] = []
            var nulls: Int64? = 0
            var minV: CellValue?
            var maxV: CellValue?
            for chunk in chunks {
                if !codecs.contains(chunk.codec) { codecs.append(chunk.codec) }
                for e in chunk.encodings where !encodings.contains(e) { encodings.append(e) }
                if let n = chunk.statistics?.nullCount { nulls = nulls.map { $0 + n } } else { nulls = nil }
                if let bytes = chunk.statistics?.minValue, let v = statisticValue(bytes, column: column) {
                    if minV == nil || CellValue.compare(v, minV!) < 0 { minV = v }
                }
                if let bytes = chunk.statistics?.maxValue, let v = statisticValue(bytes, column: column) {
                    if maxV == nil || CellValue.compare(v, maxV!) > 0 { maxV = v }
                }
            }
            return ColumnSummary(
                column: column, codecs: codecs, encodings: encodings,
                compressedSize: chunks.reduce(0) { $0 + $1.totalCompressedSize },
                uncompressedSize: chunks.reduce(0) { $0 + $1.totalUncompressedSize },
                nullCount: nulls, minValue: minV, maxValue: maxV)
        }
    }
}

extension ColumnDescriptor {
    /// Delta byte-array encodings produce raw bytes; turn them into strings for string-typed columns.
    func stringIfNeeded(_ v: CellValue) -> CellValue {
        guard decodesAsString, case .bytes(let b) = v else { return v }
        return .string(String(decoding: b, as: UTF8.self))
    }
}
