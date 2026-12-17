import AppKit
import FuretCore

/// Furet > Furet Pro…, and what a locked Pro feature opens: what Pro adds, the trial, buying
/// and entering a license key.
final class ProWindowController: NSWindowController, NSWindowDelegate {
  private static var shown: ProWindowController?

  let pro: ProController
  private let stack = NSStackView()
  private let keyField = NSTextField()
  private let message = NSTextField(wrappingLabelWithString: "")
  private var enteringKey = false
  private var busy = false

  static func show(_ pro: ProController) {
    let controller = shown ?? ProWindowController(pro: pro)
    shown = controller
    controller.rebuild()
    controller.showWindow(nil)
    controller.window?.makeKeyAndOrderFront(nil)
  }

  private init(pro: ProController) {
    self.pro = pro
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 440, height: 300),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: true
    )
    window.title = String(localized: "Furet Pro", bundle: .module)
    window.isReleasedWhenClosed = false
    window.setAccessibilityIdentifier("pro")
    super.init(window: window)
    window.delegate = self

    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 14
    stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
    stack.widthAnchor.constraint(equalToConstant: 440).isActive = true
    window.contentView = stack
    keyField.placeholderString = String(localized: "License key", bundle: .module)
    keyField.setAccessibilityIdentifier("licenseKey")
    keyField.widthAnchor.constraint(equalToConstant: 400).isActive = true
    message.textColor = .systemRed
    NotificationCenter.default.addObserver(
      self, selector: #selector(proDidChange), name: ProController.didChange, object: pro)
    window.center()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func windowWillClose(_ notification: Notification) {
    enteringKey = false
    message.stringValue = ""
    Self.shown = nil
  }

  @objc private func proDidChange() { rebuild() }

  // MARK: Content

  private func rebuild() {
    for view in stack.arrangedSubviews { view.removeFromSuperview() }
    stack.addArrangedSubview(header())
    for feature in ProFeature.allCases { stack.addArrangedSubview(row(feature)) }
    let status = NSTextField(wrappingLabelWithString: statusText)
    status.setAccessibilityIdentifier("proStatus")
    stack.addArrangedSubview(status)
    if enteringKey { stack.addArrangedSubview(keyField) }
    if !message.stringValue.isEmpty { stack.addArrangedSubview(message) }
    stack.addArrangedSubview(buttons())
    for view in stack.arrangedSubviews where view is NSTextField {
      view.widthAnchor.constraint(lessThanOrEqualToConstant: 400).isActive = true
    }
    if let window, let content = window.contentView {
      window.setContentSize(content.fittingSize)
    }
    if enteringKey { window?.makeFirstResponder(keyField) }
  }

  private func header() -> NSView {
    let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
    icon.widthAnchor.constraint(equalToConstant: 56).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 56).isActive = true
    let title = NSTextField(labelWithString: String(localized: "Furet Pro", bundle: .module))
    title.font = .boldSystemFont(ofSize: 18)
    let price = NSTextField(
      labelWithString: String(
        localized: "\(ProController.price), once. One year of updates, on every Mac you use.", bundle: .module)
    )
    price.textColor = .secondaryLabelColor
    let titles = NSStackView(views: [title, price])
    titles.orientation = .vertical
    titles.alignment = .leading
    titles.spacing = 2
    let header = NSStackView(views: [icon, titles])
    header.spacing = 12
    return header
  }

  private func row(_ feature: ProFeature) -> NSView {
    let icon = NSImageView(image: NSImage(systemSymbolName: feature.symbol, accessibilityDescription: nil) ?? NSImage())
    icon.symbolConfiguration = .init(pointSize: 18, weight: .regular)
    icon.contentTintColor = .controlAccentColor
    icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
    let title = NSTextField(labelWithString: feature.title)
    title.font = .boldSystemFont(ofSize: 13)
    let detail = NSTextField(wrappingLabelWithString: feature.detail)
    detail.textColor = .secondaryLabelColor
    detail.widthAnchor.constraint(lessThanOrEqualToConstant: 340).isActive = true
    let texts = NSStackView(views: [title, detail])
    texts.orientation = .vertical
    texts.alignment = .leading
    texts.spacing = 2
    let row = NSStackView(views: [icon, texts])
    row.alignment = .top
    row.spacing = 10
    return row
  }

  var statusText: String {
    switch pro.status {
    case .free:
      return String(localized: "Try every Pro feature free for \(Int(trialLength())) days of use.", bundle: .module)
    case .trial(let daysLeft):
      return daysLeft == 1
        ? String(localized: "Trial: last day.", bundle: .module)
        : String(localized: "Trial: \(Int(daysLeft)) days left.", bundle: .module)
    case .trialOver:
      return String(localized: "Your trial is over. Buy Furet Pro to keep its features.", bundle: .module)
    case .licensed(let until):
      return String(localized: "Licensed. Includes the updates released until \(Self.date(until)).", bundle: .module)
    case .updatesExpired(let until):
      return String(
        localized:
          "Your license includes the updates released until \(Self.date(until)). This version came out later: renew to use Pro in it, or keep an earlier version.",
        bundle: .module)
    }
  }

  private static func date(_ seconds: Int64) -> String {
    Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .long, time: .omitted)
  }

  private func buttons() -> NSView {
    var buttons: [NSButton] = []
    func add(_ title: String, _ action: Selector, primary: Bool = false) {
      let button = NSButton(title: title, target: self, action: action)
      button.isEnabled = !busy
      if primary { button.keyEquivalent = "\r" }
      buttons.append(button)
    }
    if enteringKey {
      add(String(localized: "Cancel", bundle: .module), #selector(cancelKey))
      add(String(localized: "Activate", bundle: .module), #selector(activate), primary: true)
    } else if case .licensed = pro.status {
      add(String(localized: "Deactivate on This Mac", bundle: .module), #selector(deactivate))
    } else {
      add(String(localized: "Enter License Key…", bundle: .module), #selector(enterKey))
      if pro.polar.checkout != nil {
        let title =
          if case .updatesExpired = pro.status {
            String(localized: "Renew for \(ProController.price)", bundle: .module)
          } else {
            String(localized: "Buy for \(ProController.price)", bundle: .module)
          }
        add(title, #selector(buy), primary: pro.status != .free)
      }
      if pro.status == .free {
        add(
          String(localized: "Try Free for \(Int(trialLength())) Days", bundle: .module), #selector(startTrial),
          primary: true)
      }
    }
    let row = NSStackView(views: buttons)
    row.spacing = 8
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let line = NSStackView(views: [spacer] + [row])
    line.widthAnchor.constraint(equalToConstant: 400).isActive = true
    return line
  }

  // MARK: Actions

  @objc private func startTrial() {
    pro.startTrial()
  }

  @objc private func buy() {
    pro.buy()
  }

  @objc private func enterKey() {
    enteringKey = true
    message.stringValue = ""
    rebuild()
  }

  @objc private func cancelKey() {
    enteringKey = false
    message.stringValue = ""
    rebuild()
  }

  @objc private func activate() {
    let key = keyField.stringValue
    guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    run {
      try await self.pro.activate(key)
      self.enteringKey = false
      self.keyField.stringValue = ""
    }
  }

  @objc private func deactivate() {
    run { try await self.pro.deactivate() }
  }

  /// Polar calls take a moment: the buttons wait, and a failure shows under the status.
  private func run(_ work: @escaping () async throws -> Void) {
    busy = true
    message.stringValue = ""
    rebuild()
    Task {
      do {
        try await work()
      } catch {
        message.stringValue = error.localizedDescription
      }
      busy = false
      rebuild()
    }
  }
}
