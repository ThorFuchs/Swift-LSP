import Foundation
import LanguageServerProtocol
internal import JSON

/// JSON-RPC 2.0 messages, shared by both ends of a connection: the client's
/// ``LanguageServerConnection`` and the server's ``LanguageClientConnection``.
enum JSONRPC {
    /// A message received from the peer.
    enum Incoming {
        case request(method: String, id: RequestID, params: JSON?)
        case notification(method: String, params: JSON?)
        case response(id: RequestID, result: JSON?, error: JSON?)
    }

    static let emptyObject = JSON.object(try! JSONObject())

    /// Runs JSON work and throws `CancellationError` if it stopped because the task was cancelled.
    ///
    /// Swift-JSON 1 throws that error itself, Swift-JSON 2 throws a `JSONFailure`.
    static func reportingCancellation<Result>(_ work: () throws -> Result) throws -> Result {
        do {
            return try work()
        } catch where JSONDiagnostic(error).kind == .cancellation {
            throw CancellationError()
        }
    }

    /// Parses one message body; nil when it is not a JSON-RPC message.
    static func parse(_ body: Data) -> Incoming? {
        guard let json = try? JSONParser().parse(body), let object = json.objectValue else { return nil }
        let method = object["method"]?.stringValue
        let id = object["id"].flatMap { try? JSONValueDecoder().decode(RequestID.self, from: $0) }
        switch (method, id) {
        case let (method?, id?): return .request(method: method, id: id, params: object["params"])
        case let (method?, nil): return .notification(method: method, params: object["params"])
        case let (nil, id?): return .response(id: id, result: object["result"], error: object["error"])
        default: return nil
        }
    }

    static func encodeRequest<Request: RequestType>(_ request: Request, id: RequestID) throws -> Data {
        var members: [(String, JSON)] = [
            ("jsonrpc", .string("2.0")),
            ("id", try JSONValueEncoder().encode(id)),
            ("method", .string(Request.method)),
        ]
        if let params = try params(request) { members.append(("params", params)) }
        return try write(members)
    }

    static func encodeNotification<Notification: NotificationType>(_ notification: Notification) throws -> Data {
        var members: [(String, JSON)] = [
            ("jsonrpc", .string("2.0")),
            ("method", .string(Notification.method)),
        ]
        if let params = try params(notification) { members.append(("params", params)) }
        return try write(members)
    }

    /// A notification of a method outside the registry, such as a server extension.
    static func encodeNotification(method: String, params: LSPAny?) throws -> Data {
        var members: [(String, JSON)] = [
            ("jsonrpc", .string("2.0")),
            ("method", .string(method)),
        ]
        if let params { members.append(("params", try JSONValueEncoder().encode(params))) }
        return try write(members)
    }

    static func encodeResponse(_ result: LSPResult<any ResponseType>, id: RequestID) throws -> Data {
        var members: [(String, JSON)] = [
            ("jsonrpc", .string("2.0")),
            ("id", try JSONValueEncoder().encode(id)),
        ]
        switch result {
        case .success(let response):
            let value = try JSONValueEncoder().encode(response)
            // A response without content, such as `VoidResponse`, is `null`.
            let isEmpty = value.objectValue.map { $0.members.isEmpty } ?? false
            members.append(("result", isEmpty ? .null : value))
        case .failure(let error):
            members.append(("error", try JSONValueEncoder().encode(error)))
        }
        return try write(members)
    }

    /// The `params` member, omitted for messages without content.
    static func params(_ message: some Encodable) throws -> JSON? {
        let value = try JSONValueEncoder().encode(message)
        if let object = value.objectValue, object.members.isEmpty { return nil }
        return value
    }

    static func write(_ members: [(String, JSON)]) throws -> Data {
        let object = try JSONObject(members: members.map { JSONMember($0.0, value: $0.1) })
        return try JSONWriter(options: writingOptions(keyOrder: .insertion)).write(.object(object))
    }

    /// Compact output with integers spelled as integers.
    ///
    /// Swift-JSON writes constructed numbers in their shortest form, which
    /// turns 10 into `1e1`. The protocol's integers (`line`, `character`,
    /// semantic token data) must stay plain: clients that read them as
    /// unsigned integers, such as those built on Rust's serde, reject `1e1`.
    /// Plain integers need the preserved number style, which also keeps the
    /// spelling of numbers that came in parsed, such as `LSPAny` values.
    static func writingOptions(keyOrder: JSONWritingOptions.KeyOrder) -> JSONWritingOptions {
        var options = JSONWritingOptions(indentation: nil, keyOrder: keyOrder, numberStyle: .preserved)
        options.writesPlainConstructedIntegers = true
        return options
    }

    static func decodeResult<Response: ResponseType>(_ type: Response.Type, from json: JSON) throws -> any ResponseType {
        do {
            return try JSONValueDecoder().decode(type, from: json)
        } catch {
            // Responses without content arrive as `null`.
            if json == .null { return try JSONValueDecoder().decode(type, from: emptyObject) }
            throw error
        }
    }

    static func decodeError(_ error: JSON) -> ResponseError {
        (try? JSONValueDecoder().decode(ResponseError.self, from: error))
            ?? ResponseError(code: .internalError, message: "unreadable error response")
    }
}
