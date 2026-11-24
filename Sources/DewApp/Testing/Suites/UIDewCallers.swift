#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Callers of the `dew` command line, as tests make them: a recognised agent's request straight to the handler, the
/// `dew` tool run as an agent runs it, this process as an identity's, and Dew's own key as a caller.
extension UISuites {
  /// `dew` as a recognised agent sends it: straight to the app's command handler, with the caller identity the socket
  /// would give (`DewCommands.caller`).
  /// `session`: the `DEW_SESSION` its environment would carry.
  @MainActor func dewAs(_ identity: AgentIdentity, _ commands: DewCommands, _ argv: [String],
                        client: String? = nil, session: String? = nil) async -> (status: Int32, json: Any?, stderr: String) {
    var request = DewRequest(argv: argv, cwd: NSTemporaryDirectory(), json: true, client: client)
    request.session = session
    request.sessionFromEnvironment = session == nil ? nil : true
    let response = await DewCommands.$caller.withValue(identity) { [request] in
      await commands.handle(request)
    }
    return (response.exitCode, try? JSONSerialization.jsonObject(with: Data(response.stdout.utf8), options: [.fragmentsAllowed]), response.stderr)
  }

  /// This process as an identity's process (its pid and start time), so it counts as still running.
  nonisolated static func thisProcess() -> AgentSession {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    _ = sysctl(&mib, 4, &info, &size, nil, 0)
    return AgentSession(pid: getpid(), started: TimeInterval(info.kp_proc.p_starttime.tv_sec))
  }

  /// Dew's own key as a caller (a `dew` run from its shell, its own Apple events), as the app works it out
  /// (`AgentIdentity.appKey`): bound to how this build is signed, ad hoc on a test Mac, a team's elsewhere.
  nonisolated static func ownAppKey() -> String {
    let own = ProcessRecord.AppBundle(path: Bundle.main.bundlePath, identifier: Bundle.main.bundleIdentifier, name: "Dew")
    let table = LiveProcessTable()
    return AgentIdentity.appKey(own, signer: table.signer(ofProcess: getpid(), started: table.process(getpid())?.started ?? 0))
  }

  /// The `dew` tool as an agent runs it, with environment variables of its own (`DEW_SESSION`).
  func agentDew(_ ctx: E2EContext, _ delegate: AppDelegate) async throws -> @MainActor ([String], [String: String]) async -> DewResult {
    let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL)
    try ctx.require(FileManager.default.isExecutableFile(atPath: tool.path), "the dew tool is in the app", tool.path)
    try await ctx.waitUntil("the dew socket listens", timeout: 5) { delegate.services?.commandLine?.isListening == true }
    let profile = delegate.options.resolvedUserDataDirectory.path
    return { args, env in
      await withCheckedContinuation { continuation in
        let process = Process()
        process.executableURL = tool
        process.arguments = ["--profile", profile, "--no-launch", "--json"] + args
        var environment = ProcessInfo.processInfo.environment
        environment["DEW_SESSION"] = nil
        environment.merge(env) { $1 }
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.terminationHandler = { p in
          let output = out.fileHandleForReading.readDataToEndOfFile()
          let error = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
          continuation.resume(returning: (p.terminationStatus, try? JSONSerialization.jsonObject(with: output, options: [.fragmentsAllowed]), error,
                                          String(decoding: output, as: UTF8.self)))
        }
        do { try process.run() } catch { continuation.resume(returning: (-1, nil, "\(error)", "")) }
      }
    }
  }
}
