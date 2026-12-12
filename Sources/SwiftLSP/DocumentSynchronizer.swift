public import Foundation
public import LanguageServerProtocol

/// Keeps the server's copy of open documents in sync with an editor.
///
/// Report each edit the way `NSTextStorage` describes it: the edited range in
/// the new text and the change in length. With incremental sync, the
/// synchronizer turns edits into ranged changes and coalesces the edits of
/// a short burst of typing into one `textDocument/didChange`; with full sync
/// it sends the whole text. Call ``flush(_:)`` before a request that must see
/// the latest text; ``SemanticTokensClient`` does this for you.
///
/// ```swift
/// let sync = DocumentSynchronizer(connection: connection, syncKind: .incremental)
/// try await sync.open(uri, language: .swift, text: text)
/// await sync.edit(uri, editedRange: NSRange(location: 4, length: 1), changeInLength: 1, newText: newText)
/// ```
public actor DocumentSynchronizer {
    /// The text and version the server has after a flush.
    public struct Snapshot: Sendable, Hashable {
        /// The document version.
        public let version: Int
        /// The text at that version.
        public let text: String
    }

    private struct Document {
        let language: Language
        var text: String
        var version: Int
        var pending: [TextDocumentContentChangeEvent] = []
        var flushTask: Task<Void, Never>?
    }

    private let connection: LanguageServerConnection
    /// How changes are sent.
    public let syncKind: TextDocumentSyncKind
    /// How long edits are collected before they are sent.
    public let coalescingDelay: Duration
    private var documents: [DocumentURI: Document] = [:]

    /// Creates a synchronizer.
    ///
    /// - Parameters:
    ///   - connection: The connection to the server.
    ///   - syncKind: How the server wants changes, usually from
    ///     ``syncKind(for:)``.
    ///   - coalescingDelay: How long edits are collected before being sent.
    ///     Defaults to 30 milliseconds.
    public init(
        connection: LanguageServerConnection,
        syncKind: TextDocumentSyncKind,
        coalescingDelay: Duration = .milliseconds(30)
    ) {
        self.connection = connection
        self.syncKind = syncKind
        self.coalescingDelay = coalescingDelay
    }

    /// The change kind a server asks for in its capabilities.
    public static func syncKind(for capabilities: ServerCapabilities) -> TextDocumentSyncKind {
        switch capabilities.textDocumentSync {
        case .kind(let kind): kind
        case .options(let options): options.change ?? .none
        case nil: .none
        }
    }

    /// Opens a document on the server.
    public func open(_ uri: DocumentURI, language: Language, text: String) async throws {
        if documents[uri] != nil { try await close(uri) }
        documents[uri] = Document(language: language, text: text, version: 1)
        try await connection.send(DidOpenTextDocumentNotification(
            textDocument: TextDocumentItem(uri: uri, language: language, version: 1, text: text)
        ))
    }

    /// Records an edit; it is sent after ``coalescingDelay`` or at the next
    /// ``flush(_:)``.
    ///
    /// - Parameters:
    ///   - uri: An open document.
    ///   - editedRange: The changed range in the new text.
    ///   - changeInLength: The new length minus the old length.
    ///   - newText: The text after the edit.
    public func edit(_ uri: DocumentURI, editedRange: NSRange, changeInLength: Int, newText: String) {
        guard var document = documents[uri] else { return }
        let oldLength = editedRange.length - changeInLength
        let oldText = document.text as NSString
        if syncKind == .incremental,
           editedRange.location >= 0, oldLength >= 0,
           editedRange.location + oldLength <= oldText.length,
           NSMaxRange(editedRange) <= (newText as NSString).length {
            // Positions refer to the text before this edit, which already
            // includes the earlier pending changes, as the protocol requires.
            let lines = TextLineIndex(document.text)
            let start = lines.position(of: editedRange.location)
            let end = lines.position(of: editedRange.location + oldLength)
            document.pending.append(TextDocumentContentChangeEvent(
                range: start..<end,
                rangeLength: oldLength,
                text: (newText as NSString).substring(with: editedRange)
            ))
        } else {
            document.pending = [TextDocumentContentChangeEvent(text: newText)]
        }
        document.text = newText
        if document.flushTask == nil {
            let delay = coalescingDelay
            // Strong on purpose: a pending edit must reach the server even if
            // the caller drops the synchronizer right after editing.
            document.flushTask = Task {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await self.timerFired(uri)
            }
        }
        documents[uri] = document
    }

    /// Sends pending changes when the coalescing delay ends. Clears the
    /// timer first, so `flush(_:)` doesn't cancel the running task, which
    /// would make encoding throw `CancellationError`.
    private func timerFired(_ uri: DocumentURI) async {
        documents[uri]?.flushTask = nil
        try? await flush(uri)
    }

    /// Replaces a document's whole text.
    public func replace(_ uri: DocumentURI, text: String) {
        guard var document = documents[uri] else { return }
        document.pending = [TextDocumentContentChangeEvent(text: text)]
        document.text = text
        documents[uri] = document
        Task { try? await self.flush(uri) }
    }

    /// Sends pending changes now.
    ///
    /// - Returns: The version and text the server has after the call, or
    ///   `nil` if the document isn't open. Results of requests sent after
    ///   this call refer to this text, even if more edits arrive meanwhile.
    @discardableResult
    public func flush(_ uri: DocumentURI) async throws -> Snapshot? {
        guard var document = documents[uri] else { return nil }
        document.flushTask?.cancel()
        document.flushTask = nil
        let snapshot: Snapshot
        if document.pending.isEmpty {
            snapshot = Snapshot(version: document.version, text: document.text)
            documents[uri] = document
            return snapshot
        }
        let changes = document.pending
        document.pending = []
        document.version += 1
        snapshot = Snapshot(version: document.version, text: document.text)
        documents[uri] = document
        guard syncKind != .none else { return snapshot }
        try await connection.send(DidChangeTextDocumentNotification(
            textDocument: VersionedTextDocumentIdentifier(uri, version: snapshot.version),
            contentChanges: changes
        ))
        return snapshot
    }

    /// Sends pending changes and closes the document on the server.
    public func close(_ uri: DocumentURI) async throws {
        try await flush(uri)
        documents.removeValue(forKey: uri)
        try await connection.send(DidCloseTextDocumentNotification(textDocument: TextDocumentIdentifier(uri)))
    }

    /// The text the synchronizer has for a document, including pending edits.
    public func text(of uri: DocumentURI) -> String? { documents[uri]?.text }

    /// The version of the last change sent for a document.
    public func version(of uri: DocumentURI) -> Int? { documents[uri]?.version }
}
