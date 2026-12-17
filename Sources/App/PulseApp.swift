import AppKit
import SwiftUI
import Combine
import ServiceManagement
import WidgetKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    let monitor = Monitor()
    private var statusItem: NSStatusItem!
    private var dashboard: NSWindow?
    private lazy var desktop = DesktopWidgetController(monitor: monitor, openDashboard: { [weak self] in self?.showDashboard() })
    private var cancellables = Set<AnyCancellable>()
    private var openedByURL = false
    private let defaults = UserDefaults.standard

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: ["desktopWidget": true, "desktopWidgetSize": WidgetSizeKind.medium.rawValue, "showBatteryStrip": true])
        setupStatusItem()
        if defaults.bool(forKey: "desktopWidget") { desktop.show() }
        if !defaults.bool(forKey: "launchedBefore") {
            defaults.set(true, forKey: "launchedBefore")
            showDashboard()
        } else if openedByURL {
            showDashboard()
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard(); return false
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        openedByURL = true
        if statusItem != nil { showDashboard() }
    }

    // MARK: Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.image = nil
            b.attributedTitle = MenuBarIcons.statusTitle(monitor.snapshot)
        }
        let menu = NSMenu(); menu.delegate = self
        statusItem.menu = menu

        monitor.$snapshot.receive(on: RunLoop.main).sink { [weak self] s in
            guard let b = self?.statusItem.button else { return }
            b.attributedTitle = MenuBarIcons.statusTitle(s)
        }.store(in: &cancellables)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = monitor.snapshot
        let info = NSMenuItem(title: String(format: "CPU %.0f%%  ·  Memory load %.0f%%  ·  %@", s.cpu * 100, s.memory.load * 100, Fmt.watts(s.systemWatts)), action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        if let top = s.apps.first {
            let t = NSMenuItem(title: "Top drain: \(top.name) (\(Fmt.watts(top.avgWatts)))", action: nil, keyEquivalent: ""); t.isEnabled = false
            menu.addItem(t)
        }
        let ai = monitor.aiUsage
        var aiParts: [String] = []
        if let w = ai.codexLimits?.weekly { aiParts.append(String(format: "ChatGPT %.0f%% of weekly limit", w.currentPercent)) }
        if ai.claude.week.total > 0 { aiParts.append("Claude \(Fmt.tokens(ai.claude.week.total)) tokens this week") }
        if !aiParts.isEmpty {
            let a = NSMenuItem(title: aiParts.joined(separator: "  ·  "), action: nil, keyEquivalent: ""); a.isEnabled = false
            menu.addItem(a)
        }
        menu.addItem(.separator())
        menu.addItem(item("Open Dashboard", #selector(openDashboardAction), "d"))
        menu.addItem(.separator())

        let live = item("Live Desktop Widget", #selector(toggleDesktop), "")
        live.state = defaults.bool(forKey: "desktopWidget") ? .on : .off
        menu.addItem(live)
        let sizeItem = NSMenuItem(title: "Live Widget Size", action: nil, keyEquivalent: "")
        let sizes = NSMenu()
        for k in WidgetSizeKind.allCases {
            let i = item(k.rawValue.capitalized, #selector(setDesktopSize(_:)), "")
            i.representedObject = k.rawValue
            i.state = defaults.string(forKey: "desktopWidgetSize") == k.rawValue ? .on : .off
            sizes.addItem(i)
        }
        sizeItem.submenu = sizes
        menu.addItem(sizeItem)
        let design = NSMenuItem(title: "Widget Design", action: nil, keyEquivalent: "")
        design.submenu = desktop.designMenu()
        menu.addItem(design)
        menu.addItem(item("Add Native Widget to Desktop…", #selector(howToAddWidget), ""))
        menu.addItem(.separator())

        let login = item("Open at Login", #selector(toggleLogin), "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(item("Quit Pulse", #selector(NSApplication.terminate(_:)), "q"))
    }

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = action == #selector(NSApplication.terminate(_:)) ? NSApp : self
        return i
    }

    @objc private func openDashboardAction() { showDashboard() }

    @objc private func toggleDesktop() {
        let on = !defaults.bool(forKey: "desktopWidget")
        defaults.set(on, forKey: "desktopWidget")
        on ? desktop.show() : desktop.hide()
    }

    @objc private func setDesktopSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        defaults.set(raw, forKey: "desktopWidgetSize")
        defaults.set(true, forKey: "desktopWidget")
        desktop.show()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't change Open at Login"
            a.informativeText = "\(error.localizedDescription)\n\nYou can add Pulse in System Settings › General › Login Items instead."
            NSApp.activate(); a.runModal()
        }
    }

    @objc private func howToAddWidget() {
        let a = NSAlert()
        a.messageText = "Add the Pulse widget to your desktop"
        a.informativeText = """
        1. Right-click an empty spot on your desktop and choose “Edit Widgets…”.
        2. Search for “Pulse”.
        3. Drag the Small, Medium or Large widget onto your desktop.

        macOS decides how often native widgets refresh (usually every minute or so while Pulse is running). For second-by-second updates, use the Live Desktop Widget from this menu. Click either one to open the dashboard.
        """
        NSApp.activate(); a.runModal()
    }

    // MARK: Dashboard window

    func showDashboard() {
        if dashboard == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 820),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "Pulse"
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 860, height: 700)
            w.contentView = NSHostingView(rootView: DashboardView(monitor: monitor, coreSummary: monitor.coreSummary))
            w.setFrameAutosaveName("PulseDashboardWindow")
            if !w.setFrameUsingName("PulseDashboardWindow") { w.center() }
            if w.frame.height < w.minSize.height || w.frame.width < w.minSize.width {
                w.setContentSize(NSSize(width: max(w.frame.width, 1000), height: max(w.frame.height, 800))); w.center()
            }
            dashboard = w
        }
        NSApp.activate()
        dashboard?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Live desktop widget (updates every second, sits on the desktop under your windows)

enum WidgetCorner: String, CaseIterable {
    case topLeft = "Top Left", topRight = "Top Right", bottomLeft = "Bottom Left", bottomRight = "Bottom Right"
}

final class DesktopWidgetController {
    private let monitor: Monitor
    private let openDashboard: () -> Void
    private var panel: NSPanel?
    private var screenToken: NSObjectProtocol?
    private let viewport = StripViewport(maxSpan: 3600)        // one hour visible; scroll for the rest
    private var popover: NSPopover?
    private var popoverMonitors: [Any] = []
    static let stripHeight: CGFloat = 112
    private var showStrip: Bool { UserDefaults.standard.bool(forKey: "showBatteryStrip") && size != .small }

    init(monitor: Monitor, openDashboard: @escaping () -> Void) {
        self.monitor = monitor; self.openDashboard = openDashboard
    }

    private var size: WidgetSizeKind { WidgetSizeKind(rawValue: UserDefaults.standard.string(forKey: "desktopWidgetSize") ?? "") ?? .medium }
    private var corner: WidgetCorner { WidgetCorner(rawValue: UserDefaults.standard.string(forKey: "desktopWidgetCorner") ?? "") ?? .topLeft }

    static func dimensions(_ k: WidgetSizeKind) -> NSSize {
        switch k {
        case .small: return NSSize(width: 170, height: 170)
        case .medium: return NSSize(width: 364, height: 170)
        case .large: return NSSize(width: 364, height: 382)
        }
    }

    func show() {
        hide()
        var dim = Self.dimensions(size)
        if showStrip { dim.height += Self.stripHeight }
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: dim), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isMovable = false                     // we move it ourselves (see ClickView) so clicks and drags don't conflict
        p.isMovableByWindowBackground = false

        let headerFrame = HeaderFrameBox(), stripFrame = HeaderFrameBox()
        let host = NSHostingView(rootView: LiveWidgetView(monitor: monitor, history: monitor.batteryHistory, viewport: viewport, size: size,
                                                          showStrip: showStrip, headerFrame: headerFrame, stripFrame: stripFrame))
        host.frame = NSRect(origin: .zero, size: dim)
        let container = ClickView(frame: host.frame)
        container.onClick = openDashboard
        container.onDragEnd = { frame in
            UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: frame.minX, y: frame.maxY)), forKey: "desktopWidgetOrigin")
        }
        container.menuProvider = { [weak self] in self?.contextMenu() }
        container.headerFrame = headerFrame
        container.listMenuProvider = { [weak self] in self?.listMenu() }
        container.stripFrame = stripFrame
        container.onStripScroll = { [weak self] pts, width in
            guard let self else { return }
            self.viewport.scroll(points: pts, width: width, history: self.monitor.batteryHistory)
        }
        container.onStripClick = { [weak self, weak container] point, swiftUIRect in
            guard let self, let container,
                  let sel = StripGeometry.hit(x: point.x, rect: swiftUIRect, history: self.monitor.batteryHistory, viewport: self.viewport) else { return }
            self.showDetail(sel, at: point, in: container)
        }
        container.addSubview(host)
        host.autoresizingMask = [.width, .height]
        let close = CloseButtonView(frame: NSRect(x: 9, y: dim.height - 9 - 20, width: 20, height: 20))
        close.autoresizingMask = [.maxXMargin, .minYMargin]
        close.onPress = { [weak self] in
            UserDefaults.standard.set(false, forKey: "desktopWidget"); self?.hide()
        }
        container.addSubview(close)
        container.closeButton = close
        p.contentView = container
        panel = p
        place()
        screenToken = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.place() }
        p.orderFront(nil)
    }

    /// Where you last dropped it; otherwise the chosen corner of the main screen.
    private func place() {
        guard let p = panel, let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let d = p.frame.size, m: CGFloat = 24
        if let saved = UserDefaults.standard.string(forKey: "desktopWidgetOrigin") {
            let topLeft = NSPointFromString(saved)
            let r = NSRect(x: topLeft.x, y: topLeft.y - d.height, width: d.width, height: d.height)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(r) }) { p.setFrameOrigin(r.origin); return }
        }
        let x = (corner == .topLeft || corner == .bottomLeft) ? vf.minX + m : vf.maxX - d.width - m
        let y = (corner == .topLeft || corner == .topRight) ? vf.maxY - d.height - m : vf.minY + m
        p.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: Battery history popups

    private func showDetail(_ sel: StripSelection, at p: NSPoint, in view: NSView) {
        closePopover()
        let theme = PulseTheme.make(monitor.theme)
        let content = StripSelectionView(selection: sel).environment(\.pulseTheme, theme).modifier(DarkIf(on: theme.forcesDark))
        let hc = NSHostingController(rootView: AnyView(content))
        hc.sizingOptions = .preferredContentSize
        let pop = NSPopover()
        pop.contentViewController = hc
        pop.behavior = .applicationDefined
        pop.animates = true
        if theme.forcesDark { pop.appearance = NSAppearance(named: .darkAqua) }
        pop.show(relativeTo: NSRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6), of: view, preferredEdge: .maxY)
        popover = pop
        // Close on the next click anywhere outside the popup, in Pulse or any other app.
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            if e.window !== self?.popover?.contentViewController?.view.window { self?.closePopover() }
            return e
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.closePopover() }
        popoverMonitors = [local, global].compactMap { $0 }
    }

    private func closePopover() {
        popoverMonitors.forEach(NSEvent.removeMonitor); popoverMonitors = []
        popover?.close(); popover = nil
    }

    func hide() {
        closePopover()
        if let t = screenToken { NotificationCenter.default.removeObserver(t); screenToken = nil }
        panel?.orderOut(nil)
        panel = nil
    }

    /// Choose the widget's look.
    func designMenu() -> NSMenu {
        let m = NSMenu()
        for k in ThemeKind.allCases {
            let i = m.addItem(withTitle: k.title, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            i.target = MenuTarget.shared
            i.state = k == monitor.theme ? .on : .off
            i.representedObject = MenuTarget.Box { [weak self] in self?.monitor.theme = k }
            if k == .standard { m.addItem(.separator()) }
        }
        return m
    }

    /// The dropdown under the list header: choose what the app list shows.
    private func listMenu() -> NSMenu {
        let m = NSMenu()
        for mode in ListMode.allCases {
            let i = m.addItem(withTitle: mode.title, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            i.target = MenuTarget.shared
            i.state = mode == monitor.listMode ? .on : .off
            i.representedObject = MenuTarget.Box { [weak self] in self?.monitor.listMode = mode }
        }
        return m
    }

    private func contextMenu() -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, on: Bool = false, to menu: NSMenu, _ f: @escaping () -> Void) {
            let i = menu.addItem(withTitle: title, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            i.target = MenuTarget.shared; i.state = on ? .on : .off; i.representedObject = MenuTarget.Box(f)
        }
        add("Open Dashboard", to: m) { [weak self] in self?.openDashboard() }
        m.addItem(.separator())
        let designItem = m.addItem(withTitle: "Design", action: nil, keyEquivalent: "")
        designItem.submenu = designMenu()
        let showItem = m.addItem(withTitle: "List Shows", action: nil, keyEquivalent: "")
        showItem.submenu = listMenu()
        for k in WidgetSizeKind.allCases {
            add(k.rawValue.capitalized, on: k == size, to: m) { [weak self] in
                UserDefaults.standard.set(k.rawValue, forKey: "desktopWidgetSize"); self?.show()
            }
        }
        let posItem = m.addItem(withTitle: "Snap to Corner", action: nil, keyEquivalent: "")
        let pos = NSMenu()
        for c in WidgetCorner.allCases {
            add(c.rawValue, to: pos) { [weak self] in
                UserDefaults.standard.set(c.rawValue, forKey: "desktopWidgetCorner")
                UserDefaults.standard.removeObject(forKey: "desktopWidgetOrigin")
                self?.place()
            }
        }
        posItem.submenu = pos
        add("Show Battery History", on: UserDefaults.standard.bool(forKey: "showBatteryStrip"), to: m) { [weak self] in
            UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "showBatteryStrip"), forKey: "showBatteryStrip"); self?.show()
        }
        m.addItem(.separator())
        add("Hide Live Widget", to: m) { [weak self] in
            UserDefaults.standard.set(false, forKey: "desktopWidget"); self?.hide()
        }
        return m
    }
}

final class MenuTarget: NSObject {
    static let shared = MenuTarget()
    final class Box { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f } }
    @objc func fire(_ sender: NSMenuItem) { (sender.representedObject as? Box)?.f() }
}

/// Drag to move it anywhere; a click (press and release without moving) opens the dashboard.
final class ClickView: NSView {
    var onClick: (() -> Void)?
    var onDragEnd: ((NSRect) -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var closeButton: CloseButtonView? { didSet { closeButton?.alphaValue = 0 } }
    var headerFrame: HeaderFrameBox?
    var listMenuProvider: (() -> NSMenu?)?
    var stripFrame: HeaderFrameBox?
    var onStripScroll: ((CGFloat, CGFloat) -> Void)?          // points (positive = back in time), chart width
    var onStripClick: ((NSPoint, CGRect) -> Void)?             // click point (this view), chart rect (SwiftUI space)
    private var dragInStrip = false
    private var lastDragX: CGFloat = 0
    private var pushedCursor = false

    /// The battery chart's rect in this view's coordinates.
    private var stripRect: NSRect? {
        guard let r = stripFrame?.rect, r != .zero else { return nil }
        return NSRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let r = stripRect, r.insetBy(dx: 0, dy: -14).contains(convert(event.locationInWindow, from: nil)) else { return super.scrollWheel(with: event) }
        var d = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas { d *= 12 }
        onStripScroll?(d, r.width)
    }

    /// The list header's rect in this (bottom-left origin) view's coordinates, padded for an easier target.
    private var headerRect: NSRect? {
        guard let r = headerFrame?.rect, r != .zero else { return nil }
        return NSRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height).insetBy(dx: -4, dy: -4)
    }
    private var startMouse: NSPoint?
    private var startOrigin: NSPoint = .zero
    private var dragging = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        if let c = closeButton, c.alphaValue > 0.5, c.frame.insetBy(dx: -3, dy: -3).contains(local) { return c }
        return self
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // Reveal the close button while the pointer is over the widget.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { setCloseVisible(true) }
    override func mouseExited(with event: NSEvent) { if !dragging { setCloseVisible(false) } }
    private func setCloseVisible(_ on: Bool) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            closeButton?.animator().alphaValue = on ? 1 : 0
        }
    }

    override func mouseDown(with event: NSEvent) {
        startMouse = NSEvent.mouseLocation
        startOrigin = window?.frame.origin ?? .zero
        dragging = false
        dragInStrip = stripRect?.contains(convert(event.locationInWindow, from: nil)) ?? false
        lastDragX = NSEvent.mouseLocation.x
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = startMouse, let w = window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - start.x, dy = now.y - start.y
        if !dragging && hypot(dx, dy) < 4 { return }   // small jitter still counts as a click
        if dragInStrip {                                // dragging inside the battery chart scrolls through time
            dragging = true
            if let r = stripRect { onStripScroll?(now.x - lastDragX, r.width) }
            lastDragX = now.x
            return
        }
        if !dragging { dragging = true; NSCursor.closedHand.push(); pushedCursor = true }
        w.setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        defer { startMouse = nil; dragging = false; dragInStrip = false }
        if dragging {
            if pushedCursor { NSCursor.pop(); pushedCursor = false }
            if !dragInStrip, let w = window { onDragEnd?(w.frame) }
        } else if startMouse != nil {
            let p = convert(event.locationInWindow, from: nil)
            if let r = stripRect, r.insetBy(dx: 0, dy: -6).contains(p), let sr = stripFrame?.rect {
                onStripClick?(p, sr)
            } else if let h = headerRect, h.contains(p), let menu = listMenuProvider?() {
                menu.popUp(positioning: menu.items.first(where: { $0.state == .on }), at: NSPoint(x: h.minX + 4, y: h.minY), in: self)
            } else if bounds.contains(p) {
                onClick?()
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

/// Small round ✕ in the widget's top-left corner, like the remove button on native widgets.
final class CloseButtonView: NSView {
    var onPress: (() -> Void)?
    private var pressed = false
    private var hovering = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { pressed = true; needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false; needsDisplay = true
        if inside { onPress?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        NSColor(white: pressed ? 0.45 : hovering ? 0.35 : 0.22, alpha: 0.95).setFill()
        circle.fill()
        NSColor(white: 1, alpha: 0.25).setStroke()
        circle.lineWidth = 0.5
        circle.stroke()
        let x = NSBezierPath()
        let c = NSPoint(x: bounds.midX, y: bounds.midY), r: CGFloat = 3.5
        x.move(to: NSPoint(x: c.x - r, y: c.y - r)); x.line(to: NSPoint(x: c.x + r, y: c.y + r))
        x.move(to: NSPoint(x: c.x - r, y: c.y + r)); x.line(to: NSPoint(x: c.x + r, y: c.y - r))
        x.lineWidth = 1.6
        x.lineCapStyle = .round
        NSColor.white.setStroke()
        x.stroke()
    }
}

/// Shared between the SwiftUI face and the AppKit click handler.
final class HeaderFrameBox { var rect: CGRect = .zero }   // top-left origin, in widget points

struct LiveWidgetView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var history: BatteryHistory
    var viewport: StripViewport
    var size: WidgetSizeKind
    var showStrip: Bool
    var headerFrame: HeaderFrameBox
    var stripFrame: HeaderFrameBox

    var body: some View {
        let theme = PulseTheme.make(monitor.theme)
        let shape = RoundedRectangle(cornerRadius: theme.cornerRadius, style: .continuous)
        VStack(spacing: 0) {
            PulseFace(snapshot: monitor.snapshot, size: size, mode: monitor.listMode, interactive: size != .small)
                .padding(size == .small ? 14 : 16)
                .frame(height: DesktopWidgetController.dimensions(size).height)
            if showStrip {
                Rectangle().fill(theme.secondary.opacity(0.2)).frame(height: 0.5).padding(.horizontal, 16)
                BatteryStrip(history: history, viewport: viewport, chartHeight: 52)
                    .padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 12)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: "pulseFace")
        .onPreferenceChange(ListHeaderFrameKey.self) { headerFrame.rect = $0 }
        .onPreferenceChange(StripChartFrameKey.self) { stripFrame.rect = $0 }
        .background(
            ZStack {
                switch theme.kind {
                case .standard: VisualEffect()
                case .glass: GlassMaterial(cornerRadius: theme.cornerRadius)
                default: EmptyView()
                }
                ThemeBackdrop(kind: theme.kind)
            }
            .clipShape(shape)
        )
        .overlay(ThemeBorder(theme: theme))
        .environment(\.pulseTheme, theme)
        .modifier(DarkIf(on: theme.forcesDark))
    }
}

/// Apple's Liquid Glass (macOS 26+), falling back to a frosted material on older systems.
struct GlassMaterial: NSViewRepresentable {
    var cornerRadius: CGFloat
    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = cornerRadius
            g.style = .clear
            return g
        }
        let v = NSVisualEffectView()
        v.material = .popover; v.blendingMode = .behindWindow; v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if #available(macOS 26.0, *), let g = nsView as? NSGlassEffectView { g.cornerRadius = cornerRadius }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
