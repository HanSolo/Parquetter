import AppKit
import SwiftUI

// MARK: - Adaptive colors

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1)
    }
}

extension Color {
    /// A color that follows the appearance (light or dark) of the view it is drawn in.
    init(light: UInt32, dark: UInt32) {
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return NSColor(hex: isDark ? dark : light)
            })
    }
}

/// The app's pastel palette. Every hue comes in two roles, each with a light-mode and a dark-mode value:
///
/// - `tint`: soft pastel for icons, badges and fills (about 2.4:1 against white, 6.6:1 against dark)
/// - `ink`: for text. Deeper in light mode (at least 4.5:1 on the sidebar grey), light pastel in dark mode (at least 7.5:1)
///
/// The values are generated and checked by `scripts/palette.py`.
enum Hue: CaseIterable {
    case blue, orange, pink, green, purple, teal, indigo, rose, gray

    private struct Shades {
        let tintLight: UInt32
        let tintDark: UInt32
        let inkLight: UInt32
        let inkDark: UInt32
    }

    private var shades: Shades {
        switch self {
        case .blue: Shades(tintLight: 0x79AAE9, tintDark: 0x74A6E6, inkLight: 0x3C68A2, inkDark: 0xA7C9F4)
        case .orange: Shades(tintLight: 0xE69451, tintDark: 0xEA8C3F, inkLight: 0x975723, inkDark: 0xF6BA8A)
        case .pink: Shades(tintLight: 0xEC88B2, tintDark: 0xE983AD, inkLight: 0xA8446E, inkDark: 0xF6B4CF)
        case .green: Shades(tintLight: 0x57BA80, tintDark: 0x3EB971, inkLight: 0x277548, inkDark: 0x7BD9A2)
        case .purple: Shades(tintLight: 0xB998E7, tintDark: 0xB693E8, inkLight: 0x7B52B5, inkDark: 0xD4BCF5)
        case .teal: Shades(tintLight: 0x46B8AF, tintDark: 0x3CB5AB, inkLight: 0x1D736C, inkDark: 0x74D7CE)
        case .indigo: Shades(tintLight: 0x9CA2E8, tintDark: 0x969DEB, inkLight: 0x565FB7, inkDark: 0xBEC3F7)
        case .rose: Shades(tintLight: 0xEE8B93, tintDark: 0xEE858D, inkLight: 0xB53C47, inkDark: 0xF7B6BB)
        case .gray: Shades(tintLight: 0xA3A7AD, tintDark: 0xA3A8B0, inkLight: 0x5E636B, inkDark: 0xBCC0C6)
        }
    }

    /// Soft color for icons, badges and fills.
    var tint: Color { Color(light: shades.tintLight, dark: shades.tintDark) }

    /// Readable text color.
    var ink: Color { Color(light: shades.inkLight, dark: shades.inkDark) }

    /// Accent for controls: deep enough for white check marks in light mode, soft in dark mode.
    var accent: Color { Color(light: shades.inkLight, dark: shades.tintDark) }
}

/// Background for search matches. Text on top keeps the primary color.
enum Highlight {
    static let background = Color(light: 0xFFE08A, dark: 0x6E5F1C)
}

// MARK: - Field kinds

/// Coarse category of a field, used to pick colors and icons consistently across the UI.
enum FieldKind {
    case text, integer, floating, boolean, temporal, binary, nested

    var hue: Hue {
        switch self {
        case .text: .blue
        case .integer: .orange
        case .floating: .pink
        case .boolean: .green
        case .temporal: .purple
        case .binary: .teal
        case .nested: .gray
        }
    }

    /// Soft color for icons and fills.
    var color: Color { hue.tint }

    /// Color for text that carries the kind's color (type names, captions).
    var ink: Color { hue.ink }

    /// Color for cell values. Plain text stays in the primary color so long strings remain easy to read.
    var valueColor: Color {
        switch self {
        case .text, .nested: .primary
        default: hue.ink
        }
    }

    var symbol: String {
        switch self {
        case .text: "textformat"
        case .integer: "number"
        case .floating: "plusminus"
        case .boolean: "checkmark.circle"
        case .temporal: "calendar"
        case .binary: "memorychip"
        case .nested: "list.bullet.indent"
        }
    }
}

extension ColumnDescriptor {
    var kind: FieldKind {
        if !isReadable || isRepeated { return .nested }
        switch logicalType {
        case .string, .enumeration, .json: return .text
        case .integer: return .integer
        case .decimal: return .floating
        case .date, .time, .timestamp: return .temporal
        case .uuid, .bson: return .binary
        case .list, .map: return .nested
        default: break
        }
        switch physicalType {
        case .boolean: return .boolean
        case .int32, .int64: return .integer
        case .float, .double: return .floating
        case .int96: return .temporal
        case .byteArray: return .text  // unannotated byte arrays are shown as text when they are valid UTF-8
        case .fixedLenByteArray: return .binary
        }
    }
}

extension CompressionCodec {
    var hue: Hue {
        switch self {
        case .uncompressed: .gray
        case .snappy: .green
        case .gzip: .orange
        case .zstd: .blue
        case .lz4, .lz4Raw: .teal
        case .brotli, .lzo: .purple
        }
    }

    /// Text color for the codec name.
    var ink: Color { hue.ink }
}
