// SPDX-License-Identifier: Apache-2.0
#if os(macOS) || os(iOS)
public import Foundation
public import LanguageServerProtocol
import SwiftHighlight
public import SwiftHighlightEditor
public import SwiftLSP

/// Connects one document in a ``CodeTextView`` to a language server.
///
/// The session opens the document, sends each edit as an incremental change,
/// shows the server's semantic tokens over the syntax colors and its
/// diagnostics as underlines, gutter marks and inline messages. Results that
/// refer to an older text than the editor shows are dropped; the editor
/// moves what it already shows with edits until fresh results arrive.
///
/// ```swift
/// let diagnostics = DiagnosticsStore()
/// await diagnostics.observe(connection)
/// let result = try await connection.initialize(InitializeRequest(
///     rootURI: nil, capabilities: .swiftLSP, workspaceFolders: nil
/// ))
/// let session = EditorLanguageSession(
///     textView: editor.textView,
///     uri: DocumentURI(fileURL),
///     language: .swift,
///     connection: connection,
///     capabilities: result.capabilities,
///     diagnostics: diagnostics
/// )
/// try await session.start()
/// ```
@available(macOS 27, iOS 27, *)
@MainActor
public final class EditorLanguageSession {
    /// The document.
    public let uri: DocumentURI
    /// How long the session waits after the last edit before asking for
    /// semantic tokens. Defaults to 250 milliseconds.
    public var tokenDelay: Duration = .milliseconds(250)
    /// Maps a token type and its modifiers to a theme scope. Defaults to
    /// ``EditorTranslation/scope(forTokenType:modifiers:)``.
    public var scope: (_ type: String, _ modifiers: Set<String>) -> String? = EditorTranslation.scope(forTokenType:modifiers:)

    private weak var textView: CodeTextView?
    private let language: Language
    private let synchronizer: DocumentSynchronizer
    private let tokens: SemanticTokensClient?
    private let diagnosticsStore: DiagnosticsStore
    private var observation: CodeEditObservation?
    private var edits: AsyncStream<Edit>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var tokenGeneration = 0
    private var isStarted = false

    private struct Edit: Sendable {
        let range: NSRange
        let changeInLength: Int
        let text: String
    }

    /// Creates a session; ``start()`` opens the document.
    ///
    /// - Parameters:
    ///   - textView: The editor showing the document.
    ///   - uri: The document's URI on the server.
    ///   - language: The document's language.
    ///   - connection: An initialized connection.
    ///   - capabilities: The server's capabilities from initialization.
    ///   - diagnostics: A store observing `connection`, shared by its
    ///     documents.
    ///   - coalescingDelay: How long edits are collected before they're
    ///     sent.
    public init(
        textView: CodeTextView,
        uri: DocumentURI,
        language: Language,
        connection: LanguageServerConnection,
        capabilities: ServerCapabilities,
        diagnostics: DiagnosticsStore,
        coalescingDelay: Duration = .milliseconds(30)
    ) {
        self.textView = textView
        self.uri = uri
        self.language = language
        diagnosticsStore = diagnostics
        synchronizer = DocumentSynchronizer(
            connection: connection,
            syncKind: DocumentSynchronizer.syncKind(for: capabilities),
            coalescingDelay: coalescingDelay
        )
        tokens = capabilities.semanticTokensProvider.map {
            SemanticTokensClient(connection: connection, synchronizer: synchronizer, options: $0)
        }
    }

    /// Opens the document on the server and starts following edits and
    /// results.
    public func start() async throws {
        guard !isStarted, let textView else { return }
        isStarted = true
        try await synchronizer.open(uri, language: language, text: textView.string)

        // Edits go through one ordered stream, so the server sees them in
        // the order they happened.
        let (stream, continuation) = AsyncStream<Edit>.makeStream()
        edits = continuation
        observation = textView.addEditObserver { [weak self] range, delta in
            guard let self, let text = self.textView?.string else { return }
            self.edits?.yield(Edit(range: range, changeInLength: delta, text: text))
        }
        let synchronizer = synchronizer
        let uri = uri
        tasks.append(Task { [weak self] in
            for await edit in stream {
                await synchronizer.edit(uri, editedRange: edit.range, changeInLength: edit.changeInLength, newText: edit.text)
                self?.scheduleTokens()
            }
        })

        let updates = await diagnosticsStore.updates()
        tasks.append(Task { [weak self] in
            for await changed in updates where changed == uri {
                await self?.applyDiagnostics()
            }
        })
        await applyDiagnostics()
        scheduleTokens(after: .zero)
    }

    /// Stops following the editor and closes the document on the server.
    public func stop() async throws {
        guard isStarted else { return }
        isStarted = false
        observation?.cancel()
        observation = nil
        edits?.finish()
        edits = nil
        for task in tasks { task.cancel() }
        tasks = []
        await tokens?.forget(uri)
        try await synchronizer.close(uri)
    }

    // MARK: Results

    /// Asks for tokens once edits pause. Requests in flight aren't
    /// cancelled, since cancelling a flush could lose edits; their results
    /// are dropped when a newer request was scheduled or the text changed.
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
        guard let tokens, isStarted, let result = try? await tokens.tokens(for: uri) else { return }
        guard tokenGeneration == generation, let textView, textView.string == result.snapshot.text else { return }
        textView.semanticHighlights = EditorTranslation.semanticHighlights(result.tokens, scope: scope)
    }

    /// Shows the latest diagnostics when they describe the editor's text.
    private func applyDiagnostics() async {
        guard isStarted, let entry = await diagnosticsStore.entry(for: uri),
              let snapshot = try? await synchronizer.flush(uri) else { return }
        if let version = entry.version, version != snapshot.version { return }
        guard let textView, textView.string == snapshot.text else { return }
        textView.diagnostics = EditorTranslation.codeDiagnostics(entry.diagnostics, in: snapshot.text)
    }

    /// Requests semantic tokens now, for example after the theme changed.
    public func refreshSemanticTokens() {
        scheduleTokens(after: .zero)
    }
}
#endif
