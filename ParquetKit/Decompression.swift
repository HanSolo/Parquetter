import Foundation

#if canImport(Compression)
import Compression
#endif

enum Decompressor {
    static func decompress(_ input: ArraySlice<UInt8>, codec: CompressionCodec, uncompressedSize : Int) throws -> [UInt8] {
        switch codec {
            case .uncompressed:
                return Array(input)
            case .snappy:
                return try snappy(Array(input), expected: uncompressedSize)
            case .gzip:
                let start = try gzipPayloadStart(input)
                // Raw deflate stream sits between the gzip header and the 8-byte trailer.
                guard input.count - start >= 8 else {
                    throw ParquetError.corrupt("GZIP data truncated")
                }
                let deflate = input[
                    (input.startIndex + start)..<(input.endIndex - 8)
                ]
                return try appleDecode(
                    deflate,
                    algorithm: COMPRESSION_ZLIB,
                    expected: uncompressedSize
                )
            case .lz4Raw:
                return try appleDecode(
                    input,
                    algorithm: COMPRESSION_LZ4_RAW,
                    expected: uncompressedSize
                )
            case .zstd:
                return try Zstd.decompress(input, expectedSize: uncompressedSize)
            case .brotli, .lzo, .lz4:
                throw ParquetError.unsupported(
                    "\(codec.displayName) compression is not supported yet"
                )
        }
    }
    
    private static func appleDecode(_ src: ArraySlice<UInt8>, algorithm: compression_algorithm, expected: Int) throws -> [UInt8] {
        if expected == 0 { return [] }
        guard !src.isEmpty else {
            throw ParquetError.corrupt("Empty compressed page")
        }
        var dst = [UInt8](repeating: 0, count: expected)
        let written = src.withUnsafeBufferPointer { sp in
            dst.withUnsafeMutableBufferPointer { dp in
                compression_decode_buffer(dp.baseAddress!, expected, sp.baseAddress!, sp.count, nil, algorithm)
            }
        }
        guard written == expected else {
            throw ParquetError.corrupt("Decompressed size mismatch (\(written) vs \(expected))")
        }
        return dst
    }
    
    private static func gzipPayloadStart(_ d: ArraySlice<UInt8>) throws -> Int {
        let b = Array(d.prefix(1024))
        guard b.count >= 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else {
            throw ParquetError.corrupt("Invalid GZIP header")
        }
        let flags = b[3]
        var p     = 10
        if flags & 4 != 0 {  // FEXTRA
            guard p + 2 <= b.count else {
                throw ParquetError.corrupt("Invalid GZIP header")
            }
            p += 2 + Int(b[p]) + Int(b[p + 1]) << 8
        }
        for bit: UInt8 in [8, 16] where flags & bit != 0 {  // FNAME, FCOMMENT
            while p < b.count, b[p] != 0 { p += 1 }
            p += 1
        }
        if flags & 2 != 0 { p += 2 }  // FHCRC
        guard p < b.count else {
            throw ParquetError.corrupt("Invalid GZIP header")
        }
        return p
    }
    
    static func snappy(_ src: [UInt8], expected: Int) throws -> [UInt8] {
        var header = ThriftReader(src)
        let length = Int(truncatingIfNeeded: try header.readVarint())
        guard length == expected else {
            throw ParquetError.corrupt("Snappy size mismatch")
        }
        var out = [UInt8]()
        out.reserveCapacity(length)
        var p = header.pos
        
        func truncated() -> ParquetError { .corrupt("Snappy data truncated") }
        
        while p < src.count {
            let tag = src[p]
            p += 1
            if tag & 3 == 0 {
                var len = Int(tag >> 2)
                if len >= 60 {
                    let n = len - 59
                    guard p + n <= src.count else { throw truncated() }
                    len = 0
                    for i in 0..<n { len |= Int(src[p + i]) << (8 * i) }
                    p += n
                }
                len += 1
                guard p + len <= src.count else { throw truncated() }
                out.append(contentsOf: src[p..<(p + len)])
                p += len
            } else {
                let len    : Int
                let offset : Int
                switch tag & 3 {
                    case 1:
                        guard p + 1 <= src.count else { throw truncated() }
                        len = 4 + Int((tag >> 2) & 7)
                        offset = (Int(tag >> 5) << 8) | Int(src[p])
                        p += 1
                    case 2:
                        guard p + 2 <= src.count else { throw truncated() }
                        len = 1 + Int(tag >> 2)
                        offset = Int(src[p]) | (Int(src[p + 1]) << 8)
                        p += 2
                    default:
                        guard p + 4 <= src.count else { throw truncated() }
                        len = 1 + Int(tag >> 2)
                        offset = Int(readU32(src, p))
                        p += 4
                }
                guard offset > 0, offset <= out.count else {
                    throw ParquetError.corrupt("Invalid Snappy offset")
                }
                let start = out.count - offset
                for i in 0..<len { out.append(out[start + i]) }  // may overlap, so byte by byte
            }
        }
        guard out.count == length else {
            throw ParquetError.corrupt("Snappy output size mismatch")
        }
        return out
    }
}
