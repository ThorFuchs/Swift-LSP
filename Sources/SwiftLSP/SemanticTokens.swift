public import Foundation
public import LanguageServerProtocol

/// A semantic token with a UTF-16 range in its document.
public struct SemanticToken: Sendable, Hashable {
    /// The UTF-16 range in the document.
    public var range: NSRange
    /// The token type from the server's legend, such as `function`.
    public var type: String
    /// The token modifiers, such as `declaration` or `readonly`.
    public var modifiers: Set<String>

    /// Creates a token.
    public init(range: NSRange, type: String, modifiers: Set<String> = []) {
        self.range = range
        self.type = type
        self.modifiers = modifiers
    }
}

/// An error in semantic token data from a server.
public enum SemanticTokensError: Error, Sendable, Equatable {
    /// The data isn't a whole number of five-integer tokens.
    case malformedData(count: Int)
    /// A delta edit is outside the previous data.
    case invalidEdit(start: Int, deleteCount: Int, dataCount: Int)
    /// A delta arrived without previous data for its result.
    case missingPreviousResult
}

/// Decodes the protocol's relative semantic token encoding.
public enum SemanticTokenDecoder {
    /// Decodes token data against a legend and the text it describes.
    ///
    /// Tokens whose type index is outside the legend are skipped.
    ///
    /// - Parameters:
    ///   - data: Groups of five integers: line delta, start delta, length,
    ///     type index and modifier bits.
    ///   - legend: The server's legend.
    ///   - lines: The line index of the text the tokens describe.
    /// - Throws: ``SemanticTokensError/malformedData(count:)``.
    public static func decode(
        _ data: [UInt32],
        legend: SemanticTokensLegend,
        lines: TextLineIndex
    ) throws -> [SemanticToken] {
        guard data.count.isMultiple(of: 5) else { throw SemanticTokensError.malformedData(count: data.count) }
        var tokens: [SemanticToken] = []
        tokens.reserveCapacity(data.count / 5)
        var line = 0
        var character = 0
        var index = 0
        while index < data.count {
            let deltaLine = Int(data[index])
            let deltaStart = Int(data[index + 1])
            let length = Int(data[index + 2])
            let typeIndex = Int(data[index + 3])
            var bits = data[index + 4]
            index += 5
            if deltaLine > 0 {
                line += deltaLine
                character = deltaStart
            } else {
                character += deltaStart
            }
            guard typeIndex < legend.tokenTypes.count else { continue }
            var modifiers = Set<String>()
            var bit = 0
            while bits != 0, bit < legend.tokenModifiers.count {
                if bits & 1 == 1 { modifiers.insert(legend.tokenModifiers[bit]) }
                bits >>= 1
                bit += 1
            }
            let start = lines.offset(of: Position(line: line, utf16index: character))
            let end = lines.offset(of: Position(line: line, utf16index: character + length))
            guard end > start else { continue }
            tokens.append(SemanticToken(
                range: NSRange(location: start, length: end - start),
                type: legend.tokenTypes[typeIndex],
                modifiers: modifiers
            ))
        }
        return tokens
    }

    /// Applies a delta's edits to the previous token data.
    ///
    /// - Throws: ``SemanticTokensError/invalidEdit(start:deleteCount:dataCount:)``
    ///   for an edit outside the data.
    public static func apply(_ delta: SemanticTokensDelta, to previous: [UInt32]) throws -> [UInt32] {
        var data = previous
        // Apply from the back so earlier offsets stay valid.
        for edit in delta.edits.sorted(by: { $0.start > $1.start }) {
            guard edit.start >= 0, edit.deleteCount >= 0, edit.start + edit.deleteCount <= data.count else {
                throw SemanticTokensError.invalidEdit(start: edit.start, deleteCount: edit.deleteCount, dataCount: data.count)
            }
            data.replaceSubrange(edit.start..<(edit.start + edit.deleteCount), with: edit.data ?? [])
        }
        return data
    }
}

/// Requests semantic tokens for open documents, using deltas when the
/// server supports them.
///
/// ```swift
/// let client = SemanticTokensClient(connection: connection, synchronizer: sync, options: options)
/// let result = try await client.tokens(for: uri)
/// // result.tokens have UTF-16 ranges into result.snapshot.text
/// ```
public actor SemanticTokensClient {
    /// Tokens and the document text they describe.
    public struct Result: Sendable {
        /// The text and version the tokens refer to.
        public let snapshot: DocumentSynchronizer.Snapshot
        /// The tokens, ordered by location.
        public let tokens: [SemanticToken]
    }

    private let connection: LanguageServerConnection
    private let synchronizer: DocumentSynchronizer
    private let legend: SemanticTokensLegend
    private let supportsDelta: Bool
    private var previous: [DocumentURI: (resultID: String, data: [UInt32])] = [:]

    /// Creates a client from the server's semantic tokens options.
    public init(
        connection: LanguageServerConnection,
        synchronizer: DocumentSynchronizer,
        options: SemanticTokensOptions
    ) {
        self.connection = connection
        self.synchronizer = synchronizer
        legend = options.legend
        if case .value(let full)? = options.full {
            supportsDelta = full.delta ?? false
        } else {
            supportsDelta = false
        }
    }

    /// Flushes pending edits and returns the document's semantic tokens.
    ///
    /// - Returns: `nil` if the document isn't open.
    public func tokens(for uri: DocumentURI) async throws -> Result? {
        guard let snapshot = try await synchronizer.flush(uri) else { return nil }
        let document = TextDocumentIdentifier(uri)
        let data: [UInt32]
        if supportsDelta, let last = previous[uri] {
            let response = try await connection.send(
                DocumentSemanticTokensDeltaRequest(textDocument: document, previousResultId: last.resultID)
            )
            switch response {
            case .tokens(let full)?:
                data = full.data
                remember(uri, resultID: full.resultId, data: data)
            case .delta(let delta)?:
                data = try SemanticTokenDecoder.apply(delta, to: last.data)
                remember(uri, resultID: delta.resultId, data: data)
            case nil:
                data = []
                previous.removeValue(forKey: uri)
            }
        } else {
            let response = try await connection.send(DocumentSemanticTokensRequest(textDocument: document))
            data = response?.data ?? []
            remember(uri, resultID: response?.resultId, data: data)
        }
        let tokens = try SemanticTokenDecoder.decode(data, legend: legend, lines: TextLineIndex(snapshot.text))
        return Result(snapshot: snapshot, tokens: tokens)
    }

    /// Forgets the previous result, for example after closing a document.
    public func forget(_ uri: DocumentURI) {
        previous.removeValue(forKey: uri)
    }

    private func remember(_ uri: DocumentURI, resultID: String?, data: [UInt32]) {
        if let resultID {
            previous[uri] = (resultID, data)
        } else {
            previous.removeValue(forKey: uri)
        }
    }
}
