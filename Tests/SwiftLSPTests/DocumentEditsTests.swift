import Foundation
import LanguageServerProtocol
@testable import SwiftLSP
import Testing

@Suite("Document edits")
struct DocumentEditsTests {
    private let uri = DocumentURI(URL(fileURLWithPath: "/tmp/A.swift"))
    private let other = DocumentURI(URL(fileURLWithPath: "/tmp/B.swift"))

    private func edit(_ line: Int, _ start: Int, _ end: Int, _ text: String) -> TextEdit {
        TextEdit(range: Position(line: line, utf16index: start)..<Position(line: line, utf16index: end), newText: text)
    }

    @Test func editsApplyToTheOriginalText() {
        let text = "let 🎈a = 1\r\nprint(a)\r\n"
        let edits = DocumentEdits(uri: uri, edits: [edit(1, 6, 7, "count"), edit(0, 6, 7, "count")])
        #expect(edits.utf16Edits(in: text)?.map(\.range.location) == [6, 19])
        #expect(edits.applied(to: text) == "let 🎈count = 1\r\nprint(count)\r\n")
    }

    @Test func insertionsAtOnePlaceKeepTheirOrder() {
        let edits = DocumentEdits(uri: uri, edits: [edit(0, 1, 2, "X"), edit(0, 1, 1, "1"), edit(0, 1, 1, "2")])
        #expect(edits.applied(to: "abc") == "a12Xc")
    }

    @Test func overlappingEditsAreRefused() {
        let edits = DocumentEdits(uri: uri, edits: [edit(0, 0, 2, "x"), edit(0, 1, 3, "y")])
        #expect(edits.utf16Edits(in: "abc") == nil)
        #expect(edits.applied(to: "abc") == nil)
    }

    @Test func positionsPastTheEndReplaceTheWholeText() {
        let whole = TextEdit(range: Position(line: 0, utf16index: 0)..<Position(line: 99, utf16index: 0), newText: "new\n")
        #expect(DocumentEdits(uri: uri, edits: [whole]).applied(to: "old\ntext") == "new\n")
    }

    @Test func changesAreGroupedByDocument() throws {
        let edits = [edit(0, 0, 1, "x")]
        let documents = try DocumentEdits.documents(of: WorkspaceEdit(changes: [other: edits, uri: edits]))
        #expect(documents == [DocumentEdits(uri: uri, edits: edits), DocumentEdits(uri: other, edits: edits)])
        #expect(try DocumentEdits.documents(of: WorkspaceEdit(changes: [uri: []])).isEmpty)
    }

    @Test func documentChangesWinOverChanges() throws {
        let versioned = OptionalVersionedTextDocumentIdentifier(uri, version: 3)
        let edits = [edit(0, 0, 1, "x"), edit(0, 2, 3, "y")]
        let documents = try DocumentEdits.documents(of: WorkspaceEdit(
            changes: [other: edits],
            documentChanges: [
                .textDocumentEdit(TextDocumentEdit(textDocument: versioned, edits: [.textEdit(edits[0])])),
                .textDocumentEdit(TextDocumentEdit(textDocument: versioned, edits: [
                    .annotatedTextEdit(AnnotatedTextEdit(range: edits[1].range, newText: "y", annotationId: "a")),
                ])),
            ]
        ))
        #expect(documents == [DocumentEdits(uri: uri, version: 3, edits: edits)])
    }

    @Test func aFileNamedByTwoPathsIsOneDocument() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DocumentEdits-\(UUID().uuidString)")
        let real = folder.appendingPathComponent("real"), link = folder.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        func document(_ folder: URL, _ name: String, _ edits: [TextEdit]) throws -> DocumentEdits {
            let file = folder.appendingPathComponent(name)
            try Data().write(to: file)
            return DocumentEdits(uri: DocumentURI(file), edits: edits)
        }
        let first = edit(0, 0, 1, "x"), second = edit(1, 0, 1, "x")
        let stale = try document(real, "A.swift", [second])
        let opened = try document(link, "A.swift", [first])
        let other = try document(link, "B.swift", [first])
        let same = try document(real, "B.swift", [first, second])

        // The opened document's own entry wins, in either order.
        #expect(DocumentEdits.uniqued([stale, opened], opened: opened.uri) == [opened])
        #expect(DocumentEdits.uniqued([opened, stale], opened: opened.uri) == [opened])
        // Other files keep each edit once.
        #expect(DocumentEdits.uniqued([opened, other, same], opened: opened.uri)
            == [opened, DocumentEdits(uri: other.uri, edits: [first, second])])
        // An untitled document isn't a file.
        let untitled = DocumentEdits(uri: try DocumentURI(string: "untitled:A"), edits: [first])
        #expect(DocumentEdits.uniqued([untitled, opened], opened: opened.uri) == [untitled, opened])
    }

    @Test func fileOperationsAreRefused() {
        let edit = WorkspaceEdit(documentChanges: [.renameFile(RenameFile(oldUri: uri, newUri: other))])
        #expect(throws: WorkspaceEditError.fileOperations) { try DocumentEdits.documents(of: edit) }
    }

    @Test func capabilitiesSayWhetherTextCanBeChanged() {
        let all = ServerCapabilities(
            documentFormattingProvider: .bool(true),
            documentRangeFormattingProvider: .value(DocumentRangeFormattingOptions()),
            renameProvider: .value(RenameOptions(prepareProvider: true))
        )
        #expect(LanguageFeatures.providesRename(all) && LanguageFeatures.preparesRename(all))
        #expect(LanguageFeatures.providesFormatting(all) && LanguageFeatures.providesRangeFormatting(all))
        let simple = ServerCapabilities(renameProvider: .bool(true))
        #expect(LanguageFeatures.providesRename(simple) && !LanguageFeatures.preparesRename(simple))
        #expect(!LanguageFeatures.providesFormatting(simple) && !LanguageFeatures.providesRangeFormatting(simple))
        #expect(!LanguageFeatures.providesRename(ServerCapabilities()))
    }
}
