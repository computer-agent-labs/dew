import Darwin
import Foundation
import LightweightCodeRequirements
import Security

/// Apple Passwords stays connected after Dew quits ("Stay connected", on by default). Apple's helper keeps a pairing only
/// while it runs, and it runs only as long as something holds its pipes. So once Dew pairs, Dew hands the helper's pipes
/// and the pairing to a keeper: `Dew Passwords`, a small executable in Dew's bundle (`ApplePasswordsKeeperProcess`), a
/// plain process with no window and no Dock tile, listed under its own name, so a Dew that quit doesn't look as if it's
/// still running. Dew itself starts the helper and stays its parent, because macOS names the browser in its code panel
/// after the helper's parent. From then on Dew reaches the helper through the keeper (`ApplePasswordsKeeperLink`), and a
/// Dew opened later finds the keeper and goes on with the same pairing, with no code.
///
/// The keeper passes each message to the helper as it came and never reads it: only Dew and the helper have the key. It
/// takes the pairing only from the Dew it serves and answers only that Dew (`ApplePasswordsKeeperSigning`). It ends, and
/// the helper with it,
/// when the helper stops answering (Dew pairs again, never guesses), when Dew tells it to (another password manager
/// chosen, Disconnect), when it's told not to stay and Dew quits, when a Dew that speaks another version of this
/// exchange asks (after an update), when another keeper takes its socket, and at logout or restart.
public final class ApplePasswordsKeeper: @unchecked Sendable {
  private let helper: any ApplePasswordsTransport
  private let socketPath: String
  private let accepts: @Sendable (Int32) -> Bool
  private let onEnd: @Sendable () -> Void
  private let lock = NSLock()
  private var session: ApplePasswordsSession?
  private var stays = true
  private var lines = 0
  private var listener: Int32 = -1
  /// The socket file this keeper made, so it removes its own and never a newer keeper's.
  private var socketFile: (device: dev_t, inode: ino_t)?
  /// Watches the socket's folder for the file going (`watchSocket`).
  private var watcher: DispatchSourceFileSystemObject?
  private let watchQueue = DispatchQueue(label: "dew.applePasswords.keeper.socket")
  private var ended = false
  /// One message to the helper at a time.
  private let helperQueue = DispatchQueue(label: "dew.applePasswords.keeper.helper")
  /// This keeper's run: Dew's pairing goes with it (`ApplePasswordsTransport.run`), as it goes with the helper's.
  let run = Int.random(in: 1...Int(Int32.max))

  /// `accepts` checks each caller: the line the pairing is handed over on, and each line at `socketPath`. `onEnd` runs
  /// once, when the keeper ends: it closes the helper's pipes, and in the keeper's process exits.
  public init(helper: any ApplePasswordsTransport, socketPath: String, accepts: @escaping @Sendable (Int32) -> Bool,
              onEnd: @escaping @Sendable () -> Void) {
    self.helper = helper
    self.socketPath = socketPath
    self.accepts = accepts
    self.onEnd = onEnd
  }

  /// Serves Dew's line `fd`, whose first message hands over the pairing, then listens at `socketPath` for a Dew opened
  /// later. A line from anything but Dew, or a first message that isn't a hand-over, ends the keeper.
  public func start(handOver fd: Int32) {
    Thread.detachNewThread { [self] in
      // Only Dew hands a pairing over. Dew makes the line (a socket pair), so macOS names Dew as its other end; a
      // program that starts Dew's executable as a keeper on a line of its own is refused, so it never listens where
      // Dew's keeper does with a pairing it chose.
      guard accepts(fd), let first = ApplePasswordsKeeperWire.read(fd), first["op"] as? String == "handover",
            first["v"] as? Int == ApplePasswordsKeeperWire.version, let tid = first["tid"] as? String,
            let key = (first["key"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
        Darwin.close(fd)
        return end()
      }
      lock.withLock {
        session = ApplePasswordsSession(tid: tid, key: key)
        stays = first["stay"] as? Bool ?? true
        lines = 1
      }
      // Listening before the answer: a Dew opened right after finds it.
      listen()
      guard ApplePasswordsKeeperWire.write(["ok": true, "run": run], to: fd) else {
        Darwin.close(fd)
        return end()
      }
      serve(fd)
    }
  }

  /// Ends the keeper: no new lines, the socket goes, and `onEnd` closes the helper.
  public func end() {
    let (listener, watcher) = lock.withLock { () -> (Int32?, DispatchSourceFileSystemObject?) in
      guard !ended else { return (nil, nil) }
      ended = true
      defer {
        self.listener = -1
        self.watcher = nil
      }
      return (self.listener, self.watcher)
    }
    watcher?.cancel()
    guard let listener else { return }
    if listener >= 0 {
      removeOwnSocket()
      Darwin.shutdown(listener, SHUT_RDWR)
      Darwin.close(listener)
    }
    onEnd()
  }

  // MARK: Lines

  private func listen() {
    // A keeper left from before (its Dew couldn't reach it): it ends, so one helper keeps one pairing. Only one that is
    // Dew is told anything.
    if ApplePasswordsKeeperWire.isPrivateFolder(socketPath), let old = ApplePasswordsKeeperWire.connect(socketPath) {
      if accepts(old) {
        _ = ApplePasswordsKeeperWire.write(["op": "end"], to: old)
        _ = ApplePasswordsKeeperWire.read(old)
      }
      Darwin.close(old)
    }
    unlink(socketPath)
    guard ApplePasswordsKeeperWire.makePrivateFolder(socketPath) else { return }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0, var address = ApplePasswordsKeeperWire.address(socketPath) else { return }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    var info = stat()
    // Only the person's own processes may connect at all; the caller check then takes only Dew.
    guard bound == 0, chmod(socketPath, 0o600) == 0, Darwin.listen(fd, 8) == 0, stat(socketPath, &info) == 0 else {
      Darwin.close(fd)
      return
    }
    let open = lock.withLock { () -> Bool in
      guard !ended else { return false }
      listener = fd
      socketFile = (info.st_dev, info.st_ino)
      return true
    }
    guard open else {
      Darwin.close(fd)
      return removeOwnSocket(device: info.st_dev, inode: info.st_ino)
    }
    watchSocket(device: info.st_dev, inode: info.st_ino)
    Thread.detachNewThread { [self] in
      while true {
        let line = accept(fd, nil, nil)
        if line < 0 {
          if errno == EINTR || errno == ECONNABORTED { continue }
          return
        }
        guard accepts(line) else {
          Darwin.close(line)
          continue
        }
        let taken = lock.withLock { () -> Bool in
          guard !ended else { return false }
          lines += 1
          return true
        }
        guard taken else {
          Darwin.close(line)
          return
        }
        Thread.detachNewThread { [self] in serve(line) }
      }
    }
  }

  private func serve(_ fd: Int32) {
    while let message = ApplePasswordsKeeperWire.read(fd) {
      switch message["op"] as? String {
      case "hello":
        guard message["v"] as? Int == ApplePasswordsKeeperWire.version else {
          // Another version of Dew (an update): it pairs anew rather than this keeper guessing at its messages.
          _ = ApplePasswordsKeeperWire.write(["refused": "version", "v": ApplePasswordsKeeperWire.version], to: fd)
          Darwin.close(fd)
          return end()
        }
        guard let session = lock.withLock({ session }) else { break }
        _ = ApplePasswordsKeeperWire.write(["v": ApplePasswordsKeeperWire.version, "tid": session.tid,
                                            "key": session.key.base64EncodedString(), "run": run], to: fd)
      case "send":
        guard let sent = (message["msg"] as? String).flatMap({ Data(base64Encoded: $0) }) else { break }
        let replies = Set(message["replies"] as? [Int] ?? [])
        guard let reply = relay(sent, replies: replies) else {
          _ = ApplePasswordsKeeperWire.write(["failed": "notAnswering"], to: fd)
          Darwin.close(fd)
          return end()
        }
        _ = ApplePasswordsKeeperWire.write(["reply": reply.base64EncodedString()], to: fd)
      case "stay":
        lock.withLock { stays = message["stay"] as? Bool ?? true }
        _ = ApplePasswordsKeeperWire.write(["ok": true], to: fd)
      case "end":
        _ = ApplePasswordsKeeperWire.write(["ok": true], to: fd)
        Darwin.close(fd)
        return end()
      default:
        break
      }
    }
    Darwin.close(fd)
    // Dew quit (or let go): told not to stay, the keeper goes with the last Dew.
    let alone = lock.withLock { () -> Bool in
      lines -= 1
      return lines == 0 && !stays
    }
    if alone { end() }
  }

  /// The helper's reply to `message`; nil when it didn't answer.
  private func relay(_ message: Data, replies: Set<Int>) -> Data? {
    helperQueue.sync {
      let done = DispatchSemaphore(value: 0)
      let reply = Box()
      Task.detached { [helper] in
        reply.data = try? await helper.send(message, replies: replies)
        done.signal()
      }
      done.wait()
      return reply.data
    }
  }

  /// Ends the keeper once its socket file is gone or another's: a Dew that couldn't take this keeper for its own (it
  /// can't check it: an ad hoc build replaced by another) paired anew and started its keeper there, and this one is out
  /// of reach. One helper, one pairing.
  private func watchSocket(device: dev_t, inode: ino_t) {
    let folder = open((socketPath as NSString).deletingLastPathComponent, O_EVTONLY)
    guard folder >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: [.write, .delete, .rename],
                                                           queue: watchQueue)
    let check = { [weak self] in
      guard let self else { return }
      var info = stat()
      if stat(self.socketPath, &info) != 0 || info.st_dev != device || info.st_ino != inode { self.end() }
    }
    source.setEventHandler(handler: check)
    source.setCancelHandler { Darwin.close(folder) }
    let watching = lock.withLock { () -> Bool in
      guard !ended else { return false }
      watcher = source
      return true
    }
    source.resume()
    guard watching else { return source.cancel() }
    // Taken before the watch began.
    watchQueue.async(execute: check)
  }

  private func removeOwnSocket() {
    guard let file = lock.withLock({ socketFile }) else { return }
    removeOwnSocket(device: file.device, inode: file.inode)
  }

  private func removeOwnSocket(device: dev_t, inode: ino_t) {
    var info = stat()
    if stat(socketPath, &info) == 0, info.st_dev == device, info.st_ino == inode { unlink(socketPath) }
  }

  private final class Box: @unchecked Sendable {
    var data: Data?
  }
}

/// Who Dew and its keeper take each other for, checked both ways on the socket against the other process as it runs (its
/// audit token), by macOS's kernel, never by the file on disk, which an update replaces under a running keeper. The
/// keeper is signed as Dew's identifier and `.passwords` (`com.dewbrowser.macos.passwords`; a test copy's keeper carries
/// the test copy's), by Dew's team. The keeper takes only its Dew: Dew's identifier and team (a new build of it too, after
/// an update), with the browser passkey entitlement where the Dew that started it had it; with no team (ad hoc, as on
/// test machines), only the very code that started it. Dew takes only its keeper: Dew's identifier and `.passwords` by
/// Dew's team; with no team, the very code of the keeper in Dew's own bundle. Anything unsigned, another team's or
/// another app's is refused, and so is a Dew calling Dew or a keeper calling a keeper: a caller gets no pairing from a
/// keeper, and Dew asks nothing of it (a stand-in on the socket's path learns no site and hands Dew no login).
public struct ApplePasswordsKeeperSigning: Equatable, Sendable {
  /// The entitlement macOS's helper looks for in a browser.
  static let passkeyEntitlement = "com.apple.developer.web-browser.public-key-credential"

  public var identifier: String?
  public var teamID: String?
  /// The code directory's hash: one build's exact code.
  public var cdhash: Data?
  /// Signed with the browser passkey entitlement.
  public var passkeyBrowser: Bool

  public init(identifier: String?, teamID: String?, cdhash: Data?, passkeyBrowser: Bool = false) {
    self.identifier = identifier
    self.teamID = teamID
    self.cdhash = cdhash
    self.passkeyBrowser = passkeyBrowser
  }

  /// What a keeper is signed as, after its Dew's identifier.
  public static let keeperSuffix = ".passwords"

  /// Whether `other` is what this describes: the same identifier, and the same team (with no team, the same code); with
  /// the passkey entitlement where this has it. `requirement` asks the same of a running process.
  public func accepts(_ other: Self) -> Bool {
    guard let identifier, other.identifier == identifier, other.passkeyBrowser || !passkeyBrowser else { return false }
    if let teamID { return other.teamID == teamID }
    guard let cdhash else { return false }
    return other.cdhash == cdhash
  }

  /// What `accepts` asks, as macOS checks it against a running process, the entitlement aside (`peer`); nil when it
  /// takes no one.
  private var requirement: ProcessCodeRequirement? {
    guard let identifier else { return nil }
    if let teamID {
      return try? .allOf {
        ProcessCodeSigningFlags.isSuperset(of: [.isSigned, .isDynamicallyValid])
        SigningIdentifier(identifier)
        TeamIdentifier(teamID)
      }
    }
    guard let cdhash else { return nil }
    return try? .allOf {
      ProcessCodeSigningFlags.isSuperset(of: [.isSigned, .isDynamicallyValid])
      SigningIdentifier(identifier)
      CodeDirectoryHash(cdhash)
    }
  }

  /// The keeper of the Dew signed as this, what Dew takes for it: with no team, only the code `cdhash` (the keeper in
  /// Dew's bundle). It never has the passkey entitlement, so none is asked of it.
  public func keeper(cdhash: Data?) -> Self {
    Self(identifier: identifier.map { $0 + Self.keeperSuffix }, teamID: teamID, cdhash: cdhash, passkeyBrowser: false)
  }

  /// The Dew that the keeper signed as this serves, what the keeper takes: Dew's identifier and this team; with no team,
  /// only the code `cdhash` (the Dew that started it), and the passkey entitlement where that Dew had it. nil when this
  /// isn't signed as a keeper.
  public func dewServed(cdhash: Data?, passkeyBrowser: Bool) -> Self? {
    guard let identifier, identifier.hasSuffix(Self.keeperSuffix), identifier.count > Self.keeperSuffix.count else { return nil }
    return Self(identifier: String(identifier.dropLast(Self.keeperSuffix.count)), teamID: teamID, cdhash: cdhash,
                passkeyBrowser: passkeyBrowser)
  }

  /// This process's own signature; nil when it has none macOS can check. Read from its file, and taken only if this
  /// process as it runs is what the file says: after its file was replaced by another build, an ad hoc one is nil.
  public static func own() -> Self? {
    var code: SecCode?
    var file: SecStaticCode?
    var info: CFDictionary?
    let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &file) == errSecSuccess,
          let file, SecCodeCopySigningInformation(file, flags, &info) == errSecSuccess,
          let info = info as? [String: Any], let task = SecTaskCreateFromSelf(nil) else { return nil }
    let own = Self(identifier: info[kSecCodeInfoIdentifier as String] as? String,
                   teamID: info[kSecCodeInfoTeamIdentifier as String] as? String,
                   cdhash: info[kSecCodeInfoUnique as String] as? Data,
                   passkeyBrowser: hasPasskeyEntitlement(task))
    return task.satisfies(own.requirement) ? own : nil
  }

  /// Whether the process at the other end of `fd` is signed as `expected` (`accepts`), as it runs: macOS checks the
  /// process the line was made by, by its audit token, against what the kernel holds for it. Never when there's no
  /// `expected`.
  public static func peer(of fd: Int32, isSignedAs expected: Self?) -> Bool {
    guard let expected else { return false }
    var token = audit_token_t()
    var size = socklen_t(MemoryLayout<audit_token_t>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
          let task = SecTaskCreateWithAuditToken(nil, token) else { return false }
    return task.satisfies(expected.requirement) && (hasPasskeyEntitlement(task) || !expected.passkeyBrowser)
  }

  /// The code hash of the executable at `url` as signed on disk (the keeper in Dew's own bundle, which an ad hoc Dew
  /// takes only as that very code); nil when it isn't signed.
  public static func cdhash(ofCodeAt url: URL) -> Data? {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let info = info as? [String: Any] else { return nil }
    return info[kSecCodeInfoUnique as String] as? Data
  }

  private static func hasPasskeyEntitlement(_ task: SecTask) -> Bool {
    SecTaskCopyValueForEntitlement(task, passkeyEntitlement as CFString, nil) as? Bool == true
  }
}

private extension SecTask {
  func satisfies(_ requirement: ProcessCodeRequirement?) -> Bool {
    guard let requirement else { return false }
    return (try? SecTaskValidateForRequirement(task: self, requirement: requirement)) == true
  }
}

/// Dew's line to a keeper (`ApplePasswordsKeeper`): the helper through it, with the pairing the keeper holds. Its `run`
/// is the keeper's while the line holds; once the keeper ends or the line breaks there's none, and the pairing made with
/// it is over (`ApplePasswordsClient`): Dew pairs again.
public final class ApplePasswordsKeeperLink: ApplePasswordsTransport, @unchecked Sendable {
  public let session: ApplePasswordsSession
  private let fd: Int32
  private let keeperRun: Int
  private let lock = NSLock()
  private var open = true
  /// One message at a time, off Swift's own threads: the line is read blocking.
  private let queue = DispatchQueue(label: "dew.applePasswords.keeperLink")

  private init(fd: Int32, session: ApplePasswordsSession, run: Int) {
    self.fd = fd
    self.session = session
    keeperRun = run
    ApplePasswordsKeeperWire.setTimeout(fd, seconds: Self.wait)
  }

  deinit { Darwin.close(fd) }

  /// Dew's end `fd` of a keeper just started: hands it the pairing, and whether it should stay after Dew quits. nil
  /// (the line is closed): it didn't take it.
  public static func handOver(_ fd: Int32, session: ApplePasswordsSession, stay: Bool) -> ApplePasswordsKeeperLink? {
    // The keeper's process has to start first: give it time.
    ApplePasswordsKeeperWire.setTimeout(fd, seconds: 10)
    guard ApplePasswordsKeeperWire.write(["op": "handover", "v": ApplePasswordsKeeperWire.version, "tid": session.tid,
                                          "key": session.key.base64EncodedString(), "stay": stay], to: fd),
          let reply = ApplePasswordsKeeperWire.read(fd), reply["ok"] as? Bool == true, let run = reply["run"] as? Int else {
      Darwin.close(fd)
      return nil
    }
    return ApplePasswordsKeeperLink(fd: fd, session: session, run: run)
  }

  /// The keeper at `socketPath`, if one is there and answers: its pairing, and whether it should stay after Dew quits.
  /// nil: none, it isn't Dew's keeper, it refused this caller, or it speaks another version (it ends: Dew pairs anew).
  /// `trusts` checks the keeper before Dew says anything to it (`ApplePasswordsKeeperSigning.keeper`).
  public static func attach(socketPath: String, stay: Bool, trusts: (Int32) -> Bool) -> ApplePasswordsKeeperLink? {
    guard ApplePasswordsKeeperWire.isPrivateFolder(socketPath),
          let fd = ApplePasswordsKeeperWire.connect(socketPath) else { return nil }
    ApplePasswordsKeeperWire.setTimeout(fd, seconds: 5)
    guard trusts(fd), ApplePasswordsKeeperWire.write(["op": "hello", "v": ApplePasswordsKeeperWire.version], to: fd),
          let reply = ApplePasswordsKeeperWire.read(fd), reply["v"] as? Int == ApplePasswordsKeeperWire.version,
          let tid = reply["tid"] as? String, let key = (reply["key"] as? String).flatMap({ Data(base64Encoded: $0) }),
          let run = reply["run"] as? Int,
          ApplePasswordsKeeperWire.write(["op": "stay", "stay": stay], to: fd),
          ApplePasswordsKeeperWire.read(fd)?["ok"] as? Bool == true else {
      Darwin.close(fd)
      return nil
    }
    return ApplePasswordsKeeperLink(fd: fd, session: ApplePasswordsSession(tid: tid, key: key), run: run)
  }

  public var run: Int? { lock.withLock { open ? keeperRun : nil } }

  /// How long the line waits for the keeper: longer than the keeper waits for the helper (60 s), so a keeper that hangs
  /// is a line that broke. A save waits as long as the helper does for it, and as long again.
  private static let wait = 90

  public func send(_ message: Data, replies: Set<Int>) async throws -> Data {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
      queue.async { [self] in
        let saves = HelperPipe.waitsOnPanel(replies)
        if saves { ApplePasswordsKeeperWire.setTimeout(fd, seconds: Int(HelperPipe.panelWait.components.seconds) + Self.wait) }
        defer { if saves { ApplePasswordsKeeperWire.setTimeout(fd, seconds: Self.wait) } }
        guard run != nil,
              ApplePasswordsKeeperWire.write(["op": "send", "msg": message.base64EncodedString(), "replies": Array(replies)],
                                             to: fd),
              let answer = ApplePasswordsKeeperWire.read(fd),
              let reply = (answer["reply"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
          // The keeper ended (the helper stopped answering), or the line broke: this pairing is over.
          letGo()
          return done.resume(throwing: ApplePasswordsHelperFailure.notAnswering)
        }
        done.resume(returning: reply)
      }
    }
  }

  /// Whether the keeper stays after Dew quits ("Stay connected").
  public func setStay(_ stay: Bool) {
    queue.async { [self] in
      guard run != nil, ApplePasswordsKeeperWire.write(["op": "stay", "stay": stay], to: fd),
            ApplePasswordsKeeperWire.read(fd)?["ok"] as? Bool == true else { return letGo() }
    }
  }

  /// Ends the keeper, and the helper and the pairing with it.
  public func end() {
    queue.async { [self] in
      if run != nil, ApplePasswordsKeeperWire.write(["op": "end"], to: fd) { _ = ApplePasswordsKeeperWire.read(fd) }
      letGo()
    }
  }

  /// Lets go of the keeper without ending it, after anything still being sent: Dew quitting. Told not to stay, the
  /// keeper then ends.
  public func close() {
    queue.async { [self] in letGo() }
  }

  /// The line is done with: closed for both sides at once.
  private func letGo() {
    let wasOpen = lock.withLock { () -> Bool in
      defer { open = false }
      return open
    }
    if wasOpen { Darwin.shutdown(fd, SHUT_RDWR) }
  }
}

/// How the keeper and Dew talk: each message a 4-byte little-endian length and then its JSON, as with the helper.
enum ApplePasswordsKeeperWire {
  /// This exchange's version. A keeper asked by a Dew with another ends, and that Dew pairs anew.
  static let version = 1
  /// Larger than any message: a relayed helper message (at most 1 MB) grows by a third as base64.
  static let largest = 2 << 20

  static func write(_ object: [String: Any], to fd: Int32) -> Bool {
    guard let body = try? JSONSerialization.data(withJSONObject: object) else { return false }
    var frame = withUnsafeBytes(of: UInt32(body.count).littleEndian) { Data($0) }
    frame.append(body)
    return frame.withUnsafeBytes { bytes in
      var sent = 0
      while sent < bytes.count {
        let n = Darwin.send(fd, bytes.baseAddress! + sent, bytes.count - sent, 0)
        if n < 0, errno == EINTR { continue }
        guard n > 0 else { return false }
        sent += n
      }
      return true
    }
  }

  /// The next message; nil when the line closed, timed out or carried something else.
  static func read(_ fd: Int32) -> [String: Any]? {
    guard let head = read(fd, count: 4) else { return nil }
    let length = head.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
    guard length <= largest, let body = read(fd, count: length) else { return nil }
    return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
  }

  private static func read(_ fd: Int32, count: Int) -> Data? {
    var data = Data(count: count)
    var got = 0
    while got < count {
      let n = data.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, count - got, 0) }
      if n < 0, errno == EINTR { continue }
      guard n > 0 else { return nil }
      got += n
    }
    return data
  }

  static func address(_ path: String) -> sockaddr_un? {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return address
  }

  /// A line to the keeper at `path`; nil when none listens there.
  static func connect(_ path: String) -> Int32? {
    guard var address = address(path) else { return nil }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else {
      Darwin.close(fd)
      return nil
    }
    return fd
  }

  /// The socket's folder, made if it's missing: the person's own, 0700, not a link. False: it isn't (someone else's or
  /// opened to others), and no keeper listens there.
  static func makePrivateFolder(_ socketPath: String) -> Bool {
    let folder = (socketPath as NSString).deletingLastPathComponent
    if mkdir(folder, 0o700) != 0, errno != EEXIST { return false }
    return isPrivateFolder(socketPath)
  }

  /// Whether the socket's folder is the person's own and nobody else's: owned by them, 0700, not a link.
  static func isPrivateFolder(_ socketPath: String) -> Bool {
    var info = stat()
    let folder = (socketPath as NSString).deletingLastPathComponent
    guard lstat(folder, &info) == 0 else { return false }
    return info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) && info.st_uid == getuid() && info.st_mode & 0o777 == 0o700
  }

  static func setTimeout(_ fd: Int32, seconds: Int) {
    var time = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
  }
}
