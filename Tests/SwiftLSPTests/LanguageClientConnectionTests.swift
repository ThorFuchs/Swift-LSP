import Foundation
import LanguageServerProtocol
import Synchronization
import Testing
import SwiftLSP

/// A small server: hover answers with the word count of the open document,
/// opening a document publishes one diagnostic, and a request to the client
/// is made while handling `textDocument/didSave`.
private final class WordServer: LanguageServerHandler {
    let documents = Mutex<[DocumentURI: String]>([:])
    let clientAnswered = Mutex(false)

    func handle(_ request: any _RequestType, connection: LanguageClientConnection) async -> LSPResult<any ResponseType> {
        switch request {
        case is InitializeRequest:
            return .success(InitializeResult(capabilities: ServerCapabilities(hoverProvider: .bool(true))))
        case let hover as HoverRequest:
            let text = documents.withLock { $0[hover.textDocument.uri] } ?? ""
            let words = text.split(whereSeparator: \.isWhitespace).count
            return .success(HoverResponse(contents: .markupContent(MarkupContent(kind: .plaintext, value: "\(words) words")), range: nil))
        case is ShutdownRequest:
            return .success(VoidResponse())
        default:
            return .failure(.methodNotFound(type(of: request).method))
        }
    }

    func handle(_ notification: any NotificationType, connection: LanguageClientConnection) async {
        switch notification {
        case let open as DidOpenTextDocumentNotification:
            documents.withLock { $0[open.textDocument.uri] = open.textDocument.text }
            try? await connection.send(PublishDiagnosticsNotification(
                uri: open.textDocument.uri,
                diagnostics: [Diagnostic(range: Position(line: 0, utf16index: 0)..<Position(line: 0, utf16index: 1),
                                         severity: .warning, source: "words", message: "first letter")]
            ))
        case is DidSaveTextDocumentNotification:
            // The client's default handler accepts progress creation.
            _ = try? await connection.send(CreateWorkDoneProgressRequest(token: .string("save")))
            clientAnswered.withLock { $0 = true }
        default:
            break
        }
    }
}

@Suite struct LanguageClientConnectionTests {
    private func connect() async throws -> (LanguageServerConnection, LanguageClientConnection, WordServer, Task<Bool, any Error>) {
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        let handler = WordServer()
        let server = LanguageClientConnection(transport: serverEnd, handler: handler)
        let run = Task { try await server.run() }
        let client = LanguageServerConnection(transport: clientEnd)
        try await client.start()
        return (client, server, handler, run)
    }

    @Test func requestsBeforeInitializeAreRefused() async throws {
        let (client, server, _, _) = try await connect()
        let uri = try DocumentURI(string: "file:///a.tex")
        await #expect(throws: ResponseError.self) {
            _ = try await client.send(HoverRequest(textDocument: TextDocumentIdentifier(uri), position: Position(line: 0, utf16index: 0)))
        }
        #expect(await server.state == .waitingForInitialize)
        await client.close()
    }

    @Test func servesTheLifecycleInOrder() async throws {
        let (client, server, handler, run) = try await connect()
        let notifications = await client.notifications()
        let result = try await client.initialize(InitializeRequest(rootURI: nil, capabilities: ClientCapabilities(), workspaceFolders: nil))
        #expect(result.capabilities.hoverProvider == .bool(true))
        #expect(await server.state == .running)

        // didOpen is handled before the hover that follows it.
        let uri = try DocumentURI(string: "file:///a.tex")
        try await client.send(DidOpenTextDocumentNotification(textDocument: TextDocumentItem(
            uri: uri, language: .latex, version: 1, text: "one two three")))
        let hover = try await client.send(HoverRequest(textDocument: TextDocumentIdentifier(uri), position: Position(line: 0, utf16index: 0)))
        guard case .markupContent(let content)? = hover?.contents else { Issue.record("no hover"); return }
        #expect(content.value == "3 words")

        // The server's notification reaches the client.
        for await notification in notifications {
            if case .known(let published as PublishDiagnosticsNotification) = notification {
                #expect(published.diagnostics.first?.message == "first letter")
                break
            }
        }

        // A request from the server to the client, while handling a notification.
        try await client.send(DidSaveTextDocumentNotification(textDocument: TextDocumentIdentifier(uri), text: nil))
        _ = try await client.send(HoverRequest(textDocument: TextDocumentIdentifier(uri), position: Position(line: 0, utf16index: 0)))
        #expect(handler.clientAnswered.withLock { $0 })

        try await client.shutdown()
        #expect(try await run.value == true)
        #expect(await server.state == .closed)
    }

    @Test func requestsAfterShutdownAreRefused() async throws {
        let (client, _, _, run) = try await connect()
        _ = try await client.initialize(InitializeRequest(rootURI: nil, capabilities: ClientCapabilities(), workspaceFolders: nil))
        _ = try await client.send(ShutdownRequest())
        let uri = try DocumentURI(string: "file:///a.tex")
        await #expect(throws: ResponseError.self) {
            _ = try await client.send(HoverRequest(textDocument: TextDocumentIdentifier(uri), position: Position(line: 0, utf16index: 0)))
        }
        try await client.send(ExitNotification())
        #expect(try await run.value == true)
        await client.close()
    }

    @Test func exitWithoutShutdownIsNotClean() async throws {
        let (client, _, _, run) = try await connect()
        _ = try await client.initialize(InitializeRequest(rootURI: nil, capabilities: ClientCapabilities(), workspaceFolders: nil))
        try await client.send(ExitNotification())
        #expect(try await run.value == false)
        await client.close()
    }

    @Test func closingTheTransportEndsRun() async throws {
        let (client, _, _, run) = try await connect()
        await client.close()
        #expect(try await run.value == false)
    }

    @Test func fileHandleTransportCarriesMessages() async throws {
        let toServer = Pipe(), toClient = Pipe()
        let serverEnd = FileHandleTransport(input: toServer.fileHandleForReading, output: toClient.fileHandleForWriting)
        let clientEnd = FileHandleTransport(input: toClient.fileHandleForReading, output: toServer.fileHandleForWriting)
        let server = LanguageClientConnection(transport: serverEnd, handler: WordServer())
        let run = Task { try await server.run() }
        let client = LanguageServerConnection(transport: clientEnd)
        try await client.start()
        let result = try await client.initialize(InitializeRequest(rootURI: nil, capabilities: ClientCapabilities(), workspaceFolders: nil))
        #expect(result.capabilities.hoverProvider == .bool(true))
        try await client.shutdown()
        #expect(try await run.value == true)
        try? toServer.fileHandleForWriting.close()
        try? toClient.fileHandleForWriting.close()
    }

    /// Sends framed messages to a server and returns the bodies it writes back.
    private func exchange(_ messages: [String], expecting count: Int) async throws -> [String] {
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        let server = LanguageClientConnection(transport: serverEnd, handler: WordServer())
        let run = Task { try await server.run() }
        let incoming = try await clientEnd.open()
        for message in messages {
            try await clientEnd.send(MessageFramer.frame(Data(message.utf8)))
        }
        var framer = MessageFramer()
        var bodies: [String] = []
        for try await chunk in incoming {
            bodies += try framer.append(chunk).map { String(decoding: $0, as: UTF8.self) }
            if bodies.count >= count { break }
        }
        await clientEnd.close()
        _ = try? await run.value
        return bodies
    }

    @Test func serverMessagesSpellIntegersPlainly() async throws {
        let text = String(repeating: "word ", count: 100)
        let bodies = try await exchange([
            #"{"jsonrpc":"2.0","id":10,"method":"initialize","params":{"capabilities":{}}}"#,
            #"{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///a.txt","languageId":"plaintext","version":20,"text":"\#(text)"}}}"#,
            #"{"jsonrpc":"2.0","id":100,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///a.txt"},"position":{"line":0,"character":0}}}"#,
        ], expecting: 3)
        #expect(bodies.count == 3)
        #expect(bodies[0].contains(#""id":10"#))
        #expect(bodies.contains { $0.contains(#""id":100"#) && $0.contains("100 words") })
        for body in bodies { #expect(!body.contains(/[0-9]e[0-9]/), "\(body)") }
    }
}
