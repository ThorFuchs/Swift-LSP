import Foundation
import Testing
import SwiftLSP

@Suite("Message framing")
struct MessageFramerTests {
    private func body(_ text: String) -> Data { Data(text.utf8) }

    @Test func framesWithContentLength() {
        let framed = MessageFramer.frame(body(#"{"a":"ä"}"#))
        #expect(String(decoding: framed, as: UTF8.self) == "Content-Length: 10\r\n\r\n{\"a\":\"ä\"}")
    }

    @Test func splitsAnyChunking() throws {
        let messages = [#"{"id":1}"#, #"{"method":"x","params":{"t":"👍🏽"}}"#, "{}"]
        var stream = Data()
        for message in messages { stream.append(MessageFramer.frame(body(message))) }
        // Every chunk size from 1 byte to the whole stream.
        for size in 1...stream.count {
            var framer = MessageFramer()
            var received: [String] = []
            var offset = 0
            while offset < stream.count {
                let end = min(offset + size, stream.count)
                received += try framer.append(stream.subdata(in: offset..<end)).map { String(decoding: $0, as: UTF8.self) }
                offset = end
            }
            #expect(received == messages, "chunk size \(size)")
            #expect(!framer.hasPartialMessage)
        }
    }

    @Test func acceptsOtherHeaderFields() throws {
        var framer = MessageFramer()
        let data = Data("content-length: 2\r\nContent-Type: application/vscode-jsonrpc; charset=utf-8\r\n\r\n{}".utf8)
        #expect(try framer.append(data) == [body("{}")])
    }

    @Test func rejectsBrokenHeaders() {
        func expectInvalid(_ header: String) {
            var framer = MessageFramer()
            #expect(throws: (any Error).self) { try framer.append(Data((header + "\r\n\r\n{}").utf8)) }
        }
        expectInvalid("Content-Type: x")
        expectInvalid("Content-Length: -1")
        expectInvalid("Content-Length: two")
        expectInvalid("Content-Length 2")
        var small = MessageFramer(maximumBodyLength: 1)
        #expect(throws: LSPTransportError.messageTooLarge(2)) {
            try small.append(Data("Content-Length: 2\r\n\r\n{}".utf8))
        }
        var endless = MessageFramer()
        #expect(throws: (any Error).self) {
            try endless.append(Data(repeating: 0x41, count: 20_000))
        }
    }
}
