import AppKit
import FuretCore

enum SearchMode {
  case names, contents
}

/// A search under one folder, or the whole Mac for "/": the query the table shows results for,
/// the walk in furet-core that names are matched against, which starts with the first query that
/// needs it and runs while the search lasts, and Spotlight's items for `tag:` words.
final class SearchSession {
  let scope: String
  let showHidden: Bool
  private(set) var core: Search?
  /// The items with the query's tags, while it has some.
  var tagSearch: TagSearch?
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

  init(scope: String, showHidden: Bool) {
    self.scope = scope
    self.showHidden = showHidden
  }

  /// The walk, started now if it has not yet.
  func walk() throws -> Search {
    if let core { return core }
    let core = try Search.start(root: scope, showHidden: showHidden)
    self.core = core
    return core
  }

  /// The walk, Spotlight's first pass, and the files being read for the query.
  var isDone: Bool {
    (core == nil || progress.done) && tagSearch?.isDone != false
      && (mode == .names || contents == nil || contentProgress?.done == true)
  }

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
    } else if let tagSearch {
      if !tagSearch.isDone { text += String(localized: ", searching", bundle: .module) }
    } else if core != nil, !progress.done {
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
    let scope = search?.scope ?? currentDirectory
    let name = FileManager.default.displayName(atPath: scope)
    field.placeholderString =
      if searchMode == .contents {
        String(localized: "Search Contents of “\(name)”", bundle: .module)
      } else if scope == "/" {
        String(localized: "Search This Mac", bundle: .module)
      } else {
        String(localized: "Search “\(name)”", bundle: .module)
      }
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
    let tags = searchMode == .names ? TagQuery(query).tags : []
    // The whole Mac is searched for tags only: without them, the shown folder is searched again.
    if let search, search.scope != currentDirectory, query.isEmpty || tags.isEmpty {
      stop(search)
      self.search = nil
      updateSearchField()
      if search.showsResults {
        setColumn(.folder, shown: false)
        await load(currentDirectory)
        searchDidChange?()
      }
      if query.isEmpty { return }
    }
    if query.isEmpty {
      guard let search, search.showsResults else { return }
      search.query = ""
      search.contents?.cancel()
      search.contents = nil
      search.tagSearch?.stop()
      search.tagSearch = nil
      search.generation += 1
      setColumn(.folder, shown: false)
      await load(currentDirectory)
      searchDidChange?()
      return
    }
    let session: SearchSession
    if let search {
      session = search
    } else {
      guard listing != nil else { return }
      session = SearchSession(scope: currentDirectory, showHidden: showHidden)
      search = session
    }
    if !session.showsResults {
      session.sort = nil
      showingSort = true
      table.sortDescriptors = []
      showingSort = false
      setColumn(.folder, shown: true)
    }
    session.query = query
    session.mode = searchMode
    if tags.isEmpty {
      session.tagSearch?.stop()
      session.tagSearch = nil
      do {
        _ = try session.walk()
      } catch {
        showError(FileOperations.message(error))
        return
      }
      watch(session)
    } else if session.tagSearch?.tags != tags {
      session.tagSearch?.stop()
      let tagSearch = TagSearch(tags: tags, scope: session.scope)
      tagSearch.didChange = { [weak self, weak session, weak tagSearch] in
        guard let self, let session, let tagSearch, self.search === session, session.tagSearch === tagSearch
        else { return }
        Task {
          await self.refreshResults()
          self.updateStatus()
        }
      }
      session.tagSearch = tagSearch
    }
    if searchMode == .contents {
      readContents(session)
    } else {
      session.contents?.cancel()
      session.contents = nil
    }
    searchDidChange?()
    await refreshResults(select: [], scrollToTop: true)
  }

  /// The items with the tag `name` on the whole Mac, as the sidebar's Tags show them. Clearing
  /// the search goes back to the folder.
  func searchTag(_ name: String) async {
    endSearch()
    search = SearchSession(scope: "/", showHidden: showHidden)
    let query = TagQuery.token(name)
    searchItem?.searchField.stringValue = query
    updateSearchField()
    await setSearchQuery(query)
  }

  /// Starts reading files for the query. The previous search, once complete, spares reading
  /// the files it did not match when the query only grew.
  private func readContents(_ session: SearchSession) {
    let previous = session.contents
    do {
      session.contents = try session.walk().searchContents(text: session.query, previous: previous)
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
    let (mode, contents, scope, showHidden) = (session.mode, session.contents, session.scope, session.showHidden)
    let tagged = session.tagSearch?.paths
    let (results, total) = await Task.detached {
      let none = { rankPaths(root: scope, paths: [], query: "", limit: 0, showHidden: showHidden) }
      let results =
        switch (mode, tagged) {
        case (.names, let tagged?):
          rankPaths(root: scope, paths: tagged, query: TagQuery(query).text, limit: limit, showHidden: showHidden)
        case (.names, nil): core?.results(query: query, limit: limit) ?? none()
        case (.contents, _): contents?.results(limit: limit) ?? none()
        }
      let listing = sort.map { results.listing.sorted(key: $0.key, ascending: $0.ascending) } ?? results.listing
      return (listing, Int(results.total))
    }.value
    guard search === session, session.generation == generation, session.showsResults else { return }
    guard session.sort == sort else {
      // A header click changed the sort meanwhile.
      await refreshResults(select: select, scrollToTop: scrollToTop)
      return
    }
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
    stop(session)
    search = nil
    searchMode = .names
    updateSearchField()
    setColumn(.folder, shown: false)
    if let field = searchItem?.searchField, !field.stringValue.isEmpty { field.stringValue = "" }
  }

  /// Stops the search's walk, Spotlight and the files being read.
  private func stop(_ session: SearchSession) {
    session.poll?.cancel()
    session.core?.cancel()
    session.contents?.cancel()
    session.tagSearch?.stop()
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
        session.progress = session.core?.progress() ?? session.progress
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
