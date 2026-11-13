import AppKit
import Darwin
import Foundation
import Security

/// The Mac's running processes, for `AgentIdentity.resolve`: libproc for the parent, path and start time, the kernel's
/// argument list (`KERN_PROCARGS2`, readable for the user's own processes), the app bundle from the path (LaunchServices'
/// when the kernel gives no path), and the running code's signature.
public struct LiveProcessTable: ProcessTable {
  public init() {}

  public func process(_ pid: Int32) -> ProcessRecord? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    let started = TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    let identified = Self.identify(path: length > 0 ? String(cString: buffer) : "") { Self.runningApp(pid) }
    return ProcessRecord(pid: pid, parent: Int32(info.pbi_ppid), path: identified.path, arguments: Self.arguments(of: pid),
                         started: started, app: identified.app)
  }

  /// What LaunchServices knows of a running app (`NSRunningApplication`), never what the process says of itself.
  struct RunningApp: Equatable {
    var bundleURL: URL
    var bundleIdentifier: String?
    var name: String?
    var executableURL: URL?
  }

  static func runningApp(_ pid: Int32) -> RunningApp? {
    guard let app = NSRunningApplication(processIdentifier: pid), let bundle = app.bundleURL else { return nil }
    return RunningApp(bundleURL: bundle, bundleIdentifier: app.bundleIdentifier, name: app.localizedName, executableURL: app.executableURL)
  }

  /// A process's executable and app: from the kernel's path; when that's empty or doesn't lead to an app (on the Mac
  /// host the Dew app itself has now and then come out with no app from it), from LaunchServices' record of the app,
  /// which a tool or a shell doesn't have; with neither path nor record, none, and the process can't be told
  /// (`ProcessRecord.path`). A record whose bundle is no `.app` is none: macOS records a tool that sends Apple events
  /// or uses AppKit too, with its executable as its "bundle" (`/usr/bin/osascript`, Raycast's Node at
  /// `…/NodeJS/…/bin/node` named "Raycast Helper (Extensions)"), and taking it would name that tool, not the app that
  /// ran it.
  static func identify(path: String, running: () -> RunningApp?) -> (path: String, app: ProcessRecord.AppBundle?) {
    if let app = app(containing: path) { return (path, app) }
    guard let running = running(), running.bundleURL.pathExtension.lowercased() == "app" else { return (path, nil) }
    let executable = path.isEmpty ? running.executableURL?.path ?? "" : path
    let bundle = running.bundleURL.path
    let name = running.name ?? ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
    return (executable, app(containing: executable) ?? ProcessRecord.AppBundle(path: bundle, identifier: running.bundleIdentifier, name: name))
  }

  public func signingTeam(ofProcess pid: Int32) -> String? {
    var code: SecCode?
    guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code,
          SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let info = info as? [String: Any] else { return nil }
    return info[kSecCodeInfoTeamIdentifier as String] as? String
  }

  /// `argv` from the kernel: argc, the executable's path, padding, then the arguments, each ending in a NUL.
  static func arguments(of pid: Int32) -> [String] {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return [] }
    let argc = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    var index = MemoryLayout<Int32>.size
    while index < size, bytes[index] != 0 { index += 1 }  // the executable's path
    while index < size, bytes[index] == 0 { index += 1 }  // padding
    var arguments: [String] = []
    while index < size, arguments.count < argc {
      let start = index
      while index < size, bytes[index] != 0 { index += 1 }
      arguments.append(String(decoding: bytes[start..<index], as: UTF8.self))
      index += 1
    }
    return arguments
  }

  /// The app an executable runs as: the outermost `.app` in its path, when the executable is an app's own (in an
  /// `.app/Contents/MacOS/`, which takes in helper apps such as `Cursor Helper (Plugin).app` inside Cursor's). A tool
  /// that an app carries elsewhere (`Dew.app/Contents/Helpers/dew`, a CLI in `Contents/Resources`) isn't the app
  /// running: what ran it is.
  static func app(containing path: String) -> ProcessRecord.AppBundle? {
    let path = (path as NSString).standardizingPath
    guard let executable = path.range(of: ".app/Contents/MacOS/", options: .backwards),
          !path[executable.upperBound...].contains("/"), let range = path.range(of: ".app/") else { return nil }
    let appPath = String(path[..<range.lowerBound]) + ".app"
    let bundle = Bundle(path: appPath)
    let info = bundle?.infoDictionary
    let name = info?["CFBundleDisplayName"] as? String ?? info?["CFBundleName"] as? String
      ?? ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension
    return ProcessRecord.AppBundle(path: appPath, identifier: bundle?.bundleIdentifier, name: name)
  }
}
