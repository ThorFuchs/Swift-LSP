public import Foundation
import Synchronization

/// A bidirectional byte stream to a language server.
///
/// A transport moves raw bytes; ``LanguageServerConnection`` frames and
/// parses messages. Implementations must deliver received bytes in order and
/// serialize concurrent sends.
public protocol LSPTransport: Sendable {
    /// Opens the transport and returns the stream of received bytes.
    ///
    /// The stream finishes when the peer closes the connection, and throws
    /// when the transport fails. Call this once.
    func open() async throws -> AsyncThrowingStream<Data, any Error>

    /// Sends bytes to the peer.
    func send(_ data: Data) async throws

    /// Closes the transport. Further sends throw ``LSPTransportError/closed``.
    func close() async
}

/// An in-process transport, for tests and for servers that run in the same
/// process.
///
/// ```swift
/// let (client, server) = InMemoryTransport.pair()
/// ```
public final class InMemoryTransport: LSPTransport {
    private struct State {
        var continuation: AsyncThrowingStream<Data, any Error>.Continuation?
        var stream: AsyncThrowingStream<Data, any Error>?
        var isClosed = false
    }

    private let state: Mutex<State>
    private let peer: Mutex<InMemoryTransport?> = Mutex(nil)

    private init() {
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        state = Mutex(State(continuation: continuation, stream: stream))
    }

    /// Creates two connected ends.
    public static func pair() -> (InMemoryTransport, InMemoryTransport) {
        let first = InMemoryTransport()
        let second = InMemoryTransport()
        first.peer.withLock { $0 = second }
        second.peer.withLock { $0 = first }
        return (first, second)
    }

    /// Returns the bytes the other end sends.
    public func open() async throws -> AsyncThrowingStream<Data, any Error> {
        try state.withLock { state in
            guard let stream = state.stream else { throw LSPTransportError.closed }
            state.stream = nil
            return stream
        }
    }

    /// Delivers bytes to the other end.
    public func send(_ data: Data) async throws {
        let closed = state.withLock { $0.isClosed }
        guard !closed, let peer = peer.withLock({ $0 }) else { throw LSPTransportError.closed }
        try peer.receive(data)
    }

    /// Closes both directions; the other end's stream finishes.
    public func close() async {
        finish()
        let peer = peer.withLock { peer in
            defer { peer = nil }
            return peer
        }
        peer?.finish()
    }

    private func receive(_ data: Data) throws {
        let continuation = state.withLock { $0.isClosed ? nil : $0.continuation }
        guard let continuation else { throw LSPTransportError.closed }
        continuation.yield(data)
    }

    private func finish() {
        let continuation = state.withLock { state in
            state.isClosed = true
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.finish()
    }
}
