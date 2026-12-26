import Foundation

/// One external program from start to end. Waits through events instead of blocking threads:
/// the system has few of them, and running out would freeze every later command.
final class ProcessRun: @unchecked Sendable {
    struct Result: Sendable {
        var status: Int32
        var output: Data
        var errors: Data
    }

    /// A program left in the background by a hook may keep the pipes open for hours.
    private static let pipeGrace = DispatchTimeInterval.milliseconds(500)
    private static let killDelay = DispatchTimeInterval.seconds(5)

    // Everything below is only touched on `queue`.
    private let queue = DispatchQueue(label: "VOTkraken.process", qos: .userInitiated)
    private let process: Process
    private let input: Data?
    private let outputLimit: Int?
    private let onErrorOutput: (@Sendable (Data) -> Void)?
    private var continuation: CheckedContinuation<Result, any Error>?
    private var output = Data(), errors = Data()
    private var readers: [Int32: DispatchSourceRead] = [:]
    private var writer: DispatchSourceWrite?
    private var isStarted = false, isCancelled = false, hasExited = false

    init(_ process: Process, input: Data?, outputLimit: Int?, onErrorOutput: (@Sendable (Data) -> Void)?) {
        self.process = process
        self.input = input
        self.outputLimit = outputLimit
        self.onErrorOutput = onErrorOutput
    }

    /// Throws `CancellationError` once the program has ended after being cancelled.
    func result() async throws -> Result {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { self.start(continuation) }
            }
        } onCancel: {
            queue.async { self.cancel() }
        }
    }

    private func start(_ continuation: CheckedContinuation<Result, any Error>) {
        guard !isCancelled else { return continuation.resume(throwing: CancellationError()) }
        let stdout = Pipe(), stderr = Pipe(), stdin = input.map { _ in Pipe() }
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = stdin ?? FileHandle.nullDevice
        process.terminationHandler = { [queue] _ in queue.async { self.exited() } }
        do { try process.run() } catch {
            process.terminationHandler = nil
            return continuation.resume(throwing: error)
        }
        isStarted = true
        self.continuation = continuation
        read(stdout.fileHandleForReading) { self.output += $0 }
        read(stderr.fileHandleForReading) {
            self.errors += $0
            self.onErrorOutput?($0)
        }
        if let input, let handle = stdin?.fileHandleForWriting { write(input, to: handle) }
    }

    // MARK: Pipes

    private func read(_ handle: FileHandle, _ receive: @escaping (Data) -> Void) {
        let file = handle.fileDescriptor
        _ = fcntl(file, F_SETFL, fcntl(file, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: file, queue: queue)
        source.setEventHandler { [unowned self] in
            if !self.drain(file, receive) { self.close(file) }
        }
        // The handle owns the descriptor, which must outlive the source.
        source.setCancelHandler { try? handle.close() }
        readers[file] = source
        drains[file] = { [unowned self] in _ = self.drain(file, receive) }
        source.resume()
    }

    private var drains: [Int32: () -> Void] = [:]

    /// Takes what is there now. Returns false at the end of the pipe.
    private func drain(_ file: Int32, _ receive: (Data) -> Void) -> Bool {
        withUnsafeTemporaryAllocation(byteCount: 65_536, alignment: 1) { buffer in
            while true {
                let count = Darwin.read(file, buffer.baseAddress, buffer.count)
                if count > 0 {
                    receive(Data(buffer[..<count]))
                    if let outputLimit, output.count >= outputLimit {
                        // Enough: the rest would only fill the memory.
                        if process.isRunning { process.terminate() }
                        return false
                    }
                } else if count == 0 {
                    return false
                } else if errno != EINTR {
                    return errno == EAGAIN
                }
            }
        }
    }

    private func close(_ file: Int32) {
        drains[file] = nil
        readers.removeValue(forKey: file)?.cancel()
        finishIfDone()
    }

    private func write(_ data: Data, to handle: FileHandle) {
        let file = handle.fileDescriptor
        // If git exits early, get EPIPE instead of a SIGPIPE that kills the app.
        _ = fcntl(file, F_SETNOSIGPIPE, 1)
        _ = fcntl(file, F_SETFL, fcntl(file, F_GETFL) | O_NONBLOCK)
        var sent = 0
        let source = DispatchSource.makeWriteSource(fileDescriptor: file, queue: queue)
        source.setEventHandler { [unowned self] in
            data.withUnsafeBytes { bytes in
                while sent < bytes.count {
                    let count = Darwin.write(file, bytes.baseAddress! + sent, bytes.count - sent)
                    if count > 0 { sent += count } else if errno == EAGAIN { return } else if errno != EINTR { break }
                }
                self.stopWriting()
            }
        }
        source.setCancelHandler { try? handle.close() }
        writer = source
        source.resume()
    }

    private func stopWriting() {
        writer?.cancel()
        writer = nil
    }

    // MARK: Ending

    private func exited() {
        hasExited = true
        stopWriting()
        finishIfDone()
        guard continuation != nil else { return }
        queue.asyncAfter(deadline: .now() + Self.pipeGrace) { self.stopWaitingForPipes() }
    }

    private func stopWaitingForPipes() {
        guard continuation != nil else { return }
        for drain in drains.values { drain() }
        for file in Array(readers.keys) { close(file) }
    }

    private func finishIfDone() {
        guard hasExited, readers.isEmpty, let continuation else { return }
        self.continuation = nil
        process.terminationHandler = nil
        if isCancelled {
            continuation.resume(throwing: CancellationError())
        } else {
            continuation.resume(returning: Result(status: process.terminationStatus, output: output, errors: errors))
        }
    }

    private func cancel() {
        isCancelled = true
        guard isStarted, !hasExited else { return }
        // SIGTERM lets git remove its lock files and partial clones.
        process.terminate()
        queue.asyncAfter(deadline: .now() + Self.killDelay) {
            if !self.hasExited { kill(self.process.processIdentifier, SIGKILL) }
        }
    }
}

/// Lets only some tasks through at a time; the others wait in order.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var free: Int
    private var nextID = 0
    private var waiting: [(id: Int, continuation: CheckedContinuation<Void, any Error>)] = []
    private var cancelled: Set<Int> = []

    init(_ limit: Int) { free = limit }

    func enter() async throws {
        let id = lock.withLock { nextID += 1; return nextID }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let answer: Swift.Result<Void, any Error>? = lock.withLock {
                    if cancelled.remove(id) != nil { return .failure(CancellationError()) }
                    if free > 0 { free -= 1; return .success(()) }
                    waiting.append((id, continuation))
                    return nil
                }
                if let answer { continuation.resume(with: answer) }
            }
        } onCancel: {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                if let index = waiting.firstIndex(where: { $0.id == id }) { return waiting.remove(at: index).continuation }
                // Cancelled before it got in line, or after it went through; `leave` forgets the second case.
                cancelled.insert(id)
                return nil
            }
            continuation?.resume(throwing: CancellationError())
        }
        lock.withLock { _ = cancelled.remove(id) }
    }

    func leave() {
        let next = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            if waiting.isEmpty { free += 1; return nil }
            return waiting.removeFirst().continuation
        }
        next?.resume()
    }
}
