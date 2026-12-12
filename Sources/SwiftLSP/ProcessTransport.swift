#if os(macOS) || os(Linux)
public import Foundation
import Synchronization
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Runs a language server as a child process and talks to it over standard
/// input and output.
///
/// Available on macOS and Linux. On macOS, an app in the App Sandbox can only
/// launch executables inside its own bundle; iOS apps can't launch processes
/// at all and need a remote transport.
///
/// ```swift
/// let transport = ProcessTransport(
///     executable: URL(fileURLWithPath: "/usr/bin/sourcekit-lsp")
/// )
/// ```
public final class ProcessTransport: LSPTransport {
    /// The server executable.
    public let executable: URL
    /// The arguments passed to the server.
    public let arguments: [String]
    /// The working directory, or `nil` for the current one.
    public let currentDirectory: URL?
    /// Environment overrides merged into the current environment.
    public let environment: [String: String]

    private struct State {
        var process: Process?
        var input: FileHandle?
        var isClosed = false
    }

    private let state = Mutex(State())
    private let standardError: (@Sendable (String) -> Void)?

    /// Creates a transport; the process starts when the connection opens it.
    ///
    /// - Parameters:
    ///   - executable: The server executable.
    ///   - arguments: Arguments for the server.
    ///   - currentDirectory: The working directory, or `nil`.
    ///   - environment: Variables to add or override.
    ///   - standardError: Receives the server's standard error output, which
    ///     servers use for logging. Without a handler it's discarded.
    public init(
        executable: URL,
        arguments: [String] = [],
        currentDirectory: URL? = nil,
        environment: [String: String] = [:],
        standardError: (@Sendable (String) -> Void)? = nil
    ) {
        self.executable = executable
        self.arguments = arguments
        self.currentDirectory = currentDirectory
        self.environment = environment
        self.standardError = standardError
    }

    /// The process identifier while the server runs.
    public var processIdentifier: Int32? {
        state.withLock { $0.process?.isRunning == true ? $0.process?.processIdentifier : nil }
    }

    /// Launches the server and returns its standard output.
    public func open() async throws -> AsyncThrowingStream<Data, any Error> {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        // The stream ends at end of file on standard output, after the last
        // bytes have been delivered. The exit only ends it as a fallback, for
        // a child process that inherited the pipe and keeps it open.
        process.terminationHandler = { _ in
            Task {
                try? await Task.sleep(for: .seconds(1))
                continuation.finish()
            }
        }

        try state.withLock { state in
            guard !state.isClosed, state.process == nil else { throw LSPTransportError.closed }
            do {
                try process.run()
            } catch {
                throw LSPTransportError.launchFailed("\(executable.path): \(error)")
            }
            state.process = process
            state.input = input.fileHandleForWriting
        }
        // Blocking reads on dedicated threads instead of `readabilityHandler`:
        // the dispatch sources behind it can race with closing the pipe on
        // Linux. Each thread owns its handle, so the descriptor stays open
        // until the thread has seen end of file.
        Self.read(output.fileHandleForReading, name: "SwiftLSP stdout") { data in
            if let data {
                continuation.yield(data)
            } else {
                continuation.finish()
            }
        }
        let standardError = standardError
        Self.read(errors.fileHandleForReading, name: "SwiftLSP stderr") { data in
            if let data, let standardError {
                standardError(String(decoding: data, as: UTF8.self))
            }
        }
        return stream
    }

    /// Reads a pipe until end of file on a thread of its own, passing each
    /// chunk and finally `nil` to `deliver`.
    private static func read(
        _ handle: FileHandle,
        name: String,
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
            try? handle.close()
        }
        thread.name = name
        thread.start()
    }

    /// Writes bytes to the server's standard input.
    public func send(_ data: Data) async throws {
        try state.withLock { state in
            guard !state.isClosed, let input = state.input else { throw LSPTransportError.closed }
            do {
                try input.write(contentsOf: data)
            } catch {
                throw LSPTransportError.closed
            }
        }
    }

    /// Closes standard input and terminates the server if it's still
    /// running after a short grace period.
    public func close() async {
        let (process, input) = state.withLock { state in
            state.isClosed = true
            defer { state.input = nil }
            return (state.process, state.input)
        }
        try? input?.close()
        guard let process else { return }
        for _ in 0..<20 where process.isRunning {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if process.isRunning { process.terminate() }
    }

    /// Waits until the server process exits and returns its status.
    public func waitForExit() async -> Int32? {
        guard let process = state.withLock({ $0.process }) else { return nil }
        while process.isRunning {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return process.terminationStatus
    }
}
#endif
