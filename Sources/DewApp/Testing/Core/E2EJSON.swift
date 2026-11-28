#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Foundation

/// Loosely-typed JSON value for assertions on page results (`window.__result`) and fixture-server reports.
enum JSONValue: Equatable, Sendable, CustomStringConvertible {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  init(any: Any?) {
    switch any {
    case nil, is NSNull: self = .null
    case let n as NSNumber:
      if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) } else { self = .number(n.doubleValue) }
    case let s as String: self = .string(s)
    case let a as [Any]: self = .array(a.map { JSONValue(any: $0) })
    case let d as [String: Any]: self = .object(d.mapValues { JSONValue(any: $0) })
    default: self = .string(String(describing: any!))
    }
  }

  /// Parses a JSON document (fragments allowed). nil / empty input → `.null`.
  static func parse(_ text: String?) -> JSONValue {
    guard let text, !text.isEmpty, let data = text.data(using: .utf8) else { return .null }
    guard let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return .string(text) }
    return JSONValue(any: obj)
  }

  static func parse(_ data: Data?) -> JSONValue {
    guard let data, let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return .null }
    return JSONValue(any: obj)
  }

  subscript(key: String) -> JSONValue {
    if case .object(let d) = self { return d[key] ?? .null }
    return .null
  }
  subscript(index: Int) -> JSONValue {
    if case .array(let a) = self, a.indices.contains(index) { return a[index] }
    return .null
  }
  /// Dotted path lookup: "stats.bytesReceived", "tracks.0.label".
  func at(_ path: String) -> JSONValue {
    path.split(separator: ".").reduce(self) { v, k in Int(k).map { v[$0] } ?? v[String(k)] }
  }

  var isNull: Bool { self == .null }
  var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
  var double: Double? { if case .number(let n) = self { return n }; return nil }
  var int: Int? { double.map { Int($0) } }
  var string: String? { if case .string(let s) = self { return s }; return nil }
  var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
  var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
  /// JavaScript-style truthiness.
  var truthy: Bool {
    switch self {
    case .null: return false
    case .bool(let b): return b
    case .number(let n): return n != 0 && !n.isNaN
    case .string(let s): return !s.isEmpty
    case .array, .object: return true
    }
  }

  var description: String {
    switch self {
    case .null: return "null"
    case .bool(let b): return b ? "true" : "false"
    case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
    case .string(let s): return "\"\(s)\""
    case .array(let a): return "[" + a.map(\.description).joined(separator: ",") + "]"
    case .object(let o): return "{" + o.keys.sorted().map { "\"\($0)\":\(o[$0]!.description)" }.joined(separator: ",") + "}"
    }
  }

  /// Compact description truncated for logs/assertion details.
  func brief(_ limit: Int = 300) -> String {
    let d = description
    return d.count > limit ? String(d.prefix(limit)) + "…" : d
  }
}
