// SPDX-License-Identifier: Apache-2.0
public import Foundation
public import LanguageServerProtocol
public import Observation
public import SwiftHighlight
public import SwiftLSP

/// A language server's view of one document, for SwiftUI's `CodeEditor`.
///
/// Pass its ``semanticHighlights`` and ``diagnostics`` to the editor's
/// `codeSemanticHighlights(_:)` and `codeDiagnostics(_:)`, and report the
/// editor's edits with `onCodeEdit`:
///
/// ```swift
/// CodeEditor(text: $document.text, language: "swift")
///     .codeSemanticHighlights(model.semanticHighlights)
///     .codeDiagnostics(model.diagnostics)
///     .onCodeEdit { range, delta, text in
///         model.edit(editedRange: range, changeInLength: delta, text: text)
///     }
/// ```
@MainActor
@Observable
public final class EditorLanguageModel {
    /// Semantic highlights for the editor's text.
    public private(set) var semanticHighlights: [SemanticHighlight] = []
    /// Diagnostics for the editor's text.
    public private(set) var diagnostics: [CodeDiagnostic] = []
    /// The outline of the editor's text, such as its headings, if the server
    /// provides one (`textDocument/documentSymbol`).
    public private(set) var outline: [OutlineItem] = []

    /// The client that talks to the server.
    @ObservationIgnored public let client: EditorDocumentClient
    @ObservationIgnored private var text: String

    /// Creates a model; ``start()`` opens the document.
    ///
    /// - Parameters:
    ///   - uri: The document's URI on the server.
    ///   - language: The document's language.
    ///   - text: The editor's text now.
    ///   - connection: An initialized connection.
    ///   - capabilities: The server's capabilities from initialization.
    ///   - diagnostics: A store observing `connection`.
    public init(
        uri: DocumentURI,
        language: Language,
        text: String,
        connection: LanguageServerConnection,
        capabilities: ServerCapabilities,
        diagnostics: DiagnosticsStore
    ) {
        self.text = text
        client = EditorDocumentClient(
            uri: uri,
            language: language,
            connection: connection,
            capabilities: capabilities,
            diagnostics: diagnostics
        )
        client.currentText = { [weak self] in self?.text }
        client.onSemanticHighlights = { [weak self] in self?.semanticHighlights = $0 }
        client.onDiagnostics = { [weak self] in self?.diagnostics = $0 }
        client.onOutline = { [weak self] in self?.outline = $0 }
    }

    /// Opens the document on the server.
    public func start() async throws {
        try await client.open(text: text)
    }

    /// Reports an edit from the editor's `onCodeEdit`.
    public func edit(editedRange: NSRange, changeInLength: Int, text: String) {
        self.text = text
        client.edit(editedRange: editedRange, changeInLength: changeInLength, text: text)
    }

    /// The server's fixes for diagnostics of the editor's text, for the
    /// editor's `codeFixes(provider:)`:
    ///
    /// ```swift
    /// .codeFixes { text, diagnostics in await model.fixes(for: diagnostics, in: text) }
    /// ```
    public func fixes(for diagnostics: [CodeDiagnostic], in text: String) async -> [CodeFix] {
        await client.fixes(for: diagnostics, in: text)
    }

    /// Closes the document on the server.
    public func stop() async throws {
        try await client.close()
    }
}
