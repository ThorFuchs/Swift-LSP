import Foundation
import LanguageServerProtocol
import SwiftLSP
import Testing

@Suite("Document outline")
struct DocumentOutlineTests {
    private let text = "= Intro\nText\n== Détails\nMore\n= End\n"
    private var lines: TextLineIndex { TextLineIndex(text) }

    private func position(_ line: Int, _ column: Int) -> Position { Position(line: line, utf16index: column) }

    @Test func convertsHierarchicalSymbolsToUTF16Ranges() {
        let details = DocumentSymbol(
            name: "Détails", kind: .string,
            range: position(2, 0)..<position(4, 0), selectionRange: position(2, 3)..<position(2, 10)
        )
        // Out of order on purpose: items come back sorted by position.
        let response = DocumentSymbolResponse.documentSymbols([
            DocumentSymbol(name: "End", kind: .string, range: position(4, 0)..<position(4, 5), selectionRange: position(4, 2)..<position(4, 5)),
            DocumentSymbol(
                name: "Intro", detail: "level 1", kind: .string,
                range: position(0, 0)..<position(4, 0), selectionRange: position(0, 2)..<position(0, 7),
                children: [details]
            ),
        ])
        let items = DocumentOutline.items(from: response, in: lines)
        #expect(items.map(\.name) == ["Intro", "End"])
        #expect(items[0].id == [0])
        #expect(items[0].detail == "level 1")
        #expect(items[0].children.map(\.id) == [[0, 0]])
        let child = items[0].children[0]
        #expect((text as NSString).substring(with: child.selectionRange) == "Détails")
        #expect(items[1].childrenOrNil == nil)
        #expect(DocumentOutline.flattened(items).map { "\($0.depth):\($0.item.name)" } == ["0:Intro", "1:Détails", "0:End"])
    }

    @Test func nestsFlatSymbolInformationByRange() {
        let uri = DocumentURI(URL(fileURLWithPath: "/doc.typ"))
        func info(_ name: String, _ range: Range<Position>) -> SymbolInformation {
            SymbolInformation(name: name, kind: .string, location: Location(uri: uri, range: range))
        }
        let response = DocumentSymbolResponse.symbolInformation([
            info("Détails", position(2, 0)..<position(4, 0)),
            info("End", position(4, 0)..<position(4, 5)),
            info("Intro", position(0, 0)..<position(4, 0)),
        ])
        let items = DocumentOutline.items(from: response, in: lines)
        #expect(items.map(\.name) == ["Intro", "End"])
        #expect(items[0].children.map(\.name) == ["Détails"])
        #expect(items[0].children[0].id == [0, 0])
        #expect(items[1].id == [1])
    }

    @Test func findsTheInnermostItemAtAnOffset() {
        let response = DocumentSymbolResponse.documentSymbols([
            DocumentSymbol(
                name: "Intro", kind: .string,
                range: position(0, 0)..<position(4, 0), selectionRange: position(0, 2)..<position(0, 7),
                children: [DocumentSymbol(
                    name: "Détails", kind: .string,
                    range: position(2, 0)..<position(4, 0), selectionRange: position(2, 3)..<position(2, 10)
                )]
            ),
        ])
        let items = DocumentOutline.items(from: response, in: lines)
        let offset = (text as NSString).range(of: "More").location
        #expect(DocumentOutline.item(containing: offset, in: items)?.name == "Détails")
        #expect(DocumentOutline.item(containing: 1, in: items)?.name == "Intro")
        #expect(DocumentOutline.item(containing: (text as NSString).length, in: items) == nil)
        #expect(DocumentOutline.items(from: nil, in: lines).isEmpty)
    }

    @Test func readsTheServerCapability() {
        #expect(!DocumentOutline.isSupported(by: ServerCapabilities()))
        #expect(DocumentOutline.isSupported(by: ServerCapabilities(documentSymbolProvider: .bool(true))))
        #expect(!DocumentOutline.isSupported(by: ServerCapabilities(documentSymbolProvider: .bool(false))))
        #expect(ClientCapabilities.swiftLSP.textDocument?.documentSymbol?.hierarchicalDocumentSymbolSupport == true)
    }
}
