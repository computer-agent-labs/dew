#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Foundation

/// What keeps an object alive, for the E2E account switch's leak check (`AppDelegate.switchAccountData`).
enum E2ELeakTrace {
  /// `leaks --traceTree` for each address (automated runs with the mock engine only: it stops the app while it reads
  /// it, and it can't read a heap Chromium's allocator has taken over).
  static func referenceTrace(_ addresses: [String]) -> String {
    var out: [String] = []
    for address in addresses {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/leaks")
      process.arguments = ["\(getpid())", "--traceTree=\(address)"]
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      guard (try? process.run()) != nil else { continue }
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      out.append("=== \(address)")
      out += String(decoding: data, as: UTF8.self).split(separator: "\n")
        .filter { !$0.contains("PartitionAlloc") && !$0.contains("dlopen") }
        .map { $0.replacingOccurrences(of: #""[^"]*""#, with: "\"…\"", options: .regularExpression) }.prefix(300)
    }
    return out.joined(separator: "\n")
  }
}
