import ModelIO
import SceneKit
import SceneKit.ModelIO
import SwiftUI
import UIKit
import simd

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
        view.update(game: game, flipped: flipped, coordinates: coordinates)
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

    func update(game: ChessGame, flipped: Bool, coordinates: Bool) {
        if self.flipped != flipped {
            self.flipped = flipped
            accessibilityElements = (0..<64).map { boardSquares[Self.readingOrder($0, flipped: flipped)] }
            updateCamera()
        }
        labelsNode.isHidden = !coordinates
        let destinations = game.destinations
        for index in 0..<64 {
            let code = game.squares[index] & 15
            if code != pieceCodes[index] {
                pieces[index]?.removeFromParentNode()
                pieces[index] = makePiece(code, at: index)
                if let node = pieces[index] { board.addChildNode(node) }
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
        cameraNode.look(at: SCNVector3(0, 0.20, 0))
        guard !bounds.isEmpty else { return }
        for square in 0..<64 {
            let rect = projectedFrame(for: square)
            boardSquares[square].accessibilityFrameInContainerSpace = rect
        }
    }

    private func projectedFrame(for square: Int) -> CGRect {
        let center = Self.center(square)
        let corners = [-0.48 as Float, 0.48].flatMap { x in
            [-0.48 as Float, 0.48].map { z in
                projectPoint(SCNVector3(center.x + x, Self.squareHeight, center.z + z))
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

private final class BoardSquareElement: UIAccessibilityElement {
    var action: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        action?()
        return true
    }
}
