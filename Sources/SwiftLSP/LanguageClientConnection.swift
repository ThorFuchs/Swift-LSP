import Foundation
public import LanguageServerProtocol
internal import JSON

/// What a language server does with the messages its client sends.
///
/// ``LanguageClientConnection`` calls the handler for each request and
/// notification, one at a time and in the order they arrive, so a
/// notification such as `textDocument/didChange` is always handled before a
/// request that follows it. The connection answers `shutdown` and `exit` on
/// its own after passing them on, and refuses requests that arrive before
/// `initialize` or after `shutdown`, as the protocol requires.
public protocol LanguageServerHandler: Sendable {
    /// Answers a request from the client.
    ///
    /// - Parameters:
    ///   - request: The decoded request, such as an `InitializeRequest` or a `CompletionRequest`.
    ///   - connection: The connection, to send notifications or requests to the client.
    /// - Returns: The response, or an error such as `ResponseError.methodNotFound`.
    func handle(_ request: any _RequestType, connection: LanguageClientConnection) async -> LSPResult<any ResponseType>

    /// Handles a notification from the client, such as `textDocument/didOpen`.
    ///
    /// - Parameters:
    ///   - notification: The decoded notification.
    ///   - connection: The connection, to send notifications or requests to the client.
    func handle(_ notification: any NotificationType, connection: LanguageClientConnection) async
}

extension LanguageServerHandler {
    /// Ignores the notification.
    public func handle(_ notification: any NotificationType, connection: LanguageClientConnection) async {}
}

/// The server's end of a JSON-RPC connection to an editor.
///
/// The connection frames messages over an ``LSPTransport``, decodes the
/// client's requests and notifications with the message registry, passes
/// them to a ``LanguageServerHandler`` in order and sends the answers back.
/// It also sends notifications and requests to the client, such as
/// `textDocument/publishDiagnostics`.
///
/// A server's executable runs one over standard input and output; an app
/// runs one in-process over an ``InMemoryTransport`` and connects its editor
/// to the other end:
///
/// ```swift
/// let connection = LanguageClientConnection(transport: FileHandleTransport.standardIO, handler: MyServer())
/// try await connection.run()   // returns after `exit`
/// ```
public actor LanguageClientConnection {
    /// Where the connection is in the protocol's lifecycle.
    public enum State: Sendable, Equatable {
        /// Waiting for `initialize`.
        case waitingForInitialize
        /// Initialized; requests are handled.
        case running
        /// `shutdown` was answered; only `exit` is expected.
        case shutDown
        /// The transport is closed.
        case closed
    }

    private struct Pending {
        let decode: @Sendable (JSON) throws -> any ResponseType
        let continuation: CheckedContinuation<any ResponseType, any Error>
    }

    private let transport: any LSPTransport
    private let registry: MessageRegistry
    private let handler: any LanguageServerHandler
    private var nextID = 1
    private var pending: [RequestID: Pending] = [:]
    private var receiveTask: Task<Void, Never>?
    private var workTask: Task<Void, Never>?
    private var started = false
    private var closeWaiters: [CheckedContinuation<Void, Never>] = []
    private var exitedCleanly = false

    /// Where the connection is in the lifecycle.
    public private(set) var state: State = .waitingForInitialize

    /// Creates a connection.
    ///
    /// - Parameters:
    ///   - transport: The byte stream to the client.
    ///   - registry: The requests and notifications the connection decodes.
    ///     Defaults to every LSP message.
    ///   - handler: The server.
    public init(transport: any LSPTransport, registry: MessageRegistry = .lspProtocol, handler: any LanguageServerHandler) {
        self.transport = transport
        self.registry = registry
        self.handler = handler
    }

    /// Opens the transport and starts handling messages.
    ///
    /// Responses to the server's own requests are read as they arrive, so a
    /// handler can wait for the client's answer; requests and notifications
    /// go to the handler one at a time, in order.
    public func start() async throws {
        guard !started else { return }
        started = true
        let stream = try await transport.open()
        let (inbox, queue) = AsyncStream<Data>.makeStream()
        workTask = Task { [weak self] in
            for await body in inbox {
                guard let self else { return }
                await self.receive(body)
            }
        }
        receiveTask = Task { [weak self] in
            var framer = MessageFramer()
            do {
                for try await chunk in stream {
                    for body in try framer.append(chunk) {
                        guard let self else { return }
                        if case let .response(id, result, error)? = JSONRPC.parse(body) {
                            await self.handleResponse(id: id, result: result, error: error)
                        } else {
                            queue.yield(body)
                        }
                    }
                }
            } catch {}
            queue.finish()
            await self?.workTask?.value
            await self?.didClose()
        }
    }

    /// Starts the connection and returns when it closes: after `exit`, or
    /// when the client closes the transport.
    ///
    /// - Returns: Whether the client sent `exit` after `shutdown`, the exit
    ///   status the protocol asks a server process to report as 0.
    @discardableResult
    public func run() async throws -> Bool {
        try await start()
        await waitUntilClosed()
        return exitedCleanly
    }

    /// Returns when the connection has closed.
    public func waitUntilClosed() async {
        guard state != .closed else { return }
        await withCheckedContinuation { closeWaiters.append($0) }
    }

    /// Closes the connection. Requests waiting for the client fail with
    /// ``LSPTransportError/closed``.
    public func close() async {
        await transport.close()
        didClose()
    }

    // MARK: Sending to the client

    /// Sends a notification to the client, such as `textDocument/publishDiagnostics`.
    public func send<Notification: NotificationType>(_ notification: Notification) async throws {
        guard state != .closed else { throw LSPTransportError.closed }
        try await transport.send(MessageFramer.frame(try JSONRPC.reportingCancellation { try JSONRPC.encodeNotification(notification) }))
    }

    /// Sends a request to the client, such as `workspace/configuration`, and
    /// waits for its answer.
    public func send<Request: RequestType>(_ request: Request) async throws -> Request.Response {
        guard state != .closed else { throw LSPTransportError.closed }
        let id = RequestID.string("server-\(nextID)")
        nextID += 1
        let body = try JSONRPC.reportingCancellation { try JSONRPC.encodeRequest(request, id: id) }
        let response = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<any ResponseType, any Error>) in
            pending[id] = Pending(decode: { json in try JSONRPC.decodeResult(Request.Response.self, from: json) },
                                  continuation: continuation)
            Task { await self.write(body, failing: id) }
        }
        guard let typed = response as? Request.Response else {
            throw LSPTransportError.invalidMessage("unexpected response type for \(Request.method)")
        }
        return typed
    }

    private func write(_ body: Data, failing id: RequestID) async {
        do {
            try await transport.send(MessageFramer.frame(body))
        } catch {
            pending.removeValue(forKey: id)?.continuation.resume(throwing: error)
        }
    }

    // MARK: Receiving

    private func receive(_ body: Data) async {
        switch JSONRPC.parse(body) {
        case let .request(method, id, params)?:
            await handleRequest(method: method, id: id, params: params)
        case let .notification(method, params)?:
            await handleNotification(method: method, params: params)
        case .response?:
            break // read by the receive loop
        case nil:
            // Not JSON-RPC: the protocol answers a parse error without an id.
            try? await transport.send(MessageFramer.frame(JSONRPC.write([
                ("jsonrpc", .string("2.0")), ("id", .null),
                ("error", try JSONValueEncoder().encode(ResponseError(code: .parseError, message: "invalid JSON-RPC message"))),
            ])))
        }
    }

    private func handleRequest(method: String, id: RequestID, params: JSON?) async {
        let result: LSPResult<any ResponseType>
        switch (state, method) {
        case (.waitingForInitialize, let method) where method != InitializeRequest.method:
            result = .failure(ResponseError(code: .serverNotInitialized, message: "the server is not initialized"))
        case (.shutDown, _), (.closed, _):
            result = .failure(ResponseError(code: .invalidRequest, message: "the server is shutting down"))
        default:
            if let type = registry.requestType(for: method) {
                do {
                    let request = try JSONValueDecoder().decode(type, from: params ?? JSONRPC.emptyObject)
                    result = await handler.handle(request, connection: self)
                } catch {
                    result = .failure(.invalidParams("\(error)"))
                }
            } else {
                result = .failure(.methodNotFound(method))
            }
            if case .success = result {
                if method == InitializeRequest.method, state == .waitingForInitialize { state = .running }
                if method == ShutdownRequest.method { state = .shutDown }
            }
        }
        // A response that can't be encoded still gets an answer, so the
        // client doesn't wait for it forever.
        let body: Data
        do {
            body = try JSONRPC.encodeResponse(result, id: id)
        } catch {
            let failure = ResponseError(code: .internalError, message: "the response could not be encoded: \(error)")
            guard let fallback = try? JSONRPC.encodeResponse(.failure(failure), id: id) else { return }
            body = fallback
        }
        try? await transport.send(MessageFramer.frame(body))
    }

    private func handleNotification(method: String, params: JSON?) async {
        if method == ExitNotification.method {
            exitedCleanly = state == .shutDown
            if let type = registry.notificationType(for: method),
               let notification = try? JSONValueDecoder().decode(type, from: params ?? JSONRPC.emptyObject) {
                await handler.handle(notification, connection: self)
            }
            await close()
            return
        }
        // Before `initialize`, notifications other than `exit` are dropped.
        guard state == .running || state == .shutDown else { return }
        guard let type = registry.notificationType(for: method),
              let notification = try? JSONValueDecoder().decode(type, from: params ?? JSONRPC.emptyObject) else { return }
        await handler.handle(notification, connection: self)
    }

    private func handleResponse(id: RequestID, result: JSON?, error: JSON?) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        if let error, error != .null {
            entry.continuation.resume(throwing: JSONRPC.decodeError(error))
            return
        }
        do {
            entry.continuation.resume(returning: try entry.decode(result ?? .null))
        } catch {
            entry.continuation.resume(throwing: error)
        }
    }

    private func didClose() {
        guard state != .closed else { return }
        state = .closed
        let entries = pending
        pending.removeAll()
        for entry in entries.values { entry.continuation.resume(throwing: LSPTransportError.closed) }
        let waiters = closeWaiters
        closeWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}
