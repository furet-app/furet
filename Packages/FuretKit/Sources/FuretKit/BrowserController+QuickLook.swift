import AppKit
import Quartz

extension BrowserController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
  func toggleQuickLook() {
    guard let panel = QLPreviewPanel.shared() else { return }
    if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
      panel.orderOut(nil)
    } else {
      panel.makeKeyAndOrderFront(nil)
    }
  }

  /// The Quick Look panel and the window's preview follow the selection.
  func refreshPreview() {
    selectionDidChange?()
    guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
      panel.dataSource === self
    else { return }
    previewPaths = selectedPaths
    panel.reloadData()
  }

  // QLPreviewPanelController is an NSObject category, so these are nonisolated;
  // AppKit only calls them on the main thread.
  nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

  nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    let panel = panel!
    MainActor.assumeIsolated {
      previewPaths = selectedPaths
      panel.dataSource = self
      panel.delegate = self
      panel.reloadData()
    }
  }

  nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    let panel = panel!
    MainActor.assumeIsolated {
      panel.dataSource = nil
      panel.delegate = nil
    }
  }

  nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
    MainActor.assumeIsolated { previewPaths.count }
  }

  nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
    MainActor.assumeIsolated { NSURL(fileURLWithPath: previewPaths[index]) }
  }

  /// Up and down in the panel move the table's selection, like Finder.
  nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
    guard event.type == .keyDown, [KeyCode.down, KeyCode.up].contains(event.keyCode) else { return false }
    nonisolated(unsafe) let event = event!
    return MainActor.assumeIsolated {
      table.keyDown(with: event)
      return true
    }
  }

  /// Zooms the panel out of the row's icon.
  nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
    let path = item.previewItemURL?.path
    return MainActor.assumeIsolated {
      guard let path, let index = listing?.indicesOf(paths: [path]).first,
        let cell = table.view(atColumn: 0, row: Int(index), makeIfNecessary: false) as? NSTableCellView,
        let icon = cell.imageView, let window = table.window
      else { return .zero }
      return window.convertToScreen(icon.convert(icon.bounds, to: nil))
    }
  }
}
