# Parquetter

A native macOS app for exploring [Apache Parquet](https://parquet.apache.org) files: browse the data,
inspect the schema and file metadata, pick the fields you care about, sort and search.

Parquetter reads files with its own Parquet reader written in Swift (`ParquetKit`).
It has no third-party dependencies and never sends your data anywhere; files are opened locally.

## Features

- **Data view**: table of the selected fields. Each column header shows the field name and, below it in a smaller,
  lighter font, the field type in brackets, e.g. `[STRING]`.
  Click a header to sort by that field; null values always sort last.
- **Field selection**: tick the fields to show in the sidebar (All / None). Only selected fields are decoded,
  so wide files stay fast.
- **Search**: filter rows by text across all visible fields (case- and diacritic-insensitive).
  Matches are highlighted and the title bar shows the match count. In the Schema view the same field filters by field name.
- **Value filters**: ⌥⌘F or "Add filter" above the table. The offered conditions depend on the field type (see below).
  Filters work on any field, shown or not, are combined with AND, and show up as removable chips.
  Right-click a cell for "Show only rows with this value" / "Hide rows with this value".
- **Column widths fit the content**: each column starts as wide as its header and its widest cell (up to a limit).
  Resize a column by hand as usual; "Fit columns" (next to the filters) resets all columns to the fitted widths.
- **Export**: the toolbar "Export" menu writes what the table shows (the shown fields, the rows that pass search and filters,
  in the current sort order) as CSV (⇧⌘E) or as a new Parquet file (⌥⌘E). See *Export* below.
- **Schema view**: physical and logical type, repetition, compression, encodings, min / max, null count and size per field.
- **Metadata view**: created-by, format version, row groups, footer size and the key/value metadata
  (JSON such as `parquet.avro.schema` is pretty-printed and selectable).
- **Colors by type**: text, integers, floating point / decimal, booleans, dates and times, and binary each have
  their own pastel color and icon, used in the sidebar, the table, the filter chips and the schema view.
  Every color has a light-mode and a dark-mode variant, and a deeper "ink" variant for text, see *Colors* below.
- Open files with ⌘O, the toolbar button, or by dragging a `.parquet` file onto the window.
- **Start screen**: while no file is open, the window shows the app icon, name and version (from the target's
  Identity settings: Version and Build). The standard About window (app menu) shows the same.

## Filtering

| Field type | Conditions |
|---|---|
| Text (STRING, ENUM, JSON, UUID, plain byte arrays) | contains, does not contain, equals, does not equal, begins with, ends with, is one of (comma separated), matches regex, with an **Ignore case** option |
| Numbers (integers, unsigned, FLOAT, DOUBLE, DECIMAL) | `=`, `≠`, `<`, `≤`, `>`, `≥`, range `x..y`, is one of (`1, 3, 5`) |
| Dates, timestamps, times | the same as numbers, with operands such as `2024-05-01`, `2024-05-01 12:30:00.123`, `12:30` |
| Booleans | is true, is false |
| All types | is NULL, is not NULL |

- Ranges include both ends. `..` or `...` or `…` separates the ends, and one end may be left out: `5..` means at least 5, `..9` at most 9.
- A date or time without a finer part stands for the whole interval: `= 2024-05-01` on a timestamp field matches the whole day,
  `> 2024-05-01` starts after that day, `<= 2024-05-01` includes it. The same holds for `12:30` (the whole minute).
- Dates and times are compared as stored, which is how they are displayed (UTC, no time zone conversion).
- NULL cells only match "is NULL", also for "does not equal" and "does not contain".
- FLOAT fields are 32 bit: operands are rounded to 32 bit as well, so `= 0.1` finds a stored 0.1.
- List and map fields have their own conditions, see *Lists and maps*.

## Colors

The palette lives in `FieldKind.swift` (`Hue`). Each hue has two roles with a light-mode and a dark-mode value:

- **tint**: soft pastel for icons, badges and chip backgrounds (about 2.4:1 contrast against white, 6.6:1 against the dark background).
- **ink**: for text. Deeper in light mode (at least 4.5:1 on the light sidebar grey), light pastel in dark mode (at least 7.5:1).

Pastel text on a white background is not readable, which is why text uses the deeper ink variant in light mode.
To change a hue, edit its row in `scripts/palette.py`, run the script (it checks the contrast targets and prints the Swift values)
and copy the values into `Hue.shades`. `scripts/preview.py` renders a light/dark preview image.

## Export

- **CSV**: RFC 4180 (comma separated, CRLF line ends, quotes only where needed), UTF-8 without byte order mark.
  The first line holds the field names. NULL becomes an empty field; values are written as displayed
  (dates and timestamps as `2024-05-01 12:30:45.123`, numbers with `.` as decimal point), binary values as full hex.
- **Parquet**: one row group, PLAIN encoding, uncompressed, data pages of up to 20,000 rows. Field names, physical and
  logical types are kept. Nested structs are flattened to top-level fields named with the dotted path (`address.city`).
  The key/value metadata of the source file is not copied, because an embedded Arrow or Avro schema would no longer
  match the exported fields.
- Exporting needs **App Sandbox → File Access → User Selected File = Read/Write** (Signing & Capabilities). With Read Only
  the save fails with a permission error.

## Lists and maps

- A LIST field is one column; its cells show the elements, e.g. `["a", "b", null]` or `[[1, 2], []]`.
  The header shows the type as `[LIST<STRING>]`. At most 50 elements per level are shown (hover for the cell text);
  CSV export writes all of them.
- A MAP whose key and value are plain fields is one column showing `{"x": 1, "y": null}`, typed `MAP<STRING, INT64>`.
  The key column is listed greyed out in the sidebar. Maps with nested values are shown as separate list columns.
- A list of structs is shown as one list column per struct field (`points.x`, `points.y`).
- Internal wrapper names (`list`, `element`, `key_value`) are left out of field names.
- Filters for lists and maps: has element (has key for maps), an element contains, is empty, is not empty,
  number of elements (`3` or a range such as `1..5`), is NULL.
- Sorting compares element by element, then by length.
- Parquet export supports plain fields only; hide list and map fields first (CSV export includes them).

## Requirements

- macOS 26 or later
- Xcode 26 to build

## Build and run

1. Open `Parquetter.xcodeproj` in Xcode.
2. Select the **Parquetter** scheme and run (⌘R).

### Swift concurrency setting

`ParquetKit` is part of the app target and does its decoding off the main thread. The target therefore needs
**Build Settings → Swift Compiler - Concurrency → Default Actor Isolation = nonisolated**.
With the Xcode 26 default (`MainActor`) the parser would be main-actor isolated and background calls
produce warnings (errors in Swift 6 language mode). `ViewerModel` is explicitly marked `@MainActor`, and the SwiftUI views
are main-actor isolated through their protocols.

## Supported Parquet features

| Area | Support |
|---|---|
| Compression | UNCOMPRESSED, SNAPPY, GZIP, LZ4_RAW, ZSTD (pure Swift, no dictionaries) |
| Not supported | BROTLI, LZO, Hadoop-style LZ4, ZSTD dictionaries |
| Encodings | PLAIN, PLAIN_DICTIONARY / RLE_DICTIONARY, RLE (booleans), DELTA_BINARY_PACKED, DELTA_LENGTH_BYTE_ARRAY, DELTA_BYTE_ARRAY, BYTE_STREAM_SPLIT |
| Pages | Data page v1 and v2, dictionary pages |
| Types | All physical types; STRING / ENUM / JSON, DATE, TIME, TIMESTAMP (milli / micro / nano), INT96 timestamps, DECIMAL, UUID, unsigned integers |
| Schema | Flat columns, nested structs, LIST (standard 3-level and legacy 2-level), MAP, lists of lists, lists of structs |
| Not supported | Encrypted files, page index and bloom filters |

## Project structure

    Parquetter.xcodeproj
    ParquetKit/                  Parquet reader (no UI code)
      Thrift.swift                 Thrift compact protocol reader (footer and page headers)
      Metadata.swift               footer model: schema, row groups, column chunks, statistics, logical types
      ParquetFile.swift            opens a file, reads column chunks and pages, builds column summaries
      Encodings.swift              RLE / bit-packing hybrid, PLAIN, DELTA_*, BYTE_STREAM_SPLIT
      Decompression.swift          codec dispatch, Snappy, GZIP and LZ4_RAW via the Compression framework
      Zstd.swift                   Zstandard decoder (RFC 8878)
      Values.swift                 CellValue, formatting, sorting and searching helpers
      Nested.swift                 rebuilds LIST and MAP cells from repetition and definition levels
      Filter.swift                 value filters: operators per field type, operand parsing, row masks
      Export.swift                 CSV writer, Parquet writer and Thrift compact protocol writer
    Parquetter/                  SwiftUI app
      ParquetterApp.swift          app entry point and menu commands
      ViewerModel.swift            state: open file, selected fields, sorting, search, filters, lazy column loading
      ContentView.swift            window layout, toolbar, sidebar with the field list
      AppInfo.swift                app name, version and icon from the bundle; start screen
      DataTableView.swift          data table, cell rendering and cell context menu
      FilterViews.swift            filter bar, filter chips and the "Add filter" popover
      ExportMenu.swift             toolbar "Export" menu and save panel
      SchemaView.swift             schema and statistics table
      MetadataView.swift           file and key/value metadata
      ColumnSizer.swift            measures headers and cells to work out column widths
      FieldKind.swift              adaptive pastel palette (Hue), colors and icons per field type
      Assets.xcassets              app icon and accent color
    Tests/
      ZstdTests.swift              ZSTD decoder tests (not part of the Xcode project until you add a test target)
      FilterTests.swift            filter tests (about 2000 generated vectors plus readable cases)
      ColumnSizerTests.swift       column width tests (relations and limits, not pixel values)
      NestedTests.swift            LIST / MAP reading, display, sorting and filters (embedded sample file)
      ExportTests.swift            CSV layout, FLOAT display, Parquet round trip (export, then read back with ParquetKit)
    scripts/                     Python reference decoders used to cross-check the Swift code
      inspect_parquet.py           prints footer, schema, encodings and statistics of a Parquet file
      ref_decode.py                decodes all columns of a (flat, uncompressed or dictionary-encoded) file
      zstd_ref.py                  reference ZSTD decoder
      zstd_test.py                 checks zstd_ref.py against libzstd (needs libzstd.so.1 on the machine)
      filter_ref.py                independent model of the filter semantics; generates the vectors in FilterTests.swift
      nested_ref.py                checks the list assembly against Dremel-style shredding (random schemas)
      nested_sample.py             writes the LIST / MAP sample file embedded in NestedTests.swift
      nested_read.py               reads LIST / MAP files with ports of the Swift schema and assembly logic
      export_ref.py                Python port of the Parquet writer with a read-back check
      sizer_ref.py                 checks the cell selection of ColumnSizer against brute force
      palette.py                   derives the color palette and checks WCAG contrast (light and dark)
      preview.py                   renders palette_preview.png (needs Pillow)

## How it works

- The file is memory-mapped. The reader parses the footer (Thrift) to get the schema, row groups and statistics.
- A column is decoded only when its field is selected: for each row group the reader decodes the pages
  (decompression, definition levels, dictionary or plain values) and applies logical types.
- Sorting works on index permutations, and sorting, searching and filtering run in the background.
- Column widths: when a field has been decoded, `ColumnSizer` measures the header and the cells most likely to be the widest
  (the longest strings, the longest formatted values of a sample, the smallest and largest number) with CoreText.
  The field appears in the table once its width is known and uses it as the starting width.
- A filter turns into a closure for the field's type once, then runs over the decoded column to produce a row mask.
  Search and filter masks are combined and applied to the sorted row order.

## Testing

The ZSTD decoder was ported from a Python reference implementation (`scripts/zstd_ref.py`) that was verified against
libzstd output (levels -5 to 22, with and without checksum or content size, multiple and skippable frames).
`ZstdTests.swift` contains test vectors generated the same way. The Xcode project needs a Unit Testing Bundle target
(Swift Testing) to run them; the tests use `@testable import Parquetter`.

`FilterTests.swift` holds a table of generated test vectors (`scripts/filter_ref.py`). Their expected results come from an
independent Python model (exact fractions, `datetime`, `re`), not from the Swift code. Regenerate the table with
`python3 scripts/filter_ref.py --swift Tests/FilterTests.swift --module Parquetter`.

`scripts/ref_decode.py` is a small Python Parquet decoder (uncompressed pages only) that was used to cross-check the Swift
reader on a sample file; run it with `python3 scripts/ref_decode.py file.parquet`.

## Known limitations

- DECIMAL values with more than 15 significant digits lose precision because they are held as `Double`.
  This also applies to Parquet exports.
- Exports are built in memory before they are written; exporting millions of rows needs correspondingly much memory.
- Exported Parquet files are uncompressed and carry no statistics, so they are larger than typical source files.
- Whole columns are decoded into memory when selected; very large files with many selected fields need correspondingly much memory.
- LIST / MAP support was tested with a generated sample file, not yet with files from Spark, Arrow or other writers.
- Column widths are estimates: they come from measuring text with the system font plus guessed cell insets, not from AppKit,
  so a cell can occasionally show "…" or leave a little extra space. The padding constants are at the top of `ColumnSizer.swift`.
  Widths are capped at 480 points, and "Fit columns" rebuilds the table, which also resets the scroll position.
- Filter operands are not editable in place: remove the chip and add the filter again.
- Text filters compare the displayed text; for binary values that is the hex string (long values are truncated).
- A filter on a field that is not shown still decodes that field fully.

## License

No license has been chosen yet. Add a `LICENSE` file before sharing the code.
