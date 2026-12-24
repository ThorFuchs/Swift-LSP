import Foundation
import LanguageServerProtocol
import Testing
import SwiftLSP

/// Phase 0 checks that the Swift.org LSP model types round-trip through
/// Swift-JSON, and that Swift-JSON reads what servers send.
@Suite("LSP codec")
struct LSPCodecTests {
    private let codec = LSPCodec()

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws {
        let data = try codec.encode(value)
        let decoded = try codec.decode(T.self, from: data)
        #expect(decoded == value)
        // Swift-JSON's output is also valid for Foundation, so servers built
        // on any JSON stack can read it.
        let foundation = try JSONDecoder().decode(T.self, from: data)
        #expect(foundation == value)
    }

    @Test func positionsAndRangesUseUTF16() throws {
        let position = Position(line: 3, utf16index: 7)
        try roundTrip(position)
        let text = try #require(String(data: try codec.encode(position), encoding: .utf8))
        #expect(text == #"{"character":7,"line":3}"#)
    }

    @Test func integersAreWrittenWithoutExponents() throws {
        // Swift-JSON's shortest spelling would write 10 as 1e1, which clients
        // reading unsigned integers (Rust's serde) reject.
        let position = Position(line: 10, utf16index: 200)
        try roundTrip(position)
        #expect(String(decoding: try codec.encode(position), as: UTF8.self) == #"{"character":200,"line":10}"#)
        let tokens = DocumentSemanticTokensResponse(data: [10, 100, 1_000, 20_000, 4_000_000_000])
        #expect(String(decoding: try codec.encode(tokens), as: UTF8.self) == #"{"data":[10,100,1000,20000,4000000000]}"#)
    }

    /// Swift-JSON 1 and 2 report a cancelled task with different errors.
    @Test func cancelledWorkThrowsCancellationError() async throws {
        let data = try codec.encode(Position(line: 3, utf16index: 7))
        let task = Task { [codec] in
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) { try codec.encode(Position(line: 3, utf16index: 7)) }
            #expect(throws: CancellationError.self) { try codec.decode(Position.self, from: data) }
        }
        await task.value
    }

    @Test func initializeRequestRoundTrips() throws {
        let capabilities = ClientCapabilities(general: GeneralClientCapabilities(positionEncodings: [.utf16]))
        let request = InitializeRequest(
            processId: 42,
            clientInfo: .init(name: "Swift-LSP", version: "0.1.0"),
            rootURI: try DocumentURI(string: "file:///tmp/project"),
            capabilities: capabilities,
            workspaceFolders: nil
        )
        try roundTrip(request)
        let text = try #require(String(data: try codec.encode(request), encoding: .utf8))
        #expect(text.contains(#""positionEncodings":["utf-16"]"#))
    }

    @Test func incrementalChangesRoundTrip() throws {
        let change = DidChangeTextDocumentNotification(
            textDocument: VersionedTextDocumentIdentifier(try DocumentURI(string: "file:///tmp/a.swift"), version: 2),
            contentChanges: [
                TextDocumentContentChangeEvent(
                    range: Position(line: 0, utf16index: 4)..<Position(line: 0, utf16index: 5),
                    rangeLength: 1,
                    text: "x👍🏽"
                ),
            ]
        )
        try roundTrip(change)
    }

    @Test func decodesServerDiagnostics() throws {
        let json = """
        {"uri":"file:///tmp/a.swift","version":3,"diagnostics":[{"range":{"start":{"line":1,"character":4},"end":{"line":1,"character":9}},"severity":1,"source":"sourcekitd","message":"cannot find 'foo' in scope"}]}
        """
        let notification = try codec.decode(PublishDiagnosticsNotification.self, from: Data(json.utf8))
        #expect(notification.version == 3)
        let diagnostic = try #require(notification.diagnostics.first)
        #expect(diagnostic.severity == .error)
        #expect(diagnostic.range == Position(line: 1, utf16index: 4)..<Position(line: 1, utf16index: 9))
        #expect(diagnostic.message == "cannot find 'foo' in scope")
        try roundTrip(notification)
    }

    @Test func decodesSemanticTokens() throws {
        let json = #"{"resultId":"7","data":[0,4,3,1,0,0,4,1,2,1]}"#
        let tokens = try codec.decode(DocumentSemanticTokensResponse.self, from: Data(json.utf8))
        #expect(tokens.resultId == "7")
        #expect(tokens.data == [0, 4, 3, 1, 0, 0, 4, 1, 2, 1])
        try roundTrip(tokens)
    }

    @Test func arbitraryValuesSurvive() throws {
        let value: LSPAny = .dictionary([
            "flag": .bool(true),
            "count": .int(3),
            "ratio": .double(0.5),
            "name": .string("ä\u{1F600}\"\\"),
            "items": .array([.null, .int(-1)]),
        ])
        try roundTrip(value)
    }

    @Test func rejectsMalformedJSON() {
        #expect(throws: (any Error).self) {
            try codec.decode(Position.self, from: Data(#"{"line":1,"character":}"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try codec.decode(Position.self, from: Data(#"{"line":"one","character":2}"#.utf8))
        }
    }

    @Test func outputIsDeterministic() throws {
        let value: LSPAny = .dictionary(["b": .int(1), "a": .int(2), "c": .dictionary(["z": .null, "y": .bool(false)])])
        let first = try codec.encode(value)
        let second = try codec.encode(value)
        #expect(first == second)
        #expect(String(data: first, encoding: .utf8) == #"{"a":2,"b":1,"c":{"y":false,"z":null}}"#)
    }
}
