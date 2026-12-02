import Foundation

// Pure-Swift Zstandard decoder (RFC 8878) without dictionary support.
//
// This is a 1:1 port of `scripts/zstd_ref.py`, which was verified against libzstd output
// (levels -5...22, with and without checksum / content size, multiple and skippable frames).
enum Zstd {
    static func decompress(_ input: ArraySlice<UInt8>, expectedSize: Int) throws -> [UInt8] {
        let data = Array(input)
        var out  = [UInt8]()
        out.reserveCapacity(expectedSize)
        var pos  = 0

        while pos < data.count {
            guard data.count - pos >= 4 else { throw fail("truncated frame header") }
            let magic = Int(try readLE(data, pos, 4))

            if magic >= 0x184D_2A50 && magic <= 0x184D_2A5F {  // skippable frame
                let size = Int(try readLE(data, pos + 4, 4))
                pos += 8 + size
                guard pos <= data.count else { throw fail("skippable frame truncated") }
                continue
            }
            guard magic == 0xFD2F_B528 else { throw fail("bad magic number") }
            pos += 4

            let descriptor    = try byte(data, pos)
            pos += 1
            let fcsFlag       = descriptor >> 6
            let singleSegment = (descriptor >> 5) & 1
            let hasChecksum   = (descriptor >> 2) & 1
            let dictFlag      = descriptor & 3
            if singleSegment == 0 { pos += 1 }  // window descriptor (we decode into one buffer)
            if dictFlag != 0 { throw ParquetError.unsupported("ZSTD dictionaries are not supported") }
            switch fcsFlag {
                case 0: pos += singleSegment == 1 ? 1 : 0
                case 1: pos += 2
                case 2: pos += 4
                default: pos += 8
            }

            var state      = FrameState()
            let frameStart = out.count

            while true {
                let header = Int(try readLE(data, pos, 3))
                pos += 3
                let isLast = header & 1 == 1
                let type   = (header >> 1) & 3
                let size   = header >> 3
                guard pos + size <= data.count else { throw fail("block exceeds input") }

                switch type {
                    case 0:  // raw
                        out.append(contentsOf: data[pos..<(pos + size)])
                        pos += size
                    case 1:  // RLE
                        let b = try byte(data, pos)
                        out.append(contentsOf: repeatElement(UInt8(b), count: size))
                        pos += 1
                    case 2:  // compressed
                        try decodeBlock(data, pos: pos, end: pos + size, out: &out, frameStart: frameStart, state: &state)
                        pos += size
                    default:
                        throw fail("reserved block type")
                }
                if isLast { break }
            }
            if hasChecksum == 1 { pos += 4 }
        }

        guard out.count == expectedSize else { throw fail("size mismatch (\(out.count) vs \(expectedSize))") }
        return out
    }

    
    private static func fail(_ message: String) -> ParquetError { .corrupt("ZSTD: \(message)") }

    @inline(__always)
    private static func byte(_ d: [UInt8], _ i: Int) throws -> Int {
        guard i >= 0, i < d.count else { throw fail("unexpected end of data") }
        return Int(d[i])
    }

    private static func readLE(_ d: [UInt8], _ pos: Int, _ n: Int) throws -> UInt64 {
        guard pos >= 0, pos + n <= d.count else { throw fail("unexpected end of data") }
        var v: UInt64 = 0
        for i in 0..<n { v |= UInt64(d[pos + i]) << UInt64(8 * i) }
        return v
    }

    
    // Reads a bitstream backwards, starting below the sentinel bit in the last byte.
    private struct ReverseBitReader {
        let data     : [UInt8]
        let start    : Int
        var bitsLeft : Int

        init(_ data: [UInt8], start: Int, end: Int) throws {
            guard start >= 0, end > start, end <= data.count else { throw Zstd.fail("empty or invalid bitstream") }
            let last = data[end - 1]
            guard last != 0 else { throw Zstd.fail("bitstream without end marker") }
            self.data = data
            self.start = start
            self.bitsLeft = (end - start - 1) * 8 + (7 - last.leadingZeroBitCount)
        }

        @inline(__always)
        private func extract(lo: Int, count: Int) -> UInt64 {
            if count == 0 { return 0 }
            let first : Int    = lo >> 3
            let last  : Int    = (lo + count - 1) >> 3
            var acc   : UInt64 = 0
            var i     : Int    = first
            while i <= last {
                acc |= UInt64(data[start + i]) << UInt64(8 * (i - first))
                i += 1
            }
            return (acc >> UInt64(lo & 7)) & ((UInt64(1) << UInt64(count)) - 1)
        }

        /// Reads `n` (0...32) bits. Reading past the start yields zero bits and makes `overflow` true.
        @inline(__always)
        mutating func read(_ n: Int) -> Int {
            if n == 0 { return 0 }
            let lo = bitsLeft - n
            var v : UInt64
            if lo >= 0 {
                v = extract(lo: lo, count: n)
            } else {
                let avail = max(0, bitsLeft)
                v = avail > 0 ? (extract(lo: 0, count: avail) << UInt64(n - avail)) : 0
            }
            bitsLeft -= n
            return Int(v)
        }

        mutating func peek(_ n: Int) -> Int {
            let saved = bitsLeft
            let v = read(n)
            bitsLeft = saved
            return v
        }

        var overflow: Bool { bitsLeft < 0 }
    }

    // Little-endian forward bit reader for FSE table headers.
    private struct ForwardBitReader {
        let data      : [UInt8]
        let start     : Int
        let totalBits : Int
        var position  : Int = 0

        init(_ data: [UInt8], start: Int, end: Int) throws {
            guard start >= 0, end >= start, end <= data.count else { throw Zstd.fail("invalid table header range") }
            self.data      = data
            self.start     = start
            self.totalBits = (end - start) * 8
        }

        func look(_ n: Int) -> Int {
            var v = 0
            for i in 0..<n {
                let bit = position + i
                if bit < totalBits {
                    v |= Int((data[start + (bit >> 3)] >> UInt8(bit & 7)) & 1) << i
                }
            }
            return v
        }

        mutating func take(_ n: Int) throws -> Int {
            guard position + n <= totalBits else { throw Zstd.fail("table header truncated") }
            let v = look(n)
            position += n
            return v
        }
    }

    // MARK: - FSE

    private struct FSETable: Sendable {
        var accuracyLog : Int
        var symbol      : [Int]
        var nbBits      : [Int]
        var baseline    : [Int]

        static func single(symbol: Int) -> FSETable {
            FSETable(accuracyLog: 0, symbol: [symbol], nbBits: [0], baseline: [0])
        }

        static func build(probabilities probs: [Int], accuracyLog al: Int) throws -> FSETable {
            let size = 1 << al
            guard probs.reduce(0, { $0 + abs($1) }) == size else {
                throw Zstd.fail("FSE probabilities do not sum to the table size")
            }
            var symbol    = [Int](repeating: 0, count: size)
            var nextState = [Int](repeating: 0, count: probs.count)
            var high      = size - 1
            for (s, p) in probs.enumerated() {
                if p == -1 {
                    symbol[high] = s
                    high -= 1
                    nextState[s] = 1
                } else {
                    nextState[s] = p
                }
            }
            let step = (size >> 1) + (size >> 3) + 3
            let mask = size - 1
            var pos  = 0
            for (s, p) in probs.enumerated() where p > 0 {
                for _ in 0..<p {
                    symbol[pos] = s
                    pos = (pos + step) & mask
                    while pos > high { pos = (pos + step) & mask }
                }
            }
            var nbBits = [Int](repeating: 0, count: size)
            var baseline = [Int](repeating: 0, count: size)
            for u in 0..<size {
                let s  = symbol[u]
                let ns = nextState[s]
                nextState[s] += 1
                let nb = al - (Int.bitWidth - 1 - ns.leadingZeroBitCount)
                nbBits[u]   = nb
                baseline[u] = (ns << nb) - size
            }
            return FSETable(accuracyLog: al, symbol: symbol, nbBits: nbBits, baseline: baseline)
        }

        /// Parses a table description. Returns the table and the number of bytes consumed.
        static func read(
            _ data: [UInt8], pos: Int, end: Int, maxAccuracyLog: Int, maxSymbols: Int
        ) throws -> (table: FSETable, used: Int) {
            var r  = try ForwardBitReader(data, start: pos, end: end)
            let al = try r.take(4) + 5
            guard al <= maxAccuracyLog else { throw Zstd.fail("FSE accuracy log too large") }
            var remaining       = (1 << al) + 1
            var threshold       = 1 << al
            var nbBits          = al + 1
            var probs           = [Int]()
            var previousWasZero = false

            while remaining > 1 {
                if previousWasZero {
                    while true {
                        let repeatCount = try r.take(2)
                        probs.append(contentsOf: repeatElement(0, count: repeatCount))
                        if repeatCount != 3 { break }
                    }
                }
                let maxValue = (2 * threshold - 1) - remaining
                let low      = r.look(nbBits - 1)
                var count : Int
                if low < maxValue {
                    count = low
                    _ = try r.take(nbBits - 1)
                } else {
                    count = r.look(nbBits)
                    _ = try r.take(nbBits)
                    if count >= threshold { count -= maxValue }
                }
                count     -= 1
                remaining -= abs(count)
                probs.append(count)
                previousWasZero = (count == 0)
                while remaining < threshold {
                    nbBits -= 1
                    threshold >>= 1
                }
                if probs.count > maxSymbols { throw Zstd.fail("too many FSE symbols") }
            }
            guard remaining == 1 else { throw Zstd.fail("inconsistent FSE table description") }
            let table = try build(probabilities: probs, accuracyLog: al)
            return (table, (r.position + 7) / 8)
        }
    }

    /// Predefined distributions (RFC 8878, section 3.1.1.3.2.2). Sums were checked against the table sizes.
    private static let predefinedLiteralLengths: FSETable = {
        var p: [Int] = [4, 3]
        p += Array(repeating: 2, count: 11)
        p += [1, 1, 1]
        p += Array(repeating: 2, count: 9)
        p += [3, 2]
        p += Array(repeating: 1, count: 5)
        p += Array(repeating: -1, count: 4)
        return try! FSETable.build(probabilities: p, accuracyLog: 6)
    }()
    private static let predefinedMatchLengths: FSETable = {
        var p: [Int] = [1, 4, 3]
        p += Array(repeating: 2, count: 6)
        p += Array(repeating: 1, count: 37)
        p += Array(repeating: -1, count: 7)
        return try! FSETable.build(probabilities: p, accuracyLog: 6)
    }()
    private static let predefinedOffsets: FSETable = {
        var p: [Int] = [1, 1, 1, 1, 1, 1, 2, 2, 2]
        p += Array(repeating: 1, count: 15)
        p += Array(repeating: -1, count: 5)
        return try! FSETable.build(probabilities: p, accuracyLog: 5)
    }()

    private static let literalLengthBase : [Int] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]
    private static let literalLengthBits : [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
    private static let matchLengthBase   : [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051, 4099, 8195, 16387, 32771, 65539]
    private static let matchLengthBits   : [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]

    // MARK: - Huffman

    private struct HuffmanTable {
        var maxBits : Int
        var symbol  : [UInt8]
        var nbBits  : [UInt8]

        /// Parses the tree description. Returns the table and the number of bytes consumed.
        static func read(_ data: [UInt8], pos: Int) throws -> (table: HuffmanTable, used: Int) {
            let header  = try Zstd.byte(data, pos)
            var weights = [Int]()
            let used    : Int
            if header < 128 {
                guard pos + 1 + header <= data.count else { throw Zstd.fail("Huffman tree truncated") }
                weights = try decodeWeights(data, pos: pos + 1, size: header)
                used    = 1 + header
            } else {
                let n      = header - 127
                let nbytes = (n + 1) / 2
                guard pos + 1 + nbytes <= data.count else { throw Zstd.fail("Huffman tree truncated") }
                for i in 0..<n {
                    let b = data[pos + 1 + i / 2]
                    weights.append(i % 2 == 0 ? Int(b >> 4) : Int(b & 15))
                }
                used = 1 + nbytes
            }

            var total = 0
            for w in weights {
                guard w <= 11 else { throw Zstd.fail("Huffman weight too large") }
                if w > 0 { total += 1 << (w - 1) }
            }
            guard total > 0 else { throw Zstd.fail("empty Huffman tree") }
            let maxBits = Int.bitWidth - total.leadingZeroBitCount
            let rest = (1 << maxBits) - total
            guard rest > 0, rest & (rest - 1) == 0 else { throw Zstd.fail("Huffman weights are inconsistent") }
            guard maxBits <= 11 else { throw Zstd.fail("Huffman tree too deep") }
            weights.append(Int.bitWidth - rest.leadingZeroBitCount)  // implied last weight

            let size = 1 << maxBits
            var symbol = [UInt8](repeating: 0, count: size)
            var nbBits = [UInt8](repeating: 0, count: size)
            var p = 0
            for w in 1...maxBits {
                for (s, ww) in weights.enumerated() where ww == w {
                    let n = 1 << (w - 1)
                    guard p + n <= size else { throw Zstd.fail("Huffman table overflow") }
                    for i in 0..<n {
                        symbol[p + i] = UInt8(truncatingIfNeeded: s)
                        nbBits[p + i] = UInt8(maxBits + 1 - w)
                    }
                    p += n
                }
            }
            guard p == size else { throw Zstd.fail("Huffman table incomplete") }
            return (HuffmanTable(maxBits: maxBits, symbol: symbol, nbBits: nbBits), used)
        }

        /// Huffman weights stored as an FSE-compressed stream with two interleaved states.
        private static func decodeWeights(_ data: [UInt8], pos: Int, size: Int) throws -> [Int] {
            let (table, used) = try FSETable.read(data, pos: pos, end: pos + size, maxAccuracyLog: 6, maxSymbols: 255)
            var r = try ReverseBitReader(data, start: pos + used, end: pos + size)
            let tableSize = 1 << table.accuracyLog
            var s1 = r.read(table.accuracyLog)
            var s2 = r.read(table.accuracyLog)
            var out = [Int]()
            while true {
                out.append(table.symbol[s1])
                s1 = table.baseline[s1] + r.read(table.nbBits[s1])
                if r.overflow {
                    out.append(table.symbol[s2])
                    break
                }
                out.append(table.symbol[s2])
                s2 = table.baseline[s2] + r.read(table.nbBits[s2])
                if r.overflow {
                    guard s1 < tableSize else { throw Zstd.fail("invalid FSE state") }
                    out.append(table.symbol[s1])
                    break
                }
                guard s1 < tableSize, s2 < tableSize else { throw Zstd.fail("invalid FSE state") }
                if out.count > 300 { throw Zstd.fail("too many Huffman weights") }
            }
            return out
        }

        func decodeStream(_ data: [UInt8], start: Int, end: Int, count: Int) throws -> [UInt8] {
            var r = try ReverseBitReader(data, start: start, end: end)
            var out = [UInt8]()
            out.reserveCapacity(count)
            for _ in 0..<count {
                let index = r.peek(maxBits)
                out.append(symbol[index])
                r.bitsLeft -= Int(nbBits[index])
            }
            guard r.bitsLeft >= 0 else { throw Zstd.fail("Huffman stream overrun") }
            return out
        }
    }

    // MARK: - Blocks

    private struct FrameState {
        var huffman        : HuffmanTable?
        var literalLengths : FSETable?
        var offsets        : FSETable?
        var matchLengths   : FSETable?
        var repeatOffsets = [1, 4, 8]
    }

    private static func decodeLiterals(_ data: [UInt8], pos start: Int, end blockEnd: Int, state: inout FrameState)
        throws -> (literals: [UInt8], next: Int)
    {
        var pos    = start
        let b0     = try byte(data, pos)
        let type   = b0 & 3
        let format = (b0 >> 2) & 3

        if type == 0 || type == 1 {
            let regenerated : Int
            let headerSize  : Int
            if format & 1 == 0 {
                regenerated = b0 >> 3
                headerSize  = 1
            } else if format == 1 {
                let b1 = try byte(data, pos + 1)
                regenerated = (b0 >> 4) | (b1 << 4)
                headerSize  = 2
            } else {
                let b1 = try byte(data, pos + 1)
                let b2 = try byte(data, pos + 2)
                regenerated = (b0 >> 4) | (b1 << 4) | (b2 << 12)
                headerSize = 3
            }
            pos += headerSize
            if type == 0 {
                guard pos + regenerated <= data.count else { throw fail("raw literals truncated") }
                return (Array(data[pos..<(pos + regenerated)]), pos + regenerated)
            }
            let value = UInt8(try byte(data, pos))
            return ([UInt8](repeating: value, count: regenerated), pos + 1)
        }

        let layout: (streams: Int, headerSize: Int, bits: Int)
        switch format {
            case 0  : layout = (1, 3, 10)
            case 1  : layout = (4, 3, 10)
            case 2  : layout = (4, 4, 14)
            default : layout = (4, 5, 18)
        }
        let streams     = layout.streams
        let headerSize  = layout.headerSize
        let bits        = layout.bits
        let v           = Int(try readLE(data, pos, headerSize))
        let regenerated = (v >> 4) & ((1 << bits) - 1)
        let compressed  = (v >> (4 + bits)) & ((1 << bits) - 1)
        pos += headerSize
        let end        = pos + compressed
        guard end <= data.count, end <= blockEnd else { throw fail("compressed literals exceed block") }

        if type == 2 {
            let (table, used) = try HuffmanTable.read(data, pos: pos)
            state.huffman = table
            pos += used
        }
        guard let table = state.huffman else { throw fail("treeless literals without a previous Huffman table") }

        if streams == 1 {
            return (try table.decodeStream(data, start: pos, end: end, count: regenerated), end)
        }
        let s1       = Int(try readLE(data, pos, 2))
        let s2       = Int(try readLE(data, pos + 2, 2))
        let s3       = Int(try readLE(data, pos + 4, 2))
        let p        = pos + 6
        let per      = (regenerated + 3) / 4
        let counts   = [per, per, per, regenerated - 3 * per]
        guard counts[3] >= 0 else { throw fail("invalid literal stream sizes") }
        let bounds   = [p, p + s1, p + s1 + s2, p + s1 + s2 + s3, end]
        var literals = [UInt8]()
        literals.reserveCapacity(regenerated)
        for i in 0..<4 {
            guard bounds[i] < bounds[i + 1], bounds[i + 1] <= end else { throw fail("invalid literal stream bounds") }
            literals.append(contentsOf: try table.decodeStream(data, start: bounds[i], end: bounds[i + 1], count: counts[i]))
        }
        return (literals, end)
    }

    private static func readSequenceTable(
        mode: Int, data: [UInt8], pos: Int, end: Int, previous: FSETable?,
        maxAccuracyLog: Int, maxSymbol: Int, predefined: FSETable
    ) throws -> (table: FSETable, next: Int) {
        switch mode {
            case 0:
                return (predefined, pos)
            case 1:
                let s = try byte(data, pos)
                guard s <= maxSymbol else { throw fail("RLE symbol out of range") }
                return (FSETable.single(symbol: s), pos + 1)
            case 2:
                let (table, used) = try FSETable.read(
                    data, pos: pos, end: end, maxAccuracyLog: maxAccuracyLog, maxSymbols: maxSymbol + 1)
                return (table, pos + used)
            default:
                guard let previous else { throw fail("repeat mode without a previous table") }
                return (previous, pos)
        }
    }

    private static func decodeBlock(
        _ data: [UInt8], pos start: Int, end: Int, out: inout [UInt8], frameStart: Int, state: inout FrameState
    ) throws {
        let (literals, afterLiterals) = try decodeLiterals(data, pos: start, end: end, state: &state)
        var pos = afterLiterals

        let first = try byte(data, pos)
        let sequenceCount: Int
        if first == 0 {
            sequenceCount = 0
            pos += 1
        } else if first < 128 {
            sequenceCount = first
            pos += 1
        } else if first < 255 {
            let b1 = try byte(data, pos + 1)
            sequenceCount = ((first - 128) << 8) + b1
            pos += 2
        } else {
            let b1 = try byte(data, pos + 1)
            let b2 = try byte(data, pos + 2)
            sequenceCount = b1 + (b2 << 8) + 0x7F00
            pos += 3
        }
        if sequenceCount == 0 {
            out.append(contentsOf: literals)
            return
        }

        let modes = try byte(data, pos)
        pos += 1
        let llResult = try readSequenceTable(
            mode: (modes >> 6) & 3, data: data, pos: pos, end: end, previous: state.literalLengths,
            maxAccuracyLog: 9, maxSymbol: 35, predefined: predefinedLiteralLengths)
        let ofResult = try readSequenceTable(
            mode: (modes >> 4) & 3, data: data, pos: llResult.next, end: end, previous: state.offsets,
            maxAccuracyLog: 8, maxSymbol: 31, predefined: predefinedOffsets)
        let mlResult = try readSequenceTable(
            mode: (modes >> 2) & 3, data: data, pos: ofResult.next, end: end, previous: state.matchLengths,
            maxAccuracyLog: 9, maxSymbol: 52, predefined: predefinedMatchLengths)
        let ll = llResult.table
        let of = ofResult.table
        let ml = mlResult.table
        pos = mlResult.next
        state.literalLengths = ll
        state.offsets = of
        state.matchLengths = ml

        var r = try ReverseBitReader(data, start: pos, end: end)
        var llState = r.read(ll.accuracyLog)
        var ofState = r.read(of.accuracyLog)
        var mlState = r.read(ml.accuracyLog)
        var literalPos = 0
        var rep = state.repeatOffsets

        for i in 0..<sequenceCount {
            let llCode = ll.symbol[llState]
            let ofCode = of.symbol[ofState]
            let mlCode = ml.symbol[mlState]

            let offsetValue = (1 << ofCode) + r.read(ofCode)
            let matchLength = matchLengthBase[mlCode] + r.read(matchLengthBits[mlCode])
            let literalLength = literalLengthBase[llCode] + r.read(literalLengthBits[llCode])

            let offset: Int
            if offsetValue > 3 {
                offset = offsetValue - 3
                rep[2] = rep[1]
                rep[1] = rep[0]
                rep[0] = offset
            } else {
                let index = offsetValue + (literalLength == 0 ? 1 : 0)
                switch index {
                case 1:
                    offset = rep[0]
                case 2:
                    offset = rep[1]
                    rep[1] = rep[0]
                    rep[0] = offset
                case 3:
                    offset = rep[2]
                    rep[2] = rep[1]
                    rep[1] = rep[0]
                    rep[0] = offset
                default:
                    offset = rep[0] - 1
                    guard offset > 0 else { throw fail("invalid repeat offset") }
                    rep[2] = rep[1]
                    rep[1] = rep[0]
                    rep[0] = offset
                }
            }

            guard literalPos + literalLength <= literals.count else { throw fail("literals exhausted") }
            out.append(contentsOf: literals[literalPos..<(literalPos + literalLength)])
            literalPos += literalLength

            guard offset > 0, offset <= out.count - frameStart else { throw fail("match offset beyond frame start") }
            let from = out.count - offset
            if offset >= matchLength {
                let chunk = Array(out[from..<(from + matchLength)])
                out.append(contentsOf: chunk)
            } else {
                for k in 0..<matchLength { out.append(out[from + k]) }  // overlapping copy
            }

            if i < sequenceCount - 1 {
                llState = ll.baseline[llState] + r.read(ll.nbBits[llState])
                mlState = ml.baseline[mlState] + r.read(ml.nbBits[mlState])
                ofState = of.baseline[ofState] + r.read(of.nbBits[ofState])
                guard llState < ll.symbol.count, mlState < ml.symbol.count, ofState < of.symbol.count,
                    !r.overflow
                else { throw fail("invalid FSE state in sequences") }
            }
        }
        guard r.bitsLeft == 0 else { throw fail("sequence bitstream not fully consumed") }
        state.repeatOffsets = rep
        out.append(contentsOf: literals[literalPos...])
    }
}
