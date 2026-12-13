// SPDX-License-Identifier: Apache-2.0
import Foundation
public import LanguageServerProtocol
public import SwiftHighlight
public import SwiftLSP

/// Translates language server results into Swift-Highlight's editor
/// overlays.
public enum EditorTranslation {
    /// The theme scope for a semantic token, or `nil` to keep the syntax
    /// color.
    ///
    /// Types map to `title.class` or `type`, functions and methods to
    /// `title.function`, parameters to `params`, properties to `property`,
    /// enum members and read-only variables to `variable.constant`, and
    /// macros and decorators to `meta`. Functions and types from the
    /// standard library (`defaultLibrary`) map to `built_in`. Plain
    /// variables keep the syntax color, which themes rarely style.
    public static func scope(forTokenType type: String, modifiers: Set<String>) -> String? {
        let library = modifiers.contains("defaultLibrary")
        switch type {
        case "namespace", "class", "enum", "interface", "struct":
            return library ? "built_in" : "title.class"
        case "type", "typeParameter":
            return library ? "built_in" : "type"
        case "function", "method":
            return library ? "built_in" : "title.function"
        case "parameter":
            return "params"
        case "property":
            return "property"
        case "enumMember":
            return "variable.constant"
        case "variable":
            return modifiers.contains("readonly") || modifiers.contains("static") ? "variable.constant" : nil
        case "macro", "decorator":
            return "meta"
        case "keyword", "modifier":
            return "keyword"
        case "comment":
            return "comment"
        case "string":
            return "string"
        case "number":
            return "number"
        case "regexp":
            return "regexp"
        case "operator":
            return "operator"
        default:
            return nil
        }
    }

    /// Semantic highlights for tokens, skipping tokens without a scope.
    public static func semanticHighlights(
        _ tokens: [SemanticToken],
        scope: (_ type: String, _ modifiers: Set<String>) -> String? = scope(forTokenType:modifiers:)
    ) -> [SemanticHighlight] {
        tokens.compactMap { token in
            scope(token.type, token.modifiers).map { SemanticHighlight(range: token.range, scope: $0) }
        }
    }

    /// The editor severity of an LSP severity; a missing one is an error,
    /// as the protocol suggests clients assume.
    public static func severity(_ severity: DiagnosticSeverity?) -> CodeDiagnostic.Severity {
        switch severity {
        case .warning: .warning
        case .information: .information
        case .hint: .hint
        case .error, nil: .error
        }
    }

    /// Editor diagnostics for LSP diagnostics of `text`.
    public static func codeDiagnostics(_ diagnostics: [Diagnostic], in text: String) -> [CodeDiagnostic] {
        let lines = TextLineIndex(text)
        return diagnostics.map { diagnostic in
            CodeDiagnostic(
                range: diagnostic.range(in: lines),
                severity: severity(diagnostic.severity),
                message: diagnostic.message,
                source: diagnostic.source
            )
        }
    }
}
