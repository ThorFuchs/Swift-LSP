// SPDX-License-Identifier: Apache-2.0
public import Foundation
public import LanguageServerProtocol
public import SwiftHighlight
public import SwiftLSP

/// Keeps one editor document in sync with a language server and delivers
/// its semantic highlights, diagnostics and outline, independent of the text
/// view.
///
/// ``EditorLanguageSession`` uses it for a `CodeTextView`, and
/// ``EditorLanguageModel`` for SwiftUI's `CodeEditor`. Use it directly for
/// another editor: report edits with ``edit(editedRange:changeInLength:text:)``
/// and show what ``onSemanticHighlights``, ``onDiagnostics`` and
/// ``onOutline`` deliver.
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

    private let language: Language
    private let synchronizer: DocumentSynchronizer
    private let tokens: SemanticTokensClient?
    private let diagnosticsStore: DiagnosticsStore
    private var edits: AsyncStream<Edit>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var tokenGeneration = 0
    private var outlineGeneration = 0
    private let connection: LanguageServerConnection
    /// Whether the document is open on the server.
    public private(set) var isOpen = false

    private struct Edit: Sendable {
        let range: NSRange
        let changeInLength: Int
        let text: String
    }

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
        providesOutline = DocumentOutline.isSupported(by: capabilities)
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
        let (stream, continuation) = AsyncStream<Edit>.makeStream()
        edits = continuation
        let synchronizer = synchronizer
        let uri = uri
        tasks.append(Task { [weak self] in
            for await edit in stream {
                await synchronizer.edit(uri, editedRange: edit.range, changeInLength: edit.changeInLength, newText: edit.text)
                self?.scheduleTokens()
                self?.scheduleOutline()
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
        edits?.yield(Edit(range: editedRange, changeInLength: changeInLength, text: text))
    }

    /// Requests semantic tokens now, for example after the theme changed.
    public func refreshSemanticTokens() {
        scheduleTokens(after: .zero)
    }

    /// Requests the outline now.
    public func refreshOutline() {
        scheduleOutline(after: .zero)
    }

    /// Stops delivering results and closes the document on the server.
    public func close() async throws {
        guard isOpen else { return }
        isOpen = false
        edits?.finish()
        edits = nil
        for task in tasks { task.cancel() }
        tasks = []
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
        onDiagnostics(EditorTranslation.codeDiagnostics(entry.diagnostics, in: snapshot.text))
    }
}
