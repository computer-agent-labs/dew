import Foundation

/// How Dew reaches Apple's Passwords helper (`PasswordManagerBrowserExtensionHelper`, in Safari's part of macOS): one
/// message out, the reply back. `ApplePasswordsClient` speaks the helper's protocol over it; tests swap in a fake helper.
public protocol ApplePasswordsTransport: Sendable {
  /// Sends one message (JSON) and returns the first reply (JSON) whose `cmd` is one of `replies` (a reply without a
  /// `cmd` counts too). Others that come meanwhile are dropped, as the helper's own extension drops them.
  func send(_ message: Data, replies: Set<Int>) async throws -> Data
  /// Which run of the helper is up now (nil: none). Apple's helper keeps a pairing in its memory only, so a pairing
  /// works with the run that made it and no other: a helper started again ignores it.
  var run: Int? { get }
}

extension ApplePasswordsTransport {
  /// One run that never ends (a stand-in helper).
  public var run: Int? { 0 }
}

public enum ApplePasswordsHelperFailure: Error, Equatable, Sendable {
  /// macOS's manifest for the helper is missing or names no helper: Safari's part of macOS doesn't have it.
  case noHelper
  /// The helper couldn't start, quit, or didn't answer in time.
  case notAnswering
}

/// The helper as a process of Dew's own, talked to as Chrome talks to a native-messaging host: on its stdin and stdout,
/// each message a 4-byte little-endian length and then that many bytes of JSON. Its first argument is the caller's
/// origin. macOS starts it only for a parent its launch constraint accepts (a browser with Apple's passkey entitlement,
/// as Dew's release has, or one on Apple's list), so Dew's own process has to be the one starting it.
///
/// One process, started on the first message and kept while Dew runs, as Chrome keeps it while its extension is
/// connected: the helper keeps a pairing only as long as it runs (`run`). A process that quit is started again by the
/// next message, unpaired.
public final class ApplePasswordsProcessTransport: ApplePasswordsTransport, @unchecked Sendable {
  /// Where macOS puts the helper's manifest for Chrome (it installs it itself, with Safari's part of macOS).
  public static let manifestPath = "/Library/Google/Chrome/NativeMessagingHosts/com.apple.passwordmanager.json"
  /// The origin Dew gives as the helper's first argument. The helper answers any origin (checked on macOS 27.2) and
  /// names the browser in its code panel from its parent process, not from this.
  public static let origin = "dew://passwords/"

  /// The helper named by the manifest at `path`; nil when there's none, or it names none.
  public static func helper(manifest path: String = manifestPath) -> URL? {
    guard let data = FileManager.default.contents(atPath: path),
          let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let helper = manifest["path"] as? String, helper.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath: helper)
  }

  private let executable: () -> URL?
  private let arguments: [String]
  /// How long a reply may take. The helper waits on the person for some answers (Touch ID), so it's long.
  private let timeout: Duration
  private let lock = NSLock()
  private var process: Process?
  /// Processes started so far: the one running is run `runs`.
  private var runs = 0
  private var pipe: HelperPipe?
  /// One message at a time: each send waits for the one before it.
  private let queue = SendQueue()

  public init(executable: @escaping @Sendable () -> URL? = { helper() }, arguments: [String] = [origin],
              timeout: Duration = .seconds(60)) {
    self.executable = executable
    self.arguments = arguments
    self.timeout = timeout
  }

  deinit { stop() }

  public func send(_ message: Data, replies: Set<Int>) async throws -> Data {
    try await queue.next { [weak self] in
      guard let self else { throw ApplePasswordsHelperFailure.notAnswering }
      return try await self.exchange(message, replies: replies)
    }
  }

  public var run: Int? { lock.withLock { process?.isRunning == true ? runs : nil } }

  /// Quits the helper (the next message starts it again).
  public func stop() {
    let (process, pipe) = lock.withLock { () -> (Process?, HelperPipe?) in
      defer { self.process = nil; self.pipe = nil }
      return (self.process, self.pipe)
    }
    pipe?.reader.close()
    if let process, process.isRunning { process.terminate() }
  }

  /// Hands the running helper over (`ApplePasswordsKeeper`): `start` gets the helper's stdin (to write) and stdout (to
  /// read) and starts whatever takes them, and once it says they were taken, Dew lets go of both and of the helper, which
  /// runs on. Dew stays its parent, as macOS's code panel needs. False (Dew keeps it): no helper runs, or `start` didn't
  /// take it. Called with no message under way: Dew pairs or quits.
  public func handOver(_ start: (_ input: Int32, _ output: Int32) -> Bool) -> Bool {
    lock.withLock {
      guard let process, process.isRunning, let pipe,
            start(pipe.input.fileDescriptor, pipe.output.fileDescriptor) else { return false }
      process.terminationHandler = nil
      pipe.letGo()
      self.process = nil
      self.pipe = nil
      return true
    }
  }

  private func exchange(_ message: Data, replies: Set<Int>) async throws -> Data {
    let pipe = try running()
    switch await pipe.exchange(message, replies: replies, timeout: timeout) {
    case .reply(let reply): return reply
    // The helper quit: nothing to stop.
    case .closed: throw ApplePasswordsHelperFailure.notAnswering
    case .failed:
      stop()
      throw ApplePasswordsHelperFailure.notAnswering
    }
  }

  private func running() throws -> HelperPipe {
    try lock.withLock {
      if let process, process.isRunning, let pipe { return pipe }
      guard let url = executable() else { throw ApplePasswordsHelperFailure.noHelper }
      let process = Process()
      process.executableURL = url
      process.arguments = arguments
      let stdin = Pipe(), stdout = Pipe()
      process.standardInput = stdin
      process.standardOutput = stdout
      process.standardError = FileHandle.nullDevice
      // A write after the helper quit fails with EPIPE instead of a SIGPIPE that would end Dew.
      let pipe = HelperPipe(input: stdin.fileHandleForWriting, output: stdout.fileHandleForReading)
      process.terminationHandler = { [reader = pipe.reader] _ in reader.close() }
      do { try process.run() } catch { throw ApplePasswordsHelperFailure.notAnswering }
      self.process = process
      runs += 1
      self.pipe = pipe
      return pipe
    }
  }
}

/// A helper reached through pipes it was given rather than started: the keeper's (`ApplePasswordsKeeper`), on the
/// helper's stdin and stdout as Dew handed them over. One run, as long as the pipes hold.
public final class ApplePasswordsPipeTransport: ApplePasswordsTransport, @unchecked Sendable {
  private let pipe: HelperPipe
  private let timeout: Duration
  private let queue = SendQueue()

  /// Takes `input` (the helper's stdin, to write) and `output` (its stdout, to read) and closes them when done.
  public init(input: Int32, output: Int32, timeout: Duration = .seconds(60)) {
    pipe = HelperPipe(input: FileHandle(fileDescriptor: input, closeOnDealloc: true),
                      output: FileHandle(fileDescriptor: output, closeOnDealloc: true))
    self.timeout = timeout
  }

  public var run: Int? { pipe.reader.isClosed ? nil : 0 }

  public func send(_ message: Data, replies: Set<Int>) async throws -> Data {
    try await queue.next { [pipe, timeout] in
      guard case .reply(let reply) = await pipe.exchange(message, replies: replies, timeout: timeout) else {
        // Quit, broke its framing, or went quiet: a helper that doesn't answer once isn't trusted again.
        pipe.close()
        throw ApplePasswordsHelperFailure.notAnswering
      }
      return reply
    }
  }

  /// Closes both pipes: the helper reads the end of its input and quits.
  public func close() { pipe.close() }
}

/// One message at a time: each waits for the one before it.
private final class SendQueue: @unchecked Sendable {
  private let lock = NSLock()
  private var last: Task<Void, Never>?

  func next(_ body: @escaping @Sendable () async throws -> Data) async throws -> Data {
    let task = lock.withLock { () -> Task<Data, Error> in
      let previous = last
      let task = Task { () throws -> Data in
        await previous?.value
        return try await body()
      }
      last = Task { _ = try? await task.value }
      return task
    }
    return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
  }
}

/// A helper's two pipes: messages out on its stdin, whole replies read from its stdout as they arrive.
struct HelperPipe: Sendable {
  let input: FileHandle
  let output: FileHandle
  let reader = FrameReader()

  enum Outcome: Sendable {
    case reply(Data)
    /// The helper's output ended: it quit, or its framing broke.
    case closed
    /// The write failed, or no reply came in time.
    case failed
  }

  init(input: FileHandle, output: FileHandle) {
    self.input = input
    self.output = output
    // A write after the helper quit fails with EPIPE instead of a SIGPIPE that would end Dew.
    _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
    output.readabilityHandler = { [reader] handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
        reader.close()
      } else {
        reader.append(data)
      }
    }
  }

  /// What the helper answers a save with (`cmd 6`): it answers once the person has answered Apple's Save panel.
  static let saveReply = 6
  /// How long a save may take: the panel stays up until the person answers it, so a slow answer isn't a helper that
  /// stopped, and the pairing goes on. A helper that never answers is still let go of in the end.
  static let panelWait: Duration = .seconds(600)

  /// Whether a message waits on the person at Apple's panel: one answered with `saveReply`.
  static func waitsOnPanel(_ replies: Set<Int>) -> Bool { replies.contains(saveReply) }

  /// Sends `message` and returns the first reply whose `cmd` is one of `replies` (a reply without a `cmd` counts too),
  /// waiting `timeout`, or for a save, `panelWait`.
  func exchange(_ message: Data, replies: Set<Int>, timeout: Duration) async -> Outcome {
    let timeout = Self.waitsOnPanel(replies) ? max(timeout, Self.panelWait) : timeout
    reader.dropWaiting()
    var frame = withUnsafeBytes(of: UInt32(message.count).littleEndian) { Data($0) }
    frame.append(message)
    do { try input.write(contentsOf: frame) } catch { return .failed }
    let deadline = ContinuousClock.now + timeout
    while true {
      guard let reply = try? await reader.next(before: deadline) else { return reader.isClosed ? .closed : .failed }
      let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any]
      guard let object else { continue }
      if let cmd = (object["cmd"] as? NSNumber)?.intValue, !replies.contains(cmd) { continue }
      return .reply(reply)
    }
  }

  /// Stops reading and closes Dew's ends: once something else holds copies of them (the keeper), Dew's hold on the
  /// helper is gone, and the keeper's closing them is what the helper sees.
  func letGo() {
    output.readabilityHandler = nil
    try? input.close()
    try? output.close()
  }

  func close() {
    letGo()
    reader.close()
  }
}

/// The helper's replies as they arrive: bytes in, whole messages out.
final class FrameReader: @unchecked Sendable {
  /// Larger than any reply the helper sends; Chrome itself refuses a host's message over 1 MB.
  static let largest = 1 << 20

  private let lock = NSLock()
  private var buffer = Data()
  private var frames: [Data] = []
  private var waiter: CheckedContinuation<Data?, Never>?
  private var closed = false

  var isClosed: Bool { lock.withLock { closed } }

  func append(_ data: Data) {
    let (resume, frame) = lock.withLock { () -> (CheckedContinuation<Data?, Never>?, Data?) in
      buffer.append(data)
      while buffer.count >= 4 {
        let length = buffer.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard length <= Self.largest else {
          // Not the helper's framing: nothing after this can be read.
          closed = true
          buffer = Data()
          break
        }
        guard buffer.count >= 4 + length else { break }
        frames.append(Data(buffer.dropFirst(4).prefix(length)))
        buffer = Data(buffer.dropFirst(4 + length))
      }
      guard let waiter = waiter else { return (nil, nil) }
      if !frames.isEmpty {
        self.waiter = nil
        return (waiter, frames.removeFirst())
      }
      if closed {
        self.waiter = nil
        return (waiter, nil)
      }
      return (nil, nil)
    }
    resume?.resume(returning: frame)
  }

  func close() {
    let waiter = lock.withLock { () -> CheckedContinuation<Data?, Never>? in
      closed = true
      defer { self.waiter = nil }
      return frames.isEmpty ? self.waiter : nil
    }
    waiter?.resume(returning: nil)
  }

  /// Drops replies nobody asked for (a late one to an earlier message that timed out).
  func dropWaiting() { lock.withLock { frames.removeAll() } }

  /// The next whole message; nil when the helper quit or `deadline` passed first.
  func next(before deadline: ContinuousClock.Instant) async throws -> Data? {
    try await withThrowingTaskGroup(of: Data?.self) { group in
      group.addTask { await self.next() }
      group.addTask {
        try? await Task.sleep(until: deadline)
        return nil
      }
      let first = try await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  private func next() async -> Data? {
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
        let ready = lock.withLock { () -> (Bool, Data?) in
          if !frames.isEmpty { return (true, frames.removeFirst()) }
          if closed || Task.isCancelled { return (true, nil) }
          waiter = continuation
          return (false, nil)
        }
        if ready.0 { continuation.resume(returning: ready.1) }
      }
    } onCancel: {
      let waiter = lock.withLock { () -> CheckedContinuation<Data?, Never>? in
        defer { self.waiter = nil }
        return self.waiter
      }
      waiter?.resume(returning: nil)
    }
  }
}
