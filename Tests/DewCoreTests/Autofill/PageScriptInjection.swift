import WebKit
import XCTest
@testable import DewCore

/// What the CEF renderer evaluates for Dew's document-start user scripts in one frame (`Sources/Helper/helper_app.mm`,
/// `OnContextCreated`), for the DOM tests to inject the same way, one `WKUserScript` per evaluation: each shared prelude
/// once, on its own, right before the first script naming it, then each script's own source. A script in `broken` has
/// its own source replaced by a syntax error (a script that can't even start), the prelude untouched.
enum PageScriptInjection {
  struct Evaluation: Equatable {
    /// The script's name, or the prelude's (`dew-fields`).
    var name: String
    var source: String
  }

  static func evaluations(_ scripts: [UserScript], broken: Set<String> = []) -> [Evaluation] {
    var out: [Evaluation] = []
    var preludesRun: Set<String> = []
    for script in scripts {
      if let prelude = script.prelude, !preludesRun.contains(prelude.name) {
        preludesRun.insert(prelude.name)
        out.append(Evaluation(name: prelude.name, source: prelude.source))
      }
      out.append(Evaluation(name: script.name, source: broken.contains(script.name) ? "(function () { ( })();" : script.source))
    }
    return out
  }

  /// Stands in for Chromium patch 0026 in a WKWebView (docs/engine-cef-patches/pending/0026-COVERAGE.md): injected after
  /// the bridge shim and before the scripts, it sets `window.dew.nativeFormSignal = 1` as the CEF renderer does, and
  /// calls `__dewFields.engineWake()` as the engine would: one posted wake per frame for every batch of changes that
  /// adds or takes away a form, input or select (Blink's kAdd / kReassociate / kRemove), only once parsing has
  /// finished, and one after the page's own DOMContentLoaded handlers. Built on the browser's own MutationObserver
  /// (a test shim's counting wrapper keeps the native one as its prototype's constructor), so it isn't counted as the
  /// page's. Nothing reports a type change or a box shown: Blink doesn't either. `__engineWakesPosted` counts its wakes.
  static let nativeFormSignalStandIn = """
    (function () {
      var Native = window.MutationObserver.prototype.constructor, pending = false, parsed = false;
      window.dew.nativeFormSignal = 1;
      window.__engineWakesPosted = 0;
      function post() {
        if (pending) return;
        pending = true; window.__engineWakesPosted++;
        setTimeout(function () {
          pending = false;
          var f = window.__dewFields;
          if (f && typeof f.engineWake === 'function') f.engineWake();
        }, 0);
      }
      function formRelated(n) {
        return n.nodeType === 1 && (/^(FORM|INPUT|SELECT)$/.test(n.tagName) || !!(n.querySelector && n.querySelector('form,input,select')));
      }
      new Native(function (records) {
        if (!parsed) return;
        for (var i = 0; i < records.length; i++) {
          var r = records[i], k;
          for (k = 0; k < r.addedNodes.length; k++) if (formRelated(r.addedNodes[k])) return post();
          for (k = 0; k < r.removedNodes.length; k++) if (formRelated(r.removedNodes[k])) return post();
        }
      }).observe(document, { childList: true, subtree: true });
      document.addEventListener('DOMContentLoaded', function () { parsed = true; post(); });
    })();
    """

  /// Awaits a bounded timer inside the page using `callAsyncJavaScript` (avoiding `requestAnimationFrame`, which
  /// WebKit may suspend in a windowless `WKWebView`) so async observers, timers, and message posts flush before
  /// asserting absence.
  @MainActor static func drainPage(_ webView: WKWebView, ms: Int = 120) async throws {
    _ = try await webView.callAsyncJavaScript(
      "await new Promise(function (resolve) { setTimeout(function () { resolve(0); }, ms); }); return 0;",
      arguments: ["ms": ms],
      in: nil,
      contentWorld: .page
    )
  }
}

/// The two page scripts share the field detector as one prelude, which the engine evaluates once per frame for both
/// and each stays a script of its own: own name (the E2E's "the address script isn't
/// registered", `DEW_ENGINE_SKIP_SCRIPTS`), own message name, own source.
final class PageScriptPreludeTests: XCTestCase {
  func testBothScriptsNameTheDetectorAsTheirOnePrelude() {
    let passwords = PasswordsPageScript.userScript, autofill = AutofillPageScript.userScript
    XCTAssertEqual(passwords.prelude, FieldDetector.prelude)
    XCTAssertEqual(autofill.prelude, FieldDetector.prelude)
    XCTAssertEqual(FieldDetector.prelude.name, "dew-fields")
    XCTAssertEqual(FieldDetector.prelude.source, FieldDetector.source)
    XCTAssertEqual(passwords.name, "dew-passwords")
    XCTAssertEqual(autofill.name, "dew-autofill")
    XCTAssertEqual(PasswordsPageScript.messageName, "dew.passwords")
    XCTAssertEqual(AutofillPageScript.messageName, "dew.autofill")
    for script in [passwords, autofill] {
      XCTAssertEqual(script.injectionTime, .documentStart, script.name)
      XCTAssertTrue(script.allFrames, script.name)
      XCTAssertFalse(script.source.contains("var PATTERNS ="), "\(script.name)'s own source carries no detector copy")
    }
  }

  /// `source` stays one self-contained script (the detector, then the script) for engines that run one string each.
  func testEachScriptsSourceIsStillTheDetectorThenTheScript() {
    XCTAssertEqual(PasswordsPageScript.source, FieldDetector.source + ";\n" + PasswordsPageScript.userScript.source)
    XCTAssertEqual(AutofillPageScript.source, FieldDetector.source + ";\n" + AutofillPageScript.userScript.source)
    XCTAssertEqual(PasswordsPageScript.userScript(fieldsClick: .always).fullSource, FieldDetector.source + ";\n" + PasswordsPageScript.loginSource)
    XCTAssertEqual(AutofillPageScript.userScript(fieldsClick: .always).fullSource, FieldDetector.source + ";\n" + AutofillPageScript.script)
    XCTAssertEqual(PasswordsPageScript.userScript.fullSource, PasswordsPageScript.source)
    XCTAssertEqual(AutofillPageScript.userScript.fullSource, AutofillPageScript.source)
    XCTAssertEqual(UserScript(name: "plain", source: "1").fullSource, "1")
  }

  /// One detector evaluation per frame whichever runs first, and one with either script alone.
  func testTheDetectorIsEvaluatedOncePerFrame() {
    let passwords = PasswordsPageScript.userScript, autofill = AutofillPageScript.userScript
    for (scripts, names) in [([passwords, autofill], ["dew-fields", "dew-passwords", "dew-autofill"]),
                             ([autofill, passwords], ["dew-fields", "dew-autofill", "dew-passwords"]),
                             ([passwords], ["dew-fields", "dew-passwords"]),
                             ([autofill], ["dew-fields", "dew-autofill"])] {
      let evaluations = PageScriptInjection.evaluations(scripts)
      XCTAssertEqual(evaluations.map(\.name), names)
      XCTAssertEqual(evaluations.filter { $0.source.contains(FieldDetector.source) }.count, 1, "\(names)")
    }
    let before = 2 * FieldDetector.source.utf8.count + passwords.source.utf8.count + autofill.source.utf8.count
    let after = PageScriptInjection.evaluations([passwords, autofill]).reduce(0) { $0 + $1.source.utf8.count }
    XCTAssertEqual(before - after, FieldDetector.source.utf8.count, "a frame running both parses one detector less")
  }
}
