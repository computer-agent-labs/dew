import Foundation

/// How Dew reaches Apple's Passwords helper (`PasswordManagerBrowserExtensionHelper`, in Safari's part of macOS): one
/// message out, the reply back. `ApplePasswordsClient` speaks the helper's protocol over it; tests swap in a fake helper.
public protocol ApplePasswordsTransport: Sendable {
  /// Sends one message (JSON) and returns the first reply (JSON) whose `cmd` is one of `replies` (a reply without a
  /// `cmd` counts too). Others that come meanwhile are dropped, as the helper's own extension drops them.
  func send(_ message: Data, replies: Set<Int>) async throws -> Data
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
/// connected: the helper may keep a pairing only as long as it runs. A process that quit is started again by the next
/// message.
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
  private var input: FileHandle?
  private var reader: FrameReader?
  /// One message at a time: each send waits for the one before it.
  private var queue: Task<Void, Never>?

  public init(executable: @escaping @Sendable () -> URL? = { helper() }, arguments: [String] = [origin],
              timeout: Duration = .seconds(60)) {
    self.executable = executable
    self.arguments = arguments
    self.timeout = timeout
  }

  deinit { stop() }

  public func send(_ message: Data, replies: Set<Int>) async throws -> Data {
    let previous = lock.withLock { queue }
    let task = Task { [weak self] () throws -> Data in
      await previous?.value
      guard let self else { throw ApplePasswordsHelperFailure.notAnswering }
      return try await self.exchange(message, replies: replies)
    }
    lock.withLock { queue = Task { _ = try? await task.value } }
    return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
  }

  /// Quits the helper (the next message starts it again).
  public func stop() {
    let (process, reader) = lock.withLock { () -> (Process?, FrameReader?) in
      defer { self.process = nil; input = nil; self.reader = nil }
      return (self.process, self.reader)
    }
    reader?.close()
    if let process, process.isRunning { process.terminate() }
  }

  private func exchange(_ message: Data, replies: Set<Int>) async throws -> Data {
    let (input, reader) = try running()
    reader.dropWaiting()
    var frame = withUnsafeBytes(of: UInt32(message.count).littleEndian) { Data($0) }
    frame.append(message)
    do { try input.write(contentsOf: frame) } catch {
      stop()
      throw ApplePasswordsHelperFailure.notAnswering
    }
    let deadline = ContinuousClock.now + timeout
    while true {
      guard let reply = try await reader.next(before: deadline) else {
        if !reader.isClosed { stop() }
        throw ApplePasswordsHelperFailure.notAnswering
      }
      let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any]
      guard let object else { continue }
      if let cmd = (object["cmd"] as? NSNumber)?.intValue, !replies.contains(cmd) { continue }
      return reply
    }
  }

  private func running() throws -> (FileHandle, FrameReader) {
    try lock.withLock {
      if let process, process.isRunning, let input, let reader { return (input, reader) }
      guard let url = executable() else { throw ApplePasswordsHelperFailure.noHelper }
      let process = Process()
      process.executableURL = url
      process.arguments = arguments
      let stdin = Pipe(), stdout = Pipe()
      process.standardInput = stdin
      process.standardOutput = stdout
      process.standardError = FileHandle.nullDevice
      // A write after the helper quit fails with EPIPE instead of a SIGPIPE that would end Dew.
      _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
      let reader = FrameReader()
      stdout.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        if data.isEmpty {
          handle.readabilityHandler = nil
          reader.close()
        } else {
          reader.append(data)
        }
      }
      process.terminationHandler = { _ in reader.close() }
      do { try process.run() } catch { throw ApplePasswordsHelperFailure.notAnswering }
      self.process = process
      input = stdin.fileHandleForWriting
      self.reader = reader
      return (stdin.fileHandleForWriting, reader)
    }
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
