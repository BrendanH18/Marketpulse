import Foundation

/// How a command that was started ended.
enum CommandOutcome {
  case exited(status: Int, output: Data, errors: Data)
  /// It was still running at the time limit, so it was stopped.
  case timedOut
}

/// Runs one command without holding a thread while it works: its output is read as it arrives, and
/// its exit is announced. All state belongs to `queue`.
///
/// The command is over when its own process exits. Everything it wrote is in the pipes by then, so
/// there's no need to wait for them to close, which never happens while something it started still
/// has them open.
final class CommandRunner: @unchecked Sendable {
  private let process: Process
  private let limit: TimeInterval
  /// On the shared pool, so however many commands run, they never add threads of their own.
  private let queue = DispatchQueue(label: "dev.marketpulse.command", target: .global(qos: .userInitiated))
  private let output = CommandOutput()
  private let errors = CommandOutput()
  /// Called once, then dropped.
  private var completion: ((CommandOutcome) -> Void)?
  /// The time limit passed, and the process was asked to stop.
  private var stopping = false

  private init(_ process: Process, limit: TimeInterval) {
    self.process = process
    self.limit = limit
  }

  /// Starts `process` and waits for it, for up to `limit` seconds the Mac is awake. `input`, when
  /// given, goes to its stdin, which is then closed. Throws only if it can't be started.
  static func run(_ process: Process, input: Data? = nil, limit: TimeInterval) async throws -> CommandOutcome {
    let runner = CommandRunner(process, limit: limit)
    return try await withCheckedThrowingContinuation { continuation in
      runner.queue.async {
        do {
          try runner.start(input: input)
          runner.completion = { continuation.resume(returning: $0) }
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// Nothing reads the pipes until the process is running, so one that can't start leaves nothing behind.
  private func start(input: Data?) throws {
    process.standardOutput = output.pipe
    process.standardError = errors.pipe
    let stdin = input.map { _ in Pipe() }
    if let stdin { process.standardInput = stdin }
    // Keeps the runner until the process exits. On `queue`, so never before `start` is done.
    process.terminationHandler = { _ in self.queue.async { self.exited() } }
    do {
      try process.run()
    } catch {
      process.terminationHandler = nil
      throw error
    }
    output.start(on: queue)
    errors.start(on: queue)
    if let stdin, let input { Self.send(input, to: stdin.fileHandleForWriting) }
    queue.asyncAfter(deadline: .now() + limit) { [weak self] in self?.stop() }
  }

  private static func send(_ input: Data, to writer: FileHandle) {
    #if canImport(Darwin)
      // A command that exits without reading must not kill the app with SIGPIPE.
      _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
    #endif
    DispatchQueue.global().async {
      try? writer.write(contentsOf: input)
      try? writer.close()
    }
  }

  private func exited() {
    process.terminationHandler = nil
    let status = Int(process.terminationStatus)
    // One that finished its work right at the limit did finish it.
    if stopping && !(process.terminationReason == .exit && status == 0) { return finish(.timedOut) }
    finish(.exited(status: status, output: output.rest(), errors: errors.rest()))
  }

  private func stop() {
    guard completion != nil else { return }
    stopping = true
    if process.isRunning { process.terminate() }
    queue.asyncAfter(deadline: .now() + 2) {
      guard self.completion != nil else { return }
      if self.process.isRunning { kill(self.process.processIdentifier, SIGKILL) }
      self.finish(.timedOut)
    }
  }

  private func finish(_ outcome: CommandOutcome) {
    output.close()
    errors.close()
    completion?(outcome)
    completion = nil
  }
}

/// One of a command's output pipes. Used on the runner's queue only.
private final class CommandOutput: @unchecked Sendable {
  let pipe = Pipe()
  private var data = Data()
  private var source: DispatchSourceRead?
  private var buffer = [UInt8](repeating: 0, count: 65_536)

  /// Keeps the pipe from filling up, which would stop the command until someone read it.
  func start(on queue: DispatchQueue) {
    let handle = pipe.fileHandleForReading
    let descriptor = handle.fileDescriptor
    _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
    // Once per call: one that never stops writing mustn't keep its time limit, also on `queue`, waiting.
    source.setEventHandler { [weak self] in _ = self?.take() }
    source.setCancelHandler { try? handle.close() }
    source.resume()
    self.source = source
  }

  /// Everything the command wrote, once it has exited.
  func rest() -> Data {
    while take() {}
    return data
  }

  func close() {
    source?.cancel()
    source = nil
  }

  /// Takes some of what's in the pipe now, without waiting for more. False once there's nothing to take.
  private func take() -> Bool {
    guard source != nil else { return false }
    let descriptor = pipe.fileHandleForReading.fileDescriptor
    let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
    if count > 0 {
      data.append(contentsOf: buffer[..<count])
      return true
    }
    if count < 0 { return errno == EINTR }
    close()  // no one has it open any more
    return false
  }
}
