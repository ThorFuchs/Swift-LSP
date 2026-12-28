# Changelog

## 0.6.1

See the [0.6.1 release notes](Documentation/RELEASE-NOTES-0.6.1.md).

### Fixed

- `LanguageFeatures.rename` returns each file once when the workspace's path goes through a symbolic
  link, such as `/tmp` and `/var` on macOS. SourceKit-LSP names the open file there both as it was
  opened and by its real path, so its edits came twice.

## 0.6.0

See the [0.6.0 release notes](Documentation/RELEASE-NOTES-0.6.0.md).

- **Rename.** `LanguageFeatures.renameTarget` asks `textDocument/prepareRename`
  what a rename at an offset would rename, or takes the identifier there for
  servers that can't tell, and `LanguageFeatures.rename` returns the edits of
  `textDocument/rename` by document. `EditorDocumentClient` and
  `EditorLanguageModel` have `renameTarget(text:offset:)` and
  `rename(text:offset:to:)`; `providesRename` tells whether the server
  renames.
- **Formatting.** `LanguageFeatures.formatting` and
  `formatting(text:range:options:)` return the edits of
  `textDocument/formatting` or `rangeFormatting`, with `providesFormatting`
  and `providesRangeFormatting`.
- **`DocumentEdits`** holds a server's edits to one document, converts them to
  UTF-16 ranges and applies them to a text. `EditorTranslation.codeFix(_:title:in:)`
  makes them one undoable change for `CodeTextView.applyFix(_:)`. Workspace
  edits with file operations throw `WorkspaceEditError.fileOperations`.
- `EditorDocumentClient.filesChanged(_:)` tells the server about files changed
  on disk, and `waitForIndex()` waits until SourceKit-LSP has indexed them.
  Without them a rename can miss other files.
- `ClientCapabilities.swiftLSP` announces rename, formatting and versioned
  document changes.

## 0.5.3

See the [0.5.3 release notes](Documentation/RELEASE-NOTES-0.5.3.md).

### Fixed

- `EditorDocumentClient.fixes(for:in:)` asks only about diagnostics it delivered for the current text.
  It read the diagnostics store again, so quick fixes could come from diagnostics the client had
  rejected, such as those for another document version, or from diagnostics of the text before an
  edit. After an edit there are no fixes until the server publishes diagnostics for the new text.

## 0.5.2

See the [0.5.2 release notes](Documentation/RELEASE-NOTES-0.5.2.md).

- Accepts Swift-JSON 2 as well as Swift-JSON 1, from 1.12.0. The newest releases of the platform
  packages can now be used in one app with Swift-LSP.
- Encoding, decoding and sending in a cancelled task throw `CancellationError` with both versions of
  Swift-JSON.

## 0.5.1

See the [0.5.1 release notes](Documentation/RELEASE-NOTES-0.5.1.md).

### Fixed

- Integers are written as integers. Swift-JSON's shortest spelling turned
  10 into `1e1` and 200 into `2e2` in every message, client and server side,
  such as a position on line 10. Clients that read the protocol's unsigned
  integers strictly, among them editors built on Rust's serde (Helix, Zed),
  rejected those messages. `LSPCodec` and the JSON-RPC writer now use
  Swift-JSON's plain integer spelling.
- A server answers a request whose response it can't encode with an
  `internalError` response instead of dropping it, so the client no longer
  waits for it forever.

## 0.5.0

See the [0.5.0 release notes](Documentation/RELEASE-NOTES-0.5.0.md).

- **Quick fixes.** `EditorDocumentClient.fixes(for:in:)` (and
  `EditorLanguageModel.fixes(for:in:)`) asks `textDocument/codeAction` for
  quick fixes of published diagnostics and returns Swift-Highlight `CodeFix`es
  for the editor's `codeFixes(provider:)`; `providesFixes` tells whether the
  server has code actions. `EditorTranslation.codeFixes(_:uri:in:)` converts
  code actions whose edits only touch the document (`changes` or
  `documentChanges`) to UTF-16 edits; the first fix is the preferred one.
  `ClientCapabilities.swiftLSP` announces quick-fix code action literals, and
  `EditorLanguageSession` sets the text view's `fixProvider` when the server
  has code actions.
  Requires Swift-Highlight 1.10.0 (was 1.9.0).

## 0.4.0

See the [0.4.0 release notes](Documentation/RELEASE-NOTES-0.4.0.md).

- **Completion, hover and go to definition.** `LanguageFeatures` flushes
  pending edits and, when the server has the text an offset refers to, sends
  `textDocument/completion`, `hover`, `definition` and `references`.
  Definitions and references come back as `DocumentLocation`s (from
  `Location`s or `LocationLink`s); `range(in:)` covers the whole name when a
  server points to its start with an empty range, as sourcekit-lsp does.
  `isIn(_:)` matches documents through symbolic links, since servers report
  real paths (`/private/var/…` on macOS).
  `ClientCapabilities.swiftLSP` announces snippets, completion context,
  Markdown hover and location links.
- `EditorDocumentClient` and `EditorLanguageModel` answer
  `completions(text:insertionPoint:trigger:)`, `hover(text:offset:)`,
  `definitions(text:offset:)` and `references(text:offset:)`, which fit
  `CodeEditor`'s `codeCompletions`, `codeHover` and `codeDefinition`; requests
  wait until the edits reported before them reach the server.
  `completionTriggerCharacters` and `provides…` say what the server offers.
- `EditorTranslation` converts completion lists (text edits, default edit
  ranges, snippets, kinds, the server's order, deprecated items last) and
  hover contents into Swift-Highlight's `CodeCompletion` and `CodeHover`.
- `EditorLanguageSession` installs completion, hover and go to definition in
  its `CodeTextView`; definitions in the same document are selected, others
  go to `onDefinition`.
- `SwiftLSPEditor` requires Swift-Highlight 1.9.0 or later, for the editor's
  go-to-definition action.

## 0.3.0

See the [0.3.0 release notes](Documentation/RELEASE-NOTES-0.3.0.md).

- **Outlines.** `DocumentOutline` requests `textDocument/documentSymbol` after
  flushing pending edits and returns a tree of `OutlineItem`s with UTF-16
  ranges, stable tree-position ids for lists, `flattened(_:)` and
  `item(containing:in:)` (the section the cursor is in). Flat
  `SymbolInformation` answers are nested by range. `ClientCapabilities.swiftLSP`
  announces hierarchical document symbols.
- `EditorDocumentClient` asks for the outline after edits (`outlineDelay`,
  `refreshOutline()`, `onOutline`, `providesOutline`), and
  `EditorLanguageModel.outline` holds it for SwiftUI.

## 0.2.0

See the [0.2.0 release notes](Documentation/RELEASE-NOTES-0.2.0.md).

- **Language servers.** `LanguageClientConnection` is the server's end of a
  connection: it passes the client's requests and notifications to a
  `LanguageServerHandler` one at a time, in order, answers them, and sends
  notifications and requests to the client, such as
  `textDocument/publishDiagnostics`. It follows the protocol's lifecycle on
  its own: requests before `initialize` get `serverNotInitialized`, requests
  after `shutdown` get `invalidRequest`, and `exit` closes it. `run()`
  returns when it closes, with whether the client shut it down cleanly.
  Responses to the server's own requests are read while a handler waits, so
  a handler can ask the client something.
- `FileHandleTransport` reads and writes two file handles;
  `FileHandleTransport.standardIO` is a server's standard input and output.
  With `InMemoryTransport`, the same server also runs inside an app.
- `LanguageServerConnection` and `LanguageClientConnection` share one
  JSON-RPC encoder; the client's behaviour is unchanged.

## 0.1.0

First release.

- **Versioned dependencies.** `swift-tools-protocols` is required as
  0.0.10 up to, but not including, 0.1.0 instead of a pinned commit, so
  Swift-LSP can be tagged and used by version. Its tagged releases were
  overlooked before; the code builds and passes all tests against 0.0.10.
  CI fails if a branch or revision dependency comes back
  (`Tools/check-versioned-dependencies.sh`).
- **New `SwiftLSPEditor` module** (macOS 27, iOS 27). `EditorLanguageSession`
  connects a document in Swift-Highlight's `CodeTextView` to a language
  server:
  - it opens the document and sends each edit, in order, as an incremental
    change through `DocumentSynchronizer`;
  - semantic tokens appear over the syntax colors as `SemanticHighlight`s,
    requested once edits pause (`tokenDelay`, 250 ms by default);
  - published diagnostics appear as underlines, gutter marks and inline
    messages;
  - results for an older text than the editor shows are dropped, and
    requests in flight are never cancelled, so no edit is lost.
- `SwiftLSPEditor` requires Swift-Highlight 1.5.1 or later; the other
  modules don't depend on it.
- `EditorDocumentClient` holds the session logic without a text view, for
  any editor; `EditorLanguageModel` is an `@Observable` wrapper for
  SwiftUI's `CodeEditor`: pass its `semanticHighlights` and `diagnostics`
  to `codeSemanticHighlights(_:)` and `codeDiagnostics(_:)`, and report
  edits from `onCodeEdit`.
- `EditorTranslation` maps semantic token types and modifiers to theme
  scopes (`title.function`, `title.class`, `params`, `built_in`, …) and LSP
  diagnostics to `CodeDiagnostic`s; both are replaceable.
- Integration test: a `CodeTextView` with `sourcekit-lsp` shows the type
  scope on a reference and the error on an undefined name typed into it.

- `DocumentSynchronizer`: an actor that opens, edits and closes documents on
  the server. It turns UTF-16 edits from a text view into incremental changes,
  coalesces them for 30 ms by default, falls back to the whole text for
  servers with full sync, and flushes on demand with the sent version.
- `SemanticTokensClient`: requests semantic tokens, as deltas when the server
  supports them, and returns them as UTF-16 ranges with the snapshot they
  describe. `SemanticTokenDecoder` decodes relative token data and applies
  deltas, rejecting malformed data.
- `DiagnosticsStore`: collects `textDocument/publishDiagnostics` per document
  with its version and reports changes as a stream; `Diagnostic.range(in:)`
  converts positions to UTF-16 ranges.
- `TextLineIndex` converts between UTF-16 offsets and LSP positions for
  `\n`, `\r\n` and `\r` line endings.
- `ClientCapabilities.swiftLSP` advertises UTF-16 positions, document sync,
  diagnostics and semantic tokens with every standard type and modifier.
- **Source change:** `LanguageServerConnection.notifications` is now the
  method `notifications()`, which returns a new stream per call so several
  observers can follow one connection.
- `ProcessTransport` reads the server's output on dedicated threads instead of
  `readabilityHandler`, whose dispatch sources crashed under Thread Sanitizer
  on Linux with several servers running. The output stream now ends at end of
  file, so the last bytes before the server exits are no longer lost.
- Integration tests check semantic tokens and diagnostics against
  `sourcekit-lsp` after an incremental edit.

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
