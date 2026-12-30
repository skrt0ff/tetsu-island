// SPDX-License-Identifier: MIT
// Power-source reading and event classification adapted from ILoveNotch,
// Copyright (c) 2026 Niyam Vora. See the upstream LICENSE in this repository.
import Combine
import Foundation
import IOKit.ps

/// A one-shot wall-clock deadline, never a counter decremented by best-effort ticks.
@MainActor
final class IslandTimer: ObservableObject {
    @Published private(set) var chosenSeconds: Int
    @Published private(set) var remainingSeconds: Int
    @Published private(set) var isRunning = false
    @Published private(set) var hasStarted = false
    var onEvent: ((String, String) -> Void)?
    var display: String { Self.format(remainingSeconds) }

    private let now: () -> Date
    private let automaticallySchedules: Bool
    private var deadline: Date?
    private var pausedInterval: TimeInterval?
    private var wakeup: Timer?
    private var suspended = false

    init(seconds: Int = 1500, now: @escaping () -> Date = Date.init, automaticallySchedules: Bool = true) {
        let duration = Self.clamp(seconds)
        chosenSeconds = duration
        remainingSeconds = duration
        self.now = now
        self.automaticallySchedules = automaticallySchedules
    }

    nonisolated static func format(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    nonisolated private static func clamp(_ seconds: Int) -> Int { min(5999, max(1, seconds)) }

    func select(_ seconds: Int) {
        chosenSeconds = Self.clamp(seconds)
        reset()
    }

    func toggle() {
        let t = now()
        if let deadline {
            let left = deadline.timeIntervalSince(t)
            if left <= 0 { finish(); return }
            pausedInterval = left
            self.deadline = nil
            clearWakeup()
            remainingSeconds = Int(ceil(left))
            isRunning = false
        } else {
            let interval = pausedInterval ?? Double(chosenSeconds)
            pausedInterval = nil
            deadline = t.addingTimeInterval(interval)
            hasStarted = true
            isRunning = true
            refresh()
        }
    }

    func reset() {
        clearWakeup()
        deadline = nil
        pausedInterval = nil
        remainingSeconds = chosenSeconds
        isRunning = false
        hasStarted = false
    }

    /// During a game there is one wakeup for completion, not a per-second UI tick.
    func setSuspended(_ value: Bool) {
        guard suspended != value else { return }
        suspended = value
        refresh()
    }

    /// May also be called when the system wakes; reconciles time immediately.
    func refresh() {
        clearWakeup()
        guard let deadline else { return }
        let t = now()
        let left = deadline.timeIntervalSince(t)
        guard left > 0 else { finish(); return }
        let shown = Int(ceil(left))
        if remainingSeconds != shown { remainingSeconds = shown }
        guard automaticallySchedules else { return }
        let next = suspended ? deadline : deadline.addingTimeInterval(-Double(shown - 1))
        let wakeup = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        self.wakeup = wakeup
        RunLoop.main.add(wakeup, forMode: .common)
    }

    private func clearWakeup() {
        wakeup?.invalidate()
        wakeup = nil
    }

    private func finish() {
        guard deadline != nil else { return }
        clearWakeup()
        deadline = nil
        pausedInterval = nil
        remainingSeconds = 0
        isRunning = false
        hasStarted = false
        onEvent?("timer", "Таймер завершён")
    }
}

struct PowerSnapshot: Equatable, Sendable {
    let percent: Int
    let onAC: Bool
    let charged: Bool

    init(percent: Int, onAC: Bool, charged: Bool) {
        self.percent = min(100, max(0, percent))
        self.onAC = onAC
        self.charged = charged && onAC
    }

    init?(_ description: [String: Any]) {
        guard description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let current = description[kIOPSCurrentCapacityKey] as? Int,
              let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { return nil }
        let percent = Int(min(1, max(0, Double(current) / Double(maximum))) * 100.0 + 1e-8)
        self.init(percent: percent, onAC: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                  charged: description[kIOPSIsChargedKey] as? Bool ?? false)
    }
}

struct PowerEvent: Equatable, Sendable {
    let symbol: String
    let title: String
}

/// The IOKit callback never stores a raw pointer to an application object.
private let powerChangeSignal = Notification.Name("island.internal-power-source-change")

private final class PowerSubscription {
    let source: CFRunLoopSource
    let observer: NSObjectProtocol
    init(source: CFRunLoopSource, observer: NSObjectProtocol) {
        self.source = source
        self.observer = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
    deinit {
        CFRunLoopSourceInvalidate(source)
        NotificationCenter.default.removeObserver(observer)
    }
}

@MainActor
final class PowerMonitor: ObservableObject {
    @Published private(set) var snapshot: PowerSnapshot?
    var onEvent: ((String, String) -> Void)?
    private var subscription: PowerSubscription?

    func start() {
        guard subscription == nil else { return }
        snapshot = Self.read()
        guard snapshot != nil else { return }  // Desktop or unsupported power source.
        let callback: IOPowerSourceCallbackType = { _ in
            NotificationCenter.default.post(name: powerChangeSignal, object: nil)
        }
        guard let source = IOPSNotificationCreateRunLoopSource(callback, nil)?.takeRetainedValue() else { return }
        let observer = NotificationCenter.default.addObserver(forName: powerChangeSignal, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.accept(Self.read()) }
        }
        subscription = PowerSubscription(source: source, observer: observer)
        // Read again after subscribing: the battery could have changed during setup.
        snapshot = Self.read()
    }

    func stop() { subscription = nil; snapshot = nil }

    func accept(_ new: PowerSnapshot?) {
        guard snapshot != new else { return }
        let previous = snapshot
        snapshot = new
        guard let previous, let new, let event = Self.event(from: previous, to: new) else { return }
        onEvent?(event.symbol, event.title)
    }

    nonisolated static func event(from old: PowerSnapshot, to new: PowerSnapshot) -> PowerEvent? {
        if new.onAC != old.onAC {
            return PowerEvent(symbol: new.onAC ? "battery.100percent.bolt" : symbol(for: new.percent),
                              title: "\(new.percent)%")
        }
        if new.charged && !old.charged { return PowerEvent(symbol: "battery.100percent", title: "Заряжено") }
        if !new.onAC && [10, 20].contains(where: { old.percent > $0 && new.percent <= $0 }) {
            return PowerEvent(symbol: symbol(for: new.percent), title: "\(new.percent)%")
        }
        return nil
    }

    nonisolated static func symbol(for percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private nonisolated static func read() -> PowerSnapshot? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        return sources.lazy.compactMap { source in
            let map = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return map.flatMap(PowerSnapshot.init)
        }.first
    }
}
