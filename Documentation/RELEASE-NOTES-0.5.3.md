# Swift-LSP 0.5.3

This release fixes quick fixes that could come from outdated diagnostics.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.5.3")
```

## Fixed

- **Quick fixes only for delivered diagnostics.**
  `EditorDocumentClient.fixes(for:in:)` read the diagnostics store again, so
  it could ask the server about diagnostics the client had rejected, such as
  those for another document version, or about diagnostics of the text before
  an edit. It now asks only about the diagnostics it last delivered, and only
  while they describe the current text. `EditorLanguageModel` and
  `EditorLanguageSession` use it and get the same fix.

## Behavior change

After an edit there are no quick fixes until the server publishes diagnostics
for the new text. A server that doesn't publish again when its diagnostics
stay the same offers none until its next publication.

## Compatibility

No public API changes. Requirements are unchanged: Swift-JSON 1.12.0 or later
or 2.x, Swift-Highlight 1.10.0 or later, `swift-tools-protocols` 0.0.10 or
later 0.0.x, Swift tools 6.4; macOS 15, iOS 18 and Linux. `SwiftLSPEditor`
requires macOS 27 or iOS 27.

See the [changelog](../CHANGELOG.md) for details.
