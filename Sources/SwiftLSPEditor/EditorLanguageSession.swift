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
/// diagnostics as underlines, gutter marks and inline messages. It also
/// offers the server's completions, shows its hover information, goes to
/// definitions on Command-click or `goToDefinition(_:)` (targets in the
/// same document are selected, others go to ``onDefinition``) and offers the
/// server's quick fixes on ⌘. when it has code actions. Results that
/// refer to an older text than the editor shows are dropped; the editor
/// moves what it already shows with edits until fresh results arrive. For
/// SwiftUI's `CodeEditor`, use ``EditorLanguageModel``.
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
    /// The client that talks to the server.
    public let client: EditorDocumentClient
    private weak var textView: CodeTextView?
    private var observation: CodeEditObservation?

    /// Receives the definitions found for Command-click or
    /// `goToDefinition(_:)` when none is in this document, for example to
    /// open the target's file. Unset, they are ignored.
    public var onDefinition: ([DocumentLocation]) -> Void = { _ in }

    /// The document.
    public var uri: DocumentURI { client.uri }

    /// How long the session waits after the last edit before asking for
    /// semantic tokens. Defaults to 250 milliseconds.
    public var tokenDelay: Duration {
        get { client.tokenDelay }
        set { client.tokenDelay = newValue }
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
        client = EditorDocumentClient(
            uri: uri,
            language: language,
            connection: connection,
            capabilities: capabilities,
            diagnostics: diagnostics,
            coalescingDelay: coalescingDelay
        )
        client.currentText = { [weak textView] in textView?.string }
        client.onSemanticHighlights = { [weak textView] in textView?.semanticHighlights = $0 }
        client.onDiagnostics = { [weak textView] in textView?.diagnostics = $0 }
        // Quick fixes on ⌘. and, on macOS, in the context menu.
        if client.providesFixes {
            let client = client
            textView.fixProvider = { text, diagnostics in await client.fixes(for: diagnostics, in: text) }
        }
    }

    /// Opens the document on the server and starts following edits and
    /// results.
    public func start() async throws {
        guard !client.isOpen, let textView else { return }
        try await client.open(text: textView.string)
        observation = textView.addEditObserver { [weak self] range, delta in
            guard let self, let text = self.textView?.string else { return }
            self.client.edit(editedRange: range, changeInLength: delta, text: text)
        }
        let client = client
        if client.providesCompletions {
            textView.completionTriggerCharacters = client.completionTriggerCharacters
            textView.completionProvider = { text, point, trigger in
                await client.completions(text: text, insertionPoint: point, trigger: trigger)
            }
        }
        if client.providesHover {
            textView.hoverProvider = { text, offset in await client.hover(text: text, offset: offset) }
        }
        if client.providesDefinitions {
            textView.definitionAction = { [weak self] text, offset in
                Task { @MainActor in
                    guard let self else { return }
                    self.show(await client.definitions(text: text, offset: offset), from: text)
                }
            }
        }
    }

    /// Selects a definition in this document, or passes the definitions to
    /// ``onDefinition``.
    private func show(_ locations: [DocumentLocation], from text: String) {
        guard !locations.isEmpty else { return }
        if let local = locations.first(where: { $0.isIn(uri) }), let textView, textView.string == text {
            let range = local.range(in: text)
            #if os(macOS)
            textView.setSelectedRange(range)
            #else
            textView.selectedRange = range
            #endif
            textView.scrollRangeToVisible(range)
        } else {
            onDefinition(locations)
        }
    }

    /// Stops following the editor and closes the document on the server.
    public func stop() async throws {
        observation?.cancel()
        observation = nil
        if let textView {
            textView.completionProvider = nil
            textView.hoverProvider = nil
            textView.definitionAction = nil
        }
        try await client.close()
    }

    /// Requests semantic tokens now, for example after the theme changed.
    public func refreshSemanticTokens() {
        client.refreshSemanticTokens()
    }
}
#endif
