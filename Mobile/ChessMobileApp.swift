import SwiftUI
import UniformTypeIdentifiers

@main
struct ChessMobileApp: App {
    init() {
        // Analysis Mode foley is synthesised once, in the background, at launch.
        TactileSoundEngine.shared.prepare()
    }

    var body: some Scene {
        WindowGroup {
            ChessScreen()
        }
    }
}

private let accent = Color(red: 0.80, green: 0.94, blue: 0.57)
private let screenColor = Color(red: 0.075, green: 0.095, blue: 0.085)
private let panel = Color(red: 0.108, green: 0.132, blue: 0.115)

enum BoardPalette: String, CaseIterable, Identifiable {
    case moss = "Moss", slate = "Slate", walnut = "Walnut"
    var id: String { rawValue }

    var light: Color {
        switch self {
        case .moss: Color(red: 0.83, green: 0.85, blue: 0.70)
        case .slate: Color(red: 0.83, green: 0.86, blue: 0.88)
        case .walnut: Color(red: 0.87, green: 0.75, blue: 0.59)
        }
    }

    var dark: Color {
        switch self {
        case .moss: Color(red: 0.38, green: 0.49, blue: 0.35)
        case .slate: Color(red: 0.36, green: 0.46, blue: 0.54)
        case .walnut: Color(red: 0.52, green: 0.33, blue: 0.23)
        }
    }
}

struct ChessScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var game = ChessGame()
    @AppStorage("ChessMobile.palette") private var palette: BoardPalette = .moss
    @AppStorage("ChessMobile.woodenBoard") private var woodenBoard = true
    @AppStorage("ChessMobile.coordinates") private var coordinates = true
    @AppStorage("ChessMobile.speak") private var speak = false
    @State private var flipped = false
    @State private var showNew = false
    @State private var showSettings = false
    @State private var confirmForget = false
    @State private var showHistory = false
    @State private var showImport = false
    @State private var exportDocument: ChessTransfer?
    @State private var exportType = ChessTransfer.gameType
    @State private var showExport = false
    @State private var fileError: String?
    @State private var showResign = false
    @State private var showDraw = false
    @State private var analysis: AnalysisLaunch?
    @AppStorage("ChessMobile.analysisTheme") private var tableTheme: AnalysisMaterialTheme = .classicStudy
    @ObservedObject private var library = MaterialLibrary.shared
    @State private var cameraRequest = CameraRequest()
    @StateObject private var clock = ChessClock()
    @State private var showClockSettings = false
    @State private var showControls = false

    var body: some View {
        Group {
            if woodenBoard {
                tabletop
            } else {
                classicLayout.background(screenColor.ignoresSafeArea())
            }
        }
        .preferredColorScheme(.dark)
        .tint(accent)
        .sheet(isPresented: $showNew) {
            NewGameSheet(variant: game.variant, players: game.players, level: game.level) { variant, players, level in
                flipped = players == .computerWhite
                game.newGame(variant: variant, players: players, level: level)
            }
        }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .sheet(isPresented: $showClockSettings) { ChessClockSettingsSheet(clock: clock) }
        .fullScreenCover(item: $analysis, onDismiss: { game.activate() }) { launch in
            AnalysisScreen(launch: launch)
        }
        .sheet(isPresented: $showHistory) {
            NavigationStack {
                MoveHistory(labels: game.labels)
                    .padding()
                    .background(screenColor)
                    .navigationTitle("Move History")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showHistory = false } } }
            }
        }
        .confirmationDialog("Promote pawn", isPresented: Binding(
            get: { !game.promotions.isEmpty },
            set: { if !$0 { game.cancelPromotion() } }
        ), titleVisibility: .visible) {
            ForEach(game.promotions) { move in
                if let promotion = move.promotion, let piece = ChessPiece.promotion(promotion, white: game.whiteToMove) {
                    Button(piece.name) { game.promote(move) }
                }
            }
        }
        .fileImporter(isPresented: $showImport, allowedContentTypes: [ChessTransfer.gameType]) { result in
            do {
                openGame(at: try result.get())
            } catch { showFileError(error) }
        }
        .onOpenURL { openGame(at: $0) }
        .fileExporter(isPresented: $showExport, document: exportDocument, contentType: exportType,
                      defaultFilename: "Vienna Chess Game") { result in
            if case let .failure(error) = result { showFileError(error) }
        }
        .alert("Resign this game?", isPresented: $showResign) {
            Button("Resign", role: .destructive) { game.resign() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Do both players agree to a draw?", isPresented: $showDraw) {
            Button("Agree to Draw") { game.agreeDraw() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Vienna Chess Files", isPresented: Binding(
            get: { fileError != nil },
            set: { if !$0 { fileError = nil } }
        )) {
            Button("OK") { fileError = nil }
        } message: {
            Text(fileError ?? "")
        }
        .onAppear {
            flipped = game.players == .computerWhite
            game.activate()
            clock.onFlag = { [weak g = game] side in g?.loseOnTime(white: side == .white) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { game.activate() }
            if phase == .background {
                game.suspend()
                clock.pause()
            }
        }
        // The board presses the clock: each move made stops the mover's time.
        .onChange(of: game.labels.count) { old, new in syncClock(from: old, to: new) }
        .onChange(of: game.gameID) { _, _ in clock.reset() }
        .onChange(of: game.gameOver) { _, over in if over { clock.stop() } }
        .onChange(of: clock.enabled) { _, on in if !on { clock.reset() } }
        .onChange(of: woodenBoard) { _, _ in clock.reset() }
    }

    /// The flat, app-style layout used with the 2D board.
    private var classicLayout: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let sideBySide = width >= 770 || (width >= 620 && height < 530)
            VStack(spacing: 0) {
                header(compact: height < 520)
                ScrollView {
                    if sideBySide {
                        let boardSize = max(240, min(690, width - 320, height - 122 - (game.variant == .crazyhouse ? 114 : 0)))
                        HStack(alignment: .top, spacing: width >= 900 ? 36 : 20) {
                            boardColumn(size: boardSize, showStatus: false)
                                .frame(width: boardSize)
                            sidebar
                                .frame(minWidth: 230, idealWidth: 300, maxWidth: 340)
                        }
                        .frame(maxWidth: 1120)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                    } else {
                        let boardSize = min(660, width - 32)
                        VStack(spacing: 16) {
                            boardColumn(size: boardSize, showStatus: true)
                            actionBar
                            recentMoves
                        }
                        .frame(width: boardSize)
                        .padding(.vertical, 14)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.top)
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: Tabletop

    /// The 3D board on the lamp-lit study table, with brass controls. Analysis Mode adds the
    /// scorebook and instruments on top of the same table.
    private var tabletop: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let fullSize = CGSize(width: geometry.size.width + insets.leading + insets.trailing,
                                  height: geometry.size.height + insets.top + insets.bottom)
            let layout = TableLayout(size: fullSize, insets: insets, reserves: game.variant == .crazyhouse)
            ZStack(alignment: .topLeading) {
                GameTableBoardView(game: game, flipped: flipped, coordinates: coordinates,
                                   baked: library.baked, boardRect: layout.board,
                                   cameraRequest: cameraRequest,
                                   clock: clock.enabled ? clock : nil,
                                   openClockSettings: { showClockSettings = true })

                if library.baked?.theme != tableTheme {
                    BrassPlate {
                        Label("Preparing \(tableTheme.title)…", systemImage: "hourglass")
                            .font(.system(.subheadline, design: .serif).weight(.semibold))
                    }
                    .position(x: layout.board.midX, y: layout.board.midY)
                    .transition(.opacity)
                }

                tableHeader
                    // Satin brass up here: the lamp's glint is only just there.
                    .environment(\.brassShine, 0.15)
                    .frame(width: layout.header.width, height: layout.header.height)
                    .position(x: layout.header.midX, y: layout.header.midY)

                if let reserves = layout.reserves {
                    VStack(spacing: 6) {
                        reserveRow(white: !flipped)
                        reserveRow(white: flipped)
                    }
                    .frame(width: reserves.width)
                    .position(x: reserves.midX, y: reserves.midY)
                }
            }
            .frame(width: fullSize.width, height: fullSize.height)
            .ignoresSafeArea()
            .environment(\.lampSpace, fullSize)
            .onChange(of: geometry.size) { _, _ in LightingEngine.shared.refreshOrientation() }
        }
        .background(Color(tableTheme.backdrop).ignoresSafeArea())
        .animation(.easeOut(duration: 0.25), value: library.baked?.theme)
        .onAppear(perform: startTable)
        .onDisappear(perform: stopTable)
        .onChange(of: tableTheme) { _, _ in applyTableTheme() }
    }

    private func startTable() {
        LightingEngine.shared.start()
        AnalysisFoley.shared.start(theme: tableTheme)
        AnalysisFoley.shared.configure(AudioHapticsSettings.shared.config)
        applyTableTheme()
    }

    private func stopTable() {
        LightingEngine.shared.stop()
        AnalysisFoley.shared.stop()
    }

    private func applyTableTheme() {
        library.prepare(tableTheme)
        AnalysisFoley.shared.setTheme(tableTheme)
        LightingEngine.shared.setMaterialTuning(roughnessScale: tableTheme.roughnessScale, patina: tableTheme.patinaAmount)
    }

    /// The only controls left on the table: Undo and the table style on the left, the status
    /// plaque in the middle, everything else behind Controls and the game menu on the right.
    private var tableHeader: some View {
        HStack(spacing: 8) {
            Button { game.undo() } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 24, height: 20)
            }
            .buttonStyle(BrassButtonStyle())
            .disabled(!game.canUndo)
            .keyboardShortcut("z", modifiers: .command)
            .accessibilityLabel("Undo")
            .accessibilityIdentifier("undo")

            Menu {
                Picker("Table Style", selection: $tableTheme) {
                    ForEach(AnalysisMaterialTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
            } label: {
                Image(systemName: "paintpalette")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 24, height: 20)
            }
            .menuStyle(.button)
            .buttonStyle(BrassButtonStyle())
            .accessibilityLabel("Table style")
            .accessibilityValue(tableTheme.title)
            .accessibilityIdentifier("table-style")

            BrassPlate {
                VStack(spacing: 1) {
                    Text("VIENNA CHESS")
                        .font(.system(size: 12, weight: .bold, design: .serif))
                        .tracking(2.5)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(game.gameOver ? accent : game.whiteToMove ? .white : .black)
                            .overlay { Circle().strokeBorder(.black.opacity(0.55), lineWidth: 1) }
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(game.status)
                            .font(.system(size: 11, weight: .semibold, design: .serif).italic())
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .accessibilityIdentifier("game-status")
                        if game.thinking { ProgressView().controlSize(.mini).tint(.black) }
                    }
                }
            }
            .frame(maxWidth: 300)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Button { showControls = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 24, height: 20)
            }
            .buttonStyle(BrassButtonStyle())
            .accessibilityLabel("Game controls")
            .accessibilityIdentifier("game-controls")
            .popover(isPresented: $showControls, arrowEdge: .top) {
                tableControls
                    .presentationCompactAdaptation(.popover)
                    .presentationBackground(Color(white: 0.11))
            }

            Menu { menuItems } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 24, height: 20)
            }
            .menuStyle(.button)
            .buttonStyle(BrassButtonStyle())
            .accessibilityLabel("Game menu")
            .accessibilityIdentifier("game-menu")
        }
    }

    /// Everything tucked away behind the Controls button.
    private var tableControls: some View {
        ScrollView {
            VStack(spacing: 12) {
                tableStatus
                tableActions
                tableHistory
                CameraViewControl { cameraRequest.send($0) }
            }
            .padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 320)
        .frame(maxHeight: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Closes the controls before acting, so a sheet the action opens isn't refused while the
    /// popover is still on screen.
    private func fromControls(_ action: @escaping () -> Void) {
        showControls = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: action)
    }

    private var tableStatus: some View {
        BrassPlate {
            VStack(spacing: 3) {
                Text("\(game.variant.title) · \(game.players.title)".uppercased())
                    .font(.system(size: 9, weight: .bold, design: .serif))
                    .tracking(1.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                HStack(spacing: 7) {
                    Circle()
                        .fill(game.gameOver ? accent : game.whiteToMove ? .white : .black)
                        .overlay { Circle().strokeBorder(.black.opacity(0.55), lineWidth: 1) }
                        .frame(width: 11, height: 11)
                        .accessibilityHidden(true)
                    Text(game.status)
                        .font(.system(size: 18, weight: .semibold, design: .serif))
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .accessibilityIdentifier("game-status")
                    if game.thinking { ProgressView().controlSize(.small).tint(.black) }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var tableActions: some View {
        let showsPause = !game.gameOver && (!game.isHumanTurn || game.players == .twoComputers)
        return VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                tableAction("Hint", "lightbulb", enabled: game.canHint, id: "hint") {
                    game.requestHint()
                    showControls = false
                }
                tableAction("Flip", "arrow.up.arrow.down", id: "flip") { flipped.toggle() }
                tableAction("New", "plus", id: "new-game") { fromControls { showNew = true } }
                if showsPause {
                    tableAction(game.computerPaused ? "Resume" : "Pause", game.computerPaused ? "play.fill" : "pause.fill",
                                id: "pause") { game.toggleComputer() }
                }
            }
            Button { fromControls { openAnalysis() } } label: {
                Label("Analyze Game", systemImage: "scope")
                    .font(.system(size: 14, weight: .semibold, design: .serif))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(BrassButtonStyle())
            .accessibilityIdentifier("analyze")
        }
    }

    private func tableAction(_ title: String, _ icon: String, enabled: Bool = true, id: String,
                             perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 15, weight: .bold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .serif))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(BrassButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private var tableHistory: some View {
        Button { fromControls { showHistory = true } } label: {
            HStack(spacing: 8) {
                Image(systemName: "list.number")
                Text("Moves").font(.system(size: 13, weight: .semibold, design: .serif))
                Spacer(minLength: 4)
                if let recent = game.labels.last {
                    Text(recent).font(.system(size: 13, design: .monospaced)).lineLimit(1)
                }
                Image(systemName: "chevron.right").font(.caption2.weight(.bold))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(BrassButtonStyle())
        .accessibilityIdentifier("move-history")
    }

    /// The clock lives on the 3D table; elsewhere it stays out of the game.
    private var clockActive: Bool { woodenBoard && clock.enabled }

    private func syncClock(from old: Int, to new: Int) {
        guard clockActive else { return }
        if new == old + 1 {
            // The side that just moved is the one not to move now.
            clock.press(game.whiteToMove ? .black : .white)
        } else if new == 0 {
            clock.reset()
        } else if new < old {
            clock.takeBack(plies: old - new, sideToMove: game.whiteToMove ? .white : .black)
        } else {
            clock.reset()
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("New Game", systemImage: "plus.square") { showNew = true }
            .keyboardShortcut("n")
        Button("Open Saved Game", systemImage: "folder") { showImport = true }
            .keyboardShortcut("o")
        Button("Save Game", systemImage: "square.and.arrow.down") { export(ChessTransfer.gameType) }
            .keyboardShortcut("s")
        Button("Export PGN", systemImage: "square.and.arrow.up") { export(ChessTransfer.pgnType) }
        Divider()
        Button("Analyze Game", systemImage: "scope") { openAnalysis() }
            .keyboardShortcut("a", modifiers: [.command, .shift])
        Button("Settings", systemImage: "gearshape") { showSettings = true }
        if woodenBoard {
            Button("Chess Clock", systemImage: "timer") { showClockSettings = true }
        }
        if !game.gameOver && game.isHumanTurn {
            Divider()
            if game.players == .twoPlayers {
                Button("Agree to Draw", systemImage: "equal") { showDraw = true }
            }
            Button("Resign", systemImage: "flag", role: .destructive) { showResign = true }
        }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkerboard.rectangle")
                .font(.system(size: compact ? 21 : 26, weight: .semibold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text("Vienna Chess")
                .font(.system(size: compact ? 25 : 33, weight: .semibold, design: .serif))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel("Game menu")
            .accessibilityIdentifier("game-menu")
        }
        .frame(maxWidth: 1120)
        .padding(.horizontal, 20)
        .padding(.vertical, compact ? 0 : 8)
        .frame(maxWidth: .infinity)
    }

    private var status: some View {
        HStack(spacing: 11) {
            Circle()
                .fill(game.gameOver ? accent : game.whiteToMove ? .white : .black)
                .overlay { Circle().strokeBorder(.white.opacity(0.45), lineWidth: 1) }
                .frame(width: 12, height: 12)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(game.status)
                    .font(.headline)
                    .accessibilityIdentifier("game-status")
                Text("\(game.variant.title) · \(game.players.title)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if game.thinking { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 15))
    }

    private func boardColumn(size: CGFloat, showStatus: Bool) -> some View {
        VStack(spacing: 9) {
            if showStatus { status.padding(.bottom, 4) }
            if game.variant == .crazyhouse { reserveRow(white: flipped) }
            Group {
                if woodenBoard {
                    WoodenChessBoard(game: game, flipped: flipped, coordinates: coordinates)
                        .background {
                            LinearGradient(colors: [Color(white: 0.61), Color(white: 0.25), Color(white: 0.19)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                } else {
                    ChessBoardView(game: game, palette: palette, flipped: flipped, coordinates: coordinates)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.13)).allowsHitTesting(false) }
            if game.variant == .crazyhouse { reserveRow(white: !flipped) }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 15) {
            status
            actionBar
            HStack {
                Text("Move History").font(.headline)
                Spacer()
                if !game.labels.isEmpty {
                    Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right") { showHistory = true }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Expand move history")
                }
            }
            .padding(.top, 5)
            MoveHistory(labels: game.labels)
                .frame(minHeight: 150, maxHeight: 360)
                .background(panel, in: RoundedRectangle(cornerRadius: 15))
        }
    }

    private var actionBar: some View {
        HStack(spacing: 4) {
            action("Undo", "arrow.uturn.backward", enabled: game.canUndo, id: "undo") { game.undo() }
                .keyboardShortcut("z", modifiers: .command)
            action("Hint", "lightbulb", enabled: game.canHint, id: "hint") { game.requestHint() }
            action("Flip", "arrow.left.arrow.right", id: "flip") { flipped.toggle() }
            action("New", "plus", id: "new-game") { showNew = true }
            action("Analyze", "scope", id: "analyze") { openAnalysis() }
            if !game.gameOver && (!game.isHumanTurn || game.players == .twoComputers) {
                action(game.computerPaused ? "Resume" : "Pause",
                       game.computerPaused ? "play" : "pause",
                       id: "pause") { game.toggleComputer() }
            }
        }
        .padding(5)
        .background(panel, in: RoundedRectangle(cornerRadius: 15))
    }

    private func action(_ title: String, _ icon: String, enabled: Bool = true, id: String,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium))
                Text(title).font(.caption2.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 45)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? accent : .secondary)
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }

    private var recentMoves: some View {
        Button { showHistory = true } label: {
            HStack(spacing: 9) {
                Image(systemName: "list.number")
                Text("Move History").font(.subheadline.weight(.semibold))
                Spacer()
                if let recent = game.labels.last {
                    Text(recent).font(.system(.subheadline, design: .monospaced)).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.caption2)
            }
            .padding(13)
            .frame(minHeight: 44)
            .background(panel, in: RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("move-history")
    }

    private func reserveRow(white: Bool) -> some View {
        HStack(spacing: 7) {
            Text(white ? "White reserve" : "Black reserve")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 3)
            ForEach(2...6, id: \.self) { type in
                let code = UInt8(type + (white ? 0 : 8))
                if let piece = ChessPiece(code) {
                    let count = game.reserves[Int(code)]
                    Button { game.chooseReserve(piece) } label: {
                        HStack(spacing: 2) {
                            Text(piece.glyph).font(.system(size: 21))
                            Text("\(count)").font(.caption2.monospacedDigit())
                        }
                        .frame(minWidth: 38, minHeight: 44)
                        .foregroundStyle(game.selectedReserve == piece ? accent : .primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(count == 0 || game.whiteToMove != white || !game.isHumanTurn || game.gameOver)
                    .opacity(count == 0 ? 0.30 : 1)
                    .accessibilityLabel("\(piece.name) in \(white ? "White" : "Black") reserve, \(count)")
                }
            }
        }
        .padding(.horizontal, 7)
        .background(panel, in: RoundedRectangle(cornerRadius: 9))
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Picker("Board style", selection: $woodenBoard) {
                    Text("Classic Wood 3D").tag(true)
                    Text("Flat").tag(false)
                }
                if !woodenBoard {
                    Picker("Board palette", selection: $palette) {
                        ForEach(BoardPalette.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Toggle("Show coordinates", isOn: $coordinates)
                Toggle("Speak moves", isOn: $speak)
                Section {
                    Button("Forget How I Play", role: .destructive) { confirmForget = true }
                        .confirmationDialog("Forget how you play?", isPresented: $confirmForget, titleVisibility: .visible) {
                            Button("Forget", role: .destructive) { game.forgetPlayer() }
                        } message: {
                            Text("The computer will learn your level again over your next few games.")
                        }
                } footer: {
                    Text("“Matches you” learns your level from your games. What it learns stays on this device.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } } }
        }
    }

    private func openAnalysis() {
        game.suspend()
        analysis = AnalysisLaunch(gameData: game.data(as: ChessTransfer.gameType), variant: game.variant,
                                  result: game.result, flipped: flipped)
    }

    private func openGame(at url: URL) {
        do {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            try game.open(Data(contentsOf: url))
            flipped = game.players == .computerWhite
        } catch { showFileError(error) }
    }

    private func export(_ type: UTType) {
        guard let data = game.data(as: type) else {
            fileError = "The current game could not be exported."
            return
        }
        exportType = type
        exportDocument = ChessTransfer(data: data)
        showExport = true
    }

    private func showFileError(_ error: Error) {
        if (error as NSError).code != NSUserCancelledError { fileError = error.localizedDescription }
    }
}

struct ChessBoardView: View {
    @ObservedObject var game: ChessGame
    let palette: BoardPalette
    let flipped: Bool
    let coordinates: Bool

    var body: some View {
        GeometryReader { geometry in
            let tile = geometry.size.width / 8
            VStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { column in
                            squareView(row: row, column: column, size: tile)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .coordinateSpace(name: "chess-board")
            .simultaneousGesture(DragGesture(minimumDistance: 10, coordinateSpace: .named("chess-board"))
                .onEnded { drag in
                    if let start = square(at: drag.startLocation, tile: tile),
                       let end = square(at: drag.location, tile: tile) {
                        game.drag(from: start, to: end)
                    }
                })
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chessboard")
    }

    private func index(row: Int, column: Int) -> Int {
        flipped ? row * 8 + (7 - column) : (7 - row) * 8 + column
    }

    private func square(at point: CGPoint, tile: CGFloat) -> Int? {
        guard point.x >= 0, point.y >= 0, point.x < tile * 8, point.y < tile * 8 else { return nil }
        return index(row: Int(point.y / tile), column: Int(point.x / tile))
    }

    private func squareView(row: Int, column: Int, size: CGFloat) -> some View {
        let square = index(row: row, column: column)
        let piece = ChessPiece(game.squares[square])
        let coordinate = ChessMove.name(of: square)
        let light = (row + column) % 2 == 0
        let base = light ? palette.light : palette.dark
        let label = light ? palette.dark.opacity(0.95) : palette.light
        let selected = game.selectedSquare == square
        let target = game.destinations.contains(square)
        let last = game.lastMove?.source == square || game.lastMove?.destination == square
        let hint = game.hint?.source == square || game.hint?.destination == square
        let checked = game.inCheck && piece?.type == 1 && piece?.white == game.whiteToMove
        return Button { game.tap(square) } label: {
            ZStack {
                base
                if last { accent.opacity(0.34) }
                if checked { Color(red: 0.83, green: 0.29, blue: 0.22).opacity(0.76) }
                if selected { accent.opacity(0.78) }
                if let piece { glyph(piece, size: size) }
                if target {
                    if piece == nil {
                        Circle().fill(.black.opacity(0.27)).frame(width: size * 0.23)
                    } else {
                        Circle().strokeBorder(.black.opacity(0.32), lineWidth: size * 0.075).padding(size * 0.04)
                    }
                }
                if hint {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(Color(red: 1, green: 0.81, blue: 0.37), lineWidth: 3)
                        .padding(3)
                }
            }
            .overlay(alignment: .topLeading) {
                if coordinates && column == 0 {
                    Text(String(coordinate.suffix(1))).padding(2).foregroundStyle(label)
                        .font(.system(size: max(8, size * 0.16), weight: .bold, design: .monospaced))
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if coordinates && row == 7 {
                    Text(String(coordinate.prefix(1))).padding(2).foregroundStyle(label)
                        .font(.system(size: max(8, size * 0.16), weight: .bold, design: .monospaced))
                        .accessibilityHidden(true)
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(piece.map { "\(coordinate), \($0.white ? "White" : "Black") \($0.name)" } ?? "\(coordinate), empty")
        .accessibilityValue(selected ? "Selected" : target ? "Legal destination" : hint ? "Suggested move" : "")
        .accessibilityIdentifier("square-\(coordinate)")
    }

    private func glyph(_ piece: ChessPiece, size: CGFloat) -> some View {
        Text(piece.glyph)
            .font(.system(size: size * 0.79))
            .foregroundStyle(piece.white ? Color(red: 1, green: 0.98, blue: 0.88) : Color(red: 0.12, green: 0.18, blue: 0.14))
            .shadow(color: piece.white ? .black.opacity(0.86) : .black.opacity(0.25), radius: piece.white ? 0.9 : 0.5, y: 1.2)
            .accessibilityHidden(true)
    }
}

struct MoveHistory: View {
    let labels: [String]

    var body: some View {
        if labels.isEmpty {
            VStack(spacing: 7) {
                Image(systemName: "list.number").font(.title2)
                Text("No moves yet").font(.subheadline)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        HStack {
                            Text("#").frame(width: 24, alignment: .leading)
                            Text("White").frame(maxWidth: .infinity, alignment: .leading)
                            Text("Black").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        ForEach(0..<((labels.count + 1) / 2), id: \.self) { row in
                            HStack {
                                Text("\(row + 1)").frame(width: 24, alignment: .leading).foregroundStyle(.secondary)
                                Text(labels[row * 2]).frame(maxWidth: .infinity, alignment: .leading)
                                Text(row * 2 + 1 < labels.count ? labels[row * 2 + 1] : "")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(.subheadline, design: .monospaced))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(row % 2 == 0 ? .white.opacity(0.035) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .id(row)
                        }
                    }
                    .padding(7)
                }
                .onAppear { scroll.scrollTo((labels.count - 1) / 2, anchor: .bottom) }
                .onChange(of: labels.count) { _, count in scroll.scrollTo((count - 1) / 2, anchor: .bottom) }
            }
        }
    }
}

struct NewGameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var variant: ChessVariant
    @State var players: ChessPlayers
    @State var level: ChessLevel
    let start: (ChessVariant, ChessPlayers, ChessLevel) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Picker("Variant", selection: $variant) {
                    ForEach(ChessVariant.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("new-variant")
                Picker("Players", selection: $players) {
                    ForEach(ChessPlayers.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("new-players")
                if players != .twoPlayers {
                    Section {
                        Picker("Computer level", selection: $level) {
                            ForEach(ChessLevel.allCases) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("new-level")
                    } footer: {
                        if level == .matched, variant == .standard {
                            Text("Adapts to you and plays for an exciting game.")
                        }
                    }
                }
            }
            .navigationTitle("New Game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") {
                        start(variant, players, level)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("start-new-game")
                }
            }
        }
    }
}

/// The game table: a slim header across the top and the board everywhere else.
struct TableLayout {
    let header: CGRect
    let board: CGRect
    /// Crazyhouse reserves, along the bottom.
    let reserves: CGRect?

    init(size: CGSize, insets: EdgeInsets, reserves showsReserves: Bool) {
        let margin: CGFloat = 12
        let safe = CGRect(x: insets.leading, y: insets.top,
                          width: max(size.width - insets.leading - insets.trailing, 1),
                          height: max(size.height - insets.top - insets.bottom, 1))
        header = CGRect(x: safe.minX + margin, y: safe.minY + 8, width: safe.width - margin * 2, height: 48)
        let reserveHeight: CGFloat = showsReserves ? 88 : 0
        reserves = showsReserves
            ? CGRect(x: safe.midX - min(safe.width - margin * 2, 560) / 2, y: safe.maxY - reserveHeight - 6,
                     width: min(safe.width - margin * 2, 560), height: reserveHeight)
            : nil
        let top = header.maxY + 4
        board = CGRect(x: safe.minX + 4, y: top, width: safe.width - 8,
                       height: max(safe.maxY - top - reserveHeight - 8, 120))
    }
}
