public import Foundation
public import LanguageServerProtocol

/// An entry of a document's outline, such as a heading, a type or a
/// function, with UTF-16 ranges in the document's text.
///
/// Outlines come from `textDocument/documentSymbol`; ``DocumentOutline``
/// requests and converts them.
public struct OutlineItem: Sendable, Hashable, Identifiable {
    /// The item's position in the tree, such as `[0, 2]` for the third child
    /// of the first item. Stable while the outline keeps its shape, which
    /// makes it a good identity for lists.
    public var id: [Int]
    /// The name, such as a heading's text.
    public var name: String
    /// More detail, such as a signature, or `nil`.
    public var detail: String?
    /// What the item is.
    public var kind: SymbolKind
    /// The UTF-16 range of the whole item, such as a function and its body.
    public var range: NSRange
    /// The UTF-16 range to select when the item is chosen, such as its name.
    public var selectionRange: NSRange
    /// The items inside this one.
    public var children: [OutlineItem]

    /// Creates an item.
    public init(
        id: [Int], name: String, detail: String? = nil, kind: SymbolKind,
        range: NSRange, selectionRange: NSRange, children: [OutlineItem] = []
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.kind = kind
        self.range = range
        self.selectionRange = selectionRange
        self.children = children
    }

    /// The children, or `nil` for a leaf, as SwiftUI's `OutlineGroup` and
    /// `List(_:children:)` expect them.
    public var childrenOrNil: [OutlineItem]? { children.isEmpty ? nil : children }
}

/// Requests and converts a document's outline (`textDocument/documentSymbol`).
///
/// Servers answer either with a tree of `DocumentSymbol`s or with a flat list
/// of `SymbolInformation`s; both become a tree of ``OutlineItem``s with
/// UTF-16 ranges. Flat lists are nested by range: an item whose range lies
/// inside another's becomes its child.
public enum DocumentOutline {
    /// Whether a server answers `textDocument/documentSymbol`.
    public static func isSupported(by capabilities: ServerCapabilities) -> Bool {
        switch capabilities.documentSymbolProvider {
        case .bool(let supported)?: supported
        case .value?: true
        case nil: false
        }
    }

    /// Flushes pending edits and requests a document's outline.
    ///
    /// - Returns: The outline and the text it describes, or `nil` if the
    ///   document isn't open.
    public static func request(
        _ uri: DocumentURI,
        connection: LanguageServerConnection,
        synchronizer: DocumentSynchronizer
    ) async throws -> (items: [OutlineItem], snapshot: DocumentSynchronizer.Snapshot)? {
        guard let snapshot = try await synchronizer.flush(uri) else { return nil }
        let response = try await connection.send(DocumentSymbolRequest(textDocument: TextDocumentIdentifier(uri)))
        return (items(from: response, in: TextLineIndex(snapshot.text)), snapshot)
    }

    /// Converts a `textDocument/documentSymbol` response for a text.
    public static func items(from response: DocumentSymbolResponse?, in lines: TextLineIndex) -> [OutlineItem] {
        switch response {
        case .documentSymbols(let symbols)?:
            return convert(symbols, lines: lines, parent: [])
        case .symbolInformation(let symbols)?:
            return nest(symbols.map { symbol in
                let range = lines.range(of: symbol.location.range)
                return OutlineItem(
                    id: [], name: symbol.name, detail: symbol.containerName, kind: symbol.kind,
                    range: range, selectionRange: range
                )
            })
        case nil:
            return []
        }
    }

    /// Every item of a tree in document order, with its depth (0 for the
    /// top level), for flat lists.
    public static func flattened(_ items: [OutlineItem]) -> [(item: OutlineItem, depth: Int)] {
        var result: [(item: OutlineItem, depth: Int)] = []
        func visit(_ items: [OutlineItem], depth: Int) {
            for item in items {
                result.append((item, depth))
                visit(item.children, depth: depth + 1)
            }
        }
        visit(items, depth: 0)
        return result
    }

    /// The innermost item whose range contains a UTF-16 offset, such as the
    /// section the cursor is in.
    public static func item(containing offset: Int, in items: [OutlineItem]) -> OutlineItem? {
        for item in items where item.range.location <= offset && offset <= NSMaxRange(item.range) {
            return Self.item(containing: offset, in: item.children) ?? item
        }
        return nil
    }

    private static func convert(_ symbols: [DocumentSymbol], lines: TextLineIndex, parent: [Int]) -> [OutlineItem] {
        symbols
            .sorted { ($0.range.lowerBound.line, $0.range.lowerBound.utf16index) < ($1.range.lowerBound.line, $1.range.lowerBound.utf16index) }
            .enumerated()
            .map { index, symbol in
                let id = parent + [index]
                return OutlineItem(
                    id: id, name: symbol.name, detail: symbol.detail, kind: symbol.kind,
                    range: lines.range(of: symbol.range), selectionRange: lines.range(of: symbol.selectionRange),
                    children: convert(symbol.children ?? [], lines: lines, parent: id)
                )
            }
    }

    /// Nests flat items by range containment and numbers them.
    private static func nest(_ flat: [OutlineItem]) -> [OutlineItem] {
        // Outer items first: by start, then longest first.
        let sorted = flat.sorted {
            ($0.range.location, -$0.range.length) < ($1.range.location, -$1.range.length)
        }
        var roots: [OutlineItem] = []
        func insert(_ item: OutlineItem, into items: inout [OutlineItem]) {
            if var last = items.last,
               last.range.location <= item.range.location, NSMaxRange(item.range) <= NSMaxRange(last.range),
               last.range != item.range {
                insert(item, into: &last.children)
                items[items.count - 1] = last
            } else {
                items.append(item)
            }
        }
        for item in sorted { insert(item, into: &roots) }
        func number(_ items: inout [OutlineItem], parent: [Int]) {
            for index in items.indices {
                items[index].id = parent + [index]
                number(&items[index].children, parent: items[index].id)
            }
        }
        number(&roots, parent: [])
        return roots
    }
}
