#if os(macOS) || os(Linux)
public import Foundation
import Synchronization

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
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        let standardError = standardError
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else if let standardError {
                standardError(String(decoding: data, as: UTF8.self))
            }
        }
        process.terminationHandler = { _ in
            continuation.finish()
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
        let reader = output.fileHandleForReading
        continuation.onTermination = { _ in
            reader.readabilityHandler = nil
        }
        return stream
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
