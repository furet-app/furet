import AppKit
import FuretCore

/// The bottom bar's progress of the copies and moves under way, with a button that stops them.
/// It shows only once they have run for half a second: clones and renames finish before.
final class TransferStatus: NSStackView {
  let label = NSTextField(labelWithString: "")
  let bar = NSProgressIndicator()
  let stopButton = NSButton()
  var jobs: () -> [FileOperations.Job] = { [] }
  var stop: () -> Void = {}
  /// Shown or hidden, for the status it stands in for.
  var didShow: (Bool) -> Void = { _ in }
  private var polling: Task<Void, Never>?

  init() {
    super.init(frame: .zero)
    label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    label.textColor = .secondaryLabelColor
    label.lineBreakMode = .byTruncatingMiddle
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    bar.style = .bar
    bar.controlSize = .small
    bar.minValue = 0
    bar.maxValue = 1
    bar.widthAnchor.constraint(equalToConstant: 100).isActive = true
    let title = String(localized: "Stop", bundle: .module)
    stopButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: title)
    stopButton.isBordered = false
    stopButton.contentTintColor = .secondaryLabelColor
    stopButton.toolTip = title
    stopButton.identifier = NSUserInterfaceItemIdentifier("stopTransfers")
    stopButton.target = self
    stopButton.action = #selector(stopClicked)
    setViews([label, bar, stopButton], in: .leading)
    spacing = 6
    isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func jobsDidChange() {
    if jobs().isEmpty {
      polling?.cancel()
      polling = nil
      show(false)
    } else if polling == nil {
      polling = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(500))
        while !Task.isCancelled, let self, self.update() {
          try? await Task.sleep(for: .milliseconds(100))
        }
      }
    }
  }

  /// Shows where the jobs are; false once there are none.
  private func update() -> Bool {
    let jobs = jobs()
    guard !jobs.isEmpty else { return false }
    let progress = jobs.map { $0.job.progress() }
    let name = progress.lazy.compactMap(\.current).first.map { ($0 as NSString).lastPathComponent } ?? ""
    let moving = jobs.allSatisfy(\.moving)
    let total = progress.reduce(0) { $0 + $1.total }
    let copied = progress.reduce(0) { $0 + $1.copied }
    if progress.allSatisfy(\.counted) && total > 0 {
      bar.stopAnimation(nil)
      bar.isIndeterminate = false
      bar.doubleValue = Double(min(copied, total)) / Double(total)
      let (copied, total) = (Format.size(min(copied, total)), Format.size(total))
      label.stringValue =
        moving
        ? String(localized: "Moving “\(name)”: \(copied) of \(total)", bundle: .module)
        : String(localized: "Copying “\(name)”: \(copied) of \(total)", bundle: .module)
    } else {
      label.stringValue =
        moving
        ? String(localized: "Moving “\(name)”", bundle: .module)
        : String(localized: "Copying “\(name)”", bundle: .module)
      bar.isIndeterminate = true
      bar.startAnimation(nil)
    }
    show(true)
    return true
  }

  private func show(_ shown: Bool) {
    guard isHidden == shown else { return }
    isHidden = !shown
    if !shown { bar.stopAnimation(nil) }
    didShow(shown)
  }

  @objc private func stopClicked() {
    stop()
  }
}
