import AppKit
import Combine
import CoreGraphics
import ServiceManagement
import SwiftUI

final class AppController: NSObject, NSApplicationDelegate, ObservableObject {
    private struct StackPasteRequest {
        let target: pid_t
        let fallback: KeyBinding
        let plainText: Bool
    }

    @Published private(set) var history: [ClipSummary] = []
    @Published private(set) var favorites: [Favorite] = []
    @Published private(set) var showingFavorites = false
    @Published private(set) var favoriteSaved = 0
    @Published private(set) var editingFavoriteNoteID: String?
    var favoriteNoteDraft = ""
    @Published var query = "" {
        didSet { selected = filtered.first?.id }
    }
    @Published var selected: String?
    @Published private(set) var historyPresentation = 0
    @Published private(set) var historyFocusRequest = 0
    @Published private(set) var stack = PasteStack() {
        didSet {
            if let stackSelection, !stack.entries.contains(where: { $0.id == stackSelection }) {
                self.stackSelection = nil
            }
        }
    }
    private(set) var stackReorderRevision = 0
    @Published var stackSelection: UUID?
    @Published private(set) var stackPlainText: Bool
    @Published private(set) var collecting = false
    @Published private(set) var language = AppText.language
    @Published private(set) var interfaceLanguage = AppText.resolvedLanguage
    @Published private(set) var layout: HistoryLayout = .strip
    @Published private(set) var days = 1
    @Published private(set) var loginItemStatus: SMAppService.Status = .notRegistered
    @Published private(set) var loginItemError: AppMessage?
    @Published private(set) var menuBarIconVisible = true
    @Published private(set) var finderCutEnabled = false
    @Published private(set) var restartedForPaste = AppLaunch.reopenedForPaste
    @Published private(set) var permissionSettingsFocusRequest = 0
    @Published private(set) var contextKeysReady = false
    @Published private(set) var contextKeysWanted = false
    @Published var settingsTab: SettingsTab = .general {
        didSet {
            if settingsTab == .general, oldValue != .general { updates.check() }
        }
    }
    @Published var notice: AppMessage?
    let updates = UpdateService()

    private let clipboard = ClipboardMonitor()
    private lazy var finderMoves = FinderMoveService(clipboard: clipboard)
    private lazy var permissions = PermissionService(clipboard: clipboard)
    private lazy var pasteService = PasteService(changeCount: { [clipboard] in clipboard.changeCount })
    private let windows = WindowCoordinator()
    private let menuBar = MenuBarController()
    private let shortcutService = ShortcutService()
    private var serviceObservations: Set<AnyCancellable> = []

    var shortcuts: ShortcutSettings { shortcutService.bindings }
    var recording: ShortcutAction? {
        get { shortcutService.recording }
        set { shortcutService.recording = newValue }
    }
    var shortcutError: AppMessage? { shortcutService.error }

    var directPaste: Bool { permissions.directPaste }
    var accessibilityTrusted: Bool { permissions.accessibilityTrusted }
    var pastePermissionReview: PastePermissionReview { permissions.pastePermissionReview }
    var restartingForPaste: Bool { permissions.restartingForPaste }
    var restartError: AppMessage? { permissions.restartError }
    var pasteboardDenied: Bool { permissions.pasteboardDenied }
    private var historyPanel: ClipPanel? { windows.historyPanel }
    private var stackPanel: ClipPanel? { windows.stackPanel }
    private var settingsWindow: NSWindow? { windows.settingsWindow }
    private var trackingStatusMenu: Bool { menuBar.isTracking }

    private static let stackPlainTextPreferenceKey = "sequentialPastePlainText"
    private let preferences: UserDefaults
    private let contextKeys = ContextKeys()
    private let previewCache = PreviewCache()
    private let loginItem = SMAppService.mainApp
    private var store: HistoryStore?
    // Polling deadlines use uptime so wall clock changes cannot delay them.
    private var nextPurge: TimeInterval = 0
    private var pollTimer: Timer?
    private var localEvents: Any?
    private var pointerMonitor: Any?
    private var localeObserver: NSObjectProtocol?
    private var workspaceObserver: NSObjectProtocol?
    private var windowObserver: NSObjectProtocol?
    private var lastApplication: NSRunningApplication?
    private var historyTarget: NSRunningApplication?
    private var queuedPastes: [StackPasteRequest] = []
    private var pasteScheduled = false
    private var pasteRestartPromptPending = false
    private var showingUpdateAlert = false
    private var lastHotKey: (ShortcutAction, TimeInterval)?

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        stackPlainText = preferences.object(forKey: Self.stackPlainTextPreferenceKey) as? Bool ?? true
        super.init()
    }

    var filtered: [ClipSummary] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if showingFavorites {
            if text.isEmpty { return favorites.map(\.clip) }
            return favorites.filter { matches($0.clip, search: text) || $0.note.localizedStandardContains(text) }.map(\.clip)
        }
        if text.isEmpty { return history }
        return history.filter { matches($0, search: text) }
    }

    private func matches(_ clip: ClipSummary, search: String) -> Bool {
        [clip.displayTitle, clip.searchable, clip.source, clip.kind.label].contains { $0.localizedStandardContains(search) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        localeObserver = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            self?.refreshLanguage()
        }
        layout = preferences.string(forKey: "layout").flatMap(HistoryLayout.init(rawValue:)) ?? .strip
        days = min(7, max(1, preferences.object(forKey: "retentionDays") as? Int ?? 1))
        finderCutEnabled = preferences.bool(forKey: "finderCut")
        clipboard.synchronize()
        rememberFrontApp()
        do {
            store = try HistoryStore.openDefault()
            prune()
            history = try store?.history() ?? []
            favorites = try store?.favorites() ?? []
        } catch { notice = .init(AppText.errorDescription(error)) }

        connectServices()
        shortcutService.start()
        menuBar.rebuild(shortcuts: shortcuts)
        contextKeys.onKeyDown = { [weak self] event in self?.intercept(event) == true }
        refreshPermissions()
        refreshLoginItemStatus()
        startMonitoringEvents()
        startPolling()
        if restartedForPaste || !preferences.bool(forKey: "didShowSettings") || !directPaste {
            preferences.set(true, forKey: "didShowSettings")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if restartedForPaste || !directPaste { showPermissionSettings() }
                else { showSettings() }
                showPasteAccessOnboarding()
            }
        }
        UpdateInstaller.markStartupReady()
        if CommandLine.arguments.contains(UpdateInstaller.rollbackArgument) {
            DispatchQueue.main.async { [weak self] in self?.showUpdateFailure(UpdateError.install) { self?.checkForUpdates() } }
        }
        updates.check()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard pollTimer != nil else { return false }
        permissions.reviewPasteAccess()
        if !directPaste || pastePermissionReview == .restartRequired {
            showPermissionSettings()
            showPasteAccessOnboarding()
            showPasteRestartPromptIfNeeded()
        } else {
            showHistory()
        }
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard pollTimer != nil else { return }
        windows.focusSettingsAfterActivation()
        refreshLanguage()
        #if DEBUG
        recordSettingsFocus("application.didBecomeActive")
        #endif
        permissions.reviewPasteAccess()
        refreshLoginItemStatus()
    }

    func applicationDidResignActive(_ notification: Notification) {
        windows.cancelSettingsFocus()
        #if DEBUG
        recordSettingsFocus("application.didResignActive")
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTimer?.invalidate()
        store?.waitForPendingWrites()
        contextKeys.stop()
        if let localEvents { NSEvent.removeMonitor(localEvents) }
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        if let localeObserver { NotificationCenter.default.removeObserver(localeObserver) }
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        windows.stopObserving()
    }

    private func startMonitoringEvents() {
        localEvents = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown { return handleLocalKey(event) ? nil : event }
            return handleNoteClick(event) ? event : nil
        }
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let panel = historyPanel, panel.isVisible, panel.attachedSheet == nil, !trackingStatusMenu else { return }
            guard commitFavoriteNote() else { return }
            let location = NSEvent.mouseLocation
            guard !panel.frame.contains(location), !menuBar.contains(location),
                  !(settingsWindow?.isVisible == true && settingsWindow?.frame.contains(location) == true) else { return }
            hideHistory()
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                              object: nil, queue: .main) { [weak self] event in
            guard let self else { return }
            #if DEBUG
            if settingsWindow?.isVisible == true {
                recordSettingsFocus("workspace.didActivateApplication")
            }
            #endif
            if !trackingStatusMenu, let previous = historyTarget, let front = frontApplication(),
               front.processIdentifier != previous.processIdentifier, front.bundleIdentifier != "com.apple.controlcenter" {
                hideHistory()
            }
            rememberFrontApp()
            let active = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let active, active.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                windows.cancelSettingsFocus()
            }
            permissions.observeActiveApplication(active?.bundleIdentifier)
        }
        windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                                  object: nil, queue: .main) { [weak self] event in
            guard let self, event.object as? NSWindow === settingsWindow else { return }
            #if DEBUG
            recordSettingsFocus("settings.willClose")
            #endif
            windows.cancelSettingsFocus()
            recording = nil
            DispatchQueue.main.async { [weak self] in self?.restoreHistoryFocus() }
        }
        #if DEBUG
        windows.startObservingFocus()
        #endif
    }

    private func startPolling() {
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func connectServices() {
        permissions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &serviceObservations)
        shortcutService.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &serviceObservations)
        shortcutService.onAction = { [weak self] action in self?.globalAction(action) }
        shortcutService.onBindingsChange = { [weak self] in
            guard let self else { return }
            menuBar.rebuild(shortcuts: shortcuts)
            refreshPermissions()
        }
        permissions.onAccessChange = { [weak self] in self?.updateContextKeys() }
        permissions.onRestartRequired = { [weak self] in
            self?.pasteRestartPromptPending = true
            self?.showPasteRestartPromptIfNeeded()
        }
        finderMoves.beforeCopy = { [weak self] in self?.pollClipboard() }
        finderMoves.onCapture = { [weak self] payload in self?.save(payload) }
        finderMoves.onStatus = { [weak menuBar] message in menuBar?.showStatus(message) }
        #if DEBUG
        windows.isTrackingMenu = { [weak menuBar] in menuBar?.isTracking == true }
        #endif
        menuBar.onShowHistory = { [weak self] in self?.showHistoryFromStatusMenu(favorites: false) }
        menuBar.onShowFavorites = { [weak self] in self?.showHistoryFromStatusMenu(favorites: true) }
        menuBar.onShowStack = { [weak self] in self?.showStack() }
        menuBar.onShowSettings = { [weak self] in self?.showSettingsFromStatusMenu() }
        menuBar.onCheckForUpdates = { [weak self] in
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                guard let self else { return }
                if updates.availableRelease != nil { installAvailableUpdate() }
                else { checkForUpdates() }
            }
        }
        updates.$availableRelease.map { $0?.version }.removeDuplicates().sink { [weak menuBar] version in
            menuBar?.availableVersion = version
        }.store(in: &serviceObservations)
        updates.onCheckResult = { [weak self] result in self?.showUpdateResult(result) }
        updates.onManualDownload = { NSWorkspace.shared.open($0) }
        updates.onReadyToQuit = {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
        }
        updates.onInstallFailure = { [weak self] release, error in
            if (error as? UpdateError) == .destination {
                self?.showUpdateAlert(title: AppText.text("更新失败"), message: error.localizedDescription,
                                      primary: AppText.text("前往下载"), style: .warning) {
                    NSWorkspace.shared.open(release.page)
                }
            } else {
                self?.showUpdateFailure(error) { self?.beginUpdate(release) }
            }
        }
        menuBar.onCloseWindow = { [weak self] in _ = self?.closeWindow(NSApp.keyWindow) }
        menuBar.onVisibilityChange = { [weak self] visible in
            guard let self, menuBarIconVisible != visible else { return }
            menuBarIconVisible = visible
        }
        #if DEBUG
        menuBar.onTrackingChange = { [weak self] tracking in
            self?.recordSettingsFocus(tracking ? "menu.willOpen" : "menu.didClose")
        }
        #endif
    }

    private func globalAction(_ action: ShortcutAction) {
        if let recording, let binding = shortcuts[action], NSApp.keyWindow === settingsWindow {
            changeShortcut(recording, binding: binding)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastHotKey, lastHotKey.0 == action, now - lastHotKey.1 < 0.33 { return }
        lastHotKey = (action, now)
        switch action {
        case .openHistory, .openFavorites:
            let favorites = action == .openFavorites
            if historyPanel?.isVisible == true, showingFavorites == favorites {
                hideHistory()
            } else {
                showHistory(favorites: favorites)
            }
        case .openStack:
            hideHistory()
            showStack()
        default:
            break
        }
    }

    @objc func showHistory() { showHistory(favorites: false) }

    private func showHistoryFromStatusMenu(favorites: Bool) {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            self?.showHistory(favorites: favorites)
        }
    }

    private func showHistory(favorites: Bool) {
        if let panel = historyPanel, panel.isVisible {
            guard panel.attachedSheet == nil else { return }
            selectHistoryList(favorites: favorites)
            panel.makeKeyAndOrderFront(nil)
            if editingFavoriteNoteID == nil { historyFocusRequest += 1 }
            return
        }
        pasteService.cancel()
        windows.dismissFeedback()
        rememberFrontApp()
        refreshPermissions()
        historyTarget = frontApplication() ?? lastApplication
        tick()
        prune()
        showingFavorites = favorites
        query = ""
        windows.showHistory(model: self)
        historyPresentation += 1
    }

    func selectHistoryList(favorites: Bool) {
        guard showingFavorites != favorites, commitFavoriteNote() else { return }
        showingFavorites = favorites
        query = ""
        historyPresentation += 1
    }

    func hideHistory() {
        guard commitFavoriteNote() else { return }
        if let panel = historyPanel, let sheet = panel.attachedSheet {
            panel.endSheet(sheet, returnCode: .cancel)
        }
        historyPanel?.orderOut(nil)
        historyTarget = nil
    }

    @objc func showStack() {
        if trackingStatusMenu {
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                self?.presentStack(requestFocus: true)
            }
        } else {
            presentStack(requestFocus: true)
        }
    }

    private func presentStack(requestFocus: Bool) {
        rememberFrontApp()
        refreshPermissions()
        pollClipboard()
        if stackPanel?.isVisible != true || !collecting { collecting = true }
        windows.showStack(model: self, requestFocus: requestFocus)
        updateContextKeys()
    }

    func closeStack() {
        if let panel = stackPanel, let sheet = panel.attachedSheet {
            panel.endSheet(sheet, returnCode: .cancel)
        }
        stackPanel?.orderOut(nil)
        collecting = false
        stack = PasteStack()
        queuedPastes.removeAll()
        updateContextKeys()
    }

    func addToStack(_ clip: ClipSummary) {
        presentStack(requestFocus: false)
        append(clip)
    }

    private func append(_ clip: ClipSummary) {
        stack.append(clip)
    }

    func setStackPasteMode(_ mode: StackPasteMode) { stack.setMode(mode) }

    func setStackPlainText(_ enabled: Bool) {
        stackPlainText = enabled
        preferences.set(enabled, forKey: Self.stackPlainTextPreferenceKey)
    }

    func reverseStack() { stack.reverse() }

    func reorderStack(_ ids: [UUID]) -> Bool {
        var reordered = stack
        guard reordered.reorder(ids) else { return false }
        stackReorderRevision += 1
        if stackSelection == nil { stackSelection = stack.next?.id }
        stack = reordered
        return true
    }

    func removeStackEntry(_ id: UUID) {
        stack.removeAll { $0.id == id }
        closeStackIfFinished()
    }

    private func closeStackIfFinished() {
        if stackPanel?.isVisible == true && stack.isEmpty && !collecting && !pasteScheduled { closeStack() }
    }

    func pasteNextFromPanel() {
        let target = frontApplication() ?? lastApplication
        if let target { enqueuePaste(to: target.processIdentifier, fallback: .systemPaste) }
    }

    private func showSettingsFromStatusMenu() {
        #if DEBUG
        recordSettingsFocus("menu.settingsAction")
        #endif
        let screen = screenUnderPointer()
        // Wait until AppKit leaves menu tracking before ordering the window.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            #if DEBUG
            self?.recordSettingsFocus("menu.settingsAction.deferred")
            #endif
            self?.openSettings(on: screen)
        }
    }

    func checkForUpdates() {
        guard !showingUpdateAlert else { return }
        switch updates.state {
        case .idle, .checking:
            updates.check(manual: true)
        case .downloading, .verifying, .installing:
            showSettings()
        }
    }

    private func showUpdateResult(_ result: Result<UpdateRelease?, Error>) {
        switch result {
        case .success(.some):
            showSettings()
        case .success(nil):
            showUpdateAlert(
                title: AppText.text("已是最新版本"),
                message: AppText.format("OwnClip v%@ 已是当前最新版本。", updates.currentVersion),
                primary: AppText.text("确认")
            )
        case .failure(let error):
            showUpdateFailure(error) { [weak self] in self?.checkForUpdates() }
        }
    }

    func installAvailableUpdate() {
        guard !showingUpdateAlert, let release = updates.availableRelease else { return }
        beginUpdate(release)
    }

    private func beginUpdate(_ release: UpdateRelease) {
        openSettings(on: screenUnderPointer(), checkForUpdates: false)
        updates.install(release)
    }

    private func showUpdateFailure(_ error: Error, retry: @escaping () -> Void) {
        showUpdateAlert(title: AppText.text("更新失败"), message: error.localizedDescription,
                        primary: AppText.text("重试"), style: .warning, action: retry)
    }

    private func showUpdateAlert(title: String, message: String, primary: String,
                                 style: NSAlert.Style = .informational, action: (() -> Void)? = nil) {
        guard !showingUpdateAlert else { return }
        showingUpdateAlert = true
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: primary)
        if action != nil { alert.addButton(withTitle: AppText.text("取消")).keyEquivalent = "\u{1b}" }
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            self?.showingUpdateAlert = false
            if response == .alertFirstButtonReturn { action?() }
        }
        if let window = settingsWindow, window.isVisible, window.attachedSheet == nil {
            // AppKit can hide the default application icon on a sheet.
            if let iconURL = Bundle.main.url(forResource: "OwnClip", withExtension: "icns") {
                alert.icon = NSImage(contentsOf: iconURL)
            }
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            finish(alert.runModal())
        }
    }

    func showSettings() {
        openSettings(on: screenUnderPointer())
    }

    func showSettingsFromHistory() {
        openSettings(on: historyPanel?.screen ?? screenUnderPointer())
    }

    private func openSettings(on screen: NSScreen?, checkForUpdates: Bool = true) {
        refreshPermissions()
        refreshLoginItemStatus()
        windows.showSettings(model: self, on: screen)
        if checkForUpdates, settingsTab == .general { updates.check() }
    }

    #if DEBUG
    private func recordSettingsFocus(_ phase: String) { windows.recordSettingsFocus(phase) }
    #endif

    private func restoreHistoryFocus() {
        let foreground = frontApplication()
        guard foreground == nil || foreground?.processIdentifier == historyTarget?.processIdentifier,
              settingsWindow?.isVisible != true,
              let panel = historyPanel, panel.isVisible, panel.isOnActiveSpace else { return }
        panel.makeKeyAndOrderFront(nil)
        historyFocusRequest += 1
    }

    func showPermissionSettings() {
        settingsTab = .general
        permissionSettingsFocusRequest += 1
        if historyPanel?.isKeyWindow == true { showSettingsFromHistory() } else { showSettings() }
    }

    private func screenUnderPointer() -> NSScreen? { windows.screenUnderPointer() }

    func setLanguage(_ value: AppLanguage) {
        guard language != value else { return }
        AppText.language = value
        value.save()
        language = value
        refreshLanguage(force: true)
    }

    private func refreshLanguage(force: Bool = false) {
        let resolved = AppText.resolvedLanguage
        guard force || interfaceLanguage != resolved else { return }
        interfaceLanguage = resolved
        menuBar.rebuild(shortcuts: shortcuts)
        settingsWindow?.title = AppText.text("OwnClip 设置")
        historyPanel?.title = AppText.History.windowTitle
        stackPanel?.title = AppText.SequentialPaste.windowTitle
        if let panel = stackPanel, panel.isVisible { windows.placeStack(panel, interfaceLanguage: interfaceLanguage) }
    }

    func setLayout(_ value: HistoryLayout) {
        layout = value
        preferences.set(value.rawValue, forKey: "layout")
        if let panel = historyPanel, panel.isVisible { windows.placeHistory(panel, layout: layout, on: panel.screen) }
    }

    var launchAtLogin: Bool { loginItemStatus == .enabled || loginItemStatus == .requiresApproval }

    func setMenuBarIconVisible(_ visible: Bool) { menuBar.setVisible(visible) }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginItemError = nil
        do {
            if enabled { try loginItem.register() } else { try loginItem.unregister() }
        } catch {
            loginItemError = .init(AppText.errorDescription(error))
        }
        refreshLoginItemStatus()
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    private func refreshLoginItemStatus() {
        let status = loginItem.status
        if loginItemStatus != status { loginItemStatus = status }
    }

    func setDays(_ value: Int) {
        days = min(7, max(1, value))
        preferences.set(days, forKey: "retentionDays")
        prune()
    }

    func setFinderCut(_ enabled: Bool) {
        finderCutEnabled = enabled
        preferences.set(enabled, forKey: "finderCut")
        if !enabled { finderMoves.cancel() }
        refreshPermissions()
    }

    func changeShortcut(_ action: ShortcutAction, binding: KeyBinding?) { shortcutService.change(action, binding: binding) }
    func restoreShortcut(_ action: ShortcutAction) { shortcutService.restore(action) }
    func restoreShortcuts() { shortcutService.restoreAll() }
    func recordShortcut(_ action: ShortcutAction?) { shortcutService.record(action) }

    private func handleNoteClick(_ event: NSEvent) -> Bool {
        guard editingFavoriteNoteID != nil else { return true }
        if let panel = historyPanel, event.window === panel, let editor = panel.firstResponder as? NSTextView {
            let field: NSView = (editor.delegate as? NSTextField) ?? editor as NSView
            if field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { return true }
        }
        return commitFavoriteNote()
    }

    private func handleLocalKey(_ event: NSEvent) -> Bool {
        let window = event.window ?? NSApp.keyWindow
        if KeyBinding.systemClose.matches(event) {
            return closeWindow(window)
        }
        if KeyBinding.systemCancel.matches(event) {
            if window === historyPanel, editingFavoriteNoteID != nil {
                if (window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
                cancelFavoriteNote()
                return true
            }
            if window === settingsWindow, recording != nil, window?.attachedSheet == nil {
                recording = nil
                return true
            }
            return closeWindow(window)
        }
        if window === settingsWindow, let recording {
            if let key = KeyBinding(event: event) { changeShortcut(recording, binding: key) }
            return true
        }
        for action in ShortcutAction.globalActions where shortcuts[action]?.matches(event) == true {
            if !event.isARepeat { globalAction(action) }
            return true
        }
        if window?.sheetParent != nil || window?.attachedSheet != nil { return false }
        if window === stackPanel, stackPanel?.isVisible == true, handleStackKey(event) { return true }
        guard let window, window === historyPanel, window.isVisible else { return false }
        return handleHistoryKey(event, in: window)
    }

    private func handleStackKey(_ event: NSEvent) -> Bool {
        if shortcuts[.close]?.matches(event) == true { closeStack(); return true }
        if shortcuts[.stackReverse]?.matches(event) == true { reverseStack(); return true }
        if shortcuts[.stackPaste]?.matches(event) == true { pasteNextFromPanel(); return true }
        if shortcuts[.saveFavorite]?.matches(event) == true {
            if !event.isARepeat, let entry = stack.entries.first(where: { $0.id == stackSelection }) {
                addFavorite(entry.clip, from: stackPanel)
            }
            return true
        }
        if let action = [ShortcutAction.previous, .next, .left, .right].first(where: { shortcuts[$0]?.matches(event) == true }) {
            let offset = action == .previous || action == .left ? -1 : 1
            if let id = selectionAfterMoving(in: stack.entries, from: stackSelection, by: offset) {
                stackSelection = id
            }
            return true
        }
        return false
    }

    private func handleHistoryKey(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard editingFavoriteNoteID == nil else { return false }
        let exact = ShortcutAction.allCases.first { action in
            (action.scope == .historyPanel || action.scope == .panel) && shortcuts[action]?.matches(event) == true
        }
        let keypadAlias = [ShortcutAction.paste, .pastePlain].first {
            shortcuts[$0]?.matches(event, allowKeypadEnter: true) == true
        }
        guard let action = exact ?? keypadAlias else { return false }
        if let index = action.quickIndex {
            let clips = filtered
            if clips.indices.contains(index) { paste(clips[index]) }
            return true
        }
        switch action {
        case .close:
            hideHistory()
        case .paste, .pastePlain:
            let clips = filtered
            if let clip = clips.first(where: { $0.id == selected }) ?? clips.first { paste(clip, plainText: action == .pastePlain) }
        case .saveFavorite:
            if !showingFavorites, !event.isARepeat, let clip = filtered.first(where: { $0.id == selected }) {
                if favorite(for: clip.id) == nil { addFavorite(clip) }
                else { removeFavorite(clip) }
            }
        case .previous, .next, .left, .right:
            if (action == .left || action == .right) && !query.isEmpty && window.firstResponder is NSTextView {
                return false
            }
            let offset = action == .previous || action == .left ? -1 : 1
            if let id = selectionAfterMoving(in: filtered, from: selected, by: offset) {
                selected = id
            }
        default:
            return false
        }
        return true
    }

    @discardableResult
    private func closeWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        let owner = window.sheetParent ?? window
        guard owner === historyPanel || owner === stackPanel || owner === settingsWindow else { return false }
        // Dismiss a confirmation first, preserving its parent and its cancel action.
        if let sheet = owner.attachedSheet {
            if let button = cancelButton(in: sheet.contentView) {
                button.performClick(nil)
            } else {
                owner.endSheet(sheet, returnCode: .cancel)
                sheet.orderOut(nil)
            }
        } else if owner === historyPanel {
            hideHistory()
        } else if owner === stackPanel {
            closeStack()
        } else {
            owner.performClose(nil)
        }
        return true
    }

    private func cancelButton(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.isEnabled, button.keyEquivalent == "\u{1b}" { return button }
        return view.subviews.lazy.compactMap { self.cancelButton(in: $0) }.first
    }

    private func selectionAfterMoving<Entry: Identifiable>(in entries: [Entry], from selection: Entry.ID?,
                                                           by offset: Int) -> Entry.ID? {
        guard !entries.isEmpty else { return nil }
        let position = entries.firstIndex { $0.id == selection } ?? (offset < 0 ? entries.count : -1)
        return entries[min(entries.count - 1, max(0, position + offset))].id
    }

    func shortcutForQuickItem(at index: Int) -> String? {
        guard index < 10, let action = ShortcutAction(rawValue: ShortcutAction.quick1.rawValue + index) else { return nil }
        return shortcuts[action]?.label
    }

    private func tick() {
        pollClipboard()
        let now = ProcessInfo.processInfo.systemUptime
        if now >= nextPurge { prune() }
        permissions.refreshIfNeeded()
        showPasteRestartPromptIfNeeded()
    }

    @discardableResult private func pollClipboard() -> ClipboardPayload? {
        guard let change = clipboard.poll() else { return nil }
        finderMoves.clipboardDidChange(to: change.revision)
        if let payload = change.payload { save(payload) }
        return change.payload
    }

    private func save(_ payload: ClipboardPayload) {
        guard let store else { return }
        let source = frontApplication()?.localizedName ?? lastApplication?.localizedName ?? ""
        let clip = payload.summary(source: source)
        do {
            try store.save(payload, summary: clip)
            history.removeAll { $0.id == clip.id }
            history.insert(clip, at: 0)
            if selected == nil { selected = filtered.first?.id }
            if collecting { append(clip) }
        } catch { notice = .init(AppText.errorDescription(error)) }
    }

    private func prune() {
        nextPurge = ProcessInfo.processInfo.systemUptime + 60
        guard let store else { return }
        do {
            let cutoff = Date().addingTimeInterval(-Double(days) * 24 * 60 * 60)
            let expired = try store.purge(before: cutoff)
            if !expired.isEmpty { removeFromViews(expired) }
        } catch { reloadAfterError(error) }
    }

    func removeHistory(_ clip: ClipSummary) {
        do {
            try store?.remove(clip.id)
            removeFromViews([clip.id])
        } catch { reloadAfterError(error) }
    }

    func reorderHistory(_ ids: [String], favorites: Bool) -> Bool {
        guard let store, showingFavorites == favorites, editingFavoriteNoteID == nil else { return false }
        let expected: [String]
        if favorites {
            guard let reordered = ItemOrder.replacing(self.favorites, with: ids, id: { $0.clip.id }) else { return false }
            expected = reordered.map(\.clip.id)
            self.favorites = reordered
        } else {
            guard let reordered = ItemOrder.replacing(history, with: ids, id: { $0.id }) else { return false }
            expected = reordered.map(\.id)
            history = reordered
        }
        store.reorderAsync(ids, favorites: favorites) { [weak self, weak store] result in
            guard let self, let store, self.store === store else { return }
            // A successful write confirms the UI order. Reload only when the database differs.
            if (try? result.get()) == expected { return }
            if case .failure(let error) = result { notice = .init(AppText.errorDescription(error)) }
            do {
                if favorites { self.favorites = try store.favorites() }
                else { history = try store.history() }
                restoreVisibleSelection()
            } catch {
                notice = .init(AppText.errorDescription(error))
            }
        }
        return true
    }

    func clearHistory() {
        do {
            try store?.clear()
            removeFromViews(Set(history.map(\.id)))
        } catch { reloadAfterError(error) }
    }

    private func removeFromViews(_ ids: Set<String>) {
        history.removeAll { ids.contains($0.id) }
        stack.removeAll { ids.contains($0.clip.id) }
        previewCache.remove(ids)
        if !showingFavorites, let selected, ids.contains(selected) { self.selected = filtered.first?.id }
        closeStackIfFinished()
    }

    func favorite(for id: String) -> Favorite? {
        favorites.first { $0.clip.id == id }
    }

    func addFavorite(_ clip: ClipSummary) { addFavorite(clip, from: historyPanel) }

    private func addFavorite(_ clip: ClipSummary, from panel: NSPanel?) {
        guard let store else { return }
        do {
            switch try store.saveFavorite(clip) {
            case .added:
                favorites = try store.favorites()
                favoriteSaved += 1
            case .alreadySaved:
                break
            case .full:
                guard let panel, panel.attachedSheet == nil else { return }
                let alert = NSAlert()
                alert.messageText = AppText.text("收藏列表已满")
                alert.informativeText = AppText.text("请先移除一条收藏。")
                alert.addButton(withTitle: AppText.text("确认"))
                alert.beginSheetModal(for: panel, completionHandler: nil)
            }
        } catch { notice = .init(AppText.errorDescription(error)) }
    }

    func removeFavorite(_ clip: ClipSummary) {
        guard let store else { return }
        do {
            try store.removeFavorite(clip.id)
        } catch { notice = .init(AppText.errorDescription(error)) }
        do {
            try refreshFavoritesAfterRemoval(from: store)
        } catch {
            notice = .init(AppText.errorDescription(error))
        }
    }

    private func refreshFavoritesAfterRemoval(from store: HistoryStore) throws {
        let available = try store.favorites()
        let referenced = Set(history.map(\.id)).union(available.map { $0.clip.id })
        let removed = Set(favorites.map { $0.clip.id }).subtracting(referenced)
        favorites = available
        if !removed.isEmpty {
            stack.removeAll { removed.contains($0.clip.id) }
            previewCache.remove(removed)
            closeStackIfFinished()
        }
        if let editingFavoriteNoteID, favorite(for: editingFavoriteNoteID) == nil { cancelFavoriteNote() }
        restoreVisibleSelection()
    }

    func editFavoriteNote(_ clip: ClipSummary) {
        guard showingFavorites, editingFavoriteNoteID != clip.id, commitFavoriteNote(),
              let favorite = favorite(for: clip.id) else { return }
        selected = clip.id
        favoriteNoteDraft = favorite.note
        editingFavoriteNoteID = clip.id
    }

    func cancelFavoriteNote() {
        editingFavoriteNoteID = nil
        historyFocusRequest += 1
    }

    @discardableResult
    func commitFavoriteNote(restoreSearchFocus: Bool = false) -> Bool {
        guard let id = editingFavoriteNoteID else { return true }
        if let editor = historyPanel?.firstResponder as? NSTextView, editor.hasMarkedText() {
            editor.unmarkText()
        }
        let note = favoriteNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let favorite = favorite(for: id), favorite.note != note, !saveFavoriteNote(note, for: favorite.clip) { return false }
        editingFavoriteNoteID = nil
        if restoreSearchFocus { historyFocusRequest += 1 }
        return true
    }

    @discardableResult
    func saveFavoriteNote(_ text: String, for clip: ClipSummary) -> Bool {
        guard let store else { return false }
        do {
            try store.updateFavoriteNote(text, for: clip.id)
            favorites = try store.favorites()
            restoreVisibleSelection()
            return true
        } catch {
            notice = .init(AppText.errorDescription(error))
            return false
        }
    }

    private func restoreVisibleSelection() {
        let clips = filtered
        if !clips.contains(where: { $0.id == selected }) { selected = clips.first?.id }
    }

    private func reloadAfterError(_ error: Error) {
        notice = .init(AppText.errorDescription(error))
        if let available = try? store?.history() {
            let remaining = Set(available.map(\.id))
            removeFromViews(Set(history.map(\.id)).subtracting(remaining))
            history = available
        }
    }

    func thumbnail(for clip: ClipSummary) async -> NSImage? {
        await previewCache.image(for: clip, payloadFile: store?.payloadFile(for: clip.id))
    }

    func cachedThumbnail(for id: String) -> NSImage? { previewCache.cachedImage(for: id) }

    func copy(_ clip: ClipSummary, plainText: Bool = false) {
        pollClipboard()
        if write(clip, plainText: plainText) { hideHistory() }
    }

    func paste(_ clip: ClipSummary, plainText: Bool = false) {
        pollClipboard()
        refreshPermissions()
        let target = historyTarget ?? frontApplication() ?? lastApplication
        let screen = historyPanel?.screen
        guard write(clip, plainText: plainText) else { return }
        hideHistory()
        pasteService.cancel()
        guard let target, !target.isTerminated else {
            showPasteFeedback(AppText.text("已复制，按 ⌘V 手动粘贴"), on: screen)
            return
        }
        if frontApplication() == nil && !target.isActive {
            NSApp.yieldActivation(to: target)
            _ = target.activate()
        }
        guard directPaste else {
            showPasteFeedback(AppText.text("已复制，按 ⌘V 手动粘贴"), on: screen)
            return
        }
        pasteService.pasteWhenFocused(target, revision: clipboard.revision) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .sent:
                break
            case .clipboardChanged:
                showPasteFeedback(AppText.text("剪贴板已更新，请重新选择历史记录"), on: screen)
            case .sendFailed:
                refreshPermissions()
                showPasteFeedback(AppText.text("已复制，按 ⌘V 手动粘贴"), on: screen)
            case .manualPasteRequired:
                showPasteFeedback(AppText.text("已复制，按 ⌘V 手动粘贴"), on: screen)
            }
        }
    }

    private func write(_ clip: ClipSummary, plainText: Bool) -> Bool {
        do {
            guard let store else { return false }
            let payload = try store.read(clip.id)
            if !plainText, let missing = payload.missingFile {
                notice = .init(AppText.format("源文件已不可用：%@", missing.lastPathComponent))
                return false
            }
            if plainText, payload.plainText == nil {
                notice = .init(AppText.text("这条记录没有可粘贴的文本。"))
                return false
            }
            guard clipboard.write(payload, plainText: plainText) else {
                notice = .init(AppText.text("无法写入系统剪贴板。"))
                return false
            }
            finderMoves.clearPendingMove()
            notice = nil
            return true
        } catch {
            notice = .init(AppText.format("无法读取这条记录。%@", AppText.errorDescription(error)))
            return false
        }
    }

    private func enqueuePaste(to target: pid_t, fallback: KeyBinding) {
        queuedPastes.append(StackPasteRequest(target: target, fallback: fallback, plainText: stackPlainText))
        if !pasteScheduled { performQueuedPaste() }
    }

    private func performQueuedPaste() {
        guard !queuedPastes.isEmpty else {
            pasteScheduled = false
            closeStackIfFinished()
            return
        }
        pasteScheduled = true
        performStackPaste(queuedPastes.removeFirst())
        // Keep the panel and event tap in place until the paste queue has drained.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.performQueuedPaste() }
    }

    private func performStackPaste(_ request: StackPasteRequest) {
        pollClipboard()
        guard frontApplication()?.processIdentifier == request.target else {
            notice = .init(AppText.text("请在目标应用中粘贴。"))
            return
        }
        guard let entry = stack.next else {
            if directPaste { _ = ContextKeys.send(request.fallback, to: request.target, directlyToProcess: true) }
            return
        }
        let plainText = request.plainText && entry.clip.kind.canPasteAsText
        guard write(entry.clip, plainText: plainText) else { return }
        if directPaste {
            // The floating panel can be the key window even while the target app is frontmost.
            guard ContextKeys.send(.systemPaste, to: request.target, directlyToProcess: true) else {
                notice = .init(AppText.text("无法发送粘贴操作。可重试当前条目。"))
                return
            }
        } else {
            showStatus(AppText.text("已放入剪贴板，请手动粘贴"))
        }
        collecting = false
        stack.finishPaste(entry)
    }

    private func intercept(_ event: CGEvent) -> Bool {
        guard historyPanel?.isVisible != true, let front = frontApplication() else { return false }
        if stackPanel?.isKeyWindow == true, shortcuts[.saveFavorite]?.matches(event) == true { return false }
        let pid = front.processIdentifier
        let isRepeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if finderCutEnabled, accessibilityTrusted, finderMoves.handle(event, in: front, shortcuts: shortcuts) {
            return true
        }
        if !stack.isEmpty, shortcuts[.stackReverse]?.matches(event) == true {
            if !isRepeated { DispatchQueue.main.async { [weak self] in self?.reverseStack() } }
            return true
        }
        if let key = shortcuts[.stackPaste], key.matches(event),
           !stack.isEmpty || (collecting && clipboard.changeCount != clipboard.revision) {
            if !isRepeated { DispatchQueue.main.async { [weak self] in self?.enqueuePaste(to: pid, fallback: key) } }
            return true
        }
        return false
    }

    func requestAccessibility() { permissions.requestAccessibility() }

    func requestPasteAccess() {
        permissions.requestPasteAccess { showPermissionSettings() }
    }

    private func showPasteAccessOnboarding() {
        guard permissions.needsAuthorizationPrompt, let window = settingsWindow,
              window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = AppText.text("开启自动粘贴")
        alert.informativeText = AppText.History.pastePermission
        alert.addButton(withTitle: AppText.text("打开系统设置"))
        alert.addButton(withTitle: AppText.text("稍后"))
        alert.buttons[1].keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.requestPasteAccess() }
        }
    }

    private func showPasteRestartPromptIfNeeded() {
        guard pasteRestartPromptPending else { return }
        guard pastePermissionReview == .restartRequired else {
            pasteRestartPromptPending = false
            return
        }
        // Wait until the user returns, and let any existing sheet finish first.
        guard NSApp.isActive else { return }
        if settingsWindow?.isVisible != true { showPermissionSettings() }
        guard let window = settingsWindow, window.isVisible,
              window.attachedSheet == nil else { return }
        pasteRestartPromptPending = false
        let alert = NSAlert()
        alert.messageText = AppText.text("已授权，重启后生效")
        alert.informativeText = AppText.text("重启 OwnClip 后，即可使用自动粘贴。")
        alert.addButton(withTitle: AppText.text("立即重启"))
        alert.addButton(withTitle: AppText.text("稍后"))
        alert.buttons[1].keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.restartForPastePermission() }
        }
    }

    func reviewPasteAccess() { permissions.reviewPasteAccess() }
    func restartForPastePermission() { permissions.restartForPastePermission() }
    func requestInputMonitoring() { permissions.requestInputMonitoring() }
    func refreshPermissions() { permissions.refresh() }

    private func updateContextKeys() {
        let stackWantsKeys = stackPanel?.isVisible == true && (shortcuts[.stackPaste] != nil || shortcuts[.stackReverse] != nil)
        let finderWantsKeys = finderCutEnabled && (shortcuts[.finderCut] != nil || shortcuts[.finderMove] != nil)
        let wanted = stackWantsKeys || (finderWantsKeys && accessibilityTrusted)
        if contextKeysWanted != wanted { contextKeysWanted = wanted }
        if directPaste && wanted {
            contextKeys.start()
        } else {
            contextKeys.stop()
        }
        if contextKeysReady != contextKeys.isRunning { contextKeysReady = contextKeys.isRunning }
    }

    private func frontApplication() -> NSRunningApplication? { ApplicationFocus.frontApplication() }

    private func rememberFrontApp() {
        if let front = frontApplication() { lastApplication = front }
    }

    private func showStatus(_ text: @autoclosure @escaping () -> String) {
        menuBar.showStatus(AppMessage(text()))
    }

    private func showPasteFeedback(_ text: @autoclosure @escaping () -> String, on screen: NSScreen?) {
        windows.showPasteFeedback(AppMessage(text()), on: screen)
    }

}
