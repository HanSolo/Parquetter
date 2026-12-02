import SwiftUI

// Coarse category of a field, used to pick colors and icons consistently across the UI.
enum FieldKind {
    case text, integer, floating, boolean, temporal, binary, nested

    // Color for icons and badges.
    var color: Color {
        switch self {
            case .text     : .blue
            case .integer  : .orange
            case .floating : .pink
            case .boolean  : .green
            case .temporal : .purple
            case .binary   : .teal
            case .nested   : .gray
        }
    }

    // Color for cell values. Plain text stays in the primary color so long strings remain easy to read.
    var valueColor: Color {
        switch self {
            case .text   : .primary
            case .nested : .secondary
            default      : color
        }
    }

    var symbol: String {
        switch self {
            case .text     : "textformat"
            case .integer  : "number"
            case .floating : "plusminus"
            case .boolean  : "checkmark.circle"
            case .temporal : "calendar"
            case .binary   : "memorychip"
            case .nested   : "list.bullet.indent"
        }
    }
}

extension ColumnDescriptor {
    var kind: FieldKind {
        if !isReadable { return .nested }
        switch logicalType {
            case .string, .enumeration, .json : return .text
            case .integer                     : return .integer
            case .decimal                     : return .floating
            case .date, .time, .timestamp     : return .temporal
            case .uuid, .bson                 : return .binary
            case .list, .map                  : return .nested
            default                           : break
        }
        switch physicalType {
            case .boolean           : return .boolean
            case .int32, .int64     : return .integer
            case .float, .double    : return .floating
            case .int96             : return .temporal
            case .byteArray         : return .text  // unannotated byte arrays are shown as text when they are valid UTF-8
            case .fixedLenByteArray : return .binary
        }
    }
}

extension CompressionCodec {
    var color: Color {
        switch self {
            case .uncompressed : .secondary
            case .snappy       : .green
            case .gzip         : .orange
            case .zstd         : .blue
            case .lz4, .lz4Raw : .teal
            case .brotli, .lzo : .purple
        }
    }
}
