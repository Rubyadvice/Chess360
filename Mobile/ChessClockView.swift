import QuartzCore
import SwiftUI

// MARK: - Clock face

/// A tournament chess clock on the table: graphite wedge body, rocker lever, amber running
/// lights, a reflective LCD with seven-segment digits and five rubber keys.
struct ChessClockView: View {
    @ObservedObject var clock: ChessClock
    /// White's time sits on the left half (it follows the board's orientation).
    let whiteOnLeft: Bool
    let openSettings: () -> Void

    private var left: ClockSide { whiteOnLeft ? .white : .black }
    private var right: ClockSide { left.other }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            // Redraws while time runs, and while paused so the selected side can blink.
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !clock.isTicking && !clock.canAdjust)) { _ in
                face(width: width, now: CACurrentMediaTime())
            }
        }
        .aspectRatio(ClockMetrics.aspect, contentMode: .fit)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chess clock")
    }

    private func face(width: CGFloat, now: CFTimeInterval) -> some View {
        let m = ClockMetrics(width: width)
        let readings = (left: clock.reading(left, at: now), right: clock.reading(right, at: now))
        return VStack(spacing: 0) {
            lever(m)
            ZStack(alignment: .top) {
                ClockBody()
                    .background(alignment: .bottom) {
                        // Contact shadow on the table.
                        Ellipse()
                            .fill(.black.opacity(0.55))
                            .frame(width: width * 0.96, height: m.unit * 4)
                            .blur(radius: m.unit * 1.6)
                            .offset(y: m.unit * 1.2)
                            .allowsHitTesting(false)
                    }
                VStack(spacing: m.gap) {
                    HStack {
                        RunningLight(on: readings.left.running && !clock.paused, size: m.led)
                        Spacer()
                        Text("VIENNA CHESS · TOURNAMENT")
                            .font(.system(size: m.unit * 2.1, weight: .heavy, design: .rounded))
                            .tracking(m.unit * 0.5)
                            .foregroundStyle(.white.opacity(0.32))
                            .shadow(color: .black.opacity(0.8), radius: 0, x: 0, y: -0.5)
                        Spacer()
                        RunningLight(on: readings.right.running && !clock.paused, size: m.led)
                    }
                    .padding(.horizontal, m.unit * 6)
                    LCDPanel(left: readings.left, right: readings.right, leftSide: left, clock: clock, metrics: m)
                        .padding(.horizontal, m.unit * 5)
                    keys(m)
                }
                .padding(.top, m.unit * 3.5)
            }
            .frame(height: m.bodyHeight)
        }
    }

    // MARK: Lever

    private func lever(_ m: ClockMetrics) -> some View {
        // The running side's end is up: its player has yet to press.
        var angle: Double = 0
        if clock.flagged == nil, let running = clock.running {
            angle = running == left ? 3.2 : -3.2
        }
        return ZStack {
            // Pivot housing.
            RoundedRectangle(cornerRadius: m.unit * 1.4)
                .fill(LinearGradient(colors: [Color(white: 0.20), Color(white: 0.08)], startPoint: .top, endPoint: .bottom))
                .frame(width: m.unit * 16, height: m.unit * 5)
                .offset(y: m.unit * 2.2)
            RockerBar()
                .frame(width: m.width * 0.86, height: m.unit * 5.2)
                .rotationEffect(.degrees(angle))
                .animation(.spring(response: 0.18, dampingFraction: 0.55), value: angle)
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { clock.leverTapped(left) }
                    .accessibilityElement()
                    .accessibilityLabel("\(left.title)'s lever")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("clock-lever-left")
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { clock.leverTapped(right) }
                    .accessibilityElement()
                    .accessibilityLabel("\(right.title)'s lever")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("clock-lever-right")
            }
            .frame(width: m.width * 0.86, height: m.unit * 8)
        }
        .frame(height: m.leverHeight)
    }

    // MARK: Keys

    private func keys(_ m: ClockMetrics) -> some View {
        HStack(spacing: m.unit * 2.4) {
            key("minus", "Take a minute off the selected side", id: "clock-minus", m) { clock.adjust(by: -60) }
                .disabled(!clock.canAdjust)
            key("plus", "Add a minute to the selected side", id: "clock-plus", m) { clock.adjust(by: 60) }
                .disabled(!clock.canAdjust)
            key(clock.isTicking ? "pause.fill" : "play.fill", clock.isTicking ? "Pause the clock" : "Start the clock",
                id: "clock-play", m, wide: true) { clock.togglePause() }
            key("slider.horizontal.3", "Time controls", id: "clock-settings", m, action: openSettings)
            key("arrow.counterclockwise", "Reset the clock", id: "clock-reset", m) { clock.reset() }
        }
        .padding(.horizontal, m.unit * 7)
    }

    private func key(_ symbol: String, _ label: String, id: String, _ m: ClockMetrics, wide: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: m.unit * 2.6, weight: .black))
                .frame(maxWidth: .infinity)
                .frame(height: m.unit * 6.2)
        }
        .buttonStyle(ClockKeyStyle(corner: m.unit * 1.6))
        .frame(maxWidth: wide ? .infinity : m.unit * 11)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// Proportions of the clock, all derived from its width.
struct ClockMetrics {
    static let aspect: CGFloat = 1.0 / 0.56
    let width: CGFloat
    var unit: CGFloat { width / 100 }
    var leverHeight: CGFloat { unit * 9 }
    var bodyHeight: CGFloat { width / Self.aspect - leverHeight }
    var gap: CGFloat { unit * 2.2 }
    var led: CGFloat { unit * 2.2 }
    var digitHeight: CGFloat { unit * 10.5 }
}

// MARK: - LCD

private struct LCDPanel: View {
    let left: ClockReading
    let right: ClockReading
    let leftSide: ClockSide
    @ObservedObject var clock: ChessClock
    let metrics: ClockMetrics

    var body: some View {
        let m = metrics
        ZStack {
            // Bezel.
            RoundedRectangle(cornerRadius: m.unit * 2.2)
                .fill(LinearGradient(colors: [Color(white: 0.02), Color(white: 0.16)], startPoint: .top, endPoint: .bottom))
            // Liquid crystal.
            RoundedRectangle(cornerRadius: m.unit * 1.3)
                .fill(LinearGradient(colors: [Color(red: 0.72, green: 0.76, blue: 0.66), Color(red: 0.60, green: 0.65, blue: 0.55)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(
                    // Recessed under the glass.
                    RoundedRectangle(cornerRadius: m.unit * 1.3)
                        .stroke(.black.opacity(0.5), lineWidth: m.unit * 0.8)
                        .blur(radius: m.unit * 0.7)
                        .clipShape(RoundedRectangle(cornerRadius: m.unit * 1.3))
                )
                .padding(m.unit * 1.1)
            HStack(spacing: 0) {
                half(left, side: leftSide)
                Rectangle().fill(ClockLCD.ink.opacity(0.18)).frame(width: max(1, m.unit * 0.25)).padding(.vertical, m.unit * 3)
                half(right, side: leftSide.other)
            }
            .padding(.horizontal, m.unit * 2.4)
            .padding(.vertical, m.unit * 1.8)
            // Glass reflection.
            RoundedRectangle(cornerRadius: m.unit * 1.3)
                .fill(LinearGradient(stops: [.init(color: .white.opacity(0.22), location: 0),
                                             .init(color: .white.opacity(0.05), location: 0.45),
                                             .init(color: .clear, location: 0.46)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .padding(m.unit * 1.1)
                .allowsHitTesting(false)
        }
        .frame(height: m.unit * 22)
    }

    private func half(_ reading: ClockReading, side: ClockSide) -> some View {
        let m = metrics
        let selected = clock.canAdjust && clock.selected == side
        return VStack(spacing: m.unit * 0.6) {
            HStack(spacing: m.unit * 1) {
                Circle()
                    .fill(side == .white ? Color.white : Color.black)
                    .overlay(Circle().stroke(ClockLCD.ink.opacity(0.7), lineWidth: 0.6))
                    .frame(width: m.unit * 1.7, height: m.unit * 1.7)
                LCDText(text: "MOVE \(reading.moves)", size: m.unit * 1.9)
                Spacer(minLength: 0)
                if reading.flagged {
                    Image(systemName: "flag.fill")
                        .font(.system(size: m.unit * 2.2, weight: .bold))
                        .foregroundStyle(ClockLCD.ink)
                        .accessibilityLabel("Flag fell")
                } else if clock.paused && reading.running {
                    LCDText(text: "II", size: m.unit * 2.0)
                }
            }
            SegmentDisplay(text: ClockLCD.format(reading), height: m.digitHeight)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .opacity(selected && !Self.blinkOn ? 0.35 : 1)
            HStack(spacing: m.unit * 1) {
                LCDText(text: footer(reading), size: m.unit * 1.8)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "triangle.fill")
                        .font(.system(size: m.unit * 1.5))
                        .foregroundStyle(ClockLCD.ink.opacity(0.8))
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if clock.canAdjust { clock.selected = side } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ClockLCD.spoken(reading, side: side))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("clock-\(side == .white ? "white" : "black")")
    }

    private func footer(_ reading: ClockReading) -> String {
        if let delay = reading.delay, delay > 0 { return "DELAY \(Int(delay.rounded(.up)))" }
        if let periods = reading.periodsLeft {
            if let periodTime = reading.periodTime {
                return "BYO \(periods)×\(Int(periodTime.rounded(.up)))"
            }
            return "BYO \(periods) LEFT"
        }
        return clock.control.mode.label
    }

    /// Selected-side blink for the adjust keys (about 1.5 Hz).
    private static var blinkOn: Bool { Int(CACurrentMediaTime() * 3) % 2 == 0 }
}

/// LCD text and colour, shared by the panel face and the 3D clock on the table.
enum ClockLCD {
    static let ink = Color(red: 0.07, green: 0.09, blue: 0.07)

    /// h:mm:ss from an hour, m:ss down to 20 s, then seconds and tenths, as on a tournament clock.
    static func format(_ reading: ClockReading) -> String {
        let time = reading.periodTime ?? reading.time
        if time >= 20 || reading.periodTime != nil {
            let total = Int(time.rounded(.up))
            let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
            if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds) }
            return String(format: "%d:%02d", minutes, seconds)
        }
        let tenths = Int((time * 10).rounded(.down))
        return String(format: "%d.%d", tenths / 10, tenths % 10)
    }

    /// The line under the time: delay countdown, byo-yomi periods, or the mode.
    static func footer(_ reading: ClockReading, mode: ClockMode) -> String {
        if let delay = reading.delay, delay > 0 { return "DELAY \(Int(delay.rounded(.up)))" }
        if let periods = reading.periodsLeft {
            if let periodTime = reading.periodTime { return "BYO \(periods)×\(Int(periodTime.rounded(.up)))" }
            return "BYO \(periods) LEFT"
        }
        return mode.label
    }

    static func spoken(_ reading: ClockReading, side: ClockSide) -> String {
        let total = Int(reading.time.rounded(.up))
        var text = "\(side.title), \(total / 60) minutes \(total % 60) seconds, move \(reading.moves)"
        if reading.running { text += ", running" }
        if reading.flagged { text += ", flag fell" }
        return text
    }
}

/// Small LCD legend text.
private struct LCDText: View {
    let text: String
    let size: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .bold, design: .monospaced))
            .foregroundStyle(ClockLCD.ink.opacity(0.85))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

// MARK: - Seven-segment digits

/// Seven-segment LCD digits with the faint unlit segments a real display shows.
struct SegmentDisplay: View {
    let text: String
    let height: CGFloat

    /// Character cell widths, in digit heights.
    private static func cell(_ character: Character) -> CGFloat {
        switch character {
        case ":": 0.26
        case ".": 0.2
        default: 0.62
        }
    }

    var body: some View {
        let characters = Array(text)
        let width = characters.reduce(0) { $0 + Self.cell($1) } * height
        Canvas { context, size in
            var x = size.width - width
            for character in characters {
                draw(character, at: x, in: &context)
                x += Self.cell(character) * height
            }
        }
        .frame(width: max(width, Self.cell("8") * height * 4.6), height: height * 1.04)
        .accessibilityHidden(true)
    }

    private static let digits: [Character: Set<Character>] = [
        "0": ["a", "b", "c", "d", "e", "f"], "1": ["b", "c"], "2": ["a", "b", "g", "e", "d"],
        "3": ["a", "b", "g", "c", "d"], "4": ["f", "g", "b", "c"], "5": ["a", "f", "g", "c", "d"],
        "6": ["a", "f", "g", "e", "d", "c"], "7": ["a", "b", "c"], "8": ["a", "b", "c", "d", "e", "f", "g"],
        "9": ["a", "b", "c", "d", "f", "g"],
    ]

    private func draw(_ character: Character, at x: CGFloat, in context: inout GraphicsContext) {
        let h = height
        let slant: CGFloat = 0.07
        func point(_ px: CGFloat, _ py: CGFloat) -> CGPoint {
            CGPoint(x: x + (px + (1 - py) * slant) * h, y: py * h + h * 0.02)
        }
        let lit = GraphicsContext.Shading.color(ClockLCD.ink)
        let ghost = GraphicsContext.Shading.color(ClockLCD.ink.opacity(0.07))
        switch character {
        case ":":
            for y in [0.32, 0.70] as [CGFloat] {
                let dot = Path(ellipseIn: CGRect(origin: point(0.08, y), size: CGSize(width: h * 0.1, height: h * 0.1)))
                context.fill(dot, with: lit)
            }
        case ".":
            let dot = Path(ellipseIn: CGRect(origin: point(0.04, 0.88), size: CGSize(width: h * 0.1, height: h * 0.1)))
            context.fill(dot, with: lit)
        default:
            let on = Self.digits[character] ?? []
            for (name, path) in segments(point) {
                context.fill(path, with: on.contains(name) ? lit : ghost)
            }
        }
    }

    /// The seven hexagonal segments of one digit cell (0.5 wide, 1 tall, before slant).
    private func segments(_ point: (CGFloat, CGFloat) -> CGPoint) -> [(Character, Path)] {
        let w: CGFloat = 0.5, t: CGFloat = 0.11, g: CGFloat = 0.014
        func horizontal(_ y: CGFloat) -> Path {
            let x0 = t / 2 + g, x1 = w - t / 2 - g
            return Path { p in
                p.move(to: point(x0, y))
                p.addLine(to: point(x0 + t / 2, y - t / 2))
                p.addLine(to: point(x1 - t / 2, y - t / 2))
                p.addLine(to: point(x1, y))
                p.addLine(to: point(x1 - t / 2, y + t / 2))
                p.addLine(to: point(x0 + t / 2, y + t / 2))
                p.closeSubpath()
            }
        }
        func vertical(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat) -> Path {
            Path { p in
                p.move(to: point(x, y0))
                p.addLine(to: point(x + t / 2, y0 + t / 2))
                p.addLine(to: point(x + t / 2, y1 - t / 2))
                p.addLine(to: point(x, y1))
                p.addLine(to: point(x - t / 2, y1 - t / 2))
                p.addLine(to: point(x - t / 2, y0 + t / 2))
                p.closeSubpath()
            }
        }
        let top = t / 2 + g, middle: CGFloat = 0.5, bottom = 1 - t / 2 - g
        return [
            ("a", horizontal(t / 2)),
            ("g", horizontal(middle)),
            ("d", horizontal(1 - t / 2)),
            ("f", vertical(t / 2, top, middle - g)),
            ("b", vertical(w - t / 2, top, middle - g)),
            ("e", vertical(t / 2, middle + g, bottom)),
            ("c", vertical(w - t / 2, middle + g, bottom)),
        ]
    }
}

// MARK: - Body parts

/// Matte graphite wedge: the front face narrows slightly toward the top.
private struct ClockBody: View {
    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let shape = WedgeShape(inset: size.width * 0.025, corner: size.width * 0.045)
            ZStack {
                shape.fill(LinearGradient(colors: [Color(white: 0.19), Color(white: 0.11), Color(white: 0.06)],
                                          startPoint: .top, endPoint: .bottom))
                // Soft lamp sheen across the upper face.
                shape.fill(RadialGradient(colors: [.white.opacity(0.10), .clear], center: UnitPoint(x: 0.35, y: 0.05),
                                          startRadius: 0, endRadius: size.width * 0.7))
                // Bevelled edges: lit top, shadowed foot.
                shape.stroke(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.04), .black.opacity(0.7)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: max(1, size.width * 0.006))
            }
            .shadow(color: .black.opacity(0.5), radius: size.width * 0.02, x: 0, y: size.width * 0.012)
        }
    }
}

private struct WedgeShape: Shape {
    let inset: CGFloat
    let corner: CGFloat

    func path(in rect: CGRect) -> Path {
        let topLeft = CGPoint(x: rect.minX + inset, y: rect.minY)
        let topRight = CGPoint(x: rect.maxX - inset, y: rect.minY)
        let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)
        var path = Path()
        path.move(to: CGPoint(x: topLeft.x + corner, y: topLeft.y))
        path.addArc(tangent1End: topRight, tangent2End: bottomRight, radius: corner)
        path.addArc(tangent1End: bottomRight, tangent2End: bottomLeft, radius: corner * 0.6)
        path.addArc(tangent1End: bottomLeft, tangent2End: topLeft, radius: corner * 0.6)
        path.addArc(tangent1End: topLeft, tangent2End: topRight, radius: corner)
        path.closeSubpath()
        return path
    }
}

/// The rocker bar: satin plastic with a lit top edge.
private struct RockerBar: View {
    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            ZStack {
                Capsule().fill(LinearGradient(colors: [Color(white: 0.34), Color(white: 0.17), Color(white: 0.09)],
                                              startPoint: .top, endPoint: .bottom))
                Capsule().stroke(LinearGradient(colors: [.white.opacity(0.35), .clear, .black.opacity(0.6)],
                                                startPoint: .top, endPoint: .bottom), lineWidth: max(1, height * 0.08))
                // Grip ridges at each end.
                HStack {
                    ridges(height)
                    Spacer()
                    ridges(height)
                }
                .padding(.horizontal, height * 0.9)
            }
            .shadow(color: .black.opacity(0.55), radius: height * 0.25, x: 0, y: height * 0.25)
        }
    }

    private func ridges(_ height: CGFloat) -> some View {
        HStack(spacing: height * 0.22) {
            ForEach(0..<4, id: \.self) { _ in
                Capsule().fill(.black.opacity(0.35)).frame(width: max(1, height * 0.1), height: height * 0.55)
            }
        }
    }
}

/// Amber indicator beside each display: lit while that side's time runs.
private struct RunningLight: View {
    let on: Bool
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(on ? RadialGradient(colors: [Color(red: 1, green: 0.85, blue: 0.45), Color(red: 1, green: 0.5, blue: 0.08)],
                                      center: .center, startRadius: 0, endRadius: size * 0.6)
                     : RadialGradient(colors: [Color(white: 0.25), Color(white: 0.08)],
                                      center: .center, startRadius: 0, endRadius: size * 0.6))
            .frame(width: size, height: size)
            .shadow(color: on ? .orange.opacity(0.9) : .clear, radius: size * 0.9)
            .overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 0.5))
            .animation(.easeOut(duration: 0.12), value: on)
            .accessibilityHidden(true)
    }
}

/// Soft-touch rubber key.
private struct ClockKeyStyle: ButtonStyle {
    let corner: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white.opacity(isEnabled ? 0.82 : 0.3))
            .background(
                RoundedRectangle(cornerRadius: corner)
                    .fill(LinearGradient(colors: configuration.isPressed
                                         ? [Color(white: 0.07), Color(white: 0.13)]
                                         : [Color(white: 0.24), Color(white: 0.10)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: corner)
                        .stroke(LinearGradient(colors: [.white.opacity(0.22), .black.opacity(0.6)],
                                               startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
                    .shadow(color: .black.opacity(configuration.isPressed ? 0.2 : 0.6),
                            radius: configuration.isPressed ? 0.5 : 2, x: 0, y: configuration.isPressed ? 0.5 : 2)
            )
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: - Settings

/// Time-control presets and a custom builder, like a clock's set-up menu.
struct ChessClockSettingsSheet: View {
    @ObservedObject var clock: ChessClock
    @Environment(\.dismiss) private var dismiss

    private enum CustomMode: String, CaseIterable, Identifiable {
        case suddenDeath = "Sudden death", fischer = "Fischer increment", bronstein = "Bronstein delay"
        case simpleDelay = "Simple (US) delay", hourglass = "Hourglass", byoyomi = "Byo-yomi"
        var id: String { rawValue }
    }

    @State private var mode = CustomMode.fischer
    @State private var minutes = 15
    @State private var seconds = 10
    @State private var periods = 5
    @State private var secondStage = false
    @State private var stageMoves = 40
    @State private var stageMinutes = 30

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Show clock on the table", isOn: $clock.enabled)
                    Toggle("Clock sounds", isOn: $clock.soundOn)
                } footer: {
                    Text("The clock is pressed for you when a move is made. Tap a lever or ▶ to start it; while paused, tap a side and use − / + to adjust its time.")
                }

                Section("Presets") {
                    ForEach(TimeControl.presets) { preset in
                        Button {
                            clock.apply(preset)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name).foregroundStyle(.primary)
                                    Text(preset.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if preset == clock.control {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                        .accessibilityIdentifier("clock-preset-\(preset.name)")
                    }
                }

                Section("Custom") {
                    Picker("Mode", selection: $mode) {
                        ForEach(CustomMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Stepper("Main time: \(minutes) min", value: $minutes, in: 0...240)
                    switch mode {
                    case .fischer: Stepper("Increment: \(seconds) s", value: $seconds, in: 1...120)
                    case .bronstein, .simpleDelay: Stepper("Delay: \(seconds) s", value: $seconds, in: 1...120)
                    case .byoyomi:
                        Stepper("Periods: \(periods)", value: $periods, in: 1...10)
                        Stepper("Period length: \(seconds) s", value: $seconds, in: 5...120)
                    case .suddenDeath, .hourglass: EmptyView()
                    }
                    if mode != .hourglass && mode != .byoyomi {
                        Toggle("Second stage", isOn: $secondStage)
                        if secondStage {
                            Stepper("After \(stageMoves) moves", value: $stageMoves, in: 10...80, step: 5)
                            Stepper("Add \(stageMinutes) min", value: $stageMinutes, in: 5...120, step: 5)
                        }
                    }
                    Button("Use Custom Time Control") {
                        clock.apply(customControl)
                        dismiss()
                    }
                    .disabled(minutes == 0 && mode != .byoyomi)
                    .accessibilityIdentifier("clock-custom-apply")
                }
            }
            .navigationTitle("Chess Clock")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Text("Changing the time control resets the clock.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 6)
            }
        }
    }

    private var customControl: TimeControl {
        let main = TimeInterval(minutes * 60)
        var stages = [ClockStage(time: main)]
        if secondStage && mode != .hourglass && mode != .byoyomi {
            stages = [ClockStage(time: main, moves: stageMoves), ClockStage(time: TimeInterval(stageMinutes * 60))]
        }
        let clockMode: ClockMode
        switch mode {
        case .suddenDeath: clockMode = .suddenDeath
        case .fischer: clockMode = .fischer(increment: TimeInterval(seconds))
        case .bronstein: clockMode = .bronstein(delay: TimeInterval(seconds))
        case .simpleDelay: clockMode = .simpleDelay(delay: TimeInterval(seconds))
        case .hourglass: clockMode = .hourglass
        case .byoyomi: clockMode = .byoyomi(periods: periods, period: TimeInterval(seconds))
        }
        let control = TimeControl(name: "Custom", stages: stages, mode: clockMode)
        return TimeControl(name: "Custom · " + control.summary, stages: stages, mode: clockMode)
    }
}
