# Swift-LSP 0.5.1

This release fixes how numbers are written: every integer in a message is
now spelled as an integer.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.5.1")
```

## Fixed

- **Plain integers.** Swift-JSON writes constructed numbers in their
  shortest form, so a position on line 10 went out as `"line":1e1` and
  column 200 as `"character":2e2`. JSON allows that, but the protocol's
  integers are unsigned integers, and clients that read them strictly
  reject the whole message: editors built on Rust's serde, such as Helix
  and Zed, dropped diagnostics and responses of servers built on Swift-LSP.
  `LSPCodec` and the JSON-RPC writer now ask Swift-JSON for plain integers,
  on both the client and the server side. Numbers a message carries through
  unchanged, such as `LSPAny` values, keep the spelling they arrived in.
- **No silent drops.** When a server's response can't be encoded,
  `LanguageClientConnection` answers the request with an `internalError`
  response instead of sending nothing.

## Compatibility

No public API changes. Requirements are unchanged: Swift-JSON 1.12.0 or
later, Swift-Highlight 1.10.0 or later, Swift tools 6.4; macOS 15, iOS 18
and Linux. `SwiftLSPEditor` requires macOS 27 or iOS 27.

See the [changelog](../CHANGELOG.md) for details.
