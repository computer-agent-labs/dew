import Darwin
import Foundation

/// How the store keeps a pairing past Dew's quit (`ApplePasswordsKeeper`). Tests use an in-process one, and none in a
/// test run's app.
public protocol ApplePasswordsKeeping: Sendable {
  /// The keeper a Dew that quit left, if there is one: a line to it, with its pairing.
  func attach(stay: Bool) -> ApplePasswordsKeeperLink?
  /// A new keeper for the helper `transport` runs, paired as `session`: a line to it. nil: Dew keeps the helper.
  func handOver(_ transport: any ApplePasswordsTransport, session: ApplePasswordsSession, stay: Bool) -> ApplePasswordsKeeperLink?
}

/// The keeper as a process of its own: `Dew Passwords`, a small executable in Dew's bundle (Contents/Helpers) built from
/// the keeper's files alone, so Activity Monitor lists it under its own name rather than as a second Dew. Started as
/// `Dew Passwords --ap-keeper <socket> <Dew's code hash>`, holding the helper's pipes on its fds 3 (the helper's stdin)
/// and 4 (its stdout) and Dew's line on fd 5. Its own signature says which Dew it serves, and with no team the code hash
/// does (`ApplePasswordsKeeperSigning.dewServed`).
public struct ApplePasswordsKeeperProcess: ApplePasswordsKeeping {
  public static let argument = "--ap-keeper"
  /// The keeper's executable, in Contents/Helpers: the name Activity Monitor shows for it.
  public static let executableName = "Dew Passwords"

  /// The keeper's executable (`executable(inApp:)`).
  public let executable: URL
  public let socketPath: String

  public init(executable: URL, socketPath: String) {
    self.executable = executable
    self.socketPath = socketPath
  }

  /// The keeper in the Dew at `app`.
  public static func executable(inApp app: URL) -> URL {
    app.appendingPathComponent("Contents/Helpers", isDirectory: true).appendingPathComponent(executableName)
  }

  /// What this Dew takes for its keeper: its own signature's keeper, and with no team the code of the keeper here.
  private var expectedKeeper: ApplePasswordsKeeperSigning? {
    guard let own = ApplePasswordsKeeperSigning.own() else { return nil }
    return own.keeper(cdhash: own.teamID == nil ? ApplePasswordsKeeperSigning.cdhash(ofCodeAt: executable) : nil)
  }

  /// Where the keeper of the Dew with `bundleID` listens: a folder of its own (0700) in the person's temporary folder,
  /// one per Dew (a test copy's apart from the person's Dew).
  public static func socketPath(bundleID: String) -> String {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(bundleID).passwords")
    return folder.appendingPathComponent("keeper").path
  }

  public func attach(stay: Bool) -> ApplePasswordsKeeperLink? {
    let expected = expectedKeeper
    return ApplePasswordsKeeperLink.attach(socketPath: socketPath, stay: stay,
                                           trusts: { ApplePasswordsKeeperSigning.peer(of: $0, isSignedAs: expected) })
  }

  public func handOver(_ transport: any ApplePasswordsTransport, session: ApplePasswordsSession,
                       stay: Bool) -> ApplePasswordsKeeperLink? {
    guard let process = transport as? ApplePasswordsProcessTransport else { return nil }
    var link: ApplePasswordsKeeperLink?
    // Dew lets go of the helper only once the keeper took the pairing: a keeper that refuses it (one signed for another
    // Dew) ends with its copies of the pipes, and the helper and the pairing stay Dew's, with no keeper.
    guard process.handOver({ input, output in
      guard let line = spawn(helperInput: input, helperOutput: output) else { return false }
      link = ApplePasswordsKeeperLink.handOver(line, session: session, stay: stay)
      return link != nil
    }) else { return nil }
    return link
  }

  /// Starts the keeper with copies of the helper's pipes; Dew's end of its line. Nothing else of Dew's goes with it.
  private func spawn(helperInput: Int32, helperOutput: Int32) -> Int32? {
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return nil }
    var on: Int32 = 1
    setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }
    for fd: Int32 in 0...2 { posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0) }
    posix_spawn_file_actions_adddup2(&actions, helperInput, 3)
    posix_spawn_file_actions_adddup2(&actions, helperOutput, 4)
    posix_spawn_file_actions_adddup2(&actions, pair[1], 5)
    // Only what's named above reaches it; its own session, so nothing sent to Dew's process group reaches it.
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID))
    let own = ApplePasswordsKeeperSigning.own()
    let arguments = [executable.path, Self.argument, socketPath, own?.cdhash.map(Self.hex) ?? "-"]
    var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let started = posix_spawn(&pid, executable.path, &actions, &attributes, &argv, environ)
    Darwin.close(pair[1])
    guard started == 0 else {
      Darwin.close(pair[0])
      return nil
    }
    // The keeper is Dew's child (Dew stays the helper's parent, and so the keeper's): one that ends while Dew runs (it
    // refused the hand-over, or Dew disconnected) is collected, so no zombie stays until Dew quits.
    let child = pid
    Thread.detachNewThread {
      var status: Int32 = 0
      while waitpid(child, &status, 0) == -1 && errno == EINTR {}
    }
    return pair[0]
  }

  /// The Dew the keeper signed as `own`, started with `arguments`, serves (`ApplePasswordsKeeperSigning.dewServed`);
  /// nil when they aren't a keeper's, or it isn't signed as one.
  public static func dewServed(by own: ApplePasswordsKeeperSigning?, arguments: [String]) -> ApplePasswordsKeeperSigning? {
    guard arguments.count == 4, arguments[1] == argument else { return nil }
    return own?.dewServed(cdhash: data(hex: arguments[3]))
  }

  /// `Dew Passwords --ap-keeper <socket> <code hash>`: runs the keeper and never returns; it answers only the Dew it
  /// serves (`dewServed`). Anything else returns at once.
  public static func runIfKeeper(arguments: [String] = CommandLine.arguments) {
    guard arguments.count == 4, arguments[1] == argument else { return }
    signal(SIGPIPE, SIG_IGN)
    let dew = dewServed(by: ApplePasswordsKeeperSigning.own(), arguments: arguments)
    let helper = ApplePasswordsPipeTransport(input: 3, output: 4)
    let keeper = ApplePasswordsKeeper(helper: helper, socketPath: arguments[2],
                                      accepts: { ApplePasswordsKeeperSigning.peer(of: $0, isSignedAs: dew) },
                                      onEnd: {
      helper.close()
      exit(0)
    })
    keeper.start(handOver: 5)
    dispatchMain()
  }

  private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

  private static func data(hex: String) -> Data? {
    guard hex.count.isMultiple(of: 2), !hex.isEmpty else { return nil }
    var out = Data(capacity: hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
      out.append(byte)
      index = next
    }
    return out
  }
}
