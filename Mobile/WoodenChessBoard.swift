import ModelIO
import SceneKit
import SceneKit.ModelIO
import SwiftUI
import UIKit
import simd

/// Everything the board needs to draw one position, independent of where it came from
/// (live game or analysis replay).
struct BoardState: Equatable {
    var squares: [UInt8]
    var selectedSquare: Int? = nil
    var destinations: Set<Int> = []
    var hint: ChessMove? = nil
    var lastMove: ChessMove? = nil
    var inCheck = false
    var whiteToMove = true
}

extension ChessGame {
    var boardState: BoardState {
        BoardState(squares: squares, selectedSquare: selectedSquare, destinations: destinations, hint: hint,
                   lastMove: lastMove, inCheck: inCheck, whiteToMove: whiteToMove)
    }
}

struct WoodenChessBoard: UIViewRepresentable {
    @ObservedObject var game: ChessGame
    let flipped: Bool
    let coordinates: Bool

    func makeUIView(context: Context) -> WoodenBoardScene {
        WoodenBoardScene()
    }

    func updateUIView(_ view: WoodenBoardScene, context: Context) {
        view.onTap = { game.tap($0) }
        view.onDrag = { game.drag(from: $0, to: $1) }
        view.update(state: game.boardState, flipped: flipped, coordinates: coordinates)
    }
}

final class WoodenBoardScene: SCNView {
    private static let squareHeight: Float = 0.012
    private static let minimum = CGFloat(4.625)
    private let board = SCNNode()
    private let cameraNode = SCNNode()
    private let labelsNode = SCNNode()
    private var pieces: [SCNNode?] = Array(repeating: nil, count: 64)
    private var pieceCodes: [UInt8] = Array(repeating: 0, count: 64)
    private var marks: [SCNNode] = []
    private var boardSquares: [BoardSquareElement] = []
    private var originalGeometry: [UInt8: SCNGeometry] = [:]
    private var styledGeometry: [UInt8: SCNGeometry] = [:]
    private var flipped = false
    private var dragSource: Int?
    private var frameNodes: [SCNNode] = []
    private var tileNodes: [SCNNode] = []
    private var classicLights: [SCNNode] = []
    private var lastState: BoardState?
    private var lastCoordinates = true

    // Analysis mode
    private var lightRig: AnalysisLightRig?
    private let tabletop = SCNNode()
    private let playingSurface = SCNNode()
    private var pieceMaterials: (light: SCNMaterial, dark: SCNMaterial)?
    private(set) var appliedTheme: AnalysisMaterialTheme?
    /// Receives piece landings, captures and felt slides (analysis only).
    var foley: TabletopFoley? {
        didSet { lightRig?.foley = foley }
    }
    private let tray = SCNNode()
    private var trayFloor: SCNNode?
    private var trayWalls: [SCNNode] = []
    /// Captured pieces in the tray by code: [0] taken by White, [1] taken by Black.
    /// Engine-line ghosts and X-ray filaments (analysis only).
    private let ghostLayer = SCNNode()
    private let threadLayer = SCNNode()
    private var ghostKey = ""
    private var xrayToken = 0
    private var trayPieces: [[UInt8: [SCNNode]]] = [[:], [:]]
    /// Where the board should appear inside this view. Nil frames the board to fill a square view.
    var boardRect: CGRect? {
        didSet { if oldValue != boardRect { updateCamera() } }
    }

    var onTap: ((Int) -> Void)?
    var onDrag: ((Int, Int) -> Void)?

    init() {
        super.init(frame: .zero, options: nil)
        let scene = SCNScene()
        self.scene = scene
        backgroundColor = .clear
        isOpaque = false
        layer.isOpaque = false
        antialiasingMode = .multisampling4X
        autoenablesDefaultLighting = false
        preferredFramesPerSecond = 30
        accessibilityLabel = "Chessboard"
        scene.rootNode.addChildNode(board)
        scene.rootNode.addChildNode(cameraNode)
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = 33
        cameraNode.camera?.zNear = 0.1
        cameraNode.camera?.zFar = 120
        pointOfView = cameraNode
        makeMaterialsAndModels()
        makeBoard()
        makeLighting(in: scene)
        for square in 0..<64 {
            let element = BoardSquareElement(accessibilityContainer: self)
            element.accessibilityIdentifier = "square-\(ChessMove.name(of: square))"
            element.accessibilityTraits = .button
            element.action = { [weak self] in
                self?.onTap?(square)
            }
            boardSquares.append(element)
        }
        updateCamera()
        accessibilityElements = (0..<64).map { boardSquares[Self.readingOrder($0, flipped: false)] }

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        tap.require(toFail: pan)
        addGestureRecognizer(tap)
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateCamera()
    }

    /// `animated` slides changed pieces from where they were (analysis single steps only).
    func update(state game: BoardState, flipped: Bool, coordinates: Bool, animated: Bool = false) {
        let animate = animated && lightRig != nil && lastState != nil
        lastState = game
        lastCoordinates = coordinates
        if self.flipped != flipped {
            self.flipped = flipped
            lightRig?.setFlipped(flipped)
            accessibilityElements = (0..<64).map { boardSquares[Self.readingOrder($0, flipped: flipped)] }
            updateCamera()
        }
        labelsNode.isHidden = !coordinates
        let destinations = game.destinations
        var departed: [Int: (node: SCNNode, code: UInt8)] = [:]
        var arrived: [Int] = []
        for index in 0..<64 {
            let code = game.squares[index] & 15
            if code != pieceCodes[index] {
                if animate, let old = pieces[index] {
                    departed[index] = (old, pieceCodes[index])
                } else {
                    pieces[index]?.removeFromParentNode()
                }
                pieces[index] = makePiece(code, at: index)
                if let node = pieces[index] {
                    board.addChildNode(node)
                    if animate { arrived.append(index) }
                }
                pieceCodes[index] = code
            }
            let piece = ChessPiece(code)
            let coordinate = ChessMove.name(of: index)
            let selected = game.selectedSquare == index
            let destination = destinations.contains(index)
            let hint = game.hint?.source == index || game.hint?.destination == index
            let last = game.lastMove?.source == index || game.lastMove?.destination == index
            let check = game.inCheck && piece?.type == 1 && piece?.white == game.whiteToMove
            let mark: UIColor?
            switch (selected, hint, check, last, destination) {
            case (true, _, _, _, _): mark = UIColor(red: 0.96, green: 0.75, blue: 0.31, alpha: 0.65)
            case (_, true, _, _, _): mark = UIColor(red: 0.98, green: 0.75, blue: 0.22, alpha: 0.62)
            case (_, _, true, _, _): mark = UIColor(red: 0.78, green: 0.19, blue: 0.12, alpha: 0.66)
            case (_, _, _, true, _): mark = UIColor(red: 0.94, green: 0.75, blue: 0.42, alpha: 0.31)
            case (_, _, _, _, true): mark = UIColor(red: 0.94, green: 0.84, blue: 0.55, alpha: 0.62)
            default: mark = nil
            }
            let marker = marks[index]
            marker.isHidden = mark == nil
            if let mark {
                marker.geometry?.firstMaterial?.diffuse.contents = mark
                marker.scale = selected || hint || check || last
                    ? SCNVector3(2.9, 1, 2.9) : SCNVector3(1, 1, 1)
            }

            let element = boardSquares[index]
            element.accessibilityLabel = piece.map { "\(coordinate), \($0.white ? "White" : "Black") \($0.name)" }
                ?? "\(coordinate), empty"
            element.accessibilityValue = selected ? "Selected"
                : destination ? "Legal destination" : hint ? "Suggested move" : nil
        }
        if lightRig != nil {
            let arrival = animate ? choreograph(departed: departed, arrived: arrived) : nil
            updateTray(squares: game.squares, dropDelay: arrival)
        }
    }

    private static func readingOrder(_ index: Int, flipped: Bool) -> Int {
        let row = index / 8
        let column = index % 8
        return flipped ? row * 8 + 7 - column : (7 - row) * 8 + column
    }

    private static func center(_ index: Int) -> SCNVector3 {
        SCNVector3(Float(index % 8) - 3.5, 0, 3.5 - Float(index / 8))
    }

    private func updateCamera() {
        let distance: Float = 18.9
        let elevation: Float = .pi / 3
        let cameraOffset = distance * cos(elevation)
        cameraNode.position = SCNVector3(0, distance * sin(elevation), flipped ? -cameraOffset : cameraOffset)
        // Explicit world-up: look(at:) alone keeps the current up vector and rolls the view 180° after a flip.
        cameraNode.look(at: SCNVector3(0, 0.20, 0), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        cameraNode.camera?.fieldOfView = 33
        guard !bounds.isEmpty else { return }
        if let boardRect, boardRect.height > 1 {
            // Widen the lens so the board keeps the size it would have in a square view of
            // `boardRect`, then slide the camera parallel to the image plane to place it.
            var tanHalf = tan(Float(33.0 * .pi / 360.0)) * Float(bounds.height / boardRect.height)
            var shift = SIMD3<Float>(0, 0, 0)
            if lightRig != nil {
                // The analysis tabletop also frames the capture tray off the board's right edge:
                // widen the lens if `boardRect` is too narrow, and centre board plus tray.
                let extent = Self.tabletopExtent
                let needed = boardRect.height * 0.95 * CGFloat((extent.upperBound - extent.lowerBound) / 9.25)
                if needed > boardRect.width { tanHalf *= Float(needed / boardRect.width) }
                shift.x = (extent.lowerBound + extent.upperBound) / 2
            }
            cameraNode.camera?.fieldOfView = CGFloat(2 * atan(tanHalf) * 180 / .pi)
            let pointsToWorld = tanHalf * distance / Float(bounds.height / 2)
            let dx = Float(boardRect.midX - bounds.midX) * pointsToWorld
            let dy = Float(boardRect.midY - bounds.midY) * pointsToWorld
            cameraNode.simdPosition += -cameraNode.simdWorldRight * dx + cameraNode.simdWorldUp * dy + shift
        }
        for square in 0..<64 {
            let rect = projectedFrame(for: square)
            boardSquares[square].accessibilityFrameInContainerSpace = rect
        }
    }

    /// Projects a point in board space through the camera's *model* state. `projectPoint`
    /// uses the presentation state, which lags until the next frame, so frames computed
    /// right after `updateCamera()` moved the camera came out degenerate.
    private func modelProjection(of point: SIMD3<Float>) -> CGPoint {
        let world = board.simdWorldTransform * SIMD4(point, 1)
        let eye = cameraNode.simdWorldTransform.inverse * world
        let depth = max(-eye.z, 0.0001)
        let fov = Float(cameraNode.camera?.fieldOfView ?? 33) * .pi / 180
        let tanHalf = tan(fov / 2)
        let width = Float(bounds.width), height = Float(bounds.height)
        let vertical = cameraNode.camera?.projectionDirection != .horizontal
        let scale = vertical ? height / 2 / tanHalf : width / 2 / tanHalf
        return CGPoint(x: CGFloat(width / 2 + eye.x / depth * scale),
                       y: CGFloat(height / 2 - eye.y / depth * scale))
    }

    private func projectedFrame(for square: Int) -> CGRect {
        let center = Self.center(square)
        let corners = [-0.48 as Float, 0.48].flatMap { x in
            [-0.48 as Float, 0.48].map { z in
                modelProjection(of: SIMD3(center.x + x, Self.squareHeight, center.z + z))
            }
        }
        let left = corners.map(\.x).min() ?? 0
        let right = corners.map(\.x).max() ?? 0
        let top = corners.map(\.y).min() ?? 0
        let bottom = corners.map(\.y).max() ?? 0
        return CGRect(x: CGFloat(left), y: CGFloat(top), width: CGFloat(right - left), height: CGFloat(bottom - top))
    }

    private func makeMaterialsAndModels() {
        for (index, name) in ["king", "queen", "bishop", "knight", "rook", "pawn"].enumerated() {
            guard let url = Bundle.main.url(forResource: name, withExtension: "usdc", subdirectory: "Meshes"),
                  let mesh = MDLAsset(url: url).childObjects(of: MDLMesh.self).first as? MDLMesh
            else { continue }
            originalGeometry[UInt8(index + 1)] = SCNGeometry(mdlMesh: mesh)
        }
    }

    private func wood(_ name: String, fallback: UIColor, shine: CGFloat = 0.2) -> SCNMaterial {
        let material = SCNMaterial()
        let texture = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Wood")
            .flatMap { UIImage(contentsOfFile: $0.path) }
        material.diffuse.contents = texture ?? fallback
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 4
        material.lightingModel = .blinn
        material.specular.contents = UIColor(white: shine, alpha: 1)
        material.shininess = 0.24
        return material
    }

    private func makeBoard() {
        let maple = wood("WhiteBoard", fallback: UIColor(red: 0.74, green: 0.54, blue: 0.30, alpha: 1))
        let redwood = wood("BlackBoard", fallback: UIColor(red: 0.41, green: 0.16, blue: 0.12, alpha: 1))
        let oak = wood("Border", fallback: UIColor(red: 0.49, green: 0.29, blue: 0.12, alpha: 1))
        let edge = SCNBox(width: Self.minimum * 2, height: 0.42,
                          length: Self.minimum * 2, chamferRadius: 0.04)
        edge.materials = [oak]
        let base = SCNNode(geometry: edge)
        base.position.y = -0.21
        board.addChildNode(base)
        frameNodes.append(base)

        for (length, width, x, z, rotated) in [
            (9.22, 0.61, 0.0, -4.31, false), (9.22, 0.61, 0.0, 4.31, false),
            (8.0, 0.61, -4.31, 0.0, true), (8.0, 0.61, 4.31, 0.0, true)
        ] {
            let rail = SCNBox(width: length, height: 0.10, length: width, chamferRadius: 0.03)
            rail.materials = [oak]
            let node = SCNNode(geometry: rail)
            node.position = SCNVector3(Float(x), -0.036, Float(z))
            if rotated { node.eulerAngles.y = .pi / 2 }
            board.addChildNode(node)
            frameNodes.append(node)
        }

        for index in 0..<64 {
            let center = Self.center(index)
            let tile = SCNPlane(width: 1.002, height: 1.002)
            tile.firstMaterial = (index / 8 + index % 8).isMultiple(of: 2) ? redwood : maple
            let square = SCNNode(geometry: tile)
            square.name = "tile-\(index)"
            square.position = SCNVector3(center.x, Self.squareHeight, center.z)
            square.eulerAngles.x = -.pi / 2
            square.castsShadow = false
            board.addChildNode(square)
            tileNodes.append(square)

            let disk = SCNPlane(width: 0.28, height: 0.28)
            disk.firstMaterial = SCNMaterial()
            disk.firstMaterial?.lightingModel = .constant
            disk.firstMaterial?.writesToDepthBuffer = false
            let marker = SCNNode(geometry: disk)
            marker.position = SCNVector3(center.x, 0.022, center.z)
            marker.eulerAngles.x = -.pi / 2
            marker.isHidden = true
            marker.castsShadow = false
            marker.renderingOrder = 2
            board.addChildNode(marker)
            marks.append(marker)
        }
        board.addChildNode(labelsNode)
        for index in 0..<8 {
            let letter = String(Array("ABCDEFGH")[index])
            let number = String(index + 1)
            addLabel(letter, x: Float(index) - 3.5, z: 4.33, opposite: false)
            addLabel(letter, x: Float(index) - 3.5, z: -4.33, opposite: true)
            addLabel(number, x: -4.32, z: 3.5 - Float(index), opposite: false)
            addLabel(number, x: 4.32, z: 3.5 - Float(index), opposite: true)
        }
    }

    private func addLabel(_ string: String, x: Float, z: Float, opposite: Bool) {
        let text = SCNText(string: string, extrusionDepth: 0.0)
        text.font = .systemFont(ofSize: 1, weight: .medium)
        text.flatness = 0.1
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = UIColor(red: 0.88, green: 0.68, blue: 0.47, alpha: 0.68)
        text.firstMaterial = material
        let label = SCNNode(geometry: text)
        let (min, max) = label.boundingBox
        label.pivot = SCNMatrix4MakeTranslation((min.x + max.x) / 2, (min.y + max.y) / 2, 0)
        label.scale = SCNVector3(0.40, 0.40, 0.40)
        label.simdOrientation = simd_quatf(angle: -Float.pi / 2, axis: SIMD3<Float>(1, 0, 0))
            * simd_quatf(angle: opposite ? Float.pi : 0, axis: SIMD3<Float>(0, 0, 1))
        label.position = SCNVector3(x, 0.03, z)
        label.castsShadow = false
        labelsNode.addChildNode(label)
    }

    private func makePiece(_ code: UInt8, at index: Int) -> SCNNode? {
        guard let piece = ChessPiece(code) else { return nil }
        let geometry: SCNGeometry
        if let pieceMaterials, let raw = originalGeometry[piece.type], styledGeometry[code] == nil,
           let styled = raw.copy() as? SCNGeometry {
            styled.materials = [piece.white ? pieceMaterials.light : pieceMaterials.dark]
            styledGeometry[code] = styled
        }
        if let cached = styledGeometry[code] {
            geometry = cached
        } else {
            guard let raw = originalGeometry[piece.type], let styled = raw.copy() as? SCNGeometry
            else { return nil }
            let fallback = piece.white ? UIColor(red: 0.72, green: 0.43, blue: 0.15, alpha: 1)
                : UIColor(red: 0.20, green: 0.105, blue: 0.07, alpha: 1)
            styled.materials = [wood(piece.white ? "WhitePiece" : "BlackPiece", fallback: fallback, shine: 0.32)]
            styledGeometry[code] = styled
            geometry = styled
        }
        let node = SCNNode(geometry: geometry)
        node.name = "piece-\(index)"
        let center = Self.center(index)
        node.position = SCNVector3(center.x, 0.025, center.z)
        node.scale = SCNVector3(0.1, 0.1, 0.1)
        if !piece.white, piece.type == 4 { node.eulerAngles.y = .pi }
        return node
    }

    private func makeLighting(in scene: SCNScene) {
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 620
        ambient.light?.color = UIColor(white: 0.93, alpha: 1)
        scene.rootNode.addChildNode(ambient)
        classicLights.append(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 890
        key.light?.castsShadow = true
        key.light?.shadowMode = .deferred
        key.light?.shadowMapSize = CGSize(width: 1024, height: 1024)
        key.light?.shadowSampleCount = 8
        key.light?.shadowRadius = 2
        key.light?.shadowColor = UIColor(white: 0.025, alpha: 0.45)
        key.light?.orthographicScale = 7
        key.position = SCNVector3(-4, 13, 7)
        key.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(key)
        classicLights.append(key)
    }

    private func square(at point: CGPoint, preferringPieces: Bool) -> Int? {
        let hits = hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue,
                                           .ignoreHiddenNodes: true])
        if preferringPieces, let piece = hits.lazy.compactMap({ hit -> Int? in
            guard let name = hit.node.name, name.hasPrefix("piece-") else { return nil }
            return Int(name.dropFirst(6))
        }).first {
            return piece
        }
        return hits.lazy.compactMap { hit -> Int? in
            guard let name = hit.node.name, name.hasPrefix("tile-") else { return nil }
            return Int(name.dropFirst(5))
        }.first
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if let square = square(at: gesture.location(in: self), preferringPieces: true) {
            onTap?(square)
        }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            let translation = gesture.translation(in: self)
            dragSource = square(at: CGPoint(x: point.x - translation.x, y: point.y - translation.y),
                                preferringPieces: true)
        case .ended:
            defer { dragSource = nil }
            if let source = dragSource, let destination = square(at: point, preferringPieces: false) {
                onDrag?(source, destination)
            }
        case .failed, .cancelled:
            dragSource = nil
        default:
            break
        }
    }
}

// MARK: - Analysis tabletop

extension WoodenBoardScene {
    /// Switches this board to the analysis tabletop: gyro-driven study lamp, physically based
    /// lighting, continuous rendering at the display's full refresh rate.
    func enableAnalysis() {
        guard lightRig == nil, let scene else { return }
        let rig = AnalysisLightRig()
        lightRig = rig
        rig.setFlipped(flipped)
        delegate = rig
        classicLights.forEach { $0.removeFromParentNode() }
        scene.rootNode.addChildNode(rig.lamp)
        scene.rootNode.addChildNode(rig.fill)

        preferredFramesPerSecond = 120
        rendersContinuously = true
        isOpaque = true
        layer.isOpaque = true
        if let camera = cameraNode.camera {
            camera.wantsHDR = true
            camera.wantsExposureAdaptation = false
            camera.exposureOffset = 0
            camera.vignettingIntensity = 0.55
            camera.vignettingPower = 0.9
            camera.bloomIntensity = 0.12
            camera.bloomThreshold = 1.1
            camera.bloomBlurRadius = 6
            camera.zFar = 160
        }

        let table = SCNPlane(width: 140, height: 140)
        tabletop.geometry = table
        tabletop.eulerAngles.x = -.pi / 2
        tabletop.position = SCNVector3(0, -0.42, 0)
        tabletop.castsShadow = false
        tabletop.isHidden = true
        scene.rootNode.addChildNode(tabletop)

        let surface = SCNPlane(width: 8, height: 8)
        playingSurface.geometry = surface
        playingSurface.eulerAngles.x = -.pi / 2
        playingSurface.position = SCNVector3(0, Self.surfaceHeight, 0)
        playingSurface.castsShadow = false
        playingSurface.isHidden = true
        board.addChildNode(playingSurface)
        buildTray()
        installXRayGesture()
        rig.foley = foley
        updateCamera()
    }

    private static var surfaceHeight: Float { 0.012 }

    /// Applies a baked theme to the table, frame, board and pieces.
    func apply(_ materials: AnalysisSceneMaterials) {
        guard lightRig != nil else { return }
        appliedTheme = materials.theme
        backgroundColor = materials.theme.backdrop
        scene?.lightingEnvironment.contents = materials.environment
        scene?.lightingEnvironment.intensity = materials.theme == .neroMarble ? 1.1 : 0.8
        lightRig?.configure(materials: materials.dynamic, lampIntensity: materials.theme.lampIntensity)

        tabletop.geometry?.materials = [materials.table]
        tabletop.isHidden = false
        playingSurface.geometry?.materials = [materials.board]
        playingSurface.isHidden = false
        for node in frameNodes { node.geometry?.materials = [materials.frame] }
        for node in trayWalls { node.geometry?.materials = [materials.frame] }
        trayFloor?.geometry?.materials = [materials.trayLining]
        tray.isHidden = false
        for side in trayPieces { side.values.joined().forEach { $0.removeFromParentNode() } }
        trayPieces = [[:], [:]]
        // Keep the 64 tiles for hit-testing and accessibility, but stop drawing them.
        let invisible = SCNMaterial()
        invisible.colorBufferWriteMask = []
        invisible.writesToDepthBuffer = false
        for node in tileNodes { node.geometry?.materials = [invisible] }

        pieceMaterials = (materials.lightPieces, materials.darkPieces)
        styledGeometry.removeAll()
        for index in 0..<64 {
            pieces[index]?.removeFromParentNode()
            pieces[index] = nil
            pieceCodes[index] = 0
        }
        if let lastState { update(state: lastState, flipped: flipped, coordinates: lastCoordinates) }
    }
}

// MARK: - Analysis motion and the captured-piece tray

extension WoodenBoardScene {
    /// World-space x range the analysis camera keeps in view: board frame plus tray.
    fileprivate static let tabletopExtent: ClosedRange<Float> = -4.75...7.2

    private static let trayCenterX: Float = 5.95
    private static let trayInnerWidth: Float = 1.5
    private static let trayInnerLength: Float = 8.6
    private static let trayWall: Float = 0.14
    private static let trayDepth: Float = 0.3
    private static let trayFloorTop: Float = 0.05
    private static let trayPieceScale: Float = 0.075
    private static let tableTop: Float = -0.42

    private static func restingPosition(_ square: Int) -> SIMD3<Float> {
        let center = center(square)
        return SIMD3(center.x, 0.025, center.z)
    }

    /// -1 (screen left) … 1 (screen right) for a square's file.
    private func pan(for square: Int) -> Float {
        let x = Float(square % 8) / 7 * 2 - 1
        return flipped ? -x : x
    }

    private var trayPan: Float { flipped ? -0.85 : 0.85 }

    /// Animates one ply: matched pieces slide (knights hop) from where they were; pieces
    /// with no destination are captured into the tray; pieces with no origin fade in.
    /// Returns when the last mover arrives, which is when captures happen.
    fileprivate func choreograph(departed: [Int: (node: SCNNode, code: UInt8)], arrived: [Int]) -> TimeInterval {
        var leftovers = departed
        var pairs: [(from: Int, to: Int)] = []
        var unmatched: [Int] = []
        for square in arrived {
            if let from = leftovers.first(where: { $0.value.code == pieceCodes[square] })?.key {
                pairs.append((from, square))
                leftovers[from] = nil
            } else {
                unmatched.append(square)
            }
        }
        // A promotion (or taking one back) changes the code: pair by colour instead.
        unmatched = unmatched.filter { square in
            let white = ChessPiece(pieceCodes[square])?.white
            guard let from = leftovers.first(where: { ChessPiece($0.value.code)?.white == white })?.key else { return true }
            pairs.append((from, square))
            leftovers[from] = nil
            return false
        }

        // Action blocks run on SceneKit's render thread: capture thread-safe values only.
        let rig = lightRig
        let sink = foley
        var arrival: TimeInterval = 0
        for (order, pair) in pairs.enumerated() {
            guard let node = pieces[pair.to], let piece = ChessPiece(pieceCodes[pair.to]) else { continue }
            departed[pair.from]?.node.removeFromParentNode()
            let start = Self.restingPosition(pair.from)
            let end = Self.restingPosition(pair.to)
            let duration = min(0.16 + 0.045 * Double(simd_distance(start, end)), 0.42)
            let delay = Double(order) * 0.06
            let knight = piece.type == 4
            node.simdPosition = start
            let travel: SCNAction
            if knight {
                // Knights hop rather than slide.
                travel = .customAction(duration: duration) { node, elapsed in
                    let t = Float(min(Double(elapsed) / duration, 1))
                    let eased = t * t * (3 - 2 * t)
                    node.simdPosition = simd_mix(start, end, SIMD3(repeating: eased))
                        + SIMD3(0, sin(.pi * t) * 0.55, 0)
                }
            } else {
                travel = .move(to: SCNVector3(end), duration: duration)
                travel.timingMode = .easeInEaseOut
            }
            let landingPan = pan(for: pair.to)
            let type = piece.type
            node.runAction(.sequence([
                .wait(duration: delay),
                .run { node in if !knight { rig?.track(node) } },
                travel,
                .run { node in
                    rig?.untrack(node)
                    sink?.pieceLanded(type: type, pan: landingPan)
                },
            ]), forKey: "move")
            arrival = max(arrival, delay + duration)
        }

        // Victims stay put until struck, then leave the board for the tray.
        for (index, (square, victim)) in leftovers.enumerated() {
            let pan = pan(for: square)
            let trayPan = trayPan
            victim.node.runAction(.sequence([
                .wait(duration: arrival),
                .run { _ in
                    guard index == 0 else { return }
                    sink?.pieceCaptured(pan: pan, trayPan: trayPan, trayDelay: AnalysisFoley.trayDelay)
                },
                .fadeOut(duration: 0.06),
                .removeFromParentNode(),
            ]))
        }
        // Pieces returning from the tray (or dropped from hand) fade in.
        for square in unmatched {
            guard let node = pieces[square] else { continue }
            node.opacity = 0
            node.runAction(.sequence([.wait(duration: arrival * 0.6), .fadeIn(duration: 0.15)]))
        }
        return arrival
    }

    fileprivate func buildTray() {
        tray.name = "capture-tray"
        tray.position = SCNVector3(Self.trayCenterX, Self.tableTop, 0)
        tray.isHidden = true
        let width = Self.trayInnerWidth, length = Self.trayInnerLength
        let wall = Self.trayWall, depth = Self.trayDepth

        let floor = SCNNode(geometry: SCNBox(width: CGFloat(width), height: CGFloat(Self.trayFloorTop),
                                             length: CGFloat(length), chamferRadius: 0))
        floor.position.y = Self.trayFloorTop / 2
        tray.addChildNode(floor)
        trayFloor = floor

        var walls: [(SCNBox, SIMD3<Float>)] = []
        for sign in [Float(-1), 1] {
            walls.append((SCNBox(width: CGFloat(wall), height: CGFloat(depth), length: CGFloat(length + wall * 2),
                                 chamferRadius: 0.025),
                          SIMD3(sign * (width + wall) / 2, depth / 2, 0)))
            walls.append((SCNBox(width: CGFloat(width), height: CGFloat(depth), length: CGFloat(wall),
                                 chamferRadius: 0.025),
                          SIMD3(0, depth / 2, sign * (length + wall) / 2)))
        }
        // A low divider between the two players' captures.
        walls.append((SCNBox(width: CGFloat(width), height: CGFloat(depth * 0.55), length: 0.06, chamferRadius: 0.02),
                      SIMD3(0, depth * 0.275, 0)))
        for (box, position) in walls {
            let node = SCNNode(geometry: box)
            node.simdPosition = position
            tray.addChildNode(node)
            trayWalls.append(node)
        }
        board.addChildNode(tray)
    }

    /// Where captured piece `slot` sits. Side 0 (taken by White) fills the half nearer
    /// White, from the outer end inwards, two abreast.
    private static func traySlot(side: Int, slot: Int) -> SIMD3<Float> {
        let row = Float(slot / 2)
        let x: Float = slot.isMultiple(of: 2) ? -0.36 : 0.36
        let z = 4.0 - row * 0.5
        // Stable, small irregularity so the pieces look set down by hand.
        let hash = UInt32(truncatingIfNeeded: (side * 31 + slot) &* 2_654_435_761)
        let jx = Float(hash & 0xFF) / 255 - 0.5, jz = Float((hash >> 8) & 0xFF) / 255 - 0.5
        return SIMD3(x + jx * 0.06, trayFloorTop, (side == 0 ? z : -z) + jz * 0.06)
    }

    private static func trayYaw(side: Int, slot: Int) -> Float {
        let hash = UInt32(truncatingIfNeeded: (side * 17 + slot) &* 2_246_822_519)
        return Float(hash % 360) * .pi / 180
    }

    /// Pieces missing from the board, by side: [0] black pieces White took, [1] white pieces
    /// Black took. Promoted pieces cancel out the pawns they came from.
    static func capturedPieces(_ squares: [UInt8]) -> [[UInt8]] {
        let starting: [UInt8: Int] = [2: 1, 5: 2, 3: 2, 4: 2, 6: 8]
        let order: [UInt8] = [2, 5, 3, 4, 6]
        return [false, true].map { white in
            var counts: [UInt8: Int] = [:]
            for square in squares {
                guard let piece = ChessPiece(square & 15), piece.white == white else { continue }
                counts[piece.type, default: 0] += 1
            }
            let promoted = order.dropLast().reduce(0) { $0 + max((counts[$1] ?? 0) - (starting[$1] ?? 0), 0) }
            return order.flatMap { type -> [UInt8] in
                var missing = max((starting[type] ?? 0) - (counts[type] ?? 0), 0)
                if type == 6 { missing = max(missing - promoted, 0) }
                return Array(repeating: type | (white ? 0 : 8), count: missing)
            }
        }
    }

    /// Brings the tray in line with the position. `dropDelay` animates new arrivals
    /// dropping in after the mover strikes; nil places everything at rest.
    fileprivate func updateTray(squares: [UInt8], dropDelay: TimeInterval?) {
        guard pieceMaterials != nil else { return }
        let captured = Self.capturedPieces(squares)
        for side in 0..<2 {
            var pool = trayPieces[side]
            var placed: [UInt8: [SCNNode]] = [:]
            for (slot, code) in captured[side].enumerated() {
                let target = Self.traySlot(side: side, slot: slot)
                let yaw = Self.trayYaw(side: side, slot: slot)
                if var nodes = pool[code], let node = nodes.popLast() {
                    pool[code] = nodes
                    if dropDelay != nil {
                        let move = SCNAction.move(to: SCNVector3(target), duration: 0.2)
                        move.timingMode = .easeInEaseOut
                        node.runAction(move)
                    } else if !node.hasActions {
                        // Leave a drop that is still in flight alone.
                        node.simdPosition = target
                        node.opacity = 1
                    }
                    placed[code, default: []].append(node)
                } else if let node = makePiece(code, at: 0) {
                    node.name = "tray-piece"
                    node.scale = SCNVector3(Self.trayPieceScale, Self.trayPieceScale, Self.trayPieceScale)
                    node.eulerAngles.y = yaw
                    tray.addChildNode(node)
                    if let delay = dropDelay {
                        let lift: Float = 0.45
                        node.simdPosition = target + SIMD3(0, lift, 0)
                        node.opacity = 0
                        let fall = SCNAction.moveBy(x: 0, y: CGFloat(-lift), z: 0, duration: AnalysisFoley.trayDelay)
                        fall.timingMode = .easeIn
                        let rebound = SCNAction.moveBy(x: 0, y: 0.03, z: 0, duration: 0.05)
                        rebound.timingMode = .easeOut
                        let settle = SCNAction.moveBy(x: 0, y: -0.03, z: 0, duration: 0.05)
                        settle.timingMode = .easeIn
                        node.runAction(.sequence([.wait(duration: delay), .fadeIn(duration: 0), fall, rebound, settle]))
                    } else {
                        node.simdPosition = target
                    }
                    placed[code, default: []].append(node)
                }
            }
            // Pieces going back onto the board lift out of the tray.
            for node in pool.values.joined() {
                if dropDelay != nil {
                    node.runAction(.sequence([
                        .group([.moveBy(x: 0, y: 0.35, z: 0, duration: 0.18), .fadeOut(duration: 0.18)]),
                        .removeFromParentNode(),
                    ]))
                } else {
                    node.removeFromParentNode()
                }
            }
            trayPieces[side] = placed
        }
    }
}

private final class BoardSquareElement: UIAccessibilityElement {
    var action: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        action?()
        return true
    }
}

// MARK: - Engine ghosts and X-ray threads

extension WoodenBoardScene {
    struct OverlayTuning {
        /// Engine plies shown as ghosts.
        static let ghostPlies = 3
        /// Seconds between successive ghosts setting off.
        static let ghostStagger = 0.75
        static let ghostTravel = 0.45
        /// Height of the X-ray filaments above the squares: through the pieces' waists.
        static let threadHeight: Float = 0.42
        static let threadRadius: CGFloat = 0.028
        /// Seconds the threads stay after the finger lifts.
        static let threadLinger = 1.2
    }

    /// Smoked-quartz phantoms that play out `moves` from `squares`, looping. Empty clears them.
    func showGhostLine(_ moves: [String], from squares: [UInt8]) {
        guard lightRig != nil else { return }
        let key = moves.prefix(OverlayTuning.ghostPlies).joined(separator: " ") + "|" + squares.map { String($0 & 15) }.joined()
        guard key != ghostKey else { return }
        ghostKey = key
        if ghostLayer.parent == nil { board.addChildNode(ghostLayer) }
        ghostLayer.childNodes.forEach { $0.removeFromParentNode() }
        guard !moves.isEmpty else { return }

        var position = squares.map { $0 & 15 }
        let shown = Array(moves.prefix(OverlayTuning.ghostPlies))
        let stagger = OverlayTuning.ghostStagger, travel = OverlayTuning.ghostTravel
        let period = Double(shown.count) * stagger + 1.4
        for (index, notation) in shown.enumerated() {
            guard let move = ChessMove(notation), let source = move.source, let piece = ChessPiece(position[source]),
                  let raw = originalGeometry[piece.type], let geometry = raw.copy() as? SCNGeometry
            else { break }
            // Play the move on the scratch position so later ghosts start from the right squares.
            let landed = move.promotion.flatMap { ChessPiece.promotion($0, white: piece.white)?.code } ?? piece.code
            if piece.type == 6, source % 8 != move.destination % 8, position[move.destination] == 0 {
                position[move.destination + (piece.white ? -8 : 8)] = 0
            }
            if piece.type == 1, abs(source % 8 - move.destination % 8) == 2 {
                let kingside = move.destination % 8 == 6
                let rank = source / 8 * 8
                position[rank + (kingside ? 5 : 3)] = position[rank + (kingside ? 7 : 0)]
                position[rank + (kingside ? 7 : 0)] = 0
            }
            position[move.destination] = landed
            position[source] = 0

            geometry.materials = [Self.ghostMaterial(white: piece.white)]
            let ghost = SCNNode(geometry: geometry)
            ghost.scale = SCNVector3(0.1, 0.1, 0.1)
            if !piece.white, piece.type == 4 { ghost.eulerAngles.y = .pi }
            ghost.castsShadow = false
            ghost.renderingOrder = 50
            let start = Self.restingPosition(source) + SIMD3(0, 0.01, 0)
            let end = Self.restingPosition(move.destination) + SIMD3(0, 0.01, 0)
            ghost.simdPosition = start
            ghost.opacity = 0
            let journey: SCNAction
            if piece.type == 4 {
                journey = .customAction(duration: travel) { node, elapsed in
                    let t = Float(min(Double(elapsed) / travel, 1))
                    let eased = t * t * (3 - 2 * t)
                    node.simdPosition = simd_mix(start, end, SIMD3(repeating: eased)) + SIMD3(0, sin(.pi * t) * 0.55, 0)
                }
            } else {
                journey = .move(to: SCNVector3(end), duration: travel)
                journey.timingMode = .easeInEaseOut
            }
            let hold = max(period - Double(index) * stagger - 0.2 - travel - 0.35, 0.1)
            ghost.runAction(.repeatForever(.sequence([
                .run { node in node.simdPosition = start },
                .wait(duration: Double(index) * stagger),
                .fadeOpacity(to: 0.9, duration: 0.2),
                journey,
                .wait(duration: hold),
                .fadeOut(duration: 0.35),
            ])))
            ghostLayer.addChildNode(ghost)

            // A diffuse warm caustic where light focuses through the quartz.
            let caustic = SCNNode(geometry: SCNPlane(width: 1.05, height: 1.05))
            caustic.geometry?.materials = [Self.causticMaterial]
            caustic.eulerAngles.x = -.pi / 2
            caustic.simdPosition = SIMD3(end.x + 0.12, Self.squareHeight + 0.004, end.z + 0.1)
            caustic.opacity = 0
            caustic.castsShadow = false
            caustic.renderingOrder = 40
            caustic.runAction(.repeatForever(.sequence([
                .wait(duration: Double(index) * stagger + 0.2 + travel * 0.7),
                .fadeOpacity(to: 0.55, duration: 0.2),
                .wait(duration: max(hold + travel * 0.3 - 0.2, 0.05)),
                .fadeOut(duration: 0.35),
            ])))
            ghostLayer.addChildNode(caustic)
        }
    }

    /// Frosted clear quartz for White, smoky quartz for Black: a bright Fresnel rim keeps
    /// the outline legible while the body stays see-through.
    private static func ghostMaterial(white: Bool) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = white ? UIColor(red: 0.86, green: 0.89, blue: 0.94, alpha: 1)
            : UIColor(red: 0.27, green: 0.22, blue: 0.19, alpha: 1)
        material.metalness.contents = 0.0
        material.roughness.contents = white ? 0.32 : 0.2
        material.transparency = white ? 0.5 : 0.58
        material.transparencyMode = .dualLayer
        material.writesToDepthBuffer = false
        material.shaderModifiers = [.fragment: """
        #pragma transparent
        #pragma body
        float facing = saturate(dot(normalize(_surface.normal), normalize(_surface.view)));
        float rim = pow(1.0 - facing, 2.2);
        _output.color.rgb += float3(0.95, 0.88, 0.78) * rim * 0.55 * _output.color.a;
        _output.color *= 0.45 + 0.55 * rim;
        """]
        return material
    }

    private static let causticMaterial: SCNMaterial = {
        let size = 128
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        let image = renderer.image { context in
            let colors = [UIColor(red: 1, green: 0.86, blue: 0.62, alpha: 0.9).cgColor,
                          UIColor(red: 1, green: 0.78, blue: 0.5, alpha: 0.35).cgColor,
                          UIColor(red: 1, green: 0.7, blue: 0.4, alpha: 0).cgColor]
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                            locations: [0, 0.35, 1])
            else { return }
            let center = CGPoint(x: size / 2, y: size / 2)
            context.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                                 endRadius: CGFloat(size / 2), options: [])
        }
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        material.blendMode = .add
        material.writesToDepthBuffer = false
        return material
    }()

    // MARK: X-ray

    @objc fileprivate func longPressed(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let square = square(at: gesture.location(in: self), preferringPieces: true) else { return }
            xrayToken += 1
            let token = xrayToken
            let codes = pieceCodes
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let threads = XRayTactics.threads(involving: square, squares: codes)
                DispatchQueue.main.async {
                    guard let self, self.xrayToken == token else { return }
                    self.showXRay(threads)
                }
            }
        case .ended, .cancelled, .failed:
            // Threads linger briefly after the finger lifts, so they can be studied unobscured.
            xrayToken += 1
            let token = xrayToken
            DispatchQueue.main.asyncAfter(deadline: .now() + OverlayTuning.threadLinger) { [weak self] in
                guard let self, self.xrayToken == token else { return }
                self.showXRay([])
            }
        default:
            break
        }
    }

    func installXRayGesture() {
        let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
        press.minimumPressDuration = 0.3
        addGestureRecognizer(press)
        board.addChildNode(threadLayer)
    }

    /// Taut filaments from attacker, through the piece in between, to the piece behind.
    /// Drawn without depth testing so they show through the pieces they pass.
    func showXRay(_ threads: [XRayThread]) {
        threadLayer.childNodes.forEach { node in
            node.runAction(.sequence([.fadeOut(duration: 0.12), .removeFromParentNode()]))
        }
        guard !threads.isEmpty else { return }
        TactileHaptics.shared.play(.needle)
        for thread in threads {
            let material = Self.threadMaterial(thread.kind)
            let points = [thread.from, thread.through, thread.to].map {
                Self.center($0).simd + SIMD3(0, OverlayTuning.threadHeight, 0)
            }
            for (start, end) in zip(points, points.dropFirst()) {
                let length = simd_distance(start, end)
                let filament = SCNNode(geometry: SCNCylinder(radius: OverlayTuning.threadRadius, height: CGFloat(length)))
                filament.geometry?.materials = [material]
                filament.simdPosition = (start + end) / 2
                filament.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(end - start))
                filament.renderingOrder = 100
                filament.castsShadow = false
                filament.scale = SCNVector3(1, 0.01, 1)
                filament.runAction(.scale(to: 1, duration: 0.16))
                threadLayer.addChildNode(filament)
            }
            for point in points {
                let eyelet = SCNNode(geometry: SCNSphere(radius: OverlayTuning.threadRadius * 3.2))
                eyelet.geometry?.materials = [Self.threadMaterial(.skewer)]
                eyelet.simdPosition = point
                eyelet.renderingOrder = 101
                eyelet.castsShadow = false
                threadLayer.addChildNode(eyelet)
            }
        }
    }

    /// Red silk for pins; gleaming brass wire for skewers and discovered attacks.
    private static func threadMaterial(_ kind: XRayThread.Kind) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        switch kind {
        case .pin:
            material.diffuse.contents = UIColor(red: 0.78, green: 0.06, blue: 0.08, alpha: 1)
            material.roughness.contents = 0.55
            material.metalness.contents = 0.0
            material.emission.contents = UIColor(red: 0.55, green: 0.04, blue: 0.05, alpha: 1)
        case .skewer, .discovered:
            material.diffuse.contents = UIColor(red: 0.96, green: 0.76, blue: 0.42, alpha: 1)
            material.roughness.contents = kind == .skewer ? 0.18 : 0.3
            material.metalness.contents = 1.0
            material.emission.contents = UIColor(red: 0.55, green: 0.40, blue: 0.12, alpha: 1)
        }
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        return material
    }
}

private extension SCNVector3 {
    var simd: SIMD3<Float> { SIMD3(x, y, z) }
}
