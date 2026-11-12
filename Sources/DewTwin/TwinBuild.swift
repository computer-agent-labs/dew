/// The AppKit twin of Dew: this build's app has no SwiftUI. Shared code that must tell the two
/// apart reads this (in today's app the same name is false, TwinBuild+Today.swift... not needed yet).
enum TwinBuild {
  static let isTwin = true
}
