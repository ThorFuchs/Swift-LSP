# Swift-LSP 0.5.0

This release adds quick fixes: an editor asks the server for the code
actions of a diagnostic and offers them as one-click fixes.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.5.0")
```

## What's new

- **Quick fixes.** `EditorDocumentClient.fixes(for:in:)` and
  `EditorLanguageModel.fixes(for:in:)` match the editor's diagnostics to the
  published ones, ask `textDocument/codeAction` for quick fixes after
  flushing pending edits, and return Swift-Highlight `CodeFix`es for the
  editor's `codeFixes(provider:)`. Results for a text that changed meanwhile
  are dropped. `providesFixes` says whether the server has code actions.
- **Translation.** `EditorTranslation.codeFixes(_:uri:in:)` turns code
  actions whose edits only touch the document (`changes` or
  `documentChanges`) into UTF-16 edits; commands, file operations and edits
  to other documents are skipped. The first fix is the preferred one.
- **Editor sessions.** `EditorLanguageSession` sets the text view's
  `fixProvider` when the server has code actions, so ⌘. and the macOS
  context menu show them.
- `ClientCapabilities.swiftLSP` announces quick-fix code action literals.

TypstDocs uses it for its one-click fixes of Typst errors and warnings.

## Compatibility

No public API is removed or changed; quick fixes are an addition. The
minimum Swift-Highlight version is now 1.10.0 (was 1.9.0). Other requirements are
unchanged: Swift tools 6.4; macOS 15, iOS 18 and Linux. `SwiftLSPEditor`
requires macOS 27 or iOS 27.

See the [changelog](../CHANGELOG.md) for details.
