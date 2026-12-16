import Foundation
import LanguageServerProtocol
import SwiftLSP
import Testing

@Suite("Language features")
struct LanguageFeaturesTests {
    @Test func plainTextHoverIsEscaped() {
        let content = MarkupContent(kind: .plaintext, value: "a*b_c `d` # e")
        #expect(LanguageFeatures.markdown(content) == "a\\*b\\_c \\`d\\` \\# e")
        #expect(LanguageFeatures.markdown(MarkupContent(kind: .markdown, value: "**x**")) == "**x**")
    }

    @Test func locationsAndLinksBecomeDocumentLocations() throws {
        let uri = try DocumentURI(string: "file:///tmp/A.swift")
        let range = Position(line: 1, utf16index: 0)..<Position(line: 3, utf16index: 1)
        let name = Position(line: 1, utf16index: 7)..<Position(line: 1, utf16index: 12)
        let links = DocumentLocation.locations(from: .locationLinks([
            LocationLink(targetUri: uri, targetRange: range, targetSelectionRange: name),
        ]))
        #expect(links == [DocumentLocation(uri: uri, range: range, selectionRange: name)])
        let locations = DocumentLocation.locations(from: .locations([Location(uri: uri, range: name)]))
        #expect(locations.first?.selectionRange == name)
        #expect(DocumentLocation.locations(from: nil).isEmpty)

        let text = "// A\nstruct Thing {\n}\n"
        #expect(links[0].range(in: text) == NSRange(location: 12, length: 5))
        // An empty range at a name covers the name.
        let start = Position(line: 1, utf16index: 7)
        #expect(DocumentLocation(uri: uri, range: start..<start).range(in: text) == NSRange(location: 12, length: 5))
    }

    @Test func capabilitiesSayWhatTheServerOffers() {
        let capabilities = ServerCapabilities(
            hoverProvider: .bool(true),
            completionProvider: CompletionOptions(triggerCharacters: [".", "->", ":"]),
            definitionProvider: .bool(false)
        )
        #expect(LanguageFeatures.providesCompletions(capabilities))
        #expect(LanguageFeatures.completionTriggerCharacters(capabilities) == [".", ":"])
        #expect(LanguageFeatures.providesHover(capabilities))
        #expect(!LanguageFeatures.providesDefinitions(capabilities))
        #expect(!LanguageFeatures.providesReferences(capabilities))
    }

    @Test func swiftLSPCapabilitiesAnnounceTheFeatures() {
        let text = ClientCapabilities.swiftLSP.textDocument
        #expect(text?.completion?.completionItem?.snippetSupport == true)
        #expect(text?.completion?.contextSupport == true)
        #expect(text?.hover?.contentFormat?.first == .markdown)
        #expect(text?.definition?.linkSupport == true)
    }
}
