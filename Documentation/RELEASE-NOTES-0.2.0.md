# Swift-LSP 0.2.0

This release adds the server side: the same package now also writes
language servers, over standard input and output or inside an app. The
client is unchanged.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.2.0")
```

## What's new

- **Language servers.** `LanguageClientConnection` is the server's end of a
  connection. It passes the client's requests and notifications to a
  `LanguageServerHandler` one at a time, in order, answers them, and sends
  notifications and requests to the client, such as
  `textDocument/publishDiagnostics`. It follows the protocol's lifecycle on
  its own: requests before `initialize` get `serverNotInitialized`, requests
  after `shutdown` get `invalidRequest`, and `exit` closes it. `run()`
  returns when it closes, with whether the client shut it down cleanly.
  Responses to the server's own requests are read while a handler waits, so
  a handler can ask the client something.
- **Transports.** `FileHandleTransport` reads and writes two file handles;
  `FileHandleTransport.standardIO` is a server's standard input and output.
  With `InMemoryTransport`, the same server also runs inside an app, for
  editors that can't launch processes, such as iOS apps.
- `LanguageServerConnection` and `LanguageClientConnection` share one
  JSON-RPC encoder; the client's behaviour is unchanged.

The first server built on it is
[Swift-Math-LSP](https://github.com/ThorFuchs/Swift-Math-LSP)'s
`katex-language-server`.

## Compatibility

No public API is removed or changed; the server side is an addition.
Requirements are unchanged: Swift tools 6.4; macOS 15, iOS 18 and Linux.
`SwiftLSPEditor` requires macOS 27 or iOS 27.

See the [changelog](../CHANGELOG.md) for details.
