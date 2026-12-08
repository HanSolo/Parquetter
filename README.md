# Parquetter

A native macOS app for exploring [Apache Parquet](https://parquet.apache.org) files: browse the data, inspect the
schema and file metadata, pick the fields you care about, sort, search, filter by value, and export what you see
as CSV or Parquet.

Parquetter reads and writes Parquet with its own code written in Swift (`ParquetKit`). It has no third-party
dependencies and never sends your data anywhere: files are opened locally, and exports are written only to a file you choose.
The file you open is never changed.

## Features

- **Data view**: table of the selected fields. Each column header shows the field name and, below it in a smaller,
  lighter font, the field type in brackets, e.g. `[STRING]`. Headers are centered; text cells are left aligned and
  numbers right aligned. Click a header to sort by that field; NULL values always sort last.
- **Field selection**: tick the fields to show in the sidebar (All / None). Only selected fields are decoded,
  so wide files stay fast.
- **Column widths fit the content**: after a file is opened, every column is as wide as its header and its widest cell
  (up to a limit). Resize a column by hand as usual; "Fit columns" (next to the filters) resets all columns.
- **Search**: filter rows by text across all visible fields (case- and diacritic-insensitive).
  Matches are highlighted and the title bar shows the match count. In the Schema view the same field filters by field name.
- **Value filters**: ⌥⌘F or "Add filter" above the table. The offered conditions depend on the field type
  (see *Filtering*). Filters work on any field, shown or not, are combined with AND, and show up as removable chips.
  Right-click a cell for "Show only rows with this value" / "Hide rows with this value".
- **Lists and maps**: LIST and MAP fields are shown as one column each, e.g. `["a", "b"]` or `{"x": 1}`
  (see *Lists and maps*).
- **Export**: the toolbar "Export" menu writes what the table shows (the shown fields, the rows that pass search and
  filters, in the current sort order) as CSV (⇧⌘E) or as a new Parquet file (⌥⌘E). See *Export*.
- **Schema view**: physical and logical type, repetition, compression, encodings, min / max, null count and size per field.
- **Metadata view**: created-by, format version, row groups, footer size and the key/value metadata
  (JSON such as `parquet.avro.schema` is pretty-printed and selectable).
- **Colors by type**: text, integers, floating point / decimal, booleans, dates and times, binary and lists / maps each
  have their own pastel color and icon, readable in light and dark mode (see *Colors*).
- **Start screen**: while no file is open, the window shows the app icon, name and version (from the target's
  Identity settings: Version and Build). The standard About window in the app menu shows the same.
- Open files with ⌘O, the toolbar button, or by dragging a `.parquet` file onto the window.

## Filtering

| Field type | Conditions |
|---|---|
| Text (STRING, ENUM, JSON, UUID, plain byte arrays) | contains, does not contain, equals, does not equal, begins with, ends with, is one of (comma separated), matches regex, with an **Ignore case** option |
| Numbers (integers, unsigned, FLOAT, DOUBLE, DECIMAL) | `=`, `≠`, `<`, `≤`, `>`, `≥`, range `x..y`, is one of (`1, 3, 5`) |
| Dates, timestamps, times | the same as numbers, with operands such as `2024-05-01`, `2024-05-01 12:30:00.123`, `12:30` |
| Booleans | is true, is false |
| Lists and maps | has element (has key for maps), an element contains, is empty, is not empty, number of elements (`3` or `1..5`), with **Ignore case** for the text conditions |
| All types | is NULL, is not NULL |

- Ranges include both ends. `..` or `...` or `…` separates the ends, and one end may be left out: `5..` means at least 5, `..9` at most 9.
- A date or time without a finer part stands for the whole interval: `= 2024-05-01` on a timestamp field matches the whole day,
  `> 2024-05-01` starts after that day, `<= 2024-05-01` includes it. The same holds for `12:30` (the whole minute).
- Dates and times are compared as stored, which is how they are displayed (UTC, no time zone conversion).
- NULL cells only match "is NULL", also for "does not equal" and "does not contain".
- FLOAT fields are 32 bit: operands are rounded to 32 bit as well, so `= 0.1` finds a stored 0.1.

## Lists and maps

- A LIST field is one column; its cells show the elements, e.g. `["a", "b", null]` or `[[1, 2], []]`.
  The header shows the type as `[LIST<STRING>]`. At most 50 elements per level are shown in a cell (hover for the
  cell text); CSV export writes all of them.
- A MAP whose key and value are plain fields is one column showing `{"x": 1, "y": null}`, typed `MAP<STRING, INT64>`.
  Its key column is listed greyed out in the sidebar. Maps with nested values are shown as separate list columns.
- A list of structs is shown as one list column per struct field (`points.x`, `points.y`).
- Internal wrapper names (`list`, `element`, `key_value`) are left out of field names: `tags.list.element` is shown as `tags`.
- Both the standard 3-level LIST layout and the older 2-level layouts (Avro, Thrift, protobuf writers) are read.
- Sorting compares element by element, then by length.

## Export

- **CSV**: RFC 4180 (comma separated, CRLF line ends, quotes only where needed), UTF-8 without byte order mark.
  The first line holds the field names. NULL becomes an empty field; values are written as displayed
  (dates and timestamps as `2024-05-01 12:30:45.123`, numbers with `.` as decimal point), binary values as full hex,
  lists and maps as `["a", "b"]` / `{"x": 1}` with all elements.
- **Parquet**: one row group, PLAIN encoding, uncompressed, data pages of up to 20,000 rows. Field names, physical and
  logical types are kept. Nested structs are flattened to top-level fields named with the dotted path (`address.city`).
  The key/value metadata of the source file is not copied, because an embedded Arrow or Avro schema would no longer
  match the exported fields. List and map fields can't be exported to Parquet yet: the menu item is disabled while one
  is shown (CSV includes them).

## Colors

The palette lives in `FieldKind.swift` (`Hue`). Each hue has two roles with a light-mode and a dark-mode value:

- **tint**: soft pastel for icons, badges and chip backgrounds (about 2.4:1 contrast against white, 6.6:1 against the dark background).
- **ink**: for text. Deeper in light mode (at least 4.5:1 on the light sidebar grey), light pastel in dark mode (at least 7.5:1).

Pastel text on a white background is not readable, which is why text uses the deeper ink variant in light mode.
To change a hue, edit its row in `scripts/palette.py`, run the script (it checks the contrast targets and prints the Swift values)
and copy the values into `Hue.shades`. `scripts/preview.py` renders a light/dark preview image.

## Requirements

- macOS 26 or later
- Xcode 26 to build

## Build and run

1. Open `Parquetter.xcodeproj` in Xcode.
2. Check the two target settings below.
3. Select the **Parquetter** scheme and run (⌘R).

### Target settings

- **Default Actor Isolation = nonisolated** (Build Settings → Swift Compiler - Concurrency).
  `ParquetKit` is part of the app target and decodes off the main thread. With the Xcode 26 default (`MainActor`) the
  parser would be main-actor isolated and background calls produce warnings (errors in Swift 6 language mode).
  `ViewerModel` is explicitly marked `@MainActor`, and the SwiftUI views are main-actor isolated through their protocols.
- **App Sandbox → File Access → User Selected File = Read/Write** (Signing & Capabilities).
  Read is enough for opening files, but the export save panel needs Read/Write; with Read Only macOS refuses to show it.

## Supported Parquet features

| Area | Support |
|---|---|
| Compression | UNCOMPRESSED, SNAPPY, GZIP, LZ4_RAW, ZSTD (pure Swift, no dictionaries) |
| Encodings | PLAIN, PLAIN_DICTIONARY / RLE_DICTIONARY, RLE (booleans), DELTA_BINARY_PACKED, DELTA_LENGTH_BYTE_ARRAY, DELTA_BYTE_ARRAY, BYTE_STREAM_SPLIT |
| Pages | Data page v1 and v2, dictionary pages |
| Types | All physical types; STRING / ENUM / JSON, DATE, TIME, TIMESTAMP (milli / micro / nano), INT96 timestamps, DECIMAL, UUID, unsigned integers. FLOAT values are shown as the shortest text for the stored 32-bit value (`0.1`, not `0.10000000149011612`) |
| Schema | Flat columns, nested structs, LIST (standard 3-level and legacy 2-level), MAP, lists of lists, lists of structs |
| Writing | CSV and Parquet export of the visible data (see *Export*) |
| Not supported | BROTLI, LZO, Hadoop-style LZ4, ZSTD dictionaries, encrypted files, page index and bloom filters |

## Project structure

    Parquetter.xcodeproj
    ParquetKit/                  Parquet reader and writers (no UI code)
      Thrift.swift                 Thrift compact protocol reader (footer and page headers)
      Metadata.swift               footer model: schema, row groups, column chunks, statistics, logical types, LIST/MAP naming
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
      ViewerModel.swift            state: open file, selected fields, sorting, search, filters, export, lazy column loading
      ContentView.swift            window layout, toolbar, sidebar with the field list
      AppInfo.swift                app name, version and icon from the bundle; start screen
      DataTableView.swift          data table, column headers, cell rendering and cell context menu
      FilterViews.swift            filter bar, filter chips and the "Add filter" popover
      ExportMenu.swift             toolbar "Export" menu and save panel
      SchemaView.swift             schema and statistics table
      MetadataView.swift           file and key/value metadata
      ColumnSizer.swift            measures headers and cells to work out column widths
      FieldKind.swift              adaptive pastel palette (Hue), colors and icons per field type
      Assets.xcassets              app icon and accent color
    Tests/                       Swift Testing suites (need a test target, see Testing)
      ZstdTests.swift              ZSTD decoder test vectors generated with libzstd
      FilterTests.swift            filter tests (about 2,000 generated vectors plus readable cases)
      ColumnSizerTests.swift       column width tests (relations and limits, not pixel values)
      NestedTests.swift            LIST / MAP reading, display, sorting, filters and CSV (embedded sample file)
      ExportTests.swift            CSV layout, FLOAT display, Parquet round trip (export, then read back with ParquetKit)
    scripts/                     Python tools used to cross-check the Swift code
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
  (decompression, repetition and definition levels, dictionary or plain values) and applies logical types.
- For LIST and MAP fields the entries are rebuilt into nested lists from their repetition and definition levels
  (record assembly as in the Dremel paper). A MAP's key and value columns are read together and combined.
- While a file opens, the table stays hidden until the selected fields are decoded. `ColumnSizer` then measures each
  header and the cells most likely to be the widest (the longest strings, the longest formatted values of a sample, the
  smallest and largest number) with CoreText, and the table is built with those widths.
- Sorting works on index permutations, and sorting, searching, filtering and exporting run in the background.
- A filter turns into a closure for the field's type once, then runs over the decoded column to produce a row mask.
  Search and filter masks are combined and applied to the sorted row order.
- An export takes the visible fields and the current row order, writes the file in memory and saves it atomically.

## Testing

The test files in `Tests/` use Swift Testing and `@testable import Parquetter`. To run them, add a Unit Testing Bundle
target to the project and add the files to it.

- `ZstdTests.swift`: the ZSTD decoder was ported from a Python reference implementation (`scripts/zstd_ref.py`) that was
  verified against libzstd output (levels -5 to 22, with and without checksum or content size, multiple and skippable
  frames). The test vectors were generated the same way.
- `FilterTests.swift`: a table of generated vectors whose expected results come from an independent Python model
  (exact fractions, `datetime`, `re`), not from the Swift code. Regenerate it with
  `python3 scripts/filter_ref.py --swift Tests/FilterTests.swift --module Parquetter`.
- `NestedTests.swift`: reads an embedded sample file with LIST, nested LIST, legacy repeated, MAP and list-of-struct
  fields. The assembly algorithm was checked in `scripts/nested_ref.py` against an independent shredder over 3,000 random schemas.
- `ExportTests.swift`: exports with the Swift writer and reads the result back with ParquetKit. The writer was also ported
  to Python (`scripts/export_ref.py`) and checked with a separate reader. An exported file can be checked independently with
  `duckdb -c "select * from 'export.parquet' limit 5"` or `python3 -c "import pyarrow.parquet as pq; print(pq.read_table('export.parquet'))"`.
- `ColumnSizerTests.swift`: relations and limits of the width calculation.

`scripts/ref_decode.py` is a small Python Parquet decoder (uncompressed pages only) that was used to cross-check the Swift
reader on a sample file; run it with `python3 scripts/ref_decode.py file.parquet`.

## Known limitations

- DECIMAL values with more than 15 significant digits lose precision because they are held as `Double`.
  This also applies to Parquet exports.
- Whole columns are decoded into memory when selected, and exports are built in memory before they are written;
  very large files need correspondingly much memory.
- Exported Parquet files are uncompressed and carry no statistics, so they are larger than typical source files.
- LIST / MAP support was tested with a generated sample file, not yet with files from Spark, Arrow or other writers.
- Column widths are estimates: they come from measuring text with the system font plus guessed cell insets, not from AppKit,
  so a cell can occasionally show "…" or leave a little extra space. The padding constants are at the top of `ColumnSizer.swift`.
  Widths are capped at 480 points, and "Fit columns" rebuilds the table, which also resets the scroll position.
- Filter operands are not editable in place: remove the chip and add the filter again.
- Text filters compare the displayed text; for binary values that is the hex string (long values are truncated).
- A filter on a field that is not shown still decodes that field fully.

## License

Apache 2.0 license