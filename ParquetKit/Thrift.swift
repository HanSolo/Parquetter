import Foundation

public enum ParquetError: Error, LocalizedError, Sendable {
    case notParquet(String)
    case corrupt(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
            case .notParquet(let m), .corrupt(let m), .unsupported(let m): return m
        }
    }
}

/// Minimal Thrift Compact Protocol reader, just enough for the Parquet footer and page headers.
struct ThriftReader {
    let bytes : [UInt8]
    var pos   : Int

    init(_ bytes: [UInt8], pos: Int = 0) {
        self.bytes = bytes
        self.pos   = pos
    }

    private func corrupt(_ what: String = "Unexpected end of Thrift data") -> ParquetError {
        .corrupt(what)
    }

    mutating func readByte() throws -> UInt8 {
        guard pos >= 0, pos < bytes.count else { throw corrupt() }
        let b = bytes[pos]
        pos += 1
        return b
    }

    mutating func readVarint() throws -> UInt64 {
        var result : UInt64 = 0
        var shift  : UInt64 = 0
        while true {
            let b = try readByte()
            result |= UInt64(b & 0x7f) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
            if shift > 63 { throw corrupt("Varint too long") }
        }
    }

    mutating func readZigZag() throws -> Int64 {
        let n = try readVarint()
        return Int64(bitPattern: n >> 1) ^ -Int64(n & 1)
    }

    mutating func readInt() throws -> Int {
        Int(truncatingIfNeeded: try readZigZag())
    }

    mutating func readBinary() throws -> [UInt8] {
        let n = Int(truncatingIfNeeded: try readVarint())
        guard n >= 0, pos + n <= bytes.count else { throw corrupt() }
        let slice = Array(bytes[pos..<(pos + n)])
        pos += n
        return slice
    }

    mutating func readString() throws -> String {
        String(decoding: try readBinary(), as: UTF8.self)
    }

    /// Returns the next field header of the current struct, or nil at the STOP byte.
    mutating func nextField(lastId: inout Int16) throws -> (id: Int16, type: UInt8)? {
        let header = try readByte()
        if header == 0 { return nil }
        
        let type   = header & 0x0f
        
        let delta  = Int16(header >> 4)
        if delta == 0 {
            lastId = Int16(truncatingIfNeeded: try readZigZag())
        } else {
            lastId += delta
        }
        return (lastId, type)
    }

    mutating func readListHeader() throws -> (type: UInt8, count: Int) {
        let h     = try readByte()
        var count = Int(h >> 4)
        let type  = h & 0x0f
        if count == 15 { count = Int(truncatingIfNeeded: try readVarint()) }
        guard count >= 0, count <= bytes.count else { throw corrupt("Implausible list length") }
        return (type, count)
    }

    private mutating func skipElement(_ type: UInt8) throws {
        if type == 1 || type == 2 {
            _ = try readByte()
        } else {
            try skip(type)
        }
    }

    mutating func skip(_ type: UInt8) throws {
        switch type {
            case  1, 2   :
                break
            case  3      :
                _ = try readByte()
            case 4, 5, 6 :
                _ = try readVarint()
            case  7      :
                guard pos + 8 <= bytes.count else { throw corrupt() }
                pos += 8
            case  8      :
                _ = try readBinary()
            case 9, 10   :
                let (t, n) = try readListHeader()
                for _ in 0..<n { try skipElement(t) }
            case 11      :
                let n = Int(truncatingIfNeeded: try readVarint())
                if n > 0 {
                    let kv = try readByte()
                    for _ in 0..<n {
                        try skipElement(kv >> 4)
                        try skipElement(kv & 0x0f)
                    }
                }
            case 12      :
                var last: Int16 = 0
                while let f = try nextField(lastId: &last) { try skip(f.type) }
            default      :
                throw corrupt("Unknown Thrift type \(type)")
        }
    }
}
