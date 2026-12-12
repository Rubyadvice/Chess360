import PencilKit
import os
import SwiftUI

enum ChalkInk: String, CaseIterable, Identifiable {
    case chalk, goldLeaf
    var id: String { rawValue }
    var title: String { self == .chalk ? "Chalk" : "Gold Leaf" }
}

/// The user's board commentary: one drawing per position, so scrubbing replays it.
/// Drawings are stored in a 1000 × 1000 space spanning the board view, so they stay put
/// when the board is resized or rotated.
@MainActor
final class ChalkStore: ObservableObject {
    static let unit: CGFloat = 1000

    struct Mark {
        var drawing: PKDrawing
        var ink: ChalkInk
    }

    @Published private(set) var marks: [String: [Mark]] = [:]

    func marks(for key: String) -> [Mark] { marks[key] ?? [] }

    func add(_ drawing: PKDrawing, ink: ChalkInk, key: String, canvasSize: CGSize) {
        guard !drawing.strokes.isEmpty, canvasSize.width > 0, canvasSize.height > 0 else { return }
        let normalised = drawing.transformed(using: CGAffineTransform(scaleX: Self.unit / canvasSize.width,
                                                                      y: Self.unit / canvasSize.height))
        var list = marks[key] ?? []
        // Consecutive strokes in the same ink share one drawing (one shader pass).
        if let last = list.last, last.ink == ink {
            var merged = last.drawing
            merged.append(normalised)
            list[list.count - 1].drawing = merged
        } else {
            list.append(Mark(drawing: normalised, ink: ink))
        }
        marks[key] = list
        Logger.analysis.debug("Chalk: \(drawing.strokes.count) stroke(s) on \(key, privacy: .public), \(list.count) mark(s)")
    }

    func clear(_ key: String) { marks[key] = nil }
}

/// Finished strokes for the position on screen, rendered through the grain-catching chalk
/// or the gyro-lit gold-leaf shader.
struct ChalkMarksView: View {
    let marks: [ChalkStore.Mark]
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in
                    if let image = Self.render(mark.drawing, size: size, scale: displayScale) {
                        let picture = Image(uiImage: image).resizable().frame(width: size.width, height: size.height)
                        switch mark.ink {
                        case .chalk: picture.dryChalk(grainScale: 0.9, coverage: 0.3, dust: 0.5)
                        case .goldLeaf: picture.goldLeaf(crinkle: 2.4, coverage: 0.2)
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func render(_ drawing: PKDrawing, size: CGSize, scale: CGFloat) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let scaled = drawing.transformed(using: CGAffineTransform(scaleX: size.width / ChalkStore.unit,
                                                                  y: size.height / ChalkStore.unit))
        // Strokes are drawn white; the shaders supply chalk or gold.
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = scaled.image(from: CGRect(origin: .zero, size: size), scale: scale)
        }
        return image
    }
}

/// PencilKit input over the board. It only ever holds the stroke in progress: each finished
/// stroke moves to `ChalkStore` and is redrawn by `ChalkMarksView` with the material shaders.
struct BoardChalkCanvasView: UIViewRepresentable {
    let store: ChalkStore
    let key: String
    let ink: ChalkInk
    /// Draw with a finger as well as Apple Pencil.
    let fingerDrawing: Bool
    /// Velocity-mapped chalk friction audio.
    let friction: Bool

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: BoardChalkCanvasView
        private var committing = false
        private var lastPoint: CGPoint?
        private var lastTime: TimeInterval = 0
        private var speed: Float = 0

        init(_ parent: BoardChalkCanvasView) { self.parent = parent }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !committing, !canvasView.drawing.strokes.isEmpty else { return }
            let drawing = canvasView.drawing
            let size = canvasView.bounds.size
            committing = true
            canvasView.drawing = PKDrawing()
            committing = false
            parent.store.add(drawing, ink: parent.ink, key: parent.key, canvasSize: size)
        }

        /// Pencil speed for the friction loop, smoothed.
        @objc func drawingMoved(_ gesture: UIGestureRecognizer) {
            guard parent.friction else { return }
            let now = CACurrentMediaTime()
            let point = gesture.location(in: gesture.view)
            switch gesture.state {
            case .began:
                lastPoint = point
                lastTime = now
            case .changed:
                if let lastPoint, now > lastTime {
                    let instant = Float(hypot(point.x - lastPoint.x, point.y - lastPoint.y) / (now - lastTime))
                    speed += (instant - speed) * 0.35
                    AnalysisFoley.shared.chalk(speed: speed)
                }
                lastPoint = point
                lastTime = now
            default:
                speed = 0
                lastPoint = nil
                AnalysisFoley.shared.chalk(speed: 0)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.delegate = context.coordinator
        canvas.overrideUserInterfaceStyle = .light
        canvas.drawingGestureRecognizer.addTarget(context.coordinator, action: #selector(Coordinator.drawingMoved(_:)))
        canvas.accessibilityIdentifier = "analysis-chalk-canvas"
        configure(canvas)
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        configure(canvas)
    }

    private func configure(_ canvas: PKCanvasView) {
        canvas.drawingPolicy = fingerDrawing ? .anyInput : .pencilOnly
        // The live stroke previews in near-final colour; the shader pass takes over on lift.
        let color = ink == .chalk ? UIColor(white: 0.97, alpha: 0.85) : UIColor(red: 0.95, green: 0.78, blue: 0.4, alpha: 0.9)
        canvas.tool = PKInkingTool(ink == .chalk ? .pencil : .marker, color: color, width: ink == .chalk ? 9 : 6)
    }
}
