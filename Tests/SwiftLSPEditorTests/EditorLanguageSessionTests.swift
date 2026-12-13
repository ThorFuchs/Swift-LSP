#if os(macOS)
import AppKit
import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftHighlightEditor
import SwiftLSP
import SwiftLSPEditor
import Testing

/// The toolchain's `sourcekit-lsp`, if any.
private let sourceKitLSP: URL? = {
    let xcrun = Process()
    let output = Pipe()
    xcrun.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    xcrun.arguments = ["--find", "sourcekit-lsp"]
    xcrun.standardOutput = output
    xcrun.standardError = FileHandle.nullDevice
    guard (try? xcrun.run()) != nil else { return nil }
    xcrun.waitUntilExit()
    let path = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard xcrun.terminationStatus == 0, FileManager.default.isExecutableFile(atPath: path) else { return nil }
    return URL(fileURLWithPath: path)
}()

@Suite("Editor language session", .enabled(if: sourceKitLSP != nil, "sourcekit-lsp not found"))
@MainActor
struct EditorLanguageSessionTests {
    @Test func showsTokensAndDiagnosticsFromSourceKitLSP() async throws {
        guard #available(macOS 27, *) else { return }
        try await SessionScenario().showsTokensAndDiagnostics(executable: try #require(sourceKitLSP))
    }
}

@available(macOS 27, *)
@MainActor
struct SessionScenario {
    /// Polls until `condition` holds, letting the session's tasks run.
    private func wait(_ what: String, timeout: Duration = .seconds(60), until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for \(what)")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func showsTokensAndDiagnostics(executable: URL) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-lsp-editor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Counter.swift")
        let source = "struct Counter {\n    var value = 0\n}\nlet counter = Counter()\n"
        try Data(source.utf8).write(to: file)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let editor = CodeEditorView(frame: window.contentLayoutRect)
        window.contentView = editor
        let textView = editor.textView
        textView.language = "swift"
        textView.string = source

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
        let session = EditorLanguageSession(
            textView: textView,
            uri: DocumentURI(file),
            language: .swift,
            connection: connection,
            capabilities: result.capabilities,
            diagnostics: diagnostics
        )
        session.tokenDelay = .milliseconds(50)
        try await session.start()

        // The reference to Counter gets the type scope.
        let reference = (source as NSString).range(of: "Counter()")
        try await wait("semantic tokens") {
            textView.semanticHighlights.contains { $0.range == NSRange(location: reference.location, length: 7) }
        }
        #expect(textView.semanticHighlights.first { $0.range.location == reference.location }?.scope == "title.class")

        // Typing an undefined name: the edit reaches the server incrementally
        // and its error appears on the name in the editor.
        let insertion = "let broken = missingName\n"
        textView.insertText(insertion, replacementRange: NSRange(location: (textView.string as NSString).length, length: 0))
        try await wait("diagnostics") {
            textView.diagnostics.contains { (textView.string as NSString).substring(with: $0.range) == "missingName" }
        }
        let error = try #require(textView.diagnostics.first { (textView.string as NSString).substring(with: $0.range) == "missingName" })
        #expect(error.severity == .error)
        // The highlight moved with the edit and was refreshed for the new text.
        #expect(textView.semanticHighlights.contains { $0.range == NSRange(location: reference.location, length: 7) })

        try await session.stop()
        try await connection.shutdown()
        _ = await transport.waitForExit()
        window.close()
    }
}
#endif
