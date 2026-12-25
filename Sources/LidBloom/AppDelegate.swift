import AppKit
import AppIntents
import LidBloomCore
import SwiftUI
import WidgetKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    static let shared = AppDelegate()
    private var window: NSWindow?
    private var buttonItem: NSStatusItem?
    private var popover: NSPopover?
    private var menuMonitors: [Any] = []
    private var server: ControlLinkServer?
    private var sent: ControlLink.State?
    private let blocker = LidSleepBlocker()
    private var lid: LidObserver?
    private var battery: BatteryObserver?
    private var timer: Timer?
    private var wakeTask: Task<Void, Never>?
    private var wakePending = false
    private var focusGeneration = 0
    private var startup: Task<Void, Never>?
    private var framePanel: NSPanel?

    #if DEBUG
    static let simulated = ProcessInfo.processInfo.environment["LIDBLOOM_SIMULATE"] == "1"
    #else
    static let simulated = false
    #endif

    private lazy var model: LightingSession = {
        #if DEBUG
        if Self.simulated { return LightingSession(controller: .simulated()) }
        #endif
        let key = "Lighting.v1"
        var settings = LightingPreferences()
        if let saved = UserDefaults.standard.data(forKey: key) {
            settings = (try? LightingPreferences.load(saved, charge: Battery.charge()) {
                UserDefaults.standard.set($0, forKey: key)
            }) ?? settings
        }
        return LightingSession(controller: .live(), preferences: settings) {
            UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: key)
        }
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let login = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == AEKeyword(keyAELaunchedAsLogInItem)
        let background = login || CommandLine.arguments.contains("--background")
        model.changed = { [weak self] in self?.sync() }
        model.controller.onRiseFromDark = { [weak self] in self?.showFrame() }
        observePower()
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit Lid Bloom", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "Lid Bloom", action: nil, keyEquivalent: "").submenu = appMenu
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = menu
        startup = Task { [unowned self] in
            await readFocus()
            if let id = Bundle.main.bundleIdentifier, !Self.simulated {
                server = ControlLinkServer(appBundleID: id) { [unowned self] request in
                    self.handle(request)
                }
            }
            model.start(focused: model.focused)
            if !background { showSettings() }
        }
    }

    func ready() async -> LightingSession {
        await startup?.value
        return model
    }

    func applyFocus(_ pause: Bool) {
        focusGeneration += 1
        model.setFocus(pause)
    }

    private func readFocus() async {
        guard Bundle.main.bundleIdentifier != nil, !Self.simulated else { return }
        let token = focusGeneration
        do {
            let value = try await LogoFocusFilter.current
            if focusGeneration == token { model.setFocus(value.pause) }
        } catch SetFocusFilterIntentError.notFound {
            if focusGeneration == token { model.setFocus(false) }
        } catch {
            // A transient query failure must not clear a running Focus filter.
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return true
    }

    @objc func showSettings() {
        popover?.performClose(nil)
        model.refresh()
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(session: model))
            host.sizingOptions = []
            let frame = NSRect(origin: .zero, size: SettingsView.size)
            let panel = NSWindow(contentRect: frame,
                                 styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                 backing: .buffered, defer: true)
            panel.contentViewController = host
            panel.title = "Lid Bloom"
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.isReleasedWhenClosed = false
            panel.setFrame(frame, display: false)
            panel.center()
            panel.setFrameAutosaveName("LidBloomSettings")
            if panel.frame.size != frame.size {
                panel.setFrame(NSRect(origin: panel.frame.origin, size: frame.size), display: false)
            }
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopMenuMonitors()
        wakeTask?.cancel()
        server?.invalidate()
        blocker.set(false)
        model.finish()
    }

    private var state: ControlLink.State {
        .init(isOn: model.lit, isAvailable: model.available,
              useDefault: model.preferences.useDefault, paused: model.focused)
    }

    private func handle(_ request: ControlLink.Request) -> ControlLink.State {
        model.refresh()
        guard model.available else { return state }
        switch request {
        case .state: break
        case .turnOn, .turnOff: model.setPower(request == .turnOn)
        case .useDefault, .useCustom: model.preferences.useDefault = request == .useDefault
        }
        return state
    }

    private func sync() {
        updateBlocker()
        if model.preferences.menuIcon {
            if buttonItem == nil {
                buttonItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                buttonItem?.button?.target = self
                buttonItem?.button?.action = #selector(toggleMenu)
            }
            buttonItem?.button?.image = model.lit ? MenuBarIcon.on : MenuBarIcon.off
            buttonItem?.button?.toolTip = model.focused ? "Paused by Focus" : "Lid Bloom · Option-click to toggle"
        } else if let item = buttonItem {
            stopMenuMonitors()
            popover?.performClose(nil)
            NSStatusBar.system.removeStatusItem(item)
            buttonItem = nil
        }
        if !model.customActive || buttonItem != nil {
            framePanel?.orderOut(nil)
            framePanel = nil
        }
        guard state != sent, !Self.simulated, Bundle.main.bundleIdentifier != nil else { return }
        sent = state
        if #available(macOS 26, *) {
            for kind in [ControlLink.kind, ControlLink.modeKind] {
                ControlCenter.shared.reloadControls(ofKind: kind)
            }
        }
    }

    @objc private func toggleMenu() {
        guard let button = buttonItem?.button else { return }
        model.refresh()
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            model.setPower(!model.powered)
        } else if let popover, popover.isShown {
            popover.performClose(nil)
        } else {
            let menu = NSPopover()
            menu.behavior = .applicationDefined
            menu.delegate = self
            menu.animates = false
            // AppKit anchors the popover using the host's initial frame. Waiting for
            // SwiftUI's first layout leaves the resized menu well below the icon.
            let host = NSHostingController(rootView: QuickControls(session: model))
            host.sizingOptions = [.preferredContentSize]
            host.view.layoutSubtreeIfNeeded()
            host.view.setFrameSize(host.view.fittingSize)
            menu.contentViewController = host
            popover = menu
            menu.show(relativeTo: button.bounds, of: button, preferredEdge: button.isFlipped ? .maxY : .minY)
            if menu.isShown {
                host.view.window?.makeKey()
                watchMenu(menu, button: button)
            }
        }
    }

    // With an accessory app, another process can remain active while the
    // popover is visible. Watch outside clicks in both apps only while open.
    private func watchMenu(_ menu: NSPopover, button: NSStatusBarButton) {
        stopMenuMonitors()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak menu] _ in
            MainActor.assumeIsolated { menu?.performClose(nil) }
        }) { menuMonitors.append(outside) }
        if let inside = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: {
            [weak menu, weak button] event in
            let key = event.type == .keyDown
            let escape = key && event.keyCode == 53
            let window = event.windowNumber
            let handled = MainActor.assumeIsolated {
                guard let menu, menu.isShown else { return false }
                let outside = window != menu.contentViewController?.view.window?.windowNumber &&
                    window != button?.window?.windowNumber
                if escape || (!key && outside) {
                    menu.performClose(nil)
                }
                return escape
            }
            return handled ? nil : event
        }) { menuMonitors.append(inside) }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(closeQuickControls),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    @objc private func closeQuickControls() { popover?.performClose(nil) }

    func applicationDidResignActive(_ notification: Notification) { closeQuickControls() }

    func popoverDidClose(_ notification: Notification) {
        guard let menu = notification.object as? NSPopover, menu === popover else { return }
        stopMenuMonitors()
        popover = nil
    }

    private func stopMenuMonitors() {
        for monitor in menuMonitors { NSEvent.removeMonitor(monitor) }
        menuMonitors.removeAll()
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    // The LED waits for a new display frame before a rise from dark. When the
    // menu item is absent, request one pixel of compositing on the built-in display.
    private func showFrame() {
        guard !Self.simulated, !model.musicOnly, !model.displayPaused else { return }
        if let button = buttonItem?.button {
            button.alphaValue = button.alphaValue < 1 ? 1 : 0.99
            return
        }
        guard model.customActive, let screen = NSScreen.screens.first(where: {
            guard let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(id.uint32Value) != 0
        }) else { return }
        if framePanel == nil {
            let dot = NSPanel(contentRect: NSRect(origin: screen.frame.origin, size: .init(width: 1, height: 1)),
                              styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
            dot.ignoresMouseEvents = true
            dot.isOpaque = false
            dot.hasShadow = false
            dot.hidesOnDeactivate = false
            dot.backgroundColor = .black
            dot.level = .floating
            dot.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .transient, .fullScreenAuxiliary]
            dot.alphaValue = 0.005
            dot.orderFrontRegardless()
            framePanel = dot
        }
        framePanel?.alphaValue = framePanel?.alphaValue == 0.005 ? 0.01 : 0.005
    }

    private func updateBlocker() {
        guard !Self.simulated else { return }
        blocker.set(model.mayKeepAwake && Battery.powerState()?.isPluggedIn == true)
    }

    private func observePower() {
        let notifications = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            notifications.addObserver(self, selector: #selector(sleep(_:)), name: event, object: nil)
        }
        for event in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            notifications.addObserver(self, selector: #selector(wake), name: event, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(configurationChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if !Self.simulated {
            blocker.startKeeping()
            lid = LidObserver { [weak self] _ in self?.configurationChanged() }
            battery = BatteryObserver { [weak self] in
                guard let self else { return }
                self.model.updatePowerSource()
                self.updateBlocker()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
    }

    @objc private func sleep(_ notification: Notification) {
        closeQuickControls()
        wakeTask?.cancel()
        wakePending = false
        if notification.name == NSWorkspace.willSleepNotification {
            model.sleep()
        } else {
            model.screensDidSleep()
            // The lid can close before corebrightnessd receives the clamshell event.
            if blocker.isHolding && model.preferences.display.rule == .system { configurationChanged() }
        }
    }

    @objc private func wake() {
        model.wakeStarted()
        wakePending = true
        blocker.renew()
        configurationChanged()
    }

    @objc private func configurationChanged() {
        updateBlocker()
        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard let self else { return }
            await self.readFocus()
            guard !Task.isCancelled else { return }
            if self.wakePending {
                self.wakePending = false
                self.model.wake()
            } else {
                self.model.screensChanged()
            }
        }
    }
}
