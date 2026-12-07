import AppKit
import SwiftUI
import KeyboardShortcuts

enum PanelState: Equatable {
    case hidden
    case visible
}

@MainActor
final class WindowController: ObservableObject {
    let panel: TerminalPanel
    let tabManager: TabManager

    @Published var state: PanelState = .hidden
    @Published var isPinned: Bool = false {
        didSet {
            guard isPinned != oldValue else { return }
            updateClickMonitor()
        }
    }
    @Published var displayID: Int = 0
    @Published var widthPercent: Int = 80
    @Published var heightPercent: Int = 80
    @Published var panelWidth: CGFloat = 0

    private var previousApp: NSRunningApplication?
    private var becomeKeyObserver: Any?
    private var resignObserver: Any?
    private var occlusionObserver: Any?
    private var appSwitchObserver: Any?
    private var screenObserver: Any?
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var middleClickMonitor: Any?
    private var scrollMonitor: Any?
    private var hideWorkItem: DispatchWorkItem?
    private var isShowingTransition: Bool = false
    private var isPanelOccludedBySystem: Bool = false

    /// Whether the global outside-click monitor is currently installed (only while visible and unpinned).
    var hasActiveClickMonitor: Bool { clickMonitor != nil }

    // Debounce: ignore resign/appSwitch hide triggers briefly after show()
    private var showTimestamp: Date = .distantPast

    // Scroll wheel state for tab switching
    private var scrollAccumulator: CGFloat = 0
    private var lastScrollTime: Date = .distantPast

    // Persisted
    @AppStorage("terminalWidthPercent") private var savedWidthPercent: Int = 80
    @AppStorage("terminalHeightPercent") private var savedHeightPercent: Int = 80
    @AppStorage("selectedDisplayID") private var savedDisplayID: Int = 0

    // MARK: - Sizes

    /// Cached width — set before animation so only height animates (slide down).
    var cachedWidth: CGFloat = 0

    var terminalSize: CGSize {
        let screen = resolvedScreen.frame
        let width = screen.width * CGFloat(widthPercent) / 100.0
        let height = screen.height * CGFloat(heightPercent) / 100.0
        return CGSize(width: max(width, 300), height: max(height, 150))
    }

    // MARK: - Init

    init() {
        let panel = TerminalPanel(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
            styleMask: [],
            backing: .buffered,
            defer: true
        )
        self.panel = panel
        self.tabManager = TabManager()

        self.displayID = savedDisplayID
        self.widthPercent = savedWidthPercent
        self.heightPercent = savedHeightPercent

        setupContentView()
        setupObservers()
        setupKeyMonitor()
        setupMiddleClickMonitor()
        setupScrollMonitor()
        tabManager.closeConfirmer = { [weak self] request, completion in
            guard let self else { return completion(false) }
            self.presentCloseConfirmation(request, completion: completion)
        }
        tabManager.onSurfaceStateInvalidated = { [weak self] in
            self?.syncSurfaceStates()
        }

        // Start ordered out so a hidden panel does not sit in WindowServer, trigger
        // Accessibility hit-tests, or keep terminal IOSurfaces active.
        repositionPanel()
        panel.ignoresMouseEvents = true
        syncSurfaceStates()
    }

    deinit {
        hideWorkItem?.cancel()
        if let obs = becomeKeyObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = occlusionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = middleClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = scrollMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func setupContentView() {
        let rootView = PanelContentView(
            tabManager: tabManager,
            windowController: self
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
    }

    // MARK: - Panel positioning (fixed frame, no animation)

    func repositionPanel() {
        let screen = resolvedScreen.frame
        panel.setFrame(NSRect(
            x: screen.origin.x,
            y: screen.origin.y,
            width: screen.width,
            height: screen.height
        ), display: true)
        panelWidth = screen.width
    }

    // MARK: - Observers

    private func setupObservers() {
        becomeKeyObserver = NotificationCenter.default.addObserver(
            forName: .panelDidBecomeKey,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let shown = (self.state == .visible || self.isShowingTransition)
                self.syncSurfaceStates(panelKey: shown)
            }
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: .panelDidResignKey,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.syncSurfaceStates(panelKey: false)
                guard Date().timeIntervalSince(self.showTimestamp) > 0.3 else { return }
                // A sheet (such as a clipboard prompt) takes key from the panel; keep it open.
                guard self.panel.attachedSheet == nil else { return }
                if self.state == .visible && !self.isPinned {
                    self.hide()
                }
            }
        }

        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isPanelOccludedBySystem = !self.panel.occlusionState.contains(.visible)
                self.syncSurfaceStates()
            }
        }

        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, self.state == .visible else { return }
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                guard Date().timeIntervalSince(self.showTimestamp) > 0.3 else { return }
                if app.bundleIdentifier != Bundle.main.bundleIdentifier {
                    if self.isPinned {
                        // Pinned: stay visible but release keyboard focus (stops CVDisplayLink & cursor blink)
                        self.panel.resignKey()
                    } else if self.panel.attachedSheet == nil {
                        // A sheet is waiting on the user; switching away must not answer it.
                        self.hide()
                    }
                }
            }
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.repositionPanel()
                self.syncSurfaceStates()
            }
        }
    }

    // MARK: - Key Monitor (layout-independent, Chrome-style)

    private static let kVK_Tab: UInt16 = 48
    private static let kVK_T: UInt16 = 17
    private static let kVK_W: UInt16 = 13
    private static let kVK_Comma: UInt16 = 43
    private static let kVK_P: UInt16 = 35
    private static let kVK_LeftBracket: UInt16 = 33
    private static let kVK_RightBracket: UInt16 = 30
    private static let kVK_D: UInt16 = 2
    private static let kVK_F: UInt16 = 3
    private static let kVK_G: UInt16 = 5
    private static let kVK_1: UInt16 = 18
    private static let kVK_2: UInt16 = 19
    private static let kVK_3: UInt16 = 20
    private static let kVK_4: UInt16 = 21
    private static let kVK_5: UInt16 = 23
    private static let kVK_6: UInt16 = 22
    private static let kVK_7: UInt16 = 26
    private static let kVK_8: UInt16 = 28
    private static let kVK_9: UInt16 = 25

    private static let digitKeyCodes: [UInt16: Int] = [
        kVK_1: 1, kVK_2: 2, kVK_3: 3, kVK_4: 4, kVK_5: 5,
        kVK_6: 6, kVK_7: 7, kVK_8: 8, kVK_9: 9,
    ]

    private func setupKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            let cmd = event.modifierFlags.contains(.command)
            let shift = event.modifierFlags.contains(.shift)
            let ctrl = event.modifierFlags.contains(.control)
            let key = event.keyCode

            // Ctrl+Tab / Ctrl+Shift+Tab → next/prev tab
            if ctrl && key == Self.kVK_Tab {
                if shift {
                    self.tabManager.selectPreviousTab()
                } else {
                    self.tabManager.selectNextTab()
                }
                return nil
            }

            guard cmd else { return event }

            // Configurable next/prev tab shortcuts (via KeyboardShortcuts recorder)
            if self.eventMatchesShortcut(event, for: .nextTab) {
                self.tabManager.selectNextTab()
                return nil
            }
            if self.eventMatchesShortcut(event, for: .previousTab) {
                self.tabManager.selectPreviousTab()
                return nil
            }

            // ⌘1-8 → select tab N, ⌘9 → last tab (Chrome behavior)
            if !shift, let digit = Self.digitKeyCodes[key] {
                if digit == 9 {
                    self.tabManager.selectTab(at: self.tabManager.tabs.count - 1)
                } else {
                    self.tabManager.selectTab(at: digit - 1)
                }
                return nil
            }

            switch key {
            case Self.kVK_T where shift:
                // ⌘⇧T → reopen last closed tab
                self.tabManager.reopenClosedTab()
                return nil
            case Self.kVK_T where !shift:
                self.tabManager.addTab()
                return nil
            case Self.kVK_W where !shift:
                // ⌘W → close focused pane (if split) or close tab
                if let tab = self.tabManager.activeTab, tab.kind == .terminal,
                   let pm = tab.paneManager, pm.rootPane.leafCount > 1 {
                    self.tabManager.requestCloseActivePane()
                } else if let tab = self.tabManager.activeTab {
                    self.tabManager.requestCloseTab(id: tab.id)
                }
                return nil
            case Self.kVK_D where !shift:
                // ⌘D → split horizontal (side by side)
                self.tabManager.splitActivePane(axis: .horizontal)
                return nil
            case Self.kVK_D where shift:
                // ⌘⇧D → split vertical (top/bottom)
                self.tabManager.splitActivePane(axis: .vertical)
                return nil
            case Self.kVK_P where shift:
                // ⌘⇧P → toggle pin
                self.isPinned.toggle()
                return nil
            case Self.kVK_Comma where !shift:
                self.openSettings()
                return nil
            case Self.kVK_LeftBracket where !shift:
                // ⌘[ → previous pane
                self.tabManager.moveFocusInActiveTab(.previous)
                return nil
            case Self.kVK_RightBracket where !shift:
                // ⌘] → next pane
                self.tabManager.moveFocusInActiveTab(.next)
                return nil
            case Self.kVK_F where !shift:
                // ⌘F → show find bar
                self.tabManager.activeTab?.instance?.backend.showFindBar()
                return nil
            case Self.kVK_G where !shift:
                // ⌘G → find next
                self.tabManager.activeTab?.instance?.backend.findNext()
                return nil
            case Self.kVK_G where shift:
                // ⌘⇧G → find previous
                self.tabManager.activeTab?.instance?.backend.findPrevious()
                return nil
            default:
                break
            }

            return event
        }
    }

    private func eventMatchesShortcut(_ event: NSEvent, for name: KeyboardShortcuts.Name) -> Bool {
        guard let shortcut = KeyboardShortcuts.getShortcut(for: name) else { return false }
        let keyMatch = event.keyCode == UInt16(shortcut.carbonKeyCode)
        let modMatch = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting(.numericPad)
            .subtracting(.function)
            == shortcut.modifiers.intersection(.deviceIndependentFlagsMask)
        return keyMatch && modMatch
    }

    // MARK: - Mouse Monitors

    /// Installs the global click monitor only while the panel is visible and unpinned,
    /// so Shade never wakes on clicks in other apps while hidden or pinned.
    private func updateClickMonitor() {
        let needsMonitor = (state == .visible) && !isPinned
        if needsMonitor {
            guard clickMonitor == nil else { return }
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                guard let self else { return }
                let handle = { @MainActor in
                    // A click elsewhere is focus loss, so it leaves an open sheet alone.
                    if self.state == .visible && !self.isPinned && self.panel.attachedSheet == nil {
                        self.hide()
                    }
                }
                if Thread.isMainThread {
                    MainActor.assumeIsolated { handle() }
                } else {
                    DispatchQueue.main.async { handle() }
                }
            }
        } else if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
            clickMonitor = nil
        }
    }

    /// Middle click on tab → close that tab (Chrome behavior)
    private func setupMiddleClickMonitor() {
        middleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow, event.buttonNumber == 2 else { return event }

            if let hoveredIndex = self.tabManager.hoveredTabIndex,
               hoveredIndex < self.tabManager.tabs.count {
                let tab = self.tabManager.tabs[hoveredIndex]
                self.tabManager.requestCloseTab(id: tab.id)
            }
            return nil
        }
    }

    /// Scroll wheel on tab bar area → switch tabs (Chrome behavior)
    private func setupScrollMonitor() {
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.panel.isKeyWindow, self.state == .visible else { return event }

            // Only handle scroll when mouse is in the tab bar area (top ~36pt below menu bar)
            let mouse = NSEvent.mouseLocation
            let screen = self.resolvedScreen
            let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
            let termWidth = self.terminalSize.width
            let termX = screen.frame.midX - termWidth / 2
            let tabBarTop = screen.frame.maxY - menuBarHeight
            let tabBarBottom = tabBarTop - 36

            guard mouse.y >= tabBarBottom && mouse.y <= tabBarTop
                    && mouse.x >= termX && mouse.x <= termX + termWidth else {
                return event
            }

            // Debounce: reset accumulator after 500ms gap
            let now = Date()
            if now.timeIntervalSince(self.lastScrollTime) > 0.5 {
                self.scrollAccumulator = 0
            }
            self.lastScrollTime = now

            // Use deltaY (vertical scroll) for tab switching
            self.scrollAccumulator += event.scrollingDeltaY

            let threshold: CGFloat = 15
            if self.scrollAccumulator > threshold {
                self.tabManager.selectPreviousTab()
                self.scrollAccumulator = 0
            } else if self.scrollAccumulator < -threshold {
                self.tabManager.selectNextTab()
                self.scrollAccumulator = 0
            }

            return nil // consume scroll event in tab bar
        }
    }

    // MARK: - Surface visibility & focus synchronization

    /// Synchronizes Ghostty surface occlusion, focus, and view visibility across every tab/pane.
    /// Hidden or inactive surfaces are marked occluded and unfocused so libghostty stops their
    /// CVDisplayLink and cursor-blink timers and avoids allocating/dirtying unused IOSurfaces.
    func syncSurfaceStates(
        panelVisible overrideVisible: Bool? = nil,
        panelKey overrideKey: Bool? = nil
    ) {
        let isPanelShown = overrideVisible ?? (state == .visible || isShowingTransition)
        let isPanelVisiblyOnScreen = isPanelShown && !isPanelOccludedBySystem
        let isPanelKey = overrideKey ?? (isPanelShown && panel.isKeyWindow)
        let activeTabID = tabManager.activeTab?.id
        let panelOrderedOut = !isPanelShown && !panel.isVisible
        let displayID = resolvedScreen.displayID

        for tab in tabManager.tabs {
            guard let pm = tab.paneManager else { continue }
            let isActiveTab = (tab.id == activeTabID)
            let focusedPaneID = pm.focusedPaneID

            pm.rootPane.forEachLeaf { paneID, backend in
                let visible = isPanelVisiblyOnScreen && isActiveTab
                let focused = visible && isPanelKey && (paneID == focusedPaneID)
                // Keep the active tab's view visible during the hide slide-out animation;
                // hide inactive tabs always and hide every view once the panel is ordered out.
                let viewHidden = !isActiveTab || panelOrderedOut
                backend.setViewHidden(viewHidden)
                backend.setVisible(visible)
                backend.setFocused(focused)
                if visible, displayID != 0, let ghostty = backend as? GhosttyBackend {
                    ghostty.updateDisplayID(displayID)
                }
            }
        }
    }

    // MARK: - Toggle (SwiftUI animation driven by state change)

    func toggle() {
        if state == .hidden { show() }
        else if state == .visible { hide() }
    }

    func show() {
        guard state == .hidden, !isShowingTransition else { return }
        hideWorkItem?.cancel()
        hideWorkItem = nil
        isShowingTransition = true
        showTimestamp = Date()
        isPanelOccludedBySystem = false
        previousApp = NSWorkspace.shared.frontmostApplication

        repositionPanel()

        // Fix width before animation so only height slides
        cachedWidth = terminalSize.width

        // Unhide & wake the active tab's surface before ordering the panel in.
        syncSurfaceStates(panelVisible: true, panelKey: true)

        panel.ignoresMouseEvents = false
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        // Defer animation by one run loop tick so the SwiftUI hosting view
        // picks up the new panel frame. Without this, switching monitors
        // shows content sized/centered for the previous screen.
        DispatchQueue.main.async { [self] in
            isShowingTransition = false
            if UserDefaults.standard.bool(forKey: "disableAnimation") {
                state = .visible
            } else {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)) {
                    state = .visible
                }
            }

            updateClickMonitor()
            tabManager.focusTerminalInActiveTab()
            // Last, so a deferred clipboard prompt opens after focus has settled.
            panel.isPresented = true
            syncSurfaceStates()
        }

        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    func hide() {
        guard state == .visible else { return }
        hideWorkItem?.cancel()
        hideWorkItem = nil
        isShowingTransition = false
        // A sheet would stay attached to the slid-away panel where nobody can answer it,
        // and a pending quit would wait on it, so hiding answers every prompt: a close
        // prompt as cancelled and clipboard prompts as denied. Focus loss never gets here
        // while a sheet is attached; only an explicit hide (hotkey, menu) does.
        cancelCloseConfirmation()
        tabManager.denyPendingClipboardRequests()
        panel.isPresented = false

        if UserDefaults.standard.bool(forKey: "disableAnimation") {
            state = .hidden
        } else {
            withAnimation(.spring(response: 0.45, dampingFraction: 1.0, blendDuration: 0)) {
                state = .hidden
            }
        }
        panel.ignoresMouseEvents = true
        updateClickMonitor()
        // Immediately stop Ghostty CVDisplayLink & cursor-blink rendering while keeping
        // the active tab's last frame visible for the slide-out animation.
        syncSurfaceStates()

        // After animation settles (or immediately) — order panel out and activate previous app
        let delay = UserDefaults.standard.bool(forKey: "disableAnimation") ? 0.05 : 0.5
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .hidden else { return }
            self.hideWorkItem = nil
            self.panel.orderOut(nil)
            self.syncSurfaceStates()
            if let prev = self.previousApp, !prev.isTerminated {
                prev.activate()
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Resize (percent-based, no animation to avoid jitter)

    func updateHeightByDelta(_ pixelHeight: CGFloat) {
        let screen = resolvedScreen.frame
        let pct = Int((pixelHeight / screen.height) * 100)
        let clamped = min(max(pct, 20), 100)
        heightPercent = clamped
        savedHeightPercent = clamped
    }

    func updateWidthByDelta(_ pixelWidth: CGFloat) {
        let screen = resolvedScreen.frame
        let pct = Int((pixelWidth / screen.width) * 100)
        let clamped = min(max(pct, 30), 100)
        widthPercent = clamped
        savedWidthPercent = clamped
        cachedWidth = terminalSize.width
    }

    /// Sets and saves the width, clamped to 30–100%. Returns the value applied.
    @discardableResult
    func setWidthPercent(_ percent: Int) -> Int {
        widthPercent = min(max(percent, 30), 100)
        savedWidthPercent = widthPercent
        cachedWidth = terminalSize.width
        return widthPercent
    }

    /// Sets and saves the height, clamped to 20–100%. Returns the value applied.
    @discardableResult
    func setHeightPercent(_ percent: Int) -> Int {
        heightPercent = min(max(percent, 20), 100)
        savedHeightPercent = heightPercent
        return heightPercent
    }

    func setDisplayID(_ id: Int) {
        displayID = id
        savedDisplayID = id
    }

    var resolvedScreen: NSScreen {
        if displayID == 0 {
            let mouse = NSEvent.mouseLocation
            for screen in NSScreen.screens {
                if screen.frame.contains(mouse) {
                    return screen
                }
            }
            return NSScreen.main ?? NSScreen.screens[0]
        }
        let targetID = CGDirectDisplayID(displayID)
        for screen in NSScreen.screens {
            if let screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
               screenID == targetID {
                return screen
            }
        }
        return NSScreen.main ?? NSScreen.screens[0]
    }

    // MARK: - Close confirmation

    private(set) var closeAlert: NSAlert?
    private var closePresentationObserver: NSObjectProtocol?
    private var closeCompletion: ((Bool) -> Void)?

    /// Whether a close prompt is waiting for the panel to be shown.
    var isCloseConfirmationDeferred: Bool { closePresentationObserver != nil }

    /// Asks as a sheet on the panel whether a close may end running work, and reports the
    /// answer exactly once. While the panel is hidden the prompt waits until it is next shown.
    /// A new request replaces a pending one, which is answered as cancelled.
    func presentCloseConfirmation(_ request: CloseConfirmationRequest, completion: @escaping (Bool) -> Void) {
        cancelCloseConfirmation()
        closeCompletion = completion
        guard panel.isPresented else {
            closePresentationObserver = NotificationCenter.default.addObserver(
                forName: .terminalPanelDidPresent, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.beginCloseSheet(request) }
            }
            return
        }
        beginCloseSheet(request)
    }

    /// Answers a pending close prompt as cancelled and takes it down.
    func cancelCloseConfirmation() {
        guard closeCompletion != nil else { return }
        if let alert = closeAlert {
            closeAlert = nil // so the sheet's handler ignores the abort below
            panel.endSheet(alert.window, returnCode: .abort)
        }
        finishCloseConfirmation(confirmed: false)
    }

    private func beginCloseSheet(_ request: CloseConfirmationRequest) {
        removeClosePresentationObserver()
        let alert = request.makeAlert()
        closeAlert = alert
        alert.beginSheetModal(for: panel) { [weak self] response in
            guard let self, self.closeAlert === alert else { return }
            self.finishCloseConfirmation(confirmed: response == .alertFirstButtonReturn)
        }
    }

    private func finishCloseConfirmation(confirmed: Bool) {
        removeClosePresentationObserver()
        closeAlert = nil
        let completion = closeCompletion
        closeCompletion = nil
        completion?(confirmed)
    }

    private func removeClosePresentationObserver() {
        if let observer = closePresentationObserver {
            NotificationCenter.default.removeObserver(observer)
            closePresentationObserver = nil
        }
    }

    // MARK: - Settings / Help (as tabs)

    func openSettings() {
        tabManager.openSettings()
        if state == .hidden { show() }
    }

    func openHelp() {
        tabManager.openHelp()
        if state == .hidden { show() }
    }
}
