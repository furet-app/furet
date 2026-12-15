import AppKit
import FuretCore

/// A search under one folder: its walk in furet-core, which runs while the search lasts, and
/// the query the table shows results for.
final class SearchSession {
  let core: Search
  let scope: String
  /// Empty: the field is in use but the table shows the folder.
  var query = ""
  var progress = SearchProgress(found: 0, done: false)
  var total = 0
  var shown = 0
  /// A header sort chosen among results; nil keeps them ranked.
  var sort: FolderSort?
  var generation = 0
  var poll: Task<Void, Never>?

  var showsResults: Bool { !query.isEmpty }

  init(core: Search, scope: String) {
    self.core = core
    self.scope = scope
  }

  func status(selected: Int) -> String {
    var text =
      if selected > 0 {
        String(localized: "\(selected) of \(shown) selected", bundle: .module)
      } else if shown < total {
        String(localized: "best \(shown) of \(total) matches", bundle: .module)
      } else {
        String(localized: "\(total) matches", bundle: .module)
      }
    if !progress.done {
      text += String(localized: ", searching (\(Int(progress.found)) items so far)", bundle: .module)
    }
    return text
  }
}

extension BrowserController: NSSearchFieldDelegate {
  /// Results beyond these are counted, not shown: each shown one is read from disk.
  static let resultLimit: UInt32 = 1000

  @objc func find(_ sender: Any?) {
    searchItem?.beginSearchInteraction()
  }

  @objc func searchFieldChanged(_ field: NSSearchField) {
    let query = field.stringValue
    Task { await setSearchQuery(query) }
  }

  /// Shows the matches for `query` under the shown folder, or the folder again when it is empty.
  /// The walk starts with the first query and lasts until the browser leaves the folder.
  func setSearchQuery(_ query: String) async {
    let query = query.trimmingCharacters(in: .whitespaces)
    if query.isEmpty {
      guard let search, search.showsResults else { return }
      search.query = ""
      search.generation += 1
      showFolderColumn(false)
      await load(search.scope)
      return
    }
    let session: SearchSession
    if let search {
      session = search
    } else {
      guard let dir = listing?.dir() else { return }
      do {
        session = SearchSession(core: try Search.start(root: dir, showHidden: showHidden), scope: dir)
      } catch {
        showError(FileOperations.message(error))
        return
      }
      search = session
      watch(session)
    }
    if !session.showsResults {
      session.sort = nil
      showingSort = true
      table.sortDescriptors = []
      showingSort = false
      showFolderColumn(true)
    }
    session.query = query
    await refreshResults(select: [], scrollToTop: true)
  }

  /// Matches the query again: it changed, the walk found more, or files changed.
  func refreshResults(select: [String]? = nil, scrollToTop: Bool = false) async {
    guard let session = search, session.showsResults else { return }
    session.generation += 1
    let (generation, query, sort, core, limit) = (
      session.generation, session.query, session.sort, session.core, Self.resultLimit
    )
    let (results, total) = await Task.detached {
      let results = core.results(query: query, limit: limit)
      let listing = sort.map { results.listing.sorted(key: $0.key, ascending: $0.ascending) } ?? results.listing
      return (listing, Int(results.total))
    }.value
    guard search === session, session.generation == generation, session.showsResults else { return }
    session.total = total
    session.shown = Int(results.len())
    let origin = scrollView.contentView.bounds.origin
    replace(with: results, select: select ?? selectedPaths, keepRowViews: true)
    if scrollToTop {
      table.scrollRowToVisible(0)
    } else {
      scrollView.contentView.scroll(to: origin)
      scrollView.reflectScrolledClipView(scrollView.contentView)
    }
    showSelectedPath()
  }

  /// Leaves the search: stops its walk and empties the field. The caller shows a folder.
  func endSearch() {
    guard let session = search else { return }
    session.poll?.cancel()
    session.core.cancel()
    search = nil
    showFolderColumn(false)
    if let field = searchItem?.searchField, !field.stringValue.isEmpty { field.stringValue = "" }
  }

  /// The path bar shows where the selected result is.
  func showSelectedPath() {
    let paths = selectedPaths
    let shown = paths.count == 1 ? paths[0] : search?.scope ?? listing?.dir()
    pathControl.url = shown.map { URL(fileURLWithPath: $0) }
  }

  /// Down arrow or Return in the field moves to the results, like Finder.
  func moveFromSearchField(_ selector: Selector) -> Bool {
    guard search?.showsResults == true,
      selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.insertNewline(_:))
    else { return false }
    view.window?.makeFirstResponder(table)
    if table.selectedRow < 0 && table.numberOfRows > 0 {
      table.selectRowIndexes([0], byExtendingSelection: false)
    }
    return true
  }

  /// The folder column takes its width from the name column, so the others keep theirs.
  private func showFolderColumn(_ shown: Bool) {
    guard let folder = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(Column.folder.rawValue)),
      let name = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(Column.name.rawValue)),
      folder.isHidden == shown
    else { return }
    let taken = min(folder.width, max(0, name.width - 200))
    if shown {
      name.width -= taken
      folder.isHidden = false
    } else {
      folder.isHidden = true
      name.width += min(folder.width, max(0, Column.name.width - name.width))
    }
  }

  /// Follows the walk: what it finds shows up in the results as it goes.
  private func watch(_ session: SearchSession) {
    session.poll = Task { [weak self, weak session] in
      var found: UInt64 = 0
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(150))
        guard let self, let session, self.search === session else { return }
        session.progress = session.core.progress()
        if session.progress.found != found && session.showsResults {
          found = session.progress.found
          await self.refreshResults()
        }
        self.updateStatus()
        if session.progress.done { return }
      }
    }
  }
}
