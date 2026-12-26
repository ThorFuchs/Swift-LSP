// SPDX-License-Identifier: Apache-2.0
public import Foundation
public import LanguageServerProtocol
public import SwiftHighlight
public import SwiftLSP

/// Keeps one editor document in sync with a language server, delivers its
/// semantic highlights, diagnostics and outline, and answers completion,
/// hover and go-to-definition, independent of the text view.
///
/// ``EditorLanguageSession`` uses it for a `CodeTextView`, and
/// ``EditorLanguageModel`` for SwiftUI's `CodeEditor`. Use it directly for
/// another editor: report edits with ``edit(editedRange:changeInLength:text:)``
/// and show what ``onSemanticHighlights``, ``onDiagnostics`` and
/// ``onOutline`` deliver. ``completions(text:insertionPoint:trigger:)``,
/// ``hover(text:offset:)`` and ``definitions(text:offset:)`` fit
/// `CodeTextView`'s and `CodeEditor`'s providers.
///
/// Results are delivered only when they describe the text
/// ``currentText`` returns, so they never land on an older text. Requests in
/// flight are never cancelled, since cancelling a flush could lose edits;
/// newer requests make their results obsolete instead.
@MainActor
public final class EditorDocumentClient {
    /// The document.
    public let uri: DocumentURI
    /// How long the client waits after the last edit before asking for
    /// semantic tokens. Defaults to 250 milliseconds.
    public var tokenDelay: Duration = .milliseconds(250)
    /// Maps a token type and its modifiers to a theme scope. Defaults to
    /// ``EditorTranslation/scope(forTokenType:modifiers:)``.
    public var scope: (_ type: String, _ modifiers: Set<String>) -> String? = EditorTranslation.scope(forTokenType:modifiers:)
    /// The editor's current text; results for any other text are dropped.
    public var currentText: () -> String? = { nil }
    /// Receives semantic highlights for the current text.
    public var onSemanticHighlights: ([SemanticHighlight]) -> Void = { _ in }
    /// Receives diagnostics for the current text.
    public var onDiagnostics: ([CodeDiagnostic]) -> Void = { _ in }
    /// How long the client waits after the last edit before asking for the
    /// outline. Defaults to 400 milliseconds.
    public var outlineDelay: Duration = .milliseconds(400)
    /// Receives the outline (`textDocument/documentSymbol`) of the current
    /// text, if the server provides one.
    public var onOutline: ([OutlineItem]) -> Void = { _ in }
    /// Whether the server provides an outline.
    public let providesOutline: Bool
    /// Whether the server provides fixes (`textDocument/codeAction`).
    public let providesFixes: Bool
    /// Whether the server offers completions.
    public let providesCompletions: Bool
    /// The characters after which the server offers completions, such as
    /// `.`; pass them to the editor's completion settings.
    public let completionTriggerCharacters: Set<Character>
    /// Whether the server shows hover information.
    public let providesHover: Bool
    /// Whether the server finds definitions.
    public let providesDefinitions: Bool
    /// Whether the server finds references.
    public let providesReferences: Bool
    /// Whether the server renames symbols.
    public let providesRename: Bool
    /// Whether the server formats documents.
    public let providesFormatting: Bool
    /// Whether the server formats a part of a document.
    public let providesRangeFormatting: Bool

    private let language: Language
    private let synchronizer: DocumentSynchronizer
    private let tokens: SemanticTokensClient?
    private let diagnosticsStore: DiagnosticsStore
    /// The diagnostics last passed to ``onDiagnostics`` and the text they
    /// describe. The store may already hold newer ones that were dropped.
    private var delivered: (text: String, diagnostics: [Diagnostic])?
    private var edits: AsyncStream<Step>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var tokenGeneration = 0
    private var outlineGeneration = 0
    private let connection: LanguageServerConnection
    private let capabilities: ServerCapabilities
    /// Whether the document is open on the server.
    public private(set) var isOpen = false

    /// An edit to send, or a point the caller waits for until the edits
    /// before it are recorded.
    private enum Step: Sendable {
        case edit(range: NSRange, changeInLength: Int, text: String)
        case barrier(Int)
    }
    private var barriers: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextBarrier = 0

    /// Creates a client; ``open(text:)`` opens the document.
    ///
    /// - Parameters:
    ///   - uri: The document's URI on the server.
    ///   - language: The document's language.
    ///   - connection: An initialized connection.
    ///   - capabilities: The server's capabilities from initialization.
    ///   - diagnostics: A store observing `connection`, shared by its
    ///     documents.
    ///   - coalescingDelay: How long edits are collected before they're
    ///     sent.
    public init(
        uri: DocumentURI,
        language: Language,
        connection: LanguageServerConnection,
        capabilities: ServerCapabilities,
        diagnostics: DiagnosticsStore,
        coalescingDelay: Duration = .milliseconds(30)
    ) {
        self.uri = uri
        self.language = language
        diagnosticsStore = diagnostics
        let synchronizer = DocumentSynchronizer(
            connection: connection,
            syncKind: DocumentSynchronizer.syncKind(for: capabilities),
            coalescingDelay: coalescingDelay
        )
        self.synchronizer = synchronizer
        self.connection = connection
        self.capabilities = capabilities
        providesOutline = DocumentOutline.isSupported(by: capabilities)
        providesFixes = switch capabilities.codeActionProvider {
        case .bool(let value)?: value
        case .value?: true
        case nil: false
        }
        providesCompletions = LanguageFeatures.providesCompletions(capabilities)
        completionTriggerCharacters = LanguageFeatures.completionTriggerCharacters(capabilities)
        providesHover = LanguageFeatures.providesHover(capabilities)
        providesDefinitions = LanguageFeatures.providesDefinitions(capabilities)
        providesReferences = LanguageFeatures.providesReferences(capabilities)
        providesRename = LanguageFeatures.providesRename(capabilities)
        providesFormatting = LanguageFeatures.providesFormatting(capabilities)
        providesRangeFormatting = LanguageFeatures.providesRangeFormatting(capabilities)
        tokens = capabilities.semanticTokensProvider.map {
            SemanticTokensClient(connection: connection, synchronizer: synchronizer, options: $0)
        }
    }

    /// Opens the document with its text and starts delivering results.
    public func open(text: String) async throws {
        guard !isOpen else { return }
        try await synchronizer.open(uri, language: language, text: text)
        isOpen = true

        // Edits go through one ordered stream, so the server sees them in
        // the order they happened.
        let (stream, continuation) = AsyncStream<Step>.makeStream()
        edits = continuation
        let synchronizer = synchronizer
        let uri = uri
        tasks.append(Task { [weak self] in
            for await step in stream {
                switch step {
                case .edit(let range, let changeInLength, let text):
                    await synchronizer.edit(uri, editedRange: range, changeInLength: changeInLength, newText: text)
                    self?.scheduleTokens()
                    self?.scheduleOutline()
                case .barrier(let id):
                    self?.barriers.removeValue(forKey: id)?.resume()
                }
            }
        })

        let updates = await diagnosticsStore.updates()
        tasks.append(Task { [weak self] in
            for await changed in updates where changed == uri {
                await self?.deliverDiagnostics()
            }
        })
        await deliverDiagnostics()
        scheduleTokens(after: .zero)
        scheduleOutline(after: .zero)
    }

    /// Reports an edit: the edited range in the new text, the change in
    /// length, and the new text.
    public func edit(editedRange: NSRange, changeInLength: Int, text: String) {
        edits?.yield(.edit(range: editedRange, changeInLength: changeInLength, text: text))
    }

    // MARK: Requests

    /// Completions at a UTF-16 insertion point of `text`, the editor's
    /// current text, in the server's order; empty when the server offers
    /// none or `text` isn't the text the server has after the edits
    /// reported so far.
    ///
    /// Its signature fits `CodeCompletionProvider`.
    public func completions(text: String, insertionPoint: Int, trigger: CodeCompletionTrigger) async -> [CodeCompletion] {
        guard providesCompletions, await recordEdits(),
              let list = try? await LanguageFeatures.completions(
                  uri, at: insertionPoint, in: text,
                  context: EditorTranslation.completionContext(trigger),
                  connection: connection, synchronizer: synchronizer
              ) else { return [] }
        return EditorTranslation.completions(list, in: text, insertionPoint: insertionPoint)
    }

    /// Hover information at a UTF-16 offset of `text`, the editor's current
    /// text, or `nil`.
    ///
    /// Its signature fits `CodeHoverProvider`.
    public func hover(text: String, offset: Int) async -> CodeHover? {
        guard providesHover, await recordEdits(),
              let response = try? await LanguageFeatures.hover(
                  uri, at: offset, in: text, connection: connection, synchronizer: synchronizer
              ) else { return nil }
        return EditorTranslation.hover(response, in: text)
    }

    /// The definitions of the symbol at a UTF-16 offset of `text`, the
    /// editor's current text; often in another document.
    public func definitions(text: String, offset: Int) async -> [DocumentLocation] {
        guard providesDefinitions, await recordEdits(),
              let locations = try? await LanguageFeatures.definitions(
                  uri, at: offset, in: text, connection: connection, synchronizer: synchronizer
              ) else { return [] }
        return locations
    }

    /// The references to the symbol at a UTF-16 offset of `text`, the
    /// editor's current text, including its declaration.
    public func references(text: String, offset: Int) async -> [DocumentLocation] {
        guard providesReferences, await recordEdits(),
              let locations = try? await LanguageFeatures.references(
                  uri, at: offset, in: text, connection: connection, synchronizer: synchronizer
              ) else { return [] }
        return locations
    }

    // MARK: Changing text

    /// What a rename at a UTF-16 offset of `text`, the editor's current
    /// text, would rename; `nil` when there is nothing to rename.
    ///
    /// - Throws: The server's error, whose message says why it can't rename.
    public func renameTarget(text: String, offset: Int) async throws -> RenameTarget? {
        guard providesRename, await recordEdits() else { return nil }
        return try await LanguageFeatures.renameTarget(
            uri, at: offset, in: text, capabilities: capabilities, connection: connection, synchronizer: synchronizer
        )
    }

    /// The edits that rename the symbol at a UTF-16 offset of `text`, the
    /// editor's current text, by document. The caller applies them: to this
    /// document with ``EditorTranslation/codeFix(_:title:in:)``, to files
    /// with ``SwiftLSP/DocumentEdits/applied(to:)``, and then reports the
    /// files with ``filesChanged(_:)``.
    ///
    /// The server reads documents it doesn't have open from their files, so
    /// save them first. It finds other files through its index; call
    /// ``waitForIndex()`` first, or a rename may miss files that aren't
    /// indexed yet.
    ///
    /// - Returns: `nil` when there is nothing to rename or `text` isn't the
    ///   text the server has.
    /// - Throws: `WorkspaceEditError`, or the server's error, such as for an
    ///   invalid name.
    public func rename(text: String, offset: Int, to newName: String) async throws -> [DocumentEdits]? {
        guard providesRename, await recordEdits() else { return nil }
        return try await LanguageFeatures.rename(
            uri, at: offset, in: text, to: newName, connection: connection, synchronizer: synchronizer
        )
    }

    /// The edits that format `text`, the editor's current text, or a UTF-16
    /// range of it; empty when it's formatted already.
    ///
    /// - Returns: `nil` when the server doesn't format, or `text` isn't the
    ///   text the server has.
    /// - Throws: The server's error, such as for a text with syntax errors.
    public func formatting(text: String, range: NSRange? = nil, options: FormattingOptions) async throws -> DocumentEdits? {
        guard range == nil ? providesFormatting : providesRangeFormatting, await recordEdits() else { return nil }
        return try await LanguageFeatures.formatting(
            uri, of: range, in: text, options: options, connection: connection, synchronizer: synchronizer
        )
    }

    /// Tells the server that files it doesn't have open changed, such as
    /// after applying a rename to them, so later answers know their new
    /// text (`workspace/didChangeWatchedFiles`).
    public func filesChanged(_ uris: [DocumentURI]) async throws {
        guard isOpen, !uris.isEmpty else { return }
        try await connection.send(DidChangeWatchedFilesNotification(
            changes: uris.map { FileEvent(uri: $0, type: .changed) }
        ))
    }

    /// Waits until SourceKit-LSP has indexed the workspace, including files
    /// reported with ``filesChanged(_:)`` (`workspace/synchronize`). The
    /// first time can take as long as building the project; cancelling the
    /// task stops waiting. Returns at once for servers without the request.
    public func waitForIndex() async throws {
        guard isOpen else { return }
        do {
            _ = try await connection.send(SynchronizeRequest(index: true))
        } catch let error as ResponseError where error.code == .methodNotFound {
            // Another server: nothing to wait for.
        }
    }

    /// Waits until the edits reported so far are recorded; `false` if the
    /// document isn't open.
    private func recordEdits() async -> Bool {
        guard isOpen, let edits else { return false }
        nextBarrier += 1
        let id = nextBarrier
        await withCheckedContinuation { continuation in
            barriers[id] = continuation
            if case .terminated = edits.yield(.barrier(id)) { barriers.removeValue(forKey: id)?.resume() }
        }
        return isOpen
    }

    /// Requests semantic tokens now, for example after the theme changed.
    public func refreshSemanticTokens() {
        scheduleTokens(after: .zero)
    }

    /// Requests the outline now.
    public func refreshOutline() {
        scheduleOutline(after: .zero)
    }

    /// The server's fixes for diagnostics this client delivered, for
    /// Swift-Highlight's `codeFixes(provider:)` or `fixProvider`.
    ///
    /// Asks `textDocument/codeAction` for quick fixes of the diagnostics
    /// last delivered to ``onDiagnostics`` that match `diagnostics` (same
    /// range and message) and translates them with
    /// ``EditorTranslation/codeFixes(_:uri:in:)``. Returns none when the
    /// server has no code actions, when `text` isn't the text the server
    /// has, when the delivered diagnostics describe another text, as after
    /// an edit until the server publishes again, or when the text changed
    /// while waiting.
    public func fixes(for diagnostics: [CodeDiagnostic], in text: String) async -> [CodeFix] {
        guard providesFixes, isOpen, !diagnostics.isEmpty,
              let snapshot = try? await synchronizer.flush(uri), snapshot.text == text,
              let delivered, delivered.text == text else { return [] }
        let lines = TextLineIndex(text)
        let matching = delivered.diagnostics.filter { published in
            let range = published.range(in: lines)
            return diagnostics.contains { $0.range == range && $0.message == published.message }
        }
        guard let first = matching.first else { return [] }
        let range = matching.dropFirst().reduce(first.range) { range, diagnostic in
            min(range.lowerBound, diagnostic.range.lowerBound)..<max(range.upperBound, diagnostic.range.upperBound)
        }
        let response = try? await connection.send(CodeActionRequest(
            range: range,
            context: CodeActionContext(diagnostics: matching, only: [.quickFix], triggerKind: .invoked),
            textDocument: TextDocumentIdentifier(uri)
        ))
        guard currentText() == text else { return [] }
        return EditorTranslation.codeFixes(response, uri: uri, in: text)
    }

    /// Stops delivering results and closes the document on the server.
    public func close() async throws {
        guard isOpen else { return }
        isOpen = false
        edits?.finish()
        edits = nil
        for task in tasks { task.cancel() }
        tasks = []
        delivered = nil
        // Requests waiting for edits to be recorded give up.
        let waiting = barriers.values
        barriers = [:]
        for continuation in waiting { continuation.resume() }
        await tokens?.forget(uri)
        try await synchronizer.close(uri)
    }

    // MARK: Results

    private func scheduleTokens(after delay: Duration? = nil) {
        guard tokens != nil else { return }
        tokenGeneration += 1
        let generation = tokenGeneration
        let wait = delay ?? tokenDelay
        Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard let self, self.tokenGeneration == generation else { return }
            await self.refreshTokens(generation: generation)
        }
    }

    private func refreshTokens(generation: Int) async {
        guard let tokens, isOpen, let result = try? await tokens.tokens(for: uri) else { return }
        guard tokenGeneration == generation, currentText() == result.snapshot.text else { return }
        onSemanticHighlights(EditorTranslation.semanticHighlights(result.tokens, scope: scope))
    }

    private func scheduleOutline(after delay: Duration? = nil) {
        guard providesOutline else { return }
        outlineGeneration += 1
        let generation = outlineGeneration
        let wait = delay ?? outlineDelay
        Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard let self, self.outlineGeneration == generation else { return }
            await self.refreshOutline(generation: generation)
        }
    }

    private func refreshOutline(generation: Int) async {
        guard isOpen, let result = try? await DocumentOutline.request(
            uri, connection: connection, synchronizer: synchronizer
        ) else { return }
        guard outlineGeneration == generation, currentText() == result.snapshot.text else { return }
        onOutline(result.items)
    }

    private func deliverDiagnostics() async {
        guard isOpen, let entry = await diagnosticsStore.entry(for: uri),
              let snapshot = try? await synchronizer.flush(uri) else { return }
        if let version = entry.version, version != snapshot.version { return }
        guard currentText() == snapshot.text else { return }
        delivered = (snapshot.text, entry.diagnostics)
        onDiagnostics(EditorTranslation.codeDiagnostics(entry.diagnostics, in: snapshot.text))
    }
}
