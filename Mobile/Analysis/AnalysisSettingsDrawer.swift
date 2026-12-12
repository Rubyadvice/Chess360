import QuartzCore
import SwiftUI
import os

/// Measures main-thread frame pacing with a display link pinned to the panel's top rate.
/// SwiftUI instruments, the needle and the jog wheel all render on this thread.
@MainActor
final class FramePacingProbe: ObservableObject {
    struct Report: Equatable {
        var fps: Double
        var target: Double
        var worstMilliseconds: Double
        /// Frames that took more than 1.5 refresh intervals.
        var hitches: Int
    }

    @Published private(set) var report: Report?
    private var link: CADisplayLink?
    private var intervals: [Double] = []
    private var expected: [Double] = []
    private var last: CFTimeInterval?
    private var windowStart: CFTimeInterval = 0

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        last = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        defer { last = link.timestamp }
        guard let last else {
            windowStart = link.timestamp
            return
        }
        intervals.append(link.timestamp - last)
        expected.append(max(link.targetTimestamp - link.timestamp, 1.0 / 120))
        guard link.timestamp - windowStart >= 2 else { return }
        let total = intervals.reduce(0, +)
        let target = 1 / (expected.reduce(0, +) / Double(expected.count))
        let hitches = zip(intervals, expected).filter { $0 > $1 * 1.5 }.count
        let report = Report(fps: Double(intervals.count) / total, target: target,
                            worstMilliseconds: (intervals.max() ?? 0) * 1000, hitches: hitches)
        self.report = report
        Logger.analysis.debug("Frame pacing: \(report.fps, format: .fixed(precision: 1)) of \(report.target, format: .fixed(precision: 0)) fps, worst \(report.worstMilliseconds, format: .fixed(precision: 1)) ms, \(report.hitches) hitches")
        intervals.removeAll(keepingCapacity: true)
        expected.removeAll(keepingCapacity: true)
        windowStart = link.timestamp
    }
}

/// The compact settings drawer: sound, touch, table, and a profiling readout.
struct AnalysisSettingsDrawer: View {
    @ObservedObject private var settings = AudioHapticsSettings.shared
    @StateObject private var probe = FramePacingProbe()
    @Binding var theme: AnalysisMaterialTheme
    @Binding var fingerChalk: Bool
    @Binding var chalkFriction: Bool
    @Binding var renderStats: Bool
    let openMaterialLab: () -> Void

    private static let label = Color(red: 0.95, green: 0.88, blue: 0.72)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("SOUND & TOUCH") {
                    HStack(alignment: .top, spacing: 6) {
                        BrassToggleSwitch(title: "MUTE", isOn: $settings.config.muted, identifier: "analysis-setting-mute")
                        BrassToggleSwitch(title: "HAPTICS", isOn: $settings.config.hapticsEnabled,
                                          identifier: "analysis-setting-haptics")
                        BrassToggleSwitch(title: "CHALK\nFRICTION", isOn: $chalkFriction, identifier: "analysis-setting-friction")
                    }
                    slider("VOLUME", value: $settings.config.volume, identifier: "analysis-setting-volume")
                        .disabled(settings.config.muted)
                    slider("ROOM WARMTH", value: $settings.config.warmth, identifier: "analysis-setting-warmth")
                }
                section("DRAWING") {
                    HStack(alignment: .top, spacing: 6) {
                        BrassToggleSwitch(title: "FINGER\nDRAWING", isOn: $fingerChalk, identifier: "analysis-setting-finger")
                        BrassToggleSwitch(title: "RENDER\nSTATS", isOn: $renderStats, identifier: "analysis-setting-stats")
                        Spacer().frame(maxWidth: .infinity)
                    }
                }
                section("TABLE") {
                    ThemeSelectorKnob(theme: $theme)
                    Button(action: openMaterialLab) {
                        Label("Material Lab", systemImage: "square.grid.3x3.square").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(BrassButtonStyle())
                    .accessibilityIdentifier("analysis-material-lab")
                }
                section("FRAME PACING") {
                    Text(pacing)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Self.label.opacity(0.7))
                        .accessibilityIdentifier("analysis-frame-pacing")
                }
            }
            .padding(20)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .onAppear { probe.start() }
        .onDisappear { probe.stop() }
    }

    private var pacing: String {
        guard let report = probe.report else { return "Measuring…" }
        return String(format: "%.0f of %.0f fps · worst frame %.1f ms · %d hitches / 2 s",
                      report.fps, report.target, report.worstMilliseconds, report.hitches)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .serif))
                .tracking(2)
                .foregroundStyle(Self.label.opacity(0.75))
            content()
        }
    }

    private func slider(_ title: String, value: Binding<Float>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue * 100)) %").monospacedDigit()
            }
            .font(.system(size: 9, weight: .bold, design: .serif))
            .tracking(1)
            .foregroundStyle(Self.label.opacity(0.8))
            Slider(value: value, in: 0...1)
                .tint(Color(red: 0.85, green: 0.65, blue: 0.3))
                .accessibilityLabel(title.capitalized)
                .accessibilityIdentifier(identifier)
        }
    }
}
