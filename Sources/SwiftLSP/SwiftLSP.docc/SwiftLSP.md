# ``SwiftLSP``

A Language Server Protocol client for Swift apps, built on the Swift.org LSP
model types and Swift-JSON.

## Overview

SwiftLSP connects editors to language servers such as `sourcekit-lsp`,
`clangd` or `rust-analyzer`. It is the semantic layer on top of
Swift-Highlight: Swift-Highlight colors code instantly and everywhere, and
SwiftLSP refines it with semantic tokens, diagnostics and IDE features once a
server answers.

The protocol types come from the `LanguageServerProtocol` module of
`swift-tools-protocols`, maintained by Swift.org alongside SourceKit-LSP.
SwiftLSP adds its own transports and reads and writes every message with
Swift-JSON through ``LSPCodec``.

## Connecting to a server

``LanguageServerConnection`` frames messages over a transport, matches
responses to requests and delivers notifications. ``ProcessTransport`` runs a
server as a child process on macOS and Linux:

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
print(result.capabilities.semanticTokensProvider != nil)

Task {
    for await notification in await connection.notifications() {
        if case .known(let diagnostics as PublishDiagnosticsNotification) = notification {
            print(diagnostics.diagnostics.count)
        }
    }
}

try await connection.shutdown()
```

Requests are `async`: cancelling the awaiting task sends `$/cancelRequest`,
an error response throws `ResponseError`, and a closed connection fails
every pending request. Requests from the server go to a handler; the default
accepts progress and capability registration.

Keep a reference to the connection while you use it.

`notifications()` returns a new stream on each call, so several observers
can follow the same connection.

## Documents, semantic tokens and diagnostics

Initialize with ``LanguageServerProtocol/ClientCapabilities/swiftLSP`` to
advertise UTF-16 positions, document sync, diagnostics and semantic tokens.
``DocumentSynchronizer`` keeps the server's copy of each document current:
pass it the edits your text view reports, and it coalesces them into
incremental changes, or whole texts for servers that ask for full sync.
``SemanticTokensClient`` flushes pending edits, requests tokens (as deltas
when the server supports them) and returns them as UTF-16 ranges together
with the text they describe. ``DiagnosticsStore`` collects published
diagnostics.

```swift
import Foundation
import LanguageServerProtocol
import SwiftLSP

func highlight(_ connection: LanguageServerConnection, file: URL, text: String) async throws {
    let diagnostics = DiagnosticsStore()
    await diagnostics.observe(connection)
    let result = try await connection.initialize(InitializeRequest(
        rootURI: nil,
        capabilities: .swiftLSP,
        workspaceFolders: nil
    ))
    let documents = DocumentSynchronizer(
        connection: connection,
        syncKind: DocumentSynchronizer.syncKind(for: result.capabilities)
    )
    let uri = DocumentURI(file)
    try await documents.open(uri, language: .swift, text: text)

    // From the text view's edit callback:
    let edited = text + "\nlet answer = 42\n"
    await documents.edit(
        uri,
        editedRange: NSRange(location: (text as NSString).length, length: 17),
        changeInLength: 17,
        newText: edited
    )

    if let options = result.capabilities.semanticTokensProvider {
        let tokens = SemanticTokensClient(connection: connection, synchronizer: documents, options: options)
        if let current = try await tokens.tokens(for: uri) {
            for token in current.tokens {
                print(token.range, token.type, token.modifiers)
            }
        }
    }
    for diagnostic in await diagnostics.diagnostics(for: uri) {
        print(diagnostic.range(in: TextLineIndex(edited)), diagnostic.message)
    }
}
```

Tokens always come with the snapshot they refer to; when the text has
changed since, request them again.

``DocumentOutline`` does the same for `textDocument/documentSymbol`: it
flushes pending edits and returns the document's outline, such as its types
and functions or a markup document's headings, as a tree of ``OutlineItem``s
with UTF-16 ranges. Servers that answer with a flat `SymbolInformation` list
get nested by range.

```swift
if DocumentOutline.isSupported(by: result.capabilities),
   let outline = try await DocumentOutline.request(uri, connection: connection, synchronizer: documents) {
    for (item, depth) in DocumentOutline.flattened(outline.items) {
        print(String(repeating: "  ", count: depth) + item.name, item.selectionRange)
    }
}
```

`sourcekit-lsp` reports tokens for references, not for declarations and
keywords, so keep Swift-Highlight's syntactic colors underneath.

## Completion, hover and definitions

``LanguageFeatures`` asks about a UTF-16 offset in a document's text: it
flushes pending edits, checks that the server has the text the offset refers
to, and sends `textDocument/completion`, `hover`, `definition` or
`references`. Definitions and references come back as
``DocumentLocation``s, whose ranges become UTF-16 ranges once the target's
text is known; `markdown(_:)` turns hover contents into Markdown.

```swift
if let hover = try await LanguageFeatures.hover(
    uri, at: offset, in: edited, connection: connection, synchronizer: documents
) {
    print(LanguageFeatures.markdown(hover.contents))
}
for location in try await LanguageFeatures.definitions(
    uri, at: offset, in: edited, connection: connection, synchronizer: documents
) ?? [] {
    print(location.uri, location.selectionRange)
}
```

## Renaming and formatting

`LanguageFeatures` also asks for changes: `renameTarget` tells what a rename
at an offset would rename, `rename` returns its edits and `formatting` those
that format a document or a part of it. Nothing is changed until you apply the
``DocumentEdits``, one per document:

```swift
if let changes = try await LanguageFeatures.rename(
    uri, at: offset, in: edited, to: "answer", connection: connection, synchronizer: documents
) {
    for change in changes {
        guard let file = change.uri.fileURL else { continue }
        let text = change.isIn(uri) ? edited : try String(contentsOf: file, encoding: .utf8)
        print(file.path, change.applied(to: text) ?? "overlapping edits")
    }
}
```

A rename that creates, renames or deletes files throws
``WorkspaceEditError/fileOperations``. Servers read files that aren't open
from disk, so save them first, and send `workspace/didChangeWatchedFiles`
after changing them.

> Important: SwiftLSP is early. Remote transports follow the
> plan in the repository's first issue.

## Topics

### Connecting

- ``LanguageServerConnection``
- ``ServerNotification``
- ``ServerRequestHandler``

### Transports

- ``LSPTransport``
- ``ProcessTransport``
- ``InMemoryTransport``
- ``MessageFramer``
- ``LSPTransportError``

### Documents

- ``DocumentSynchronizer``
- ``TextLineIndex``
- ``LanguageServerProtocol/ClientCapabilities/swiftLSP``

### Semantic tokens and diagnostics

- ``SemanticTokensClient``
- ``SemanticToken``
- ``SemanticTokenDecoder``
- ``SemanticTokensError``
- ``DiagnosticsStore``

### Outline

- ``DocumentOutline``
- ``OutlineItem``

### Completion, hover and definitions

- ``LanguageFeatures``
- ``DocumentLocation``

### Renaming and formatting

- ``RenameTarget``
- ``DocumentEdits``
- ``WorkspaceEditError``

### Encoding

- ``LSPCodec``
