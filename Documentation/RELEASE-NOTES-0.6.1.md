# Swift-LSP 0.6.1

This release fixes renames in folders whose path goes through a symbolic link.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.6.1")
```

## Fixed

- **Each file once in a rename.** When the workspace's path goes through a
  symbolic link, such as `/tmp` and `/var` on macOS, SourceKit-LSP names an
  open file both as it was opened and by its real path.
  `LanguageFeatures.rename` returned its edits twice, once for each path. It
  now returns one `DocumentEdits` per file, and the renamed document keeps the
  URI it was opened with. `EditorDocumentClient` and `EditorLanguageModel` use
  it and get the same fix. In other folders nothing changes.

## Compatibility

No public API changes. Requirements are unchanged: Swift-JSON 1.12.0 or later
or 2.x, Swift-Highlight 1.10.0 or later, `swift-tools-protocols` 0.0.10 or
later 0.0.x, Swift tools 6.4; macOS 15, iOS 18 and Linux. `SwiftLSPEditor`
requires macOS 27 or iOS 27.

See the [changelog](../CHANGELOG.md) for details.
