import Foundation
import JSON
import LanguageServerProtocol
import Testing
import SwiftLSP

/// The server end of an in-memory transport, scripted by one test task.
final class FakeServer: @unchecked Sendable {
    private let transport: InMemoryTransport
    private var iterator: AsyncThrowingStream<Data, any Error>.AsyncIterator
    private var framer = MessageFramer()
    private var queued: [Data] = []

    init(_ transport: InMemoryTransport) async throws {
        self.transport = transport
        iterator = try await transport.open().makeAsyncIterator()
    }

    /// The next message from the client.
    func next() async throws -> JSONObject {
        while queued.isEmpty {
            guard let chunk = try await iterator.next() else { throw LSPTransportError.closed }
            queued += try framer.append(chunk)
        }
        let body = queued.removeFirst()
        return try #require(try JSONParser().parse(body).objectValue)
    }

    func send(_ json: String) async throws {
        try await transport.send(MessageFramer.frame(Data(json.utf8)))
    }

    func close() async { await transport.close() }
}

extension JSONObject {
    var method: String? { self["method"]?.stringValue }
    var idText: String? {
        guard let id = self["id"] else { return nil }
        return String(decoding: try! JSONWriter().write(id), as: UTF8.self)
    }
}

@Suite("Language server connection")
struct LanguageServerConnectionTests {
    private func connect(
        handler: @escaping ServerRequestHandler = LanguageServerConnection.defaultServerRequestHandler
    ) async throws -> (LanguageServerConnection, FakeServer) {
        let (client, server) = InMemoryTransport.pair()
        let connection = LanguageServerConnection(transport: client, serverRequestHandler: handler)
        let fake = try await FakeServer(server)
        try await connection.start()
        return (connection, fake)
    }

    @Test func initializeHandshake() async throws {
        let (connection, server) = try await connect()
        async let result = connection.initialize(InitializeRequest(
            rootURI: nil,
            capabilities: ClientCapabilities(general: GeneralClientCapabilities(positionEncodings: [.utf16])),
            workspaceFolders: nil
        ))
        let request = try await server.next()
        #expect(request.method == "initialize")
        #expect(request["jsonrpc"]?.stringValue == "2.0")
        #expect(request.idText == "1")
        try await server.send(#"{"jsonrpc":"2.0","id":1,"result":{"capabilities":{"positionEncoding":"utf-16","hoverProvider":true},"serverInfo":{"name":"fake"}}}"#)
        let initialized = try await server.next()
        #expect(initialized.method == "initialized")
        #expect(initialized["params"] == nil)
        #expect(initialized["id"] == nil)
        let info = try await result
        #expect(info.capabilities.positionEncoding == .utf16)
    }

    @Test func matchesOutOfOrderResponses() async throws {
        let (connection, server) = try await connect()
        let uri = try DocumentURI(string: "file:///tmp/a.swift")
        async let first = connection.send(HoverRequest(textDocument: TextDocumentIdentifier(uri), position: Position(line: 0, utf16index: 0)))
        async let second = connection.send(HoverRequest(textDocument: TextDocumentIdentifier(uri), position: Position(line: 1, utf16index: 0)))
        let a = try await server.next()
        let b = try await server.next()
        // Answer in reverse order.
        for message in [b, a] {
            let id = try #require(message.idText)
            try await server.send(#"{"jsonrpc":"2.0","id":\#(id),"result":{"contents":{"kind":"plaintext","value":"answer \#(id)"}}}"#)
        }
        let values = try await [first, second].map { hover -> String in
            guard case .markupContent(let content) = hover?.contents else { return "" }
            return content.value
        }
        #expect(Set(values) == ["answer 1", "answer 2"])
        #expect(values[0] != values[1])
    }

    @Test func errorResponsesThrow() async throws {
        let (connection, server) = try await connect()
        let result = Task { try await connection.send(ShutdownRequest()) }
        let request = try await server.next()
        #expect(request.method == "shutdown")
        #expect(request["params"] == nil)
        try await server.send(#"{"jsonrpc":"2.0","id":\#(request.idText!),"error":{"code":-32601,"message":"nope"}}"#)
        await #expect(throws: ResponseError(code: .methodNotFound, message: "nope")) {
            _ = try await result.value
        }
    }

    @Test func nullResultsDecode() async throws {
        let (connection, server) = try await connect()
        async let result = connection.send(ShutdownRequest())
        let request = try await server.next()
        try await server.send(#"{"jsonrpc":"2.0","id":\#(request.idText!),"result":null}"#)
        _ = try await result
    }

    @Test func deliversNotifications() async throws {
        let (connection, server) = try await connect()
        // Two independent subscribers see the same notifications.
        var iterator = await connection.notifications().makeAsyncIterator()
        var second = await connection.notifications().makeAsyncIterator()
        try await server.send(#"{"jsonrpc":"2.0","method":"textDocument/publishDiagnostics","params":{"uri":"file:///tmp/a.swift","diagnostics":[]}}"#)
        try await server.send(#"{"jsonrpc":"2.0","method":"custom/thing","params":{"n":1}}"#)
        guard case .known? = await second.next() else {
            Issue.record("the second subscriber missed the notification")
            return
        }
        guard case .known(let first)? = await iterator.next() else {
            Issue.record("expected a known notification")
            return
        }
        #expect((first as? PublishDiagnosticsNotification)?.uri.stringValue == "file:///tmp/a.swift")
        guard case .unknown(let method, let params)? = await iterator.next() else {
            Issue.record("expected an unknown notification")
            return
        }
        #expect(method == "custom/thing")
        #expect(params == .dictionary(["n": .int(1)]))
    }

    @Test func answersServerRequests() async throws {
        let (connection, server) = try await connect()
        defer { withExtendedLifetime(connection) {} }
        try await server.send(#"{"jsonrpc":"2.0","id":"p1","method":"window/workDoneProgress/create","params":{"token":"t"}}"#)
        let reply = try await server.next()
        #expect(reply.idText == #""p1""#)
        #expect(reply["result"] == .null)
        #expect(reply["error"] == nil)

        try await server.send(#"{"jsonrpc":"2.0","id":7,"method":"workspace/someUnknownMethod","params":{}}"#)
        let unknown = try await server.next()
        #expect(unknown.idText == "7")
        let code = try #require(unknown["error"]?.objectValue?["code"])
        #expect(String(decoding: try JSONWriter().write(code), as: UTF8.self) == "-32601")
    }

    @Test func customHandlerAnswers() async throws {
        let (connection, server) = try await connect { request in
            if request is ShowMessageRequest {
                return .success(MessageActionItem(title: "OK"))
            }
            return .failure(.methodNotFound(type(of: request).method))
        }
        try await server.send(#"{"jsonrpc":"2.0","id":3,"method":"window/showMessageRequest","params":{"type":3,"message":"Pick","actions":[{"title":"OK"}]}}"#)
        let reply = try await server.next()
        #expect(reply["result"]?.objectValue?["title"]?.stringValue == "OK")
        withExtendedLifetime(connection) {}
    }

    @Test func cancellationSendsCancelRequest() async throws {
        let (connection, server) = try await connect()
        let task = Task {
            try await connection.send(ShutdownRequest())
        }
        let request = try await server.next()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let cancel = try await server.next()
        #expect(cancel.method == "$/cancelRequest")
        let id = try #require(cancel["params"]?.objectValue?["id"])
        #expect(String(decoding: try JSONWriter().write(id), as: UTF8.self) == request.idText)
        // A late response to the cancelled request is ignored.
        try await server.send(#"{"jsonrpc":"2.0","id":\#(request.idText!),"result":null}"#)
    }

    @Test func aCancelledTaskSendsNothing() async throws {
        let (connection, _) = try await connect()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await connection.send(ShutdownRequest())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func closingFailsPendingRequests() async throws {
        let (connection, server) = try await connect()
        let result = Task { try await connection.send(ShutdownRequest()) }
        _ = try await server.next()
        await server.close()
        await #expect(throws: LSPTransportError.closed) { _ = try await result.value }
        #expect(await connection.isClosed)
        await #expect(throws: LSPTransportError.closed) { _ = try await connection.send(ShutdownRequest()) }
        // Streams finish, and new subscriptions end at once.
        var iterator = await connection.notifications().makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }

    @Test func ignoresGarbageBodies() async throws {
        let (connection, server) = try await connect()
        try await server.send("not json")
        try await server.send("[1,2]")
        try await server.send(#"{"jsonrpc":"2.0","id":99,"result":null}"#)
        async let result = connection.send(ShutdownRequest())
        let request = try await server.next()
        try await server.send(#"{"jsonrpc":"2.0","id":\#(request.idText!),"result":null}"#)
        _ = try await result
        #expect(await !connection.isClosed)
    }
}
