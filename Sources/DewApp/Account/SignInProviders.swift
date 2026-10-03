import AppKit
import AuthenticationServices
import DewCore
import WebKit

/// "Continue with Apple": Apple's sign-in page in a small window (or the welcome card's slot). The page posts its answer
/// to the Services ID's registered address; the post is cancelled here and read instead, so it never leaves the Mac. Its
/// ID token (with this sign-in's nonce) goes to Dew's server.
@MainActor
final class AppleSignInWindow: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
  private let config: DewBackendConfig
  private var window: NSWindow?
  private var webView: WKWebView?
  var embeddedWebView: WKWebView? { webView }
  private var completion: ((Result<AppleSignInResponse.Identity, any Error>) -> Void)?
  private let nonce = AppleSignInResponse.makeNonce()

  init(config: DewBackendConfig) {
    self.config = config
  }

  func start(over parent: NSWindow?, embedded: Bool = false, completion: @escaping (Result<AppleSignInResponse.Identity, any Error>) -> Void) {
    self.completion = completion
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 500, height: 600), configuration: configuration)
    webView.navigationDelegate = self
    webView.uiDelegate = self
    self.webView = webView
    if embedded {
      webView.load(URLRequest(url: config.appleAuthorizeRequestURL(nonceHash: nonce.hash)))
      return
    }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 600), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
    window.title = "Sign in with Apple"
    window.contentView = webView
    window.isReleasedWhenClosed = false
    window.delegate = self
    if let parent {
      let f = parent.frame
      window.setFrameOrigin(NSPoint(x: f.midX - 250, y: f.midY - 300))
    } else {
      window.center()
    }
    self.window = window
    window.makeKeyAndOrderFront(nil)
    webView.load(URLRequest(url: config.appleAuthorizeRequestURL(nonceHash: nonce.hash)))
  }

  func cancel() { finish(.failure(DewAPIError.invalidInput("Apple sign-in was cancelled."))) }

  private func finish(_ result: Result<AppleSignInResponse.Identity, any Error>) {
    guard let completion else { return }
    self.completion = nil
    webView?.stopLoading()
    window?.delegate = nil
    window?.close()
    window = nil
    webView = nil
    completion(result)
  }

  private func isRedirect(_ url: URL?) -> Bool {
    guard let url else { return false }
    let target = config.appleRedirectURL
    return url.scheme == target.scheme && url.host(percentEncoded: false) == target.host(percentEncoded: false) && url.port == target.port && url.path == target.path
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
               decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
    guard isRedirect(navigationAction.request.url) else { return decisionHandler(.allow) }
    decisionHandler(.cancel)
    guard let body = navigationAction.request.httpBody, var identity = AppleSignInResponse.parse(formBody: body) else {
      finish(.failure(DewAPIError.invalidInput("Apple sign-in didn't finish. Try again, or continue with email.")))
      return
    }
    identity.nonce = nonce.raw
    finish(.success(identity))
  }

  /// Apple opens some steps as popups: keep them in this window.
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
               windowFeatures: WKWindowFeatures) -> WKWebView? {
    webView.load(navigationAction.request)
    return nil
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
    navigationFailed(error)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
    navigationFailed(error)
  }

  private func navigationFailed(_ error: any Error) {
    guard (error as NSError).code != NSURLErrorCancelled else { return }
    finish(.failure(DewAPIError.invalidInput("Couldn't load Apple sign-in. Check your connection and try again, or continue with email.")))
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    finish(.failure(DewAPIError.invalidInput("Apple sign-in closed unexpectedly. Try again, or continue with email.")))
  }

  func windowWillClose(_ notification: Notification) {
    if completion != nil { cancel() }
  }
}

/// "Continue with Google": Google's page in the user's browser through `ASWebAuthenticationSession`, which also catches
/// the redirect to the client's reverse-DNS scheme — nothing registers that scheme with Launch Services, so it never
/// competes with SigmaOS's registration.
@MainActor
final class GoogleSignInSession: NSObject, ASWebAuthenticationPresentationContextProviding {
  private let google: GoogleSignIn
  private var session: ASWebAuthenticationSession?
  private weak var anchor: NSWindow?
  private var reply: WebAuthenticationReply?
  private var cancelled = false

  init(config: DewBackendConfig) {
    google = GoogleSignIn(config: config)
  }

  func start(over window: NSWindow?) async throws -> String {
    anchor = window
    let verifier = GoogleSignIn.makeVerifier()
    let state = UUID().uuidString
    let url = google.authorizeURL(state: state, verifier: verifier)
    defer { session = nil; reply = nil }
    let redirect: URL = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let reply = WebAuthenticationReply { continuation.resume(with: $0) }
        self.reply = reply
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme(DewBackendConfig.googleRedirectScheme),
                                                  completionHandler: reply.callback)
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        if Task.isCancelled {
          cancel()
        } else if !session.start() {
          reply.finish(.failure(DewAPIError.invalidInput("Couldn't open Google sign-in.")))
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.cancel() }
    }
    try Task.checkCancellation()
    let code = try GoogleSignIn.code(fromRedirect: redirect, state: state)
    let idToken = try await google.idToken(code: code, verifier: verifier)
    guard !cancelled else { throw DewAPIError.invalidInput("Google sign-in was cancelled.") }
    try Task.checkCancellation()
    return idToken
  }

  func cancel() {
    // Resolve ourselves: cancellation/start failure and a late framework callback must finish only once.
    cancelled = true
    reply?.finish(.failure(DewAPIError.invalidInput("Google sign-in was cancelled.")))
    session?.cancel()
  }

  nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    MainActor.assumeIsolated { anchor ?? NSApp.keyWindow ?? NSWindow() }
  }
}

/// AuthenticationServices may call back on an XPC queue. Construct the callback outside MainActor isolation, then
/// explicitly hop back before touching UI state or resolving the continuation. A late reply is harmless.
@MainActor
final class WebAuthenticationReply {
  private var completion: ((Result<URL, any Error>) -> Void)?

  init(completion: @escaping (Result<URL, any Error>) -> Void) { self.completion = completion }

  nonisolated var callback: @Sendable (URL?, (any Error)?) -> Void {
    { [self] url, error in
      Task { @MainActor in
        if let url { finish(.success(url)) }
        else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
          finish(.failure(DewAPIError.invalidInput("Google sign-in was cancelled.")))
        } else {
          finish(.failure(DewAPIError.invalidInput("Google sign-in failed: \(error?.localizedDescription ?? "no answer").")))
        }
      }
    }
  }

  func finish(_ result: Result<URL, any Error>) {
    guard let completion else { return }
    self.completion = nil
    completion(result)
  }
}
