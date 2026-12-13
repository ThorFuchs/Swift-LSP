#if os(macOS) || os(Linux)
public import Foundation
import Synchronization
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A transport over two file handles, such as a server's standard input and
/// output.
///
/// A language server started by an editor talks to it over standard input
/// and output:
///
/// ```swift
/// let connection = LanguageClientConnection(transport: FileHandleTransport.standardIO, handler: MyServer())
/// try await connection.run()
/// ```
///
/// Write logs to standard error, never to standard output: the client reads
/// standard output as protocol messages.
public final class FileHandleTransport: LSPTransport {
    private struct State {
        var output: FileHandle?
        var opened = false
    }

    private let input: FileHandle
    private let state: Mutex<State>

    /// A transport that reads `input` and writes `output`.
    ///
    /// - Parameters:
    ///   - input: The handle to read the peer's messages from.
    ///   - output: The handle to write messages to.
    public init(input: FileHandle, output: FileHandle) {
        self.input = input
        state = Mutex(State(output: output))
    }

    /// A transport over this process's standard input and output.
    public static var standardIO: FileHandleTransport {
        FileHandleTransport(input: .standardInput, output: .standardOutput)
    }

    /// Starts reading `input`; the stream finishes at its end of file.
    public func open() async throws -> AsyncThrowingStream<Data, any Error> {
        try state.withLock { state in
            guard !state.opened, state.output != nil else { throw LSPTransportError.closed }
            state.opened = true
        }
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        readOnThread(input, name: "SwiftLSP input", closesHandle: false) { data in
            if let data {
                continuation.yield(data)
            } else {
                continuation.finish()
            }
        }
        return stream
    }

    /// Writes bytes to `output`.
    public func send(_ data: Data) async throws {
        try state.withLock { state in
            guard let output = state.output else { throw LSPTransportError.closed }
            do {
                try output.write(contentsOf: data)
            } catch {
                throw LSPTransportError.closed
            }
        }
    }

    /// Stops writing. The handles stay open: they belong to the caller.
    public func close() async {
        state.withLock { $0.output = nil }
    }
}

/// Reads a handle on a dedicated thread with blocking reads, and delivers
/// each chunk, then nil at end of file.
///
/// Blocking reads instead of `readabilityHandler`: the dispatch sources
/// behind it can race with closing a pipe on Linux. The thread owns the
/// handle while it reads, so the descriptor stays open until it has seen end
/// of file.
func readOnThread(
    _ handle: FileHandle,
    name: String,
    closesHandle: Bool = true,
    deliver: @escaping @Sendable (Data?) -> Void
) {
    let thread = Thread {
        let descriptor = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                #if canImport(Glibc)
                Glibc.read(descriptor, bytes.baseAddress, bytes.count)
                #else
                Darwin.read(descriptor, bytes.baseAddress, bytes.count)
                #endif
            }
            if count > 0 {
                deliver(Data(buffer[0..<count]))
            } else if count < 0, errno == EINTR {
                continue
            } else {
                break
            }
        }
        deliver(nil)
        if closesHandle { try? handle.close() }
    }
    thread.name = name
    thread.start()
}
#endif
