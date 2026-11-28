#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Foundation

// Shared by the crash note suite (UICrashNoteComebackTests) and Help's reports suite (UIReportsTests), so a suite the
// AppKit twin runs doesn't depend on one it still leaves out.
extension UISuites {
  /// A crash report in macOS's format with the fields `CrashReports` reads.
  static func crashReport(bundleID: String, appName: String, pid: Int32, launched: Date, boot: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS Z"
    let launch = f.string(from: launched), capture = f.string(from: launched.addingTimeInterval(600))
    let header = #"{"app_name":"\#(appName)","timestamp":"\#(capture)","bundleID":"\#(bundleID)","bug_type":"309"}"#
    return header + "\n{\n  \"uptime\" : 1000,\n  \"captureTime\" : \"\(capture)\",\n  \"pid\" : \(pid),\n  \"procLaunch\" : \"\(launch)\",\n  \"bootSessionUUID\" : \"\(boot)\",\n  \"threads\" : []\n}\n"
  }
}
