import os
import SceneKit
import UIKit
import simd

/// SceneKit materials for one baked theme. Static detail comes from the baked textures;
/// the per-frame work is limited to shader-modifier uniforms the light rig updates.
final class AnalysisSceneMaterials: @unchecked Sendable {
    let theme: AnalysisMaterialTheme
    let board: SCNMaterial
    let frame: SCNMaterial
    let table: SCNMaterial
    let lightPieces: SCNMaterial
    let darkPieces: SCNMaterial
    /// Velvet floor of the captured-piece tray.
    let trayLining: SCNMaterial
    let environment: UIImage
    /// Every material that declares lighting `#pragma arguments`.
    let dynamic: [SCNMaterial]

    init(_ baked: BakedTheme) {
        let theme = baked.theme
        self.theme = theme
        // The board's varnish is kept subtle: the lamp's reflection should be felt, not glare.
        board = Self.pbr(baked.board, clearCoat: theme.boardClearCoat * AnalysisLightRig.LampTuning.boardCoatScale,
                         coatRoughness: AnalysisLightRig.LampTuning.boardCoatRoughness)
        frame = Self.pbr(baked.frame, clearCoat: theme.frameClearCoat)
        table = Self.pbr(baked.table, clearCoat: theme.tableClearCoat)
        table.diffuse.wrapS = .repeat
        table.diffuse.wrapT = .repeat
        table.normal.wrapS = .repeat
        table.normal.wrapT = .repeat
        table.roughness.wrapS = .repeat
        table.roughness.wrapT = .repeat
        let repeatTransform = SCNMatrix4MakeScale(theme.tableRepeat, theme.tableRepeat, 1)
        table.diffuse.contentsTransform = repeatTransform
        table.normal.contentsTransform = repeatTransform
        table.roughness.contentsTransform = repeatTransform
        if theme.tableIsCloth {
            table.shaderModifiers = [.surface: Self.roughnessModifier, .fragment: Self.sheenModifier]
            table.setValue(NSNumber(value: 0.9), forKey: "sheenAmount")
        }

        switch theme.pieceFinish {
        case .varnishedWood:
            lightPieces = baked.lightPieces.map { Self.pbr($0, clearCoat: 0.7) } ?? Self.plain(UIColor(white: 0.85, alpha: 1))
            darkPieces = baked.darkPieces.map { Self.pbr($0, clearCoat: 0.7) } ?? Self.plain(UIColor(white: 0.15, alpha: 1))
        case let .crystal(light, dark):
            lightPieces = Self.crystal(tint: light, density: 0.18)
            darkPieces = Self.crystal(tint: dark, density: 1.0)
        }
        if let lining = baked.trayLining {
            trayLining = Self.pbr(lining, clearCoat: 0)
            for property in [trayLining.diffuse, trayLining.normal, trayLining.roughness] {
                property.wrapS = .repeat
                property.wrapT = .repeat
                // The floor is ~1.5 × 8.6 units: keep the nap square.
                property.contentsTransform = SCNMatrix4MakeScale(1, 5.7, 1)
            }
        } else {
            trayLining = Self.plain(UIColor(red: 0.30, green: 0.05, blue: 0.08, alpha: 1))
        }
        trayLining.shaderModifiers = [.surface: Self.roughnessModifier, .fragment: Self.sheenModifier]
        trayLining.setValue(NSNumber(value: 1.4), forKey: "sheenAmount")
        environment = Self.studyEnvironment()
        dynamic = [board, frame, table, lightPieces, darkPieces, trayLining]
        for material in dynamic {
            material.setValue(NSNumber(value: theme.roughnessScale), forKey: "roughnessScale")
        }
    }

    // MARK: Builders

    private static func pbr(_ set: BakedSurfaceSet, clearCoat: Float, coatRoughness: Float = 0.38) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = set.albedo
        material.normal.contents = set.normal
        material.roughness.contents = set.roughness
        material.metalness.contents = NSNumber(value: 0)
        for property in [material.diffuse, material.normal, material.roughness] {
            property.mipFilter = .linear
            property.maxAnisotropy = 8
        }
        if clearCoat > 0 {
            material.clearCoat.contents = NSNumber(value: clearCoat)
            material.clearCoatRoughness.contents = NSNumber(value: coatRoughness)   // a broad varnish sheen, not a hot spot
        }
        material.shaderModifiers = [.surface: roughnessModifier]
        return material
    }

    private static func plain(_ color: UIColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = color
        material.roughness.contents = NSNumber(value: 0.4)
        material.shaderModifiers = [.surface: roughnessModifier]
        return material
    }

    private static func crystal(tint: SIMD3<Float>, density: Float) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = UIColor(red: CGFloat(tint.x), green: CGFloat(tint.y), blue: CGFloat(tint.z), alpha: 1)
        material.roughness.contents = NSNumber(value: 0.05)
        material.metalness.contents = NSNumber(value: 0)
        material.transparencyMode = .dualLayer
        material.blendMode = .alpha
        material.shaderModifiers = [.surface: roughnessModifier, .fragment: crystalModifier]
        material.setValue(SCNVector3(tint.x, tint.y, tint.z), forKey: "crystalTint")
        material.setValue(NSNumber(value: density), forKey: "crystalDensity")
        return material
    }

    // MARK: Shader modifiers

    /// Global roughness knob from `AnalysisMaterialTheme.roughnessScale`.
    static let roughnessModifier = """
    #pragma arguments
    float roughnessScale;
    #pragma body
    _surface.roughness = saturate(_surface.roughness * roughnessScale);
    """

    /// Inverted-Fresnel "Charlie" sheen for baize and velvet, lit by the gyro lamp.
    static let sheenModifier = """
    #pragma arguments
    float3 lampDirection;
    float sheenAmount;
    #pragma body
    float3 n = normalize(_surface.normal);
    float3 v = normalize(_surface.view);
    float3 l = normalize((scn_frame.viewTransform * float4(lampDirection, 0.0)).xyz);
    float3 h = normalize(l + v);
    float NdotH = saturate(dot(n, h));
    float NdotL = saturate(dot(n, l));
    float NdotV = saturate(dot(n, v));
    float inv = 1.0 / 0.35;
    float sin2 = max(1.0 - NdotH * NdotH, 0.0001);
    float D = (2.0 + inv) * pow(sin2, inv * 0.5) / 6.2831853;
    float vis = 1.0 / (4.0 * (NdotL + NdotV - NdotL * NdotV) + 0.0001);
    half3 tint = half3(_surface.diffuse.rgb) * 0.6h + 0.12h;
    _output.color.rgb += float3(tint * half(min(D * vis * NdotL * sheenAmount, 2.0)));
    """

    /// Clear crystal: IOR 1.52 Fresnel with per-channel exponents for dispersion on
    /// grazing edges, plus facet glints that sweep with device tilt.
    static let crystalModifier = """
    #pragma transparent
    #pragma arguments
    float3 lampDirection;
    float3 tilt;
    float3 crystalTint;
    float crystalDensity;
    #pragma body
    float3 n = normalize(_surface.normal);
    float3 v = normalize(_surface.view);
    float3 l = normalize((scn_frame.viewTransform * float4(lampDirection, 0.0)).xyz);
    half cosT = half(saturate(dot(n, v)));
    half f0 = 0.0426h;
    half3 fres = f0 + (1.0h - f0) * half3(pow(1.0h - cosT, 4.4h), pow(1.0h - cosT, 5.0h), pow(1.0h - cosT, 5.6h));
    float3 facet = normalize(floor(n * 3.0 + 0.5) + float3(tilt.x, tilt.y, 0.0) * 0.4);
    float glint = pow(saturate(dot(reflect(-v, facet), l)), 70.0) * 1.4
                + pow(saturate(dot(reflect(-v, n), l)), 300.0) * 3.0;
    half3 body = half3(crystalTint) * (0.45h + 0.55h * cosT);
    half3 color = half3(_output.color.rgb) * 0.45h + body * half(crystalDensity) + fres * 1.3h
                + half(glint) * half3(1.0h, 0.95h, 0.88h);
    half alpha = saturate(half(crystalDensity) * 0.8h + fres.g * 2.4h + half(glint) * 0.6h + 0.12h);
    _output.color = float4(float3(color) * float(alpha), float(alpha));
    """

    // MARK: Environment

    /// A small equirectangular study: warm lamp, dark panelled room, faint cool window.
    /// Gives metals and polished stone something to reflect.
    static func studyEnvironment() -> UIImage {
        let size = CGSize(width: 512, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            let space = CGColorSpaceCreateDeviceRGB()
            let colors = [UIColor(red: 0.20, green: 0.15, blue: 0.10, alpha: 1).cgColor,
                          UIColor(red: 0.09, green: 0.07, blue: 0.06, alpha: 1).cgColor,
                          UIColor(red: 0.03, green: 0.025, blue: 0.02, alpha: 1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.5, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            cg.setFillColor(UIColor(red: 0.32, green: 0.40, blue: 0.55, alpha: 0.25).cgColor)
            cg.fill(CGRect(x: 360, y: 70, width: 60, height: 70))
            // Kept dim: a full-strength lamp here blooms as a hotspot in the clear coat.
            let lamp = [UIColor(red: 0.75, green: 0.62, blue: 0.45, alpha: 0.8).cgColor,
                        UIColor(red: 1.0, green: 0.70, blue: 0.40, alpha: 0).cgColor] as CFArray
            if let glow = CGGradient(colorsSpace: space, colors: lamp, locations: [0, 1]) {
                let center = CGPoint(x: 150, y: 40)
                cg.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 26, options: [])
            }
        }
    }
}

/// Per-frame lamp and material uniforms from the LightingEngine. SceneKit calls this on
/// its render thread; it touches only nodes and materials, never UIKit state.
final class AnalysisLightRig: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    let lamp = SCNNode()
    let fill = SCNNode()
    private let lock = NSLock()
    private var materials: [SCNMaterial] = []
    private var flipped = false
    /// Lamp position before tilt, world units (beyond the far edge, upper left).
    var basePosition = SIMD3<Float>(-4.5, 17, -5.5)
    /// How far the lamp swings at full tilt, world units.
    var travel: Float = 3.5

    /// The study lamp's spread and fill. A wide, soft pool rather than a spotlight: the
    /// bright core covers most of the board and fades gently, and the fill keeps the far
    /// corners readable.
    struct LampTuning {
        static let innerAngle: CGFloat = 70
        static let outerAngle: CGFloat = 135
        /// Scales every theme's `lampIntensity`.
        static let intensityScale: CGFloat = 0.66
        /// Scales every theme's board varnish, and how widely its highlight spreads (rougher
        /// is broader and dimmer).
        static let boardCoatScale: Float = 0.45
        static let boardCoatRoughness: Float = 0.6
        static let ambientIntensity: CGFloat = 320
        static let shadowRadius: CGFloat = 8
        static let shadowOpacity: CGFloat = 0.5
    }

    override init() {
        super.init()
        let light = SCNLight()
        light.type = .spot
        light.temperature = 3200
        light.intensity = 2300 * LampTuning.intensityScale
        light.spotInnerAngle = LampTuning.innerAngle
        light.spotOuterAngle = LampTuning.outerAngle
        light.castsShadow = true
        light.shadowMode = .forward
        light.shadowMapSize = CGSize(width: 2048, height: 2048)
        light.shadowSampleCount = 16
        light.shadowRadius = LampTuning.shadowRadius
        light.shadowColor = UIColor(white: 0, alpha: LampTuning.shadowOpacity)
        light.zNear = 2
        light.zFar = 60
        lamp.light = light
        lamp.name = "study-lamp"

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = UIColor(red: 0.55, green: 0.63, blue: 0.80, alpha: 1)
        ambient.intensity = LampTuning.ambientIntensity
        fill.light = ambient
        place(LightingUniforms.neutral)
    }

    func configure(materials: [SCNMaterial], lampIntensity: CGFloat) {
        lock.withLock { self.materials = materials }
        lamp.light?.intensity = lampIntensity * LampTuning.intensityScale
    }

    func setFlipped(_ flipped: Bool) {
        lock.withLock { self.flipped = flipped }
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        measureFrame(at: time)
        place(LightingEngine.shared.uniforms())
        reportSlides(at: time)
    }

    // MARK: Frame pacing

    private var targetInterval: TimeInterval = 1.0 / 60
    private var framesSeen = 0
    private var framesLate = 0
    // Render thread only.
    private var lastFrameTime: TimeInterval = 0

    /// The rate the view is asking for, so late frames can be counted against it.
    func setTargetFrameRate(_ fps: Int) {
        lock.withLock {
            targetInterval = 1.0 / Double(max(fps, 1))
            framesSeen = 0
            framesLate = 0
        }
    }

    /// Frames rendered and frames that missed their slot since the last call.
    func takeFrameStats() -> (frames: Int, late: Int) {
        lock.withLock {
            defer { framesSeen = 0; framesLate = 0 }
            return (framesSeen, framesLate)
        }
    }

    private func measureFrame(at time: TimeInterval) {
        defer { lastFrameTime = time }
        let interval = time - lastFrameTime
        guard lastFrameTime > 0, interval > 0, interval < 0.5 else { return }
        lock.withLock {
            framesSeen += 1
            if interval > targetInterval * 1.5 { framesLate += 1 }
        }
        if Self.logFrames { logFrame(interval, at: time) }
    }

    // Render thread only. Launch with -logFrames YES (e.g. in the Xcode scheme's arguments)
    // for a frame-pacing line in the console every 2 s.
    private static let logFrames = UserDefaults.standard.bool(forKey: "logFrames")
    private static let frameLog = Logger(subsystem: "com.viennachess.mobile", category: "frames")
    private var logStart: TimeInterval = 0
    private var logIntervals: [TimeInterval] = []

    private func logFrame(_ interval: TimeInterval, at time: TimeInterval) {
        logIntervals.append(interval)
        if logStart == 0 { logStart = time }
        guard time - logStart >= 2 else { return }
        let sorted = logIntervals.sorted()
        let average = logIntervals.reduce(0, +) / Double(logIntervals.count)
        let worst = sorted.last ?? 0
        let target = lock.withLock { targetInterval }
        let late = logIntervals.filter { $0 > target * 1.5 }.count
        let line = String(format: "target %.0f fps · avg %.1f fps · worst %.1f ms · %d/%d late",
                          1 / target, 1 / average, worst * 1000, late, logIntervals.count)
        Self.frameLog.notice("[frames] \(line, privacy: .public)")
        logIntervals.removeAll(keepingCapacity: true)
        logStart = time
    }

    // MARK: Felt slides

    /// Receives slide speed every frame while a piece slides.
    var foley: TabletopFoley? {
        get { lock.withLock { _foley } }
        set { lock.withLock { _foley = newValue } }
    }

    private weak var _foley: TabletopFoley?
    private var sliders: [SCNNode] = []
    // Render thread only.
    private var lastSlidePositions: [ObjectIdentifier: SIMD3<Float>] = [:]
    private var lastSlideTime: TimeInterval = 0
    private var reportingSlide = false

    /// Starts measuring a piece's speed across the felt.
    func track(_ node: SCNNode) {
        lock.withLock { sliders.append(node) }
    }

    func untrack(_ node: SCNNode) {
        lock.withLock { sliders.removeAll { $0 === node } }
    }

    private func reportSlides(at time: TimeInterval) {
        let (nodes, foley) = lock.withLock { (sliders, _foley) }
        let dt = time - lastSlideTime
        lastSlideTime = time
        guard !nodes.isEmpty else {
            lastSlidePositions.removeAll(keepingCapacity: true)
            if reportingSlide { foley?.slideSpeed(0) }
            reportingSlide = false
            return
        }
        var fastest: Float = 0
        var positions: [ObjectIdentifier: SIMD3<Float>] = [:]
        for node in nodes {
            let position = node.presentation.simdWorldPosition
            let id = ObjectIdentifier(node)
            if let last = lastSlidePositions[id], dt > 0 {
                let delta = SIMD2(position.x - last.x, position.z - last.z)
                fastest = max(fastest, simd_length(delta) / Float(dt))
            }
            positions[id] = position
        }
        lastSlidePositions = positions
        foley?.slideSpeed(fastest)
        reportingSlide = true
    }

    private func place(_ uniforms: LightingUniforms) {
        let (materials, flipped) = lock.withLock { (self.materials, self.flipped) }
        let tilt = uniforms.tiltOffset
        var position = basePosition + SIMD3(tilt.x * travel, 0, -tilt.y * travel)
        if flipped { position = SIMD3(-position.x, position.y, -position.z) }
        lamp.simdPosition = position
        lamp.simdLook(at: .zero)
        let direction = simd_normalize(position)
        let lampDirection = SCNVector3(direction.x, direction.y, direction.z)
        let tiltVector = SCNVector3(tilt.x, tilt.y, 0)
        let roughness = NSNumber(value: uniforms.roughnessScale)
        for material in materials {
            material.setValue(lampDirection, forKey: "lampDirection")
            material.setValue(tiltVector, forKey: "tilt")
            material.setValue(roughness, forKey: "roughnessScale")
        }
    }
}
