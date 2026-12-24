public import Foundation
internal import JSON

/// Encodes and decodes Language Server Protocol payloads with Swift-JSON.
///
/// Every transport in this package uses `LSPCodec` for message bodies, so
/// the LSP model types from `swift-tools-protocols` are read and written by
/// Swift-JSON rather than Foundation's JSON coders. Output is compact and its
/// object keys are sorted, so encoding the same value always yields the same
/// bytes.
///
/// ```swift
/// import LanguageServerProtocol
/// import SwiftLSP
///
/// let codec = LSPCodec()
/// let position = Position(line: 3, utf16index: 7)
/// let data = try codec.encode(position)
/// let decoded = try codec.decode(Position.self, from: data)
/// ```
public struct LSPCodec: Sendable {
    /// Creates a codec.
    public init() {}

    /// Encodes a value as compact UTF-8 JSON with sorted object keys.
    ///
    /// - Parameter value: The value to encode, typically an LSP request,
    ///   response or notification.
    /// - Returns: UTF-8 JSON.
    /// - Throws: A Swift-JSON encoding error, or `CancellationError` in a cancelled task.
    public func encode<T: Encodable>(_ value: T) throws -> Data {
        try JSONRPC.reportingCancellation {
            try JSONWriter(options: JSONRPC.writingOptions(keyOrder: .scalar)).encode(value)
        }
    }

    /// Decodes a value from strict UTF-8 JSON.
    ///
    /// - Parameters:
    ///   - type: The type to decode.
    ///   - data: UTF-8 JSON.
    /// - Returns: The decoded value.
    /// - Throws: A Swift-JSON parsing or decoding error, or `CancellationError` in a cancelled task.
    public func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONRPC.reportingCancellation { try JSONParser().decode(type, from: data) }
    }
}
