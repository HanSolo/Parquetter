import AppKit
import CoreText

extension ColumnDescriptor {
    /// Second line of the table column header, e.g. `[TIMESTAMP(MILLIS, UTC)]`.
    var typeLabel: String { "[\(shortTypeName)]" }
}

/// Works out how wide a table column has to be to show its header and its widest cells.
///
/// SwiftUI's `Table` cannot size a column to its content, so the text is measured here (CoreText, system font
/// at the size `Table` uses) and the result is used as the column's starting width. The padding constants are
/// estimates of the cell insets, not values read from AppKit.
enum ColumnSizer {
    static let minimumWidth: CGFloat = 70
    static let maximumWidth: CGFloat = 480

    /// Space around the text of a cell, and around a header (inset plus sort indicator).
    private static let cellPadding: CGFloat = 22
    private static let headerPadding: CGFloat = 36

    /// Header text: the field name, and below it the type in a smaller, lighter font (see `ColumnHeaderLabel`).
    static let nameFontSize: CGFloat = 13
    static let typeFontSize: CGFloat = 10

    /// Width for a column with the given header and values. Runs on any thread.
    static func fittingWidth(header: String, typeLabel: String, values: [CellValue], kind: FieldKind) -> CGFloat {
        let cellFont = NSFont.systemFont(ofSize: 13)
        let nameFont = NSFont.systemFont(ofSize: nameFontSize, weight: .semibold)
        let typeFont = NSFont.systemFont(ofSize: typeFontSize, weight: .light)

        let headerWidth = max(measure(header, font: nameFont), measure(typeLabel, font: typeFont)) + headerPadding

        var content: CGFloat = 0
        if kind == .boolean {
            // Symbol, gap and the longer of "true" / "false".
            content = measure("false", font: cellFont) + 16 + 6 + cellPadding
        } else {
            for text in widestTexts(values) {
                content = max(content, measure(firstLine(text), font: cellFont))
            }
            content += cellPadding
        }
        return min(maximumWidth, max(minimumWidth, headerWidth, content))
    }

    // MARK: Candidates

    /// The cells most likely to be the widest ones: the longest strings, the longest formatted values of a sample,
    /// and the smallest and largest number (their text is the longest for integers).
    static func widestTexts(_ values: [CellValue], keep: Int = 12, sampleLimit: Int = 20_000) -> [String] {
        var top: [(score: Int, index: Int)] = []  // ascending by score, at most `keep` entries

        func consider(_ score: Int, _ index: Int) {
            if top.count == keep, score <= top[0].score { return }
            let position = top.firstIndex { $0.score > score } ?? top.count
            top.insert((score: score, index: index), at: position)
            if top.count > keep { top.removeFirst() }
        }

        // Strings are cheap to score, so all of them are looked at. Formatting other values is slower,
        // so very large columns are sampled.
        let stride = max(1, values.count / sampleLimit)
        var smallest: Int?
        var largest: Int?

        for index in values.indices {
            let value = values[index]
            switch value {
            case .null:
                continue
            case .string(let s):
                consider(s.utf16.count, index)
            case .int, .uint, .float, .double, .decimal:
                if let low = smallest {
                    if CellValue.compare(value, values[low]) < 0 { smallest = index }
                } else {
                    smallest = index
                }
                if let high = largest {
                    if CellValue.compare(value, values[high]) > 0 { largest = index }
                } else {
                    largest = index
                }
                if index % stride == 0 { consider(value.displayString.utf16.count, index) }
            default:
                if index % stride == 0 { consider(value.displayString.utf16.count, index) }
            }
        }

        var indices = top.map(\.index)
        for extreme in [smallest, largest] {
            if let extreme, !indices.contains(extreme) { indices.append(extreme) }
        }
        return indices.map { index -> String in
            if case .string(let s) = values[index] { return s }
            return values[index].displayString
        }
    }

    // MARK: Measuring

    /// Cells are drawn on one line, so only the first line counts (and at most the first 400 characters).
    private static func firstLine(_ text: String) -> String {
        let line = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return String(line.prefix(400))
    }

    private static func measure(_ text: String, font: NSFont) -> CGFloat {
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}
