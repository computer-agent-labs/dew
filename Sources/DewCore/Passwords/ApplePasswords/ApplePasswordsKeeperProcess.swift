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

/// The keeper as a process of its own: Dew's executable started as `Dew --ap-keeper <socket>`, holding the helper's
/// pipes on its fds 3 (the helper's stdin) and 4 (its stdout) and Dew's line on fd 5.
public struct ApplePasswordsKeeperProcess: ApplePasswordsKeeping {
  public static let argument = "--ap-keeper"

  public let executable: URL
  public let socketPath: String

  public init(executable: URL, socketPath: String) {
    self.executable = executable
    self.socketPath = socketPath
  }

  /// Where the keeper of the Dew with `bundleID` listens: a folder of its own (0700) in the person's temporary folder,
  /// one per Dew (a test copy's apart from the person's Dew).
  public static func socketPath(bundleID: String) -> String {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(bundleID).passwords")
    return folder.appendingPathComponent("keeper").path
  }

  public func attach(stay: Bool) -> ApplePasswordsKeeperLink? {
    ApplePasswordsKeeperLink.attach(socketPath: socketPath, stay: stay)
  }

  public func handOver(_ transport: any ApplePasswordsTransport, session: ApplePasswordsSession,
                       stay: Bool) -> ApplePasswordsKeeperLink? {
    guard let process = transport as? ApplePasswordsProcessTransport else { return nil }
    var line: Int32?
    guard process.handOver({ input, output in
      line = spawn(helperInput: input, helperOutput: output)
      return line != nil
    }), let line else { return nil }
    return ApplePasswordsKeeperLink.handOver(line, session: session, stay: stay)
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
    let arguments = [executable.path, Self.argument, socketPath]
    var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let started = posix_spawn(&pid, executable.path, &actions, &attributes, &argv, environ)
    Darwin.close(pair[1])
    guard started == 0 else {
      Darwin.close(pair[0])
      return nil
    }
    return pair[0]
  }

  /// `Dew --ap-keeper <socket>`: runs the keeper and never returns. First thing in Dew's main, before AppKit or the
  /// engine start: the keeper is a plain process. Anything else returns at once.
  public static func runIfKeeper(arguments: [String] = CommandLine.arguments) {
    guard arguments.count == 3, arguments[1] == argument else { return }
    signal(SIGPIPE, SIG_IGN)
    let helper = ApplePasswordsPipeTransport(input: 3, output: 4)
    let keeper = ApplePasswordsKeeper(helper: helper, socketPath: arguments[2], accepts: { ApplePasswordsKeeperSigning.isDew($0) },
                                      onEnd: {
      helper.close()
      exit(0)
    })
    keeper.start(handOver: 5)
    dispatchMain()
  }
}
