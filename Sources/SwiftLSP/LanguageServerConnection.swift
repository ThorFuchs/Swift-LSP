import Foundation
public import LanguageServerProtocol
internal import JSON

/// A notification from the server.
public enum ServerNotification: Sendable {
    /// A notification of a method in the connection's message registry.
    case known(any NotificationType)
    /// A notification of a method the registry doesn't know, such as a
    /// server-specific extension.
    case unknown(method: String, params: LSPAny?)
}

/// Answers requests that the server sends to the client.
public typealias ServerRequestHandler = @Sendable (any _RequestType) async -> LSPResult<any ResponseType>

/// A JSON-RPC connection to a language server.
///
/// The connection frames messages over an ``LSPTransport``, encodes and
/// decodes them with Swift-JSON, matches responses to requests, delivers
/// notifications to every subscriber, and answers requests from the server.
/// Cancelling the task that awaits a request sends `$/cancelRequest`.
///
/// Keep a reference to the connection while you use it: its receive loop
/// holds it weakly, so releasing the connection stops receiving.
///
/// ```swift
/// let connection = LanguageServerConnection(transport: transport)
/// try await connection.start()
/// let result = try await connection.initialize(InitializeRequest(
///     rootURI: nil, capabilities: ClientCapabilities(), workspaceFolders: nil
/// ))
/// ```
public actor LanguageServerConnection {
    private struct Pending {
        let decode: @Sendable (JSON) throws -> any ResponseType
        let continuation: CheckedContinuation<any ResponseType, any Error>
    }

    private let transport: any LSPTransport
    private let registry: MessageRegistry
    private let serverRequestHandler: ServerRequestHandler
    private let codec = LSPCodec()
    private var nextID = 1
    private var pending: [RequestID: Pending] = [:]
    private var receiveTask: Task<Void, Never>?
    private var started = false
    private var closedError: (any Error)?
    private var subscribers: [UUID: AsyncStream<ServerNotification>.Continuation] = [:]

    /// Creates a connection.
    ///
    /// - Parameters:
    ///   - transport: The byte stream to the server.
    ///   - registry: The requests and notifications the connection decodes.
    ///     Defaults to every LSP message.
    ///   - serverRequestHandler: Answers requests from the server. The default
    ///     handler accepts progress and capability registration and reports
    ///     every other method as not found.
    public init(
        transport: any LSPTransport,
        registry: MessageRegistry = .lspProtocol,
        serverRequestHandler: @escaping ServerRequestHandler = LanguageServerConnection.defaultServerRequestHandler
    ) {
        self.transport = transport
        self.registry = registry
        self.serverRequestHandler = serverRequestHandler
    }

    /// Subscribes to notifications from the server.
    ///
    /// Each call returns a new stream that receives every notification from
    /// then on, in the order they arrive, so several components (diagnostics,
    /// progress, the app) can listen independently. Streams finish when the
    /// connection closes; a stream ends its subscription when its consumer
    /// stops iterating.
    public func notifications() -> AsyncStream<ServerNotification> {
        let (stream, continuation) = AsyncStream<ServerNotification>.makeStream()
        guard closedError == nil else {
            continuation.finish()
            return stream
        }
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

    private func publish(_ notification: ServerNotification) {
        for continuation in subscribers.values {
            continuation.yield(notification)
        }
    }

    /// Accepts `window/workDoneProgress/create`, `client/registerCapability`
    /// and `client/unregisterCapability`, and answers other requests with
    /// "method not found".
    public static let defaultServerRequestHandler: ServerRequestHandler = { request in
        switch type(of: request).method {
        case "window/workDoneProgress/create", "client/registerCapability", "client/unregisterCapability":
            .success(VoidResponse())
        default:
            .failure(.methodNotFound(type(of: request).method))
        }
    }

    /// Opens the transport and starts receiving.
    public func start() async throws {
        guard !started else { return }
        started = true
        let stream = try await transport.open()
        receiveTask = Task { [weak self] in
            var framer = MessageFramer()
            do {
                for try await chunk in stream {
                    for body in try framer.append(chunk) {
                        await self?.receive(body)
                    }
                }
                await self?.didClose(LSPTransportError.closed)
            } catch {
                await self?.didClose(error)
            }
        }
    }

    /// Whether the connection has closed.
    public var isClosed: Bool { closedError != nil }

    // MARK: Sending

    /// Sends a request and waits for its response.
    ///
    /// - Throws: `ResponseError` when the server answers with an error,
    ///   `CancellationError` when the calling task is cancelled (the server
    ///   then gets `$/cancelRequest`), or ``LSPTransportError`` when the
    ///   connection fails.
    public func send<Request: RequestType>(_ request: Request) async throws -> Request.Response {
        if let closedError { throw closedError }
        let id = RequestID.number(nextID)
        nextID += 1
        let body = try encodeRequest(request, id: id)
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<any ResponseType, any Error>) in
                pending[id] = Pending(
                    decode: { json in try Self.decodeResult(Request.Response.self, from: json) },
                    continuation: continuation
                )
                Task { await self.write(body, failing: id) }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        guard let typed = response as? Request.Response else {
            throw LSPTransportError.invalidMessage("unexpected response type for \(Request.method)")
        }
        return typed
    }

    /// Sends a notification.
    public func send<Notification: NotificationType>(_ notification: Notification) async throws {
        if let closedError { throw closedError }
        try await transport.send(MessageFramer.frame(try encodeNotification(notification)))
    }

    /// Closes the connection. Pending requests fail with
    /// ``LSPTransportError/closed``.
    public func close() async {
        await transport.close()
        didClose(LSPTransportError.closed)
    }

    private func write(_ body: Data, failing id: RequestID) async {
        do {
            try await transport.send(MessageFramer.frame(body))
        } catch {
            pending.removeValue(forKey: id)?.continuation.resume(throwing: error)
        }
    }

    private func cancel(_ id: RequestID) async {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.continuation.resume(throwing: CancellationError())
        try? await send(CancelRequestNotification(id: id))
    }

    // MARK: Receiving

    private func receive(_ body: Data) async {
        let json: JSON
        do {
            json = try JSONParser().parse(body)
        } catch {
            return
        }
        guard let object = json.objectValue else { return }
        let method = object["method"]?.stringValue
        let id = object["id"].flatMap { try? JSONValueDecoder().decode(RequestID.self, from: $0) }
        switch (method, id) {
        case let (method?, id?):
            await handleRequest(method: method, id: id, params: object["params"])
        case let (method?, nil):
            handleNotification(method: method, params: object["params"])
        case let (nil, id?):
            handleResponse(id: id, result: object["result"], error: object["error"])
        default:
            break
        }
    }

    private func handleResponse(id: RequestID, result: JSON?, error: JSON?) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        if let error, error != .null {
            let responseError = (try? JSONValueDecoder().decode(ResponseError.self, from: error))
                ?? ResponseError(code: .internalError, message: "unreadable error response")
            entry.continuation.resume(throwing: responseError)
            return
        }
        do {
            entry.continuation.resume(returning: try entry.decode(result ?? .null))
        } catch {
            entry.continuation.resume(throwing: error)
        }
    }

    private func handleNotification(method: String, params: JSON?) {
        if let type = registry.notificationType(for: method),
           let notification = try? JSONValueDecoder().decode(type, from: params ?? Self.emptyObject) {
            publish(.known(notification))
        } else {
            let value = params.flatMap { try? JSONValueDecoder().decode(LSPAny.self, from: $0) }
            publish(.unknown(method: method, params: value))
        }
    }

    private func handleRequest(method: String, id: RequestID, params: JSON?) async {
        let result: LSPResult<any ResponseType>
        if let type = registry.requestType(for: method) {
            do {
                let request = try JSONValueDecoder().decode(type, from: params ?? Self.emptyObject)
                result = await serverRequestHandler(request)
            } catch {
                result = .failure(.invalidParams("\(error)"))
            }
        } else {
            result = .failure(.methodNotFound(method))
        }
        guard let body = try? encodeResponse(result, id: id) else { return }
        try? await transport.send(MessageFramer.frame(body))
    }

    private func didClose(_ error: any Error) {
        guard closedError == nil else { return }
        closedError = error
        let entries = pending
        pending.removeAll()
        for entry in entries.values {
            entry.continuation.resume(throwing: error)
        }
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    // MARK: Encoding

    private static let emptyObject = JSON.object(try! JSONObject())

    private func encodeRequest<Request: RequestType>(_ request: Request, id: RequestID) throws -> Data {
        var members: [(String, JSON)] = [
            ("jsonrpc", .string("2.0")),
            ("id", try JSONValueEncoder().encode(id)),
            ("method", .string(Request.method)),
        ]
        if let params = try Self.params(request) { members.append(("params", params)) }
        return try Self.write(members)
    }

    private func encodeNotification<Notification: NotificationType>(_ notification: Notification) throws -> Data {
        var members: [(String, JSON)] = [
            ("jsonrpc", .string("2.0")),
            ("method", .string(Notification.method)),
        ]
        if let params = try Self.params(notification) { members.append(("params", params)) }
        return try Self.write(members)
    }

    private func encodeResponse(_ result: LSPResult<any ResponseType>, id: RequestID) throws -> Data {
        var members: [(String, JSON)] = [
            ("jsonrpc", .string("2.0")),
            ("id", try JSONValueEncoder().encode(id)),
        ]
        switch result {
        case .success(let response):
            let value = try JSONValueEncoder().encode(response)
            // A response without content, such as `VoidResponse`, is `null`.
            let isEmpty = value.objectValue.map { $0.members.isEmpty } ?? false
            members.append(("result", isEmpty ? .null : value))
        case .failure(let error):
            members.append(("error", try JSONValueEncoder().encode(error)))
        }
        return try Self.write(members)
    }

    /// The `params` member, omitted for messages without content.
    private static func params(_ message: some Encodable) throws -> JSON? {
        let value = try JSONValueEncoder().encode(message)
        if let object = value.objectValue, object.members.isEmpty { return nil }
        return value
    }

    private static func write(_ members: [(String, JSON)]) throws -> Data {
        let object = try JSONObject(members: members.map { JSONMember($0.0, value: $0.1) })
        return try JSONWriter(options: .init(indentation: nil, keyOrder: .insertion)).write(.object(object))
    }

    private static func decodeResult<Response: ResponseType>(_ type: Response.Type, from json: JSON) throws -> any ResponseType {
        do {
            return try JSONValueDecoder().decode(type, from: json)
        } catch {
            // Responses without content arrive as `null`.
            if json == .null { return try JSONValueDecoder().decode(type, from: emptyObject) }
            throw error
        }
    }
}

extension LanguageServerConnection {
    /// Sends `initialize`, then the `initialized` notification.
    ///
    /// - Parameter request: The client's parameters and capabilities.
    /// - Returns: The server's capabilities and information.
    public func initialize(_ request: InitializeRequest) async throws -> InitializeResult {
        let result = try await send(request)
        try await send(InitializedNotification())
        return result
    }

    /// Sends `shutdown`, then `exit`, and closes the connection.
    public func shutdown() async throws {
        _ = try await send(ShutdownRequest())
        try await send(ExitNotification())
        await close()
    }
}
