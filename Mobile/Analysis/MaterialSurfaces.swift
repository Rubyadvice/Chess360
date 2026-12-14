import QuartzCore
import simd
import SwiftUI

// MARK: - Lighting plumbing

private struct LampSpaceKey: EnvironmentKey {
    static let defaultValue = CGSize(width: 1024, height: 768)
}

extension EnvironmentValues {
    /// The window-sized space the study lamp hangs over; surfaces convert their global
    /// frame into it so every instrument is lit by the same lamp.
    var lampSpace: CGSize {
        get { self[LampSpaceKey.self] }
        set { self[LampSpaceKey.self] = newValue }
    }
}

extension LightingUniforms {
    func lampArgument(space: CGSize, frame: CGRect) -> Shader.Argument {
        let lamp = lampPosition(in: space)
        return .float3(CGFloat(lamp.x) - frame.minX, CGFloat(lamp.y) - frame.minY, CGFloat(lamp.z))
    }

    var lampColorArgument: Shader.Argument { .float3(lampColor.x, lampColor.y, lampColor.z) }
    var ambientArgument: Shader.Argument { .float3(ambientColor.x, ambientColor.y, ambientColor.z) }
}

/// One clock for every lit surface: a single display link samples the lamp and publishes
/// only when the light has visibly moved, so a still device redraws nothing and a tilted
/// one redraws at most `maxRate` times a second, however many instruments are on screen.
@MainActor
final class LampClock: ObservableObject {
    static let shared = LampClock()

    struct Tuning {
        /// Lighting refresh ceiling for SwiftUI surfaces; SceneKit lights itself every frame.
        static let maxRate: Float = 30
        /// Smallest change (direction units) worth a redraw.
        static let threshold: Float = 0.004
        /// A change this large per tick is a real tilt and redraws at `maxRate`; anything
        /// smaller (the idle "breathing" drift) is batched to at most `driftRate` per second.
        static let motionThreshold: Float = 0.02
        static let driftRate: Double = 6
    }

    @Published private(set) var uniforms = LightingEngine.shared.uniforms()
    private var link: CADisplayLink?
    private var clients = 0
    private var lastPublish: CFTimeInterval = 0

    func retain() {
        clients += 1
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: Tuning.maxRate, preferred: Tuning.maxRate)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func release() {
        clients = max(clients - 1, 0)
        guard clients == 0 else { return }
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        let next = LightingEngine.shared.uniforms(at: CACurrentMediaTime())
        let change = simd_length(next.lightDir - uniforms.lightDir) + simd_length(next.tiltOffset - uniforms.tiltOffset) * 0.3
            + abs(next.roughnessScale - uniforms.roughnessScale) + abs(next.patinaAmount - uniforms.patinaAmount)
            + simd_length(next.lampColor - uniforms.lampColor)
        let now = CACurrentMediaTime()
        let isMotion = change > Tuning.motionThreshold
        let driftDue = change > Tuning.threshold && now - lastPublish >= 1 / Tuning.driftRate
        if isMotion || driftDue {
            uniforms = next
            lastPublish = now
        }
    }
}

/// Re-renders its content with fresh gyroscope lighting whenever `LampClock` publishes.
struct LitTimeline<Content: View>: View {
    @ViewBuilder var content: (LightingUniforms) -> Content
    @ObservedObject private var clock = LampClock.shared

    var body: some View {
        content(clock.uniforms)
            .onAppear { clock.retain() }
            .onDisappear { clock.release() }
    }
}

// MARK: - Surfaces

/// A baked procedural swatch (wood, stone, cloth, leather, paper) lit by the live lamp.
struct BakedSurfaceView<S: Shape>: View {
    let swatch: MaterialSwatch
    var shape: S
    /// Points per baked pixel; 2 keeps grain crisp on Retina without visible tiling.
    var tileScale: CGFloat = 2
    @ObservedObject private var library = MaterialLibrary.shared
    @Environment(\.lampSpace) private var space

    var body: some View {
        let finish = swatch.finish
        let space = space
        LitTimeline { uniforms in
            Group {
                if let image = library.swatches[swatch] {
                    Image(decorative: image, scale: tileScale).resizable(resizingMode: .tile)
                } else {
                    fallback
                }
            }
            .clipShape(shape)
            .visualEffect { content, proxy in
                content.layerEffect(
                    ShaderLibrary.surfaceLight(
                        uniforms.lampArgument(space: space, frame: proxy.frame(in: .global)),
                        uniforms.lampColorArgument, uniforms.ambientArgument,
                        .float4(finish.roughness * uniforms.roughnessScale, finish.metallic, finish.sheen, finish.clearCoat),
                        .float4(finish.f0.x, finish.f0.y, finish.f0.z, finish.bump)),
                    maxSampleOffset: CGSize(width: 1, height: 1))
            }
        }
        .onAppear { library.prepareSwatches() }
    }

    private var fallback: Color {
        let color = swatch.recipe?.colorA ?? SIMD3(0.5, 0.4, 0.3)
        return Color(red: Double(color.x), green: Double(color.y), blue: Double(color.z))
    }
}

enum BrassFinish: Equatable {
    /// Linear-brushed plate (bezels, buttons, name plates).
    case plate
    /// Radial-brushed dial; optional diamond knurl pitch in points.
    case dial(knurl: CGFloat)

    var mode: CGFloat { self == .plate ? 0 : 1 }
    var knurl: CGFloat {
        if case let .dial(knurl) = self { return knurl }
        return 0
    }
}

/// Machined brass, fully procedural on the GPU.
struct BrassSurface<S: Shape>: View {
    var shape: S
    var finish: BrassFinish = .plate
    var roughness: Float = 0.32
    @Environment(\.lampSpace) private var space
    @Environment(\.brassShine) private var shine

    var body: some View {
        let space = space
        let finish = finish
        let roughness = roughness
        let shine = shine
        LitTimeline { uniforms in
            shape.fill(.white)
                .visualEffect { content, proxy in
                    content.colorEffect(
                        ShaderLibrary.brushedBrass(
                            .boundingRect,
                            uniforms.lampArgument(space: space, frame: proxy.frame(in: .global)),
                            uniforms.lampColorArgument, uniforms.ambientArgument,
                            .float4(finish.mode, finish.knurl, CGFloat(uniforms.patinaAmount),
                                    CGFloat(roughness * uniforms.roughnessScale)),
                            .float(shine)))
                }
        }
    }
}

struct GlassStyle: Equatable {
    var cornerRadius: CGFloat = 14
    var tint = SIMD4<Float>(0.42, 0.34, 0.26, 0.25)
    var frost: CGFloat = 4
    var refraction: CGFloat = 8
    var inset: CGFloat = 14
}

extension View {
    /// Smoked glass / frosted quartz over this view's content.
    func smokedGlass(_ style: GlassStyle = GlassStyle()) -> some View {
        modifier(SmokedGlassModifier(style: style))
    }

    /// Prismatic clear crystal over this view's content.
    func clearCrystal(cornerRadius: CGFloat = 24, dispersion: CGFloat = 0.08, refraction: CGFloat = 10,
                      inset: CGFloat = 10) -> some View {
        modifier(CrystalModifier(cornerRadius: cornerRadius, dispersion: dispersion, refraction: refraction, inset: inset))
    }

    /// Dry chalk: keeps only the strokes' high spots on a pore/tooth height field.
    func dryChalk(grainScale: CGFloat = 0.6, seed: CGFloat = 7, coverage: CGFloat = 0.42, dust: CGFloat = 0.6) -> some View {
        compositingGroup()
            .colorEffect(ShaderLibrary.dryChalk(.float4(grainScale, seed, coverage, dust)))
    }

    /// Brushed gold leaf on this view's alpha.
    func goldLeaf(seed: CGFloat = 3, crinkle: CGFloat = 2.2, coverage: CGFloat = 0.25, roughness: CGFloat = 0.32) -> some View {
        modifier(GoldLeafModifier(leaf: SIMD4(Float(seed), Float(crinkle), Float(coverage), Float(roughness))))
    }

    /// Fountain-pen ink pooling on text or strokes.
    func fountainInk(_ color: SIMD3<Float> = SIMD3(0.07, 0.09, 0.20), pooling: CGFloat = 0.9) -> some View {
        compositingGroup()
            .layerEffect(ShaderLibrary.inkPooling(.float4(CGFloat(color.x), CGFloat(color.y), CGFloat(color.z), pooling)),
                         maxSampleOffset: CGSize(width: 2, height: 2))
    }

    /// Light-catching engraving for type cut into brass.
    func engraved() -> some View {
        foregroundStyle(Color(red: 0.22, green: 0.15, blue: 0.06).opacity(0.92))
            .shadow(color: .white.opacity(0.38), radius: 0, x: 0, y: 0.8)
    }
}

private struct SmokedGlassModifier: ViewModifier {
    let style: GlassStyle
    @Environment(\.lampSpace) private var space

    func body(content: Content) -> some View {
        let space = space
        let style = style
        LitTimeline { uniforms in
            content.visualEffect { content, proxy in
                content.layerEffect(
                    ShaderLibrary.smokedGlass(
                        .boundingRect,
                        uniforms.lampArgument(space: space, frame: proxy.frame(in: .global)),
                        uniforms.lampColorArgument,
                        .float4(style.tint.x, style.tint.y, style.tint.z, style.tint.w),
                        .float4(style.cornerRadius, style.frost, style.refraction, style.inset)),
                    maxSampleOffset: CGSize(width: style.refraction + style.frost + 12,
                                            height: style.refraction + style.frost + 12))
            }
        }
    }
}

private struct CrystalModifier: ViewModifier {
    let cornerRadius: CGFloat
    let dispersion: CGFloat
    let refraction: CGFloat
    let inset: CGFloat
    @Environment(\.lampSpace) private var space

    func body(content: Content) -> some View {
        let space = space
        let shape = SIMD4(Float(cornerRadius), Float(dispersion), Float(refraction), Float(inset))
        LitTimeline { uniforms in
            content.visualEffect { content, proxy in
                content.layerEffect(
                    ShaderLibrary.clearCrystal(
                        .boundingRect,
                        uniforms.lampArgument(space: space, frame: proxy.frame(in: .global)),
                        uniforms.lampColorArgument,
                        .float4(shape.x, shape.y, shape.z, shape.w)),
                    maxSampleOffset: CGSize(width: CGFloat(shape.z) * 1.2 + 2, height: CGFloat(shape.z) * 1.2 + 2))
            }
        }
    }
}

private struct GoldLeafModifier: ViewModifier {
    let leaf: SIMD4<Float>
    @Environment(\.lampSpace) private var space

    func body(content: Content) -> some View {
        let space = space
        let leaf = leaf
        LitTimeline { uniforms in
            content.compositingGroup().visualEffect { content, proxy in
                content.colorEffect(
                    ShaderLibrary.goldLeaf(
                        uniforms.lampArgument(space: space, frame: proxy.frame(in: .global)),
                        uniforms.lampColorArgument, uniforms.ambientArgument,
                        .float4(leaf.x, leaf.y, leaf.z, leaf.w)))
            }
        }
    }
}

// MARK: - Brass controls

private struct BrassShineKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    /// How strongly brass catches the lamp: 1 is polished, near 0 is a satin plate whose
    /// highlight is barely there.
    var brassShine: CGFloat {
        get { self[BrassShineKey.self] }
        set { self[BrassShineKey.self] = newValue }
    }
}

/// A brass push-plate. Phase 3 adds the spring-latch sound and haptics.
struct BrassButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 9

    func makeBody(configuration: Configuration) -> some View {
        BrassButtonBody(configuration: configuration, cornerRadius: cornerRadius)
    }
}

private struct BrassButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let cornerRadius: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: .serif))
            .engraved()
            .padding(.horizontal, 12)
            .frame(minWidth: 44, minHeight: 44)
            .background {
                BrassSurface(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), roughness: pressed ? 0.42 : 0.32)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.black.opacity(0.38), lineWidth: 0.75)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(pressed ? 0.35 : 0.6), radius: pressed ? 1.5 : 4, x: 0, y: pressed ? 1 : 3.5)
            .scaleEffect(pressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.5)
            .animation(.spring(response: 0.18, dampingFraction: 0.6), value: pressed)
            .onChange(of: pressed) { _, down in
                // The plunger seats on press, like a real push-button.
                if down, isEnabled { AnalysisFoley.shared.toggle() }
            }
    }
}

/// An engraved brass name plate.
struct BrassPlate<Content: View>: View {
    var cornerRadius: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        content
            .engraved()
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background { BrassSurface(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)) }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.black.opacity(0.35), lineWidth: 0.75)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.55), radius: 4, x: 0, y: 3)
    }
}

// MARK: - Material Lab

/// Inspection drawer: every material in the library, lit live by the gyroscope lamp.
struct MaterialLabView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)], spacing: 18) {
                        ForEach(MaterialSwatch.allCases) { swatch in
                            VStack(spacing: 7) {
                                MaterialSwatchTile(swatch: swatch)
                                    .frame(height: 132)
                                Text(swatch.title)
                                    .font(.system(.caption, design: .serif).weight(.semibold))
                                    .foregroundStyle(Color(red: 0.93, green: 0.88, blue: 0.78))
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(swatch.title)
                        }
                    }
                    .padding(18)
                }
                .environment(\.lampSpace, geometry.size)
            }
            .background(Color(red: 0.07, green: 0.05, blue: 0.04))
            .navigationTitle("Material Lab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

struct MaterialSwatchTile: View {
    let swatch: MaterialSwatch
    private let tile = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        Group {
            switch swatch {
            case .brassPlate:
                BrassSurface(shape: tile)
                    .overlay { Text("VIENNA CHESS").font(.system(size: 15, weight: .bold, design: .serif)).tracking(2).engraved() }
            case .brassDial:
                BrassSurface(shape: Circle(), finish: .dial(knurl: 5)).padding(6)
                    .overlay { BrassSurface(shape: Circle(), finish: .dial(knurl: 0)).padding(30) }
            case .smokedGlass:
                boardPatch.smokedGlass()
            case .crystal:
                boardPatch.clearCrystal()
            case .chalk:
                BakedSurfaceView(swatch: swatch, shape: tile)
                    .overlay { stroke.foregroundStyle(.white).dryChalk() }
            case .goldLeaf:
                BakedSurfaceView(swatch: swatch, shape: tile)
                    .overlay { stroke.foregroundStyle(.white).goldLeaf() }
            case .ink:
                BakedSurfaceView(swatch: swatch, shape: tile)
                    .overlay {
                        Text("1. e4 e5\n2. Nf3 Nc6 !?")
                            .font(.system(size: 20, weight: .medium, design: .serif).italic())
                            .foregroundStyle(.black)
                            .fountainInk()
                    }
            default:
                BakedSurfaceView(swatch: swatch, shape: tile)
            }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.5), radius: 5, x: 0, y: 4)
    }

    /// A scrap of chessboard for the glass swatches to refract. Uses the plain baked image:
    /// the glass pass refracts whatever is beneath it, so it needs no lighting of its own.
    @ObservedObject private var library = MaterialLibrary.shared

    private var boardPatch: some View {
        Group {
            if let image = library.swatches[swatch] {
                Image(decorative: image, scale: 2).resizable(resizingMode: .tile)
            } else {
                Color.brown
            }
        }
        .overlay {
                GeometryReader { geometry in
                    let side = geometry.size.height / 3
                    ForEach(0..<12, id: \.self) { index in
                        if (index / 4 + index % 4).isMultiple(of: 2) {
                            Rectangle().fill(.black.opacity(0.35))
                                .frame(width: side, height: side)
                                .position(x: side * (CGFloat(index % 4) + 0.5), y: side * (CGFloat(index / 4) + 0.5))
                        }
                    }
                    Text("♞").font(.system(size: side * 1.6)).foregroundStyle(Color(red: 0.95, green: 0.90, blue: 0.78))
                        .position(x: geometry.size.width * 0.5, y: geometry.size.height * 0.5)
                }
            }
            .clipShape(tile)
    }

    private var stroke: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: size.width * 0.15, y: size.height * 0.75))
            path.addCurve(to: CGPoint(x: size.width * 0.85, y: size.height * 0.25),
                          control1: CGPoint(x: size.width * 0.35, y: size.height * 0.1),
                          control2: CGPoint(x: size.width * 0.6, y: size.height * 0.95))
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 9, lineCap: .round))
            var arrow = Path()
            arrow.move(to: CGPoint(x: size.width * 0.72, y: size.height * 0.2))
            arrow.addLine(to: CGPoint(x: size.width * 0.86, y: size.height * 0.24))
            arrow.addLine(to: CGPoint(x: size.width * 0.8, y: size.height * 0.38))
            context.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
        }
    }
}
