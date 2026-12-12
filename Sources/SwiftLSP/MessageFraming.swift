public import Foundation

/// An error in the byte stream between client and server.
public enum LSPTransportError: Error, Sendable, Equatable {
    /// A message header couldn't be parsed or lacked `Content-Length`.
    case invalidHeader(String)
    /// A message body is larger than the framer accepts.
    case messageTooLarge(Int)
    /// A message body isn't a JSON-RPC message.
    case invalidMessage(String)
    /// The transport is closed, or the server process exited.
    case closed
    /// The server process couldn't be started.
    case launchFailed(String)
}

/// Splits a byte stream into JSON-RPC message bodies and frames outgoing
/// bodies with the base protocol's `Content-Length` header.
///
/// The framer accepts any chunking: a message split across chunks, or many
/// messages in one chunk. Header field names are case-insensitive; fields
/// other than `Content-Length` and `Content-Type` are ignored, as the base
/// protocol allows.
public struct MessageFramer: Sendable {
    /// The largest body the framer accepts, in bytes. Defaults to 64 MiB.
    public let maximumBodyLength: Int
    private var buffer: [UInt8] = []

    /// Creates a framer.
    public init(maximumBodyLength: Int = 64 << 20) {
        self.maximumBodyLength = maximumBodyLength
    }

    /// Frames a message body for sending.
    public static func frame(_ body: Data) -> Data {
        var data = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        data.append(body)
        return data
    }

    /// Appends received bytes and returns every complete body.
    ///
    /// - Throws: ``LSPTransportError/invalidHeader(_:)`` or
    ///   ``LSPTransportError/messageTooLarge(_:)``. After an error the stream
    ///   can't be resynchronized; close the connection.
    public mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(contentsOf: data)
        var bodies: [Data] = []
        while let body = try nextBody() {
            bodies.append(body)
        }
        return bodies
    }

    /// Whether bytes of an incomplete message are buffered.
    public var hasPartialMessage: Bool { !buffer.isEmpty }

    private mutating func nextBody() throws -> Data? {
        guard let headerEnd = headerTerminator() else {
            if buffer.count > 16 * 1024 {
                throw LSPTransportError.invalidHeader("no header terminator in the first 16 KiB")
            }
            return nil
        }
        guard let header = String(bytes: buffer[0..<headerEnd], encoding: .utf8) else {
            throw LSPTransportError.invalidHeader("header isn't UTF-8")
        }
        var length: Int?
        for line in header.split(separator: "\r\n", omittingEmptySubsequences: false) {
            guard let colon = line.firstIndex(of: ":") else {
                throw LSPTransportError.invalidHeader("malformed field \(line.debugDescription)")
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "content-length" {
                guard let parsed = Int(value), parsed >= 0, value.allSatisfy(\.isASCII) else {
                    throw LSPTransportError.invalidHeader("invalid Content-Length \(value.debugDescription)")
                }
                length = parsed
            }
        }
        guard let length else {
            throw LSPTransportError.invalidHeader("missing Content-Length")
        }
        guard length <= maximumBodyLength else {
            throw LSPTransportError.messageTooLarge(length)
        }
        let bodyStart = headerEnd + 4
        guard buffer.count - bodyStart >= length else { return nil }
        let body = Data(buffer[bodyStart..<(bodyStart + length)])
        buffer.removeFirst(bodyStart + length)
        return body
    }

    /// The index of the `\r\n\r\n` that ends the header, if buffered.
    private func headerTerminator() -> Int? {
        guard buffer.count >= 4 else { return nil }
        var index = 0
        while index + 3 < buffer.count {
            if buffer[index] == 0x0D, buffer[index + 1] == 0x0A,
               buffer[index + 2] == 0x0D, buffer[index + 3] == 0x0A {
                return index
            }
            index += 1
        }
        return nil
    }
}
