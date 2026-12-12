# Changelog

## Unreleased

- Package skeleton with Swift tools 6.4, macOS 15, iOS 18 and Linux.
- `LSPCodec` encodes and decodes LSP payloads with Swift-JSON; tests cover the
  Swift.org `LanguageServerProtocol` types, including initialization,
  incremental changes, diagnostics and semantic tokens.
- CI on Linux x86_64 and arm64, macOS with Xcode 27.2, an iOS Simulator
  build, Thread Sanitizer and DocC.
