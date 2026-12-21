import Foundation

/// An extension's compiled list file watched for WebKit's writes: its folder (a file replaced or added there) and the file
/// itself (written in place), each as a dispatch source on the main queue. No polling: nothing runs until the file changes.
@MainActor
final class WebKitListFileWatch {
  private var sources: [DispatchSourceFileSystemObject] = []
  private let file: URL
  private var fileSource: DispatchSourceFileSystemObject?
  private var waiter: (token: Int, continuation: CheckedContinuation<Void, Never>)?
  /// The running wait's timeout, canceled when a change or `cancel()` ends the wait first.
  private var timer: Task<Void, Never>?
  private var nextToken = 0
  private var pending = false
  /// Called on each change seen.
  var onChange: (() -> Void)?
  /// Whether the folder is watched (it was there when the watch began): without it, a file WebKit adds goes unseen.
  var watchesFolder: Bool { !sources.isEmpty }

  init(folder: URL, file: URL) {
    self.file = file
    if let source = Self.source(folder, [.write], handler: { [weak self] in self?.changed(folder: true) }) { sources.append(source) }
    watchFile()
  }

  /// The file's own source, made again after it was replaced (a source follows the file it opened).
  private func watchFile() {
    fileSource?.cancel()
    fileSource = Self.source(file, [.write, .extend, .delete, .rename], handler: { [weak self] in self?.changed(folder: false) })
  }

  private static func source(_ url: URL, _ mask: DispatchSource.FileSystemEvent, handler: @escaping @MainActor () -> Void) -> DispatchSourceFileSystemObject? {
    let descriptor = open(url.path, O_EVTONLY)
    guard descriptor >= 0 else { return nil }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: mask, queue: .main)
    source.setEventHandler { MainActor.assumeIsolated { handler() } }
    source.setCancelHandler { close(descriptor) }
    source.resume()
    return source
  }

  private func changed(folder: Bool) {
    if folder || fileSource?.data.contains(.delete) == true || fileSource?.data.contains(.rename) == true { watchFile() }
    onChange?()
    if let waiter {
      self.waiter = nil
      timer?.cancel()
      waiter.continuation.resume()
    } else {
      pending = true
    }
  }

  /// Until the next change (one since the last call counts), or `timeout`.
  func next(timeout: Duration) async {
    if pending {
      pending = false
      return
    }
    nextToken += 1
    let token = nextToken
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      waiter = (token, continuation)
      timer = Task { @MainActor [weak self] in
        try? await Task.sleep(for: timeout)
        guard let self, let waiter = self.waiter, waiter.token == token else { return }
        self.waiter = nil
        waiter.continuation.resume()
      }
    }
  }

  func cancel() {
    for source in sources { source.cancel() }
    sources.removeAll()
    fileSource?.cancel()
    fileSource = nil
    onChange = nil
    timer?.cancel()
    if let waiter {
      self.waiter = nil
      waiter.continuation.resume()
    }
  }
}
