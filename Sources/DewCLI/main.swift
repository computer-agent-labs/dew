import AppKit
import Darwin
import Foundation

// `dew`: drives a running Dew from the command line. A thin pipe: the arguments go to the app over
// its profile's socket (`DewWire`) and the app does the work and says what to print. Only finding the app, starting it
// in the background, and installing this tool on the PATH happen here.

let usage = """
  usage: dew [--profile DIR] [--json] [--timeout SECONDS] <command> [arguments]

  Drives Dew from the command line, once Settings › Advanced › "Control Dew from the command line" is on. Every
  runs in the app; while Dew is running, `dew help` lists them all.

    dew launch [--foreground]   start Dew (behind the app you're using unless --foreground) and wait until it's ready
    dew install [DIR] [--force] put `dew` on your PATH (a link in /usr/local/bin, else ~/.local/bin); --force replaces
                                a different `dew` already there
    dew where                   the app, profile and socket this dew talks to

  Options:
    --profile DIR     a profile other than the app's own (a dev instance: build/dev-app/<name>); also DEW_PROFILE
    --app PATH        the Dew.app to start (default: the one this dew is in, else the installed Dew)
    --json            machine-readable output
    --timeout S       how long to wait for an answer (default 120)
    --no-launch       don't start Dew when it isn't running
  """

func fail(_ message: String, code: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data(("dew: " + message + "\n").utf8))
  exit(code)
}

// MARK: Options

var args = Array(CommandLine.arguments.dropFirst())
var profileOption = ProcessInfo.processInfo.environment["DEW_PROFILE"].flatMap { $0.isEmpty ? nil : $0 }
var appOption: String?
var json = false
var timeout: TimeInterval = 120
var noLaunch = false

/// A `--timeout`'s seconds, or the usage error.
func seconds(_ text: String) -> TimeInterval {
  guard let value = TimeInterval(text), value.isFinite, value > 0, value <= 86_400 else { fail("--timeout needs a number of seconds, up to a day", code: 2) }
  return value
}

/// The tool's own options count wherever they are, up to a `--` (`dew launch --profile DIR` mustn't start the user's real
/// Dew); everything else goes to the app untouched. A `--timeout` after the command is the command's, and the tool waits
/// longer than it.
var commandArgs: [String] = []
var plainText = false
var index = 0
while index < args.count {
  let arg = args[index]
  func value() -> String {
    if let eq = arg.firstIndex(of: "=") { return String(arg[arg.index(after: eq)...]) }
    index += 1
    guard index < args.count else { fail("\(arg) needs a value", code: 2) }
    return args[index]
  }
  if plainText {
    commandArgs.append(arg)
  } else if arg == "--" {
    plainText = true
    commandArgs.append(arg)
  } else if arg == "--profile" || arg.hasPrefix("--profile=") {
    profileOption = value()
  } else if arg == "--app" || arg.hasPrefix("--app=") {
    appOption = value()
  } else if arg == "--timeout" || arg.hasPrefix("--timeout=") {
    let given = value()
    if commandArgs.isEmpty {
      timeout = seconds(given)
    } else {
      timeout = max(timeout, seconds(given) + 10)
      commandArgs += ["--timeout", given]
    }
  } else if arg == "--json" {
    json = true
  } else if arg == "--no-launch" {
    noLaunch = true
  } else if commandArgs.isEmpty, arg == "-h" || arg == "--help" {
    commandArgs = ["help"]
  } else if commandArgs.isEmpty, arg == "--version" {
    commandArgs = ["version"]
  } else {
    commandArgs.append(arg)
  }
  index += 1
}
// `picked --wait` waits for the person (5 minutes unless its own --timeout says, which the loop above covers).
if commandArgs.first == "picked", commandArgs.contains(where: { $0 == "--wait" || $0 == "--pick" }), !commandArgs.contains("--timeout") {
  timeout = max(timeout, 310)
}

// MARK: The app and its profile

@MainActor func expand(_ path: String) -> URL {
  let expanded = (path as NSString).expandingTildeInPath
  let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded)
    : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(expanded)
  return url.standardizedFileURL
}

/// The Dew.app this tool is inside (`Dew.app/Contents/Helpers/dew`, also through a link on the PATH).
@MainActor func enclosingApp() -> URL? {
  guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
  let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  return app.pathExtension == "app" ? app : nil
}

let appURL: URL? = appOption.map(expand) ?? enclosingApp()
  ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: DewWire.productionBundleIdentifier)
let bundleID = appURL.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? DewWire.productionBundleIdentifier

/// A dev instance folder (`build/dev-app/<name>`) means its `profile` folder.
@MainActor func resolveProfile(_ path: String) -> URL {
  let url = expand(path)
  let inner = url.appendingPathComponent("profile", isDirectory: true)
  var isDirectory: ObjCBool = false
  if !FileManager.default.fileExists(atPath: url.appendingPathComponent(DewWire.socketName).path),
     FileManager.default.fileExists(atPath: inner.path, isDirectory: &isDirectory), isDirectory.boolValue {
    return inner
  }
  return url
}

let usesDefaultProfile = profileOption == nil
let profile = profileOption.map(resolveProfile) ?? DewWire.defaultProfile(bundleIdentifier: bundleID)
let socketPath = DewWire.socketPath(forProfile: profile)

/// The pid of the Dew that holds the profile (`ProfileLock` writes it into `Dew.lock`), if it's alive. Only read:
/// taking the lock, even briefly, could make a Dew that's starting think another copy has it.
@MainActor func runningPID() -> pid_t? {
  guard let text = try? String(contentsOf: profile.appendingPathComponent("Dew.lock"), encoding: .utf8),
        let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return nil }
  guard kill(pid, 0) == 0 || errno == EPERM else { return nil }
  // A reused pid: the lock is only still held while that process is a Dew.
  guard let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier?.hasPrefix(DewWire.productionBundleIdentifier) == true
  else { return nil }
  return pid
}

// MARK: Socket

@MainActor func connectSocket() -> Int32? {
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { return nil }
  guard DewWire.withAddress(of: socketPath, { connect(fd, $0, $1) }) == 0 else { close(fd); return nil }
  var noSigPipe: Int32 = 1
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
  return fd
}

@MainActor func send(_ request: DewRequest, over fd: Int32) -> DewResponse {
  var data = (try? JSONEncoder().encode(request)) ?? Data()
  data.append(0x0A)
  let written = data.withUnsafeBytes { buffer -> Bool in
    var offset = 0
    while offset < buffer.count {
      let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
      if n <= 0 { return false }
      offset += n
    }
    return true
  }
  guard written else { fail("couldn't send the command to Dew (\(String(cString: strerror(errno))))") }
  // Zero in both means no timeout at all.
  let whole = timeout.rounded(.down)
  var tv = timeval(tv_sec: Int(whole), tv_usec: max(Int32((timeout - whole) * 1_000_000), whole == 0 ? 1000 : 0))
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
  var received = Data()
  var buffer = [UInt8](repeating: 0, count: 64 * 1024)
  while true {
    let n = read(fd, &buffer, buffer.count)
    if n > 0 {
      received.append(contentsOf: buffer[0..<n])
      // Output while the command runs (`DewStream`) is printed as it comes; the answer is the last line.
      while let newline = received.firstIndex(of: 0x0A), let line = try? JSONDecoder().decode(DewStream.self, from: received[..<newline]) {
        if !line.stream.isEmpty {
          FileHandle.standardOutput.write(Data((line.stream.hasSuffix("\n") ? line.stream : line.stream + "\n").utf8))
        }
        received.removeSubrange(...newline)
      }
      continue
    }
    if n == 0 { break }
    if errno == EINTR { continue }
    if errno == EAGAIN || errno == EWOULDBLOCK { fail("Dew didn't answer within \(timeout) s (--timeout)") }
    fail("lost the connection to Dew (\(String(cString: strerror(errno))))")
  }
  guard let response = try? JSONDecoder().decode(DewResponse.self, from: received) else {
    fail("Dew closed the connection without an answer")
  }
  return response
}

// MARK: Starting Dew

@MainActor func launch(foreground: Bool) {
  guard let appURL else { fail("couldn't find Dew.app; pass --app /path/to/Dew.app") }
  var arguments = ["open"]
  if !foreground { arguments.append("-g") }
  if !usesDefaultProfile { arguments.append("-n") }
  arguments += ["-a", appURL.path, "--args"]
  if !foreground { arguments.append("--background") }
  if !usesDefaultProfile {
    try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    arguments += ["--user-data-dir=\(profile.path)", "--settings-in-profile"]
  }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = arguments
  do { try process.run() } catch { fail("couldn't start Dew: \(error.localizedDescription)") }
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { fail("couldn't start Dew (open exited \(process.terminationStatus))") }
}

let controlIsOffMessage = """
  Dew doesn't take commands from the command line yet. Open Dew and turn on Settings › Advanced › \
  "Control Dew from the command line", then try again.
  """

/// The profile's saved switch says no: there's no use starting Dew or waiting for it. Read, not asked of the app, so
/// this works with Dew closed. Another profile's settings are readable only when kept in its folder
/// (`--settings-in-profile`); unknown doesn't count as off.
@MainActor func commandLineControlIsOff() -> Bool {
  guard appURL != nil else { return false }
  if usesDefaultProfile {
    let stored = CFPreferencesCopyAppValue(DewWire.commandLineControlKey as CFString, bundleID as CFString) as? Bool
    return !DewWire.commandLineControlIsOn(stored: stored, bundleIdentifier: bundleID)
  }
  guard let data = try? Data(contentsOf: profile.appendingPathComponent("settings.plist")),
        let settings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
  return settings[DewWire.commandLineControlKey] as? Bool == false
}

/// Connects, starting Dew first when allowed; waits for it to listen.
@MainActor func connectOrLaunch(justLaunched: Bool = false) -> Int32 {
  if let fd = connectSocket() { return fd }
  if commandLineControlIsOff() { fail(controlIsOffMessage, code: 4) }
  let pid = runningPID()
  var launched = justLaunched
  if pid == nil && !launched {
    guard !noLaunch else { fail("Dew isn't running on \(profile.path) (--no-launch)", code: 3) }
    guard usesDefaultProfile else {
      fail("no Dew is running on \(profile.path). Start it (scripts/dev-app.sh for a dev instance, or dew launch --profile …)", code: 3)
    }
    launch(foreground: false)
    launched = true
  }
  // A Dew that is starting gets time to listen. After that the switch may be off (its saved value can't always be read,
  // or was changed just now), but that's not certain, so the message doesn't say it is.
  let upFor = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.launchDate }.map { Date().timeIntervalSince($0) } ?? 0
  let grace: TimeInterval = launched ? 45 : max(0, 15 - upFor)
  let started = Date()
  while Date().timeIntervalSince(started) < grace + 0.5 {
    if let fd = connectSocket() { return fd }
    usleep(100_000)
  }
  if launched && runningPID() == nil { fail("Dew didn't start (\(appURL?.path ?? "no app"))", code: 3) }
  fail("""
    Dew is running but isn't taking commands at \(socketPath). Check that Settings › Advanced › \
    "Control Dew from the command line" is on, then try again.
    """, code: 4)
}

// MARK: Local commands

@MainActor func install(_ arguments: [String]) -> Never {
  guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { fail("can't find this dew") }
  let directories = arguments.first { !$0.hasPrefix("--") }.map { [expand($0)] } ?? DewInstaller.defaultDirectories()
  let link: URL
  do {
    link = try DewInstaller.install(executable, into: directories, force: arguments.contains("--force"))
  } catch DewInstaller.Failure.notDews(let path) {
    fail("there's already a different dew at \(path). Move it, install somewhere else (dew install DIR), or replace it (dew install --force)")
  } catch {
    fail("\(error)")
  }
  print("\(link.path) → \(executable.path)")
  let directory = link.deletingLastPathComponent()
  if !DewInstaller.isOnPATH(directory, path: ProcessInfo.processInfo.environment["PATH"] ?? "") {
    print("\(directory.path) isn't on your PATH yet. Add this to your shell profile, then open a new terminal:")
    print("  \(DewInstaller.pathLine(for: directory))")
  }
  if commandLineControlIsOff() { print("Next: open Dew and turn on Settings › Advanced › \"Control Dew from the command line\".") }
  exit(0)
}

if let command = commandArgs.first, ["connect", "disconnect"].contains(command), connectInTerminal() { exit(0) }
if let command = commandArgs.first, cliExtras?.run(command) == true { exit(0) }

switch commandArgs.first {
case nil:
  print(usage)
  exit(0)
case "install":
  install(Array(commandArgs.dropFirst()))
case "where":
  print("app      \(appURL?.path ?? "not found")")
  print("profile  \(profile.path)")
  print("socket   \(socketPath)")
  print("running  \(runningPID().map { "yes (pid \($0))" } ?? "no")")
  exit(0)
case "launch":
  if let fd = connectSocket() { close(fd); print("Dew is already running."); exit(0) }
  let wasRunning = runningPID() != nil
  // With the switch off, Dew comes to the front: that's where it gets turned on.
  let isOff = commandLineControlIsOff()
  if !wasRunning { launch(foreground: isOff || commandArgs.contains("--foreground")) }
  if isOff { fail(controlIsOffMessage, code: 4) }
  close(connectOrLaunch(justLaunched: !wasRunning))
  print("Dew is running.")
  exit(0)
default:
  break
}

// Help never starts Dew: the full list, and a command's own `--help`, come from a Dew that's running. Without one, the
// tool's own usage says where to start.
let options = commandArgs.prefix { $0 != "--" }
if commandArgs.first == "help" || options.contains("--help") {
  guard let fd = connectSocket() else {
    print(usage)
    print(runningPID() == nil ? "\n  Dew isn't running, so that's the short list: `dew launch`, then `dew help`."
          : "\n  Dew isn't taking commands, so that's the short list: turn on Settings › Advanced › \"Control Dew from the command line\".")
    exit(0)
  }
  close(fd)
}

// A lone "-" stands for what's piped in (`echo 'document.title' | dew js -`).
// It's plain text whatever it starts with, so it goes after a `--`.
if let dash = commandArgs.prefix(while: { $0 != "--" }).firstIndex(of: "-"), isatty(STDIN_FILENO) == 0 {
  commandArgs.remove(at: dash)
  if !commandArgs.contains("--") { commandArgs.append("--") }
  commandArgs.append(String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self))
}

// `dew batch FILE`, or with no file what's piped in: the steps go to the app as text, read here, where the shell's
// access to the file is (Dew, an app, may be asked for permission to read from Documents or Desktop).
if commandArgs.first == "batch", !options.contains("--help") {
  var files: [Int] = []
  var at = 1
  while at < commandArgs.count, commandArgs[at] != "--" {
    let arg = commandArgs[at]
    if ["--timeout", "--max-chars", "--offset"].contains(arg) { at += 1 } else if arg == "-" || !arg.hasPrefix("-") { files.append(at) }
    at += 1
  }
  if files.count == 1, commandArgs[files[0]] != "-", !commandArgs.contains("--") {
    let file = expand(commandArgs[files[0]])
    guard let data = FileManager.default.contents(atPath: file.path) else { fail("can't read \(file.path)", code: 2) }
    commandArgs.remove(at: files[0])
    commandArgs += ["--", String(decoding: data, as: UTF8.self)]
  } else if files.isEmpty, !commandArgs.contains("--"), isatty(STDIN_FILENO) == 0 {
    commandArgs += ["--", String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)]
  }
}

let fd = connectOrLaunch()
let response = send(DewRequest(argv: commandArgs, cwd: FileManager.default.currentDirectoryPath, json: json, timeout: timeout), over: fd)
close(fd)
if !response.stdout.isEmpty {
  FileHandle.standardOutput.write(Data((response.stdout.hasSuffix("\n") ? response.stdout : response.stdout + "\n").utf8))
}
if !response.stderr.isEmpty {
  FileHandle.standardError.write(Data((response.stderr.hasSuffix("\n") ? response.stderr : response.stderr + "\n").utf8))
}
exit(response.exitCode)
