import Foundation

/// Preferences › Advanced "Notifications — From webpages": with "Current
/// workspace only", a page outside the current workspace can't show notifications and its workspace tile gets the
/// badge; with "Never", no page can (the engine also blocks notifications for every site, `EnginePreferences`).
///
/// Chromium shows web notifications on its own, so a main-world
/// script drops the ones a page creates (`new Notification`, `registration.showNotification`) while the app has muted
/// that page's document, and reports them. Notifications a site's service worker shows for a push while no page of it
/// is muted can't be seen by Dew (deliberate).
///
/// Blink installs `window.Notification` again after the document-start script ran (measured on screen: the page's
/// `Notification` was the native one, `new Notification` in a muted page showed it and nothing was reported, so
/// "Current workspace only" never dropped or badged anything). The wrapper is therefore re-applied whenever it's
/// missing: at DOMContentLoaded and each time the app changes the page's muted flag (`muteScript`).
public enum WebNotificationFilter {
  /// `window.dew.postMessage` name of a dropped notification.
  public static let messageName = "dew.notificationBlocked"

  public static func isMuted(_ setting: WebNotificationSetting, inCurrentWorkspace: Bool) -> Bool {
    switch setting {
    case .all: return false
    case .currentWorkspace: return !inCurrentWorkspace
    case .none: return true
    }
  }

  /// Sets the page's flag and makes sure the wrapper is in place (run in the page's main world).
  public static func muteScript(_ muted: Bool) -> String {
    "window.__dewNotificationsMuted = \(muted); try { window.__dewNotificationFilter && window.__dewNotificationFilter(); } catch (e) {}"
  }

  public static let userScript = UserScript(name: "dew-notification-filter", source: source, injectionTime: .documentStart,
                                            allFrames: true)

  static let source = """
  (() => {
    if (typeof window.__dewNotificationFilter === 'function') return;
    const muted = () => { try { return window.top.__dewNotificationsMuted === true; } catch (e) { return window.__dewNotificationsMuted === true; } };
    const report = () => { try { window.dew && window.dew.postMessage('\(messageName)', ''); } catch (e) {} };
    const wrapped = new WeakSet();
    const install = () => {
      const Native = window.Notification;
      if (typeof Native === 'function' && !wrapped.has(Native)) {
        const Filtered = new Proxy(Native, {
          construct(target, args, newTarget) {
            if (!muted()) return Reflect.construct(target, args, newTarget === Filtered ? target : newTarget);
            report();
            const options = args[1] || {};
            const inert = new EventTarget();
            Object.assign(inert, { title: String(args[0] ?? ''), body: options.body || '', tag: options.tag || '', data: options.data ?? null,
                                   icon: options.icon || '', onclick: null, onclose: null, onerror: null, onshow: null, close() {} });
            return inert;
          }
        });
        wrapped.add(Filtered);
        try { Object.defineProperty(window, 'Notification', { value: Filtered, writable: true, configurable: true }); } catch (e) {}
      }
      const Registration = window.ServiceWorkerRegistration;
      const show = Registration && Registration.prototype.showNotification;
      if (show && !wrapped.has(show)) {
        const filtered = function (...args) {
          if (!muted()) return show.apply(this, args);
          report();
          return Promise.resolve();
        };
        wrapped.add(filtered);
        Registration.prototype.showNotification = filtered;
      }
    };
    Object.defineProperty(window, '__dewNotificationFilter', { value: install });
    install();
    try { document.addEventListener('DOMContentLoaded', install, { once: true }); } catch (e) {}
  })();
  """
}

/// Which open pages have been told to drop notifications (pages start unmuted; only changes are sent).
@MainActor
public final class WebNotificationMuting {
  public struct Page: Sendable {
    public var tabID: UUID
    public var inCurrentWorkspace: Bool
    public init(tabID: UUID, inCurrentWorkspace: Bool) {
      self.tabID = tabID
      self.inCurrentWorkspace = inCurrentWorkspace
    }
  }

  private var sent: [UUID: Bool] = [:]

  public init() {}

  /// The pages whose flag must change, with the new value (and records it as sent).
  public func updates(for pages: [Page], setting: WebNotificationSetting) -> [(tabID: UUID, muted: Bool)] {
    var result: [(UUID, Bool)] = []
    for page in pages {
      let muted = WebNotificationFilter.isMuted(setting, inCurrentWorkspace: page.inCurrentWorkspace)
      guard (sent[page.tabID] ?? false) != muted else { continue }
      sent[page.tabID] = muted
      result.append((page.tabID, muted))
    }
    return result
  }

  /// A new document starts unmuted.
  public func documentChanged(_ tabID: UUID) { sent[tabID] = nil }
}
