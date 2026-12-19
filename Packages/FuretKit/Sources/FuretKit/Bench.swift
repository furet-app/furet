import AppKit
import FuretCore
import QuartzCore

/// Development benchmark in the real window: scrolls the table 10 points a frame,
/// then sorts by each key one frame apart, prints frame intervals to stdout and quits.
public final class Bench: NSObject {
  public enum Mode: Sendable {
    case scrollAndSort
    /// No scroll, five rounds of sorts: for profiling with Instruments.
    case sortsOnly
  }

  private static let frames = 1200
  private static var running: Bench?

  private let browser: BrowserController
  private let mode: Mode
  private var link: CADisplayLink?
  private var last: CFTimeInterval = 0
  private var frame = 0
  private var deltas: [Double] = []
  private var work: [Double] = []
  private var sorts: [SortKey]
  private var sortStarted: CFTimeInterval?
  /// The sort runs off the main thread: frames keep coming until it lands.
  private var sorting = false

  init(browser: BrowserController, mode: Mode) {
    self.browser = browser
    self.mode = mode
    let keys: [SortKey] = [.size, .kind, .name, .modified, .added]
    sorts = Array(repeating: keys, count: mode == .sortsOnly ? 5 : 1).flatMap { $0 }
  }

  func start() {
    Self.running = self
    let link = browser.scrollView.displayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  @objc private func tick(_ link: CADisplayLink) {
    defer { last = link.timestamp }
    frame += 1
    if frame <= 30 { return }  // let the window settle

    if mode == .scrollAndSort && deltas.count < Self.frames {
      deltas.append((link.timestamp - last) * 1000)
      let started = CACurrentMediaTime()
      let clip = browser.scrollView.contentView
      clip.scroll(to: NSPoint(x: 0, y: clip.bounds.origin.y + 10))
      browser.scrollView.reflectScrolledClipView(clip)
      browser.scrollView.layoutSubtreeIfNeeded()
      work.append((CACurrentMediaTime() - started) * 1000)
      if deltas.count == Self.frames {
        report("scroll 10 pt/frame", deltas)
        report("scroll + layout call", work)
      }
      return
    }

    if sorting { return }
    if let sortStarted {
      print(String(format: "BENCH   next frame after %.1f ms", (link.timestamp - sortStarted) * 1000))
      self.sortStarted = nil
      return
    }
    guard let key = sorts.first else {
      link.invalidate()
      var usage = rusage()
      getrusage(RUSAGE_SELF, &usage)
      print(String(format: "BENCH peak RSS %.0f MB", Double(usage.ru_maxrss) / 1_048_576))
      NSApp.terminate(nil)
      return
    }
    sorts.removeFirst()
    sortStarted = link.timestamp
    sorting = true
    Task {
      let (core, total) = await browser.resort(key, ascending: true)
      print("BENCH sort \(key): core \(Format.ms(core)), sort + refill + reselect \(Format.ms(total))")
      sorting = false
    }
  }

  private func report(_ label: String, _ values: [Double]) {
    let sorted = values.sorted()
    func at(_ quantile: Double) -> Double { sorted[min(sorted.count - 1, Int(quantile * Double(sorted.count)))] }
    let sum = values.reduce(0, +)
    let long = values.filter { $0 > 12 }.count
    print(
      String(
        format: "BENCH %@: %d frames, %.1f fps, p50 %.2f ms p95 %.2f ms p99 %.2f ms max %.2f ms, >12ms: %d",
        label,
        values.count,
        Double(values.count) / (sum / 1000),
        at(0.5),
        at(0.95),
        at(0.99),
        sorted.last ?? 0,
        long
      )
    )
  }
}

extension Bench {
  /// `FURET_SEARCH`: types `query` a key at a time once the walk is over, timing each keystroke
  /// until the window shows its results.
  static func search(_ browser: BrowserController, _ query: String, timed: Bool) async {
    let started = ContinuousClock.now
    await browser.setSearchQuery(String(query.prefix(1)))
    guard let core = browser.search?.core else { return }
    await Task.detached { core.wait() }.value
    let walked = ContinuousClock.now - started
    var keystrokes: [Duration] = []
    for length in 1...query.count {
      let typed = ContinuousClock.now
      await browser.setSearchQuery(String(query.prefix(length)))
      // Until the window shows the results: layout and drawing included.
      browser.view.window?.displayIfNeeded()
      keystrokes.append(ContinuousClock.now - typed)
    }
    browser.searchItem?.searchField.stringValue = query
    browser.search?.progress = core.progress()
    browser.updateStatus()
    guard timed else { return }
    keystrokes.sort()
    let progress = core.progress()
    print(
      "BENCH search: walk \(Format.ms(walked)) for \(progress.found) items, \(browser.search?.total ?? 0) matches"
        + " for \"\(query)\"; keystroke p50 \(Format.ms(keystrokes[keystrokes.count / 2])),"
        + " max \(Format.ms(keystrokes.last ?? .zero))"
    )
  }
}

/// `FURET_SNAPSHOT=<png>`: selects a few rows, lets thumbnails land, captures the window and quits.
enum Snapshot {
  static func take(of browser: BrowserController, to path: String) {
    browser.table.selectRowIndexes(
      IndexSet(integersIn: 1..<max(1, min(4, browser.table.numberOfRows))), byExtendingSelection: false)
    Task {
      try? await Task.sleep(for: .seconds(2))
      guard let number = browser.view.window?.windowNumber else { return }
      let capture = Process()
      capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      capture.arguments = ["-x", "-o", "-l", "\(number)", path]
      try? capture.run()
      capture.waitUntilExit()
      NSApp.terminate(nil)
    }
  }
}
