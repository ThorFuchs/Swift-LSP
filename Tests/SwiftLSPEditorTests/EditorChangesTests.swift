import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import SwiftLSPEditor
import Synchronization
import Testing

/// A server that renames without `prepareProvider`, answers with a fixed
/// document version and records the requests about changing text.
private final class ChangeServer: LanguageServerHandler {
    let formatted = Mutex<[Range<Position>?]>([])
    let changedFiles = Mutex<[DocumentURI]>([])

    func handle(_ request: any _RequestType, connection: LanguageClientConnection) async -> LSPResult<any ResponseType> {
        switch request {
        case is InitializeRequest:
            return .success(InitializeResult(capabilities: ServerCapabilities(
                textDocumentSync: .options(TextDocumentSyncOptions(openClose: true, change: .incremental)),
                documentFormattingProvider: .bool(true),
                documentRangeFormattingProvider: .bool(true),
                renameProvider: .bool(true)
            )))
        case let rename as RenameRequest:
            guard rename.newName != "1" else {
                return .failure(ResponseError(code: .invalidParams, message: "not a name"))
            }
            let end = Position(line: 0, utf16index: rename.position.utf16index + 1)
            let version = rename.newName == "stale" ? 0 : 1
            return .success(WorkspaceEdit(documentChanges: [.textDocumentEdit(TextDocumentEdit(
                textDocument: OptionalVersionedTextDocumentIdentifier(rename.textDocument.uri, version: version),
                edits: [.textEdit(TextEdit(range: rename.position..<end, newText: rename.newName))]
            ))]) as WorkspaceEdit?)
        case is DocumentFormattingRequest:
            formatted.withLock { $0.append(nil) }
            return .success([TextEdit]() as [TextEdit]?)
        case let range as DocumentRangeFormattingRequest:
            formatted.withLock { $0.append(range.range) }
            return .success([TextEdit(range: range.range, newText: "")] as [TextEdit]?)
        default:
            return .failure(.methodNotFound(type(of: request).method))
        }
    }

    func handle(_ notification: any NotificationType, connection: LanguageClientConnection) async {
        if let changed = notification as? DidChangeWatchedFilesNotification {
            changedFiles.withLock { $0 += changed.changes.map(\.uri) }
        }
    }
}

/// Tests renaming and formatting with a server in the same process.
@Suite("Renaming and formatting")
@MainActor
struct EditorChangesTests {
    private let uri = DocumentURI(URL(fileURLWithPath: "/tmp/Changes.swift"))
    private let source = "let a = b\n"
    private let server = ChangeServer()
    private let options = FormattingOptions(tabSize: 4, insertSpaces: true)

    private func start() async throws -> EditorLanguageModel {
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        let peer = LanguageClientConnection(transport: serverEnd, handler: server)
        Task { try? await peer.run() }
        let connection = LanguageServerConnection(transport: clientEnd)
        try await connection.start()
        let result = try await connection.initialize(InitializeRequest(
            rootURI: nil, capabilities: .swiftLSP, workspaceFolders: nil
        ))
        let model = EditorLanguageModel(
            uri: uri, language: .swift, text: source,
            connection: connection, capabilities: result.capabilities, diagnostics: DiagnosticsStore()
        )
        try await model.start()
        return model
    }

    @Test func withoutPreparingTheIdentifierIsRenamed() async throws {
        let model = try await start()
        #expect(try await model.renameTarget(text: source, offset: 9) == RenameTarget(range: NSRange(location: 8, length: 1), name: "b"))
        #expect(try await model.renameTarget(text: source, offset: 6) == nil)
        let edits = try #require(try await model.rename(text: source, offset: 8, to: "box"))
        #expect(edits.map { $0.applied(to: source) } == ["let a = box\n"])
        let fix = try #require(EditorTranslation.codeFix(edits[0], title: "Rename", in: source))
        #expect(fix.combinedEdit(in: source)?.text == "box")
        try await model.stop()
    }

    @Test func renamingFailsWithTheServersReason() async throws {
        let model = try await start()
        await #expect(throws: ResponseError(code: .invalidParams, message: "not a name")) {
            try await model.rename(text: source, offset: 8, to: "1")
        }
        try await model.stop()
    }

    @Test func editsForAnotherTextAreDropped() async throws {
        let model = try await start()
        #expect(try await model.rename(text: source, offset: 8, to: "stale") == nil)
        #expect(try await model.rename(text: "other", offset: 0, to: "x") == nil)
        #expect(try await model.formatting(text: "other", options: options) == nil)
        #expect(server.formatted.withLock { $0.isEmpty })
        try await model.stop()
        #expect(try await model.rename(text: source, offset: 8, to: "x") == nil)
        #expect(try await model.formatting(text: source, options: options) == nil)
    }

    @Test func formattingAsksForTheDocumentOrARange() async throws {
        let model = try await start()
        let whole = try #require(try await model.formatting(text: source, options: options))
        #expect(whole.edits.isEmpty)
        #expect(EditorTranslation.codeFix(whole, title: "Format", in: source) == nil)
        let part = try #require(try await model.formatting(text: source, range: NSRange(location: 3, length: 2), options: options))
        #expect(part.applied(to: source) == "let = b\n")
        let range = Position(line: 0, utf16index: 3)..<Position(line: 0, utf16index: 5)
        #expect(server.formatted.withLock { $0 } == [nil, range])
        try await model.stop()
    }

    @Test func changedFilesAreReported() async throws {
        let model = try await start()
        let file = DocumentURI(URL(fileURLWithPath: "/tmp/Other.swift"))
        try await model.client.filesChanged([file])
        // This server has no index to wait for.
        try await model.client.waitForIndex()
        try await waitFor("the notification") { server.changedFiles.withLock { $0 } == [file] }
        try await model.stop()
    }
}

/// Renames and formats with sourcekit-lsp, as an app does.
@Suite("Renaming and formatting with sourcekit-lsp", .enabled(if: EditorServer.executable != nil, "sourcekit-lsp not found"))
@MainActor
struct SourceKitChangesTests {
    @Test func renamesAndFormatsADocument() async throws {
        let server = try await EditorServer.start()
        defer { server.cleanUp() }
        let source = "func greet(name: String) {\nprint(name)\n}\ngreet(name: \"x\")\n"
        let file = try server.write("Greeting.swift", source)
        let model = EditorLanguageModel(
            uri: DocumentURI(file), language: .swift, text: source,
            connection: server.connection, capabilities: server.capabilities, diagnostics: server.diagnostics
        )
        try await model.start()
        #expect(model.client.providesRename && model.client.providesFormatting && model.client.providesRangeFormatting)

        let target = try #require(try await model.renameTarget(text: source, offset: 6))
        #expect(target.name == "greet(name:)")
        #expect((source as NSString).substring(with: target.range) == "greet")
        #expect((try? await model.renameTarget(text: source, offset: 0)) == nil)

        let renamed = try #require(try await model.rename(text: source, offset: 6, to: "welcome(guest:)"))
        #expect(renamed.count == 1)
        #expect(renamed.first?.isIn(DocumentURI(file)) == true)
        // sourcekit-lsp renames the parameter with its label.
        #expect(renamed.first?.applied(to: source)
            == "func welcome(guest: String) {\nprint(guest)\n}\nwelcome(guest: \"x\")\n")

        let options = FormattingOptions(tabSize: 4, insertSpaces: true)
        let formatted = try #require(try await model.formatting(text: source, options: options))
        #expect(formatted.applied(to: source) == "func greet(name: String) {\n    print(name)\n}\ngreet(name: \"x\")\n")
        try await model.stop()
        try await server.stop()
    }

    /// A rename in a package changes other files too, which the server knows
    /// from its index; after `filesChanged(_:)` it
    /// knows their new text for the next rename. Through a symbolic link the
    /// server names the open file by two paths, but it changes only once.
    @Test(arguments: [false, true])
    func renamesAcrossFilesTwice(throughLink: Bool) async throws {
        let server = try await EditorServer.start(throughLink: throughLink) { root in
            let sources = root.appendingPathComponent("Sources/Demo")
            try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
            let manifest = "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Demo\", targets: [.target(name: \"Demo\")])\n"
            try Data(manifest.utf8).write(to: root.appendingPathComponent("Package.swift"))
            try Data("struct Counter {}\n".utf8).write(to: sources.appendingPathComponent("Counter.swift"))
            try Data("\nlet shared = Counter()\n".utf8).write(to: sources.appendingPathComponent("Shared.swift"))
        }
        defer { server.cleanUp() }
        let file = server.root.appendingPathComponent("Sources/Demo/Counter.swift")
        let other = server.root.appendingPathComponent("Sources/Demo/Shared.swift")
        var source = try String(contentsOf: file, encoding: .utf8)
        let model = EditorLanguageModel(
            uri: DocumentURI(file), language: .swift, text: source,
            connection: server.connection, capabilities: server.capabilities, diagnostics: server.diagnostics
        )
        try await model.start()

        for name in ["Tally", "Score"] {
            try await model.client.waitForIndex()
            let edits = try #require(try await model.rename(text: source, offset: 8, to: name))
            #expect(edits.count == 2)
            let own = try #require(edits.first { $0.isIn(DocumentURI(file)) })
            let foreign = try #require(edits.first { $0.isIn(DocumentURI(other)) })
            let otherText = try #require(foreign.applied(to: String(contentsOf: other, encoding: .utf8)))
            #expect(otherText == "\nlet shared = \(name)()\n")
            try Data(otherText.utf8).write(to: other)

            let fix = try #require(EditorTranslation.codeFix(own, title: "Rename", in: source))
            let change = try #require(fix.combinedEdit(in: source))
            source = try #require(own.applied(to: source))
            #expect(source == "struct \(name) {}\n")
            let length = (change.text as NSString).length
            model.edit(
                editedRange: NSRange(location: change.range.location, length: length),
                changeInLength: length - change.range.length, text: source
            )
            try Data(source.utf8).write(to: file)
            try await model.client.filesChanged([DocumentURI(file), DocumentURI(other)])
        }
        try await model.stop()
        try await server.stop()
    }
}
