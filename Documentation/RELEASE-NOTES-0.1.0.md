# Swift-LSP 0.1.0

The first release of Swift-LSP, a Language Server Protocol client for Swift
apps on macOS, iOS and Linux. It connects an app to a language server such as
`sourcekit-lsp` and brings semantic tokens and diagnostics into
[Swift-Highlight](https://github.com/ThorFuchs/Swift-Highlight)'s editor.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.1.0")
```

## What's included

- **Connection.** `LanguageServerConnection` frames JSON-RPC messages,
  matches responses to `async` requests, cancels requests with their task,
  delivers notifications as streams, answers server requests and runs the
  lifecycle. `ProcessTransport` launches a server over stdio on macOS and
  Linux; `InMemoryTransport` pairs connections for tests.
- **Documents.** `DocumentSynchronizer` sends a text view's UTF-16 edits as
  coalesced incremental changes, with a fallback to the whole text for
  servers with full sync.
- **Semantic tokens and diagnostics.** `SemanticTokensClient` requests
  tokens, as deltas when the server supports them, and returns UTF-16 ranges
  with the text they describe. `DiagnosticsStore` collects published
  diagnostics per document and version.
- **Editor bridge (`SwiftLSPEditor`, macOS 27 and iOS 27).**
  `EditorLanguageSession` connects Swift-Highlight's `CodeTextView` to a
  server. Semantic tokens appear over the syntax colors, and diagnostics as
  underlines, gutter marks and inline messages. `EditorLanguageModel` does
  the same for SwiftUI's `CodeEditor`, and `EditorDocumentClient` for any
  other editor.

LSP model types come from Swift.org's
[swift-tools-protocols](https://github.com/swiftlang/swift-tools-protocols),
and every message is encoded with
[Swift-JSON](https://github.com/ThorFuchs/Swift-JSON).

## Requirements

Swift tools 6.4; macOS 15, iOS 18 and Linux. `SwiftLSPEditor` requires
macOS 27 or iOS 27 and Swift-Highlight 1.5.1 or later.
`swift-tools-protocols` is required as 0.0.10 up to, but not including,
0.1.0.

Before 1.0.0, a minor version may change API.

## Limitations

- `ProcessTransport` can't launch a server inside the macOS App Sandbox
  unless it's in the app's bundle, and iOS can't launch processes. A remote
  transport is planned.
- Hover, completion, navigation and refactoring aren't implemented yet; see
  the [plan](https://github.com/ThorFuchs/Swift-LSP/issues/1).

## Verification

CI runs on Linux x86_64 and arm64, under Thread Sanitizer and on macOS with
Xcode 27.2, and builds for the iOS Simulator and the documentation.
Integration tests run against the toolchain's `sourcekit-lsp` on Linux and
macOS, including an end-to-end test of `CodeTextView` on macOS. iOS runtime
behavior isn't verified.
