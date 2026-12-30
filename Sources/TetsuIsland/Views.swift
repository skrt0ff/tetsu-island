// SPDX-License-Identifier: MIT
// Flush outline adapted from ILoveNotch/NotchShape, © 2026 Niyam Vora.
import SwiftUI
import AppKit

struct IslandOutline: Shape, Equatable {
    var flared: Bool; var radius: CGFloat
    func path(in r: CGRect) -> Path {
        guard flared else { return Path(roundedRect: r, cornerRadius: min(radius, r.height/2), style: .continuous) }
        let a = min(6, r.height/3), b = max(0, min(radius, r.width/2-a, r.height-a))
        var p = Path()
        p.move(to: .init(x:r.minX,y:r.minY))
        p.addQuadCurve(to:.init(x:r.minX+a,y:r.minY+a),control:.init(x:r.minX+a,y:r.minY))
        p.addLine(to:.init(x:r.minX+a,y:r.maxY-b))
        p.addQuadCurve(to:.init(x:r.minX+a+b,y:r.maxY),control:.init(x:r.minX+a,y:r.maxY))
        p.addLine(to:.init(x:r.maxX-a-b,y:r.maxY))
        p.addQuadCurve(to:.init(x:r.maxX-a,y:r.maxY-b),control:.init(x:r.maxX-a,y:r.maxY))
        p.addLine(to:.init(x:r.maxX-a,y:r.minY+a))
        p.addQuadCurve(to:.init(x:r.maxX,y:r.minY),control:.init(x:r.maxX-a,y:r.minY)); p.closeSubpath()
        return p
    }
}

private let pearl = Color(red:0.98,green:0.86,blue:0.78)

struct IslandSurface: View {
    @ObservedObject var state: SurfaceState
    @ObservedObject var timer: IslandTimer
    @ObservedObject var power: PowerMonitor
    let system: SystemMonitor
    let shelf: ShelfModel
    @ObservedObject var media: MediaModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            switch state.mode {
            case .dormant:
                Button(action: state.open) {
                    // At rest every black pixel is inside the real housing.
                    // The native local sensor remains technically clickable,
                    // but there is no visible lower button until hover arms.
                    GeometryReader { available in
                        ZStack(alignment:.top) {
                            Color.clear
                            IslandOutline(flared:true,radius:9).fill(.black)
                                .frame(height:min(available.size.height,max(1,state.cameraHeight+(state.restingHovered ? 3 : -1))))
                                .animation(reduceMotion ? nil : .easeInOut(duration:0.11),value:state.restingHovered)
                        }.frame(width:available.size.width,height:available.size.height,alignment:.top)
                    }
                }
                .buttonStyle(.plain).accessibilityLabel("Открыть островок")
                .help("Наведи указатель или нажми у чёлки")
            case .compact: compact
            case .expanded: expanded
            }
        }
        .preferredColorScheme(.dark)
    }

    private var compact: some View {
        let flash = state.flash
        let timerVisible = timer.hasStarted && timer.remainingSeconds > 0
        let label = flash?.title ?? (timerVisible ? timer.display : media.nowPlaying?.title ?? "")
        let symbol = flash?.symbol ?? (timerVisible ? (timer.isRunning ? "timer" : "pause.fill") : "music.note")
        let shape = IslandOutline(flared:state.cameraWidth > 0, radius:12)
        return Button(action: state.open) {
            HStack(spacing: 0) {
                Image(systemName:symbol).font(.system(size:12, weight:.semibold)).foregroundStyle(pearl)
                    .frame(maxWidth:.infinity)
                if state.cameraWidth > 0 { Color.clear.frame(width:state.cameraWidth) }
                Text(label).font(.system(size:12,weight:.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.77).foregroundStyle(.white)
                    .frame(maxWidth:.infinity)
            }
            .padding(.horizontal,9)
            .frame(maxWidth:.infinity)
            .frame(height:state.cameraHeight > 0 ? state.cameraHeight : 29)
            .background(shape.fill(.black))
            .contentShape(shape)
            .frame(maxHeight:.infinity,alignment:.top)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label). Открыть островок")
    }
    private var expanded: some View {
        let physical = state.cameraWidth > 0
        let progress = min(1, max(0, state.transitionProgress))
        let shape = IslandOutline(flared: physical, radius: 11 + 16 * progress)
        let ink = min(1, max(0, (progress - 0.62) / 0.38))
        // The entire window grows from the camera, not a card hanging from a neck.
        // Lock the text layout to the destination while AppKit animates the window.
        return GeometryReader { available in
            let visibleHeight = max(1,available.size.height-state.transitionTrim)
            ZStack(alignment: .top) {
                material(shape)
                shape.fill(Color.black.opacity(1 - progress)).allowsHitTesting(false)
                expandedContent
                    .frame(width: state.expandedContentSize.width, height: state.expandedContentSize.height,
                           alignment: .top)
                    .opacity(ink)
                    .allowsHitTesting(progress >= 0.96)
                    .accessibilityHidden(progress < 0.96)
            }
            .frame(width:available.size.width,height:visibleHeight,alignment:.top)
            .clipShape(shape)
            .frame(width:available.size.width,height:available.size.height,alignment:.top)
        }
    }

    @ViewBuilder private func material(_ shape: IslandOutline) -> some View {
        if reduceTransparency {
            shape.fill(Color(white: 0.105))
        } else if state.useNativeGlass, #available(macOS 26, *) {
            // Explicit opt-in; exactly the native material from the accepted
            // earlier appearance, without layering a second AppKit blur.
            shape.fill(.black.opacity(0.42))
                .glassEffect(.clear.tint(.black.opacity(0.20)), in: shape)
                .allowsHitTesting(false)
        } else {
            // The passive panel must never take focus just to obtain glass.
            // Use one real AppKit behind-window material, which remains active
            // while another app has focus. A second SwiftUI Liquid Glass layer
            // can obscure that material with opaque gray on a non-key window.
            ZStack {
                IslandBackdrop(outline: shape)
                shape.fill(.black.opacity(0.10))
                shape.stroke(
                    LinearGradient(stops: [
                        .init(color: .white.opacity(0.32), location: 0),
                        .init(color: .white.opacity(0.13), location: 0.32),
                        .init(color: .white.opacity(0.06), location: 0.65),
                        .init(color: .white.opacity(0.18), location: 1)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.85
                )
            }
            .clipShape(shape)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var expandedContent: some View {
        VStack(spacing: 0) {
            // The camera is hardware. Only content needs clearance: the surface
            // itself starts at the top pixel all the way across its full width.
            Color.clear.frame(height: state.cameraHeight > 0 ? state.cameraHeight + 4 : 12)
                .accessibilityHidden(true).allowsHitTesting(false)
            HStack(spacing: 8) {
                HStack(spacing: 1) {
                    ForEach(IslandTab.allCases) { tab in
                        let selected = state.tab == tab
                        Button { state.tab = tab } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tab.symbol).imageScale(.small)
                                Text(tab.rawValue).fixedSize()
                            }
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(.white.opacity(selected ? 0.97 : 0.73))
                            .padding(.horizontal, 8).frame(height: 27)
                            .background { if selected { Capsule().fill(.white.opacity(0.13)) } }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tab.rawValue)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(tab.rawValue)
                    }
                }
                .padding(2)
                .background(Capsule().fill(.black.opacity(0.16)))
                Spacer(minLength: 0)
                Button(action: state.close) {
                    Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold))
                        .frame(width: 29, height: 29)
                        .background(Circle().fill(.white.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).help("Свернуть (Esc)").accessibilityLabel("Свернуть")
            }
            .padding(.horizontal, 21)
            hairline.padding(.horizontal, 23).padding(.top, 9).padding(.bottom, 10)
            Group {
                switch state.tab {
                case .timer: FocusTimerPane(timer: timer)
                case .music: MediaPane(model: media)
                case .shelf: ShelfPane(model: shelf)
                case .system: SystemPane(monitor: system)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 23).padding(.bottom, 6)
            hairline.padding(.horizontal, 23)
            HStack(spacing: 5) {
                if let p = power.snapshot {
                    Image(systemName: p.onAC ? "bolt" : "battery.75percent")
                        .accessibilityHidden(true)
                    Text(p.charged ? "Заряжено · \(p.percent)%" : (p.onAC ? "От сети · \(p.percent)%" : "Аккумулятор · \(p.percent)%"))
                        .monospacedDigit()
                }
                Spacer()
                Button(action: state.rules) { Label("Скрытие в играх", systemImage: "gamecontroller") }
                    .buttonStyle(.plain).help("Настроить скрытие островка")
            }
            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.70))
            .padding(.horizontal, 24).frame(height: 32)
        }
        .foregroundStyle(.white)
    }
    private var hairline: some View {
        Rectangle().fill(.white.opacity(0.14)).frame(height: 0.5).accessibilityHidden(true)
    }
}

// Adapted from ILoveNotch/NotchView (MIT, © 2026 Niyam Vora).
private struct IslandBackdrop: NSViewRepresentable {
    let outline: IslandOutline

    func makeNSView(context: Context) -> IslandVisualEffectView {
        let view = IslandVisualEffectView(frame: .zero)
        view.outline = outline
        return view
    }

    func updateNSView(_ view: IslandVisualEffectView, context: Context) {
        view.outline = outline
    }
}

// This is an actual WindowServer backdrop, not a wallpaper image or
// screen capture. The native mask constrains the blur itself to our notch
// silhouette, even when the hosting view is resized or has a transparent corner.
@MainActor final class IslandVisualEffectView: NSVisualEffectView {
    var outline = IslandOutline(flared: true, radius: 27) {
        didSet { if outline != oldValue { updateMask() } }
    }
    private var maskedSize: CGSize = .zero
    private var maskedOutline: IslandOutline?

    override init(frame: NSRect) {
        super.init(frame: frame)
        configureMaterial()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureMaterial()
    }

    private func configureMaterial() {
        blendingMode = .behindWindow
        material = .hudWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        updateMask()
    }

    override func layout() {
        super.layout()
        updateMask()
    }

    private func updateMask() {
        let size = bounds.size
        guard size != maskedSize || outline != maskedOutline else { return }
        guard size.width > 0 && size.height > 0 else { return }
        maskedSize = size
        maskedOutline = outline
        let currentOutline = outline
        maskImage = NSImage(size: size, flipped: true) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            cg.setFillColor(NSColor.white.cgColor)
            cg.addPath(currentOutline.path(in: rect).cgPath)
            cg.fillPath()
            return true
        }
    }

    // Keep native controls and the existing alpha hit regions authoritative.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct FocusTimerPane: View {
    @ObservedObject var timer: IslandTimer
    @State private var editing = false
    @State private var minutes = ""
    @State private var seconds = ""
    @FocusState private var focus: Bool
    private var validated: Int? {
        let m = minutes.trimmingCharacters(in:.whitespaces), s = seconds.trimmingCharacters(in:.whitespaces)
        guard m.count <= 2, s.count <= 2,
              m.allSatisfy({ $0.isNumber }), s.allSatisfy({ $0.isNumber }),
              let mm = Int(m.isEmpty ? "0" : m), let ss = Int(s.isEmpty ? "0" : s),
              (0...99).contains(mm), (0...59).contains(ss), mm * 60 + ss > 0 else { return nil }
        return mm*60+ss
    }
    private var status: String {
        if timer.isRunning { return "В фокусе" }
        if timer.hasStarted && timer.remainingSeconds > 0 { return "На паузе" }
        return timer.remainingSeconds == 0 ? "Время вышло" : "Готов к старту"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(editing ? "Своя длительность" : "Время на фокус")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Text(editing ? "Минуты : секунды" : status)
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.70))
            }
            if editing {
                HStack(spacing: 6) {
                    TextField("мм", text: $minutes).frame(width: 45).focused($focus)
                        .accessibilityLabel("Минуты")
                    Text(":").foregroundStyle(.secondary)
                    TextField("сс", text: $seconds).frame(width: 45)
                        .accessibilityLabel("Секунды")
                    Spacer()
                    Button("Отмена") { editing = false }
                    Button("Готово", action: commit).disabled(validated == nil)
                }
                .textFieldStyle(.roundedBorder).onSubmit(commit)
                .frame(height: 48)
                if validated == nil {
                    Text("От 00:01 до 99:59, секунды от 0 до 59.")
                        .font(.caption2).foregroundStyle(pearl)
                }
            } else {
                HStack(spacing: 9) {
                    Text(timer.display)
                        .font(.system(size: 58, weight: .light)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.76)
                        .accessibilityLabel("Осталось \(timer.display)")
                    Spacer(minLength: 4)
                    Button { timer.reset() } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(.white.opacity(0.07)))
                            .overlay(Circle().strokeBorder(.white.opacity(0.13), lineWidth: 0.65))
                    }
                    .buttonStyle(.plain).accessibilityLabel("Сбросить таймер").help("Сбросить таймер")
                    Button { timer.toggle() } label: {
                        Image(systemName: timer.isRunning ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .medium))
                            .offset(x:timer.isRunning ? 0 : 1)
                            .foregroundStyle(Color(white: 0.16))
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(pearl))
                    }
                    .buttonStyle(.plain).accessibilityLabel(timer.isRunning ? "Пауза" : "Запустить таймер")
                    .help(timer.isRunning ? "Пауза" : "Запустить")
                }
                .frame(height: 64)
            }
            HStack(spacing: 6) {
                ForEach([1, 5, 25], id: \.self) { m in
                    chip("\(m) мин", timer.chosenSeconds == m * 60 && !editing) {
                        timer.select(m * 60); editing = false
                    }
                }
                chip("Своё", editing || ![60, 300, 1500].contains(timer.chosenSeconds)) {
                    editing.toggle()
                    if editing {
                        minutes = String(timer.chosenSeconds / 60)
                        seconds = String(format: "%02d", timer.chosenSeconds % 60)
                        focus = true
                    }
                }
            }
            .disabled(timer.isRunning)
        }
    }

    private func chip(_ title: String, _ selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 11).frame(height: 24)
                .foregroundStyle(selected ? pearl : .white.opacity(0.86))
                .background(Capsule().fill(selected ? pearl.opacity(0.12) : .white.opacity(0.035)))
                .overlay(Capsule().strokeBorder(selected ? pearl.opacity(0.40) : .white.opacity(0.19), lineWidth: 0.65))
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func commit() { guard let sec = validated else { return }; timer.select(sec); editing = false }
}
