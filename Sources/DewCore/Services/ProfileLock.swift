import Darwin
import Foundation

/// Which copy of Dew owns a profile: an exclusive non-blocking `flock` on `Dew.lock` in the
/// profile folder, taken at launch before anything touches the profile and held until the process exits (the system
/// drops it then, crash or not). The owner writes its pid in the file. A second copy that finds it held starts nothing:
/// it shows the owner and quits (main.swift). A lock that can't be taken at all (a read-only folder, a filesystem
/// without flock) isn't another copy: the app runs as before, without it.
public final class ProfileLock: @unchecked Sendable {
  public static let fileName = "Dew.lock"

  public enum Outcome {
    /// This process owns the profile.
    case owned(ProfileLock)
    /// Another process holds the lock (its pid, as it wrote it, if readable).
    case heldElsewhere(pid: Int32?)
    /// The lock couldn't be taken (`errno`): not another copy.
    case unavailable(errno: Int32)
  }

  private let fd: Int32
  private init(fd: Int32) { self.fd = fd }
  deinit { close(fd) }

  /// Tries the profile's lock once, without waiting.
  public static func take(in directory: URL) -> Outcome {
    let path = directory.appendingPathComponent(fileName).path
    let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
    guard fd >= 0 else { return .unavailable(errno: errno) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      let code = errno
      defer { close(fd) }
      guard code == EWOULDBLOCK || code == EAGAIN else { return .unavailable(errno: code) }
      return .heldElsewhere(pid: ownerPID(fd))
    }
    // The owner's pid, for a second copy to show it.
    let pid = Array("\(getpid())\n".utf8)
    if ftruncate(fd, 0) == 0 { _ = pid.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) } }
    return .owned(ProfileLock(fd: fd))
  }

  private static func ownerPID(_ fd: Int32) -> Int32? {
    var buffer = [UInt8](repeating: 0, count: 32)
    let count = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
    guard count > 0 else { return nil }
    return Int32(String(decoding: buffer.prefix(count), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
  }

  nonisolated(unsafe) private static var held: [ProfileLock] = []

  /// Takes the profile's lock for the rest of the process's life.
  @MainActor
  public static func holdForLifetime(in directory: URL) -> Outcome {
    let outcome = take(in: directory)
    if case .owned(let lock) = outcome { held.append(lock) }
    return outcome
  }
}
