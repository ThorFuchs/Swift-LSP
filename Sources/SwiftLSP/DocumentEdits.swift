// SPDX-License-Identifier: Apache-2.0
public import Foundation
public import LanguageServerProtocol

/// Why a workspace edit can't be reduced to text edits.
public enum WorkspaceEditError: Error, Hashable, Sendable {
    /// The edit creates, renames or deletes files, which
    /// `ClientCapabilities.swiftLSP` doesn't offer to do.
    case fileOperations
}

/// A server's text edits to one document, such as its part of a rename or
/// the result of formatting it.
///
/// Positions refer to the document's text before any of the edits.
/// ``utf16Edits(in:)`` converts them once that text is known, and
/// ``applied(to:)`` makes the new text.
public struct DocumentEdits: Sendable, Hashable {
    /// An edit as a replacement of a UTF-16 range, as `NSString` and
    /// TextKit count.
    public struct UTF16Edit: Sendable, Hashable {
        /// The range to replace; an empty range inserts.
        public var range: NSRange
        /// The replacement.
        public var newText: String

        /// Creates an edit.
        public init(range: NSRange, newText: String) {
            self.range = range
            self.newText = newText
        }
    }

    /// The document.
    public var uri: DocumentURI
    /// The document version the edits are for, if the server said so.
    public var version: Int?
    /// The edits, as the server sent them.
    public var edits: [TextEdit]

    /// Creates edits to a document.
    public init(uri: DocumentURI, version: Int? = nil, edits: [TextEdit]) {
        self.uri = uri
        self.version = version
        self.edits = edits
    }

    /// Whether the edits are to the document `other`, also when the server
    /// names it by its real path; see ``DocumentLocation/isIn(_:)``.
    public func isIn(_ other: DocumentURI) -> Bool {
        let start = Position(line: 0, utf16index: 0)
        return DocumentLocation(uri: uri, range: start..<start).isIn(other)
    }

    /// The edits as UTF-16 ranges of `text`, from first to last.
    ///
    /// Positions past the end of a line or of the text are moved there, as
    /// the protocol says; servers use them to replace the whole text.
    /// Insertions at the same place keep the server's order.
    ///
    /// - Returns: `nil` when edits overlap, which the protocol forbids.
    public func utf16Edits(in text: String) -> [UTF16Edit]? {
        let lines = TextLineIndex(text)
        let sorted = edits.enumerated()
            .map { (index: $0.offset, edit: UTF16Edit(range: lines.range(of: $0.element.range), newText: $0.element.newText)) }
            .sorted { a, b in
                let (x, y) = (a.edit.range, b.edit.range)
                if x.location != y.location { return x.location < y.location }
                // An insertion goes before a replacement that starts there.
                if (x.length == 0) != (y.length == 0) { return x.length == 0 }
                return a.index < b.index
            }
            .map(\.edit)
        var end = 0
        for edit in sorted {
            guard edit.range.location >= end else { return nil }
            end = NSMaxRange(edit.range)
        }
        return sorted
    }

    /// `text` with the edits applied, or `nil` when edits overlap.
    public func applied(to text: String) -> String? {
        guard let edits = utf16Edits(in: text) else { return nil }
        let result = NSMutableString(string: text)
        for edit in edits.reversed() {
            result.replaceCharacters(in: edit.range, with: edit.newText)
        }
        return result as String
    }

    /// The text edits of a workspace edit by document, sorted by URI.
    ///
    /// Reads `documentChanges` when the server sent them and `changes`
    /// otherwise. Several changes to one document become one; documents
    /// without edits are left out.
    ///
    /// - Throws: ``WorkspaceEditError/fileOperations`` when the edit also
    ///   creates, renames or deletes files: applying only its text edits
    ///   would do half of it.
    public static func documents(of edit: WorkspaceEdit) throws -> [DocumentEdits] {
        var documents: [DocumentURI: DocumentEdits] = [:]
        if let changes = edit.documentChanges {
            for change in changes {
                guard case .textDocumentEdit(let document) = change else { throw WorkspaceEditError.fileOperations }
                let edits = document.edits.map { item in
                    switch item {
                    case .textEdit(let edit): edit
                    case .annotatedTextEdit(let edit): TextEdit(range: edit.range, newText: edit.newText)
                    }
                }
                let uri = document.textDocument.uri
                documents[uri, default: DocumentEdits(uri: uri, version: document.textDocument.version, edits: [])].edits += edits
            }
        } else {
            for (uri, edits) in edit.changes ?? [:] {
                documents[uri] = DocumentEdits(uri: uri, edits: edits)
            }
        }
        return documents.values.filter { !$0.edits.isEmpty }.sorted { $0.uri.stringValue < $1.uri.stringValue }
    }

    /// `documents` with one entry per file.
    ///
    /// sourcekit-lsp names a file twice when its path goes through a
    /// symbolic link: as the client opened it, and by its real path, which
    /// its index knows. Both entries hold the same edits. The entry for
    /// `opened` wins, as the server made it from the document's current
    /// text; for other files the first entry stays and takes over only
    /// edits it doesn't have.
    static func uniqued(_ documents: [DocumentEdits], opened: DocumentURI) -> [DocumentEdits] {
        var result: [DocumentEdits] = []
        var indices: [String: Int] = [:]
        for document in documents {
            guard let file = document.uri.fileURL else {
                result.append(document)
                continue
            }
            let path = DocumentLocation.realPath(file)
            guard let index = indices[path] else {
                indices[path] = result.count
                result.append(document)
                continue
            }
            if document.uri == opened {
                result[index] = document
            } else if result[index].uri != opened {
                let known = Set(result[index].edits)
                result[index].edits += document.edits.filter { !known.contains($0) }
            }
        }
        return result
    }
}

/// What a rename at a place would rename.
public struct RenameTarget: Sendable, Hashable {
    /// The UTF-16 range of the name in the text.
    public var range: NSRange
    /// The current name, to start editing from. It can be longer than the
    /// text in ``range``: sourcekit-lsp names a function with its argument
    /// labels, such as `greet(name:)`.
    public var name: String

    /// Creates a target.
    public init(range: NSRange, name: String) {
        self.range = range
        self.name = name
    }

    /// The identifier around a UTF-16 offset of `text`, or `nil` when there
    /// is none.
    init?(identifierAt offset: Int, in text: String) {
        let units = text as NSString
        guard offset >= 0, offset <= units.length else { return nil }
        func isPart(_ index: Int) -> Bool {
            guard let scalar = Unicode.Scalar(units.character(at: index)) else { return false }
            return scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil
        }
        var start = offset, end = offset
        while start > 0, isPart(start - 1) { start -= 1 }
        while end < units.length, isPart(end) { end += 1 }
        guard end > start else { return nil }
        let range = NSRange(location: start, length: end - start)
        self.init(range: range, name: units.substring(with: range))
    }
}
