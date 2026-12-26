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
///     .codeCompletions(triggerCharacters: model.client.completionTriggerCharacters) { text, point, trigger in
///         await model.completions(text: text, insertionPoint: point, trigger: trigger)
///     }
///     .codeHover { text, offset in await model.hover(text: text, offset: offset) }
///     .codeDefinition { text, offset in
///         Task { open(await model.definitions(text: text, offset: offset)) }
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

    /// Completions at a UTF-16 insertion point of the editor's text; see
    /// ``EditorDocumentClient/completions(text:insertionPoint:trigger:)``.
    public func completions(text: String, insertionPoint: Int, trigger: CodeCompletionTrigger) async -> [CodeCompletion] {
        await client.completions(text: text, insertionPoint: insertionPoint, trigger: trigger)
    }

    /// Hover information at a UTF-16 offset of the editor's text, or `nil`.
    public func hover(text: String, offset: Int) async -> CodeHover? {
        await client.hover(text: text, offset: offset)
    }

    /// The definitions of the symbol at a UTF-16 offset of the editor's
    /// text.
    public func definitions(text: String, offset: Int) async -> [DocumentLocation] {
        await client.definitions(text: text, offset: offset)
    }

    /// The references to the symbol at a UTF-16 offset of the editor's text.
    public func references(text: String, offset: Int) async -> [DocumentLocation] {
        await client.references(text: text, offset: offset)
    }

    /// What a rename at a UTF-16 offset of the editor's text would rename;
    /// see ``EditorDocumentClient/renameTarget(text:offset:)``.
    public func renameTarget(text: String, offset: Int) async throws -> RenameTarget? {
        try await client.renameTarget(text: text, offset: offset)
    }

    /// The edits that rename the symbol at a UTF-16 offset of the editor's
    /// text; see ``EditorDocumentClient/rename(text:offset:to:)``.
    public func rename(text: String, offset: Int, to newName: String) async throws -> [DocumentEdits]? {
        try await client.rename(text: text, offset: offset, to: newName)
    }

    /// The edits that format the editor's text or a UTF-16 range of it; see
    /// ``EditorDocumentClient/formatting(text:range:options:)``.
    public func formatting(text: String, range: NSRange? = nil, options: FormattingOptions) async throws -> DocumentEdits? {
        try await client.formatting(text: text, range: range, options: options)
    }

    /// Closes the document on the server.
    public func stop() async throws {
        try await client.close()
    }
}
