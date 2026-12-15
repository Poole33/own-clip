import AppKit

extension SmokeTests {
    static func testMenuShortcuts() throws {
        _ = NSApplication.shared
        let controller = MenuBarController()
        var shortcuts = ShortcutSettings()
        var menu = controller.makeStatusMenu(shortcuts: shortcuts)
        try check(menu.items.prefix(3).map(\.keyEquivalent) == ["v", "f", "c"]
                  && menu.items.prefix(3).allSatisfy { $0.keyEquivalentModifierMask == [.command, .shift] },
                  "Menu did not show the default global shortcuts")

        let items = menu.items
        try check(items.count == 8 && items[3].isSeparatorItem && items[6].isSeparatorItem
                  && items[4].title == AppText.text("设置…") && items[5].title == AppText.text("检查更新…")
                  && items[7].title == AppText.text("退出 OwnClip")
                  && items.filter { !$0.isSeparatorItem }.allSatisfy { $0.indentationLevel == 0 },
                  "Update, settings, and quit did not use the expected native menu layout")
        var checkedForUpdates = false
        controller.onCheckForUpdates = { checkedForUpdates = true }
        menu.performActionForItem(at: 5)
        try check(checkedForUpdates, "The menu did not dispatch Check for Updates")

        controller.availableVersion = "1.1.0"
        menu = controller.makeStatusMenu(shortcuts: shortcuts)
        try check(menu.items[5].title == AppText.format("新版本 v%@", "1.1.0"),
                  "A detected version did not replace Check for Updates in the menu")
        controller.availableVersion = nil
        menu = controller.makeStatusMenu(shortcuts: shortcuts)
        try check(menu.items[5].title == AppText.text("检查更新…"),
                  "The menu did not restore Check for Updates when the release was cleared")

        shortcuts.change(.openHistory, to: KeyBinding(7, [.control, .option], label: "X"))
        shortcuts.change(.openFavorites, to: KeyBinding(3, [.control, .option], label: "F"))
        shortcuts.change(.openStack, to: nil)
        let saved = try JSONEncoder().encode(shortcuts)
        let recovered = try JSONDecoder().decode(ShortcutSettings.self, from: saved)
        menu = controller.makeStatusMenu(shortcuts: recovered)
        try check(menu.items[0].keyEquivalent == "x" && menu.items[0].keyEquivalentModifierMask == [.control, .option],
                  "Menu ignored a saved custom shortcut")
        try check(menu.items[1].keyEquivalent == "f" && menu.items[1].keyEquivalentModifierMask == [.control, .option],
                  "Menu ignored the custom Favorites shortcut")
        try check(menu.items[2].keyEquivalent.isEmpty && menu.items[2].keyEquivalentModifierMask.isEmpty,
                  "Disabled shortcut left a menu hint")
        var openedHistory = false
        var openedFavorites = false
        var openedStack = false
        controller.onShowHistory = { openedHistory = true }
        controller.onShowFavorites = { openedFavorites = true }
        controller.onShowStack = { openedStack = true }
        menu.performActionForItem(at: 0)
        menu.performActionForItem(at: 1)
        menu.performActionForItem(at: 2)
        try check(openedHistory && openedFavorites && openedStack, "Shortcut hints changed the menu click actions")

        shortcuts.restore(.openHistory)
        shortcuts.restore(.openFavorites)
        shortcuts.restore(.openStack)
        menu = controller.makeStatusMenu(shortcuts: shortcuts)
        try check(menu.items.prefix(3).map(\.keyEquivalent) == ["v", "f", "c"],
                  "Restoring shortcuts left stale menu hints")

        let specialKeys: [(KeyBinding, Int)] = [
            (KeyBinding(126, [.control], label: "↑"), NSUpArrowFunctionKey),
            (KeyBinding(111, label: "F12"), NSF12FunctionKey),
            (KeyBinding(36, [.option], label: "Return"), NSCarriageReturnCharacter),
            (KeyBinding(51, [.command], label: "Delete"), NSBackspaceCharacter)
        ]
        for (binding, character) in specialKeys {
            shortcuts.change(.openHistory, to: binding)
            let entry = controller.makeStatusMenu(shortcuts: shortcuts).items[0]
            try check(entry.keyEquivalent == String(UnicodeScalar(character)!)
                      && entry.keyEquivalentModifierMask.rawValue == UInt(binding.modifiers),
                      "Special key \(binding.label) did not use a native menu equivalent")
        }
    }
}
