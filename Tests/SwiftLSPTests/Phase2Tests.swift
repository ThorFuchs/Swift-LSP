import Foundation
import JSON
import LanguageServerProtocol
import Testing
import SwiftLSP

@Suite("Text line index")
struct TextLineIndexTests {
    @Test func convertsOffsetsAndPositions() {
        let lines = TextLineIndex("ab\r\ncd\nef\r👍🏽")
        #expect(lines.lineCount == 4)
        #expect(lines.position(of: 0) == Position(line: 0, utf16index: 0))
        #expect(lines.position(of: 4) == Position(line: 1, utf16index: 0))
        #expect(lines.position(of: 9) == Position(line: 2, utf16index: 2))
        #expect(lines.position(of: 10) == Position(line: 3, utf16index: 0))
        #expect(lines.offset(of: Position(line: 3, utf16index: 4)) == 14)
        // Past the end of a line clamps to its end, past the text to the end.
        #expect(lines.offset(of: Position(line: 0, utf16index: 99)) == 4)
        #expect(lines.offset(of: Position(line: 9, utf16index: 0)) == 14)
        #expect(lines.position(of: 99) == Position(line: 3, utf16index: 4))
        #expect(TextLineIndex("").lineCount == 1)
        #expect(TextLineIndex("a\n").lineCount == 2)
    }
}

@Suite("Document synchronization")
struct DocumentSynchronizerTests {
    private func setUp(_ kind: TextDocumentSyncKind) async throws -> (DocumentSynchronizer, FakeServer, LanguageServerConnection) {
        let (client, server) = InMemoryTransport.pair()
        let connection = LanguageServerConnection(transport: client)
        let fake = try await FakeServer(server)
        try await connection.start()
        let sync = DocumentSynchronizer(connection: connection, syncKind: kind, coalescingDelay: .seconds(60))
        return (sync, fake, connection)
    }

    private func text(_ json: JSON?) -> String {
        guard let json else { return "" }
        return String(decoding: try! JSONWriter(options: .init(indentation: nil, keyOrder: .scalar)).write(json), as: UTF8.self)
    }

    @Test func coalescesIncrementalEdits() async throws {
        let (sync, server, connection) = try await setUp(.incremental)
        let uri = try DocumentURI(string: "file:///tmp/a.swift")
        try await sync.open(uri, language: .swift, text: "let a = 1\nlet b = 2")
        let open = try await server.next()
        #expect(open.method == "textDocument/didOpen")

        // Type "x" after "let ", then replace "2" with "42".
        await sync.edit(uri, editedRange: NSRange(location: 4, length: 1), changeInLength: 1, newText: "let xa = 1\nlet b = 2")
        await sync.edit(uri, editedRange: NSRange(location: 19, length: 2), changeInLength: 1, newText: "let xa = 1\nlet b = 42")
        let snapshot = try #require(try await sync.flush(uri))
        #expect(snapshot.version == 2)
        #expect(snapshot.text == "let xa = 1\nlet b = 42")

        let change = try await server.next()
        #expect(change.method == "textDocument/didChange")
        let params = try #require(change["params"]?.objectValue)
        #expect(text(params["textDocument"]) == #"{"uri":"file:///tmp/a.swift","version":2}"#)
        #expect(text(params["contentChanges"]) == #"[{"range":{"end":{"character":4,"line":0},"start":{"character":4,"line":0}},"rangeLength":0,"text":"x"},{"range":{"end":{"character":9,"line":1},"start":{"character":8,"line":1}},"rangeLength":1,"text":"42"}]"#)

        // Nothing pending: the version stays.
        #expect(try await sync.flush(uri)?.version == 2)
        try await sync.close(uri)
        #expect(try await server.next().method == "textDocument/didClose")
        #expect(await sync.text(of: uri) == nil)
        withExtendedLifetime(connection) {}
    }

    @Test func sendsTheWholeTextForFullSync() async throws {
        let (sync, server, connection) = try await setUp(.full)
        let uri = try DocumentURI(string: "file:///tmp/b.swift")
        try await sync.open(uri, language: .swift, text: "a")
        _ = try await server.next()
        await sync.edit(uri, editedRange: NSRange(location: 1, length: 1), changeInLength: 1, newText: "ab")
        try await sync.flush(uri)
        let change = try await server.next()
        #expect(text(change["params"]?.objectValue?["contentChanges"]) == #"[{"text":"ab"}]"#)
        withExtendedLifetime(connection) {}
    }

    @Test func flushesAfterTheDelay() async throws {
        let (client, server) = InMemoryTransport.pair()
        let connection = LanguageServerConnection(transport: client)
        let fake = try await FakeServer(server)
        try await connection.start()
        let sync = DocumentSynchronizer(connection: connection, syncKind: .incremental, coalescingDelay: .milliseconds(10))
        let uri = try DocumentURI(string: "file:///tmp/c.swift")
        try await sync.open(uri, language: .swift, text: "")
        _ = try await fake.next()
        await sync.edit(uri, editedRange: NSRange(location: 0, length: 1), changeInLength: 1, newText: "x")
        let change = try await fake.next()
        #expect(change.method == "textDocument/didChange")
        withExtendedLifetime(connection) {}
    }

    @Test func readsSyncKindFromCapabilities() {
        #expect(DocumentSynchronizer.syncKind(for: ServerCapabilities(textDocumentSync: .kind(.full))) == .full)
        #expect(DocumentSynchronizer.syncKind(for: ServerCapabilities(
            textDocumentSync: .options(TextDocumentSyncOptions(change: .incremental))
        )) == .incremental)
        #expect(DocumentSynchronizer.syncKind(for: ServerCapabilities()) == .none)
    }
}

@Suite("Semantic tokens")
struct SemanticTokensTests {
    private let legend = SemanticTokensLegend(tokenTypes: ["keyword", "function", "variable"], tokenModifiers: ["declaration", "readonly"])

    @Test func decodesRelativeData() throws {
        let text = "let a = 1\nfunc f() {}"
        // "let" keyword; "a" variable declaration+readonly; next line "func", "f".
        let data: [UInt32] = [0, 0, 3, 0, 0, 0, 4, 1, 2, 3, 1, 0, 4, 0, 0, 0, 5, 1, 1, 1]
        let tokens = try SemanticTokenDecoder.decode(data, legend: legend, lines: TextLineIndex(text))
        #expect(tokens == [
            SemanticToken(range: NSRange(location: 0, length: 3), type: "keyword"),
            SemanticToken(range: NSRange(location: 4, length: 1), type: "variable", modifiers: ["declaration", "readonly"]),
            SemanticToken(range: NSRange(location: 10, length: 4), type: "keyword"),
            SemanticToken(range: NSRange(location: 15, length: 1), type: "function", modifiers: ["declaration"]),
        ])
    }

    @Test func rejectsAndSkipsBadData() throws {
        #expect(throws: SemanticTokensError.malformedData(count: 4)) {
            try SemanticTokenDecoder.decode([0, 0, 1, 0], legend: legend, lines: TextLineIndex("a"))
        }
        // An unknown type index is skipped.
        #expect(try SemanticTokenDecoder.decode([0, 0, 1, 9, 0], legend: legend, lines: TextLineIndex("a")).isEmpty)
    }

    @Test func appliesDeltas() throws {
        let previous: [UInt32] = [0, 0, 3, 0, 0, 0, 4, 1, 2, 0]
        let delta = SemanticTokensDelta(resultId: "2", edits: [
            SemanticTokensEdit(start: 5, deleteCount: 5, data: [0, 4, 2, 2, 0]),
            SemanticTokensEdit(start: 0, deleteCount: 0, data: [0, 0, 1, 0, 0]),
        ])
        #expect(try SemanticTokenDecoder.apply(delta, to: previous) == [0, 0, 1, 0, 0, 0, 0, 3, 0, 0, 0, 4, 2, 2, 0])
        #expect(throws: SemanticTokensError.self) {
            try SemanticTokenDecoder.apply(SemanticTokensDelta(edits: [SemanticTokensEdit(start: 8, deleteCount: 5)]), to: previous)
        }
    }

    @Test func clientUsesFullThenDelta() async throws {
        let (client, server) = InMemoryTransport.pair()
        let connection = LanguageServerConnection(transport: client)
        let fake = try await FakeServer(server)
        try await connection.start()
        let sync = DocumentSynchronizer(connection: connection, syncKind: .incremental, coalescingDelay: .seconds(60))
        let tokens = SemanticTokensClient(
            connection: connection,
            synchronizer: sync,
            options: SemanticTokensOptions(legend: legend, range: .bool(true), full: .value(.init(delta: true)))
        )
        let uri = try DocumentURI(string: "file:///tmp/d.swift")
        try await sync.open(uri, language: .swift, text: "let a")
        _ = try await fake.next()

        let first = Task { try await tokens.tokens(for: uri) }
        let full = try await fake.next()
        #expect(full.method == "textDocument/semanticTokens/full")
        try await fake.send(#"{"jsonrpc":"2.0","id":\#(full.idText!),"result":{"resultId":"1","data":[0,0,3,0,0,0,4,1,2,0]}}"#)
        let firstResult = try #require(try await first.value)
        #expect(firstResult.tokens.map(\.type) == ["keyword", "variable"])
        #expect(firstResult.snapshot.version == 1)

        await sync.edit(uri, editedRange: NSRange(location: 5, length: 1), changeInLength: 1, newText: "let ab")
        let second = Task { try await tokens.tokens(for: uri) }
        #expect(try await fake.next().method == "textDocument/didChange")
        let delta = try await fake.next()
        #expect(delta.method == "textDocument/semanticTokens/full/delta")
        #expect(delta["params"]?.objectValue?["previousResultId"]?.stringValue == "1")
        try await fake.send(#"{"jsonrpc":"2.0","id":\#(delta.idText!),"result":{"resultId":"2","edits":[{"start":7,"deleteCount":1,"data":[2]}]}}"#)
        let secondResult = try #require(try await second.value)
        #expect(secondResult.snapshot.text == "let ab")
        #expect(secondResult.tokens.last?.range == NSRange(location: 4, length: 2))
        withExtendedLifetime(connection) {}
    }
}

@Suite("Diagnostics store")
struct DiagnosticsStoreTests {
    @Test func collectsPublishedDiagnostics() async throws {
        let (client, server) = InMemoryTransport.pair()
        let connection = LanguageServerConnection(transport: client)
        let fake = try await FakeServer(server)
        try await connection.start()
        let store = DiagnosticsStore()
        await store.observe(connection)
        var updates = await store.updates().makeAsyncIterator()
        try await fake.send(#"{"jsonrpc":"2.0","method":"textDocument/publishDiagnostics","params":{"uri":"file:///tmp/e.swift","version":4,"diagnostics":[{"range":{"start":{"line":1,"character":2},"end":{"line":1,"character":5}},"severity":1,"message":"bad"}]}}"#)
        let uri = await updates.next()
        #expect(uri?.stringValue == "file:///tmp/e.swift")
        let entry = try #require(await store.entry(for: try DocumentURI(string: "file:///tmp/e.swift")))
        #expect(entry.version == 4)
        let diagnostic = try #require(entry.diagnostics.first)
        #expect(diagnostic.message == "bad")
        #expect(diagnostic.range(in: TextLineIndex("x\n  hello")) == NSRange(location: 4, length: 3))
        await store.remove(try DocumentURI(string: "file:///tmp/e.swift"))
        #expect(await store.diagnostics(for: try DocumentURI(string: "file:///tmp/e.swift")).isEmpty)
        withExtendedLifetime(connection) {}
    }

    @Test func advertisesTheImplementedCapabilities() throws {
        let capabilities = ClientCapabilities.swiftLSP
        #expect(capabilities.general?.positionEncodings == [.utf16])
        let semantic = try #require(capabilities.textDocument?.semanticTokens)
        #expect(semantic.tokenTypes.contains("function"))
        #expect(semantic.formats == [.relative])
    }
}
