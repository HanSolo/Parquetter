import Foundation

// MARK: - Little-endian helpers

@inline(__always)
func readU32(_ b: [UInt8], _ o: Int) -> UInt32 {
    var v: UInt32 = 0
    v |= UInt32(b[o])
    v |= UInt32(b[o + 1]) << 8
    v |= UInt32(b[o + 2]) << 16
    v |= UInt32(b[o + 3]) << 24
    return v
}

@inline(__always)
func readU64(_ b: [UInt8], _ o: Int) -> UInt64 {
    var v: UInt64 = 0
    for i in 0..<8 { v |= UInt64(b[o + i]) << UInt64(8 * i) }
    return v
}

enum BitPacking {
    /// Reads `width` (0...64) bits starting at `bitPos`. The caller guarantees the range is inside `b`.
    @inline(__always)
    static func read(_ b: [UInt8], bitPos: Int, width: Int) -> UInt64 {
        var result : UInt64 = 0
        var got    : Int    = 0
        var pos    : Int    = bitPos
        while got < width {
            let byteIndex : Int    = pos >> 3
            let bitOffset : Int    = pos & 7
            let take      : Int    = min(8 - bitOffset, width - got)
            let mask      : UInt64 = (UInt64(1) << UInt64(take)) - 1
            let chunk     : UInt64 = (UInt64(b[byteIndex]) >> UInt64(bitOffset)) & mask
            result |= chunk << UInt64(got)
            got += take
            pos += take
        }
        return result
    }
}

enum RLEHybrid {
    static func decode(_ b: [UInt8], offset: Int, end: Int, bitWidth: Int, count: Int) throws -> [UInt32] {
        if count    == 0 { return [] }
        if bitWidth == 0 { return [UInt32](repeating: 0, count: count) }
        guard bitWidth <= 32, offset >= 0, end <= b.count else {
            throw ParquetError.corrupt("Invalid RLE parameters")
        }
        var out : [UInt32]     = [UInt32]()
        out.reserveCapacity(count)
        
        var r   : ThriftReader = ThriftReader(b, pos: offset)
        
        while out.count < count {
            guard r.pos < end else { throw ParquetError.corrupt("RLE data ended early") }
            let header : UInt64 = try r.readVarint()
            guard r.pos <= end else { throw ParquetError.corrupt("RLE header beyond data") }
            if header & 1 == 0 {
                // RLE run: <value stored in ceil(bitWidth/8) bytes>
                let run       : Int    = Int(truncatingIfNeeded: header >> 1)
                let byteWidth : Int    = (bitWidth + 7) / 8
                guard r.pos + byteWidth <= end else { throw ParquetError.corrupt("RLE run truncated") }
                
                var v         : UInt32 = 0
                for i in 0..<byteWidth { v |= UInt32(b[r.pos + i]) << UInt32(8 * i) }
                r.pos += byteWidth
                let take = min(run, count - out.count)
                if take > 0 { out.append(contentsOf: repeatElement(v, count: take)) }
            } else {
                // Bit-packed run: groups of 8 values
                let groups = Int(truncatingIfNeeded: header >> 1)
                guard groups >= 0, groups < (1 << 32) else { throw ParquetError.corrupt("Implausible RLE group count") }
                let nValues : Int = groups * 8
                let nBytes  : Int = groups * bitWidth
                let usable  : Int = min(nBytes, end - r.pos)
                let take    : Int = min(nValues, usable * 8 / bitWidth, count - out.count)
                var bitPos  : Int = r.pos * 8
                for _ in 0..<max(0, take) {
                    out.append(UInt32(truncatingIfNeeded: BitPacking.read(b, bitPos: bitPos, width: bitWidth)))
                    bitPos += bitWidth
                }
                r.pos += usable
            }
        }
        return out
    }
    
    static func bitWidth(forMaxLevel maxLevel: Int) -> Int {
        maxLevel <= 0 ? 0 : Int.bitWidth - maxLevel.leadingZeroBitCount
    }
}

enum PlainDecoder {
    /// Decodes `count` values. Integers come back as `.int`, floats as `.double`,
    /// BYTE_ARRAY / FIXED_LEN_BYTE_ARRAY as `.bytes` (or `.string` when `asString`).
    static func decode(
        _ b: [UInt8], offset: Int, count: Int, type: PhysicalType, typeLength: Int?, asString: Bool
    ) throws -> (values: [CellValue], end: Int) {
        var out = [CellValue]()
        out.reserveCapacity(count)
        var p   = offset
        func need(_ n: Int) throws {
            guard n >= 0, p + n <= b.count else { throw ParquetError.corrupt("Page data truncated") }
        }
        
        switch type {
            case .boolean:
                try need((count + 7) / 8)
                for i in 0..<count { out.append(.bool((b[p + i / 8] >> UInt8(i % 8)) & 1 == 1)) }
                p += (count + 7) / 8
            case .int32:
                try need(count * 4)
                for i in 0..<count { out.append(.int(Int64(Int32(bitPattern: readU32(b, p + 4 * i))))) }
                p += count * 4
            case .int64:
                try need(count * 8)
                for i in 0..<count { out.append(.int(Int64(bitPattern: readU64(b, p + 8 * i)))) }
                p += count * 8
            case .int96:
                // Legacy timestamp: 8 bytes nanoseconds-of-day + 4 bytes Julian day.
                try need(count * 12)
                for i in 0..<count {
                    let nanos = Int64(bitPattern: readU64(b, p + 12 * i))
                    let julian = Int64(readU32(b, p + 12 * i + 8))
                    let days = julian - 2_440_588
                    out.append(.timestamp(days &* 86_400_000_000_000 &+ nanos, .nanos))
                }
                p += count * 12
            case .float:
                try need(count * 4)
                for i in 0..<count { out.append(.double(Double(Float(bitPattern: readU32(b, p + 4 * i))))) }
                p += count * 4
            case .double:
                try need(count * 8)
                for i in 0..<count { out.append(.double(Double(bitPattern: readU64(b, p + 8 * i)))) }
                p += count * 8
            case .byteArray:
                for _ in 0..<count {
                    try need(4)
                    let len = Int(readU32(b, p))
                    p += 4
                    try need(len)
                    out.append(
                        asString
                        ? .string(String(decoding: b[p..<(p + len)], as: UTF8.self))
                        : .bytes(Array(b[p..<(p + len)])))
                    p += len
                }
            case .fixedLenByteArray:
                guard let len = typeLength, len > 0 else { throw ParquetError.corrupt("Missing type length") }
                try need(count * len)
                for i in 0..<count { out.append(.bytes(Array(b[(p + i * len)..<(p + (i + 1) * len)]))) }
                p += count * len
        }
        return (out, p)
    }
}

// MARK: - DELTA_*

enum DeltaDecoder {
    /// DELTA_BINARY_PACKED. Values are returned as Int64; callers truncate to Int32 where needed.
    static func decodeBinaryPacked(_ b: [UInt8], offset: Int, count: Int) throws -> (values: [Int64], end: Int) {
        var r          : ThriftReader = ThriftReader(b, pos: offset)
        let blockSize  : Int          = Int(truncatingIfNeeded: try r.readVarint())
        let miniblocks : Int          = Int(truncatingIfNeeded: try r.readVarint())
        let total      : Int          = Int(truncatingIfNeeded: try r.readVarint())
        let first      : Int64        = try r.readZigZag()
        guard blockSize > 0, miniblocks > 0, blockSize % miniblocks == 0, total >= count else {
            throw ParquetError.corrupt("Invalid DELTA_BINARY_PACKED header")
        }
        let perMiniblock : Int     = blockSize / miniblocks
        var out          : [Int64] = [Int64]()
        out.reserveCapacity(count)
        if count > 0 { out.append(first) }
        var last         : Int64   = first
        
        while out.count < count {
            let minDelta : Int64        = try r.readZigZag()
            guard r.pos + miniblocks <= b.count else { throw ParquetError.corrupt("DELTA block truncated") }
            let widths   : Array<UInt8> = Array(b[r.pos..<(r.pos + miniblocks)])
            r.pos += miniblocks
            for m in 0..<miniblocks where out.count < count {
                let w : Int = Int(widths[m])
                guard w <= 64 else { throw ParquetError.corrupt("Invalid DELTA bit width") }
                let nBytes : Int = perMiniblock * w / 8
                guard r.pos + nBytes <= b.count else { throw ParquetError.corrupt("DELTA miniblock truncated") }
                var bitPos : Int = r.pos * 8
                let n = min(perMiniblock, count - out.count)
                for _ in 0..<n {
                    let d : UInt64 = w == 0 ? 0 : BitPacking.read(b, bitPos: bitPos, width: w)
                    bitPos += w
                    last = last &+ minDelta &+ Int64(bitPattern: d)
                    out.append(last)
                }
                r.pos += nBytes
            }
        }
        return (out, r.pos)
    }
    
    static func decodeLengthByteArray(_ b: [UInt8], offset: Int, count: Int) throws -> (values: [[UInt8]], end: Int) {
        let (lengths, dataStart) = try decodeBinaryPacked(b, offset: offset, count: count)
        var p   = dataStart
        var out = [[UInt8]]()
        out.reserveCapacity(count)
        for l in lengths {
            let len = Int(l)
            guard len >= 0, p + len <= b.count else { throw ParquetError.corrupt("DELTA_LENGTH data truncated") }
            out.append(Array(b[p..<(p + len)]))
            p += len
        }
        return (out, p)
    }
    
    static func decodeByteArray(_ b: [UInt8], offset: Int, count: Int) throws -> [[UInt8]] {
        let (prefixes, afterPrefixes) = try decodeBinaryPacked(b, offset: offset, count: count)
        let (suffixes, _) = try decodeLengthByteArray(b, offset: afterPrefixes, count: count)
        var out = [[UInt8]]()
        out.reserveCapacity(count)
        var previous = [UInt8]()
        for i in 0..<count {
            let prefix = Int(prefixes[i])
            guard prefix >= 0, prefix <= previous.count else { throw ParquetError.corrupt("Invalid DELTA_BYTE_ARRAY prefix") }
            let value = Array(previous[0..<prefix]) + suffixes[i]
            out.append(value)
            previous = value
        }
        return out
    }
}

// MARK: - BYTE_STREAM_SPLIT

enum ByteStreamSplit {
    static func decode(_ b: [UInt8], offset: Int, count: Int, type: PhysicalType, typeLength: Int?) throws -> [CellValue] {
        let width: Int
        switch type {
            case .float, .int32    : width = 4
            case .double, .int64   : width = 8
            case .fixedLenByteArray:
                guard let l = typeLength, l > 0 else { throw ParquetError.corrupt("Missing type length") }
                width = l
            default                : throw ParquetError.unsupported("BYTE_STREAM_SPLIT for \(type.displayName)")
        }
        guard offset + width * count <= b.count else { throw ParquetError.corrupt("BYTE_STREAM_SPLIT truncated") }
        var out = [CellValue]()
        out.reserveCapacity(count)
        for i in 0..<count {
            var raw = [UInt8](repeating: 0, count: width)
            for k in 0..<width { raw[k] = b[offset + k * count + i] }
            switch type {
                case .float : out.append(.double(Double(Float(bitPattern: readU32(raw, 0)))))
                case .int32 : out.append(.int(Int64(Int32(bitPattern: readU32(raw, 0)))))
                case .double: out.append(.double(Double(bitPattern: readU64(raw, 0))))
                case .int64 : out.append(.int(Int64(bitPattern: readU64(raw, 0))))
                default     : out.append(.bytes(raw))
            }
        }
        return out
    }
}
