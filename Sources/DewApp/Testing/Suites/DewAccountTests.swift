import AppKit
import DewCore

/// Dew account against the mock backend (`scripts/mock-dew`): sign-in flows, the check-in, the wire format
/// (raw `Authorization`, version headers), sign-in links from pages, log out.
final class DewAccountSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("account") { s in
      s.summary = "Dew account: sign-in (email link, Apple), check-in, Account tab, log out — mock backend"

      s.test("check-in after sign-in fills the profile and quota; requests carry the raw token", requires: [.fixtures]) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let token = try await E2EDew.signIn(ctx, email: "checkin@example.com", name: "Check In", plan: "Pro",
                                              limits: ["advanced": 3, "intentional": 7, "unintentional": 9])
        let account = backend.account
        ctx.expectEqual(account.profile?.email, "checkin@example.com", "profile email")
        ctx.expectEqual(account.profile?.name, "Check In", "profile name")
        ctx.expect(account.profile?.userID != nil, "user id from GET /users")
        let users = try await E2EDew.requests(ctx, path: "/users")
        let last = try ctx.unwrap(users.last, "a GET /users request")
        ctx.expectEqual(last["headers"]["authorization"].string, token, "Authorization is the raw token (no Bearer)")
        ctx.expectEqual(last["headers"]["contentType"].string, "application/json", "Content-Type on a GET too")
      }

      s.test("email link: the link opened in a page signs in and the page never loads", requires: [.fixtures, .shellDriver]) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        let app = try ctx.unwrap(E2EDew.app, "app")
        try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": "link@example.com", "name": "Link User"])
        await backend.account.signIn(email: "link@example.com")
        ctx.expectEqual(backend.account.signInStep, .waitingForCode(email: "link@example.com"), "waiting for the emailed link")
        let link = try await E2EDew.mock(ctx, "GET", "/__mock/magic-link?email=link@example.com")
        let url = try ctx.unwrap(link["url"].string.flatMap(URL.init(string:)), "mailed link")
        let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: url, switchToTab: true), "tab with the link")
        try await ctx.waitUntil("signed in from the link", timeout: 10) { backend.account.isSignedIn }
        ctx.expectEqual(backend.account.profile?.email, "link@example.com", "signed in as the link's account")
        let magic = try await E2EDew.requests(ctx, path: "/magic-login")
        ctx.expect(magic.contains { $0["method"].string == "POST" && $0["headers"]["appVersion"].string == "0.0.0"
                     && $0["headers"]["appBuild"].string == "1" }, "POST /magic-login with App-Version / App-Build")
        ctx.expect(!magic.contains { $0["method"].string == "GET" }, "the link's page was never requested (navigation cancelled)")
        app.actions.removeTab(tab)
        backend.account.logOut()
      }
    }]
  }
}
