import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import SwiftLSPEditor
import Synchronization
import Testing

/// Answers every code action request with one fix and records the
/// diagnostics it was asked about.
private final class FixServer: LanguageServerHandler {
    let requested = Mutex<[[Diagnostic]]>([])

    func handle(_ request: any _RequestType, connection: LanguageClientConnection) async -> LSPResult<any ResponseType> {
        switch request {
        case is InitializeRequest:
            return .success(InitializeResult(capabilities: ServerCapabilities(
                textDocumentSync: .options(TextDocumentSyncOptions(openClose: true, change: .incremental)),
                completionProvider: CompletionOptions(),
                codeActionProvider: .bool(true)
            )))
        case let action as CodeActionRequest:
            requested.withLock { $0.append(action.context.diagnostics) }
            let edit = WorkspaceEdit(changes: [action.textDocument.uri: [TextEdit(range: action.range, newText: "fixed")]])
            return .success(CodeActionRequestResponse.codeActions([CodeAction(title: "Fix", kind: .quickFix, edit: edit)]))
        default:
            return .failure(.methodNotFound(type(of: request).method))
        }
    }

    func handle(_ notification: any NotificationType, connection: LanguageClientConnection) async {}
}

/// Tests which diagnostics quick fixes are asked for, with a server in the
/// same process.
@Suite("Quick fixes for delivered diagnostics")
@MainActor
struct EditorFixesTests {
    private let uri = DocumentURI(URL(fileURLWithPath: "/tmp/Fixes.swift"))
    private let source = "let a = b\n"
    private let store = DiagnosticsStore()
    private let server = FixServer()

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
            connection: connection, capabilities: result.capabilities, diagnostics: store
        )
        try await model.start()
        return model
    }

    /// Publishes a diagnostic on `b`; `code` tells publications apart that
    /// look the same in the editor.
    private func publish(version: Int?, code: String) async {
        await store.update(PublishDiagnosticsNotification(uri: uri, version: version, diagnostics: [
            Diagnostic(
                range: Position(line: 0, utf16index: 8)..<Position(line: 0, utf16index: 9),
                severity: .error, code: .string(code), source: "test", message: "unknown name"
            ),
        ]))
    }

    private var requestedCodes: [[DiagnosticCode?]] {
        server.requested.withLock { $0.map { $0.map(\.code) } }
    }

    @Test func rejectedDiagnosticsAreNotUsed() async throws {
        let model = try await start()
        await publish(version: 1, code: "delivered")
        try await waitFor("diagnostics") { !model.diagnostics.isEmpty }
        let shown = model.diagnostics

        // Diagnostics for another version are not delivered, though the
        // store has them now.
        await publish(version: 0, code: "rejected")
        let fixes = await model.fixes(for: shown, in: source)
        #expect(fixes.map(\.title) == ["Fix"])
        #expect(requestedCodes == [[.string("delivered")]])
        try await model.stop()
    }

    @Test func diagnosticsNeverDeliveredHaveNoFixes() async throws {
        let model = try await start()
        await publish(version: 0, code: "rejected")
        let diagnostic = CodeDiagnostic(range: NSRange(location: 8, length: 1), severity: .error, message: "unknown name")
        #expect(await model.fixes(for: [diagnostic], in: source).isEmpty)
        #expect(requestedCodes.isEmpty)
        #expect(model.diagnostics.isEmpty)
        try await model.stop()
    }

    @Test(arguments: [true, false])
    func diagnosticsOfAnOlderTextHaveNoFixes(versioned: Bool) async throws {
        let model = try await start()
        await publish(version: versioned ? 1 : nil, code: "first")
        try await waitFor("diagnostics") { !model.diagnostics.isEmpty }
        let shown = model.diagnostics

        let edited = source + "\n"
        model.edit(editedRange: NSRange(location: source.utf16.count, length: 1), changeInLength: 1, text: edited)
        // Completions wait until the edit is recorded.
        _ = await model.completions(text: edited, insertionPoint: 0, trigger: .invoked)
        #expect(await model.fixes(for: shown, in: edited).isEmpty)
        #expect(requestedCodes.isEmpty)

        // The server's diagnostics for the new text have fixes again.
        await publish(version: versioned ? 2 : nil, code: "second")
        for _ in 0..<100 where requestedCodes.isEmpty {
            _ = await model.fixes(for: shown, in: edited)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(requestedCodes.first == [.string("second")])
        try await model.stop()
    }
}
