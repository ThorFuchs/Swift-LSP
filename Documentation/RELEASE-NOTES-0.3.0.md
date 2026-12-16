# Swift-LSP 0.3.0

This release adds document outlines: a client asks a server for a file's
symbols and gets a tree it can show as a table of contents.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.3.0")
```

## What's new

- **Outlines.** `DocumentOutline` requests `textDocument/documentSymbol` after
  flushing pending edits and returns a tree of `OutlineItem`s with UTF-16
  ranges, stable tree-position ids for lists, `flattened(_:)` and
  `item(containing:in:)` (the section the cursor is in). Flat
  `SymbolInformation` answers are nested by range.
  `ClientCapabilities.swiftLSP` announces hierarchical document symbols.
- **Editor.** `EditorDocumentClient` asks for the outline after edits
  (`outlineDelay`, `refreshOutline()`, `onOutline`, `providesOutline`), and
  `EditorLanguageModel.outline` holds it for SwiftUI.

The first app built on it is TypstDocs, whose outline sidebar shows a Typst
document's headings.

## Compatibility

No public API is removed or changed; outlines are an addition.
Requirements are unchanged: Swift tools 6.4; macOS 15, iOS 18 and Linux.
`SwiftLSPEditor` requires macOS 27 or iOS 27.

See the [changelog](../CHANGELOG.md) for details.
