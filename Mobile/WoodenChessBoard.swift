import Combine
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
    /// Legal moves by source square while the player may move; feeds `MovePredictor`.
    var targets: [Int: Set<Int>] = [:]
    var plies = 0
}

extension ChessGame {
    var boardState: BoardState {
        BoardState(squares: squares, selectedSquare: selectedSquare, destinations: destinations, hint: hint,
                   lastMove: lastMove, inCheck: inCheck, whiteToMove: whiteToMove,
                   targets: moveTargets, plies: labels.count)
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
        didSet { if oldValue != boardRect { updateCamera(); layoutTiltControl() } }
    }

    var onTap: ((Int) -> Void)?
    var onDrag: ((Int, Int) -> Void)?
    /// Whether the piece on a square may be picked up now (the player's own, on their turn).
    /// Nil leaves pieces on the board and only reports drags.
    var canGrab: ((Int) -> Bool)?

    // Hand-held pieces
    /// The square whose piece is in the player's hand, and that piece.
    private var heldSquare: Int?
    private var heldNode: SCNNode?
    /// The live game: shows a drop shadow instead of legal-move marks, and floats a tapped piece
    /// over its glowing square.
    var isLive = false
    /// Move Assist: guesses which piece and square the player means (`MovePredictor`). Off, a
    /// touch means exactly what's under it.
    var assistsMoves = false
    /// Tap a piece, then tap where it goes. Off, taps on the board do nothing and pieces are dragged.
    var tapsMove = true
    /// The tapped piece, resting a little above its square.
    private var hoveredSquare: Int?
    /// Where the carried piece will land if let go.
    private let dropShadow = SCNNode()
    private var dropShadowSquare: Int?
    /// Where a hand-held piece was let go, so the move that follows settles from there.
    private var drop: (from: Int, to: Int, position: SIMD3<Float>, time: TimeInterval)?
    private var pieceDragActive = false
    /// How the next animated move travels: a quick slide, or lifted and carried like a hand.
    var moveStyle = MoveStyle.slide

    // Tilt slider
    private let tiltControl = TiltControl()

    // Chess clock on the table
    private let tableClock = TableClockNode()
    private weak var chessClock: ChessClock?
    private var clockWhiteOnLeft = true
    private var clockTimer: Timer?
    /// The clock's time-control key.
    var onClockSettings: (() -> Void)?
    private var clockObserver: AnyCancellable?

    // Frame pacing
    /// The tabletop holds a steady 60 fps and rises to 120 only while something moves under
    /// the player's hand, if the device keeps up (see `boostFrameRate`).
    private var boostUntil: CFTimeInterval = 0
    private var boostTimer: Timer?
    /// Cleared for the session if 120 fps proves uneven on this device.
    private var boostAllowed = true

    // Free camera
    /// Where the camera floats. Gestures change it; `resetCamera()` restores the standard view.
    private(set) var cameraPose = BoardCameraPose.load()
    private let cameraGestureDelegate = CameraGestureDelegate()
    /// Set when a camera gesture starts, so a one-finger piece drag that turned into a
    /// two-finger camera gesture is not also played as a move.
    private var cameraMovedDuringDrag = false
    /// The board is not a text view: keep iPadOS's three-finger undo/copy gestures out of the
    /// way so the three-finger pan reaches the camera. The system only asks the responder
    /// chain, so the board becomes first responder while it is on screen.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            becomeFirstResponder()
            if chessClock != nil { refreshClock() }
        } else {
            stopClockTimer()
        }
    }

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
        installCameraGestures()
        // The board's own gestures leave the tilt slider alone.
        for gesture in [tap, pan] { gesture.delegate = cameraGestureDelegate }
        cameraGestureDelegate.exclusion = tiltControl
        // The tilt slider is kept for possible later use but left off the table.
        tiltControl.isHidden = true
        addSubview(tiltControl)
        tiltControl.onChange = { [weak self] value in self?.setTilt(value) }
        tiltControl.onEnd = { [weak self] in
            self?.cameraPose.save()
            self?.refreshAccessibilityFrames()
        }
        syncTiltControl()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateCamera()
        layoutTiltControl()
    }

    // Touching one of your pieces picks it up at once; the drag then carries it.

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        // Wake the Taptic Engine now so the pick-up tap lands on time.
        TouchFeedback.prepare()
        guard let touch = touches.first else { return }
        if (event?.allTouches?.count ?? touches.count) > 1 {
            // A second finger means the camera, not the piece.
            returnHeldPiece()
            return
        }
        let point = touch.location(in: self)
        guard heldSquare == nil, canGrab != nil, clockPart(at: point) == nil,
              !aimsAtDestination(point), let square = grabSquare(at: point) else { return }
        grab(square)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        // A touch without a drag is a tap: put the piece down where it was (the tap selects it).
        if !pieceDragActive { returnHeldPiece() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        // The drag recogniser takes the touch over by cancelling it here; anything else
        // (a tap, a camera gesture) puts the piece back. Decide once the recognisers settle.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.pieceDragActive else { return }
            self.returnHeldPiece()
        }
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
        let destinations = isLive ? [] : game.destinations
        var changed = Set<Int>()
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
                changed.insert(index)
            }
            let piece = ChessPiece(code)
            let coordinate = ChessMove.name(of: index)
            let selected = game.selectedSquare == index
            let destination = destinations.contains(index)
            let hint = game.hint?.source == index || game.hint?.destination == index
            // The live game leaves no trace of the last move on the board.
            let last = !isLive && (game.lastMove?.source == index || game.lastMove?.destination == index)
            let check = game.inCheck && piece?.type == 1 && piece?.white == game.whiteToMove
            let mark: UIColor?
            switch (selected, hint, check, last, destination) {
            case (true, _, _, _, _): mark = UIColor(red: 0.30, green: 0.70, blue: 0.16, alpha: 0.75)
            case (_, true, _, _, _): mark = UIColor(red: 0.98, green: 0.75, blue: 0.22, alpha: 0.62)
            case (_, _, true, _, _): mark = UIColor(red: 0.78, green: 0.19, blue: 0.12, alpha: 0.66)
            case (_, _, _, true, _): mark = UIColor(red: 0.94, green: 0.75, blue: 0.42, alpha: 0.31)
            case (_, _, _, _, true): mark = UIColor(red: 0.94, green: 0.84, blue: 0.55, alpha: 0.62)
            default: mark = nil
            }
            let marker = marks[index]
            // Setting material contents re-validates the material even when unchanged; this
            // loop runs on every SwiftUI update, so only write what changed.
            if marker.isHidden != (mark == nil) { marker.isHidden = mark == nil }
            if let mark {
                if marker.geometry?.firstMaterial?.diffuse.contents as? UIColor != mark {
                    marker.geometry?.firstMaterial?.diffuse.contents = mark
                }
                let scale: Float = selected || hint || check || last ? 2.9 : 1
                if marker.scale.x != scale { marker.scale = SCNVector3(scale, scale, 1) }
            }

            let element = boardSquares[index]
            element.accessibilityLabel = piece.map { "\(coordinate), \($0.white ? "White" : "Black") \($0.name)" }
                ?? "\(coordinate), empty"
            // Said aloud even where the board shows no mark for it.
            element.accessibilityValue = game.selectedSquare == index ? "Selected"
                : game.destinations.contains(index) ? "Legal destination" : hint ? "Suggested move" : nil
        }
        if lightRig != nil {
            let arrival = animate ? choreograph(departed: departed, arrived: arrived) : nil
            updateTray(squares: game.squares, dropDelay: arrival)
        }
        if isLive { hover(game.selectedSquare, changed: changed) }
    }

    private static func readingOrder(_ index: Int, flipped: Bool) -> Int {
        let row = index / 8
        let column = index % 8
        return flipped ? row * 8 + 7 - column : (7 - row) * 8 + column
    }

    private static func center(_ index: Int) -> SCNVector3 {
        SCNVector3(Float(index % 8) - 3.5, 0, 3.5 - Float(index / 8))
    }

    /// `refreshAccessibility: false` skips re-projecting the 64 VoiceOver frames; camera
    /// gestures pass it on every step and refresh once when they end.
    private func updateCamera(refreshAccessibility: Bool = true) {
        let pose = cameraPose
        syncTiltControl()
        let distance = pose.distance
        // Orbit about the target; yaw 0 sits on White's side, and a flipped board turns it to Black's.
        let yaw = pose.yaw + (flipped ? .pi : 0)
        let horizontal = distance * cos(pose.pitch)
        let offset = SIMD3<Float>(horizontal * sin(yaw), distance * sin(pose.pitch), horizontal * cos(yaw))
        cameraNode.simdPosition = pose.target + offset
        // Screen-up is perpendicular to the camera's (always horizontal) right and its view
        // direction: world-up when level, the far side of the table when looking straight down.
        // Explicit, because look(at:) alone keeps the old up vector and rolls after a flip.
        let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let up = simd_normalize(simd_cross(right, simd_normalize(-offset)))
        cameraNode.look(at: SCNVector3(pose.target.x, pose.target.y, pose.target.z),
                        up: SCNVector3(up.x, up.y, up.z), localFront: SCNVector3(0, 0, -1))
        cameraNode.camera?.fieldOfView = 33
        guard !bounds.isEmpty else { return }
        if let boardRect, boardRect.height > 1 {
            // Widen the lens so the board keeps the size it would have in a square view of
            // `boardRect`, then slide the camera parallel to the image plane to place it.
            var tanHalf = tan(Float(33.0 * .pi / 360.0)) * Float(bounds.height / boardRect.height)
            var shift = SIMD3<Float>(0, 0, 0)
            // Points to move the picture right so it clears the tilt slider at the slot's left.
            var clearance: CGFloat = 0
            if lightRig != nil {
                // The analysis tabletop also frames the capture tray off the board's right edge:
                // widen the lens if `boardRect` is too narrow, and centre board plus tray.
                let extent = framingExtent
                var needed = boardRect.height * 0.95 * CGFloat((extent.upperBound - extent.lowerBound) / 9.25)
                // Keep the table (and the clock at its left end) out from under the slider.
                let reserve = tiltControl.isHidden ? 0 : Self.tiltControlReserve
                let usable = boardRect.width - reserve
                if needed > usable {
                    tanHalf *= Float(needed / usable)
                    needed = usable
                }
                clearance = max(0, reserve - (boardRect.width - needed) / 2)
                shift.x = (extent.lowerBound + extent.upperBound) / 2
                // A clock beyond the far edge: centre board and clock together.
                if tableClock.parent != nil && clockAboveBoard {
                    shift.z = flipped ? Self.clockAboveShift : -Self.clockAboveShift
                }
            }
            cameraNode.camera?.fieldOfView = CGFloat(2 * atan(tanHalf) * 180 / .pi)
            let pointsToWorld = tanHalf * distance / Float(bounds.height / 2)
            let dx = Float(boardRect.midX + clearance - bounds.midX) * pointsToWorld
            let dy = Float(boardRect.midY - bounds.midY) * pointsToWorld
            cameraNode.simdPosition += -cameraNode.simdWorldRight * dx + cameraNode.simdWorldUp * dy + shift
        }
        if refreshAccessibility { refreshAccessibilityFrames() }
    }

    private func refreshAccessibilityFrames() {
        guard !bounds.isEmpty else { return }
        for square in 0..<64 {
            boardSquares[square].accessibilityFrameInContainerSpace = projectedFrame(for: square)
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
        if let tile = hits.lazy.compactMap({ hit -> Int? in
            guard let name = hit.node.name, name.hasPrefix("tile-") else { return nil }
            return Int(name.dropFirst(5))
        }).first {
            return tile
        }
        // On the analysis tabletop the tiles are hidden under one baked surface, so find the
        // square where the tap's ray meets the board plane.
        return squareOnBoardPlane(at: point)
    }

    private func squareOnBoardPlane(at point: CGPoint) -> Int? {
        let near = unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 0))
        let far = unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 1))
        let toBoard = board.simdWorldTransform.inverse
        let a = toBoard * SIMD4(near.x, near.y, near.z, 1)
        let b = toBoard * SIMD4(far.x, far.y, far.z, 1)
        let dy = b.y - a.y
        guard abs(dy) > 1e-5 else { return nil }
        let t = (Self.squareHeight - a.y) / dy
        guard t >= 0 else { return nil }
        let x = a.x + (b.x - a.x) * t, z = a.z + (b.z - a.z) * t
        // Inverse of `center(_:)`: file from x, rank from z.
        let file = Int((x + 4).rounded(.down)), rank = Int((4 - z).rounded(.down))
        guard (0..<8).contains(file), (0..<8).contains(rank) else { return nil }
        return rank * 8 + file
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if let part = clockPart(at: gesture.location(in: self)) {
            handleClock(part)
            return
        }
        // The touch picked the piece up. Put it down first, so that choosing it can float it.
        returnHeldPiece()
        guard tapsMove else { return }
        let point = gesture.location(in: self)
        // With a piece chosen, a tap on (or, with Move Assist, near) one of its moves plays it.
        if let destination = tappedDestination(at: point) {
            onTap?(destination)
            return
        }
        if let square = grabSquare(at: point) ?? square(at: point, preferringPieces: true) {
            onTap?(square)
        }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            pieceDragActive = true
            cameraMovedDuringDrag = false
            let translation = gesture.translation(in: self)
            let start = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
            dragSource = clockPart(at: start) == nil ? grabSquare(at: start) : nil
            if heldSquare == nil, let source = dragSource { grab(source) }
            carry(to: point)
        case .changed:
            if cameraMovedDuringDrag { returnHeldPiece() } else { carry(to: point) }
        case .ended:
            pieceDragActive = false
            defer { dragSource = nil }
            if let held = heldSquare {
                let moved = gesture.translation(in: self)
                if cameraMovedDuringDrag {
                    returnHeldPiece()
                } else if tapsMove, hypot(moved.x, moved.y) < HandTuning.tapSlop, held != lastState?.selectedSquare,
                          heldLanding == held {
                    // A tap that wobbled: choose the piece.
                    returnHeldPiece()
                    onTap?(held)
                } else {
                    releaseHeldPiece()
                }
            } else if !cameraMovedDuringDrag, let source = dragSource,
                      let destination = square(at: point, preferringPieces: false) {
                onDrag?(source, destination)
            }
        case .failed, .cancelled:
            pieceDragActive = false
            returnHeldPiece()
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
    /// Switches to the lamp-lit tabletop. `xray` adds the long-press tactic threads (analysis only;
    /// in a live game the long press would compete with picking pieces up).
    func enableAnalysis(xray: Bool = true) {
        guard lightRig == nil, let scene else { return }
        let rig = AnalysisLightRig()
        lightRig = rig
        rig.setFlipped(flipped)
        delegate = rig
        classicLights.forEach { $0.removeFromParentNode() }
        scene.rootNode.addChildNode(rig.lamp)
        scene.rootNode.addChildNode(rig.fill)

        // A steady 60 fps; `boostFrameRate` lifts it to 120 while the player is moving things.
        preferredFramesPerSecond = 60
        rig.setTargetFrameRate(60)
        rendersContinuously = true
        isOpaque = true
        layer.isOpaque = true
        if let camera = cameraNode.camera {
            camera.wantsHDR = true
            camera.wantsExposureAdaptation = false
            camera.exposureOffset = 0
            camera.vignettingIntensity = 0.45
            camera.vignettingPower = 0.9
            camera.bloomIntensity = 0.05
            camera.bloomThreshold = 1.5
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
        if xray { installXRayGesture() }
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
        scene?.lightingEnvironment.intensity = materials.theme.environmentIntensity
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
    /// World-space x range the tabletop camera keeps in view: board frame, tray, and the
    /// chess clock when it is on the table.
    fileprivate var framingExtent: ClosedRange<Float> {
        tableClock.parent != nil && !clockAboveBoard ? Self.clockFramingEdge...7.2 : -4.75...7.2
    }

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
            var start = Self.restingPosition(pair.from)
            let end = Self.restingPosition(pair.to)
            var duration = min(0.16 + 0.045 * Double(simd_distance(start, end)), 0.42)
            // A hand moves one piece at a time (castling: king, then rook).
            let delay = moveStyle == .hand && order > 0 ? arrival + 0.12 : Double(order) * 0.06
            var knight = piece.type == 4
            let travel: SCNAction
            if let drop, drop.from == pair.from, drop.to == pair.to,
               CACurrentMediaTime() - drop.time < HandTuning.dropMemory {
                // The player carried it here: just set it down from where it was let go.
                self.drop = nil
                start = drop.position
                duration = HandTuning.setDown
                knight = true // no felt slide: it is lowered, not pushed
                node.simdPosition = start
                travel = .move(to: SCNVector3(end), duration: duration)
                travel.timingMode = .easeIn
            } else if moveStyle == .hand && order == 0 {
                // An unhurried hand: pick up, carry in a low arc, set down.
                knight = true
                duration = HandTuning.carryDuration(distance: simd_distance(start, end))
                node.simdPosition = start
                let lift = HandTuning.carryLift * Float.random(in: 0.85...1.15)
                let lean = Float.random(in: -0.12...0.12)
                let from = start, total = duration
                travel = .customAction(duration: total) { node, elapsed in
                    let t = Float(min(Double(elapsed) / total, 1))
                    node.simdPosition = HandTuning.carry(from: from, to: end, t: t, lift: lift, lean: lean)
                }
            } else if knight {
                node.simdPosition = start
                // Knights hop rather than slide.
                travel = .customAction(duration: duration) { node, elapsed in
                    let t = Float(min(Double(elapsed) / duration, 1))
                    let eased = t * t * (3 - 2 * t)
                    node.simdPosition = simd_mix(start, end, SIMD3(repeating: eased))
                        + SIMD3(0, sin(.pi * t) * 0.55, 0)
                }
            } else {
                node.simdPosition = start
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
        if !pairs.isEmpty { boostFrameRate(arrival + 0.3) }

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

// MARK: - Free camera

/// A camera floating over the table: it orbits `target` at `distance`, `yaw` round and `pitch` up.
/// One finger stays with the pieces; the camera takes two and three.
struct BoardCameraPose: Equatable, Codable {
    /// Radians around the vertical axis. 0 looks from White's side (Black's when flipped).
    var yaw: Float = 0
    /// Radians above the table: low and dramatic up to nearly straight down.
    var pitch: Float = .pi / 3
    /// World units from the target. The standard view frames the board in its slot.
    var distance: Float = 18.9
    /// The point the camera looks at, on the table.
    var target = SIMD3<Float>(0, 0.20, 0)

    static let standard = BoardCameraPose()
    /// Closer and a little lower than standard, looking at the board's centre. The framing
    /// centres board and tray together (1.225 units right of the board), so aim that far left.
    static let boardCentered = BoardCameraPose(yaw: 0, pitch: 0.87, distance: 14.5,
                                               target: SIMD3(-1.225, 0.2, 0.4))

    struct Limits {
        /// Level with the board (0) to straight down (90°).
        static let pitch: ClosedRange<Float> = 0...(.pi / 2)
        static let distance: ClosedRange<Float> = 6...42
        /// How far the look-at point may wander from the board's centre, world units.
        static let targetRadius: Float = 7
    }

    struct Tuning {
        /// Radians of viewing angle per point of two-finger vertical drag.
        static let tiltRate: Float = 0.006
        /// World units per point of three-finger drag, per unit of distance.
        static let flyRate: Float = 0.0016
        static let resetDuration = 0.45
        /// Pinch response: the pinch scale is raised to this power, so 1 tracks the fingers
        /// exactly and smaller values zoom more gently.
        static let zoomSensitivity: Float = 0.25
    }

    func clamped() -> BoardCameraPose {
        var pose = self
        pose.pitch = min(max(pitch, Limits.pitch.lowerBound), Limits.pitch.upperBound)
        pose.distance = min(max(distance, Limits.distance.lowerBound), Limits.distance.upperBound)
        pose.yaw = remainder(yaw, 2 * .pi)
        var ground = SIMD2(target.x, target.z)
        let reach = simd_length(ground)
        if reach > Limits.targetRadius { ground *= Limits.targetRadius / reach }
        pose.target = SIMD3(ground.x, target.y, ground.y)
        return pose
    }

    private static let defaultsKey = "ChessMobile.cameraPose"

    /// The last view the player flew to, shared by the game and Analysis Mode.
    static func load() -> BoardCameraPose {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let pose = try? JSONDecoder().decode(BoardCameraPose.self, from: data) else { return .standard }
        return pose.clamped()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// Lets zoom, twist and the three-finger pan run together, but keeps the two-finger tilt to
/// itself so a pinch never tilts the view by accident. A separate object so the
/// board view needn't adopt the delegate protocol itself.
private final class CameraGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    var gestures: [UIGestureRecognizer] = []
    /// True while the three-finger pan runs.
    var panning = false
    /// Touches on this view (the tilt slider) are left to it.
    weak var exclusion: UIView?

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let exclusion, let view = touch.view else { return true }
        return !view.isDescendant(of: exclusion)
    }

    /// The two-finger angle drag, and the pinch and twist it must not mix with.
    weak var tilt: UIGestureRecognizer?
    var twoFingerShapes: [UIGestureRecognizer] = []

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        guard gestures.contains(gestureRecognizer), gestures.contains(other) else { return false }
        let tiltPair = (gestureRecognizer === tilt && twoFingerShapes.contains(other))
            || (other === tilt && twoFingerShapes.contains(gestureRecognizer))
        return !tiltPair
    }
}

extension WoodenBoardScene {
    /// Two-finger drag up/down sets the angle, pinch zooms, a two-finger twist turns the view,
    /// a three-finger drag pans across the table, and a two-finger double tap resets the view.
    fileprivate func installCameraGestures() {
        let tilt = UIPanGestureRecognizer(target: self, action: #selector(tilted(_:)))
        tilt.minimumNumberOfTouches = 2
        tilt.maximumNumberOfTouches = 2
        let fly = UIPanGestureRecognizer(target: self, action: #selector(flew(_:)))
        fly.minimumNumberOfTouches = 3
        fly.maximumNumberOfTouches = 3
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(zoomed(_:)))
        let twist = UIRotationGestureRecognizer(target: self, action: #selector(twisted(_:)))
        let gestures: [UIGestureRecognizer] = [tilt, fly, pinch, twist]
        for gesture in gestures {
            gesture.delegate = cameraGestureDelegate
            addGestureRecognizer(gesture)
        }
        cameraGestureDelegate.gestures = gestures
        cameraGestureDelegate.tilt = tilt
        cameraGestureDelegate.twoFingerShapes = [pinch, twist]
        let reset = UITapGestureRecognizer(target: self, action: #selector(resetTapped(_:)))
        reset.numberOfTapsRequired = 2
        reset.numberOfTouchesRequired = 2
        addGestureRecognizer(reset)
    }

    /// Animates back to the standard view and forgets the flown one.
    func resetCamera(animated: Bool = true) {
        setCameraPose(.standard, animated: animated)
        BoardCameraPose.standard.save()
    }

    private func setCameraPose(_ pose: BoardCameraPose, animated: Bool = false) {
        let pose = pose.clamped()
        guard pose != cameraPose else { return }
        boostFrameRate(animated ? BoardCameraPose.Tuning.resetDuration + 0.2 : 0.5)
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? BoardCameraPose.Tuning.resetDuration : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        cameraPose = pose
        // Mid-gesture steps leave the VoiceOver frames for the end of the gesture.
        updateCamera(refreshAccessibility: animated)
        SCNTransaction.commit()
    }

    /// Common bookkeeping for every camera gesture; saves the view when the gesture ends.
    private func cameraGesture(_ gesture: UIGestureRecognizer, change: (inout BoardCameraPose) -> Void) {
        switch gesture.state {
        case .began:
            cameraMovedDuringDrag = true
            fallthrough
        case .changed:
            var pose = cameraPose
            change(&pose)
            setCameraPose(pose)
        case .ended, .cancelled, .failed:
            cameraPose.save()
            refreshAccessibilityFrames()
        default:
            break
        }
    }

    /// Two fingers up and down: the viewing angle, level with the board to straight down.
    @objc private func tilted(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        guard !threeFingersDown(gesture) else { return }
        cameraGesture(gesture) { pose in
            // Up raises the camera over the board.
            pose.pitch -= Float(translation.y) * BoardCameraPose.Tuning.tiltRate
        }
    }

    /// The three-finger pan owns the camera while it runs; two-finger gestures stand down.
    private func threeFingersDown(_ gesture: UIGestureRecognizer) -> Bool {
        gesture.numberOfTouches > 2 || cameraGestureDelegate.panning
    }

    /// Three fingers: pan the camera across the table.
    @objc private func flew(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        switch gesture.state {
        case .began, .changed: cameraGestureDelegate.panning = true
        default: cameraGestureDelegate.panning = false
        }
        cameraGesture(gesture) { pose in pose = flown(pose, by: translation) }
    }


    /// One step of the three-finger pan.
    private func flown(_ pose: BoardCameraPose, by translation: CGPoint) -> BoardCameraPose {
        var pose = pose
        let yaw = pose.yaw + (flipped ? .pi : 0)
        // Ground-plane axes as seen from the camera.
        let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let forward = SIMD3<Float>(-sin(yaw), 0, -cos(yaw))
        let rate = BoardCameraPose.Tuning.flyRate * pose.distance
        // Left/right: the table follows the fingers. Up/down: pushing up looks further across
        // the table.
        pose.target -= right * Float(translation.x) * rate
        pose.target += forward * Float(translation.y) * rate
        return pose
    }

    /// Glides to one of the standard angles. Side and Top keep the current heading and zoom.
    func showCameraView(_ view: BoardCameraView) {
        var pose = cameraPose
        switch view {
        case .standard: pose = .standard
        case .side: pose.pitch = BoardCameraPose.Limits.pitch.lowerBound
        case .top: pose.pitch = BoardCameraPose.Limits.pitch.upperBound
        case .board: pose = .boardCentered
        }
        setCameraPose(pose, animated: true)
        cameraPose.save()
    }

    @objc private func zoomed(_ gesture: UIPinchGestureRecognizer) {
        let scale = Float(max(gesture.scale, 0.01))
        gesture.scale = 1
        guard !threeFingersDown(gesture) else { return }
        cameraGesture(gesture) { pose in pose.distance /= pow(scale, BoardCameraPose.Tuning.zoomSensitivity) }
    }

    @objc private func twisted(_ gesture: UIRotationGestureRecognizer) {
        let rotation = Float(gesture.rotation)
        gesture.rotation = 0
        guard !threeFingersDown(gesture) else { return }
        cameraGesture(gesture) { pose in pose.yaw += rotation }
    }

    @objc private func resetTapped(_ gesture: UITapGestureRecognizer) {
        resetCamera()
    }
}

/// Preset camera angles offered by the Side / Standard / Top buttons.
enum BoardCameraView: Equatable {
    /// Level with the board.
    case side
    /// The default three-quarter view.
    case standard
    /// Straight down.
    case top
    /// A close three-quarter view centred on the board alone, not the capture tray.
    case board
}

/// A request from SwiftUI to move the camera; a new `id` triggers it once.
struct CameraRequest: Equatable {
    private(set) var id = 0
    private(set) var view = BoardCameraView.standard

    init() {}

    mutating func send(_ view: BoardCameraView) {
        self.view = view
        id += 1
    }
}

// MARK: - Hand-held pieces

/// How an animated move travels across the board.
enum MoveStyle: Equatable {
    /// A quick slide (the player's own moves, analysis steps).
    case slide
    /// Lifted, carried and set down at a human pace (the computer's moves).
    case hand
}

/// Timing and shape of pieces held in a hand. Board units: one square is 1.
enum HandTuning {
    /// How high a piece rises when the player picks it up.
    static let pickUpLift: Float = 0.75
    /// How high a tapped (chosen) piece floats above its square.
    static let hoverLift: Float = 0.34
    /// How far a touch may slide, in points, and still be a tap on the piece.
    static let tapSlop: CGFloat = 24
    /// Height above the board where touches are aimed when guessing the piece: about the
    /// middle of a piece, where a finger actually lands on it.
    static let aimHeight: Float = 0.35
    static let pickUp = 0.11
    /// Lowering a dropped piece onto its square.
    static let setDown = 0.13
    /// Putting a piece back after a drop that wasn't a legal move.
    static let putBack = 0.24
    /// How long after a drop the following move counts as that drop.
    static let dropMemory = 1.0
    /// The computer's carry height.
    static let carryLift: Float = 0.6

    /// The computer's move: about 0.8–1.5 s, a touch longer for long moves, never the same twice.
    static func carryDuration(distance: Float) -> Double {
        min(0.72 + 0.07 * Double(distance), 1.35) + Double.random(in: 0...0.18)
    }

    /// Lift (first fifth), carry with a gentle ease and a slight sideways drift, set down (last fifth).
    static func carry(from start: SIMD3<Float>, to end: SIMD3<Float>, t: Float, lift: Float,
                      lean: Float) -> SIMD3<Float> {
        func smooth(_ x: Float) -> Float {
            let x = min(max(x, 0), 1)
            return x * x * x * (x * (x * 6 - 15) + 10)
        }
        let travel = smooth((t - 0.16) / 0.68)
        let height = lift * smooth(t / 0.2) * smooth((1 - t) / 0.2)
        var position = simd_mix(start, end, SIMD3(repeating: travel))
        // A hand rarely moves in a perfect line: bow the path a little to one side.
        let ground = SIMD2(end.x - start.x, end.z - start.z)
        let length = simd_length(ground)
        if length > 0.01 {
            let side = SIMD2(-ground.y, ground.x) / length
            let bow = lean * sin(.pi * travel) * min(length, 3)
            position.x += side.x * bow
            position.z += side.y * bow
        }
        position.y += height
        return position
    }
}

extension WoodenBoardScene {
    fileprivate func grab(_ square: Int) {
        guard heldSquare == nil, let node = pieces[square], canGrab?(square) == true else { return }
        node.removeAction(forKey: "move")
        node.removeAction(forKey: "hand")
        heldSquare = square
        heldNode = node
        var lifted = Self.restingPosition(square)
        lifted.y += HandTuning.pickUpLift
        let rise = SCNAction.move(to: SCNVector3(lifted), duration: HandTuning.pickUp)
        rise.timingMode = .easeOut
        node.runAction(rise, forKey: "hand")
        TouchFeedback.tap(0.6)
    }

    /// Keeps the held piece under the finger, floating at pick-up height.
    fileprivate func carry(to point: CGPoint) {
        boostFrameRate(0.4)
        guard let node = heldNode,
              var spot = boardPoint(at: point, height: HandTuning.pickUpLift + 0.025) else { return }
        node.removeAction(forKey: "hand")
        spot.x = min(max(spot.x, -4.6), 4.6)
        spot.z = min(max(spot.z, -4.6), 4.6)
        node.simdPosition = spot
        if isLive, let source = heldSquare { showDropShadow(on: shadowSquare(for: source, at: spot)) }
    }

    /// Where the piece in the player's hand would land if let go now.
    fileprivate var heldLanding: Int? {
        guard let heldSquare, let heldNode else { return nil }
        return landing(for: heldSquare, at: heldNode.simdPosition)
    }

    /// Lets go over a square: the move is offered to the game, and the piece goes home if refused.
    fileprivate func releaseHeldPiece() {
        guard let source = heldSquare, let node = heldNode else { return }
        let position = node.simdPosition
        let destination = landing(for: source, at: position)
        heldSquare = nil
        heldNode = nil
        showDropShadow(on: nil)
        guard let destination, destination != source else {
            putBack(node, on: source)
            return
        }
        drop = (source, destination, position, CACurrentMediaTime())
        // Put it back in case the move is refused; an accepted move replaces this node first.
        putBack(node, on: source, after: 0.05)
        onDrag?(source, destination)
    }

    fileprivate func returnHeldPiece() {
        guard let source = heldSquare, let node = heldNode else { return }
        heldSquare = nil
        heldNode = nil
        showDropShadow(on: nil)
        putBack(node, on: source)
    }

    private func putBack(_ node: SCNNode, on square: Int, after delay: TimeInterval = 0) {
        // A chosen piece goes back to floating over its square.
        var rest = Self.restingPosition(square)
        if square == hoveredSquare { rest.y += HandTuning.hoverLift }
        let home = SCNAction.move(to: SCNVector3(rest), duration: HandTuning.putBack)
        home.timingMode = .easeInEaseOut
        node.runAction(.sequence([.wait(duration: delay), home]), forKey: "hand")
    }

    /// Where the finger's ray meets a level plane `height` above the board, in board space.
    private func boardPoint(at point: CGPoint, height: Float) -> SIMD3<Float>? {
        let near = unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 0))
        let far = unprojectPoint(SCNVector3(Float(point.x), Float(point.y), 1))
        let toBoard = board.simdWorldTransform.inverse
        let a = toBoard * SIMD4(near.x, near.y, near.z, 1)
        let b = toBoard * SIMD4(far.x, far.y, far.z, 1)
        let dy = b.y - a.y
        guard abs(dy) > 1e-5 else { return nil }
        let t = (height - a.y) / dy
        guard t >= 0 else { return nil }
        return SIMD3(a.x + (b.x - a.x) * t, height, a.z + (b.z - a.z) * t)
    }
}

// MARK: - Tilt slider

extension WoodenBoardScene {
    /// Slider value 0 (level with the board) … 1 (straight down).
    fileprivate func setTilt(_ value: Float) {
        let range = BoardCameraPose.Limits.pitch
        var pose = cameraPose
        pose.pitch = range.lowerBound + (range.upperBound - range.lowerBound) * value
        guard pose != cameraPose else { return }
        boostFrameRate(0.5)
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        cameraPose = pose.clamped()
        updateCamera(refreshAccessibility: false)
        SCNTransaction.commit()
    }

    fileprivate func syncTiltControl() {
        let range = BoardCameraPose.Limits.pitch
        tiltControl.setValue((cameraPose.pitch - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    /// Width kept clear for the slider at the left of the board's slot: margin, slider, gap.
    fileprivate static let tiltControlReserve: CGFloat = 8 + 38 + 6

    /// Bottom-left corner of the board's slot. (Outside it, SwiftUI panels may cover it.)
    fileprivate func layoutTiltControl() {
        let size = CGSize(width: 38, height: 160)
        let frame = boardRect ?? bounds
        let margin: CGFloat = 8
        let x = max(frame.minX, safeAreaInsets.left) + margin
        let bottom = min(frame.maxY, bounds.maxY - safeAreaInsets.bottom) - margin
        tiltControl.frame = CGRect(x: x, y: max(bottom - size.height, margin), width: size.width, height: size.height)
    }
}

/// A small vertical slider for the camera's angle: up looks straight down, down looks level.
final class TiltControl: UIView {
    var onChange: ((Float) -> Void)?
    var onEnd: (() -> Void)?
    private let slider = UISlider()
    private let topIcon = UIImageView(image: UIImage(systemName: "square.grid.3x3.fill"))
    private let bottomIcon = UIImageView(image: UIImage(systemName: "rectangle.split.1x2"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0, alpha: 0.32)
        layer.cornerRadius = 14
        layer.borderWidth = 1
        layer.borderColor = UIColor(red: 0.85, green: 0.68, blue: 0.36, alpha: 0.55).cgColor
        let brass = UIColor(red: 0.86, green: 0.69, blue: 0.38, alpha: 1)
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.minimumTrackTintColor = brass
        slider.maximumTrackTintColor = UIColor(white: 1, alpha: 0.25)
        slider.thumbTintColor = UIColor(red: 0.95, green: 0.82, blue: 0.55, alpha: 1)
        slider.transform = CGAffineTransform(rotationAngle: -.pi / 2)
        slider.addTarget(self, action: #selector(changed), for: .valueChanged)
        slider.addTarget(self, action: #selector(ended), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        for icon in [topIcon, bottomIcon] {
            icon.tintColor = brass
            icon.contentMode = .scaleAspectFit
            icon.isAccessibilityElement = false
            addSubview(icon)
        }
        addSubview(slider)
        isAccessibilityElement = false
        slider.accessibilityLabel = "Camera angle"
        slider.accessibilityHint = "Up looks straight down on the board, down looks level with it"
        slider.accessibilityIdentifier = "camera-tilt"
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let icon: CGFloat = 16
        topIcon.frame = CGRect(x: (bounds.width - icon) / 2, y: 8, width: icon, height: icon)
        bottomIcon.frame = CGRect(x: (bounds.width - icon) / 2, y: bounds.height - 8 - icon, width: icon, height: icon)
        // Rotated: its bounds' width runs vertically.
        slider.bounds = CGRect(x: 0, y: 0, width: bounds.height - 2 * (icon + 14), height: bounds.width)
        slider.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    /// Follows the camera, except while the player is moving the slider.
    func setValue(_ value: Float) {
        guard !slider.isTracking else { return }
        slider.value = min(max(value, 0), 1)
    }

    @objc private func changed() { onChange?(slider.value) }
    @objc private func ended() { onEnd?() }
}

// MARK: - Chess clock on the table

extension WoodenBoardScene {
    /// Where the clock stands: off the board's left edge (the tray is on the right), or, in a
    /// tall portrait view where the left edge is off screen, just beyond the far edge.
    private static let clockPosition = SIMD3<Float>(-6.5, -0.42, 0)
    /// Far enough back that the back-rank pieces never stand in front of its display.
    private static let clockAboveDistance: Float = 8.4
    /// How far the camera slides toward the far edge to frame a clock standing there.
    private static let clockAboveShift: Float = 1.6

    /// True in a tall, narrow board slot (iPhone portrait).
    fileprivate var clockAboveBoard: Bool {
        guard let boardRect, boardRect.width > 1 else { return false }
        return boardRect.height > boardRect.width * 1.15
    }

    private var clockPlacement: SIMD3<Float> {
        guard clockAboveBoard else { return Self.clockPosition }
        // White sits at +z; the far side is the opponent's.
        return SIMD3(0, -0.42, flipped ? Self.clockAboveDistance : -Self.clockAboveDistance)
    }
    /// Left edge of the clock in world x, for framing.
    fileprivate static let clockFramingEdge: Float = -8.2

    /// Puts `clock` on the table (nil takes it away). White's time shows on the left half.
    func attachClock(_ clock: ChessClock?, whiteOnLeft: Bool) {
        guard lightRig != nil else { return }
        guard let clock else {
            guard chessClock != nil || tableClock.parent != nil else { return }
            chessClock = nil
            clockObserver = nil
            stopClockTimer()
            tableClock.removeFromParentNode()
            updateCamera()
            return
        }
        let newClock = chessClock !== clock
        chessClock = clock
        clockWhiteOnLeft = whiteOnLeft
        let yaw = clockYaw
        let placement = clockPlacement
        if tableClock.parent == nil {
            tableClock.simdPosition = placement
            tableClock.eulerAngles.y = yaw
            board.addChildNode(tableClock)
            updateCamera()
        } else if abs(tableClock.eulerAngles.y - yaw) > 0.001 || simd_distance(tableClock.simdPosition, placement) > 0.01 {
            let moved = simd_distance(tableClock.simdPosition, placement) > 0.01
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.35
            tableClock.eulerAngles.y = yaw
            tableClock.simdPosition = placement
            SCNTransaction.commit()
            if moved { updateCamera() }
        }
        if clockObserver == nil || newClock {
            // Presses, pauses and adjustments show at once, even without a SwiftUI update.
            clockObserver = clock.objectWillChange.sink { [weak self] _ in
                DispatchQueue.main.async { self?.refreshClock() }
            }
        }
        refreshClock()
    }

    /// The face turns towards the players' end of the table the camera looks from.
    private var clockYaw: Float {
        let position = clockPlacement
        let toPlayers = SIMD2<Float>(-position.x, (flipped ? -9.5 : 9.5) - position.z)
        return atan2(toPlayers.x, toPlayers.y)
    }

    fileprivate func startClockTimer() {
        guard clockTimer == nil else { return }
        // 15 Hz is enough for tenths below twenty seconds; the texture only redraws on change.
        let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshClock() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    fileprivate func stopClockTimer() {
        clockTimer?.invalidate()
        clockTimer = nil
    }

    /// Redraws the clock, and keeps its timer only while the display can change by itself:
    /// time running, or a paused side blinking for adjustment.
    private func refreshClock() {
        guard let chessClock, tableClock.parent != nil else {
            stopClockTimer()
            return
        }
        tableClock.refresh(chessClock, whiteOnLeft: clockWhiteOnLeft)
        if chessClock.isTicking || (chessClock.paused && chessClock.canAdjust) {
            if window != nil { startClockTimer() }
        } else {
            stopClockTimer()
        }
    }

    /// The clock part under a screen point, if the clock is the nearest thing there.
    fileprivate func clockPart(at point: CGPoint) -> TableClockPart? {
        guard tableClock.parent != nil,
              let hit = hitTest(point, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue,
                                                 .ignoreHiddenNodes: true]).first
        else { return nil }
        var node: SCNNode? = hit.node
        while let current = node {
            if current === tableClock { return tableClock.part(for: hit) }
            node = current.parent
        }
        return nil
    }

    fileprivate func handleClock(_ part: TableClockPart) {
        guard let clock = chessClock else { return }
        let left: ClockSide = clockWhiteOnLeft ? .white : .black
        switch part {
        case let .lever(onLeft):
            clock.leverTapped(onLeft ? left : left.other)
        case let .display(onLeft):
            if clock.canAdjust { clock.selected = onLeft ? left : left.other }
        case .minus:
            clock.adjust(by: -60)
        case .plus:
            clock.adjust(by: 60)
        case .play:
            clock.togglePause()
        case .settings:
            onClockSettings?()
        case .reset:
            clock.reset()
        }
        if case .lever = part {} else {
            tableClock.press(part)
            AnalysisFoley.shared.jogTick(pan: -0.6, velocity: 0.6)
            TouchFeedback.tap(0.5)
        }
        refreshClock()
    }
}

// MARK: - Frame pacing

extension WoodenBoardScene {
    /// Runs the tabletop at 120 fps for `seconds` on ProMotion screens, then settles back to a
    /// steady 60. If this device misses too many 120 fps frames, boosting stops for the session:
    /// an even 60 looks smoother than a stuttering 120.
    fileprivate func boostFrameRate(_ seconds: TimeInterval) {
        guard let lightRig, boostAllowed, (window?.windowScene?.screen.maximumFramesPerSecond ?? 60) > 60 else { return }
        boostUntil = max(boostUntil, CACurrentMediaTime() + seconds)
        if preferredFramesPerSecond != 120 {
            preferredFramesPerSecond = 120
            lightRig.setTargetFrameRate(120)
            _ = lightRig.takeFrameStats()
        }
        guard boostTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkBoost() }
        }
        RunLoop.main.add(timer, forMode: .common)
        boostTimer = timer
    }

    private func checkBoost() {
        guard let lightRig else { return }
        let stats = lightRig.takeFrameStats()
        // More than one late frame in five while boosted: this device can't hold 120 here.
        if stats.frames >= 10 && stats.late * 5 > stats.frames {
            boostAllowed = false
            boostUntil = 0
        }
        guard CACurrentMediaTime() >= boostUntil else { return }
        boostTimer?.invalidate()
        boostTimer = nil
        preferredFramesPerSecond = 60
        lightRig.setTargetFrameRate(60)
    }
}

// MARK: - Predicted touches

extension WoodenBoardScene {
    fileprivate var predictor: MovePredictor? {
        guard isLive, assistsMoves, let lastState else { return nil }
        return MovePredictor(lastState)
    }

    /// The piece a touch at `point` picks up: the predicted one with Move Assist, otherwise
    /// whatever is under the finger.
    fileprivate func grabSquare(at point: CGPoint) -> Int? {
        let direct = pieceHit(at: point)
        guard let predictor else { return direct ?? square(at: point, preferringPieces: true) }
        // Aim at a piece's middle, not the board under it: from a low angle the finger lands
        // on the piece's body, well in front of where its base meets the board.
        guard let spot = boardPoint(at: point, height: HandTuning.aimHeight) else { return direct }
        if let guess = predictor.source(near: SIMD2(spot.x, spot.z), touching: direct) { return guess }
        // Nothing movable nearby: still lift a piece of yours that was touched, so it can be
        // felt to be stuck.
        guard let direct, let code = lastState?.squares[direct], let piece = ChessPiece(code),
              piece.white == lastState?.whiteToMove else { return nil }
        return direct
    }

    /// True when a piece is chosen and this touch is on one of its moves: it's a tap to
    /// play there, not a reach for a neighbouring piece.
    fileprivate func aimsAtDestination(_ point: CGPoint) -> Bool {
        guard tapsMove, let destination = tappedDestination(at: point) else { return false }
        return destination != lastState?.selectedSquare
    }

    /// Where a tap at `point` sends the chosen piece (its own square puts it down), or nil when
    /// the tap isn't about that piece.
    fileprivate func tappedDestination(at point: CGPoint) -> Int? {
        guard isLive, let state = lastState, let selected = state.selectedSquare else { return nil }
        if let predictor {
            return boardPoint(at: point, height: 0).flatMap { predictor.destination(for: selected, near: SIMD2($0.x, $0.z)) }
        }
        let touched = pieceHit(at: point), under = squareOnBoardPlane(at: point)
        if let touched, state.destinations.contains(touched) { return touched }
        guard let under, state.destinations.contains(under) else { return nil }
        // Another piece of the player's in front of that square is what they touched. The chosen
        // one, floating, is not in the way.
        if let touched, touched != selected, ChessPiece(state.squares[touched])?.white == state.whiteToMove { return nil }
        return under
    }

    /// The square to shade under a carried piece: none where it can't be put down.
    fileprivate func shadowSquare(for source: Int, at position: SIMD3<Float>) -> Int? {
        guard let square = landing(for: source, at: position) else { return nil }
        return square == source || lastState?.targets[source]?.contains(square) == true ? square : nil
    }

    /// The square a piece carried from `source` lands on if let go at `position` (board space).
    fileprivate func landing(for source: Int, at position: SIMD3<Float>) -> Int? {
        if let predictor {
            return predictor.destination(for: source, near: SIMD2(position.x, position.z)) ?? source
        }
        let file = Int((position.x + 4).rounded(.down)), rank = Int((4 - position.z).rounded(.down))
        return (0..<8).contains(file) && (0..<8).contains(rank) ? rank * 8 + file : nil
    }

    private func pieceHit(at point: CGPoint) -> Int? {
        hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .ignoreHiddenNodes: true])
            .lazy.compactMap { hit -> Int? in
                guard let name = hit.node.name, name.hasPrefix("piece-") else { return nil }
                return Int(name.dropFirst(6))
            }.first
    }

    /// A soft shadow on the square the carried piece will land on; nil hides it.
    fileprivate func showDropShadow(on square: Int?) {
        if dropShadow.geometry == nil {
            let plane = SCNPlane(width: 0.98, height: 0.98)
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = Self.dropShadowImage
            material.writesToDepthBuffer = false
            material.blendMode = .alpha
            plane.firstMaterial = material
            dropShadow.geometry = plane
            dropShadow.eulerAngles.x = -.pi / 2
            dropShadow.castsShadow = false
            dropShadow.renderingOrder = 3
            dropShadow.opacity = 0
            board.addChildNode(dropShadow)
        }
        guard square != dropShadowSquare else { return }
        let wasShown = dropShadowSquare != nil
        dropShadowSquare = square
        dropShadow.removeAllActions()
        guard let square else {
            dropShadow.runAction(.fadeOut(duration: 0.12))
            return
        }
        let center = Self.center(square)
        let target = SCNVector3(center.x, 0.024, center.z)
        if wasShown {
            let glide = SCNAction.move(to: target, duration: 0.09)
            glide.timingMode = .easeOut
            dropShadow.runAction(.group([glide, .fadeIn(duration: 0.09)]))
        } else {
            dropShadow.position = target
            dropShadow.runAction(.fadeIn(duration: 0.12))
        }
        if wasShown { TouchFeedback.selection() }
    }

    /// Soft and dark in the middle, fading out before the square's edge, with a faint rim so it
    /// reads on dark squares too.
    private static let dropShadowImage: UIImage = {
        let size = CGSize(width: 128, height: 128)
        return UIGraphicsImageRenderer(size: size).image { context in
            let space = CGColorSpaceCreateDeviceRGB()
            let colors = [UIColor(white: 0, alpha: 0.62).cgColor, UIColor(white: 0, alpha: 0.42).cgColor,
                          UIColor(white: 0, alpha: 0).cgColor] as CFArray
            let middle = CGPoint(x: 64, y: 64)
            if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.55, 1]) {
                context.cgContext.drawRadialGradient(gradient, startCenter: middle, startRadius: 0,
                                                     endCenter: middle, endRadius: 58, options: [])
            }
            context.cgContext.setStrokeColor(UIColor(white: 1, alpha: 0.18).cgColor)
            context.cgContext.setLineWidth(2)
            context.cgContext.strokeEllipse(in: CGRect(x: 14, y: 14, width: 100, height: 100))
        }
    }()

    /// Floats the chosen piece a little above its square, and settles the previous one.
    fileprivate func hover(_ square: Int?, changed: Set<Int>) {
        guard square != hoveredSquare else { return }
        if let old = hoveredSquare, !changed.contains(old), old != heldSquare, let node = pieces[old] {
            let settle = SCNAction.move(to: SCNVector3(Self.restingPosition(old)), duration: 0.18)
            settle.timingMode = .easeInEaseOut
            node.runAction(settle, forKey: "hand")
        }
        hoveredSquare = square
        guard let square, square != heldSquare, let node = pieces[square] else { return }
        var raised = Self.restingPosition(square)
        raised.y += HandTuning.hoverLift
        let rise = SCNAction.move(to: SCNVector3(raised), duration: 0.2)
        rise.timingMode = .easeOut
        node.runAction(rise, forKey: "hand")
    }
}
