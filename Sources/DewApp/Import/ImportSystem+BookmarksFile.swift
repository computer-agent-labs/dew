import AppKit
import DewCore
import UniformTypeIdentifiers

/// The Import bookmarks sheet's Bookmarks file row: the bookmarks file a browser exports (`BookmarksHTMLReader`), for
/// bookmarks from a browser Dew doesn't list, one no longer on this Mac, or another computer. Its folders go on Shelves
/// as a browser's do (`BrowserImportApplier.shelveBookmarks`). The person picks the file, so nothing asks for access.
/// Only in Import bookmarks: not in Import from Browser, the other single-kind imports or setup's import step.
extension ImportSystem {
  /// Why a picked file brought nothing in, on the line under the row.
  enum BookmarksFileProblem: Error, Equatable {
    case unreadable, notABookmarksFile, empty

    var message: String {
      switch self {
      case .unreadable: "Couldn't open that file. Choose it again."
      case .notABookmarksFile: "That isn't a bookmarks file. Export one from your browser's bookmarks and choose it."
      case .empty: "There are no bookmarks in that file."
      }
    }
  }

  /// The sheet shows the row only when it was opened for bookmarks alone.
  func offersBookmarksFile(_ flow: ImportFlow) -> Bool {
    !flow.inline && flow.presetTypes == [.bookmarks]
  }

  /// The row's click: an open panel for the file, then its import.
  func chooseBookmarksFile(_ flow: ImportFlow) {
    guard !flow.readingBookmarksFile else { return }
    // A second click while its panel is up brings that one forward: the panel doesn't block the sheet.
    if let open = flow.bookmarksFilePanel, open.isVisible {
      open.makeKeyAndOrderFront(nil)
      return
    }
    let panel = NSOpenPanel()
    flow.bookmarksFilePanel = panel
    panel.title = "Choose a bookmarks file"
    panel.message = "Choose the bookmarks file you exported from your browser"
    panel.prompt = "Import"
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.html]
    panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    panel.isFloatingPanel = true
    panel.begin { [weak self, weak flow] response in
      MainActor.assumeIsolated {
        if flow?.bookmarksFilePanel === panel { flow?.bookmarksFilePanel = nil }
        guard response == .OK, let url = panel.url, let self, let flow else { return }
        Task { await self.importBookmarksFile(at: url, flow: flow) }
      }
    }
  }

  /// Reads `url` off the main actor and puts its bookmarks on Shelves, then closes the sheet with the result. A file
  /// that brings nothing in keeps the sheet up with why, under the row.
  func importBookmarksFile(at url: URL, flow: ImportFlow) async {
    flow.bookmarksFileProblem = nil
    flow.readingBookmarksFile = true
    let read = await Task.detached(priority: .userInitiated) { () -> Result<ImportedBookmarks, BookmarksFileProblem> in
      if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > BookmarksHTMLReader.maxBytes {
        return .failure(.notABookmarksFile)
      }
      guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .failure(.unreadable) }
      do {
        return .success(try BookmarksHTMLReader.read(data))
      } catch {
        return .failure(.notABookmarksFile)
      }
    }.value
    flow.readingBookmarksFile = false
    let bookmarks: ImportedBookmarks
    switch read {
    case .failure(let problem):
      importLog.notice("bookmarks file: not read (\(String(describing: problem), privacy: .public))")
      flow.bookmarksFileProblem = problem
      return
    case .success(let read):
      bookmarks = read
    }
    guard bookmarks.importableCount > 0 else {
      importLog.notice("bookmarks file: none to import")
      flow.bookmarksFileProblem = .empty
      return
    }
    let counts = BrowserImportApplier(library: library, database: database).shelveBookmarks(bookmarks, source: "file")
    importLog.notice("bookmarks file: \(counts.pages, privacy: .public) pages, \(counts.shelves, privacy: .public) new shelves")
    commands.prewarmLazySearch()
    // Only the sheet that asked: one closed while the file was read stays closed.
    if isShowingFlow(flow) { dismiss() }
    showResultToast(ToastRequest(id: "browserImport.done",
                                 title: counts.pages > 0 ? "Imported from the bookmarks file" : "Nothing new from the bookmarks file",
                                 subtitle: counts.pages > 0 ? Self.bookmarksFileDetail(counts) : "Its bookmarks are on Shelves already.",
                                 icon: "checkmark.circle.fill", importance: .critical, sentiment: .positive))
  }

  /// "12 bookmarks · 3 new shelves", as a browser's result says them.
  static func bookmarksFileDetail(_ counts: (pages: Int, shelves: Int)) -> String {
    func count(_ n: Int, _ singular: String, _ plural: String) -> String? {
      n > 0 ? "\(n.formatted(.number)) \(n == 1 ? singular : plural)" : nil
    }
    return [count(counts.pages, "bookmark", "bookmarks"), count(counts.shelves, "new shelf", "new shelves")]
      .compactMap { $0 }.joined(separator: " · ")
  }
}
