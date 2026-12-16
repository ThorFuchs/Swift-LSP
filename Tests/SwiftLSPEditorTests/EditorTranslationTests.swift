import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import SwiftLSPEditor
import Testing

@Suite("Editor translation")
struct EditorTranslationTests {
    @Test(arguments: [
        ("struct", [String](), "title.class"),
        ("class", ["defaultLibrary"], "built_in"),
        ("function", [], "title.function"),
        ("method", ["defaultLibrary"], "built_in"),
        ("parameter", [], "params"),
        ("property", ["declaration"], "property"),
        ("enumMember", [], "variable.constant"),
        ("variable", ["readonly"], "variable.constant"),
        ("macro", [], "meta"),
        ("typeParameter", [], "type"),
    ])
    func mapsTokenTypesToScopes(_ type: String, _ modifiers: [String], _ scope: String) {
        #expect(EditorTranslation.scope(forTokenType: type, modifiers: Set(modifiers)) == scope)
    }

    @Test func plainVariablesAndUnknownTypesKeepSyntaxColors() {
        #expect(EditorTranslation.scope(forTokenType: "variable", modifiers: []) == nil)
        #expect(EditorTranslation.scope(forTokenType: "somethingNew", modifiers: []) == nil)
    }

    @Test func tokensBecomeHighlights() {
        let tokens = [
            SemanticToken(range: NSRange(location: 0, length: 3), type: "struct"),
            SemanticToken(range: NSRange(location: 4, length: 1), type: "variable"),
            SemanticToken(range: NSRange(location: 6, length: 2), type: "function"),
        ]
        #expect(EditorTranslation.semanticHighlights(tokens) == [
            SemanticHighlight(range: NSRange(location: 0, length: 3), scope: "title.class"),
            SemanticHighlight(range: NSRange(location: 6, length: 2), scope: "title.function"),
        ])
        // A custom mapping replaces the default.
        let custom = EditorTranslation.semanticHighlights(tokens) { type, _ in type == "variable" ? "variable" : nil }
        #expect(custom.map(\.range.location) == [4])
    }

    @Test func diagnosticsUseUTF16RangesAndSeverities() {
        let text = "let 👋 = x\nlet y = missing\n"
        let diagnostics = [
            Diagnostic(
                range: Position(line: 1, utf16index: 8)..<Position(line: 1, utf16index: 15),
                severity: .error,
                source: "swiftc",
                message: "Cannot find 'missing' in scope"
            ),
            Diagnostic(range: Position(line: 0, utf16index: 9)..<Position(line: 0, utf16index: 10), severity: nil, source: nil, message: "x"),
            Diagnostic(range: Position(line: 0, utf16index: 0)..<Position(line: 0, utf16index: 3), severity: .hint, source: nil, message: "h"),
        ]
        let converted = EditorTranslation.codeDiagnostics(diagnostics, in: text)
        #expect((text as NSString).substring(with: converted[0].range) == "missing")
        #expect(converted[0].severity == .error)
        #expect(converted[0].source == "swiftc")
        #expect((text as NSString).substring(with: converted[1].range) == "x")
        #expect(converted[1].severity == .error) // missing severity
        #expect(converted[2].severity == .hint)
        #expect(EditorTranslation.severity(.warning) == .warning)
        #expect(EditorTranslation.severity(.information) == .information)
    }

    @Test func codeActionsBecomeFixesForTheirDocument() {
        let uri = DocumentURI(URL(fileURLWithPath: "/project/main.typ"))
        let other = DocumentURI(URL(fileURLWithPath: "/project/other.typ"))
        // "é" and the emoji are 1 and 2 UTF-16 units: offsets are UTF-16.
        let text = "é😀 #bxo[Hi]\n#bxo"
        func range(_ line: Int, _ start: Int, _ end: Int) -> Range<Position> {
            Position(line: line, utf16index: start)..<Position(line: line, utf16index: end)
        }
        let response = CodeActionRequestResponse.codeActions([
            CodeAction(title: "Change to `box`", kind: .quickFix, edit: WorkspaceEdit(changes: [uri: [
                TextEdit(range: range(1, 1, 4), newText: "box"),
                TextEdit(range: range(0, 5, 8), newText: "box"),
            ]])),
            CodeAction(title: "Elsewhere", kind: .quickFix, edit: WorkspaceEdit(changes: [other: [TextEdit(range: range(0, 0, 1), newText: "x")]])),
            CodeAction(title: "Run a command", kind: .quickFix, command: Command(title: "Run", command: "run", arguments: nil)),
            CodeAction(title: "Change to `box` (document changes)", kind: .quickFix, edit: WorkspaceEdit(documentChanges: [
                .textDocumentEdit(TextDocumentEdit(textDocument: OptionalVersionedTextDocumentIdentifier(uri, version: nil), edits: [
                    .textEdit(TextEdit(range: range(0, 5, 8), newText: "box")),
                ])),
            ])),
            CodeAction(title: "Out of range", kind: .quickFix, edit: WorkspaceEdit(changes: [uri: [
                TextEdit(range: range(0, 5, 8), newText: "a"), TextEdit(range: range(0, 6, 9), newText: "b"),
            ]])),
        ])
        let fixes = EditorTranslation.codeFixes(response, uri: uri, in: text)
        #expect(fixes.map { $0.title } == ["Change to `box`", "Change to `box` (document changes)"])
        #expect(fixes.map { $0.isPreferred } == [true, false])
        #expect(fixes.first?.applied(to: text) == "é😀 #box[Hi]\n#box")
        #expect(fixes.last?.edits == [CodeFix.Edit(range: NSRange(location: 5, length: 3), text: "box")])
        #expect(EditorTranslation.codeFixes(.commands([]), uri: uri, in: text).isEmpty)
        #expect(EditorTranslation.codeFixes(nil, uri: uri, in: text).isEmpty)
    }

    @Test func clientCapabilitiesOfferQuickFixLiterals() {
        let literal = ClientCapabilities.swiftLSP.textDocument?.codeAction?.codeActionLiteralSupport
        #expect(literal?.codeActionKind.valueSet.contains(.quickFix) == true)
    }
}
