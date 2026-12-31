import Foundation
import JavaScriptCore
import WebKit

/// Running a script's text in a WebKit page without `eval`, which a page's Content Security Policy can refuse in its own
/// world (and which a page can replace there). JavaScriptCore's parser reads the text first and runs none of it.
@MainActor
enum WebKitScriptSource {
  /// `source` as the one expression it is, else nil. It reads the text as an async arrow's body, as the page will await
  /// it, inside brackets no runner's wrapper uses, so text that would close a wrapper isn't one. Text that a program
  /// reads as a statement of another kind (`function`, `class`, a block) isn't one either: it runs as that.
  static func expression(_ source: String) -> String? {
    var expression = source.trimmingCharacters(in: .whitespacesAndNewlines)
    if expression.hasSuffix(";") { expression.removeLast() }
    guard !expression.isEmpty, expression.range(of: statementStart, options: .regularExpression) == nil,
          check("async () => [(\n\(expression)\n)]", saying: false) == nil else { return nil }
    return expression
  }

  /// What the parser says is wrong with `program` as a script, or nil when it's one.
  static func parses(_ program: String) -> String? { check(program, saying: true) }

  /// nil when `program` parses; else what's wrong with it, or just "SyntaxError" unless `saying` (no error object made).
  /// A check that fails costs a few milliseconds in the app (microseconds outside it), so statements cost that more than
  /// an expression.
  private static func check(_ program: String, saying: Bool) -> String? {
    let parser = Self.parser ?? JSGlobalContextCreate(nil)
    Self.parser = parser
    let text = Array(program.utf16)
    let script = JSStringCreateWithCharacters(text, text.count)
    defer { JSStringRelease(script) }
    guard saying else { return JSCheckScriptSyntax(parser, script, nil, 0, nil) ? nil : "SyntaxError" }
    var exception: JSValueRef?
    if JSCheckScriptSyntax(parser, script, nil, 0, &exception) { return nil }
    guard let exception, let message = JSValueToStringCopy(parser, exception, nil) else { return "SyntaxError" }
    defer { JSStringRelease(message) }
    return JSStringCopyCFString(nil, message) as String
  }
  private static var parser: JSGlobalContextRef?

  /// A program's first words that make it something other than an expression: a declaration or a block. Comments first.
  private static let statementStart = #"^(?:\s++|//[^\n]*+|/\*(?:[^*]++|\*(?!/))*+\*/)*+(?:\{|function\b|class\b|async\s+function\b|let\s*\[)"#

  /// `'use strict'; ` when `source` starts with its directive (after any comments), for a runner that puts its own text first.
  static func strictPrefix(_ source: String) -> String {
    let directive = #"^(?:\s++|//[^\n]*+|/\*(?:[^*]++|\*(?!/))*+\*/)*+(["'])use strict\1"#
    return source.range(of: directive, options: .regularExpression) == nil ? "" : "'use strict'; "
  }

  /// The exception WebKit reports for a script that threw `message`, for one refused before it ran.
  static func exception(_ message: String) -> Error {
    NSError(domain: WKError.errorDomain, code: WKError.javaScriptExceptionOccurred.rawValue,
            userInfo: ["WKJavaScriptExceptionMessage": message, NSLocalizedDescriptionKey: "A JavaScript exception occurred"])
  }

  /// `script` in `world`'s main frame, answering its value's JSON as `JSON.stringify` gives it (nil for undefined), or
  /// throwing what it threw. An expression is an async function's body, awaited. Anything else is a program in a block:
  /// its `let`, `const` and `class` names stay in it, so it can run again, and its `var` names are the page's. Outside
  /// strict mode its function names are too, as an indirect `eval` leaves both; a strict one's stay in the block, where
  /// strict `eval` would keep its `var` names as well. A program isn't awaited, and WebKit can't hand over a promise, a
  /// function or an element: one that ends in any of them throws `Unreturnable` (WebKit doesn't say which). An object it
  /// can't copy either (a `DOMRect`, a `Symbol`) comes back as nil, or null in a list, as `undefined` does.
  static func evaluate(_ script: String, in world: WKContentWorld, of webView: WKWebView) async throws -> String? {
    if let expression = expression(script) {
      let body = "const v = await (\n\(expression)\n);\nreturn v === undefined ? null : JSON.stringify(v);"
      return try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: world) as? String
    }
    do {
      return json(try await program(script, in: world, of: webView))
    } catch let error as WKError where error.code == .javaScriptResultTypeIsUnsupported {
      throw Unreturnable()
    }
  }

  /// Statements that ended in a value WebKit can't hand over (a promise, a function, an element). They ran, so the
  /// message says so: running them again would do it all twice.
  struct Unreturnable: Error, CustomStringConvertible {
    var description: String {
      "the script ran, but one of several statements can't hand back a promise, a function or an element on a WebKit "
        + "page; to get its answer, write it as one expression, such as (async () => { ... })()"
    }
  }

  /// `script` as a program in a block in `world`'s main frame: its last statement's value as WebKit hands it over (nil
  /// for undefined), or `WKError.javaScriptResultTypeIsUnsupported` for one that can't come back (a promise, a node).
  static func program(_ script: String, in world: WKContentWorld, of webView: WKWebView) async throws -> Any? {
    // A program that parses alone is one block inside the braces: it can't close them and run outside.
    if let error = parses(script) { throw exception(error) }
    return try await webView.evaluateJavaScript("\(strictPrefix(script)){\n\(script)\n}", in: nil, contentWorld: world)
  }

  private static let dateFormat: ISO8601DateFormatter = {
    let format = ISO8601DateFormatter()
    format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return format
  }()

  /// A program's value, as WebKit hands it over, in JSON (nil for undefined, or for a list or an object holding
  /// something JSON can't say).
  static func json(_ value: Any?) -> String? {
    guard let value else { return nil }
    func plain(_ value: Any) -> Any {
      switch value {
      case let date as Date: return Self.dateFormat.string(from: date)  // as JSON.stringify gives a Date
      case let number as NSNumber where !number.doubleValue.isFinite: return NSNull()  // as JSON.stringify gives NaN
      case let list as [Any]: return list.map(plain)
      case let object as [String: Any]: return object.mapValues(plain)
      default: return value
      }
    }
    let plainValue = plain(value)
    // Anything else in a list or an object would be an exception, not an error.
    if plainValue is [Any] || plainValue is [String: Any], !JSONSerialization.isValidJSONObject(plainValue) { return nil }
    guard let data = try? JSONSerialization.data(withJSONObject: plainValue, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else { return nil }
    return String(decoding: data, as: UTF8.self)
  }
}
