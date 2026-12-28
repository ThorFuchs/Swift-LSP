import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import SwiftLSPEditor
import Testing

/// Tests the client and the SwiftUI model against sourcekit-lsp on any
/// platform with a toolchain, without a text view.
@Suite("Editor document client", .enabled(if: EditorServer.executable != nil, "sourcekit-lsp not found"))
@MainActor
struct EditorDocumentClientTests {
    @Test func modelDeliversHighlightsAndDiagnosticsForItsText() async throws {
        let server = try await EditorServer.start()
        defer { server.cleanUp() }
        let source = "struct Counter {\n    var value = 0\n}\nlet counter = Counter()\n"
        let file = try server.write("Counter.swift", source)
        let model = EditorLanguageModel(
            uri: DocumentURI(file), language: .swift, text: source,
            connection: server.connection, capabilities: server.capabilities, diagnostics: server.diagnostics
        )
        model.client.tokenDelay = .milliseconds(50)
        try await model.start()

        let reference = (source as NSString).range(of: "Counter()").location
        try await waitFor("semantic tokens") { model.semanticHighlights.contains { $0.range.location == reference } }
        #expect(model.client.providesOutline)
        try await waitFor("outline") { model.outline.contains { $0.name == "Counter" } }
        let counter = try #require(model.outline.first { $0.name == "Counter" })
        #expect(counter.children.map(\.name) == ["value"])
        #expect((source as NSString).substring(with: counter.selectionRange) == "Counter")

        // An edit reported like CodeEditor's onCodeEdit does.
        let insertion = "let broken = missingName\n"
        let edited = source + insertion
        model.edit(
            editedRange: NSRange(location: (source as NSString).length, length: insertion.utf16.count),
            changeInLength: insertion.utf16.count,
            text: edited
        )
        try await waitFor("diagnostics") {
            model.diagnostics.contains { (edited as NSString).substring(with: $0.range) == "missingName" }
        }
        try await model.stop()
        try await server.stop()
    }

    @Test func clientDropsResultsForAnotherText() async throws {
        let server = try await EditorServer.start()
        defer { server.cleanUp() }
        let source = "let a = 1\nlet b = a\n"
        let file = try server.write("Stale.swift", source)
        let client = EditorDocumentClient(
            uri: DocumentURI(file), language: .swift,
            connection: server.connection, capabilities: server.capabilities, diagnostics: server.diagnostics
        )
        // The editor already shows different text: nothing may be delivered.
        client.currentText = { "something else" }
        var delivered = 0
        client.onSemanticHighlights = { _ in delivered += 1 }
        client.onDiagnostics = { _ in delivered += 1 }
        client.onOutline = { _ in delivered += 1 }
        client.tokenDelay = .milliseconds(10)
        try await client.open(text: source)
        client.refreshSemanticTokens()
        client.refreshOutline()
        try await Task.sleep(for: .seconds(2))
        #expect(delivered == 0)
        try await client.close()
        try await server.stop()
    }

    @Test func clientAnswersCompletionHoverAndDefinition() async throws {
        let server = try await EditorServer.start()
        defer { server.cleanUp() }
        let source = "struct Counter {\n    /// How many.\n    var value = 0\n}\nlet counter = Counter()\n"
        let file = try server.write("Features.swift", source)
        let model = EditorLanguageModel(
            uri: DocumentURI(file), language: .swift, text: source,
            connection: server.connection, capabilities: server.capabilities, diagnostics: server.diagnostics
        )
        try await model.start()
        #expect(model.client.providesCompletions)
        #expect(model.client.completionTriggerCharacters.contains("."))
        #expect(model.client.providesHover)
        #expect(model.client.providesDefinitions)

        // Type "counter.va" at the end, reported like onCodeEdit does.
        let typed = "counter.va"
        let edited = source + typed
        model.edit(
            editedRange: NSRange(location: (source as NSString).length, length: typed.utf16.count),
            changeInLength: typed.utf16.count,
            text: edited
        )
        let end = (edited as NSString).length
        // While a busy server is still reading the document, it may answer with an incomplete list of
        // names that don't match what was typed. An editor asks again then, and so does this test.
        var found: CodeCompletion?
        for _ in 0..<20 where found == nil {
            let completions = await model.completions(text: edited, insertionPoint: end, trigger: .invoked)
            found = completions.first { $0.label.hasPrefix("value") }
            if found == nil { try await Task.sleep(for: .milliseconds(250)) }
        }
        let value = try #require(found)
        #expect(value.range == NSRange(location: end - 2, length: 2))
        #expect(value.kind == .property)

        // A text the server doesn't have gets nothing.
        #expect(await model.completions(text: "other", insertionPoint: 0, trigger: .invoked).isEmpty)

        let reference = (edited as NSString).range(of: "Counter()").location + 2
        let hover = try #require(await model.hover(text: edited, offset: reference))
        #expect(hover.markdown.contains("Counter"))

        let definitions = await model.definitions(text: edited, offset: reference)
        let definition = try #require(definitions.first)
        #expect(definition.isIn(DocumentURI(file)))
        #expect((edited as NSString).substring(with: definition.range(in: edited)) == "Counter")

        try await model.stop()
        #expect(await model.hover(text: edited, offset: reference) == nil)
        try await server.stop()
    }
}

/// Polls until `condition` holds, letting main-actor tasks run.
@MainActor
func waitFor(_ what: String, timeout: Duration = .seconds(60), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting for \(what)")
            return
        }
        try await Task.sleep(for: .milliseconds(100))
    }
}

/// A sourcekit-lsp process in a temporary workspace.
@MainActor
final class EditorServer {
    nonisolated static let executable: URL? = {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent("sourcekit-lsp")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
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
        if xcrun.terminationStatus == 0, FileManager.default.isExecutableFile(atPath: found) {
            return URL(fileURLWithPath: found)
        }
        #endif
        return nil
    }()

    let root: URL
    /// What to remove afterwards: ``root``, or the folder around the link.
    private let folder: URL
    let transport: ProcessTransport
    let connection: LanguageServerConnection
    let diagnostics: DiagnosticsStore
    let capabilities: ServerCapabilities

    private init(root: URL, folder: URL, transport: ProcessTransport, connection: LanguageServerConnection, diagnostics: DiagnosticsStore, capabilities: ServerCapabilities) {
        self.root = root
        self.folder = folder
        self.transport = transport
        self.connection = connection
        self.diagnostics = diagnostics
        self.capabilities = capabilities
    }

    /// Starts a server in a new workspace, which `prepare` can fill first.
    /// With `throughLink`, ``root`` is a symbolic link to the workspace, as
    /// macOS's temporary folder always goes through one.
    static func start(throughLink: Bool = false, preparing prepare: (URL) throws -> Void = { _ in }) async throws -> EditorServer {
        let executable = try #require(executable)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-lsp-editor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var root = folder
        if throughLink {
            let link = folder.appendingPathComponent("link", isDirectory: true)
            let workspace = folder.appendingPathComponent("workspace", isDirectory: true)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: workspace)
            root = link
        }
        try prepare(root)
        let transport = ProcessTransport(executable: executable)
        let connection = LanguageServerConnection(transport: transport)
        try await connection.start()
        let diagnostics = DiagnosticsStore()
        await diagnostics.observe(connection)
        let result = try await connection.initialize(InitializeRequest(
            processId: Int(ProcessInfo.processInfo.processIdentifier),
            clientInfo: .init(name: "SwiftLSPEditorTests"),
            rootURI: DocumentURI(root),
            capabilities: .swiftLSP,
            workspaceFolders: [WorkspaceFolder(uri: DocumentURI(root))]
        ))
        return EditorServer(root: root, folder: folder, transport: transport, connection: connection, diagnostics: diagnostics, capabilities: result.capabilities)
    }

    func write(_ name: String, _ text: String) throws -> URL {
        let file = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        return file
    }

    func stop() async throws {
        try await connection.shutdown()
        _ = await transport.waitForExit()
    }

    nonisolated func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }
}
