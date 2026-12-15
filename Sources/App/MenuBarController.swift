import AppKit

/// Owns the status item and menus; actions are supplied by the app coordinator.
final class MenuBarController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var visibilityObservation: NSKeyValueObservation?
    private var statusMessage: AppMessage?
    private(set) var isTracking = false

    var onShowHistory: (() -> Void)?
    var onShowFavorites: (() -> Void)?
    var onShowStack: (() -> Void)?
    var onShowSettings: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onCloseWindow: (() -> Void)?
    #if DEBUG
    var onTrackingChange: ((Bool) -> Void)?
    #endif
    var onVisibilityChange: ((Bool) -> Void)?
    var availableVersion: String? {
        didSet {
            statusItem?.menu?.items.first { $0.action == #selector(checkForUpdates) }?.title = updateTitle
        }
    }

    private var updateTitle: String {
        if let availableVersion { return AppText.format("新版本 v%@", availableVersion) }
        return AppText.text("检查更新…")
    }

    func rebuild(shortcuts: ShortcutSettings) {
        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = OwnClipIcon.menuBarImage()
        item.button?.setAccessibilityLabel("OwnClip")
        item.button?.toolTip = statusMessage.map { "OwnClip · \($0.text)" } ?? "OwnClip"
        item.menu = makeStatusMenu(shortcuts: shortcuts)
        if statusItem == nil {
            statusItem = item
            item.behavior.insert(.removalAllowed)
            visibilityObservation = item.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
                // AppKit can notify during layout. Read the latest value once back on the main queue.
                DispatchQueue.main.async { self?.publishVisibility() }
            }
            publishVisibility()
        }

        let mainMenu = NSMenu()
        mainMenu.addItem(NSMenuItem())
        let file = NSMenuItem(title: AppText.text("文件"), action: nil, keyEquivalent: "")
        let fileMenu = NSMenu(title: file.title)
        let close = NSMenuItem(title: AppText.text("关闭窗口"), action: #selector(closeWindow), keyEquivalent: "w")
        close.target = self
        fileMenu.addItem(close)
        file.submenu = fileMenu
        mainMenu.addItem(file)
        NSApp.mainMenu = mainMenu
    }

    func setVisible(_ visible: Bool) {
        guard let statusItem else { return }
        statusItem.isVisible = visible
        publishVisibility()
    }

    private func publishVisibility() {
        guard let statusItem else { return }
        onVisibilityChange?(statusItem.isVisible)
    }

    func makeStatusMenu(shortcuts: ShortcutSettings) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        for (action, selector) in [(ShortcutAction.openHistory, #selector(showHistory)),
                                   (.openFavorites, #selector(showFavorites)),
                                   (.openStack, #selector(showStack))] {
            let binding = shortcuts[action]
            let entry = makeItem(action.title, selector: selector, key: binding?.menuKeyEquivalent ?? "")
            entry.keyEquivalentModifierMask = binding.map { NSEvent.ModifierFlags(rawValue: UInt($0.modifiers)) } ?? []
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        menu.addItem(makeItem(AppText.text("设置…"), selector: #selector(showSettings)))
        menu.addItem(makeItem(updateTitle, selector: #selector(checkForUpdates)))
        menu.addItem(.separator())
        menu.addItem(makeItem(AppText.text("退出 OwnClip"), selector: #selector(NSApplication.terminate(_:)), target: NSApp))
        return menu
    }

    private func makeItem(_ title: String, selector: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = target ?? self
        item.indentationLevel = 0
        return item
    }

    func contains(_ location: NSPoint) -> Bool {
        guard let statusItem, statusItem.isVisible,
              let button = statusItem.button, let window = button.window else { return false }
        return window.convertToScreen(button.convert(button.bounds, to: nil)).contains(location)
    }

    func showStatus(_ message: AppMessage) {
        statusMessage = message
        statusItem?.button?.toolTip = "OwnClip · \(message.text)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            self?.statusMessage = nil
            self?.statusItem?.button?.toolTip = "OwnClip"
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        isTracking = true
        #if DEBUG
        onTrackingChange?(true)
        #endif
    }

    func menuDidClose(_ menu: NSMenu) {
        isTracking = false
        #if DEBUG
        onTrackingChange?(false)
        #endif
    }

    @objc private func showHistory() { onShowHistory?() }
    @objc private func showFavorites() { onShowFavorites?() }
    @objc private func showStack() { onShowStack?() }
    @objc private func showSettings() { onShowSettings?() }
    @objc private func checkForUpdates() { onCheckForUpdates?() }
    @objc private func closeWindow() { onCloseWindow?() }
}
