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

  // UIDewCommandLineTests.swift's `dewTool` and `runDew` (UISendToAgentTests uses them).

  /// The tool in this app, ready to run: `dew --profile <this run's profile> --no-launch --json <args>`, its exit status
  /// and output (as JSON, and as it came: `--follow` prints lines before its answer; without `json`: no `--json`, and
  /// the output as a string); and a scratch folder it runs in (or `cwd`).
  func dewTool(_ ctx: E2EContext, _ delegate: AppDelegate, json: Bool = true, cwd: URL? = nil) async throws
    -> (run: @MainActor ([String]) async -> DewResult, scratch: URL) {
    let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL)
    try ctx.require(FileManager.default.isExecutableFile(atPath: tool.path), "the dew tool is in the app", tool.path)
    try await ctx.waitUntil("the dew socket listens", timeout: 5) { delegate.services?.commandLine?.isListening == true }
    let profile = delegate.options.resolvedUserDataDirectory.path
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    ctx.onCleanup { try? FileManager.default.removeItem(at: scratch) }
    return ({ args in
      let run = await Self.runDew(tool, ["--profile", profile, "--no-launch"] + (json ? ["--json"] : []) + args, in: cwd ?? scratch)
      let value: Any? = json ? try? JSONSerialization.jsonObject(with: Data(run.stdout.utf8), options: [.fragmentsAllowed])
                             : run.stdout.trimmingCharacters(in: .newlines)
      return (run.status, value, run.stderr, run.stdout)
    }, scratch)
  }

  typealias DewOutput = (status: Int32, stdout: String, stderr: String)

  /// Runs the tool with `args` in `folder`, `stdin` piped in when given (else nothing: an empty stdin). What it prints
  /// goes to files, not pipes, so a long answer can't fill a pipe and keep it from exiting.
  static func runDew(_ tool: URL, _ args: [String], in folder: URL, stdin: String? = nil) async -> DewOutput {
    let files = FileManager.default.temporaryDirectory.appendingPathComponent("dew-run-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    let outURL = files.appendingPathComponent("out"), errURL = files.appendingPathComponent("err"), inURL = files.appendingPathComponent("in")
    for url in [outURL, errURL] { FileManager.default.createFile(atPath: url.path, contents: nil) }
    FileManager.default.createFile(atPath: inURL.path, contents: Data((stdin ?? "").utf8))
    defer { try? FileManager.default.removeItem(at: files) }
    guard let out = try? FileHandle(forWritingTo: outURL), let err = try? FileHandle(forWritingTo: errURL),
          let input = try? FileHandle(forReadingFrom: inURL) else { return (-1, "", "couldn't make the tool's output files") }
    let status: Int32 = await withCheckedContinuation { continuation in
      let process = Process()
      process.executableURL = tool
      process.arguments = args
      process.currentDirectoryURL = folder
      process.standardOutput = out
      process.standardError = err
      process.standardInput = input
      process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
      do { try process.run() } catch { continuation.resume(returning: -1) }
    }
    try? out.close(); try? err.close(); try? input.close()
    return (status, (try? String(contentsOf: outURL, encoding: .utf8)) ?? "", (try? String(contentsOf: errURL, encoding: .utf8)) ?? "")
  }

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

