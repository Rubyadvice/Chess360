import SwiftUI

/// Everything needed to open Analysis Mode on a snapshot of the current game.
struct AnalysisLaunch: Identifiable {
    let id = UUID()
    let gameData: Data?
    let variant: ChessVariant
    let result: String
    let flipped: Bool
}

/// Where things sit on the tabletop for a given window size.
struct AnalysisLayout {
    enum Style {
        /// Wide landscape (iPad): instrument rail, board and tray, open scorebook side by side.
        case tabletop
        /// Short landscape (iPhone, iPad split view): board, with instruments in a side panel.
        case side
        /// Portrait: board above, primary instruments below, the rest in drawers.
        case stacked
    }

    let style: Style
    let board: CGRect
    let header: CGRect
    /// Instruments: the left rail on the tabletop, otherwise the panel beside or below the board.
    let panel: CGRect
    /// The open scorebook (tabletop only).
    let book: CGRect?

    struct Tuning {
        /// Narrowest safe width that gets the full tabletop.
        static let tabletopWidth: CGFloat = 980
        static let railWidth: CGFloat = 216
        static let margin: CGFloat = 12
    }

    /// `showsBook` false (the live game) gives the scorebook's space to the board.
    init(size: CGSize, insets: EdgeInsets, showsBook: Bool = true) {
        let safe = CGRect(x: insets.leading, y: insets.top,
                          width: max(size.width - insets.leading - insets.trailing, 1),
                          height: max(size.height - insets.top - insets.bottom, 1))
        let landscape = size.width > size.height * 1.1
        let margin = Tuning.margin
        if landscape, safe.width >= Tuning.tabletopWidth {
            style = .tabletop
            panel = CGRect(x: safe.minX + margin, y: safe.minY + margin, width: Tuning.railWidth, height: safe.height - margin * 2)
            let bookWidth = min(max(safe.width * 0.27, 280), 360)
            let bookRect = CGRect(x: safe.maxX - bookWidth - margin, y: safe.minY + margin, width: bookWidth,
                                  height: safe.height - margin * 2)
            book = showsBook ? bookRect : nil
            let right = showsBook ? bookRect.minX - margin : safe.maxX - margin
            header = CGRect(x: panel.maxX + margin, y: safe.minY + 8, width: right - panel.maxX - margin, height: 48)
            let area = CGRect(x: header.minX, y: header.maxY + 4, width: header.width, height: safe.maxY - header.maxY - margin)
            board = Self.fit(area)
        } else if landscape {
            style = .side
            book = nil
            let panelWidth = min(max(safe.width * 0.36, 250), 400)
            panel = CGRect(x: safe.maxX - panelWidth - margin, y: safe.minY + margin,
                           width: panelWidth, height: safe.height - margin * 2)
            header = CGRect(x: safe.minX + margin, y: safe.minY + 8, width: panel.minX - safe.minX - margin * 2, height: 48)
            let area = CGRect(x: safe.minX + margin, y: header.maxY + 4,
                              width: panel.minX - safe.minX - margin * 2, height: safe.maxY - header.maxY - margin)
            board = Self.fit(area)
        } else {
            style = .stacked
            book = nil
            header = CGRect(x: safe.minX + margin, y: safe.minY + 6, width: safe.width - margin * 2, height: 48)
            // Board plus capture tray: a little wider than tall.
            let width = safe.width - 8
            let height = max(min(width / 1.2, (safe.height - header.height) * 0.52), 120)
            board = CGRect(x: safe.midX - width / 2, y: header.maxY + 4, width: width, height: height)
            panel = CGRect(x: safe.minX + margin, y: board.maxY + 6,
                           width: safe.width - margin * 2, height: max(safe.maxY - board.maxY - 10, 60))
        }
    }

    /// Board plus capture tray: a little wider than tall, centred in `area`.
    private static func fit(_ area: CGRect) -> CGRect {
        let height = max(min(area.height, area.width / 1.2), 120)
        let width = min(area.width, height * 1.3)
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }
}

/// Game Analysis Mode: the board on a lamp-lit study table, with physical instruments around it.
struct AnalysisScreen: View {
    enum Drawer: String, Identifiable {
        case scorebook, controls, settings
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var session: AnalysisSession
    @StateObject private var chalk = ChalkStore()
    @ObservedObject private var library = MaterialLibrary.shared
    @AppStorage("ChessMobile.analysisTheme") private var theme: AnalysisMaterialTheme = .classicStudy
    @AppStorage("ChessMobile.coordinates") private var coordinates = true
    @AppStorage("ChessMobile.analysis.spoilerFree") private var spoilerFree = false
    @AppStorage("ChessMobile.analysis.deep") private var deepSearch = true
    @AppStorage("ChessMobile.analysis.ghosts") private var ghosts = true
    @AppStorage("ChessMobile.analysis.fingerChalk") private var fingerChalk = true
    @AppStorage("ChessMobile.analysis.chalkFriction") private var chalkFriction = true
    @AppStorage("ChessMobile.analysis.renderStats") private var renderStats = false
    @State private var flipped: Bool
    @State private var showLab = false
    @State private var drawer: Drawer?
    @State private var chalkMode = false
    @State private var chalkInk: ChalkInk = .chalk
    @State private var cameraRequest = CameraRequest()

    init(launch: AnalysisLaunch) {
        _session = StateObject(wrappedValue: AnalysisSession(gameData: launch.gameData, variant: launch.variant,
                                                             result: launch.result))
        _flipped = State(initialValue: launch.flipped)
    }

    var body: some View {
        // The outer reader respects the safe area so its insets are real; the tabletop
        // below ignores it and is laid out in full-screen coordinates.
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let fullSize = CGSize(width: geometry.size.width + insets.leading + insets.trailing,
                                  height: geometry.size.height + insets.top + insets.bottom)
            let layout = AnalysisLayout(size: fullSize, insets: insets)
            ZStack(alignment: .topLeading) {
                AnalysisBoardView(state: session.boardState, cursor: session.displayIndex, flipped: flipped,
                                  coordinates: coordinates, baked: library.baked, boardRect: layout.board,
                                  ghostLine: ghosts && !spoilerFree ? session.ghostLine : [],
                                  renderStats: renderStats, cameraRequest: cameraRequest)
                    .accessibilityIdentifier("analysis-board")

                ChalkMarksView(marks: chalk.marks(for: session.displayKey))
                    .frame(width: layout.board.width, height: layout.board.height)
                    .position(x: layout.board.midX, y: layout.board.midY)
                if chalkMode {
                    BoardChalkCanvasView(store: chalk, key: session.displayKey, ink: chalkInk,
                                         fingerDrawing: fingerChalk, friction: chalkFriction)
                        .frame(width: layout.board.width, height: layout.board.height)
                        .position(x: layout.board.midX, y: layout.board.midY)
                    chalkTray
                        .position(x: layout.board.midX, y: layout.board.minY + 26)
                }

                if library.baked?.theme != theme {
                    BrassPlate {
                        Label("Preparing \(theme.title)…", systemImage: "hourglass")
                            .font(.system(.subheadline, design: .serif).weight(.semibold))
                    }
                    .position(x: layout.board.midX, y: layout.board.midY)
                    .transition(.opacity)
                }

                header(layout)
                    .frame(width: layout.header.width, height: layout.header.height)
                    .position(x: layout.header.midX, y: layout.header.midY)

                ScrollView {
                    instruments(layout)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: layout.panel.width, height: layout.panel.height)
                .position(x: layout.panel.midX, y: layout.panel.midY)

                if let book = layout.book {
                    LeatherScorebookView(session: session, hideVerdicts: spoilerFree, pan: 0.75)
                        .frame(width: book.width, height: book.height)
                        .position(x: book.midX, y: book.midY)
                }
            }
            .frame(width: fullSize.width, height: fullSize.height)
            .ignoresSafeArea()
            .environment(\.lampSpace, fullSize)
            .onChange(of: geometry.size) { _, _ in LightingEngine.shared.refreshOrientation() }
            .onChange(of: layout.style) { _, style in
                // The scorebook lives on the table in the tabletop layout.
                if style == .tabletop, drawer == .scorebook { drawer = nil }
            }
        }
        .background(Color(theme.backdrop).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.25), value: library.baked?.theme)
        .animation(.easeOut(duration: 0.2), value: chalkMode)
        .sheet(isPresented: $showLab) { MaterialLabView() }
        .sheet(item: $drawer) { drawer in
            drawerContent(drawer)
                .presentationDetents(drawer == .scorebook ? [.medium, .large] : [.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationBackground(Color(red: 0.09, green: 0.06, blue: 0.045))
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            LightingEngine.shared.start()
            AnalysisFoley.shared.start(theme: theme)
            AnalysisFoley.shared.configure(AudioHapticsSettings.shared.config)
            session.deepAnalysis = deepSearch
            session.startAnalysis()
            applyTheme()
        }
        .onDisappear {
            LightingEngine.shared.stop()
            AnalysisFoley.shared.stop()
            session.stopAnalysis()
        }
        .onChange(of: theme) { _, _ in applyTheme() }
        .onChange(of: deepSearch) { _, deep in session.deepAnalysis = deep }
    }

    private func applyTheme() {
        library.prepare(theme)
        AnalysisFoley.shared.setTheme(theme)
        LightingEngine.shared.setMaterialTuning(roughnessScale: theme.roughnessScale, patina: theme.patinaAmount)
    }

    // MARK: Header

    private func header(_ layout: AnalysisLayout) -> some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Label("Close", systemImage: "xmark")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(BrassButtonStyle())
            .accessibilityIdentifier("analysis-close")
            Spacer(minLength: 4)
            BrassPlate {
                VStack(spacing: 0) {
                    Text("GAME ANALYSIS")
                        .font(.system(size: 12, weight: .bold, design: .serif))
                        .tracking(2)
                    Text(theme.subtitle)
                        .font(.system(size: 10, weight: .medium, design: .serif).italic())
                        .lineLimit(1)
                }
            }
            .layoutPriority(-1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button { chalkMode.toggle() } label: {
                Image(systemName: chalkMode ? "pencil.tip.crop.circle.fill" : "pencil.tip")
                    .font(.system(size: 15, weight: .bold))
            }
            .buttonStyle(BrassButtonStyle())
            .accessibilityLabel(chalkMode ? "Finish drawing" : "Draw on the board")
            .accessibilityIdentifier("analysis-chalk")
            Button { drawer = .settings } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 15, weight: .bold))
            }
            .buttonStyle(BrassButtonStyle())
            .accessibilityLabel("Sound and touch settings")
            .accessibilityIdentifier("analysis-settings")
        }
    }

    // MARK: Instruments

    @ViewBuilder
    private func instruments(_ layout: AnalysisLayout) -> some View {
        switch layout.style {
        case .tabletop:
            VStack(spacing: 14) {
                meter
                plyPlate
                jogWheel.frame(width: 150)
                navigation
                plunger
                switches
                ThemeSelectorKnob(theme: $theme, pan: -0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { flipped.toggle() } label: {
                    Label("Flip Board", systemImage: "arrow.up.arrow.down").frame(maxWidth: .infinity)
                }
                .buttonStyle(BrassButtonStyle())
                .accessibilityIdentifier("analysis-flip")
                CameraViewControl { cameraRequest.send($0) }
            }
            .padding(.horizontal, 4)
        case .side, .stacked:
            VStack(spacing: 12) {
                plyPlate
                HStack(alignment: .center, spacing: 12) {
                    meter.frame(maxWidth: 330)
                    jogWheel.frame(width: layout.style == .stacked ? 112 : 96)
                }
                navigation
                plunger
                HStack(spacing: 8) {
                    drawerButton(.scorebook, "Scorebook", "book.closed.fill")
                    drawerButton(.controls, "Controls", "slider.horizontal.3")
                }
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: 560)
        }
    }

    private var meter: some View {
        AnalogEvalMeterView(evaluation: session.evaluation, shuttered: spoilerFree)
    }

    private var plyPlate: some View {
        BrassPlate {
            VStack(spacing: 2) {
                Text(plyCaption)
                    .font(.system(size: 10, weight: .bold, design: .serif))
                    .tracking(1.5)
                Text(session.plyTitle)
                    .font(.system(size: 20, weight: .semibold, design: .serif))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityIdentifier("analysis-ply")
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var plyCaption: String {
        if session.line == .engine {
            return session.variationCursor == 0 ? "ENGINE LINE" : "ENGINE LINE · \(session.variationCursor) OF \(max(session.variation.count - 1, 0))"
        }
        return session.cursor == 0 ? "OPENING POSITION" : "PLY \(session.cursor) OF \(session.moveCount)"
    }

    private var jogWheel: some View {
        BrassJogWheelView(step: { direction in
            guard direction > 0 ? session.canStepForward : session.canStepBack else { return false }
            session.step(direction)
            return true
        }, pan: -0.6)
    }

    private var plunger: some View {
        ClockPlungerView(line: session.line, select: { session.setLine($0) }, pan: -0.5)
    }

    private var navigation: some View {
        HStack(spacing: 8) {
            navigationButton("backward.end.fill", "First position", id: "analysis-first", enabled: session.canStepBack) {
                session.jumpToEnd(false)
            }
            navigationButton("chevron.backward", "Previous move", id: "analysis-previous", enabled: session.canStepBack) {
                session.step(-1)
            }
            navigationButton("chevron.forward", "Next move", id: "analysis-next", enabled: session.canStepForward) {
                session.step(1)
            }
            navigationButton("forward.end.fill", "Last position", id: "analysis-last", enabled: session.canStepForward) {
                session.jumpToEnd(true)
            }
        }
    }

    private var switches: some View {
        HStack(alignment: .top, spacing: 4) {
            BrassToggleSwitch(title: "DEEP\nSEARCH", isOn: $deepSearch, identifier: "analysis-switch-deep")
            BrassToggleSwitch(title: "GHOST\nLINE", isOn: $ghosts, identifier: "analysis-switch-ghosts")
            BrassToggleSwitch(title: "SPOILER\nSHUTTER", isOn: $spoilerFree, identifier: "analysis-switch-spoiler")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background {
            BakedSurfaceView(swatch: .walnut, shape: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.black.opacity(0.5), lineWidth: 1) }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.5), radius: 4, x: 0, y: 3)
    }

    private func navigationButton(_ icon: String, _ label: String, id: String, enabled: Bool,
                                  perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .bold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(BrassButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func drawerButton(_ drawer: Drawer, _ title: String, _ icon: String) -> some View {
        Button { self.drawer = drawer } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity)
        }
        .buttonStyle(BrassButtonStyle())
        .accessibilityIdentifier("analysis-drawer-\(drawer.rawValue)")
    }

    // MARK: Chalk

    private var chalkTray: some View {
        HStack(spacing: 6) {
            ForEach(ChalkInk.allCases) { ink in
                Button { chalkInk = ink } label: {
                    HStack(spacing: 4) {
                        Circle().fill(ink == .chalk ? Color.white : Color(red: 0.95, green: 0.75, blue: 0.35))
                            .frame(width: 8, height: 8)
                            .overlay { Circle().strokeBorder(.black.opacity(0.4), lineWidth: chalkInk == ink ? 2 : 0) }
                        Text(ink.title).lineLimit(1)
                    }
                }
                .buttonStyle(BrassButtonStyle())
                .accessibilityAddTraits(chalkInk == ink ? .isSelected : [])
                .accessibilityIdentifier("analysis-chalk-\(ink.rawValue)")
            }
            Button { chalk.clear(session.displayKey) } label: { Image(systemName: "eraser") }
                .buttonStyle(BrassButtonStyle())
                .accessibilityLabel("Erase drawings on this move")
                .accessibilityIdentifier("analysis-chalk-clear")
            Button { chalkMode = false } label: { Text("Done") }
                .buttonStyle(BrassButtonStyle())
                .accessibilityIdentifier("analysis-chalk-done")
        }
        .font(.system(size: 12, weight: .semibold, design: .serif))
        .fixedSize()
    }

    // MARK: Drawers

    @ViewBuilder
    private func drawerContent(_ drawer: Drawer) -> some View {
        switch drawer {
        case .scorebook:
            LeatherScorebookView(session: session, hideVerdicts: spoilerFree, pan: 0)
                .padding(12)
                .environment(\.lampSpace, CGSize(width: 800, height: 600))
        case .controls:
            ScrollView {
                VStack(spacing: 18) {
                    switches
                    ThemeSelectorKnob(theme: $theme)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { flipped.toggle() } label: {
                        Label("Flip Board", systemImage: "arrow.up.arrow.down").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(BrassButtonStyle())
                    .accessibilityIdentifier("analysis-flip")
                    CameraViewControl { cameraRequest.send($0) }
                }
                .padding(20)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .environment(\.lampSpace, CGSize(width: 800, height: 600))
        case .settings:
            AnalysisSettingsDrawer(theme: $theme, fingerChalk: $fingerChalk, chalkFriction: $chalkFriction,
                                   renderStats: $renderStats) {
                self.drawer = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showLab = true }
            }
            .environment(\.lampSpace, CGSize(width: 800, height: 600))
        }
    }
}

/// The SceneKit tabletop. The view fills the screen; `boardRect` places the board within it.
struct AnalysisBoardView: UIViewRepresentable {
    let state: BoardState
    /// Position index; a change of exactly one animates the move.
    let cursor: Int
    let flipped: Bool
    let coordinates: Bool
    let baked: BakedTheme?
    let boardRect: CGRect
    /// Engine moves still to come, shown as smoked-glass ghosts.
    let ghostLine: [String]
    /// SceneKit's frame-rate and draw-call overlay, for profiling.
    let renderStats: Bool
    /// Side / Standard / Top requests from the view buttons.
    var cameraRequest = CameraRequest()

    final class Coordinator {
        var cursor: Int?
        var cameraRequestID = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WoodenBoardScene {
        let view = WoodenBoardScene()
        view.foley = AnalysisFoley.shared
        view.enableAnalysis()
        return view
    }

    func updateUIView(_ view: WoodenBoardScene, context: Context) {
        view.boardRect = boardRect
        view.showsStatistics = renderStats
        if context.coordinator.cameraRequestID != cameraRequest.id {
            context.coordinator.cameraRequestID = cameraRequest.id
            view.showCameraView(cameraRequest.view)
        }
        var animated = false
        if let previous = context.coordinator.cursor, abs(previous - cursor) == 1 { animated = true }
        context.coordinator.cursor = cursor
        if let baked, view.appliedTheme != baked.theme {
            view.apply(AnalysisSceneMaterials(baked))
            animated = false
        }
        view.update(state: state, flipped: flipped, coordinates: coordinates, animated: animated)
        view.showGhostLine(ghostLine, from: state.squares)
    }
}

/// The live game on the lamp-lit tabletop: the same SceneKit table as Analysis Mode, but
/// interactive, with moves sliding across the felt as they are played.
struct GameTableBoardView: UIViewRepresentable {
    @ObservedObject var game: ChessGame
    let flipped: Bool
    let coordinates: Bool
    var tapsMove = true
    var assistsMoves = false
    let baked: BakedTheme?
    let boardRect: CGRect
    /// Side / Standard / Top requests from the view buttons.
    var cameraRequest = CameraRequest()
    /// The chess clock standing beside the board; nil leaves it off the table.
    var clock: ChessClock?
    var openClockSettings: () -> Void = {}

    final class Coordinator {
        var moveCount: Int?
        var cameraRequestID = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WoodenBoardScene {
        let view = WoodenBoardScene()
        view.foley = AnalysisFoley.shared
        view.enableAnalysis(xray: false)
        return view
    }

    func updateUIView(_ view: WoodenBoardScene, context: Context) {
        view.onTap = { game.tap($0) }
        view.onDrag = { game.drag(from: $0, to: $1) }
        view.canGrab = { game.canPickUp($0) }
        view.isLive = true
        view.tapsMove = tapsMove
        view.assistsMoves = assistsMoves
        view.boardRect = boardRect
        if context.coordinator.cameraRequestID != cameraRequest.id {
            context.coordinator.cameraRequestID = cameraRequest.id
            view.showCameraView(cameraRequest.view)
        }
        // One move played (or taken back) slides; a new or loaded game snaps into place.
        let count = game.labels.count
        let previous = context.coordinator.moveCount
        var animated = previous.map { abs($0 - count) == 1 } ?? false
        context.coordinator.moveCount = count
        // The computer's moves are carried across slowly by hand; the player's own and
        // take-backs slide.
        view.moveStyle = previous.map { count == $0 + 1 } == true && game.lastMoveByComputer ? .hand : .slide
        if let baked, view.appliedTheme != baked.theme {
            view.apply(AnalysisSceneMaterials(baked))
            animated = false
        }
        view.update(state: game.boardState, flipped: flipped, coordinates: coordinates, animated: animated)
        // After the board update, so the clock turns with a flip.
        view.onClockSettings = openClockSettings
        view.attachClock(clock, whiteOnLeft: !flipped)
    }
}

/// Side / Standard / Top camera buttons, with a one-line reminder of the camera gestures.
struct CameraViewControl: View {
    let show: (BoardCameraView) -> Void

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                button("Side", "rectangle.split.1x2", .side, hint: "Level with the board")
                button("Standard", "camera.metering.center.weighted", .standard, hint: "The default view")
                button("Top", "square.grid.3x3", .top, hint: "Straight down onto the board")
                button("Board", "viewfinder", .board, hint: "A close view centred on the board")
            }
            Text("Two fingers up/down: angle · twist: turn · pinch: zoom · three fingers: pan")
                .font(.system(size: 9, weight: .medium, design: .serif).italic())
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
    }

    private func button(_ title: String, _ icon: String, _ view: BoardCameraView, hint: String) -> some View {
        Button { show(view) } label: {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 13, weight: .bold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold, design: .serif))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(BrassButtonStyle())
        .accessibilityLabel("\(title) view")
        .accessibilityHint(hint)
        .accessibilityIdentifier("camera-\(title.lowercased())")
    }
}
