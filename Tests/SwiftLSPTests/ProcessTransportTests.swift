#if os(macOS) || os(Linux)
import Foundation
import Synchronization
import Testing
import SwiftLSP

/// Collects text from another thread.
private final class TextBox: Sendable {
    private let text = Mutex("")
    func append(_ more: String) { text.withLock { $0 += more } }
    var value: String { text.withLock { $0 } }
}

@Suite("Process transport")
struct ProcessTransportTests {
    /// Runs a shell script and returns its standard output and error.
    private func run(_ script: String) async throws -> (output: String, errors: String) {
        let errors = TextBox()
        let transport = ProcessTransport(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            standardError: { errors.append($0) }
        )
        var output = Data()
        for try await chunk in try await transport.open() {
            output.append(chunk)
        }
        #expect(await transport.waitForExit() == 0)
        await transport.close()
        // Standard error is read on its own thread; give it a moment to drain.
        for _ in 0..<100 where errors.value.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        return (String(decoding: output, as: UTF8.self), errors.value)
    }

    @Test func readsOutputAndErrorsUntilExit() async throws {
        let result = try await run("echo out; echo err >&2")
        #expect(result.output == "out\n")
        #expect(result.errors == "err\n")
    }

    @Test func concurrentProcessesDeliverEverything() async throws {
        let script = "i=0; while [ $i -lt 2000 ]; do echo line$i; i=$((i+1)); done; echo done >&2"
        try await withThrowingTaskGroup(of: (output: String, errors: String).self) { group in
            for _ in 0..<4 {
                group.addTask { try await run(script) }
            }
            for try await result in group {
                #expect(result.output.split(separator: "\n").count == 2000)
                #expect(result.output.hasSuffix("line1999\n"))
                #expect(result.errors == "done\n")
            }
        }
    }

    @Test func echoesInput() async throws {
        let transport = ProcessTransport(executable: URL(fileURLWithPath: "/bin/cat"))
        let stream = try await transport.open()
        try await transport.send(Data("hello".utf8))
        var iterator = stream.makeAsyncIterator()
        let chunk = try await iterator.next()
        #expect(chunk.map { String(decoding: $0, as: UTF8.self) } == "hello")
        await transport.close()
        #expect(await transport.waitForExit() != nil)
    }
}
#endif
