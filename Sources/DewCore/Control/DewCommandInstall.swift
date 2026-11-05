import Darwin
import Foundation
import Observation

/// Settings › Advanced's "dew command" row: whether the tool is on the PATH, and its Install button.
@MainActor
@Observable
public final class DewCommandInstall {
  public enum State: Equatable {
    case notInstalled
    /// `pathLine`: what to add to the shell profile, when the login shell's PATH lacks the link's folder. Nil too when
    /// that wasn't checked (`checkedPATH`): opening Settings doesn't run the user's shell, only the button does.
    case installed(link: URL, pathLine: String?, checkedPATH: Bool)
    case failed(String)
  }

  /// Where the button installs in an E2E run, instead of the user's own folders.
  public static var directoriesOverride: [URL]?

  public private(set) var state: State = .notInstalled
  public let tool: URL
  private let directories: [URL]
  private let loginPATH: @Sendable () async -> String?

  public init(tool: URL = DewInstaller.tool(inApp: Bundle.main.bundleURL), directories: [URL]? = nil,
              loginPATH: @escaping @Sendable () async -> String? = { await DewCommandInstall.loginShellPATH() }) {
    self.tool = tool
    self.directories = directories ?? Self.directoriesOverride ?? DewInstaller.defaultDirectories()
    self.loginPATH = loginPATH
    if let link = DewInstaller.installedLink(to: tool, in: self.directories) {
      state = .installed(link: link, pathLine: nil, checkedPATH: false)
    }
  }

  /// The link as it is now (`dew connect` from Settings may have made it). A PATH line already found stays.
  public func refresh() {
    guard let link = DewInstaller.installedLink(to: tool, in: Self.directoriesOverride ?? directories) else { return }
    if case .installed(let known, _, _) = state, known == link { return }
    state = .installed(link: link, pathLine: nil, checkedPATH: false)
  }

  /// This build has the tool in it (not previews or unit tests of the view).
  public var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: tool.path) }

  /// What to run in Terminal instead of the button.
  public var terminalCommand: String { "\(tool.path) install" }

  public func install() async {
    do {
      let link = try DewInstaller.install(tool, into: directories)
      let directory = link.deletingLastPathComponent()
      let path = await loginPATH()
      let onPath = path.map { DewInstaller.isOnPATH(directory, path: $0) } ?? false
      state = .installed(link: link, pathLine: onPath ? nil : DewInstaller.pathLine(for: directory), checkedPATH: true)
    } catch {
      let message = "\(error)"
      state = .failed(message.prefix(1).uppercased() + message.dropFirst() + ".")
    }
  }

  /// The PATH a new Terminal would have: the user's login shell asked once (its profile may set it; an app's own PATH
  /// is launchd's). Nil when the shell doesn't answer within 3 s.
  public nonisolated static func loginShellPATH() async -> String? {
    await loginShellVariables(["PATH"])?["PATH"]
  }

  /// `names` as a new Terminal would have them (`dew connect` in Settings reads where agents keep their settings this
  /// way). Output goes to a file: something a profile leaves running can't hold it open. Unset ones are left out.
  public nonisolated static func loginShellVariables(_ names: [String]) async -> [String: String]? {
    await Task.detached(priority: .utility) { () -> [String: String]? in
      let output = FileManager.default.temporaryDirectory.appendingPathComponent("dew-path-\(UUID().uuidString)")
      guard FileManager.default.createFile(atPath: output.path, contents: nil), let handle = try? FileHandle(forWritingTo: output) else { return nil }
      defer { try? FileManager.default.removeItem(at: output) }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
      let formats = names.map { _ in "%s" }.joined(separator: pathMarker)
      let values = names.map { "\"$\($0)\"" }.joined(separator: " ")
      process.arguments = ["-lic", "printf '\(pathMarker)\(formats)\(pathMarker)' \(values)"]
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = handle
      process.standardError = FileHandle.nullDevice
      do { try process.run() } catch { return nil }
      let pid = process.processIdentifier
      DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if process.isRunning { kill(pid, SIGKILL) } }
      process.waitUntilExit()
      try? handle.close()
      guard let found = parseVariables(String(decoding: (try? Data(contentsOf: output)) ?? Data(), as: UTF8.self), count: names.count) else { return nil }
      return Dictionary(uniqueKeysWithValues: zip(names, found).filter { !$0.1.isEmpty })
    }.value
  }

  private nonisolated static let pathMarker = "__DEW_PATH__"

  /// The PATH between the markers (a profile can print anything around it).
  nonisolated static func parsePATH(_ output: String) -> String? {
    parseVariables(output, count: 1)?.first
  }

  /// `count` values between the markers.
  nonisolated static func parseVariables(_ output: String, count: Int) -> [String]? {
    let parts = output.components(separatedBy: pathMarker)
    // Text a profile prints, the values, then more text: the values are the last `count` before the last marker.
    guard parts.count >= count + 2 else { return nil }
    return Array(parts[(parts.count - 1 - count)..<(parts.count - 1)])
  }
}
