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
}
