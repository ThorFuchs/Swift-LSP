# Changelog

## Unreleased

- `LanguageServerConnection`: an actor that frames JSON-RPC messages, matches
  responses to `async` requests, sends `$/cancelRequest` when a request's task
  is cancelled, delivers notifications as an `AsyncStream` and answers server
  requests; `initialize(_:)` and `shutdown()` run the lifecycle.
- Transports: `ProcessTransport` (stdio child process on macOS and Linux) and
  `InMemoryTransport` (pairs, for tests), behind `LSPTransport`;
  `MessageFramer` handles `Content-Length` framing.
- Integration tests run the full lifecycle against the toolchain's
  `sourcekit-lsp`.

- Package skeleton with Swift tools 6.4, macOS 15, iOS 18 and Linux.
- `LSPCodec` encodes and decodes LSP payloads with Swift-JSON; tests cover the
  Swift.org `LanguageServerProtocol` types, including initialization,
  incremental changes, diagnostics and semantic tokens.
- CI on Linux x86_64 and arm64, macOS with Xcode 27.2, an iOS Simulator
  build, Thread Sanitizer and DocC.
