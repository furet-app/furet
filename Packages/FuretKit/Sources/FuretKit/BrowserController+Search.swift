import AppKit
import FuretCore

enum SearchMode {
  case names, contents
}

/// A search under one folder: its walk in furet-core, which runs while the search lasts, and
/// the query the table shows results for.
final class SearchSession {
  let core: Search
  let scope: String
  /// Empty: the field is in use but the table shows the folder.
  var query = ""
  var mode = SearchMode.names
  /// The files read for the query, in `contents` mode.
  var contents: ContentSearch?
  var progress = SearchProgress(found: 0, done: false)
  var contentProgress: ContentProgress?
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

  /// The walk, and the files being read for the query.
  var isDone: Bool { progress.done && (mode == .names || contents == nil || contentProgress?.done == true) }

  func status(selected: Int) -> String {
    var text =
      if selected > 0 {
        String(localized: "\(selected) of \(shown) selected", bundle: .module)
      } else if mode == .contents && shown < total {
        String(localized: "first \(shown) of \(total) files containing “\(query)”", bundle: .module)
      } else if mode == .contents {
        String(localized: "\(total) files containing “\(query)”", bundle: .module)
      } else if shown < total {
        String(localized: "best \(shown) of \(total) matches", bundle: .module)
      } else {
        String(localized: "\(total) matches", bundle: .module)
      }
    if mode == .contents, !isDone {
      let read = Int(contentProgress?.read ?? 0)
      text += String(localized: ", searching (\(read) files read so far)", bundle: .module)
    } else if !progress.done {
      text += String(localized: ", searching (\(Int(progress.found)) items so far)", bundle: .module)
    }
    return text
  }
}

extension BrowserController: NSSearchFieldDelegate {
  /// Results beyond these are counted, not shown: each shown one is read from disk.
  static let resultLimit: UInt32 = 1000

  /// Edit > Find: searches names.
  @objc func find(_ sender: Any?) {
    setSearchMode(.names)
    searchItem?.beginSearchInteraction()
  }

  /// Edit > Find in Contents: searches the text inside files. While Furet Pro is locked, the
  /// Furet Pro window opens instead.
  @objc func findInContents(_ sender: Any?) {
    guard pro?.unlock(.contentSearch) == true else { return }
    setSearchMode(.contents)
    searchItem?.beginSearchInteraction()
  }

  /// The search field's menu: its items carry the mode in their tag.
  @objc func chooseSearchMode(_ sender: NSMenuItem) {
    if sender.tag == 1 {
      findInContents(sender)
    } else {
      find(sender)
    }
  }

  /// The search field's menu, which chooses between names and contents.
  func searchMenu() -> NSMenu {
    let menu = NSMenu()
    for (tag, title) in [
      (0, String(localized: "Search Names", bundle: .module)),
      (1, String(localized: "Search Contents", bundle: .module)),
    ] {
      let item = NSMenuItem(title: title, action: #selector(chooseSearchMode(_:)), keyEquivalent: "")
      item.tag = tag
      item.target = self
      menu.addItem(item)
    }
    return menu
  }

  /// Searches for the same query again in `mode`.
  func setSearchMode(_ mode: SearchMode) {
    guard mode != searchMode else { return }
    searchMode = mode
    updateSearchField()
    if let search, search.showsResults {
      let query = search.query
      Task { await setSearchQuery(query) }
    }
  }

  /// The placeholder says what the field searches.
  func updateSearchField() {
    guard let field = searchItem?.searchField else { return }
    let name = FileManager.default.displayName(atPath: search?.scope ?? currentDirectory)
    field.placeholderString =
      searchMode == .contents
      ? String(localized: "Search Contents of “\(name)”", bundle: .module)
      : String(localized: "Search “\(name)”", bundle: .module)
  }

  /// A trial over or a license gone: back to searching names.
  @objc func leaveLockedSearch() {
    if pro?.unlocked == false { setSearchMode(.names) }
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
      search.contents?.cancel()
      search.contents = nil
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
    session.mode = searchMode
    if searchMode == .contents {
      readContents(session)
    } else {
      session.contents?.cancel()
      session.contents = nil
    }
    await refreshResults(select: [], scrollToTop: true)
  }

  /// Starts reading files for the query. The previous search, once complete, spares reading
  /// the files it did not match when the query only grew.
  private func readContents(_ session: SearchSession) {
    let previous = session.contents
    do {
      session.contents = try session.core.searchContents(text: session.query, previous: previous)
    } catch {
      session.contents = nil
      showError(FileOperations.message(error))
    }
    previous?.cancel()
    session.contentProgress = session.contents?.progress()
    watch(session)
  }

  /// Matches the query again: it changed, the walk found more, or files changed.
  func refreshResults(select: [String]? = nil, scrollToTop: Bool = false) async {
    guard let session = search, session.showsResults else { return }
    session.generation += 1
    let (generation, query, sort, core, limit) = (
      session.generation, session.query, session.sort, session.core, Self.resultLimit
    )
    let (mode, contents) = (session.mode, session.contents)
    let (results, total) = await Task.detached {
      let results =
        switch mode {
        case .names: core.results(query: query, limit: limit)
        case .contents: contents?.results(limit: limit) ?? core.results(query: "", limit: 0)
        }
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
    session.contents?.cancel()
    search = nil
    searchMode = .names
    updateSearchField()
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

  /// Follows the walk and the files being read: what they find shows up in the results as they
  /// go. Stops once both are done; reading files for another query starts it again.
  private func watch(_ session: SearchSession) {
    guard session.poll == nil else { return }
    session.poll = Task { [weak self, weak session] in
      // What the shown results come from: items found, or files matched by one content search.
      var seen: (found: UInt64, contents: ContentSearch?, matched: UInt64)?
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(150))
        guard let self, let session, self.search === session else { return }
        session.progress = session.core.progress()
        session.contentProgress = session.contents?.progress()
        let now = (
          found: session.progress.found, contents: session.contents, matched: session.contentProgress?.matched ?? 0
        )
        let changed =
          switch session.mode {
          case .names: now.found != seen?.found
          case .contents: now.contents !== seen?.contents || now.matched != seen?.matched
          }
        if changed && session.showsResults {
          seen = now
          await self.refreshResults()
        }
        self.updateStatus()
        if session.isDone {
          session.poll = nil
          return
        }
      }
    }
  }
}
