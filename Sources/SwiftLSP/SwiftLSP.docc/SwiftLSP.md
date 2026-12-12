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

> Important: SwiftLSP is in its groundwork phase. The codec is in place; the
> connection, transports and editor integration follow the plan in the
> repository's first issue.

## Topics

### Encoding

- ``LSPCodec``
