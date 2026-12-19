#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import DewCore
import Foundation

extension UISuites {
  /// Forgets `site`'s cookie mark, so its next WebKit load joins as a site's first of the run does
  /// (`uiperf-first-load`; a build without marks has an empty one here, and none of the reads below).
  @MainActor static func firstLoadForget(_ app: AppState, site: String) {
    app.runtime.webKitRouting.follow.forget(site: site, profile: .shared)
  }

  /// A later run for `site` (`uiperf-first-load`): WebKit loses its session cookies of the site, as at quit, and the
  /// follow forgets what this run did; with `warmUp`, the run's warm-up then runs, as it does once the WebKit engine is
  /// made.
  @MainActor static func firstLoadNewRun(_ app: AppState, site: String, warmUp: Bool) async {
    guard let routing = app.runtime.engine.routing else { return }
    let gone = Date(timeIntervalSince1970: 1)
    let session = (await routing.cookies(profile: .shared, mayBeIn: [site], in: .webkit) ?? []).filter(\.isSession).map { cookie in
      var expired = cookie
      expired.expiresDate = gone
      return expired
    }
    if !session.isEmpty { _ = await routing.importCookies(session, profile: .shared, in: .webkit) }
    let follow = app.runtime.webKitRouting.follow
    follow.startOverAsANewRun()
    if warmUp { await follow.warmUp() }
  }
}
