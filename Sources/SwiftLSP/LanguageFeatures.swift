// SPDX-License-Identifier: Apache-2.0
public import Foundation
public import LanguageServerProtocol

/// A place in a document that a request such as `textDocument/definition`
/// points to.
///
/// Servers answer with `Location`s or `LocationLink`s; both become a
/// ``DocumentLocation``. Ranges stay LSP ranges, since the target is often
/// another file: convert them with ``range(in:)`` once its text is known.
public struct DocumentLocation: Sendable, Hashable {
    /// The document.
    public var uri: DocumentURI
    /// The whole target, such as a function and its body.
    public var range: Range<Position>
    /// The part to select, such as the function's name.
    public var selectionRange: Range<Position>

    /// Creates a location.
    public init(uri: DocumentURI, range: Range<Position>, selectionRange: Range<Position>? = nil) {
        self.uri = uri
        self.range = range
        self.selectionRange = selectionRange ?? range
    }

    /// Creates a location from a `Location`.
    public init(_ location: Location) {
        self.init(uri: location.uri, range: location.range)
    }

    /// Creates a location from a `LocationLink`.
    public init(_ link: LocationLink) {
        self.init(uri: link.targetUri, range: link.targetRange, selectionRange: link.targetSelectionRange)
    }

    /// Whether the location is in the document `other`.
    ///
    /// File URIs match when they name the same file after resolving
    /// symbolic links, since servers such as sourcekit-lsp report real
    /// paths: `/private/var/…` on macOS for a document opened as
    /// `/var/…`.
    public func isIn(_ other: DocumentURI) -> Bool {
        if uri == other { return true }
        guard let file = uri.fileURL, let otherFile = other.fileURL else { return false }
        return Self.realPath(file) == Self.realPath(otherFile)
    }

    /// A file URL's path with symbolic links resolved, for comparing files.
    public static func realPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The UTF-16 range of ``selectionRange`` in the target's text.
    ///
    /// Some servers, such as sourcekit-lsp, point to the start of a name
    /// with an empty range; the range then covers the identifier that
    /// starts there.
    public func range(in text: String) -> NSRange {
        let range = TextLineIndex(text).range(of: selectionRange)
        guard range.length == 0 else { return range }
        let units = text.utf16
        var end = range.location
        var index = units.index(units.startIndex, offsetBy: end, limitedBy: units.endIndex) ?? units.endIndex
        while index != units.endIndex, let scalar = Unicode.Scalar(units[index]),
              scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
            end += 1
            index = units.index(after: index)
        }
        return NSRange(location: range.location, length: end - range.location)
    }

    /// The locations of a `textDocument/definition`, `declaration`,
    /// `typeDefinition` or `implementation` response.
    public static func locations(from response: LocationsOrLocationLinksResponse?) -> [DocumentLocation] {
        switch response {
        case .locations(let locations)?: locations.map(DocumentLocation.init)
        case .locationLinks(let links)?: links.map(DocumentLocation.init)
        case nil: []
        }
    }
}

/// Requests for what is at a position in an open document, such as
/// completion, hover, definitions, references and renaming, and for
/// formatting it.
///
/// Each request flushes pending edits first and asks only when the server's
/// text is the text the caller passes, the one its offset refers to; it
/// returns `nil` when the texts differ, the document isn't open or the
/// server doesn't offer the request. Offsets are UTF-16 offsets, as
/// `NSString` and TextKit count them.
///
/// ```swift
/// if let list = try await LanguageFeatures.completions(
///     uri, at: insertionPoint, in: text, connection: connection, synchronizer: sync
/// ) {
///     print(list.items.map(\.label))
/// }
/// ```
public enum LanguageFeatures {
    // MARK: Capabilities

    /// Whether a server answers `textDocument/completion`.
    public static func providesCompletions(_ capabilities: ServerCapabilities) -> Bool {
        capabilities.completionProvider != nil
    }

    /// The characters after which a server offers completions, such as `.`.
    public static func completionTriggerCharacters(_ capabilities: ServerCapabilities) -> Set<Character> {
        Set((capabilities.completionProvider?.triggerCharacters ?? []).compactMap { $0.count == 1 ? $0.first : nil })
    }

    /// Whether a server answers `textDocument/hover`.
    public static func providesHover(_ capabilities: ServerCapabilities) -> Bool {
        isOn(capabilities.hoverProvider)
    }

    /// Whether a server answers `textDocument/definition`.
    public static func providesDefinitions(_ capabilities: ServerCapabilities) -> Bool {
        isOn(capabilities.definitionProvider)
    }

    /// Whether a server answers `textDocument/references`.
    public static func providesReferences(_ capabilities: ServerCapabilities) -> Bool {
        isOn(capabilities.referencesProvider)
    }

    /// Whether a server answers `textDocument/rename`.
    public static func providesRename(_ capabilities: ServerCapabilities) -> Bool {
        isOn(capabilities.renameProvider)
    }

    /// Whether a server answers `textDocument/prepareRename`, which tells
    /// what a rename at a position would change.
    public static func preparesRename(_ capabilities: ServerCapabilities) -> Bool {
        guard case .value(let options)? = capabilities.renameProvider else { return false }
        return options.prepareProvider ?? false
    }

    /// Whether a server answers `textDocument/formatting`.
    public static func providesFormatting(_ capabilities: ServerCapabilities) -> Bool {
        isOn(capabilities.documentFormattingProvider)
    }

    /// Whether a server answers `textDocument/rangeFormatting`.
    public static func providesRangeFormatting(_ capabilities: ServerCapabilities) -> Bool {
        isOn(capabilities.documentRangeFormattingProvider)
    }

    private static func isOn<Options>(_ value: ValueOrBool<Options>?) -> Bool {
        switch value {
        case .bool(let on)?: on
        case .value?: true
        case nil: false
        }
    }

    // MARK: Requests

    /// Requests completions at a UTF-16 offset of `text`.
    ///
    /// - Parameters:
    ///   - uri: The document, open in `synchronizer`.
    ///   - offset: A UTF-16 offset in `text`.
    ///   - text: The editor's text, which `offset` refers to.
    ///   - context: How completion was triggered, or `nil` for an explicit
    ///     request.
    ///   - connection: An initialized connection.
    ///   - synchronizer: The synchronizer that opened the document.
    public static func completions(
        _ uri: DocumentURI,
        at offset: Int,
        in text: String,
        context: CompletionContext? = nil,
        connection: LanguageServerConnection,
        synchronizer: DocumentSynchronizer
    ) async throws -> CompletionList? {
        guard let position = try await position(of: offset, in: text, uri: uri, synchronizer: synchronizer) else { return nil }
        return try await connection.send(CompletionRequest(
            textDocument: TextDocumentIdentifier(uri), position: position, context: context
        ))
    }

    /// Requests hover information at a UTF-16 offset of `text`. Returns
    /// `nil` also when the server has nothing to show there.
    public static func hover(
        _ uri: DocumentURI,
        at offset: Int,
        in text: String,
        connection: LanguageServerConnection,
        synchronizer: DocumentSynchronizer
    ) async throws -> HoverResponse? {
        guard let position = try await position(of: offset, in: text, uri: uri, synchronizer: synchronizer) else { return nil }
        return try await connection.send(HoverRequest(textDocument: TextDocumentIdentifier(uri), position: position))
    }

    /// Requests the definitions of the symbol at a UTF-16 offset of `text`.
    public static func definitions(
        _ uri: DocumentURI,
        at offset: Int,
        in text: String,
        connection: LanguageServerConnection,
        synchronizer: DocumentSynchronizer
    ) async throws -> [DocumentLocation]? {
        guard let position = try await position(of: offset, in: text, uri: uri, synchronizer: synchronizer) else { return nil }
        let response = try await connection.send(DefinitionRequest(textDocument: TextDocumentIdentifier(uri), position: position))
        return DocumentLocation.locations(from: response)
    }

    /// Requests the references to the symbol at a UTF-16 offset of `text`.
    ///
    /// - Parameters:
    ///   - uri: The document, open in `synchronizer`.
    ///   - offset: A UTF-16 offset in `text`.
    ///   - text: The editor's text, which `offset` refers to.
    ///   - includeDeclaration: Whether the declaration counts as a
    ///     reference.
    ///   - connection: An initialized connection.
    ///   - synchronizer: The synchronizer that opened the document.
    public static func references(
        _ uri: DocumentURI,
        at offset: Int,
        in text: String,
        includeDeclaration: Bool = true,
        connection: LanguageServerConnection,
        synchronizer: DocumentSynchronizer
    ) async throws -> [DocumentLocation]? {
        guard let position = try await position(of: offset, in: text, uri: uri, synchronizer: synchronizer) else { return nil }
        let response = try await connection.send(ReferencesRequest(
            textDocument: TextDocumentIdentifier(uri), position: position,
            context: ReferencesContext(includeDeclaration: includeDeclaration)
        ))
        return response.map(DocumentLocation.init)
    }

    /// Asks what a rename at a UTF-16 offset of `text` would rename.
    ///
    /// Servers without `prepareProvider` can't tell; the target is then the
    /// identifier at the offset, and the rename itself may still fail.
    ///
    /// - Returns: `nil` when there is nothing to rename.
    /// - Throws: The server's error, such as a `ResponseError` for a symbol
    ///   it can't rename.
    public static func renameTarget(
        _ uri: DocumentURI,
        at offset: Int,
        in text: String,
        capabilities: ServerCapabilities,
        connection: LanguageServerConnection,
        synchronizer: DocumentSynchronizer
    ) async throws -> RenameTarget? {
        guard providesRename(capabilities) else { return nil }
        guard preparesRename(capabilities) else { return RenameTarget(identifierAt: offset, in: text) }
        guard let position = try await position(of: offset, in: text, uri: uri, synchronizer: synchronizer),
              let response = try await connection.send(PrepareRenameRequest(
                  textDocument: TextDocumentIdentifier(uri), position: position
              )) else { return nil }
        let range = TextLineIndex(text).range(of: response.range)
        return RenameTarget(range: range, name: response.placeholder ?? (text as NSString).substring(with: range))
    }

    /// Requests the edits that rename the symbol at a UTF-16 offset of
    /// `text`, usually in several documents. Nothing is changed yet.
    ///
    /// - Returns: The edits by document, each file once even if the server
    ///   names it by two paths, or `nil` when the server has nothing to
    ///   rename or its text isn't `text`.
    /// - Throws: ``WorkspaceEditError`` when the rename needs more than text
    ///   edits, or the server's error, such as a `ResponseError` for an
    ///   invalid name.
    public static func rename(
        _ uri: DocumentURI,
        at offset: Int,
        in text: String,
        to newName: String,
        connection: LanguageServerConnection,
        synchronizer: DocumentSynchronizer
    ) async throws -> [DocumentEdits]? {
        guard let snapshot = try await synchronizer.flush(uri), snapshot.text == text else { return nil }
        guard let edit = try await connection.send(RenameRequest(
            textDocument: TextDocumentIdentifier(uri),
            position: TextLineIndex(text).position(of: offset),
            newName: newName
        )) else { return nil }
        let documents = DocumentEdits.uniqued(try DocumentEdits.documents(of: edit), opened: uri)
        for document in documents where document.isIn(uri) {
            if let version = document.version, version != snapshot.version { return nil }
        }
        return documents
    }

    /// Requests the edits that format `text`, or only a UTF-16 range of it.
    ///
    /// - Returns: The edits, empty when the text is formatted already, or
    ///   `nil` when the server's text isn't `text`.
    /// - Throws: The server's error, such as a `ResponseError` for a text
    ///   with syntax errors.
    public static func formatting(
        _ uri: DocumentURI,
        of range: NSRange? = nil,
        in text: String,
        options: FormattingOptions,
        connection: LanguageServerConnection,
        synchronizer: DocumentSynchronizer
    ) async throws -> DocumentEdits? {
        guard let snapshot = try await synchronizer.flush(uri), snapshot.text == text else { return nil }
        let document = TextDocumentIdentifier(uri)
        let edits: [TextEdit]?
        if let range {
            let lines = TextLineIndex(text)
            edits = try await connection.send(DocumentRangeFormattingRequest(
                textDocument: document,
                range: lines.position(of: range.location)..<lines.position(of: NSMaxRange(range)),
                options: options
            ))
        } else {
            edits = try await connection.send(DocumentFormattingRequest(textDocument: document, options: options))
        }
        return DocumentEdits(uri: uri, version: snapshot.version, edits: edits ?? [])
    }

    /// Flushes pending edits and returns the position of `offset`, or `nil`
    /// when the server's text isn't `text`.
    private static func position(
        of offset: Int, in text: String, uri: DocumentURI, synchronizer: DocumentSynchronizer
    ) async throws -> Position? {
        guard let snapshot = try await synchronizer.flush(uri), snapshot.text == text else { return nil }
        return TextLineIndex(text).position(of: offset)
    }

    // MARK: Conversions

    /// The Markdown of hover contents: Markdown as is, plain text escaped,
    /// and code blocks fenced with their language, separated by blank lines.
    public static func markdown(_ contents: HoverResponseContents) -> String {
        switch contents {
        case .markupContent(let content):
            return markdown(content)
        case .markedStrings(let strings):
            return strings.map { string in
                switch string {
                case .markdown(let value): value
                case .codeBlock(let language, let value): "```\(language)\n\(value)\n```"
                }
            }
            .joined(separator: "\n\n")
        }
    }

    /// The Markdown of markup content; plain text is escaped.
    public static func markdown(_ content: MarkupContent) -> String {
        content.kind == .markdown ? content.value : escapedMarkdown(content.value)
    }

    /// Plain text with the characters that start Markdown emphasis, code,
    /// links, headings, tables and HTML escaped, so it shows as is.
    public static func escapedMarkdown(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for character in text {
            if "\\`*_[]<>#|~".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }
}
