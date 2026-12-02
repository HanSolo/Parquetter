# Parquetter

A native macOS app for exploring [Apache Parquet](https://parquet.apache.org) files: browse the data,
inspect the schema and file metadata, pick the fields you care about, sort and search.

Parquetter reads files with its own Parquet reader written in Swift (`ParquetKit`).
It has no third-party dependencies and never sends your data anywhere; files are opened locally.

## Features

- **Data view**: table of the selected fields, with the field type shown in each column header.
  Click a header to sort by that field; null values always sort last.
- **Field selection**: tick the fields to show in the sidebar (All / None). Only selected fields are decoded,
  so wide files stay fast.
- **Search**: filter rows by text across all visible fields (case- and diacritic-insensitive).
  Matches are highlighted and the title bar shows the match count. In the Schema view the same field filters by field name.
- **Schema view**: physical and logical type, repetition, compression, encodings, min / max, null count and size per field.
- **Metadata view**: created-by, format version, row groups, footer size and the key/value metadata
  (JSON such as `parquet.avro.schema` is pretty-printed and selectable).
- **Colors by type**: text, integers, floating point / decimal, booleans, dates and times, and binary each have
  their own color and icon, used in the sidebar, the table and the schema view.
- Open files with ⌘O, the toolbar button, or by dragging a `.parquet` file onto the window.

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
| Schema | Flat columns and optional nested structs |
| Not supported | Repeated columns (LIST / MAP): they appear in the schema but are greyed out in the sidebar and not shown in the table |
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
    Parquetter/                  SwiftUI app
      ParquetterApp.swift          app entry point and menu commands
      ViewerModel.swift            state: open file, selected fields, sorting, search, lazy column loading
      ContentView.swift            window layout, toolbar, sidebar with the field list
      DataTableView.swift          data table and cell rendering
      SchemaView.swift             schema and statistics table
      MetadataView.swift           file and key/value metadata
      FieldKind.swift              colors and icons per field type
      Assets.xcassets              app icon and accent color
    Tests/
      ZstdTests.swift              ZSTD decoder tests (not part of the Xcode project until you add a test target)
    scripts/                     Python reference decoders used to cross-check the Swift code
      inspect_parquet.py           prints footer, schema, encodings and statistics of a Parquet file
      ref_decode.py                decodes all columns of a (flat, uncompressed or dictionary-encoded) file
      zstd_ref.py                  reference ZSTD decoder
      zstd_test.py                 checks zstd_ref.py against libzstd (needs libzstd.so.1 on the machine)

## How it works

- The file is memory-mapped. The reader parses the footer (Thrift) to get the schema, row groups and statistics.
- A column is decoded only when its field is selected: for each row group the reader decodes the pages
  (decompression, definition levels, dictionary or plain values) and applies logical types.
- Sorting works on index permutations, and sorting and searching run in the background.

## Testing

The ZSTD decoder was ported from a Python reference implementation (`scripts/zstd_ref.py`) that was verified against
libzstd output (levels -5 to 22, with and without checksum or content size, multiple and skippable frames).
`ZstdTests.swift` contains test vectors generated the same way. The Xcode project needs a Unit Testing Bundle target
(Swift Testing) to run them; the tests use `@testable import Parquetter`.

`scripts/ref_decode.py` is a small Python Parquet decoder (uncompressed pages only) that was used to cross-check the Swift
reader on a sample file; run it with `python3 scripts/ref_decode.py file.parquet`.

## Known limitations

- DECIMAL values larger than 2^53 lose precision because they are displayed through `Double`.
- Whole columns are decoded into memory when selected; very large files with many selected fields need correspondingly much memory.
- Repeated (LIST / MAP) columns are not displayed yet.

## License

No license has been chosen yet. Add a `LICENSE` file before sharing the code.
