# Third-party notices

Swift-LSP doesn't copy third-party source code. It depends on these packages,
which are resolved by Swift Package Manager:

| Package | License | Use |
| --- | --- | --- |
| [Swift-JSON](https://github.com/ThorFuchs/Swift-JSON) | Apache-2.0 | JSON encoding and decoding |
| [swift-tools-protocols](https://github.com/swiftlang/swift-tools-protocols) | Apache-2.0 with Runtime Library Exception | `LanguageServerProtocol` model types, version 0.0.10 up to, but not including, 0.1.0 |

If Swift-LSP vendors the `LanguageServerProtocol` sources in the future, this
file and `NOTICE` will carry their attribution.
