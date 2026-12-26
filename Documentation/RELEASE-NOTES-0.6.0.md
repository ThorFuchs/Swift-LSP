# Swift-LSP 0.6.0

This release adds renaming and formatting: an editor asks the server for the
edits and applies them when it wants to.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.6.0")
```

## What's new

- **Rename.** `renameTarget(text:offset:)` on `EditorDocumentClient` and
  `EditorLanguageModel` tells what would be renamed and its current name;
  `rename(text:offset:to:)` returns the edits by document. Servers without
  `prepareProvider` rename the identifier at the offset. Errors, such as for
  an invalid name, are thrown with the server's message.
- **Formatting.** `formatting(text:range:options:)` returns the edits for the
  whole document or a UTF-16 range.
- **`DocumentEdits`.** One document's edits, with `utf16Edits(in:)` and
  `applied(to:)`. `EditorTranslation.codeFix(_:title:in:)` turns them into a
  Swift-Highlight `CodeFix`, which `CodeTextView.applyFix(_:)` applies as one
  undoable step.
- **Renames across files.** SourceKit-LSP finds other files through its index.
  `waitForIndex()` waits until that is complete, and `filesChanged(_:)`
  reports files the app changed on disk, so the next rename knows them.
- `LanguageFeatures` has the same requests without an editor.

```swift
try await client.waitForIndex()
if let documents = try await client.rename(text: text, offset: offset, to: "Tally") {
    // Apply the edits, save the files, then:
    try await client.filesChanged(documents.map(\.uri))
}
```

Edits for another text than the one asked about are dropped: the methods then
return `nil`. Workspace edits that create, rename or delete files aren't
supported and throw `WorkspaceEditError.fileOperations`.

## Compatibility

No public API is removed or changed. `ClientCapabilities.swiftLSP` now also
announces rename, formatting and `documentChanges`. Requirements are
unchanged: Swift-JSON 1.12.0 or later or 2.x, Swift-Highlight 1.10.0 or later,
`swift-tools-protocols` 0.0.10 or later 0.0.x, Swift tools 6.4; macOS 15,
iOS 18 and Linux. `SwiftLSPEditor` requires macOS 27 or iOS 27.

See the [changelog](../CHANGELOG.md) for details.
