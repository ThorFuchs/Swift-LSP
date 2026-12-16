import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import SwiftLSPEditor
import Testing

@Suite("Completion and hover translation")
struct EditorFeatureTranslationTests {
    private func position(_ line: Int, _ character: Int) -> Position {
        Position(line: line, utf16index: character)
    }

    @Test func textEditsBecomeRangesEndingAtTheInsertionPoint() {
        // "let x = val" with the insertion point after "val" on line 1.
        let text = "import Foo\nlet x = val"
        let point = (text as NSString).length
        let item = CompletionItem(
            label: "value",
            kind: .variable,
            detail: "Int",
            textEdit: .textEdit(TextEdit(range: position(1, 8)..<position(1, 11), newText: "value"))
        )
        let completions = EditorTranslation.completions(
            CompletionList(isIncomplete: false, items: [item]), in: text, insertionPoint: point
        )
        #expect(completions == [CodeCompletion(
            label: "value", detail: "Int", kind: .variable,
            range: NSRange(location: point - 3, length: 3), insertText: "value"
        )])
    }

    @Test func itemsWithoutEditsReplaceTheWordBeforeTheInsertionPoint() {
        let text = "foo.ba"
        let items = [
            CompletionItem(label: "bar()", kind: .method, insertText: "bar(${1:x})", insertTextFormat: .snippet),
        ]
        let completion = EditorTranslation.completions(
            CompletionList(isIncomplete: true, items: items), in: text, insertionPoint: 6
        ).first
        #expect(completion?.range == NSRange(location: 4, length: 2))
        #expect(completion?.insertText == "bar(${1:x})")
        #expect(completion?.isSnippet == true)
        #expect(completion?.kind == .method)
    }

    @Test func listDefaultsGiveTheRangeAndFormat() {
        let text = "let a = pri"
        let list = CompletionList(
            isIncomplete: false,
            itemDefaults: .init(editRange: .range(position(0, 8)..<position(0, 11)), insertTextFormat: .snippet),
            items: [CompletionItem(label: "print", kind: .function, insertText: "print($0)")]
        )
        let completion = EditorTranslation.completions(list, in: text, insertionPoint: 11).first
        #expect(completion?.range == NSRange(location: 8, length: 3))
        #expect(completion?.isSnippet == true)
        #expect(completion?.kind == .function)
    }

    @Test func serverOrderWinsAndDeprecatedItemsComeLast() {
        let items = [
            CompletionItem(label: "c", kind: .text, sortText: "2"),
            CompletionItem(label: "a", kind: .text, deprecated: true, sortText: "0"),
            CompletionItem(label: "b", kind: .text, sortText: "1"),
            CompletionItem(label: "d", kind: .text, sortText: "1"),
        ]
        let labels = EditorTranslation.completions(
            CompletionList(isIncomplete: false, items: items), in: "", insertionPoint: 0
        ).map(\.label)
        #expect(labels == ["b", "d", "c", "a"])
    }

    @Test(arguments: [
        (CompletionItemKind.constructor, CodeCompletion.Kind.function),
        (.field, .property),
        (.struct, .type),
        (.enumMember, .constant),
        (.keyword, .keyword),
        (.folder, .module),
    ])
    func mapsKinds(_ kind: CompletionItemKind, _ expected: CodeCompletion.Kind) {
        #expect(EditorTranslation.kind(kind) == expected)
    }

    @Test func triggersBecomeContexts() {
        #expect(EditorTranslation.completionContext(.character(".")) == CompletionContext(triggerKind: .triggerCharacter, triggerCharacter: "."))
        #expect(EditorTranslation.completionContext(.invoked).triggerKind == .invoked)
    }

    @Test func hoverJoinsMarkedStringsAndConvertsItsRange() {
        let text = "let a = 1\nlet b = a\n"
        let response = HoverResponse(
            contents: .markedStrings([.codeBlock(language: "swift", value: "let a: Int"), .markdown(value: "A number.")]),
            range: position(1, 8)..<position(1, 9)
        )
        let hover = EditorTranslation.hover(response, in: text)
        #expect(hover?.markdown == "```swift\nlet a: Int\n```\n\nA number.")
        #expect(hover?.range == NSRange(location: 18, length: 1))
    }

    @Test func emptyHoverIsNil() {
        let response = HoverResponse(contents: .markupContent(MarkupContent(kind: .markdown, value: "  \n")), range: nil)
        #expect(EditorTranslation.hover(response, in: "") == nil)
    }
}
