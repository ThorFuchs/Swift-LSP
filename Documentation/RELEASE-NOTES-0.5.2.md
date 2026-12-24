# Swift-LSP 0.5.2

This release accepts Swift-JSON 2, so an app can use Swift-LSP together with
packages that need it, such as Swift-Diagram-Engine 0.7.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.5.2")
```

## Changed

- **Swift-JSON 1 or 2.** The requirement is `"1.12.0"..<"3.0.0"`. No public
  API names a Swift-JSON type, so the app decides which version it uses.
- **Cancellation.** Swift-JSON 2 reports a cancelled task with its own error.
  `LSPCodec`, `LanguageServerConnection.send` and
  `LanguageClientConnection.send` keep throwing `CancellationError`.

## Compatibility

No public API changes. The other requirements are unchanged: Swift-Highlight
1.10.0 or later, `swift-tools-protocols` 0.0.10 or later 0.0.x, Swift tools
6.4; macOS 15, iOS 18 and Linux. `SwiftLSPEditor` requires macOS 27 or iOS 27.

See the [changelog](../CHANGELOG.md) for details.
