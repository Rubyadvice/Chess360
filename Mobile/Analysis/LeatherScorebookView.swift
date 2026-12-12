import SwiftUI

/// Steps the session one ply at a time toward a target, so a long scrub still glides
/// every piece across the board rather than teleporting.
@MainActor
final class ScrubGlide: ObservableObject {
    struct Tuning {
        /// Seconds per ply when the target is near; far targets speed up to `fastest`.
        static let slowest = 0.11
        static let fastest = 0.035
    }

    private var target: Int?
    private var task: Task<Void, Never>?

    func glide(_ session: AnalysisSession, to ply: Int) {
        target = min(max(ply, 0), session.moveCount)
        if session.line == .engine { session.setLine(.game) }
        guard task == nil else { return }
        task = Task { [weak self, weak session] in
            while let self, let session, let target = self.target, target != session.cursor, !Task.isCancelled {
                let distance = abs(target - session.cursor)
                session.step(target > session.cursor ? 1 : -1)
                let interval = max(Tuning.fastest, Tuning.slowest - Double(distance - 1) * 0.012)
                try? await Task.sleep(for: .seconds(interval))
            }
            self?.task = nil
        }
    }

    func stop() {
        target = nil
        task?.cancel()
        task = nil
    }
}

/// An open tournament scorebook bound in leather: the game in fountain-pen ink, future
/// moves in faint pencil, engine verdicts as red-ink marginalia, and a silk ribbon bookmark.
struct LeatherScorebookView: View {
    @ObservedObject var session: AnalysisSession
    /// Hides engine verdicts while the spoiler shutter is closed.
    var hideVerdicts = false
    var pan: Float = 0.6
    @StateObject private var glide = ScrubGlide()
    @State private var page = 0

    struct Metrics {
        static let rowHeight: CGFloat = 27
        static let numberWidth: CGFloat = 30
        static let marginWidth: CGFloat = 46
        static let header: CGFloat = 52
        static let footer: CGFloat = 20
        static let gutter: CGFloat = 18
    }

    private static let ink = Color(red: 0.07, green: 0.09, blue: 0.22)
    private static let redInk = Color(red: 0.70, green: 0.07, blue: 0.06)
    private static let pencil = Color(red: 0.35, green: 0.34, blue: 0.33)

    /// Black moved first in a set-up position: row 0 starts in the Black column.
    private var blackFirst: Bool { !(session.plies.first?.whiteToMove ?? true) }

    private func slot(of ply: Int) -> (row: Int, column: Int) {
        let index = ply - 1 + (blackFirst ? 1 : 0)
        return (index / 2, index % 2)
    }

    private func ply(row: Int, column: Int) -> Int {
        row * 2 + column + 1 - (blackFirst ? 1 : 0)
    }

    private var rowCount: Int { max(slot(of: max(session.moveCount, 1)).row + 1, 1) }

    var body: some View {
        GeometryReader { geometry in
            let pageRect = CGRect(origin: .zero, size: geometry.size).insetBy(dx: 10, dy: 10)
            let rowsPerPage = max(Int((pageRect.height - Metrics.header - Metrics.footer) / Metrics.rowHeight), 3)
            let currentRow = session.cursor == 0 ? 0 : slot(of: session.cursor).row
            let pageCount = max((rowCount + rowsPerPage - 1) / rowsPerPage, 1)
            ZStack(alignment: .topLeading) {
                cover
                paper(rowsPerPage: rowsPerPage, size: pageRect.size, pageCount: pageCount)
                    .frame(width: pageRect.width, height: pageRect.height)
                    .offset(x: pageRect.minX, y: pageRect.minY)
                ribbon(pageRect: pageRect, rowsPerPage: rowsPerPage, currentRow: currentRow)
                if session.line == .engine {
                    variationSlip
                        .frame(width: pageRect.width - 34)
                        .offset(x: pageRect.minX + 22, y: pageRect.maxY - 132)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onAppear { page = currentRow / rowsPerPage }
            .onChange(of: currentRow / rowsPerPage) { _, newPage in
                guard newPage != page else { return }
                AnalysisFoley.shared.pageFlutter(pan: pan)
                withAnimation(.easeInOut(duration: 0.22)) { page = newPage }
            }
            .onChange(of: rowsPerPage) { _, rows in page = currentRow / rows }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: session.line)
        .onChange(of: session.line) { _, _ in AnalysisFoley.shared.pageFlutter(pan: pan) }
        .onChange(of: session.displayIndex) { old, new in
            // A single forward step inks the new move in.
            guard new == old + 1 else { return }
            AnalysisFoley.shared.penScratch(pan: pan)
            if session.line == .game, !hideVerdicts, session.quality(of: session.cursor) != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { AnalysisFoley.shared.stamp(pan: pan) }
            }
        }
        .onDisappear { glide.stop() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("analysis-scorebook")
    }

    // MARK: Binding and paper

    private var cover: some View {
        BakedSurfaceView(swatch: .leather, shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                // Saddle stitching around the edge.
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(red: 0.85, green: 0.74, blue: 0.52).opacity(0.55),
                                  style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .padding(4)
            }
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.black.opacity(0.5), lineWidth: 1) }
            .compositingGroup()
            .shadow(color: .black.opacity(0.6), radius: 6, x: 0, y: 4)
    }

    private func paper(rowsPerPage: Int, size: CGSize, pageCount: Int) -> some View {
        ZStack(alignment: .topLeading) {
            // Page block: a few sheets peeking out under the open page.
            ForEach(0..<3, id: \.self) { index in
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(red: 0.88, green: 0.84, blue: 0.74))
                    .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
                    .offset(x: CGFloat(3 - index), y: CGFloat(3 - index))
            }
            BakedSurfaceView(swatch: .paper, shape: RoundedRectangle(cornerRadius: 3))
                // Cream cotton stock: warm the neutral paper bake.
                .overlay { Color(red: 0.99, green: 0.93, blue: 0.78).opacity(0.38).allowsHitTesting(false) }
            // Gutter shading where the page curves into the spine.
            LinearGradient(colors: [.black.opacity(0.32), .black.opacity(0.08), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: Metrics.gutter)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 0) {
                header
                    .frame(height: Metrics.header)
                rows(rowsPerPage: rowsPerPage, width: size.width)
                    .id(page)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 14)),
                                            removal: .opacity.combined(with: .offset(x: -14))))
                Spacer(minLength: 0)
                Text("page \(page + 1) of \(pageCount)")
                    .font(.custom("Baskerville-Italic", size: 11))
                    .foregroundStyle(Self.pencil)
                    .frame(maxWidth: .infinity, minHeight: Metrics.footer)
            }
            .padding(.leading, Metrics.gutter)
            .padding(.trailing, 6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Official Score Sheet")
                .font(.custom("SnellRoundhand-Bold", size: 19))
                .foregroundStyle(Self.ink)
                .fountainInk()
            HStack(spacing: 0) {
                columnTitle("No.", width: Metrics.numberWidth)
                columnTitle("White", width: nil)
                columnTitle("Black", width: nil)
                columnTitle(session.result == "*" ? "" : session.result, width: Metrics.marginWidth)
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Self.ink.opacity(0.55)).frame(height: 1) }
        }
        .padding(.top, 8)
        .padding(.horizontal, 4)
    }

    private func columnTitle(_ title: String, width: CGFloat?) -> some View {
        Text(title.uppercased())
            .font(.system(size: 8, weight: .bold, design: .serif))
            .tracking(1.4)
            .foregroundStyle(Self.ink.opacity(0.6))
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .padding(.bottom, 3)
    }

    // MARK: Moves

    private func rows(rowsPerPage: Int, width: CGFloat) -> some View {
        let first = page * rowsPerPage
        return VStack(spacing: 0) {
            ForEach(first..<(first + rowsPerPage), id: \.self) { row in
                moveRow(row)
                    .frame(height: Metrics.rowHeight)
                    .overlay(alignment: .bottom) {
                        // Ruled line.
                        Rectangle().fill(Color(red: 0.36, green: 0.48, blue: 0.70).opacity(0.28)).frame(height: 0.7)
                    }
            }
        }
        .padding(.horizontal, 4)
        .overlay(alignment: .leading) {
            // Column rules.
            GeometryReader { geometry in
                let moveWidth = (geometry.size.width - Metrics.numberWidth - Metrics.marginWidth) / 2
                ForEach([Metrics.numberWidth, Metrics.numberWidth + moveWidth, Metrics.numberWidth + moveWidth * 2], id: \.self) { x in
                    Rectangle().fill(Self.redInk.opacity(x == Metrics.numberWidth ? 0.3 : 0.12))
                        .frame(width: 0.7)
                        .offset(x: x - 2)
                }
            }
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(scrubGesture(rowsPerPage: rowsPerPage, first: first, width: width))
    }

    private func moveRow(_ row: Int) -> some View {
        let plies = [ply(row: row, column: 0), ply(row: row, column: 1)]
        let qualities = plies.map { hideVerdicts ? nil : session.quality(of: $0) }
        let blunder = qualities.contains(.blunder) && plies.contains { $0 <= session.cursor }
        return HStack(spacing: 0) {
            Text(row * 2 + 1 - (blackFirst ? 1 : 0) <= session.moveCount ? "\(row + 1)." : "")
                .font(.custom("Baskerville", size: 13))
                .foregroundStyle(Self.ink.opacity(0.75))
                .frame(width: Metrics.numberWidth, alignment: .leading)
                .overlay(alignment: .leading) {
                    if blunder {
                        HandDrawnCircle(seed: row)
                            .stroke(Self.redInk.opacity(0.85), lineWidth: 1.3)
                            .frame(width: 26, height: 20)
                            .offset(x: -4)
                    }
                }
            moveCell(plies[0], quality: qualities[0])
            moveCell(plies[1], quality: qualities[1])
            HStack(spacing: 2) {
                ForEach(Array(zip(plies, qualities)), id: \.0) { ply, quality in
                    if let quality, ply <= session.cursor {
                        MarginStamp(quality: quality, seed: ply)
                    }
                }
            }
            .frame(width: Metrics.marginWidth, alignment: .leading)
        }
    }

    private func moveCell(_ ply: Int, quality: MoveQuality?) -> some View {
        let label = session.plies.indices.contains(ply) && ply > 0 ? session.plies[ply].label ?? "" : ""
        let inked = ply <= session.cursor
        let current = ply == session.cursor && session.line == .game
        return ZStack(alignment: .leading) {
            if current {
                // Highlighter-yellow wash under the move on the board.
                Capsule().fill(Color(red: 0.98, green: 0.82, blue: 0.32).opacity(0.38))
                    .frame(height: 17)
                    .padding(.trailing, 6)
            }
            // Faint pencil until the cursor reaches it.
            Text(label)
                .font(.custom("Baskerville-Italic", size: 15))
                .foregroundStyle(Self.pencil.opacity(0.28))
            Text(label)
                .font(.custom("Baskerville-SemiBoldItalic", size: 15))
                .foregroundStyle(Self.ink)
                .fountainInk()
                .mask(alignment: .leading) {
                    Rectangle().frame(width: inked ? 140 : 0)
                }
                .animation(.easeOut(duration: 0.18), value: inked)
                .overlay(alignment: .bottomLeading) {
                    if inked, let quality {
                        HandDrawnUnderline(seed: ply, wavy: quality == .blunder)
                            .stroke(quality.isError ? Self.redInk : Color(red: 0.62, green: 0.45, blue: 0.08),
                                    style: StrokeStyle(lineWidth: quality == .brilliant ? 1.6 : 1.2, lineCap: .round))
                            .frame(width: 46, height: 5)
                            .offset(y: 3)
                            .transition(.opacity)
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label.isEmpty ? "" : "\(AnalysisSession.moveTitle(ply: ply, label: label))\(quality.map { ", \(Self.spoken($0))" } ?? "")")
        .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if !label.isEmpty { glide.glide(session, to: ply) } }
        .accessibilityHidden(label.isEmpty)
    }

    private static func spoken(_ quality: MoveQuality) -> String {
        switch quality {
        case .brilliant: "brilliant"
        case .dubious: "dubious"
        case .mistake: "mistake"
        case .blunder: "blunder"
        }
    }

    /// Drag (or tap) along the moves: the board glides ply by ply to the move under the finger.
    private func scrubGesture(rowsPerPage: Int, first: Int, width: CGFloat) -> some Gesture {
        // `rows` sits inside the gutter, trailing inset and its own 4 pt padding.
        let moveWidth = (width - Metrics.gutter - 6 - 8 - Metrics.numberWidth - Metrics.marginWidth) / 2
        return DragGesture(minimumDistance: 0)
            .onChanged { value in
                let row = first + min(max(Int(value.location.y / Metrics.rowHeight), 0), rowsPerPage - 1)
                let column = value.location.x - 4 - Metrics.numberWidth > moveWidth ? 1 : 0
                let target = min(max(ply(row: row, column: column), 0), session.moveCount)
                glide.glide(session, to: target)
            }
    }

    // MARK: Ribbon

    private func ribbon(pageRect: CGRect, rowsPerPage: Int, currentRow: Int) -> some View {
        let rowInPage = currentRow - page * rowsPerPage
        let visible = (0..<rowsPerPage).contains(rowInPage)
        let y = pageRect.minY + Metrics.header + (CGFloat(visible ? rowInPage : 0) + 0.85) * Metrics.rowHeight
        let x = pageRect.maxX - 16
        return SilkRibbon()
            .frame(width: 11, height: max(y - pageRect.minY + 18, 30))
            .offset(x: x, y: pageRect.minY - 14)
            .shadow(color: .black.opacity(0.35), radius: 1.5, x: 1, y: 1.5)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: y)
            .contentShape(Rectangle().inset(by: -14))
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { value in
                let localY = value.location.y + pageRect.minY - 14 - pageRect.minY - Metrics.header
                let row = page * rowsPerPage + min(max(Int(localY / Metrics.rowHeight), 0), rowsPerPage - 1)
                glide.glide(session, to: min(ply(row: row, column: session.cursor == 0 ? 0 : slot(of: session.cursor).column),
                                              session.moveCount))
            })
            .accessibilityLabel("Silk bookmark")
            .accessibilityIdentifier("analysis-ribbon")
    }

    // MARK: Engine line

    private var variationSlip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Engine line")
                    .font(.custom("SnellRoundhand-Bold", size: 16))
                    .foregroundStyle(Self.ink)
                Spacer()
                if let evaluation = session.evaluation, !hideVerdicts {
                    Text("\(evaluation.label) · d\(evaluation.depth)")
                        .font(.custom("Baskerville-Italic", size: 12))
                        .foregroundStyle(Self.ink.opacity(0.7))
                }
            }
            if session.variation.count > 1 {
                FlowingMoves(moves: Array(session.variation.dropFirst()).map { $0.label ?? "" },
                             firstPly: session.cursor + 1, selected: session.variationCursor - 1) { index in
                    session.jumpVariation(to: index + 1)
                }
            } else {
                Text(session.evaluation == nil ? "The engine is still thinking…" : "No continuation: the game is over.")
                    .font(.custom("Baskerville-Italic", size: 13))
                    .foregroundStyle(Self.pencil)
            }
        }
        .padding(10)
        .background {
            // An index card tucked into the page.
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(red: 0.98, green: 0.96, blue: 0.90))
                .overlay(alignment: .top) {
                    Rectangle().fill(Self.redInk.opacity(0.4)).frame(height: 0.8).offset(y: 30)
                }
                .shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 2)
        }
        .rotationEffect(.degrees(-1.2))
        .accessibilityIdentifier("analysis-variation-slip")
    }
}

/// Engine-line moves set like handwriting, wrapping as needed.
private struct FlowingMoves: View {
    let moves: [String]
    let firstPly: Int
    let selected: Int
    let tap: (Int) -> Void

    var body: some View {
        WrapLayout(spacing: 6, lineSpacing: 3) {
            ForEach(Array(moves.enumerated()), id: \.offset) { index, move in
                let ply = firstPly + index
                let number = ply % 2 == 1 ? "\((ply + 1) / 2). " : (index == 0 ? "\((ply + 1) / 2)… " : "")
                Button { tap(index) } label: {
                    Text(number + move)
                        .font(.custom(index == selected ? "Baskerville-BoldItalic" : "Baskerville-Italic", size: 14))
                        .foregroundStyle(Color(red: 0.07, green: 0.09, blue: 0.22).opacity(index <= selected ? 1 : 0.55))
                        .padding(.horizontal, 2)
                        .background {
                            if index == selected {
                                Capsule().fill(Color(red: 0.98, green: 0.82, blue: 0.32).opacity(0.4))
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Minimal flow layout for the engine-line slip.
private struct WrapLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? 300, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(width: bounds.width, subviews: subviews)
        for (subview, origin) in zip(subviews, arrangement.origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            widest = max(widest, x)
            lineHeight = max(lineHeight, size.height)
        }
        return (CGSize(width: min(widest, width), height: y + lineHeight), origins)
    }
}

// MARK: - Marginalia

/// A rubber-stamped mark in the margin: uneven ink, slightly askew.
private struct MarginStamp: View {
    let quality: MoveQuality
    let seed: Int

    var body: some View {
        let color = quality.isError ? Color(red: 0.72, green: 0.08, blue: 0.07) : Color(red: 0.10, green: 0.38, blue: 0.20)
        let tilt = Double((seed &* 37) % 11) - 5
        Text(quality.rawValue)
            .font(.system(size: 11, weight: .black, design: .serif))
            .foregroundStyle(color)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(color, lineWidth: 1.2) }
            .dryChalk(grainScale: 1.6, seed: CGFloat(seed % 17), coverage: 0.18, dust: 0)
            .rotationEffect(.degrees(tilt))
            .transition(.scale(scale: 1.4).combined(with: .opacity))
            .accessibilityHidden(true)
    }
}

/// A fountain-pen underline with a little hand tremor; `wavy` for blunders.
private struct HandDrawnUnderline: Shape {
    let seed: Int
    let wavy: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let wobble = CGFloat((seed &* 7919) % 7) / 10 - 0.3
        path.move(to: CGPoint(x: 0, y: rect.midY + wobble))
        let steps = 12
        for index in 1...steps {
            let t = CGFloat(index) / CGFloat(steps)
            let wave = wavy ? sin(t * .pi * 6) * rect.height * 0.45 : sin(t * .pi + wobble) * 0.8
            path.addLine(to: CGPoint(x: rect.width * t, y: rect.midY + wave - t * wobble * 2))
        }
        return path
    }
}

/// A hasty ring around a move number: not quite closed, not quite round.
private struct HandDrawnCircle: Shape {
    let seed: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let start = Double((seed &* 53) % 360) * .pi / 180
        for index in 0...40 {
            let t = Double(index) / 40
            let angle = start + t * 2.15 * .pi
            let r = 1 + 0.05 * sin(angle * 3 + Double(seed))
            let point = CGPoint(x: rect.midX + rect.width / 2 * CGFloat(cos(angle) * r),
                                y: rect.midY + rect.height / 2 * CGFloat(sin(angle) * r))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// Braided crimson silk with a swallowtail end.
private struct SilkRibbon: View {
    var body: some View {
        Canvas { context, size in
            var shape = Path()
            shape.move(to: .zero)
            shape.addLine(to: CGPoint(x: size.width, y: 0))
            shape.addLine(to: CGPoint(x: size.width, y: size.height))
            shape.addLine(to: CGPoint(x: size.width / 2, y: size.height - size.width * 0.8))
            shape.addLine(to: CGPoint(x: 0, y: size.height))
            shape.closeSubpath()
            context.clip(to: shape)
            context.fill(shape, with: .linearGradient(
                Gradient(colors: [Color(red: 0.42, green: 0.03, blue: 0.06), Color(red: 0.78, green: 0.12, blue: 0.15),
                                  Color(red: 0.50, green: 0.04, blue: 0.08)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
            // Braid: fine diagonal twill.
            var y: CGFloat = -size.width
            while y < size.height {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y + size.width * 0.7))
                context.stroke(line, with: .color(.black.opacity(0.16)), lineWidth: 0.8)
                y += 3
            }
            // Sheen down the middle.
            context.fill(Path(CGRect(x: size.width * 0.35, y: 0, width: size.width * 0.18, height: size.height)),
                         with: .color(.white.opacity(0.14)))
        }
    }
}
