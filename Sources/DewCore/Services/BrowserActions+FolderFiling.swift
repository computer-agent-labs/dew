import Foundation

/// One page filed into a folder of its workspace, or taken out of its folder, by name (`dew tab move --folder`,
/// `--out-of-folder`): what a drop on the folder's row, or Take Out of Folder, does, with a drop's Undo. Refused, with
/// the reason, where a drop would change more than where the page shows (its pin, its parent) or isn't the page's own.
extension BrowserActions {
  public enum FolderFilingRefusal: Equatable, Sendable {
    /// The folder is in another workspace than the page.
    case otherWorkspace
    /// Agents' folders are its threads', and its pages go with them.
    case agents
    /// A favorite stays a favorite: it never goes in a folder.
    case favorite
    /// A subpage shows with its page, in its page's folder.
    case subpage(parent: UUID)
    /// The page's pin and the folder's differ (`PinnedSection`): a drop would pin or unpin it.
    case acrossHairline(pagePinned: Bool)
  }

  /// Why `page` can't go into `folder`; nil when it can.
  public func folderFilingRefusal(_ page: BrowserTab, into folder: PageFolder) -> FolderFilingRefusal? {
    guard let workspace = folder.workspace, page.workspace === workspace else { return .otherWorkspace }
    if let refusal = folderFilingRefusal(page) { return refusal }
    if PinnedSection.isEnabled, page.pinned != folder.isPinned { return .acrossHairline(pagePinned: page.pinned) }
    return nil
  }

  /// Why `page` can't go into or out of a folder, whichever it is; nil when it can.
  public func folderFilingRefusal(_ page: BrowserTab) -> FolderFilingRefusal? {
    if page.workspace?.isAgents == true { return .agents }
    if page.isFavorite { return .favorite }
    if let parent = page.parent { return .subpage(parent: parent.id) }
    return nil
  }

  /// `page`, with its subpages, at the end of `folder`, loose there, as a drop on the folder's row puts it (a Side page
  /// comes to Main), with the drop's Undo. True when it's in the folder after (already was included); false when refused.
  @discardableResult
  public func file(_ page: BrowserTab, into folder: PageFolder) -> Bool {
    guard folderFilingRefusal(page, into: folder) == nil, let workspace = folder.workspace else { return false }
    if FolderLayout.folder(of: page) === folder { return true }
    undoableDrop(in: workspace) { move([page], into: folder) }
    return FolderLayout.folder(of: page) === folder
  }

  /// `page`, with its subpages, out of its folder, right under it, as Take Out of Folder puts it, with a drop's Undo.
  /// True when it's in no folder after (already was included); false when refused.
  @discardableResult
  public func fileOutOfFolder(_ page: BrowserTab) -> Bool {
    guard folderFilingRefusal(page) == nil, let workspace = page.workspace else { return false }
    guard FolderLayout.folder(of: page) != nil else { return true }
    undoableDrop(in: workspace) { takeOutOfFolder([page]) }
    return FolderLayout.folder(of: page) == nil
  }
}
