import Combine
import Testing
@testable import TetsuIsland

struct SystemGamesTests {
    @Test func cpuUsesDeltasAcrossTickWrapAndIgnoresFirstOrStalledSample() {
        let a = IslandCPUTicks(user: UInt32.max - 1, system: 10, idle: 20, nice: 0)
        let b = IslandCPUTicks(user: 1, system: 11, idle: 26, nice: 0)
        #expect(b.percent(since: a) == 40)
        #expect(a.percent(since: nil) == nil)
        #expect(a.percent(since: a) == nil)
    }
    @Test func memoryIsBoundedAndNeverInfersUnknown() {
        #expect(IslandMemoryEstimate(active: 10, wired: 4, compressed: 2, pageSize: 4096, total: 102400)?.used == 65536)
        #expect(IslandMemoryEstimate(active: 800, wired: 0, compressed: 0, pageSize: 4096, total: 500)?.used == 500)
        #expect(IslandMemoryEstimate(active: 1, wired: 1, compressed: 1, pageSize: 0, total: 4096) == nil)
        #expect(IslandMemoryEstimate(active: .max, wired: .max, compressed: .max, pageSize: .max, total: 1) == nil)
    }
    @Test func onlySelectedGamesHideUntilLastExits() {
        var p = IslandGamePolicy()
        let x = IslandGameInstance(id: "game.1", pid: 1), y = IslandGameInstance(id: "game.2", pid: 2)
        let other = IslandGameInstance(id: "com.valve.steam", pid: 8)
        p.reconcile([x, y, other]); #expect(!p.hidden)
        p.setSelected(["game.1", "game.2"])
        p.reconcile([other]); #expect(!p.hidden)
        p.reconcile([x, y, other]); #expect(p.hidden)
        p.reconcile([other, y]); #expect(p.hidden)
        p.reconcile([other]); #expect(!p.hidden)
    }
    @Test func manualRevealIsTemporaryPerGameInstanceAndManualHideSurvivesExit() {
        var p = IslandGamePolicy()
        let a = IslandGameInstance(id: "a", pid: 1), b = IslandGameInstance(id: "b", pid: 2)
        p.setSelected(["a", "b"]); p.reconcile([a]); #expect(p.hidden)
        p.toggle(); #expect(!p.hidden)
        p.reconcile([a]); #expect(!p.hidden)
        p.reconcile([a, b]); #expect(p.hidden)
        p.reconcile([a]); #expect(!p.hidden)
        p.reconcile([]); p.reconcile([.init(id: "a", pid: 3)]); #expect(p.hidden)
        p.toggle(); #expect(!p.hidden)
        p.toggle(); #expect(p.manual && p.hidden)
        p.reconcile([]); #expect(p.hidden)
        p.toggle(); #expect(!p.hidden)
    }
    @Test func removingSelectedGameRestoresImmediately() {
        var p = IslandGamePolicy()
        p.setSelected(["a"]); p.reconcile([.init(id: "a", pid: 1)])
        #expect(p.hidden)
        p.setSelected([]); #expect(!p.hidden)
    }
    @Test func repeatedLaunchDoesNotRevokeRevealButSamePIDAfterExitHides() {
        var p = IslandGamePolicy()
        let x = IslandGameInstance(id: "game.a", pid: 3)
        p.setSelected(["game.a"])
        p.didLaunch(x); #expect(p.hidden)
        p.toggle(); #expect(!p.hidden)
        p.didLaunch(x); #expect(!p.hidden)
        p.didLaunch(.init(id: "unrelated", pid: 4)); #expect(!p.hidden)
        p.didTerminate(pid: 4); #expect(!p.hidden)
        p.didTerminate(pid: 3); #expect(!p.hidden)
        p.didLaunch(x); #expect(p.hidden)
    }
    @Test func multipleInstancesOfSameBundleAndRemovingRuleWhileManuallyHidden() {
        var p = IslandGamePolicy()
        p.setSelected(["game"])
        p.didLaunch(.init(id: "game", pid: 13))
        p.didLaunch(.init(id: "game", pid: 14))
        p.didTerminate(pid: 13); #expect(p.hidden)
        p.toggle(); #expect(!p.hidden)
        p.toggle(); #expect(p.hidden && p.manual)
        p.setSelected([]); #expect(p.manual && p.hidden)
        p.toggle(); #expect(!p.hidden)
        p.didTerminate(pid: 14); #expect(!p.hidden)
    }
    @Test @MainActor func noApplicationObserversWithoutRulesAndStopClearsManualHide() {
        let rules = GameRules()
        rules.start()
        rules.start()
        #expect(!rules.hidden)
        #expect(!rules.isWatchingApplications)
        rules.toggleManual()
        #expect(rules.hidden && rules.manuallyHidden)
        rules.stop()
        #expect(!rules.hidden && !rules.manuallyHidden)
        rules.start()
        #expect(!rules.hidden && !rules.isWatchingApplications)
        rules.stop()
    }
    @Test @MainActor func monitorDoesNotDuplicatePollingAndResetsDeltaOnReopen() async throws {
        let monitor = SystemMonitor()
        var updates = 0
        let observation = monitor.$thermalState.dropFirst().sink { _ in updates += 1 }
        defer { monitor.setActive(false); observation.cancel() }
        monitor.setActive(true); #expect(updates == 1); #expect(monitor.cpuPercent == nil)
        monitor.setActive(true); #expect(updates == 1)
        monitor.setActive(false)
        monitor.setActive(true); #expect(updates == 2); #expect(monitor.cpuPercent == nil)
        monitor.setActive(false)
        // Neither the first nor the reopened job may emit after cancellation.
        try await Task.sleep(for: .milliseconds(2200))
        #expect(updates == 2)
    }
}
