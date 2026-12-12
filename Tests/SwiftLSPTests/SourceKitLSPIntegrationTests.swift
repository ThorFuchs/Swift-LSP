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

    @Test func launchFailureIsReported() async throws {
        let transport = ProcessTransport(executable: URL(fileURLWithPath: "/nonexistent/language-server"))
        let connection = LanguageServerConnection(transport: transport)
        await #expect(throws: (any Error).self) { try await connection.start() }
    }
}
#endif
