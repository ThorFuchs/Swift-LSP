# Swift-LSP

A Language Server Protocol client, and the server side to write language
servers, for Swift apps on macOS, iOS and Linux.

Swift-LSP connects editors to language servers such as `sourcekit-lsp`,
`clangd`, `rust-analyzer`, `typescript-language-server` or `pyright`. It's the
IDE layer on top of [Swift-Highlight](https://github.com/ThorFuchs/Swift-Highlight):

- **Swift-Highlight** colors code instantly and everywhere, without a server.
  That's all a non-IDE app needs.
- **Swift-LSP** refines it with semantic tokens and diagnostics, then hover,
  completion, navigation and refactoring, once a server answers.

> **Status:** early. The connection, a process transport, the lifecycle,
> document sync, semantic tokens, diagnostics, outlines, completion, hover and
> go to definition work against `sourcekit-lsp`, also inside
> Swift-Highlight's editor. Remote transports and refactoring follow the
> [plan](https://github.com/ThorFuchs/Swift-LSP/issues/1).

## Building blocks

| Part | Source |
| --- | --- |
| LSP model types (requests, notifications, capabilities, semantic tokens) | `LanguageServerProtocol` from [swiftlang/swift-tools-protocols](https://github.com/swiftlang/swift-tools-protocols), maintained by Swift.org alongside SourceKit-LSP |
| JSON for every message | [Swift-JSON](https://github.com/ThorFuchs/Swift-JSON), through `LSPCodec` |
| JSON-RPC, transports, document sync, editor overlay | This package |

```swift
import Foundation
import LanguageServerProtocol
import SwiftLSP

let transport = ProcessTransport(executable: URL(fileURLWithPath: "/usr/bin/sourcekit-lsp"))
let connection = LanguageServerConnection(transport: transport)
try await connection.start()
let result = try await connection.initialize(InitializeRequest(
    rootURI: nil,
    capabilities: ClientCapabilities(general: GeneralClientCapabilities(positionEncodings: [.utf16])),
    workspaceFolders: nil
))
// … requests, notifications …
try await connection.shutdown()
```

`SwiftLSPEditor` puts it in Swift-Highlight's editor: an
`EditorLanguageSession` connects a `CodeTextView` to a server, sends its
edits incrementally and shows semantic tokens over the syntax colors and
diagnostics as underlines, gutter marks and inline messages. It also offers
the server's completions, shows hover information when the pointer rests on
a symbol, and goes to definitions on Command-click: in the same document it
selects them, others go to its `onDefinition`. In SwiftUI,
`EditorLanguageModel` feeds `CodeEditor`'s `codeSemanticHighlights(_:)` and
`codeDiagnostics(_:)`, its `completions`, `hover` and `definitions` fit
`codeCompletions`, `codeHover` and `codeDefinition`, and its `outline` lists
the document's symbols or headings for an outline sidebar. `fixes(for:in:)`
returns the server's quick fixes (`textDocument/codeAction`) for the editor's
`codeFixes(provider:)`. `renameTarget`, `rename` and `formatting` return the
server's edits for renaming a symbol, usually in several files, and for
formatting the document or a selection; the app decides when to apply them.

For editors, `DocumentSynchronizer` sends a text view's edits as coalesced
incremental changes, `SemanticTokensClient` returns semantic tokens as UTF-16
ranges together with the text they describe, `DiagnosticsStore` collects
published diagnostics, and `DocumentOutline` requests
`textDocument/documentSymbol` and returns a tree of `OutlineItem`s with UTF-16
ranges. `LanguageFeatures` asks for completions, hover, definitions and
references at a UTF-16 offset, once the server has the text that offset
refers to, and `DocumentLocation` holds the places definitions and
references point to. It also asks for renames and formatting, whose
`DocumentEdits` apply to an editor's text or a file's. Initialize with `ClientCapabilities.swiftLSP` to
advertise all of it.

## Writing a language server

The same package serves the other end. `LanguageClientConnection` passes a
client's requests and notifications to your `LanguageServerHandler`, in
order, and follows the protocol's lifecycle. An executable runs it over
standard input and output; an app runs it in-process over an
`InMemoryTransport`, with its editor connected to the other end:

```swift
struct EchoServer: LanguageServerHandler {
    func handle(_ request: any _RequestType, connection: LanguageClientConnection) async -> LSPResult<any ResponseType> {
        switch request {
        case is InitializeRequest:
            return .success(InitializeResult(capabilities: ServerCapabilities(hoverProvider: .bool(true))))
        case is ShutdownRequest:
            return .success(VoidResponse())
        default:
            return .failure(.methodNotFound(type(of: request).method))
        }
    }
}

let connection = LanguageClientConnection(transport: FileHandleTransport.standardIO, handler: EchoServer())
let clean = try await connection.run()   // after `exit`
exit(clean ? 0 : 1)
```

`ProcessTransport` runs on macOS and Linux. Inside the macOS App Sandbox it
can only launch executables in the app's bundle, and iOS apps can't launch
processes; a remote transport is planned for both.

## Installation

```swift
dependencies: [
    .package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.6.0")
],
targets: [
    .target(name: "YourTarget", dependencies: [
        .product(name: "SwiftLSP", package: "Swift-LSP"),
        // Add SwiftLSPEditor to connect Swift-Highlight's editor
        // (macOS 27, iOS 27).
    ])
]
```

Before 1.0.0, a minor version may change API. `from: "0.6.0"` accepts every
version below 1.0.0.

## Requirements

Swift tools 6.4 and Swift 6 language mode; macOS 15, iOS 18 and Linux, like
the other packages of this ecosystem.

All dependencies use version requirements, so Swift-LSP can be used by
version: Swift-JSON 1.12 or later, or 2.x, Swift-Highlight 1.10.0 or later (only for
`SwiftLSPEditor`), and `swift-tools-protocols` 0.0.10 up to, but not
including, 0.1.0. Its 0.0.x releases may change API, so that requirement
stays below 0.1.0, and CI builds against the newest matching release.

## License

Apache License 2.0. See [LICENSE](LICENSE) and
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
