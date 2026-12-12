public import Foundation
public import LanguageServerProtocol

/// Collects the diagnostics a server publishes, per document.
///
/// ```swift
/// let store = DiagnosticsStore()
/// await store.observe(connection)
/// for await uri in await store.updates() {
///     let diagnostics = await store.diagnostics(for: uri)
/// }
/// ```
public actor DiagnosticsStore {
    /// The diagnostics of one document.
    public struct Entry: Sendable {
        /// The document version they refer to, if the server reports it.
        public let version: Int?
        /// The diagnostics.
        public let diagnostics: [Diagnostic]
    }

    private var entries: [DocumentURI: Entry] = [:]
    private var subscribers: [UUID: AsyncStream<DocumentURI>.Continuation] = [:]
    private var observation: Task<Void, Never>?

    /// Creates an empty store.
    public init() {}

    /// Starts collecting `textDocument/publishDiagnostics` from a connection.
    public func observe(_ connection: LanguageServerConnection) async {
        observation?.cancel()
        let stream = await connection.notifications()
        observation = Task { [weak self] in
            for await notification in stream {
                if case .known(let published as PublishDiagnosticsNotification) = notification {
                    await self?.update(published)
                }
            }
        }
    }

    /// Stores a notification's diagnostics and tells subscribers.
    public func update(_ notification: PublishDiagnosticsNotification) {
        entries[notification.uri] = Entry(version: notification.version, diagnostics: notification.diagnostics)
        for continuation in subscribers.values {
            continuation.yield(notification.uri)
        }
    }

    /// The latest diagnostics of a document.
    public func diagnostics(for uri: DocumentURI) -> [Diagnostic] {
        entries[uri]?.diagnostics ?? []
    }

    /// The latest entry of a document, with its version.
    public func entry(for uri: DocumentURI) -> Entry? { entries[uri] }

    /// Removes a document's diagnostics, for example after closing it.
    public func remove(_ uri: DocumentURI) {
        entries.removeValue(forKey: uri)
    }

    /// A stream of documents whose diagnostics changed.
    public func updates() -> AsyncStream<DocumentURI> {
        let (stream, continuation) = AsyncStream<DocumentURI>.makeStream()
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}

extension Diagnostic {
    /// The diagnostic's UTF-16 range in a text.
    public func range(in lines: TextLineIndex) -> NSRange {
        lines.range(of: range)
    }
}
