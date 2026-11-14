import AppKit
import DewCore

// Helpers the suites the twin runs share with suites it leaves out (their files import SwiftUI): the same code as
// today's, here so those suites compile in the twin.
extension UISuites {

  /// Dew's own key as a caller (a `dew` run from its shell, its own Apple events), as the app works it out
  /// (`AgentIdentity.appKey`): bound to how this build is signed (UIAgentTests.swift's `ownAppKey`; UIAppleScriptTests
  /// uses it).
  nonisolated static func ownAppKey() -> String {
    let own = ProcessRecord.AppBundle(path: Bundle.main.bundlePath, identifier: Bundle.main.bundleIdentifier, name: "Dew")
    let table = LiveProcessTable()
    return AgentIdentity.appKey(own, signer: table.signer(ofProcess: getpid(), started: table.process(getpid())?.started ?? 0))
  }

  /// A `dew` run's result (UIDewCommandLineTests.swift's `DewResult`).
  typealias DewResult = (status: Int32, json: Any?, stderr: String, stdout: String)

  /// The `dew` tool as an agent runs it, with environment variables of its own (`DEW_SESSION`) (UIAgentTests.swift's
  /// `agentDew`; DewAgentTests uses it).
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


/// `ownAppKey` before the app key: helper versions shared by commits whose AgentIdentity has no `appKey` and whose
/// process table has no `signer` (nothing calls `ownAppKey` there) take these; the real ones win where they exist (a
/// type's own members over a protocol extension's).
private protocol OwnAppKeyFallback {}
extension AgentIdentity: OwnAppKeyFallback {}
extension LiveProcessTable: OwnAppKeyFallback {}
extension OwnAppKeyFallback {
  nonisolated static func appKey(_ app: ProcessRecord.AppBundle, signer: String?) -> String {
    "app:" + (app.identifier ?? app.path)
  }
  nonisolated func signer(ofProcess pid: Int32, started: TimeInterval) -> String? { nil }
}
