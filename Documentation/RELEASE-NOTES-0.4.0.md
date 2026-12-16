# Swift-LSP 0.4.0

This release brings a language server's completion, hover and go to
definition into editors, next to the semantic tokens, diagnostics and
outlines that were there already.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-LSP.git", from: "0.4.0")
```

## What's new

- **Completion, hover, definitions and references.** `LanguageFeatures`
  flushes pending edits and, once the server has the text an offset refers
  to, sends `textDocument/completion`, `hover`, `definition` or
  `references`. Definitions and references come back as `DocumentLocation`s,
  from `Location`s and `LocationLink`s alike; `range(in:)` turns them into
  UTF-16 ranges and covers the whole name when a server points to its start
  with an empty range, as sourcekit-lsp does. `isIn(_:)` tells whether a
  location is in a given document, also through symbolic links, since
  servers report real paths such as `/private/var/…` on macOS.
- **Editor.** `EditorDocumentClient` and `EditorLanguageModel` answer
  `completions(text:insertionPoint:trigger:)`, `hover(text:offset:)`,
  `definitions(text:offset:)` and `references(text:offset:)`, whose
  signatures fit `CodeEditor`'s `codeCompletions`, `codeHover` and
  `codeDefinition`. A request waits until the edits reported before it have
  reached the server, and returns nothing for a text the server doesn't have.
- `EditorTranslation` turns completion lists into Swift-Highlight's
  `CodeCompletion`s, with text edits, default edit ranges, snippets, kinds,
  the server's order and deprecated items last, and hover contents into
  `CodeHover`.
- `EditorLanguageSession` installs completion, hover and go to definition in
  its `CodeTextView`: Command-click selects a definition in the same
  document and passes others to `onDefinition`.
- `ClientCapabilities.swiftLSP` announces snippets, completion context,
  Markdown hover and location links.

## Compatibility

No public API is removed or changed; everything here is an addition.
`SwiftLSPEditor` now requires Swift-Highlight 1.6.0 or later, the release
that added the editor's completion, hover and definition hooks. The other
requirements are unchanged: Swift tools 6.4; macOS 15, iOS 18 and Linux;
`SwiftLSPEditor`'s editor types require macOS 27 or iOS 27.

See the [changelog](../CHANGELOG.md) for details.
