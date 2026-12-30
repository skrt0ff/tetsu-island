// SPDX-License-Identifier: MIT
// Display geometry adapted from ILoveNotch/NotchMetrics, © 2026 Niyam Vora.
// Only public AppKit screen APIs are used; no window-list/screen capture permissions.
import AppKit
import Combine
import OSLog
import SwiftUI

enum IslandTab: String, CaseIterable, Identifiable {
    case timer = "Таймер", music = "Музыка", shelf = "Полка", system = "Система"
    var id: Self { self }
    var symbol: String {
        switch self { case .timer: "timer"; case .music: "music.note"; case .shelf: "tray"; case .system: "waveform.path.ecg" }
    }
}

enum SurfaceMode: Equatable { case dormant, compact, expanded }
struct IslandGeometry: Equatable {
    static let reachableLip: CGFloat = 12
    let screen: CGRect
    let housing: CGSize?
    let centerX: CGFloat
    init(screen: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?) {
        self.screen = screen
        if safeTop > 0, let left, let right, right.minX > left.maxX {
            housing = CGSize(width: right.minX - left.maxX, height: safeTop)
            centerX = (right.minX + left.maxX) / 2
        } else {
            housing = nil; centerX = screen.midX
        }
    }
    @MainActor init(_ s: NSScreen) {
        self.init(screen: s.frame, safeTop: s.safeAreaInsets.top,
                  left: s.auxiliaryTopLeftArea, right: s.auxiliaryTopRightArea)
    }
    func frame(for mode: SurfaceMode, tab: IslandTab = .timer) -> CGRect {
        let w: CGFloat, h: CGFloat, inset: CGFloat
        switch mode {
        case .dormant:
            guard let housing else { return .zero }
            // The camera itself is a dead zone. Native hit target extends
            // under it; visual lip may be shallower. Menu-bar wings stay free.
            w = max(24, housing.width); h = housing.height + Self.reachableLip; inset = 0
        case .compact:
            w = housing.map { $0.width + 156 } ?? 178
            h = housing.map { $0.height + Self.reachableLip } ?? 29; inset = housing == nil ? 7 : 0
        case .expanded:
            w = min(448, screen.width - 22)
            let contentHeight: CGFloat = switch tab { case .shelf: 317; case .system: 235; case .music: 201; case .timer: 227 }
            h = min(contentHeight + (housing?.height ?? 0), screen.height * 0.72)
            inset = housing == nil ? 7 : 0
        }
        let width = w.rounded(.down), height = h.rounded(.down)
        let x = min(max(screen.minX + 1, centerX - width/2), screen.maxX - width - 1)
        return CGRect(x: x.rounded(), y: screen.maxY - inset - height, width: width, height: height)
    }

    // The WindowServer target keeps the twelve proven lower points, but the
    // black outline rests inside the hardware. A compact event only paints the
    // menu-bar-height wings; its extra sensor is beneath the camera alone.
    func restingVisualHeight(for mode: SurfaceMode, hovered: Bool = false) -> CGFloat {
        guard let housing else { return frame(for: mode).height }
        switch mode {
        case .dormant: return max(1, housing.height + (hovered ? 3 : -1))
        case .compact: return housing.height
        case .expanded: return frame(for:.expanded).height
        }
    }
    func restingHitRegions(for mode: SurfaceMode) -> [CGRect] {
        let target = frame(for:mode)
        guard mode != .expanded, !target.isEmpty else { return [] }
        guard let housing else { return [target] }
        if mode == .dormant { return [target] }
        let visibleWings = CGRect(x:target.minX,y:target.maxY-housing.height,
                                  width:target.width,height:housing.height)
        let sensor = CGRect(x:frame(for:.dormant).minX,y:target.minY,
                            width:frame(for:.dormant).width,height:Self.reachableLip)
        return [visibleWings,sensor.intersection(target)]
    }

}

// A finite native resize, not a forever-running animation timer. A shared top
// anchor is deliberate: the camera never moves when the panel changes size.
struct IslandMotion {
    static func eased(_ t: CGFloat) -> CGFloat {
        let u = min(1, max(0, t))
        return u*u*(3-2*u)
    }
    static func frame(from a: CGRect, to b: CGRect, at t: CGFloat) -> CGRect {
        if t <= 0 { return a }
        if t >= 1 { return b }
        let u = eased(t)
        let w = (a.width + (b.width-a.width)*u).rounded()
        let h = (a.height + (b.height-a.height)*u).rounded()
        let center = a.midX + (b.midX-a.midX)*u
        // Normally identical for both modes; only interpolated if recovering
        // an unusual frame. Never interpolate the bottom/origin independently.
        let top = a.maxY + (b.maxY-a.maxY)*u
        return CGRect(x:(center-w/2).rounded(), y:top-h, width:w, height:h)
    }
}

// A display wake must not resume opted-in services in a still-inactive login session.
struct IslandInhibitors {
    enum Cause: Hashable { case displays, system, session }
    private var causes: Set<Cause> = []
    var active: Bool { !causes.isEmpty }
    mutating func set(_ cause: Cause, _ inactive: Bool) {
        if inactive { causes.insert(cause) } else { causes.remove(cause) }
    }
}

// A shrinking window still occupies its previous frame briefly. Opening is
// permitted only in the final, visible resting target, never the vanished
// controls. Session/game inhibition cannot be bypassed by a queued surface click.
struct IslandInputPolicy {
    static func canOpenFromSurface(at point: CGPoint, restingTarget: CGRect?, hidden: Bool) -> Bool {
        guard !hidden, let restingTarget, !restingTarget.isEmpty else { return false }
        return contains(point,in:[restingTarget])
    }
    static func contains(_ point: CGPoint, in regions:[CGRect]) -> Bool {
        // At the screen's maxY a pointer pressed against the edge is still
        // inside our own region. No extra lateral/desktop rows are claimed.
        regions.contains { !$0.isEmpty && !$0.isNull &&
            point.x >= $0.minX && point.x < $0.maxX && point.y >= $0.minY && point.y <= $0.maxY }
    }
    static func canOpenFromSurface(at point:CGPoint, restingRegions:[CGRect], hidden:Bool) -> Bool {
        !hidden && contains(point,in:restingRegions)
    }
    static func canFinishInteraction(epoch: UInt, capturedEpoch: UInt, expanded: Bool,
                                     focused: Bool, hasOwnedInteraction: Bool) -> Bool {
        epoch == capturedEpoch && expanded && !focused && !hasOwnedInteraction
    }
}

// A deliberate close must not immediately re-arm from the same stationary
// cursor. Enter/exit events and finite deadlines are the only trigger source.
struct IslandHoverPolicy {
    private(set) var awaitingExit = false
    mutating func suppressUntilExit() { awaitingExit = true }
    mutating func pointerLeft() { awaitingExit = false }
    func mayOpen(inside:Bool, busy:Bool, hidden:Bool) -> Bool {
        !awaitingExit && inside && !busy && !hidden
    }
    static func mayDismiss(inside:Bool, busy:Bool, editing:Bool, protected:Bool) -> Bool {
        !inside && !busy && !editing && !protected
    }
}

@MainActor final class SurfaceState: ObservableObject {
    @Published var mode: SurfaceMode = .dormant
    @Published var tab: IslandTab = .timer
    @Published var cameraHeight: CGFloat = 0
    @Published var cameraWidth: CGFloat = 0
    @Published var flash: Flash?
    @Published var restingHovered = false
    // Native Liquid Glass is Rodion’s preferred default on macOS 26.
    // The session-only menu switch preserves the passive alternative.
    @Published var useNativeGlass = IslandGlassPolicy.supported
    // Keep an expanded view mounted at its target layout through the resize.
    // 0 is fully collapsed; 1 is fully expanded. This drives only visual reveal
    // while actual panel size is updated by IslandController.
    @Published var transitionProgress: CGFloat = 0
    @Published var transitionTrim: CGFloat = 0
    @Published var expandedContentSize = CGSize(width:448,height:259)
    struct Flash: Equatable { let symbol: String; let title: String }
    var open: () -> Void = {}
    var close: () -> Void = {}
    var rules: () -> Void = {}
}

// Native Liquid Glass is preferred on supported systems. The menu exposes
// the passive alternative; Reduce Transparency always wins.
struct IslandGlassPolicy {
    static var supported: Bool {
        if #available(macOS 26, *) { return true } else { return false }
    }
    static func effectiveNative(requested: Bool, supported: Bool, reduceTransparency: Bool) -> Bool {
        requested && supported && !reduceTransparency
    }
    static func needsKey(fromHover: Bool, nativeEffective: Bool) -> Bool {
        !fromHover || nativeEffective
    }
}

@MainActor final class IslandGlassOption: NSObject {
    let state: SurfaceState
    let supported: Bool
    var onChanged: (() -> Void)?
    init(state:SurfaceState, supported:Bool = IslandGlassPolicy.supported) {
        self.state = state; self.supported = supported
    }
    func makeMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title:"Настоящий Liquid Glass (забирает фокус)",action:#selector(toggle(_:)),keyEquivalent:"")
        item.target = self; sync(item); return item
    }
    func sync(_ item:NSMenuItem) {
        item.isEnabled = supported
        item.state = supported && state.useNativeGlass ? .on : .off
        item.toolTip = supported ?
            "До выхода из приложения. При наведении островок получает фокус и отдаёт его при закрытии." :
            "Требуется macOS 26 или новее."
    }
    @objc func toggle(_ sender:NSMenuItem) {
        guard supported else { return }
        state.useNativeGlass.toggle(); sync(sender); onChanged?()
    }
}

@MainActor final class IslandPanel: NSPanel {
    var interactive = false
    var restingRegions: [CGRect] = []
    var restingStable = false
    var restingMode: SurfaceMode = .dormant
    var canOpenSurface: (() -> Bool)?
    private let inputLog = Logger(subsystem: "dev.skrt0ff.TetsuIsland", category: "Geometry")
    var closeIsland: (() -> Void)?
    var openIsland: (() -> Void)?
    // A real user click may make the small resting window key. Merely ordering
    // it front on a battery/timer event never takes key focus.
    override var canBecomeKey: Bool { interactive || restingStable && !restingRegions.isEmpty }
    override var canBecomeMain: Bool { false }
    // This is a deliberately bounded status-bar surface, not a document window.
    // AppKit's default constraint shifts a panel below the menu bar, leaving a gap
    // under the hardware notch. Geometry.frame owns the safe bounded rectangle.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
    override func cancelOperation(_ sender: Any?) { closeIsland?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { closeIsland?(); return true }
        return super.performKeyEquivalent(with: event)
    }
    // Borderless nonactivating panels otherwise decline clicks delivered to SwiftUI.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            // Dormant/compact panels intentionally cannot become key. Handle the
            // genuine mouse-down directly, so the first click isn't discarded.
            if !interactive { handleRestingClick(event); return }
            if !isKeyWindow { makeKey() }
        }
        super.sendEvent(event)
    }
    func handleRestingClick(_ event: NSEvent) {
        guard !interactive, event.type == .leftMouseDown else { return }
        let local = event.locationInWindow, point = convertPoint(toScreen: local)
        let accepted = IslandInputPolicy.canOpenFromSurface(at:point, restingRegions:restingRegions,
                                                             hidden: !(canOpenSurface?() ?? false))
        inputLog.notice("pointer mode=\(String(describing: self.restingMode), privacy:.public) x=\(local.x, privacy:.public) y=\(local.y, privacy:.public) width=\(self.frame.width, privacy:.public) height=\(self.frame.height, privacy:.public) appActive=\(NSApp.isActive, privacy:.public) key=\(self.isKeyWindow, privacy:.public) accepted=\(accepted, privacy:.public)")
        if accepted { openIsland?() }
        else if isKeyWindow { resignKey() }
    }

}

@MainActor final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// Only local AppKit tracking. The root is tracked while expanded, and the
// narrow region-aware overlay while resting. No global input/system monitor.
@MainActor private final class IslandTrackingRoot: NSView {
    var onHover: ((Bool) -> Void)?
    private var area: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect:.zero, options:[.inVisibleRect,.mouseEnteredAndExited,.activeAlways,.enabledDuringMouseDrag],owner:self,userInfo:nil)
        addTrackingArea(next); area = next
    }
    override func mouseEntered(with event:NSEvent) { onHover?(true) }
    override func mouseExited(with event:NSEvent) { onHover?(false) }
}
@MainActor private final class IslandRestingHitView: NSView {
    var onHover: ((Bool) -> Void)?
    private var areas: [NSTrackingArea] = []
    var regions: [CGRect] = [] {
        didSet {
            guard oldValue != regions else { return }
            needsDisplay = true; updateTrackingAreas(); window?.invalidateCursorRects(for:self)
        }
    }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        if !isHidden { for rect in regions { addCursorRect(rect,cursor:.pointingHand) } }
    }
    override func hitTest(_ point:NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = superview?.convert(point,to:self) ?? point
        return IslandInputPolicy.contains(local,in:regions) ? self : nil
    }
    override func draw(_ dirtyRect:NSRect) {
        NSColor.clear.setFill(); dirtyRect.fill(using:.copy)
        // 3/255 alpha is enough for the native window's owned pixels while
        // almost invisible on a bright desktop. No filled lower wing area.
        NSColor.black.withAlphaComponent(0.012).setFill()
        for rect in regions {
            let paint = rect.intersection(dirtyRect)
            if !paint.isEmpty && !paint.isNull { paint.fill() }
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in areas { removeTrackingArea(area) }; areas.removeAll()
        if !isHidden {
            for rect in regions where !rect.isEmpty {
                let area = NSTrackingArea(rect:rect,options:[.mouseEnteredAndExited,.activeAlways,.enabledDuringMouseDrag],owner:self,userInfo:nil)
                addTrackingArea(area); areas.append(area)
            }
        }
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func mouseDown(with event: NSEvent) { (window as? IslandPanel)?.handleRestingClick(event) }
}

@MainActor final class IslandController: NSObject, NSWindowDelegate, NSMenuDelegate {
    private let state = SurfaceState()
    private let geometryLog = Logger(subsystem: "dev.skrt0ff.TetsuIsland", category: "Geometry")
    let timer = IslandTimer(), power = PowerMonitor(), system = SystemMonitor(), games = GameRules(), shelf = ShelfModel(), media = MediaModel()
    private let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
    private var statusItem: NSStatusItem?
    private var gameWindow: NSWindow?
    private var subs = Set<AnyCancellable>()
    private var expiry: Task<Void, Never>?
    private var screenID: NSNumber?
    private var inhibitors = IslandInhibitors()
    private var screenAsleep: Bool { inhibitors.active }
    private var expanded = false
    private var started = false
    private var interactionEpoch: UInt = 0
    private var menuTracking = false
    private var keyAfterMenuEpoch: UInt?
    private var pickerEpoch: UInt?
    private var restingHitView: IslandRestingHitView?
    private var hoverPolicy = IslandHoverPolicy()
    private var openDwell: Task<Void,Never>?
    private var closeGrace: Task<Void,Never>?
    private var hasEnteredExpanded = false
    private var trackedMenus = Set<ObjectIdentifier>()
    private var wantRefresh = false
    private var sampled = false
    private var suspended = false
    private struct Destination: Equatable {
        let geometry: IslandGeometry
        let mode: SurfaceMode
        let frame: CGRect
    }
    private var destination: Destination?
    private var motion: Task<Void, Never>?
    private let menu = NSMenu()
    private weak var hideItem: NSMenuItem?
    private weak var glassItem: NSMenuItem?
    private lazy var glassOption = IslandGlassOption(state:state)
    private var nativeGlassEffective: Bool {
        IslandGlassPolicy.effectiveNative(requested:state.useNativeGlass,supported:glassOption.supported,
            reduceTransparency:NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    }

    func start() {
        guard !started else { return }
        started = true
        // Sit above the status/menu bar but below genuine pop-up menus. The
        // small owned rectangle does not extend into any unrelated menu zones.
        panel.level = NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue+1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isFloatingPanel = true; panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false
        // ILoveNotch/NotchWindow: do not set ignoresMouseEvents (even false);
        // WindowServer otherwise stops alpha hit-testing the empty pixels.
        panel.isReleasedWhenClosed = false; panel.isMovable = false; panel.worksWhenModal = true
        panel.delegate = self; panel.animationBehavior = .none
        panel.becomesKeyOnlyIfNeeded = false
        panel.closeIsland = { [weak self] in self?.collapse() }
        panel.openIsland = { [weak self] in self?.show() }
        panel.canOpenSurface = { [weak self] in
            guard let self else { return false }
            return self.started && !self.suspended && !self.games.hidden && !self.screenAsleep
        }
        state.open = { [weak self] in self?.show() }; state.close = { [weak self] in self?.collapse() }
        state.rules = { [weak self] in self?.openRules() }
        let content = IslandSurface(state: state, timer: timer, power: power, system: system, shelf: shelf, media: media)
        let host = IslandHostingView(rootView: content)
        host.sizingOptions = []
        let container = IslandTrackingRoot(frame:.zero)
        container.onHover = { [weak self] value in self?.expandedHover(value) }
        host.frame = container.bounds; host.autoresizingMask = [.width,.height]
        container.addSubview(host)
        let hit = IslandRestingHitView(frame:.zero)
        // Draw only the actual owned clickable regions, not the bounding
        // rectangle beneath the side wings.
        hit.wantsLayer = true
        hit.isHidden = true
        hit.onHover = { [weak self] value in self?.restingHover(value) }
        container.addSubview(hit, positioned:.above, relativeTo:host)
        panel.contentView = container; restingHitView = hit

        menu.autoenablesItems = false; menu.delegate = self
        add("Открыть островок", #selector(openFromMenu))
        add("Открыть полку", #selector(openShelf))
        menu.addItem(.separator())
        hideItem = add("Скрыть островок", #selector(toggleHidden))
        add("Скрытие в играх…", #selector(openRules))
        glassOption.onChanged = { [weak self] in self?.glassModeChanged() }
        let materialItem = glassOption.makeMenuItem()
        menu.addItem(materialItem); glassItem = materialItem
        menu.addItem(.separator()); add("Об островке", #selector(about))
        add("Завершить", #selector(quit), key: "q")
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName:"capsule.tophalf.filled", accessibilityDescription:"Островок")
            ?? NSImage(systemSymbolName:"capsule", accessibilityDescription:"Островок")
        item.button?.image?.isTemplate = true; item.button?.toolTip = "Островок"; item.menu = menu; statusItem = item

        timer.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subs)
        media.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subs)
        games.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subs)
        state.$tab.removeDuplicates().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subs)
        shelf.$isChoosingFiles.removeDuplicates().sink { [weak self] choosing in self?.pickerChanged(choosing) }.store(in: &subs)
        timer.onEvent = { [weak self] _, _ in self?.notice("checkmark.circle.fill", "Готово") }
        // Music occupies compact mode only while current metadata exists.
        // No transient music flash: it could outlive a rapid pause/stop.
        power.onEvent = { [weak self] symbol, title in self?.notice(symbol, title) }
        shelf.onEvent = { [weak self] symbol, title in self?.notice(symbol, title) }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(displayChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector:#selector(localMenuBegan(_:)), name:NSMenu.didBeginTrackingNotification, object:nil)
        center.addObserver(self, selector:#selector(localMenuEnded(_:)), name:NSMenu.didEndTrackingNotification, object:nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(sleeping), name: n, object: nil)
        }
        for n in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(waking), name: n, object: nil)
        }
        workspace.addObserver(self, selector: #selector(displayAccessibilityChanged),
                              name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        games.start(); power.start(); refresh(); shelf.activateHistoryPreference(suspended: suspended); media.start(suspended: suspended)
    }
    func stop() {
        guard started else { return }
        started = false
        expanded = false; clearFlash(); hideSurface()
        trackedMenus.removeAll(); menuTracking = false
        subs.removeAll(); shelf.setSuspended(true); media.stop(); timer.setSuspended(true); system.setActive(false)
        power.stop(); games.stop(); gameWindow?.orderOut(nil)
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        NotificationCenter.default.removeObserver(self); NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
    @discardableResult private func add(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self; menu.addItem(item); return item
    }
    func menuWillOpen(_ menu: NSMenu) {
        menuTracking = true; cancelHoverDeadlines()
        hideItem?.title = games.hidden ? "Вернуть островок" : "Скрыть островок"
        if let glassItem { glassOption.sync(glassItem) }
    }
    private func glassModeChanged() {
        // If the user changes the material while already examining the island,
        // key focus may be requested after the menu has stopped tracking.
        guard nativeGlassEffective, started, expanded, panel.isVisible,
              !games.hidden, !suspended, !screenAsleep, !shelf.isChoosingFiles else { return }
        if menuTracking { keyAfterMenuEpoch = interactionEpoch }
        else { panel.makeKey() }
    }
    func menuDidClose(_ menu: NSMenu) {
        menuTracking = false
        if let requested = keyAfterMenuEpoch {
            keyAfterMenuEpoch = nil
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.interactionEpoch == requested, self.expanded,
                      self.started, !self.games.hidden, !self.suspended, self.panel.isVisible else { return }
                self.panel.makeKey()
            }
        } else if expanded, !panel.isKeyWindow {
            scheduleCollapseIfUnfocused()
        }
    }
    @objc private func localMenuBegan(_ note:Notification) {
        if let local = note.object as? NSMenu { trackedMenus.insert(ObjectIdentifier(local)) }
        cancelHoverDeadlines()
    }
    @objc private func localMenuEnded(_ note:Notification) {
        if let local = note.object as? NSMenu { trackedMenus.remove(ObjectIdentifier(local)) }
        if expanded && hasEnteredExpanded && !pointerInsideExpanded { scheduleHoverDismiss() }
    }
    private var ownsInteraction: Bool {
        menuTracking || !trackedMenus.isEmpty || shelf.isChoosingFiles || pickerEpoch != nil ||
            panel.attachedSheet != nil || NSApp.modalWindow != nil
    }
    private var editingText: Bool {
        guard panel.isKeyWindow, let responder = panel.firstResponder else { return false }
        if let editor = responder as? NSTextView { return editor.isEditable }
        if let field = responder as? NSTextField { return field.currentEditor() != nil }
        return false
    }
    private var pointerInsideExpanded: Bool {
        IslandInputPolicy.contains(NSEvent.mouseLocation,in:[panel.frame])
    }
    private var pointerInsideResting: Bool {
        IslandInputPolicy.contains(NSEvent.mouseLocation,in:panel.restingRegions)
    }
    private var suppressHover: Bool { !started || suspended || games.hidden || screenAsleep || ownsInteraction }
    private func cancelHoverDeadlines() {
        openDwell?.cancel(); openDwell = nil
        closeGrace?.cancel(); closeGrace = nil
    }
    private func restingHover(_ entered:Bool) {
        // The compact wing and the lower center sensor are contiguous. Exiting
        // one tracking area while entering the other is not a real departure.
        guard started, !expanded, panel.restingStable else { return }
        let inside = pointerInsideResting
        if !inside {
            hoverPolicy.pointerLeft()
            openDwell?.cancel(); openDwell = nil
            if state.restingHovered { state.restingHovered = false }
            return
        }
        guard entered, hoverPolicy.mayOpen(inside:inside,busy:NSEvent.pressedMouseButtons != 0,hidden:suppressHover) else { return }
        if !state.restingHovered { state.restingHovered = true }
        guard openDwell == nil else { return }
        let captured = interactionEpoch
        openDwell = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.milliseconds(220)) } catch { return }
            guard let self else { return }; self.openDwell = nil
            guard self.interactionEpoch == captured, !self.expanded, self.panel.restingStable,
                  self.hoverPolicy.mayOpen(inside:self.pointerInsideResting,busy:NSEvent.pressedMouseButtons != 0,hidden:self.suppressHover) else {
                if !self.pointerInsideResting { self.hoverPolicy.pointerLeft() }
                self.state.restingHovered = false
                return
            }
            self.geometryLog.notice("hover-open mode=\(String(describing:self.state.mode),privacy:.public)")
            self.show(fromHover:true)
        }
    }
    private func expandedHover(_ entered:Bool) {
        guard started, expanded else { return }
        if entered || pointerInsideExpanded {
            hasEnteredExpanded = true
            closeGrace?.cancel(); closeGrace = nil
        } else if hasEnteredExpanded { scheduleHoverDismiss() }
    }
    private func scheduleHoverDismiss() {
        guard closeGrace == nil, !suppressHover, hasEnteredExpanded, expanded else { return }
        let captured = interactionEpoch
        closeGrace = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.milliseconds(360)) } catch { return }
            guard let self else { return }; self.closeGrace = nil
            guard self.interactionEpoch == captured, self.expanded,
                  IslandHoverPolicy.mayDismiss(inside:self.pointerInsideExpanded,busy:NSEvent.pressedMouseButtons != 0,
                                               editing:self.editingText,protected:self.suppressHover) else { return }
            self.geometryLog.notice("hover-dismiss")
            self.collapse()
        }
    }
    private func identifier(_ screen: NSScreen) -> NSNumber? { screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber }
    private func chooseScreen() -> NSScreen? {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main ?? NSScreen.screens.first
        if let screen { screenID = identifier(screen) }; return screen
    }
    private func currentScreen() -> NSScreen? {
        if let screenID, let s = NSScreen.screens.first(where: { identifier($0) == screenID }) { return s }
        return chooseScreen()
    }
    @objc func openFromMenu() { _ = chooseScreen(); show(explicitRestore:true) }
    @objc private func openShelf() { _ = chooseScreen(); state.tab = .shelf; show(explicitRestore:true) }
    @objc private func toggleHidden() {
        if games.hidden { _ = chooseScreen(); show(explicitRestore:true) }
        else { games.toggleManual(); refresh() }
    }
    @objc func openRules() {
        if gameWindow == nil {
            let view = VStack(alignment: .leading, spacing: 16) {
                Text("Скрытие в играх").font(.title2.bold())
                Text("Во время игры островок не перекрывает экран. Вернуть его можно через значок в строке меню.")
                    .foregroundStyle(.secondary)
                GameRulesPane(rules: games)
            }.padding(24).frame(minWidth: 430, minHeight: 290)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.styleMask = [.titled, .closable, .resizable]; window.title = "Островок · Настройки"
            window.isReleasedWhenClosed = false; window.center(); gameWindow = window
        }
        collapse(); NSApp.activate(ignoringOtherApps: true); gameWindow?.makeKeyAndOrderFront(nil)
    }
    @objc private func about() {
        collapse()
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Островок", .credits:
            NSAttributedString(string:"Геометрия выреза: ILoveNotch, © 2026 Niyam Vora, лицензия MIT.")])
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func sleeping(_ n: Notification) {
        let cause: IslandInhibitors.Cause
        switch n.name {
        case NSWorkspace.screensDidSleepNotification: cause = .displays
        case NSWorkspace.willSleepNotification: cause = .system
        default: cause = .session
        }
        inhibitors.set(cause, true); expanded = false; clearFlash(); refresh()
    }
    @objc private func waking(_ n: Notification) {
        let cause: IslandInhibitors.Cause
        switch n.name {
        case NSWorkspace.screensDidWakeNotification: cause = .displays
        case NSWorkspace.didWakeNotification: cause = .system
        default: cause = .session
        }
        inhibitors.set(cause, false); refresh()
    }
    @objc private func displayChanged() { refresh() }
    @objc private func displayAccessibilityChanged() { refresh() }
    func windowDidResignKey(_ notification: Notification) {
        guard notification.object as? NSWindow === panel, expanded else { return }
        scheduleCollapseIfUnfocused()
    }
    private func scheduleCollapseIfUnfocused() {
        let captured = interactionEpoch
        Task { @MainActor [weak self] in
            try? await Task.sleep(for:.milliseconds(160))
            // This notification may belong to a previous open/close cycle.
            // Wait for ordinary click-up, and protect active drags/owned modals.
            guard let self, self.started else { return }
            let owned = self.ownsInteraction || NSApp.keyWindow != nil || NSEvent.pressedMouseButtons != 0
            if IslandInputPolicy.canFinishInteraction(epoch:self.interactionEpoch, capturedEpoch:captured,
                                                      expanded:self.expanded, focused:self.panel.isKeyWindow,
                                                      hasOwnedInteraction:owned) { self.collapse() }
        }
    }
    private func pickerChanged(_ choosing: Bool) {
        if choosing { cancelHoverDeadlines(); pickerEpoch = expanded ? interactionEpoch : nil; return }
        guard let captured = pickerEpoch else { return }
        // NSOpenPanel's completion runs before AppKit has finished restoring
        // its key window. Hold the interaction until the next event-loop turn.
        Task { @MainActor [weak self] in
            // One finite deferral lets AppKit dismiss the picker before key
            // restoration. This is not a poll and does not activate the app.
            try? await Task.sleep(for:.milliseconds(35))
            guard let self, self.pickerEpoch == captured, self.interactionEpoch == captured else { return }
            guard self.started, self.expanded, !self.suspended, !self.games.hidden,
                  !self.screenAsleep, self.panel.isVisible else { self.pickerEpoch = nil; return }
            self.panel.makeKey()
            self.pickerEpoch = nil
            // Completing a file dialog should leave the shelf visible until the
            // pointer next visits and leaves it, not collapse from an old exit.
            self.hasEnteredExpanded = self.pointerInsideExpanded
        }
    }
    private func show(explicitRestore: Bool = false, fromHover:Bool = false) {
        guard started, !screenAsleep, currentScreen() != nil else { return }
        if shelf.isChoosingFiles { return }
        // Only a deliberate menu action grants an exception to gaming rules.
        // A queued click on a disappearing panel must never turn them off.
        if games.hidden && explicitRestore { games.toggleManual() }
        guard !games.hidden else { return }
        cancelHoverDeadlines()
        interactionEpoch &+= 1
        hasEnteredExpanded = fromHover || pointerInsideResting || (expanded && pointerInsideExpanded)
        clearFlash(); expanded = true; refresh()
        // The checked Liquid Glass option requests key focus on hover.
        // Unchecking it restores passive hover; explicit clicks always can.
        guard IslandGlassPolicy.needsKey(fromHover:fromHover,nativeEffective:nativeGlassEffective) else { return }
        if menuTracking { keyAfterMenuEpoch = interactionEpoch }
        else if panel.isVisible { panel.makeKey() }
    }
    private func collapse() {
        guard expanded else { return }
        expanded = false; interactionEpoch &+= 1; keyAfterMenuEpoch = nil; pickerEpoch = nil
        cancelHoverDeadlines(); hoverPolicy.suppressUntilExit(); hasEnteredExpanded = false
        if state.restingHovered { state.restingHovered = false }
        if panel.isKeyWindow { panel.resignKey() }
        refresh()
    }
    private func clearFlash() {
        expiry?.cancel(); expiry = nil
        if state.flash != nil { state.flash = nil }
    }
    private func notice(_ symbol: String, _ title: String) {
        guard started, !suspended, !games.hidden, !screenAsleep, !expanded else { return }
        expiry?.cancel(); state.flash = .init(symbol: symbol, title: title)
        expiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.state.flash = nil; self?.refresh()
        }
        scheduleRefresh()
    }
    private func scheduleRefresh() {
        guard started, !wantRefresh else { return }
        wantRefresh = true
        Task { @MainActor [weak self] in
            guard let self else { return }; self.wantRefresh = false; if self.started { self.refresh() }
        }
    }
    private func refresh() {
        guard started else { return }
        let screen = currentScreen()
        let hide = games.hidden || screenAsleep || screen == nil
        if hide { expanded = false; clearFlash() }
        if suspended != hide { suspended = hide; shelf.setSuspended(hide); media.setSuspended(hide); timer.setSuspended(hide) }
        guard !hide, let screen else {
            updateSampling(false)
            // Game, sleep and session inhibition take effect before any frame
            // stepping. Do not animate an overlay disappearing over a game.
            hideSurface()
            return
        }
        let geo = IslandGeometry(screen)
        let timerVisible = timer.hasStarted && timer.remainingSeconds > 0
        let playing = media.nowPlaying?.isPlaying == true
        let mode: SurfaceMode = expanded ? .expanded : ((state.flash != nil || timerVisible || playing) ? .compact : .dormant)
        let camH = geo.housing?.height ?? 0, camW = geo.housing?.width ?? 0
        if state.cameraHeight != camH { state.cameraHeight = camH }
        if state.cameraWidth != camW { state.cameraWidth = camW }
        let contentSize = geo.frame(for: .expanded, tab: state.tab).size
        if state.expandedContentSize != contentSize { state.expandedContentSize = contentSize }
        let target = Destination(geometry: geo, mode: mode, frame: geo.frame(for: mode, tab: state.tab))
        present(target)
        updateSampling(expanded && state.tab == .system && panel.isVisible)
    }

    private func updateSampling(_ active: Bool) {
        if sampled != active { sampled = active; system.setActive(active) }
    }
    private func hideSurface() {
        motion?.cancel(); motion = nil; destination = nil
        interactionEpoch &+= 1; keyAfterMenuEpoch = nil; pickerEpoch = nil
        cancelHoverDeadlines(); hoverPolicy.suppressUntilExit(); hasEnteredExpanded = false
        panel.interactive = false; panel.restingRegions = []; panel.restingStable = false
        syncRestingHitArea()
        if panel.isKeyWindow { panel.resignKey() }
        if panel.isVisible { panel.orderOut(nil) }
        if panel.hasShadow { panel.hasShadow = false }
        if state.mode != .dormant { state.mode = .dormant }
        if state.transitionProgress != 0 { state.transitionProgress = 0 }
        if state.transitionTrim != 0 { state.transitionTrim = 0 }
    }

    private func setFrame(_ frame: CGRect) {
        if panel.frame != frame { panel.setFrame(frame, display: true, animate: false) }
        syncRestingHitArea()
    }

    private func syncRestingHitArea() {
        guard let hit = restingHitView else { return }
        let regions = panel.restingRegions.map { $0.intersection(panel.frame) }.filter { !$0.isEmpty && !$0.isNull }
        if panel.interactive || !panel.restingStable || regions.isEmpty {
            if !hit.isHidden { hit.isHidden = true; hit.regions = []; hit.updateTrackingAreas() }
            if state.restingHovered { state.restingHovered = false }
            return
        }
        let bounds = panel.contentView?.bounds ?? .zero
        if hit.frame != bounds { hit.frame = bounds }
        let changed = hit.isHidden
        if hit.isHidden { hit.isHidden = false }
        hit.regions = regions.map { panel.convertFromScreen($0) }
        if changed { hit.updateTrackingAreas(); panel.invalidateCursorRects(for:hit) }
    }
    private func finish(_ target: Destination) {
        // Progress and mode agree at the final, exact anchored frame. On a
        // notchless display truly dormant means no window or click interceptor.
        if target.frame.isEmpty {
            panel.orderOut(nil)
        } else {
            setFrame(target.frame)
            if !panel.isVisible { panel.orderFrontRegardless(); setFrame(target.frame) }
        }
        panel.interactive = target.mode == .expanded
        panel.restingRegions = target.geometry.restingHitRegions(for:target.mode)
        panel.restingMode = target.mode; panel.restingStable = !panel.restingRegions.isEmpty
        syncRestingHitArea()
        if panel.hasShadow != (target.mode == .expanded) { panel.hasShadow = target.mode == .expanded }
        if state.mode != target.mode { state.mode = target.mode }
        let end: CGFloat = target.mode == .expanded ? 1 : 0
        if state.transitionProgress != end { state.transitionProgress = end }
        if state.transitionTrim != 0 { state.transitionTrim = 0 }
        if target.mode != .expanded, !pointerInsideResting { hoverPolicy.pointerLeft() }
        if target.mode == .expanded, hasEnteredExpanded && !pointerInsideExpanded { scheduleHoverDismiss() }
        if !target.frame.isEmpty {
            let actual = panel.frame
            geometryLog.notice("mode=\(String(describing: target.mode), privacy: .public) targetTop=\(target.frame.maxY, privacy: .public) actualTop=\(actual.maxY, privacy: .public) screenTop=\(target.geometry.screen.maxY, privacy: .public) targetWidth=\(target.frame.width, privacy: .public) actualWidth=\(actual.width, privacy: .public)")
        }
    }

    private func present(_ target: Destination) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // During timer ticks/other unrelated state changes leave the in-flight
        // animation alone. Turning Reduced Motion on snaps the current motion.
        if destination == target {
            if reduceMotion, motion != nil {
                motion?.cancel(); motion = nil; finish(target)
            } else if motion == nil, !target.frame.isEmpty, !panel.isVisible {
                finish(target)
            }
            return
        }
        let previous = destination
        let wasVisible = panel.isVisible
        openDwell?.cancel(); openDwell = nil
        motion?.cancel(); motion = nil
        destination = target

        // Motion between displays would slide over unrelated menu bars. Snap if
        // screen configuration changed, and on an initial/wake-to-idle render.
        guard !reduceMotion, previous?.geometry == target.geometry,
              wasVisible || target.mode == .expanded else {
            finish(target); return
        }

        let seed = target.geometry.frame(for: .compact)
        let start = wasVisible ? panel.frame : seed
        let end = target.frame.isEmpty ? seed : target.frame
        guard !start.isEmpty, !end.isEmpty, start != end else {
            finish(target); return
        }

        // Hold one expanded composition through both directions only. That
        // prevents dormant labels or controls popping in at full panel size.
        let animatingOpen = target.mode == .expanded
        let keepExpanded = animatingOpen || state.mode == .expanded
        let startProgress: CGFloat = state.mode == .expanded ? state.transitionProgress : 0
        let endProgress: CGFloat = animatingOpen ? 1 : 0
        let startTrim: CGFloat = state.mode == .expanded ? state.transitionTrim :
            max(0,start.height-target.geometry.restingVisualHeight(for:state.mode,hovered:state.restingHovered))
        let endTrim: CGFloat = animatingOpen || target.frame.isEmpty ? 0 :
            max(0,end.height-target.geometry.restingVisualHeight(for:target.mode))
        if keepExpanded { state.mode = .expanded; state.transitionTrim = startTrim }
        else { state.mode = target.mode }
        if state.transitionProgress != startProgress { state.transitionProgress = startProgress }
        panel.interactive = animatingOpen // only explicit open may request key focus
        // Preserve the actual clickable resting lip on a physical screen, but
        // stop accepting input over the disappearing full-size panel.
        panel.restingRegions = []; panel.restingStable = false
        panel.restingMode = target.mode
        // No lower sensor is mounted while the surface is moving. Its
        // completely transparent corners pass through; clicks on disappearing
        // controls do not reopen it or trigger any action.
        syncRestingHitArea()
        if animatingOpen && !panel.hasShadow { panel.hasShadow = true }
        if !wasVisible { setFrame(start); panel.orderFrontRegardless(); setFrame(start) }

        let duration: Double = animatingOpen ? 0.22 : 0.18
        let startTime = ProcessInfo.processInfo.systemUptime
        motion = Task { @MainActor [weak self] in
            guard let self, self.started else { return }
            while !Task.isCancelled {
                if self.games.hidden || self.screenAsleep { self.refresh(); return }
                let t = CGFloat((ProcessInfo.processInfo.systemUptime-startTime)/duration)
                if t >= 1 { break }
                let p = startProgress+(endProgress-startProgress)*IslandMotion.eased(t)
                let frame = IslandMotion.frame(from: start, to: end, at:t)
                if self.state.transitionProgress != p { self.state.transitionProgress = p }
                if keepExpanded {
                    let trim = startTrim+(endTrim-startTrim)*IslandMotion.eased(t)
                    if self.state.transitionTrim != trim { self.state.transitionTrim = trim }
                }
                self.setFrame(frame)
                do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
            }
            guard !Task.isCancelled, self.destination == target else { return }
            self.motion = nil; self.finish(target)
        }
    }
}
