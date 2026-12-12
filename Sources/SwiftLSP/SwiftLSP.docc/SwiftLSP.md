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
    for await notification in connection.notifications {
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

> Important: SwiftLSP is early. Document sync, the editor overlay and remote
> transports follow the plan in the repository's first issue.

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

### Encoding

- ``LSPCodec``
