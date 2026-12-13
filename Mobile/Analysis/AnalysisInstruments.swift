import SwiftUI

// MARK: - Eval meter

/// Spring-mass needle: integrates toward its target every display frame.
final class NeedlePhysics {
    struct Tuning {
        /// Needle swing either side of centre, radians.
        static let maxAngle = 0.82
        /// Pawns at which the needle is ~76 % of the way to its stop (tanh scale).
        static let scalePawns = 3.5
        static let stiffness = 95.0
        /// Under-damped: a small overshoot, like a moving-coil movement.
        static let dampingRatio = 0.42
        /// Tremor amplitude (radians) at full sharpness.
        static let tremor = 0.018
        /// Centipawn depth-to-depth swing treated as fully sharp.
        static let sharpVolatility = 120.0
        /// Below this sharpness (0…1) the needle holds still and stops redrawing.
        static let tremorOnset = 0.35
        /// A change of this many pawns knocks the needle audibly.
        static let tickSwing = 1.5
        /// Seconds the dial animates after a new target: the spring (ζ 0.42, ωn ≈ 9.7)
        /// settles full-scale to < 0.0005 rad in about 2 s.
        static let settleTime = 2.5
        /// Frame-rate ceiling for the tremor; SwiftUI re-rasterises the dial each frame.
        static let tremorRate = 30.0
    }

    private(set) var angle = 0.0
    private var velocity = 0.0
    private var lastTime: TimeInterval?

    static func target(pawns: Double) -> Double {
        Tuning.maxAngle * tanh(pawns / Tuning.scalePawns)
    }

    func isSettled(at target: Double) -> Bool {
        abs(angle - target) < 0.0005 && abs(velocity) < 0.001
    }

    /// Advances to `time` and returns the drawn angle, tremor included.
    func step(to target: Double, sharpness: Double, time: TimeInterval) -> Double {
        let elapsed = min(max(time - (lastTime ?? time), 0), 1 / 20)
        lastTime = time
        let damping = 2 * Tuning.dampingRatio * Tuning.stiffness.squareRoot()
        var remaining = elapsed
        while remaining > 0 {
            let h = min(remaining, 1 / 480)
            velocity += (Tuning.stiffness * (target - angle) - damping * velocity) * h
            angle += velocity * h
            remaining -= h
        }
        // End stops: the needle bounces softly off the pins.
        let stop = Tuning.maxAngle * 1.06
        if abs(angle) > stop {
            angle = angle > 0 ? stop : -stop
            velocity *= -0.3
        }
        let tremor = Tuning.tremor * min(max((sharpness - Tuning.tremorOnset) / (1 - Tuning.tremorOnset), 0), 1)
        return angle + tremor * (0.6 * sin(time * 37) + 0.4 * sin(time * 61 + 1.3))
    }
}

/// Inlaid brass-and-ivory VU meter driven by the engine evaluation, with a spoiler shutter.
struct AnalogEvalMeterView: View {
    let evaluation: Evaluation?
    /// When true the brass shutter covers the dial until the user holds it open.
    let shuttered: Bool
    @State private var needle = NeedlePhysics()
    @State private var peeking = false
    /// True while the spring is still moving. `TimelineView` only re-reads `paused` when the
    /// body re-renders, so settling must come from SwiftUI state, not from inside the Canvas.
    @State private var settling = true

    private var pawns: Double { evaluation?.pawns ?? 0 }
    private var sharpness: Double {
        Double(evaluation?.volatility ?? 0) / NeedlePhysics.Tuning.sharpVolatility
    }

    var body: some View {
        let open = !shuttered || peeking
        let target = NeedlePhysics.target(pawns: pawns)
        VStack(spacing: 6) {
            ZStack {
                BrassSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.black.opacity(0.4), lineWidth: 0.8) }
                face(target: target)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        // Recessed: dark inner lip and a sliver of lamp on the lower edge.
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [.black.opacity(0.65), .white.opacity(0.25)],
                                                         startPoint: .top, endPoint: .bottom), lineWidth: 2.5)
                    }
                    .overlay { shutter(open: open).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)) }
                    .padding(9)
            }
            .aspectRatio(1.75, contentMode: .fit)
            .compositingGroup()
            .shadow(color: .black.opacity(0.55), radius: 4, x: 0, y: 3)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.0, maximumDistance: 40, perform: {}, onPressingChanged: { pressing in
                guard shuttered, pressing != peeking else { return }
                peeking = pressing
                AnalysisFoley.shared.toggle(pan: -0.4)
            })

            Text(open ? readout : "HOLD TO PEEK")
                .font(.system(size: 11, weight: .bold, design: .serif))
                .tracking(1.2)
                .monospacedDigit()
                .engraved()
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .background { BrassSurface(shape: Capsule()) }
                .overlay { Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 0.6) }
                .accessibilityIdentifier("analysis-eval-readout")
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: open)
        .onChange(of: pawns) { old, new in
            if open, abs(new - old) > NeedlePhysics.Tuning.tickSwing {
                AnalysisFoley.shared.needleTick(pan: -0.4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Evaluation")
        .accessibilityValue(open ? spokenReadout : "Hidden")
        .accessibilityIdentifier("analysis-eval-meter")
    }

    private var readout: String {
        guard let evaluation else { return "ANALYSING…" }
        return "\(evaluation.label)  ·  DEPTH \(evaluation.depth)"
    }

    private var spokenReadout: String {
        guard let evaluation else { return "Analysing" }
        if evaluation.mate != 0 { return evaluation.mate > 0 ? "White mates in \(evaluation.mate)" : "Black mates in \(-evaluation.mate)" }
        return String(format: "%@ %.1f pawns", evaluation.score >= 0 ? "White" : "Black", abs(Double(evaluation.score) / 100))
    }

    private func face(target: Double) -> some View {
        let needle = needle
        let sharpness = sharpness
        let trembling = sharpness >= NeedlePhysics.Tuning.tremorOnset
        return TimelineView(.animation(minimumInterval: settling ? nil : 1 / NeedlePhysics.Tuning.tremorRate,
                                       paused: !settling && !trembling)) { context in
            Canvas { canvas, size in
                let angle = needle.step(to: target, sharpness: sharpness, time: context.date.timeIntervalSinceReferenceDate)
                Self.drawFace(in: &canvas, size: size)
                Self.drawNeedle(in: &canvas, size: size, angle: angle)
            }
        }
        .task(id: target) {
            settling = true
            try? await Task.sleep(for: .seconds(NeedlePhysics.Tuning.settleTime))
            if !Task.isCancelled { settling = false }
        }
        .background {
            // Aged ivory.
            RadialGradient(colors: [Color(red: 0.97, green: 0.93, blue: 0.82), Color(red: 0.86, green: 0.79, blue: 0.62)],
                           center: .init(x: 0.5, y: 0.85), startRadius: 4, endRadius: 220)
        }
        .overlay {
            // Domed glass catching the lamp.
            LinearGradient(stops: [.init(color: .white.opacity(0.22), location: 0), .init(color: .clear, location: 0.45),
                                   .init(color: .clear, location: 0.8), .init(color: .white.opacity(0.08), location: 1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .allowsHitTesting(false)
        }
    }

    private static func pivot(_ size: CGSize) -> CGPoint { CGPoint(x: size.width / 2, y: size.height * 1.08) }
    private static func radius(_ size: CGSize) -> CGFloat { min(size.height * 0.88, size.width * 0.58) }

    private static func point(_ angle: Double, radius: CGFloat, size: CGSize) -> CGPoint {
        let pivot = pivot(size)
        return CGPoint(x: pivot.x + radius * CGFloat(sin(angle)), y: pivot.y - radius * CGFloat(cos(angle)))
    }

    private static func drawFace(in canvas: inout GraphicsContext, size: CGSize) {
        let ink = Color(red: 0.18, green: 0.12, blue: 0.07)
        let r = radius(size)
        let maxAngle = NeedlePhysics.Tuning.maxAngle
        // Scale arc, with red mate zones at both ends.
        var arc = Path()
        arc.addArc(center: pivot(size), radius: r * 0.78, startAngle: .radians(-.pi / 2 - maxAngle),
                   endAngle: .radians(-.pi / 2 + maxAngle), clockwise: false)
        canvas.stroke(arc, with: .color(ink.opacity(0.8)), lineWidth: 1.2)
        for side in [-1.0, 1.0] {
            var zone = Path()
            let start = NeedlePhysics.target(pawns: 5 * side)
            zone.addArc(center: pivot(size), radius: r * 0.80, startAngle: .radians(-.pi / 2 + start),
                        endAngle: .radians(-.pi / 2 + maxAngle * side), clockwise: side < 0)
            canvas.stroke(zone, with: .color(Color(red: 0.65, green: 0.08, blue: 0.06).opacity(0.85)), lineWidth: 3.5)
        }
        for pawns in [-8.0, -5, -3, -2, -1, -0.5, 0, 0.5, 1, 2, 3, 5, 8] {
            let angle = NeedlePhysics.target(pawns: pawns)
            let major = [0.0, 1, 3, 5].contains(abs(pawns))
            var tick = Path()
            tick.move(to: point(angle, radius: r * 0.78, size: size))
            tick.addLine(to: point(angle, radius: r * (major ? 0.90 : 0.85), size: size))
            canvas.stroke(tick, with: .color(ink), lineWidth: major ? 1.4 : 0.8)
            if major {
                let label = Text(pawns == 0 ? "0" : String(format: "%.0f", abs(pawns)))
                    .font(.system(size: max(9, size.height * 0.09), weight: .semibold, design: .serif))
                    .foregroundStyle(ink)
                canvas.draw(label, at: point(angle, radius: r * 0.99, size: size))
            }
        }
        let caption = Font.system(size: max(7, size.height * 0.065), weight: .bold, design: .serif)
        canvas.draw(Text("BLACK").font(caption).tracking(1.5).foregroundStyle(ink.opacity(0.7)),
                    at: CGPoint(x: size.width * 0.17, y: size.height * 0.80))
        canvas.draw(Text("WHITE").font(caption).tracking(1.5).foregroundStyle(ink.opacity(0.7)),
                    at: CGPoint(x: size.width * 0.83, y: size.height * 0.80))
        canvas.draw(Text("PAWNS").font(caption).tracking(2).foregroundStyle(ink.opacity(0.55)),
                    at: CGPoint(x: size.width / 2, y: size.height * 0.62))
    }

    private static func drawNeedle(in canvas: inout GraphicsContext, size: CGSize, angle: Double) {
        let r = radius(size)
        let tip = point(angle, radius: r * 0.93, size: size)
        let base = point(angle, radius: r * 0.22, size: size)
        var shadow = Path()
        shadow.move(to: CGPoint(x: base.x + 2, y: base.y + 3))
        shadow.addLine(to: CGPoint(x: tip.x + 2, y: tip.y + 3))
        canvas.stroke(shadow, with: .color(.black.opacity(0.18)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        var needle = Path()
        needle.move(to: base)
        needle.addLine(to: tip)
        canvas.stroke(needle, with: .color(Color(red: 0.12, green: 0.12, blue: 0.14)),
                      style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        // Blued-steel counterweight hub where the needle disappears under the bezel.
        let hub = point(angle, radius: r * 0.24, size: size)
        canvas.fill(Path(ellipseIn: CGRect(x: hub.x - 4, y: hub.y - 4, width: 8, height: 8)),
                    with: .color(Color(red: 0.16, green: 0.18, blue: 0.24)))
    }

    /// Two brass leaves that part from the centre while peeking.
    private func shutter(open: Bool) -> some View {
        GeometryReader { geometry in
            let half = geometry.size.width / 2
            HStack(spacing: 0) {
                leaf.frame(width: half).offset(x: open ? -half - 2 : 0)
                leaf.frame(width: half).offset(x: open ? half + 2 : 0)
            }
            .overlay {
                if !open {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 15, weight: .bold))
                        .engraved()
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var leaf: some View {
        BrassSurface(shape: Rectangle(), roughness: 0.45)
            .overlay {
                VStack(spacing: 5) {
                    ForEach(0..<6, id: \.self) { _ in
                        Rectangle().fill(.black.opacity(0.18)).frame(height: 0.8)
                    }
                }
                .padding(.horizontal, 6)
            }
            .overlay(alignment: .trailing) { Rectangle().fill(.black.opacity(0.4)).frame(width: 1) }
    }
}

// MARK: - Jog wheel

/// A knurled brass jog wheel: spin clockwise to step forward, anticlockwise to step back.
struct BrassJogWheelView: View {
    struct Tuning {
        /// Degrees of rotation per ply.
        static let detent = 22.0
        /// Angular speed (degrees per second) that counts as a fast scrub.
        static let fastSpin = 900.0
    }

    /// Steps by ±1 and returns false at the end of the line (the wheel then hits a hard stop).
    let step: (Int) -> Bool
    var pan: Float = 0
    @State private var rotation = 0.0
    @State private var accumulated = 0.0
    @State private var lastAngle: Double?
    @State private var lastTime: TimeInterval = 0

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            ZStack {
                // Engraved detent ring on the bezel.
                Circle().fill(Color.black.opacity(0.35)).padding(-3)
                ForEach(0..<24, id: \.self) { index in
                    Rectangle()
                        .fill(Color(red: 0.95, green: 0.86, blue: 0.62).opacity(index % 6 == 0 ? 0.65 : 0.3))
                        .frame(width: 1.2, height: index % 6 == 0 ? 7 : 4)
                        .offset(y: -side / 2 + 2)
                        .rotationEffect(.degrees(Double(index) * 15))
                }
                Group {
                    BrassSurface(shape: Circle(), finish: .dial(knurl: 4.5), roughness: 0.38)
                        .padding(side * 0.08)
                    BrassSurface(shape: Circle(), finish: .dial(knurl: 0), roughness: 0.25)
                        .padding(side * 0.27)
                        .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1.5)
                    // Finger dimple.
                    Circle()
                        .fill(RadialGradient(colors: [.black.opacity(0.45), .black.opacity(0.05)], center: .center,
                                             startRadius: 0, endRadius: side * 0.07))
                        .frame(width: side * 0.13, height: side * 0.13)
                        .offset(y: -side * 0.18)
                }
                .rotationEffect(.degrees(rotation))
            }
            .frame(width: side, height: side)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                spin(to: value.location, center: CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2),
                     time: value.time.timeIntervalSinceReferenceDate)
            }.onEnded { _ in
                lastAngle = nil
                accumulated = 0
            })
        }
        .aspectRatio(1, contentMode: .fit)
        .compositingGroup()
        .shadow(color: .black.opacity(0.6), radius: 5, x: 0, y: 4)
        .accessibilityElement()
        .accessibilityLabel("Jog wheel")
        .accessibilityHint("Swipe up or down to step through the moves")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: tick(1, velocity: 0.4)
            case .decrement: tick(-1, velocity: 0.4)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("analysis-jog-wheel")
    }

    private func spin(to location: CGPoint, center: CGPoint, time: TimeInterval) {
        let angle = atan2(Double(location.y - center.y), Double(location.x - center.x)) * 180 / .pi
        defer {
            lastAngle = angle
            lastTime = time
        }
        guard let previous = lastAngle else { return }
        var delta = angle - previous
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        let elapsed = max(time - lastTime, 1 / 240)
        let velocity = min(abs(delta) / elapsed / Tuning.fastSpin, 1)
        accumulated += delta
        rotation += delta
        while abs(accumulated) >= Tuning.detent {
            let direction = accumulated > 0 ? 1 : -1
            accumulated -= Double(direction) * Tuning.detent
            if !tick(direction, velocity: velocity) {
                // Hard stop: spring the wheel back and hold it at the end of the line.
                rotation -= accumulated + Double(direction) * Tuning.detent
                accumulated = 0
                break
            }
        }
    }

    @discardableResult
    private func tick(_ direction: Int, velocity: Double) -> Bool {
        guard step(direction) else { return false }
        AnalysisFoley.shared.jogTick(pan: pan, velocity: Float(velocity))
        return true
    }
}

// MARK: - Clock plunger

/// A chess-clock rocker: pressing one brass plunger raises the other. Switches between
/// the moves played and the engine's best line.
struct ClockPlungerView: View {
    let line: AnalysisLine
    let select: (AnalysisLine) -> Void
    var pan: Float = 0

    var body: some View {
        HStack(spacing: 10) {
            plunger(.game, title: "YOUR GAME")
            plunger(.engine, title: "ENGINE LINE")
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background {
            BakedSurfaceView(swatch: .walnut, shape: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.black.opacity(0.5), lineWidth: 1) }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.55), radius: 4, x: 0, y: 3)
    }

    private func plunger(_ option: AnalysisLine, title: String) -> some View {
        let down = line == option
        return Button {
            guard !down else { return }
            AnalysisFoley.shared.plunger(pan: pan)
            select(option)
        } label: {
            VStack(spacing: 5) {
                ZStack(alignment: .top) {
                    // Stem in its bushing.
                    Capsule().fill(LinearGradient(colors: [Color(white: 0.25), Color(white: 0.6), Color(white: 0.2)],
                                                  startPoint: .leading, endPoint: .trailing))
                        .frame(width: 9, height: 20)
                        .offset(y: down ? 10 : 6)
                    BrassSurface(shape: Capsule(), finish: .dial(knurl: 0), roughness: 0.28)
                        .frame(width: 58, height: 16)
                        .overlay { Capsule().strokeBorder(.black.opacity(0.4), lineWidth: 0.6) }
                        .shadow(color: .black.opacity(down ? 0.3 : 0.6), radius: down ? 1 : 3, x: 0, y: down ? 1 : 3)
                        .offset(y: down ? 8 : 0)
                }
                .frame(height: 30)
                Text(title)
                    .font(.system(size: 9, weight: .bold, design: .serif))
                    .tracking(1.2)
                    .foregroundStyle(Color(red: 0.95, green: 0.88, blue: 0.72).opacity(down ? 0.95 : 0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.16, dampingFraction: 0.55), value: down)
        .accessibilityLabel(option == .game ? "Your game" : "Engine best line")
        .accessibilityAddTraits(down ? .isSelected : [])
        .accessibilityIdentifier("analysis-line-\(option.rawValue)")
    }
}

// MARK: - Toggle switch

/// A weighted bat-handle toggle on a brass escutcheon.
struct BrassToggleSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var identifier: String = ""
    var pan: Float = 0

    var body: some View {
        Button {
            AnalysisFoley.shared.toggle(pan: pan)
            isOn.toggle()
        } label: {
            VStack(spacing: 4) {
                Text(isOn ? "ON" : "OFF")
                    .font(.system(size: 7, weight: .heavy, design: .serif))
                    .tracking(1)
                    .foregroundStyle(Color(red: 0.95, green: 0.86, blue: 0.62).opacity(0.7))
                ZStack {
                    BrassSurface(shape: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .frame(width: 26, height: 38)
                        .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.black.opacity(0.4), lineWidth: 0.6) }
                    // Hex nut.
                    Circle().fill(Color(white: 0.2)).frame(width: 11, height: 11)
                    // The bat handle, pivoting at the nut.
                    Capsule()
                        .fill(LinearGradient(colors: [Color(white: 0.45), Color(white: 0.92), Color(white: 0.4)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: 6, height: 22)
                        .offset(y: -10)
                        .rotationEffect(.degrees(isOn ? -22 : 202))
                        .shadow(color: .black.opacity(0.5), radius: 1.5, x: 1, y: 2)
                }
                .animation(.spring(response: 0.12, dampingFraction: 0.5), value: isOn)
                Text(title)
                    .font(.system(size: 8, weight: .bold, design: .serif))
                    .tracking(0.8)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(Color(red: 0.95, green: 0.88, blue: 0.72).opacity(0.8))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title.capitalized)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Theme selector

/// A three-position rotary selector with clicking detents.
struct ThemeSelectorKnob: View {
    @Binding var theme: AnalysisMaterialTheme
    var pan: Float = 0

    private let positions = AnalysisMaterialTheme.allCases
    private func angle(_ option: AnalysisMaterialTheme) -> Double {
        let index = Double(positions.firstIndex(of: option) ?? 0)
        // Spread the detents over at most 300° so eight themes still fit on the dial.
        let step = min(55, 300 / Double(max(positions.count - 1, 1)))
        return (index - Double(positions.count - 1) / 2) * step
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(.black.opacity(0.4)).padding(-3)
                BrassSurface(shape: Circle(), finish: .dial(knurl: 3), roughness: 0.4)
                // Pointer line.
                Capsule().fill(Color(red: 0.25, green: 0.15, blue: 0.05))
                    .frame(width: 3, height: 15)
                    .offset(y: -12)
                    .rotationEffect(.degrees(angle(theme)))
                    .animation(.spring(response: 0.22, dampingFraction: 0.55), value: theme)
            }
            .frame(width: 50, height: 50)
            .compositingGroup()
            .shadow(color: .black.opacity(0.55), radius: 4, x: 0, y: 3)
            .contentShape(Circle())
            .onTapGesture { advance(1) }
            .gesture(DragGesture(minimumDistance: 8).onEnded { value in
                advance(value.translation.width + -value.translation.height > 0 ? 1 : -1)
            })

            // Short names in two columns past four themes, three past twelve; past
            // eighteen the list scrolls so the rail keeps its height.
            if positions.count > 18 {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) { themeList.padding(.trailing, 4) }
                        .frame(height: 112)
                        .onAppear { proxy.scrollTo(theme.id, anchor: .center) }
                        .onChange(of: theme) { _, selected in
                            withAnimation { proxy.scrollTo(selected.id, anchor: .center) }
                        }
                }
            } else {
                themeList
            }
        }
    }

    private var themeList: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .leading),
                                 count: positions.count > 12 ? 3 : positions.count > 4 ? 2 : 1),
                  alignment: .leading, spacing: 4) {
            ForEach(positions) { option in
                Button {
                    select(option)
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(option == theme ? Color(red: 1, green: 0.86, blue: 0.55) : .black.opacity(0.35))
                            .frame(width: 6, height: 6)
                            .shadow(color: option == theme ? .orange.opacity(0.8) : .clear, radius: 3)
                        Text((positions.count > 4 ? option.shortTitle : option.title).uppercased())
                            .font(.system(size: 9, weight: .bold, design: .serif))
                            .tracking(1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(Color(red: 0.95, green: 0.88, blue: 0.72).opacity(option == theme ? 0.95 : 0.5))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(option == theme ? .isSelected : [])
                .accessibilityIdentifier("analysis-theme-\(option.rawValue)")
            }
        }
    }

    private func advance(_ direction: Int) {
        let index = positions.firstIndex(of: theme) ?? 0
        select(positions[(index + direction + positions.count) % positions.count])
    }

    private func select(_ option: AnalysisMaterialTheme) {
        guard option != theme else { return }
        // Each detent clicks past the pawl, then the switch latches.
        let steps = abs((positions.firstIndex(of: option) ?? 0) - (positions.firstIndex(of: theme) ?? 0))
        for index in 0..<max(steps, 1) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 0.06) {
                AnalysisFoley.shared.jogTick(pan: pan, velocity: 0.8)
            }
        }
        AnalysisFoley.shared.toggle(pan: pan)
        theme = option
    }
}
