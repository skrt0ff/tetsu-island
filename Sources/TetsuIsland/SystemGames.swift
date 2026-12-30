import AppKit
import Combine
import Darwin
import SwiftUI

// host_statistics returns cumulative 32-bit tick counters, not a percentage.
struct IslandCPUTicks: Equatable {
    let user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
    func percent(since old: Self?) -> Double? {
        guard let old else { return nil }
        let busy = UInt64(user &- old.user) + UInt64(system &- old.system) + UInt64(nice &- old.nice)
        let all = busy + UInt64(idle &- old.idle)
        guard all > 0 else { return nil }
        return 100 * Double(busy) / Double(all)
    }
}

struct IslandMemoryEstimate: Equatable {
    let used: UInt64, total: UInt64
    init?(active: UInt32, wired: UInt32, compressed: UInt32, pageSize: UInt64, total: UInt64) {
        guard pageSize > 0, total > 0 else { return nil }
        let pages = UInt64(active) + UInt64(wired) + UInt64(compressed)
        let bytes = pages.multipliedReportingOverflow(by: pageSize)
        guard !bytes.overflow else { return nil }
        self.used = min(bytes.partialValue, total)
        self.total = total
    }
}

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var cpuPercent: Double?
    @Published private(set) var memory: IslandMemoryEstimate?
    @Published private(set) var swapUsedBytes: UInt64?
    @Published private(set) var thermalState: ProcessInfo.ThermalState?
    private var previous: IslandCPUTicks?
    private var job: Task<Void, Never>?

    func setActive(_ active: Bool) {
        if active {
            guard job == nil else { return }
            previous = nil
            sample()
            job = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    self.sample()
                }
            }
        } else {
            job?.cancel(); job = nil
            previous = nil
        }
    }

    private func sample() {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var c = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: c) / MemoryLayout<integer_t>.size)
        let cpuStatus = withUnsafeMutablePointer(to: &c) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        let current: IslandCPUTicks? = cpuStatus == KERN_SUCCESS &&
            Int(count) >= MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
            ? .init(user: c.cpu_ticks.0, system: c.cpu_ticks.1, idle: c.cpu_ticks.2, nice: c.cpu_ticks.3) : nil
        cpuPercent = current?.percent(since: previous)
        previous = current

        var vm = vm_statistics64_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let vmStatus = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &vmCount)
            }
        }
        var pageSize: vm_size_t = 0
        if vmStatus == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS,
           Int(vmCount) >= MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size {
            memory = .init(active: vm.active_count, wired: vm.wire_count, compressed: vm.compressor_page_count,
                           pageSize: UInt64(pageSize), total: ProcessInfo.processInfo.physicalMemory)
        } else { memory = nil }

        var swap = xsw_usage()
        var bytes = MemoryLayout.size(ofValue: swap)
        swapUsedBytes = sysctlbyname("vm.swapusage", &swap, &bytes, nil, 0) == 0 &&
            bytes == MemoryLayout<xsw_usage>.size ? swap.xsu_used : nil
        thermalState = ProcessInfo.processInfo.thermalState
    }
}

@MainActor
struct SystemPane: View {
    @ObservedObject var monitor: SystemMonitor
    private func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }
    private var thermal: String {
        guard let state = monitor.thermalState else { return "Нет данных" }
        switch state {
        case .nominal: return "Норма"
        case .fair: return "Умеренная"
        case .serious: return "Высокая"
        case .critical: return "Критическая"
        @unknown default: return "Неизвестна"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                metric("Процессор", icon: "cpu", value: monitor.cpuPercent.map { "\(Int($0.rounded()))%" } ?? "—")
                    .help("Общая загрузка процессора. Для расчёта нужны две выборки с интервалом 2 секунды.")
                metric("ОЗУ ≈", icon: "memorychip", value: monitor.memory.map { size($0.used) + " / " + size($0.total) } ?? "—")
                    .help("Оценка занятой физической памяти: активные, закреплённые и сжатые страницы.")
            }
            HStack(spacing: 8) {
                metric("Подкачка", icon: "internaldrive", value: monitor.swapUsedBytes.map { $0 == 0 ? "0 Б" : size($0) } ?? "—")
                    .help("Занятый сейчас объём подкачки. Это не скорость записи и не показатель износа SSD.")
                metric("Тепловая нагрузка", icon: "thermometer.medium", value: thermal)
                    .help("Оценка нагрева от macOS, а не температура в градусах.")
            }
            Text("GPU, вентиляторы и температура в °C: недоступно.")
                .font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.82)
                .accessibilityLabel("GPU, обороты вентиляторов и температура в градусах недоступны.")
        }
        .font(.callout)
    }
    private func metric(_ label: String, icon: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(label, systemImage: icon)
                .font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.90)
            Text(verbatim: value).font(.system(.callout, design: .rounded, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.77)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// Treat a running instance as a pair, not just a bundle ID. Revealing the
// Island during one game must not permanently disable that game's rule.
struct IslandGameInstance: Hashable {
    let id: String
    let pid: Int32
}
struct IslandGamePolicy {
    private(set) var selected: Set<String> = []
    private(set) var running: Set<IslandGameInstance> = []
    private var allowed: Set<IslandGameInstance> = []
    var manual = false
    var hidden: Bool { manual || !running.subtracting(allowed).isEmpty }
    mutating func setSelected(_ ids: Set<String>) {
        selected = ids
        reconcile(running)
    }
    mutating func reconcile(_ apps: Set<IslandGameInstance>) {
        running = apps.filter { selected.contains($0.id) }
        allowed.formIntersection(running)
    }
    mutating func didLaunch(_ app: IslandGameInstance) {
        guard selected.contains(app.id) else { return }
        // Repeated notifications for an already-known app should not revoke
        // a manual exception. Termination/reconciliation clears the session.
        guard !running.contains(app) else { return }
        running = running.filter { $0.pid != app.pid }
        allowed = allowed.filter { $0.pid != app.pid }
        running.insert(app)
    }
    mutating func didTerminate(pid: Int32) {
        reconcile(running.filter { $0.pid != pid })
    }
    mutating func toggle() {
        if hidden {
            manual = false
            allowed = running
        } else {
            manual = true
        }
    }
}

struct IslandGameChoice: Identifiable, Hashable { let id: String; let name: String }

@MainActor
final class GameRules: ObservableObject {
    @Published private(set) var hidden = false
    @Published var manuallyHidden = false {
        didSet {
            if manuallyHidden != policy.manual {
                policy.manual = manuallyHidden
                publish()
            }
        }
    }
    @Published private(set) var selected: [IslandGameChoice] = []
    private var policy = IslandGamePolicy()
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private var observationGeneration = 0

    // No application observers at all until a user explicitly selects a rule.
    var isWatchingApplications: Bool { !observers.isEmpty }
    func start() {
        guard !started else { return }
        started = true
        reconcileObservers()
        synchronizeRunning()
    }
    private func reconcileObservers() {
        guard started, !policy.selected.isEmpty else { removeObservers(); return }
        guard observers.isEmpty else { return }
        observationGeneration += 1
        let generation = observationGeneration
        let nc = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = nc.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                // Main queue delivery is explicit. No app metadata is examined
                // unless the user currently has at least one selected game rule.
                guard let owner = self else { return }
                guard MainActor.assumeIsolated({
                    owner.observationGeneration == generation && owner.started
                }) else { return }
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                let id = event == NSWorkspace.didLaunchApplicationNotification ? app.bundleIdentifier : nil
                let ended = app.isTerminated
                MainActor.assumeIsolated {
                    guard owner.observationGeneration == generation, owner.started else { return }
                    if event == NSWorkspace.didTerminateApplicationNotification {
                        owner.policy.didTerminate(pid: pid)
                    } else if let id, !ended {
                        owner.policy.didLaunch(.init(id: id, pid: pid))
                    }
                    owner.publish()
                }
            }
            observers.append(token)
        }
        // Reconcile selected IDs after sleep/switching users in case a process
        // exited while this session was inactive. No background polling.
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(nc.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.observationGeneration == generation, self.started else { return }
                    self.synchronizeRunning()
                }
            })
        }
    }
    private func removeObservers() {
        guard !observers.isEmpty else { return }
        observationGeneration += 1
        let nc = NSWorkspace.shared.notificationCenter
        for token in observers { nc.removeObserver(token) }
        observers.removeAll()
    }
    func stop() {
        started = false
        removeObservers()
        policy.reconcile([]); policy.manual = false
        publish()
    }
    func toggleManual() {
        policy.toggle()
        publish()
    }
    private func publish() {
        if manuallyHidden != policy.manual { manuallyHidden = policy.manual }
        if hidden != policy.hidden { hidden = policy.hidden }
    }
    func choices() -> [IslandGameChoice] {
        let mine = ProcessInfo.processInfo.processIdentifier
        var appNames: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular &&
            app.processIdentifier != mine && !app.isTerminated {
            if let id = app.bundleIdentifier { appNames[id] = app.localizedName ?? id }
        }
        return appNames.map { .init(id: $0.key, name: $0.value) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    @discardableResult
    func select(_ app: IslandGameChoice) -> Bool {
        if selected.contains(where: { $0.id == app.id }) { return true }
        // The list might have been displayed before the game closed. Do not
        // silently install a stale rule for an application the user cannot see.
        guard let current = choices().first(where: { $0.id == app.id }) else { return false }
        selected.append(current); applySelections()
        return true
    }
    func remove(_ id: String) {
        selected.removeAll { $0.id == id }; applySelections()
    }
    private func applySelections() {
        policy.setSelected(Set(selected.map(\.id)))
        reconcileObservers()
        synchronizeRunning()
    }
    private func synchronizeRunning() {
        guard started, !policy.selected.isEmpty, !observers.isEmpty else { policy.reconcile([]); publish(); return }
        let matches = NSWorkspace.shared.runningApplications.compactMap { app -> IslandGameInstance? in
            guard !app.isTerminated, let id = app.bundleIdentifier, policy.selected.contains(id) else { return nil }
            return .init(id: id, pid: app.processIdentifier)
        }
        policy.reconcile(Set(matches))
        publish()
    }
}

@MainActor
struct GameRulesPane: View {
    @ObservedObject var rules: GameRules
    @State private var choosing = false
    @State private var options: [IslandGameChoice] = []
    @State private var choiceMessage: String?

    private func refreshChoices() {
        options = rules.choices().filter { candidate in
            !rules.selected.contains(where: { $0.id == candidate.id })
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(rules.hidden ? "Островок скрыт" : "Островок виден",
                      systemImage: rules.hidden ? "eye.slash" : "eye")
                    .font(.headline)
                Spacer()
                Button(rules.hidden ? "Вернуть островок" : "Скрыть сейчас") { rules.toggleManual() }
                    .controlSize(.small)
            }
            Text("Скрытие действует только для отмеченных приложений. Вернуть островок можно через строку меню.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // Reserve the space in the empty state too. Choosing the first app
            // must not push the remaining controls outside the settings window.
            Group {
                if rules.selected.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Нет выбранных приложений").font(.callout.weight(.medium))
                        Text("Автоматическое скрытие выключено.").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(rules.selected) { app in
                                HStack {
                                    Text(app.name).lineLimit(1).help(app.id)
                                    Spacer()
                                    Button { rules.remove(app.id) } label: { Image(systemName: "minus.circle") }
                                        .buttonStyle(.plain)
                                        .help("Убрать правило для \(app.name)")
                                        .accessibilityLabel("Убрать \(app.name)")
                                }.frame(height: 27)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 54)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            Button {
                choiceMessage = nil
                refreshChoices()
                choosing = true
            } label: { Label("Выбрать открытое приложение", systemImage: "plus.circle") }
            .popover(isPresented: $choosing) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Открытые приложения").font(.headline)
                        Spacer()
                        Button {
                            choiceMessage = nil; refreshChoices()
                        } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.plain).help("Обновить список").accessibilityLabel("Обновить список приложений")
                    }
                    if let choiceMessage {
                        Text(choiceMessage).font(.caption).foregroundStyle(.secondary)
                    }
                    if options.isEmpty {
                        Text("Нет новых приложений. Открой игру и обнови список.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(options) { app in
                                    Button {
                                        if rules.select(app) { choosing = false }
                                        else {
                                            choiceMessage = "Приложение уже закрыто. Список обновлён."
                                            refreshChoices()
                                        }
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(app.name).lineLimit(1)
                                            Text(app.id).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }.buttonStyle(.borderless)
                                }
                            }.padding(3)
                        }.frame(height: min(CGFloat(options.count) * 36 + 8, 200))
                    }
                }.padding(14).frame(width: 260)
            }
            Text("Правила сохраняются до выхода. CrossOver может показывать только лаунчер — тогда лучше скрывать вручную.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
