import SwiftUI
import WebKit

/// Apple's sign-in page inside the signed-out window's card (`SignInModalView`), where the app's preview was.
struct WelcomeAppleWebView: NSViewRepresentable {
  let webView: WKWebView
  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ nsView: WKWebView, context: Context) {}
}
