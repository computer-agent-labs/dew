import AppKit
import DewCore
import Foundation

/// A launch's work that needs no main-actor state, started on another thread just before the engine starts (its
/// framework's load and CefInitialize hold the main thread ~90 ms) instead of after it: the database's open (with its
/// migrations), the library's rows read from it (`SessionStore.readLibraryRows`), the bundled fonts' registration and
/// the default browser's lookup in LaunchServices. About 30 ms the main thread no longer spends before the window.
///
/// Nothing changes order. Each result is taken where the main thread did that work before (the database and the rows
/// in `AppServices.init`, the default browser in `OnboardingSystem.refreshDefaultBrowser`, the fonts in
/// `applicationDidFinishLaunching`), and the main thread waits there for the other thread if it isn't done. The library's
/// objects, the window and everything shown are still made on the main thread, in their old order.
///
/// No data race: the other thread makes values only (an `AppDatabase`, which is `Sendable`; the rows; a URL and two
/// strings) into `Results`, and touches no main-actor state. The main thread reads `Results` only after
/// `DispatchWorkItem.wait()` has returned, which orders the work's writes before those reads (and lends the work the
/// waiting thread's priority). `pending` and the taken flags are main-actor state. The fonts go through
/// `DewFont.registerBundledFonts`, a `static let` the runtime makes once, whichever thread asks first: the main thread's
/// call waits for the other's. Nothing else writes the database before `AppServices` opens it at a launch, so the rows
/// read early are the rows it would read.
///
/// A step that fails here isn't kept: the main thread does it again in its old place and meets the error there (the
/// database alert), as before. Another data folder than the one read early (none at a launch today) is read in place too.
///
/// Off by default since 17 Nov 2026: a 50-launch stress run hung once (launch 21) with this thread spinning inside the
/// database's migration (SQLCipher's table creation) while the main thread waited in `takeLibrary`. Until that's
/// understood, every launch runs each step in its old place on the main thread.
/// `DEW_LAUNCH_PREFETCH=1`: the early start, opt-in (for the investigation). `DEW_LAUNCH_SERIAL=1` still means serial.
enum LaunchPrefetch {
  /// The opt-in: `1` starts the work early on another thread.
  static let prefetchVariable = "DEW_LAUNCH_PREFETCH"
  /// The old kill switch, still honoured (it wins over the opt-in).
  static let serialVariable = "DEW_LAUNCH_SERIAL"
  static var isSerial: Bool {
    let environment = ProcessInfo.processInfo.environment
    return environment[serialVariable] == "1" || environment[prefetchVariable] != "1"
  }

  /// Written by the work item only, read only after it has finished.
  private final class Results: @unchecked Sendable {
    var database: AppDatabase?
    var rows: LibraryRows?
    var defaultBrowser: DefaultBrowserApp?
  }

  private struct Pending {
    let databaseURL: URL
    let work: DispatchWorkItem
    let results: Results
  }

  @MainActor private static var pending: Pending?
  /// The work was waited for (a `DispatchWorkItem` can be waited for once only).
  @MainActor private static var finished = false
  @MainActor private static var libraryTaken = false
  @MainActor private static var browserTaken = false

  /// Starts the work on a background queue (once; only with `DEW_LAUNCH_PREFETCH=1`).
  @MainActor static func start(dataDirectory: URL) {
    guard !isSerial, pending == nil else { return }
    let databaseURL = AppServices.databaseURL(in: dataDirectory)
    let results = Results()
    // `@Sendable`: not isolated to the main actor (whose runtime check would stop the app on this queue).
    let work = DispatchWorkItem(qos: .userInitiated) { @Sendable in
      if let database = try? AppDatabase.open(at: databaseURL) {
        results.database = database
        results.rows = try? SessionStore.readLibraryRows(from: database)
      }
      results.defaultBrowser = DefaultBrowserApp.current()
      _ = DewFont.registerBundledFonts()
    }
    pending = Pending(databaseURL: databaseURL, work: work, results: results)
    DispatchQueue.global(qos: .userInitiated).async(execute: work)
  }

  /// The database opened early and the library's rows read from it, if they were for `databaseURL`; once. Nil: nothing
  /// started, already taken, another file, or the open failed (the caller opens and reads in place). `rows` nil: the read
  /// failed (the caller reads in place).
  @MainActor static func takeLibrary(for databaseURL: URL) -> (database: AppDatabase, rows: LibraryRows?)? {
    guard let pending, !libraryTaken else { return nil }
    libraryTaken = true
    waitForWork(pending)
    let results = pending.results
    defer {
      results.database = nil
      results.rows = nil
      releaseIfTaken()
    }
    guard pending.databaseURL.standardizedFileURL == databaseURL.standardizedFileURL else {
      results.database?.close()
      return nil
    }
    guard let database = results.database else { return nil }
    return (database, results.rows)
  }

  /// The default browser looked up early; once (nil: nothing started or already taken).
  @MainActor static func takeDefaultBrowser() -> DefaultBrowserApp? {
    guard let pending, !browserTaken else { return nil }
    browserTaken = true
    waitForWork(pending)
    defer { releaseIfTaken() }
    return pending.results.defaultBrowser
  }

  /// Waits for the work the first time either result is taken; it has finished for the second.
  @MainActor private static func waitForWork(_ pending: Pending) {
    guard !finished else { return }
    pending.work.wait()
    finished = true
  }

  /// Both taken: nothing is kept.
  @MainActor private static func releaseIfTaken() {
    if libraryTaken, browserTaken { pending = nil }
  }
}
