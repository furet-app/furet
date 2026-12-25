import AppKit

/// The menu bar. Browser actions travel the responder chain to the key window's BrowserController.
public enum MainMenu {
  public static func make(checkForUpdates: (target: AnyObject, action: Selector)? = nil) -> NSMenu {
    let bar = NSMenu()

    let app = submenu(of: bar, "Furet")
    app.addItem(item("About Furet", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
    app.addItem(item("Furet Pro…", #selector(AppController.showPro(_:))))
    if let checkForUpdates {
      let updates = item("Check for Updates…", checkForUpdates.action)
      updates.target = checkForUpdates.target
      app.addItem(updates)
    }
    app.addItem(.separator())
    let services = NSMenu()
    app.addItem(withTitle: String(localized: "Services", bundle: .module), action: nil, keyEquivalent: "").submenu =
      services
    NSApp.servicesMenu = services
    app.addItem(.separator())
    app.addItem(item("Hide Furet", #selector(NSApplication.hide(_:)), "h"))
    app.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
    app.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
    app.addItem(.separator())
    app.addItem(item("Quit Furet", #selector(NSApplication.terminate(_:)), "q"))

    let file = submenu(of: bar, String(localized: "File", bundle: .module))
    file.addItem(item("New Window", #selector(AppController.newWindow(_:)), "n"))
    file.addItem(item("New Tab", #selector(NSResponder.newWindowForTab(_:)), "t"))
    file.addItem(item("New Folder", #selector(BrowserController.newFolder(_:)), "n", [.command, .shift]))
    file.addItem(.separator())
    file.addItem(item("Open", #selector(BrowserController.openSelection(_:)), "o"))
    file.addItem(
      item("Open in New Tab", #selector(BrowserController.openSelectionInNewTab(_:)), "o", [.command, .control]))
    file.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w"))
    file.addItem(.separator())
    file.addItem(item("Get Info", #selector(BrowserController.getInfo(_:)), "i"))
    file.addItem(item("Rename", #selector(BrowserController.renameSelection(_:))))
    file.addItem(item("Compress", #selector(BrowserController.compress(_:))))
    file.addItem(item("Duplicate", #selector(BrowserController.duplicateSelection(_:)), "d"))
    file.addItem(item("Make Alias", #selector(BrowserController.makeAlias(_:)), "a", [.command, .control]))
    file.addItem(item("Add to Sidebar", #selector(BrowserController.addToSidebar(_:)), "t", [.command, .control]))
    file.addItem(
      item("Copy to Other Pane", #selector(BrowserController.copyToOtherPane(_:)), function(NSF5FunctionKey), []))
    file.addItem(
      item("Move to Other Pane", #selector(BrowserController.moveToOtherPane(_:)), function(NSF6FunctionKey), []))
    file.addItem(item("Quick Look", #selector(BrowserController.quickLook(_:)), "y"))
    file.addItem(item("Share…", #selector(BrowserController.share(_:))))
    file.addItem(item("Reveal in Finder", #selector(BrowserController.revealInFinder(_:)), "r"))
    let tags = file.addItem(withTitle: String(localized: "Tags", bundle: .module), action: nil, keyEquivalent: "")
    tags.submenu = NSMenu()
    tags.submenu?.delegate = TagsMenuDelegate.shared
    file.addItem(.separator())
    file.addItem(item("Move to Trash", #selector(BrowserController.moveToTrash(_:)), "\u{8}"))
    file.addItem(item("Eject", #selector(BrowserController.eject(_:)), "e"))

    let edit = submenu(of: bar, String(localized: "Edit", bundle: .module))
    edit.addItem(item("Undo", #selector(BrowserController.undo(_:)), "z"))
    edit.addItem(item("Redo", #selector(BrowserController.redo(_:)), "z", [.command, .shift]))
    edit.addItem(.separator())
    edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
    edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
    edit.addItem(item("Copy Path", #selector(BrowserController.copyPath(_:)), "c", [.command, .option]))
    edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
    edit.addItem(item("Move Item Here", #selector(BrowserController.pasteAndMove(_:)), "v", [.command, .option]))
    edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
    edit.addItem(.separator())
    edit.addItem(item("Find…", #selector(BrowserController.find(_:)), "f"))
    edit.addItem(item("Find in Contents…", #selector(BrowserController.findInContents(_:)), "f", [.command, .shift]))

    let view = submenu(of: bar, String(localized: "View", bundle: .module))
    view.addItem(item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]))
    view.addItem(item("Show Two Panes", #selector(BrowserWindowController.toggleTwoPanes(_:)), "\\"))
    view.addItem(item("Show Preview", #selector(BrowserWindowController.togglePreview(_:)), "p", [.command, .shift]))
    view.addItem(
      item("Show Hidden Files", #selector(BrowserController.toggleHiddenFiles(_:)), ".", [.command, .shift]))
    view.addItem(item("Show Folder Sizes", #selector(AppController.toggleFolderSizes(_:))))
    view.addItem(.separator())
    let sortBy = NSMenu()
    view.addItem(withTitle: String(localized: "Sort By", bundle: .module), action: nil, keyEquivalent: "").submenu =
      sortBy
    // Finder's order and shortcuts.
    let sorts: [(Column, String)] = [(.name, "1"), (.kind, "2"), (.added, "4"), (.modified, "5"), (.size, "6")]
    for (column, key) in sorts {
      let entry = NSMenuItem(title: column.title, action: #selector(BrowserController.sortBy(_:)), keyEquivalent: key)
      entry.keyEquivalentModifierMask = [.command, .option, .control]
      entry.representedObject = column.rawValue
      sortBy.addItem(entry)
    }
    sortBy.addItem(.separator())
    sortBy.addItem(item("Use as Default for All Folders", #selector(BrowserController.useSortAsDefault(_:))))
    view.addItem(.separator())
    view.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))

    let go = submenu(of: bar, String(localized: "Go", bundle: .module))
    go.addItem(item("Back", #selector(BrowserController.goBack(_:)), "["))
    go.addItem(item("Forward", #selector(BrowserController.goForward(_:)), "]"))
    go.addItem(
      item("Enclosing Folder", #selector(BrowserController.goToEnclosingFolder(_:)), arrow(NSUpArrowFunctionKey)))
    go.addItem(item("Open Selection", #selector(BrowserController.openSelection(_:)), arrow(NSDownArrowFunctionKey)))
    go.addItem(.separator())
    go.addItem(item("Go to Folder…", #selector(BrowserController.goToFolder(_:)), "g", [.command, .shift]))
    // ⌘P too, as editors open a file by name: hidden, so the menu shows Finder's shortcut once.
    let quickOpen = item("Go to Folder…", #selector(BrowserController.goToFolder(_:)), "p")
    quickOpen.isHidden = true
    quickOpen.allowsKeyEquivalentWhenHidden = true
    go.addItem(quickOpen)
    go.addItem(.separator())
    let shortcuts: [Place: (String, NSEvent.ModifierFlags)] = [
      .home: ("h", [.command, .shift]),
      .desktop: ("d", [.command, .shift]),
      .documents: ("o", [.command, .shift]),
      .downloads: ("l", [.command, .option]),
      .applications: ("a", [.command, .shift]),
    ]
    for place in Place.allCases {
      let (key, modifiers) = shortcuts[place] ?? ("", [])
      let entry = NSMenuItem(
        title: FileManager.default.displayName(atPath: place.path),
        action: #selector(BrowserController.goToPlace(_:)),
        keyEquivalent: key
      )
      entry.keyEquivalentModifierMask = modifiers
      entry.representedObject = place.path
      entry.image = NSImage(systemSymbolName: place.symbol, accessibilityDescription: nil)
      go.addItem(entry)
    }

    let window = submenu(of: bar, String(localized: "Window", bundle: .module))
    window.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
    window.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
    NSApp.windowsMenu = window

    let help = submenu(of: bar, String(localized: "Help", bundle: .module))
    NSApp.helpMenu = help
    return bar
  }

  private static func submenu(of bar: NSMenu, _ title: String) -> NSMenu {
    let menu = NSMenu(title: title)
    bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
    return menu
  }

  private static func item(
    _ title: String.LocalizationValue,
    _ action: Selector,
    _ key: String = "",
    _ modifiers: NSEvent.ModifierFlags = .command
  ) -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: title, bundle: .module), action: action, keyEquivalent: key)
    item.keyEquivalentModifierMask = modifiers
    return item
  }

  private static func function(_ key: Int) -> String { arrow(key) }

  private static func arrow(_ key: Int) -> String {
    String(UnicodeScalar(UInt16(key)).map(Character.init) ?? " ")
  }
}
