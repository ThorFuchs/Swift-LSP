import Foundation
import LanguageServerProtocol
import SwiftLSP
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
