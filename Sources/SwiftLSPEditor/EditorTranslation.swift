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

    // MARK: Fixes

    /// Editor fixes for a `textDocument/codeAction` response about `uri`,
    /// whose text is `text`.
    ///
    /// Only code actions whose edit changes nothing but this document
    /// become fixes; commands, file operations and edits to other documents
    /// are skipped, since the editor can't apply them as one change. LSP
    /// has no `isPreferred` in this model, so the first fix is the preferred
    /// one, as servers list the fix most likely meant first.
    public static func codeFixes(_ response: CodeActionRequestResponse?, uri: DocumentURI, in text: String) -> [CodeFix] {
        guard case .codeActions(let actions)? = response else { return [] }
        let lines = TextLineIndex(text)
        var fixes: [CodeFix] = []
        for action in actions {
            guard action.command == nil, let edit = action.edit, let edits = textEdits(edit, for: uri), !edits.isEmpty else { continue }
            let fix = CodeFix(
                title: action.title,
                isPreferred: fixes.isEmpty,
                edits: edits.map { CodeFix.Edit(range: lines.range(of: $0.range), text: $0.newText) }
            )
            if fix.isValid(forLength: lines.utf16Length) { fixes.append(fix) }
        }
        return fixes
    }

    /// A document's edits as one editor change, for
    /// `CodeTextView.applyFix(_:)`, which makes it one undoable step named
    /// `title`. `nil` when there are no edits or they don't fit `text`.
    public static func codeFix(_ document: DocumentEdits, title: String, in text: String) -> CodeFix? {
        guard let edits = document.utf16Edits(in: text), !edits.isEmpty else { return nil }
        return CodeFix(title: title, isPreferred: true, edits: edits.map { CodeFix.Edit(range: $0.range, text: $0.newText) })
    }

    /// The text edits of a workspace edit, if all of them are to `uri`.
    private static func textEdits(_ edit: WorkspaceEdit, for uri: DocumentURI) -> [TextEdit]? {
        var edits: [TextEdit] = []
        if let changes = edit.changes {
            for (target, list) in changes {
                guard target == uri else { return nil }
                edits += list
            }
        }
        for change in edit.documentChanges ?? [] {
            guard case .textDocumentEdit(let document) = change, document.textDocument.uri == uri else { return nil }
            for item in document.edits {
                switch item {
                case .textEdit(let edit): edits.append(edit)
                case .annotatedTextEdit(let edit): edits.append(TextEdit(range: edit.range, newText: edit.newText))
                }
            }
        }
        return edits
    }

    // MARK: Completion

    /// The editor kind of an LSP completion kind, or `nil` for kinds the
    /// editor has no symbol for, such as units.
    public static func kind(_ kind: CompletionItemKind) -> CodeCompletion.Kind? {
        switch kind {
        case .text: .text
        case .method: .method
        case .function, .constructor: .function
        case .field, .property: .property
        case .variable: .variable
        case .class, .interface, .enum, .struct, .typeParameter: .type
        case .module, .folder: .module
        case .value, .enumMember, .constant: .constant
        case .keyword: .keyword
        case .snippet: .snippet
        case .color: .color
        case .file: .file
        case .reference: .reference
        case .operator, .event: .symbol
        default: nil
        }
    }

    /// The editor trigger as an LSP completion context.
    public static func completionContext(_ trigger: CodeCompletionTrigger) -> CompletionContext {
        switch trigger {
        case .invoked: CompletionContext(triggerKind: .invoked)
        case .typing: CompletionContext(triggerKind: .invoked)
        case .character(let character): CompletionContext(triggerKind: .triggerCharacter, triggerCharacter: String(character))
        }
    }

    /// Editor completions for a `textDocument/completion` response at a
    /// UTF-16 insertion point of `text`, in the server's order (`sortText`,
    /// then the order it sent).
    ///
    /// Each candidate replaces its text edit's range, or else the list's
    /// default edit range, or else the word before the insertion point; a
    /// range that doesn't end at the insertion point is cut or stretched to
    /// end there, as the editor extends it while typing. Deprecated items
    /// come last. Additional text edits and commands are not applied.
    public static func completions(_ list: CompletionList, in text: String, insertionPoint: Int) -> [CodeCompletion] {
        let lines = TextLineIndex(text)
        let insertionPoint = min(max(0, insertionPoint), lines.utf16Length)
        let wordStart = wordStart(before: insertionPoint, in: text)
        var defaultRange: NSRange?
        if case .range(let range)? = list.itemDefaults?.editRange { defaultRange = lines.range(of: range) }

        let ordered = list.items.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if (x.deprecated ?? false) != (y.deprecated ?? false) { return y.deprecated ?? false }
            let (p, q) = (x.sortText ?? x.label, y.sortText ?? y.label)
            return p == q ? a.offset < b.offset : p < q
        }
        return ordered.map { _, item in
            var range: NSRange
            var insertText = item.insertText ?? item.textEditText ?? item.label
            switch item.textEdit {
            case .textEdit(let edit)?:
                range = lines.range(of: edit.range)
                insertText = edit.newText
            case .insertReplaceEdit(let edit)?:
                range = lines.range(of: edit.insert)
                insertText = edit.newText
            case nil:
                range = defaultRange ?? NSRange(location: wordStart, length: insertionPoint - wordStart)
            }
            if range.location > insertionPoint { range = NSRange(location: insertionPoint, length: 0) }
            range.length = insertionPoint - range.location
            let format = item.insertTextFormat ?? list.itemDefaults?.insertTextFormat
            var detail = item.detail ?? item.labelDetails?.description
            if detail?.isEmpty == true { detail = nil }
            return CodeCompletion(
                label: item.label,
                detail: detail,
                kind: kind(item.kind),
                range: range,
                insertText: insertText,
                isSnippet: format == .snippet,
                filterText: item.filterText
            )
        }
    }

    /// The start of the identifier that ends at `offset`.
    static func wordStart(before offset: Int, in text: String) -> Int {
        let units = Array(text.utf16.prefix(offset))
        var start = units.count
        while start > 0, let scalar = Unicode.Scalar(units[start - 1]),
              scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "_" {
            start -= 1
        }
        return start
    }

    // MARK: Hover

    /// Editor hover information for a `textDocument/hover` response about
    /// `text`.
    public static func hover(_ response: HoverResponse, in text: String) -> CodeHover? {
        let markdown = LanguageFeatures.markdown(response.contents).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !markdown.isEmpty else { return nil }
        return CodeHover(markdown: markdown, range: response.range.map { TextLineIndex(text).range(of: $0) })
    }
}
