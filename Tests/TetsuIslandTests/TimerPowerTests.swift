import Foundation
import IOKit.ps
import Testing
@testable import TetsuIsland

@MainActor
private final class FocusClock {
    var date = Date(timeIntervalSinceReferenceDate: 700_000_000)
    func step(_ seconds: TimeInterval) { date.addTimeInterval(seconds) }
    func make(_ seconds: Int = 60) -> IslandTimer {
        IslandTimer(seconds: seconds, now: { self.date }, automaticallySchedules: false)
    }
}

@Suite("Focus deadline and native power changes")
@MainActor
struct TimerPowerTests {
    @Test func durationBoundsAndCustomDisplay() {
        let timer = FocusClock().make()
        #expect(IslandTimer().display == "25:00")
        #expect(timer.display == "01:00")
        timer.select(-9)
        #expect(timer.chosenSeconds == 1)
        timer.select(61)
        #expect(timer.display == "01:01")
        timer.select(99_999)
        #expect(timer.display == "99:59")
        #expect(!timer.isRunning && !timer.hasStarted)
    }

    @Test func pauseAndResumePreserveSubsecondRemainder() {
        let clock = FocusClock(), timer = clock.make(2)
        timer.toggle()
        clock.step(0.75)
        timer.toggle()
        #expect(timer.hasStarted && !timer.isRunning && timer.remainingSeconds == 2)
        clock.step(3_600)
        timer.refresh()
        #expect(timer.remainingSeconds == 2)
        timer.toggle()
        clock.step(0.5)
        timer.refresh()
        #expect(timer.remainingSeconds == 1)
        clock.step(0.75)
        timer.refresh()
        #expect(timer.remainingSeconds == 0 && !timer.isRunning && !timer.hasStarted)
    }

    @Test func sleepCatchUpOccursOnceAndRestartWorks() {
        let clock = FocusClock(), timer = clock.make(90)
        var notifications = [String]()
        timer.onEvent = { symbol, _ in notifications.append(symbol) }
        timer.toggle()
        timer.setSuspended(true)
        clock.step(6 * 3_600)
        timer.setSuspended(false)
        timer.refresh()
        #expect(notifications == ["timer"])
        #expect(timer.display == "00:00")
        timer.toggle()
        #expect(timer.isRunning && timer.display == "01:30")
        timer.reset()
        clock.step(100)
        timer.refresh()
        #expect(!timer.isRunning && !timer.hasStarted && notifications.count == 1)
    }

    @Test func presetChangeReplacesCountdownWithoutLateFinish() {
        let clock = FocusClock(), timer = clock.make(5)
        var count = 0
        timer.onEvent = { _, _ in count += 1 }
        timer.toggle()
        clock.step(2)
        timer.select(1500)
        clock.step(20)
        timer.refresh()
        #expect(timer.remainingSeconds == 1500 && !timer.hasStarted && count == 0)
    }

    @Test func overduePauseFinishesRatherThanPausingAtZero() {
        let clock = FocusClock(), timer = clock.make(1)
        var count = 0
        timer.onEvent = { _, _ in count += 1 }
        timer.toggle()
        clock.step(3)
        timer.toggle()
        #expect(!timer.isRunning && !timer.hasStarted && count == 1)
    }

    @Test func powerBaselineAndOrdinaryPercentAreSilent() {
        let power = PowerMonitor()
        var events = [String]()
        power.onEvent = { _, title in events.append(title) }
        power.accept(nil)
        power.accept(.init(percent: 81, onAC: false, charged: false))
        power.accept(.init(percent: 80, onAC: false, charged: false))
        #expect(events.isEmpty && power.snapshot?.percent == 80)
        power.accept(.init(percent: 80, onAC: true, charged: false))
        power.accept(.init(percent: 80, onAC: true, charged: false))
        power.accept(.init(percent: 100, onAC: true, charged: true))
        power.accept(.init(percent: 99, onAC: false, charged: false))
        #expect(events == ["80%", "Заряжено", "99%"])
        power.stop()
        #expect(power.snapshot == nil)
    }

    @Test func missingBatteryThenReturnDoesNotInventChange() {
        let power = PowerMonitor()
        var count = 0
        power.onEvent = { _, _ in count += 1 }
        power.accept(.init(percent: 80, onAC: false, charged: false))
        power.accept(nil)
        power.accept(.init(percent: 100, onAC: true, charged: true))
        #expect(count == 0 && power.snapshot?.charged == true)
    }

    @Test func lowThresholdsOnlyOnDownwardCrossingOnBattery() {
        func snap(_ percent: Int, ac: Bool = false) -> PowerSnapshot {
            .init(percent: percent, onAC: ac, charged: false)
        }
        #expect(PowerMonitor.event(from: snap(21), to: snap(20)) == PowerEvent(symbol: "battery.25percent", title: "20%"))
        #expect(PowerMonitor.event(from: snap(20), to: snap(19)) == nil)
        #expect(PowerMonitor.event(from: snap(31), to: snap(8)) == PowerEvent(symbol: "battery.0percent", title: "8%"))
        #expect(PowerMonitor.event(from: snap(9), to: snap(10)) == nil)
        #expect(PowerMonitor.event(from: snap(21, ac: true), to: snap(19, ac: true)) == nil)
    }

    @Test func snapshotsRejectExternalAndMalformedSources() {
        let valid: [String: Any] = [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: 29,
                                    kIOPSMaxCapacityKey: 100, kIOPSPowerSourceStateKey: kIOPSACPowerValue,
                                    kIOPSIsChargedKey: false]
        #expect(PowerSnapshot(valid) == PowerSnapshot(percent: 29, onAC: true, charged: false))
        #expect(PowerSnapshot(valid.merging([kIOPSTypeKey: "UPS"], uniquingKeysWith: { $1 })) == nil)
        #expect(PowerSnapshot(valid.merging([kIOPSMaxCapacityKey: 0], uniquingKeysWith: { $1 })) == nil)
        #expect(PowerSnapshot(percent: 120, onAC: false, charged: true) == PowerSnapshot(percent: 100, onAC: false, charged: false))
    }
}
