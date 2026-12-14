import QuartzCore
import SceneKit
import UIKit

/// A part of the table clock the player can touch.
enum TableClockPart: Hashable {
    case lever(left: Bool)
    case display(left: Bool)
    case minus, plus, play, settings, reset
}

/// The tournament chess clock as a physical object on the table: a graphite wedge with a
/// rocker lever on top, amber running lights, a reflective seven-segment LCD and five rubber
/// keys, all lit and shadowed by the study lamp. Units match the board (one square = 1).
final class TableClockNode: SCNNode {
    static let width: CGFloat = 3.0
    static let height: CGFloat = 1.35
    /// Front-to-back depth at the foot; the front face leans back towards the top.
    private static let footFront: CGFloat = 0.6
    private static let footBack: CGFloat = 0.55
    private static let topBack: CGFloat = 0.5

    private let leverPivot = SCNNode()
    private let lcdMaterial = SCNMaterial()
    private var leds: [SCNNode] = []
    private var keys: [TableClockPart: SCNNode] = [:]
    private var lastFace = ""
    private var lastLever: Float = .nan
    private var lastLights: [Bool] = []
    private var lastTicking: Bool?

    override init() {
        super.init()
        name = "table-clock"
        build()
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Model

    private func build() {
        let H = Self.height
        // Side profile (x: back is +, front is −; y: up), extruded across the clock's width.
        let profile = UIBezierPath()
        profile.move(to: CGPoint(x: -Self.footFront, y: 0))
        profile.addLine(to: CGPoint(x: Self.footBack, y: 0))
        profile.addLine(to: CGPoint(x: Self.topBack, y: H))
        profile.addLine(to: CGPoint(x: 0, y: H))
        profile.close()
        profile.flatness = 0.005
        let shape = SCNShape(path: profile, extrusionDepth: Self.width)
        shape.chamferRadius = 0.05
        shape.chamferMode = .both
        shape.materials = [Self.material(white: 0.085, roughness: 0.5, clearCoat: 0.25)]
        let body = SCNNode(geometry: shape)
        body.name = "clock-body"
        // Turn the extrusion axis to the clock's width (x); the profile's −x becomes the front (+z).
        body.eulerAngles.y = .pi / 2
        addChildNode(body)

        // Rubber feet keep it off the cloth.
        for x in [-1.2, 1.2] as [Float] {
            for z in [-0.35, 0.4] as [Float] {
                let foot = SCNNode(geometry: SCNCylinder(radius: 0.09, height: 0.03))
                foot.geometry?.materials = [Self.material(white: 0.03, roughness: 0.9)]
                foot.position = SCNVector3(x, -0.012, z)
                foot.castsShadow = false
                addChildNode(foot)
            }
        }

        buildFace()
        buildLever()
    }

    /// The sloping front: brand strip, running lights, LCD under glass and the key row.
    private func buildFace() {
        let lean = atan(Float(Self.footFront / Self.height))
        let face = SCNNode()
        face.position = SCNVector3(0, Float(Self.height) / 2, Float(Self.footFront) / 2)
        face.eulerAngles.x = -lean
        addChildNode(face)

        // Engraved brand strip.
        let brand = SCNNode(geometry: SCNPlane(width: 1.5, height: 0.1))
        let brandMaterial = SCNMaterial()
        brandMaterial.lightingModel = .physicallyBased
        brandMaterial.diffuse.contents = ClockFaceArt.brand()
        brandMaterial.roughness.contents = 0.6
        brandMaterial.writesToDepthBuffer = false
        brand.geometry?.materials = [brandMaterial]
        brand.position = SCNVector3(0, 0.54, 0.004)
        brand.castsShadow = false
        face.addChildNode(brand)

        for x in [-1.22, 1.22] as [Float] {
            let led = SCNNode(geometry: SCNSphere(radius: 0.045))
            led.geometry?.materials = [Self.lightMaterial(on: false)]
            led.position = SCNVector3(x, 0.54, 0.005)
            led.castsShadow = false
            face.addChildNode(led)
            leds.append(led)
        }

        let bezel = SCNNode(geometry: SCNBox(width: 2.74, height: 0.8, length: 0.03, chamferRadius: 0.03))
        bezel.geometry?.materials = [Self.material(white: 0.02, roughness: 0.18, clearCoat: 0.6)]
        bezel.position = SCNVector3(0, 0.05, 0.0)
        bezel.castsShadow = false
        bezel.name = "clock-lcd"
        face.addChildNode(bezel)

        lcdMaterial.lightingModel = .physicallyBased
        lcdMaterial.roughness.contents = 0.16
        lcdMaterial.metalness.contents = 0.0
        // A touch of glow keeps the reflective LCD legible when the lamp is dimmed.
        lcdMaterial.emission.intensity = 0.22
        let lcd = SCNNode(geometry: SCNPlane(width: 2.56, height: 0.66))
        lcd.geometry?.materials = [lcdMaterial]
        lcd.position = SCNVector3(0, 0.05, 0.017)
        lcd.castsShadow = false
        lcd.name = "clock-lcd"
        face.addChildNode(lcd)

        // Key row.
        let row: [(TableClockPart, String, CGFloat)] = [
            (.minus, "minus", 0.36), (.plus, "plus", 0.36), (.play, "play.fill", 0.64),
            (.settings, "slider.horizontal.3", 0.36), (.reset, "arrow.counterclockwise", 0.36),
        ]
        let gap: CGFloat = 0.12
        var x = -(row.reduce(0) { $0 + $1.2 } + gap * CGFloat(row.count - 1)) / 2
        let rubber = Self.material(white: 0.07, roughness: 0.85)
        for (part, symbol, width) in row {
            let box = SCNBox(width: width, height: 0.2, length: 0.08, chamferRadius: 0.035)
            box.materials = [Self.keyMaterial(symbol, width: width), rubber, rubber, rubber, rubber, rubber]
            let key = SCNNode(geometry: box)
            key.castsShadow = false
            key.position = SCNVector3(Float(x + width / 2), -0.5, 0.03)
            key.name = "clock-key"
            face.addChildNode(key)
            keys[part] = key
            x += width + gap
        }
    }

    /// The rocker: a satin bar on a pivot housing across the top.
    private func buildLever() {
        let top = Float(Self.height)
        let centreZ = -Float(Self.topBack) / 2
        let housing = SCNNode(geometry: SCNBox(width: 0.5, height: 0.12, length: 0.3, chamferRadius: 0.03))
        housing.geometry?.materials = [Self.material(white: 0.06, roughness: 0.45)]
        housing.position = SCNVector3(0, top + 0.05, centreZ)
        housing.castsShadow = false
        addChildNode(housing)

        leverPivot.position = SCNVector3(0, top + 0.15, centreZ)
        addChildNode(leverPivot)
        let bar = SCNNode(geometry: SCNBox(width: 2.8, height: 0.1, length: 0.34, chamferRadius: 0.045))
        bar.geometry?.materials = [Self.material(white: 0.16, roughness: 0.32, clearCoat: 0.4)]
        // Grip ridges at each end.
        let ridgeMaterial = Self.material(white: 0.05, roughness: 0.6)
        for side in [-1, 1] as [Float] {
            for step in 0..<4 {
                let ridge = SCNNode(geometry: SCNBox(width: 0.035, height: 0.02, length: 0.26, chamferRadius: 0.008))
                ridge.geometry?.materials = [ridgeMaterial]
                ridge.position = SCNVector3(side * (1.05 + Float(step) * 0.08), 0.055, 0)
                bar.addChildNode(ridge)
            }
        }
        // One node (two materials) instead of nine: fewer draw calls in both the colour and
        // shadow passes, every frame.
        let lever = bar.flattenedClone()
        lever.name = "clock-lever"
        leverPivot.addChildNode(lever)
    }

    // MARK: Live state

    /// Brings the display, lever, lights and play key up to date. Cheap when nothing changed.
    @MainActor
    func refresh(_ clock: ChessClock, whiteOnLeft: Bool) {
        let now = CACurrentMediaTime()
        let leftSide: ClockSide = whiteOnLeft ? .white : .black
        let left = clock.reading(leftSide, at: now)
        let right = clock.reading(leftSide.other, at: now)
        let selected: ClockSide? = clock.canAdjust ? clock.selected : nil
        // The chosen side blinks only while paused for adjustment, so an idle clock is still.
        let blinkOn = !clock.paused || Int(now * 3) % 2 == 0
        let mode = clock.control.mode
        let face = ClockFaceArt.Face(left: left, right: right, leftSide: leftSide, mode: mode, paused: clock.paused,
                                     selected: selected, blinkOn: blinkOn || selected == nil)
        let key = face.key
        if key != lastFace {
            lastFace = key
            let image = ClockFaceArt.lcd(face)
            lcdMaterial.diffuse.contents = image
            lcdMaterial.emission.contents = image
        }

        // The running side's end of the lever stands up: its player has yet to press.
        var angle: Float = 0
        if clock.flagged == nil, let running = clock.running {
            angle = running == leftSide ? -0.075 : 0.075
        }
        if angle != lastLever {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = lastLever.isNaN ? 0 : 0.11
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeOut)
            leverPivot.eulerAngles.z = angle
            SCNTransaction.commit()
            lastLever = angle
        }

        let lights = [left.running && !clock.paused, right.running && !clock.paused]
        if lights != lastLights {
            lastLights = lights
            for (led, on) in zip(leds, lights) { led.geometry?.materials = [Self.lightMaterial(on: on)] }
        }

        if clock.isTicking != lastTicking, let play = keys[.play], let box = play.geometry as? SCNBox {
            lastTicking = clock.isTicking
            var materials = box.materials
            materials[0] = Self.keyMaterial(clock.isTicking ? "pause.fill" : "play.fill", width: box.width)
            box.materials = materials
        }
    }

    /// Which part a hit landed on, and on which half of the clock.
    func part(for hit: SCNHitTestResult) -> TableClockPart? {
        let local = simdConvertPosition(hit.simdWorldCoordinates, from: nil)
        let left = local.x < 0
        var node: SCNNode? = hit.node
        while let current = node, current !== self {
            switch current.name {
            case "clock-lever": return .lever(left: left)
            case "clock-lcd": return .display(left: left)
            case "clock-key": return keys.first { $0.value === current }?.key
            default: node = current.parent
            }
        }
        // Anywhere else on the body works the lever, as slapping the top of a clock does.
        return node === self ? .lever(left: left) : nil
    }

    /// Visible key travel.
    func press(_ part: TableClockPart) {
        guard let key = keys[part] else { return }
        key.removeAllActions()
        key.position.z = 0.03
        key.runAction(.sequence([SCNAction.moveBy(x: 0, y: 0, z: -0.025, duration: 0.05),
                                 SCNAction.moveBy(x: 0, y: 0, z: 0.025, duration: 0.09)]))
    }

    // MARK: Materials

    private static func material(white: CGFloat, roughness: CGFloat, clearCoat: CGFloat = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = UIColor(white: white, alpha: 1)
        material.roughness.contents = roughness
        material.metalness.contents = 0.0
        if clearCoat > 0 {
            material.clearCoat.contents = clearCoat
            material.clearCoatRoughness.contents = 0.25
        }
        return material
    }

    private static func lightMaterial(on: Bool) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = on ? UIColor(red: 1, green: 0.55, blue: 0.1, alpha: 1) : UIColor(white: 0.12, alpha: 1)
        material.emission.contents = on ? UIColor(red: 1, green: 0.62, blue: 0.18, alpha: 1) : UIColor.black
        material.emission.intensity = on ? 2.2 : 0
        material.roughness.contents = 0.2
        return material
    }

    private static func keyMaterial(_ symbol: String, width: CGFloat) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = ClockFaceArt.key(symbol, aspect: width / 0.2)
        material.roughness.contents = 0.85
        return material
    }
}

// MARK: - Textures

/// Draws the clock's LCD, key caps and brand strip for the 3D model.
enum ClockFaceArt {
    struct Face {
        var left: ClockReading
        var right: ClockReading
        var leftSide: ClockSide
        var mode: ClockMode
        var paused: Bool
        var selected: ClockSide?
        var blinkOn: Bool

        /// Changes only when something visible changes.
        var key: String {
            func part(_ reading: ClockReading) -> String {
                "\(ClockLCD.format(reading))/\(ClockLCD.footer(reading, mode: mode))/\(reading.moves)/\(reading.flagged)/\(reading.running)"
            }
            return "\(part(left))|\(part(right))|\(paused)|\(String(describing: selected))|\(blinkOn)"
        }
    }

    private static let ink = UIColor(red: 0.07, green: 0.09, blue: 0.07, alpha: 1)
    private static let size = CGSize(width: 1024, height: 264)

    static func lcd(_ face: Face) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            let bounds = CGRect(origin: .zero, size: size)
            // Liquid crystal, slightly darker towards the foot.
            let colors = [UIColor(red: 0.72, green: 0.76, blue: 0.66, alpha: 1).cgColor,
                          UIColor(red: 0.59, green: 0.64, blue: 0.54, alpha: 1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            // Recess shadow along the edges.
            context.setStrokeColor(UIColor.black.withAlphaComponent(0.22).cgColor)
            context.setLineWidth(14)
            context.stroke(bounds.insetBy(dx: 7, dy: 7))
            // Divider.
            context.setFillColor(ink.withAlphaComponent(0.18).cgColor)
            context.fill(CGRect(x: size.width / 2 - 1.5, y: 30, width: 3, height: size.height - 60))

            half(face.left, side: face.leftSide, face: face, in: CGRect(x: 0, y: 0, width: size.width / 2, height: size.height), context)
            half(face.right, side: face.leftSide.other, face: face,
                 in: CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height), context)
        }
    }

    private static func half(_ reading: ClockReading, side: ClockSide, face: Face, in rect: CGRect, _ context: CGContext) {
        let inset: CGFloat = 30
        // Colour pip and move counter.
        let pip = CGRect(x: rect.minX + inset, y: 26, width: 20, height: 20)
        context.setFillColor((side == .white ? UIColor.white : UIColor.black).cgColor)
        context.fillEllipse(in: pip)
        context.setStrokeColor(ink.withAlphaComponent(0.7).cgColor)
        context.setLineWidth(1.5)
        context.strokeEllipse(in: pip)
        text("MOVE \(reading.moves)", at: CGPoint(x: pip.maxX + 12, y: 22), size: 24)
        if reading.flagged {
            symbol("flag.fill", in: CGRect(x: rect.maxX - inset - 30, y: 20, width: 30, height: 30))
        } else if face.paused && reading.running {
            text("II", at: CGPoint(x: rect.maxX - inset - 26, y: 20), size: 28)
        }

        let selected = face.selected == side
        if !(selected && !face.blinkOn) {
            digits(ClockLCD.format(reading), right: rect.maxX - inset, top: 62, height: 140, context)
        }
        text(ClockLCD.footer(reading, mode: face.mode), at: CGPoint(x: rect.minX + inset, y: 214), size: 22)
        if selected {
            symbol("triangle.fill", in: CGRect(x: rect.maxX - inset - 22, y: 216, width: 22, height: 20))
        }
    }

    private static func text(_ string: String, at point: CGPoint, size: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: size, weight: .bold),
            .foregroundColor: ink.withAlphaComponent(0.85),
        ]
        (string as NSString).draw(at: point, withAttributes: attributes)
    }

    private static func symbol(_ name: String, in rect: CGRect) {
        let configuration = UIImage.SymbolConfiguration(pointSize: rect.height, weight: .bold)
        UIImage(systemName: name, withConfiguration: configuration)?
            .withTintColor(ink, renderingMode: .alwaysOriginal)
            .draw(in: rect)
    }

    // MARK: Seven segments

    private static let segmentsFor: [Character: Set<Character>] = [
        "0": ["a", "b", "c", "d", "e", "f"], "1": ["b", "c"], "2": ["a", "b", "g", "e", "d"],
        "3": ["a", "b", "g", "c", "d"], "4": ["f", "g", "b", "c"], "5": ["a", "f", "g", "c", "d"],
        "6": ["a", "f", "g", "e", "d", "c"], "7": ["a", "b", "c"], "8": ["a", "b", "c", "d", "e", "f", "g"],
        "9": ["a", "b", "c", "d", "f", "g"],
    ]

    private static func cell(_ character: Character) -> CGFloat {
        switch character {
        case ":": 0.26
        case ".": 0.2
        default: 0.62
        }
    }

    /// Right-aligned seven-segment text, with the faint unlit segments a real LCD shows.
    private static func digits(_ string: String, right: CGFloat, top: CGFloat, height h: CGFloat, _ context: CGContext) {
        let characters = Array(string)
        var x = right - characters.reduce(0) { $0 + cell($1) } * h
        for character in characters {
            let origin = x
            func point(_ px: CGFloat, _ py: CGFloat) -> CGPoint {
                CGPoint(x: origin + (px + (1 - py) * 0.07) * h, y: top + py * h)
            }
            switch character {
            case ":":
                context.setFillColor(ink.cgColor)
                for y in [0.32, 0.70] as [CGFloat] {
                    let p = point(0.08, y)
                    context.fillEllipse(in: CGRect(x: p.x, y: p.y, width: h * 0.1, height: h * 0.1))
                }
            case ".":
                context.setFillColor(ink.cgColor)
                let p = point(0.04, 0.88)
                context.fillEllipse(in: CGRect(x: p.x, y: p.y, width: h * 0.1, height: h * 0.1))
            default:
                let on = segmentsFor[character] ?? []
                for (name, path) in segments(point) {
                    context.addPath(path)
                    context.setFillColor((on.contains(name) ? ink : ink.withAlphaComponent(0.07)).cgColor)
                    context.fillPath()
                }
            }
            x += cell(character) * h
        }
    }

    private static func segments(_ point: (CGFloat, CGFloat) -> CGPoint) -> [(Character, CGPath)] {
        let w: CGFloat = 0.5, t: CGFloat = 0.11, g: CGFloat = 0.014
        func polygon(_ points: [CGPoint]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: points)
            path.closeSubpath()
            return path
        }
        func horizontal(_ y: CGFloat) -> CGPath {
            let x0 = t / 2 + g, x1 = w - t / 2 - g
            return polygon([point(x0, y), point(x0 + t / 2, y - t / 2), point(x1 - t / 2, y - t / 2),
                            point(x1, y), point(x1 - t / 2, y + t / 2), point(x0 + t / 2, y + t / 2)])
        }
        func vertical(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat) -> CGPath {
            polygon([point(x, y0), point(x + t / 2, y0 + t / 2), point(x + t / 2, y1 - t / 2),
                     point(x, y1), point(x - t / 2, y1 - t / 2), point(x - t / 2, y0 + t / 2)])
        }
        let top = t / 2 + g, middle: CGFloat = 0.5, bottom = 1 - t / 2 - g
        return [
            ("a", horizontal(t / 2)), ("g", horizontal(middle)), ("d", horizontal(1 - t / 2)),
            ("f", vertical(t / 2, top, middle - g)), ("b", vertical(w - t / 2, top, middle - g)),
            ("e", vertical(t / 2, middle + g, bottom)), ("c", vertical(w - t / 2, middle + g, bottom)),
        ]
    }

    // MARK: Caps and lettering

    /// A rubber key cap with a light printed symbol.
    static func key(_ symbol: String, aspect: CGFloat) -> UIImage {
        let size = CGSize(width: 96 * aspect, height: 96)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            UIColor(white: 0.08, alpha: 1).setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
            let configuration = UIImage.SymbolConfiguration(pointSize: 44, weight: .heavy)
            if let image = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(UIColor(white: 0.82, alpha: 1), renderingMode: .alwaysOriginal) {
                let fit = min(52 / image.size.height, (size.width - 20) / image.size.width)
                let drawn = CGSize(width: image.size.width * fit, height: image.size.height * fit)
                image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                                      width: drawn.width, height: drawn.height))
            }
        }
    }

    /// Silk-screened lettering above the display.
    static func brand() -> UIImage {
        let size = CGSize(width: 900, height: 60)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 40, weight: .heavy),
                .kern: 9,
                .foregroundColor: UIColor(white: 1, alpha: 0.42),
                .paragraphStyle: paragraph,
            ]
            ("VIENNA CHESS · TOURNAMENT" as NSString).draw(in: CGRect(x: 0, y: 6, width: size.width, height: 50),
                                                       withAttributes: attributes)
        }
    }
}
