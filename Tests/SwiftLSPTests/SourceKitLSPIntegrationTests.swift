#if os(macOS) || os(Linux)
import Foundation
import LanguageServerProtocol
import Testing
import SwiftLSP

/// The `sourcekit-lsp` of the toolchain running the tests, if any.
enum SourceKitLSP {
    static let executable: URL? = {
        let fileManager = FileManager.default
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent("sourcekit-lsp")
            if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        #if os(macOS)
        let xcrun = Process()
        let output = Pipe()
        xcrun.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        xcrun.arguments = ["--find", "sourcekit-lsp"]
        xcrun.standardOutput = output
        xcrun.standardError = FileHandle.nullDevice
        guard (try? xcrun.run()) != nil else { return nil }
        xcrun.waitUntilExit()
        let found = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if xcrun.terminationStatus == 0, fileManager.isExecutableFile(atPath: found) {
            return URL(fileURLWithPath: found)
        }
        #endif
        return nil
    }()
}

/// Fails the test instead of hanging when the server doesn't answer.
func withTimeout<T: Sendable>(
    _ duration: Duration,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: duration)
            throw LSPTransportError.invalidMessage("timed out after \(duration)")
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}

@Suite("sourcekit-lsp integration", .enabled(if: SourceKitLSP.executable != nil, "sourcekit-lsp not found"))
struct SourceKitLSPIntegrationTests {
    @Test func fullLifecycle() async throws {
        let executable = try #require(SourceKitLSP.executable)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-lsp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Greeting.swift")
        let source = "struct Greeter {\n    func greet() -> String { \"Hello\" }\n}\n"
        try Data(source.utf8).write(to: file)

        let transport = ProcessTransport(executable: executable)
        let connection = LanguageServerConnection(transport: transport)
        try await connection.start()

        let result = try await withTimeout(.seconds(60)) {
            try await connection.initialize(InitializeRequest(
                processId: Int(ProcessInfo.processInfo.processIdentifier),
                clientInfo: .init(name: "SwiftLSPTests"),
                rootURI: DocumentURI(root),
                capabilities: ClientCapabilities(general: GeneralClientCapabilities(positionEncodings: [.utf16])),
                workspaceFolders: [WorkspaceFolder(uri: DocumentURI(root))]
            ))
        }
        #expect(result.capabilities.documentSymbolProvider != nil)
        #expect(result.capabilities.semanticTokensProvider != nil)

        let uri = DocumentURI(file)
        try await connection.send(DidOpenTextDocumentNotification(
            textDocument: TextDocumentItem(uri: uri, language: .swift, version: 1, text: source)
        ))
        let symbols = try await withTimeout(.seconds(60)) {
            try await connection.send(DocumentSymbolRequest(textDocument: TextDocumentIdentifier(uri)))
        }
        guard case .documentSymbols(let documentSymbols)? = symbols else {
            Issue.record("expected document symbols, got \(String(describing: symbols))")
            return
        }
        #expect(documentSymbols.map(\.name) == ["Greeter"])
        #expect(documentSymbols.first?.children?.map(\.name) == ["greet()"])

        try await withTimeout(.seconds(60)) { try await connection.shutdown() }
        let status = try await withTimeout(.seconds(30)) { await transport.waitForExit() }
        #expect(status == 0)
        #expect(await connection.isClosed)
    }

    @Test func semanticTokensAndDiagnosticsFollowEdits() async throws {
        let executable = try #require(SourceKitLSP.executable)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-lsp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Counter.swift")
        let source = "struct Counter {\n    var value = 0\n}\nlet counter = Counter()\n"
        try Data(source.utf8).write(to: file)

        let transport = ProcessTransport(executable: executable)
        let connection = LanguageServerConnection(transport: transport)
        try await connection.start()
        let diagnostics = DiagnosticsStore()
        await diagnostics.observe(connection)
        let updates = await diagnostics.updates()

        let result = try await withTimeout(.seconds(60)) {
            try await connection.initialize(InitializeRequest(
                processId: Int(ProcessInfo.processInfo.processIdentifier),
                clientInfo: .init(name: "SwiftLSPTests"),
                rootURI: DocumentURI(root),
                capabilities: .swiftLSP,
                workspaceFolders: [WorkspaceFolder(uri: DocumentURI(root))]
            ))
        }
        let options = try #require(result.capabilities.semanticTokensProvider)
        let synchronizer = DocumentSynchronizer(
            connection: connection,
            syncKind: DocumentSynchronizer.syncKind(for: result.capabilities)
        )
        let tokens = SemanticTokensClient(connection: connection, synchronizer: synchronizer, options: options)

        let uri = DocumentURI(file)
        try await synchronizer.open(uri, language: .swift, text: source)
        let first = try #require(await withTimeout(.seconds(60)) { try await tokens.tokens(for: uri) })
        let text = first.snapshot.text as NSString
        // sourcekit-lsp annotates references; declarations and keywords are
        // left to syntactic highlighting.
        let reference = try #require(first.tokens.first { text.substring(with: $0.range) == "Counter" })
        #expect(reference.type == "struct")

        // Insert a line with an undefined identifier: the reference must move
        // with the edit, and the error must be reported at the right place.
        let insertion = "    var broken = missingName\n"
        let location = (source as NSString).range(of: "}").location
        await synchronizer.edit(
            uri,
            editedRange: NSRange(location: location, length: insertion.utf16.count),
            changeInLength: insertion.utf16.count,
            newText: (source as NSString).replacingCharacters(in: NSRange(location: location, length: 0), with: insertion)
        )
        let second = try #require(await withTimeout(.seconds(60)) { try await tokens.tokens(for: uri) })
        #expect(second.snapshot.version == 2)
        let edited = second.snapshot.text as NSString
        let moved = try #require(second.tokens.first { $0.type == "struct" })
        #expect(edited.substring(with: moved.range) == "Counter")
        #expect(moved.range.location == reference.range.location + insertion.utf16.count)

        let found = try await withTimeout(.seconds(60)) {
            var iterator = updates.makeAsyncIterator()
            while let changed = await iterator.next() {
                guard changed == uri, let entry = await diagnostics.entry(for: uri) else { continue }
                if entry.version == nil || entry.version == 2, !entry.diagnostics.isEmpty {
                    return entry.diagnostics
                }
            }
            return []
        }
        let lines = TextLineIndex(second.snapshot.text)
        #expect(found.contains { edited.substring(with: $0.range(in: lines)) == "missingName" })

        try await synchronizer.close(uri)
        try await withTimeout(.seconds(60)) { try await connection.shutdown() }
        _ = try await withTimeout(.seconds(30)) { await transport.waitForExit() }
    }

    @Test func launchFailureIsReported() async throws {
        let transport = ProcessTransport(executable: URL(fileURLWithPath: "/nonexistent/language-server"))
        let connection = LanguageServerConnection(transport: transport)
        await #expect(throws: (any Error).self) { try await connection.start() }
    }
}
#endif
