import SwiftUI
import UIKit
import simd

/// The kinds of surface the `bakeSurface` kernel can generate. Raw values match the
/// `switch` in Materials.metal.
enum SurfaceKind: Float, Sendable {
    case wood = 0, marble, slate, felt, leather, paper, brushedLinear, brushedRadial
}

/// One procedural surface recipe. Colours are sRGB; the kernel writes sRGB-encoded bytes.
struct SurfaceRecipe: Sendable, Hashable {
    var kind: SurfaceKind
    var colorA: SIMD3<Float>
    var colorB: SIMD3<Float>
    var colorC: SIMD3<Float>
    /// Planks per texture (wood), feature cells (marble / leather), or base frequency.
    var scale: Float
    /// Cathedral-figure strength (wood), vein warp (marble), crease depth (leather).
    var figure: Float = 0.6
    var roughness: Float
    var seed: Float = 1
    /// Pore depth (wood) or patina amount (brass).
    var pores: Float = 0.6
    /// Normal-map strength.
    var bump: Float = 1
    /// Per-plank tone variation.
    var variation: Float = 0.12

    func seeded(_ seed: Float) -> SurfaceRecipe {
        var copy = self
        copy.seed = seed
        return copy
    }

    func scaled(_ scale: Float) -> SurfaceRecipe {
        var copy = self
        copy.scale = scale
        return copy
    }
}

private func rgb(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> { SIMD3(r, g, b) }

extension SurfaceRecipe {
    static let rosewood = SurfaceRecipe(kind: .wood, colorA: rgb(0.47, 0.20, 0.12), colorB: rgb(0.27, 0.09, 0.05),
                                        colorC: rgb(0.13, 0.04, 0.03), scale: 1, figure: 0.85, roughness: 0.36, seed: 11)
    static let walnut = SurfaceRecipe(kind: .wood, colorA: rgb(0.45, 0.31, 0.19), colorB: rgb(0.26, 0.16, 0.10),
                                      colorC: rgb(0.13, 0.08, 0.05), scale: 1, figure: 0.7, roughness: 0.40, seed: 23)
    static let maple = SurfaceRecipe(kind: .wood, colorA: rgb(0.89, 0.76, 0.55), colorB: rgb(0.79, 0.62, 0.41),
                                     colorC: rgb(0.60, 0.45, 0.28), scale: 1, figure: 0.4, roughness: 0.34, seed: 37, pores: 0.35)
    static let mahogany = SurfaceRecipe(kind: .wood, colorA: rgb(0.52, 0.23, 0.13), colorB: rgb(0.34, 0.13, 0.07),
                                        colorC: rgb(0.17, 0.06, 0.03), scale: 1, figure: 0.65, roughness: 0.38, seed: 41)
    static let boxwood = SurfaceRecipe(kind: .wood, colorA: rgb(0.93, 0.81, 0.60), colorB: rgb(0.85, 0.69, 0.46),
                                       colorC: rgb(0.66, 0.50, 0.32), scale: 1, figure: 0.3, roughness: 0.30, seed: 53, pores: 0.2)
    static let ebony = SurfaceRecipe(kind: .wood, colorA: rgb(0.16, 0.10, 0.07), colorB: rgb(0.07, 0.045, 0.035),
                                     colorC: rgb(0.03, 0.02, 0.015), scale: 1, figure: 0.3, roughness: 0.28, seed: 59, pores: 0.25)
    static let neroMarquina = SurfaceRecipe(kind: .marble, colorA: rgb(0.035, 0.035, 0.04), colorB: rgb(0.085, 0.08, 0.085),
                                            colorC: rgb(0.88, 0.85, 0.78), scale: 2, figure: 0.9, roughness: 0.07, seed: 61, bump: 0.6)
    static let carrara = SurfaceRecipe(kind: .marble, colorA: rgb(0.94, 0.94, 0.93), colorB: rgb(0.85, 0.86, 0.87),
                                       colorC: rgb(0.45, 0.47, 0.50), scale: 2, figure: 0.8, roughness: 0.08, seed: 67, bump: 0.6)
    static let slate = SurfaceRecipe(kind: .slate, colorA: rgb(0.20, 0.235, 0.28), colorB: rgb(0.13, 0.15, 0.18),
                                     colorC: rgb(0.30, 0.32, 0.36), scale: 3, roughness: 0.78, seed: 71, bump: 0.45)
    static let baize = SurfaceRecipe(kind: .felt, colorA: rgb(0.11, 0.35, 0.20), colorB: rgb(0.07, 0.25, 0.14),
                                     colorC: rgb(0.05, 0.18, 0.10), scale: 6, roughness: 0.95, seed: 73, bump: 0.8)
    static let velvet = SurfaceRecipe(kind: .felt, colorA: rgb(0.40, 0.06, 0.10), colorB: rgb(0.26, 0.03, 0.06),
                                      colorC: rgb(0.15, 0.02, 0.04), scale: 6, roughness: 0.9, seed: 79, bump: 0.6)
    static let leather = SurfaceRecipe(kind: .leather, colorA: rgb(0.38, 0.17, 0.09), colorB: rgb(0.25, 0.10, 0.06),
                                       colorC: rgb(0.14, 0.06, 0.03), scale: 28, figure: 0.8, roughness: 0.55, seed: 83, bump: 1.6)
    static let paper = SurfaceRecipe(kind: .paper, colorA: rgb(0.96, 0.92, 0.82), colorB: rgb(0.91, 0.86, 0.74),
                                     colorC: rgb(0.82, 0.76, 0.63), scale: 2, roughness: 0.92, seed: 89, bump: 0.5)
    static let brushedBrass = SurfaceRecipe(kind: .brushedLinear, colorA: rgb(0.80, 0.64, 0.34), colorB: rgb(0.66, 0.50, 0.24),
                                            colorC: rgb(0.33, 0.36, 0.24), scale: 2, roughness: 0.30, seed: 97, pores: 0.3)
    static let radialBrass = SurfaceRecipe(kind: .brushedRadial, colorA: rgb(0.80, 0.64, 0.34), colorB: rgb(0.66, 0.50, 0.24),
                                           colorC: rgb(0.33, 0.36, 0.24), scale: 2, roughness: 0.28, seed: 101, pores: 0.3)
}

/// How piece meshes are finished in a theme.
enum PieceFinish: Sendable {
    case varnishedWood
    case crystal(light: SIMD3<Float>, dark: SIMD3<Float>)
}

/// Theme presets for Analysis Mode: materials for the board, frame, table and pieces,
/// plus the global tuning knobs fed to the lighting engine.
enum AnalysisMaterialTheme: String, CaseIterable, Identifiable, Sendable {
    case classicStudy, neroMarble, tournamentClub

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classicStudy: "Classic Study"
        case .neroMarble: "Nero Marble & Crystal"
        case .tournamentClub: "Tournament Club"
        }
    }

    var shortTitle: String {
        switch self {
        case .classicStudy: "Study"
        case .neroMarble: "Marble"
        case .tournamentClub: "Club"
        }
    }

    var subtitle: String {
        switch self {
        case .classicStudy: "Rosewood, Brass & Baize"
        case .neroMarble: "Marble, Crystal & Slate"
        case .tournamentClub: "Walnut, Brass & Mahogany"
        }
    }

    var lightSquares: SurfaceRecipe {
        switch self {
        case .classicStudy: .maple
        case .neroMarble: .carrara
        case .tournamentClub: .maple.seeded(131)
        }
    }

    var darkSquares: SurfaceRecipe {
        switch self {
        case .classicStudy: .rosewood
        case .neroMarble: .neroMarquina
        case .tournamentClub: .walnut
        }
    }

    var frame: SurfaceRecipe {
        switch self {
        case .classicStudy: .rosewood.seeded(17)
        case .neroMarble: .slate.scaled(2)
        case .tournamentClub: .mahogany.seeded(19)
        }
    }

    /// Tabletop surface; tiles `tableRepeat` times across the table plane.
    var table: SurfaceRecipe {
        switch self {
        case .classicStudy: .baize
        case .neroMarble: .slate.scaled(4).seeded(5)
        case .tournamentClub: .mahogany.scaled(6).seeded(7)
        }
    }

    /// Velvet lining of the captured-piece tray.
    var trayLining: SurfaceRecipe {
        switch self {
        case .classicStudy: .velvet.scaled(3)
        case .neroMarble:
            SurfaceRecipe(kind: .felt, colorA: rgb(0.08, 0.10, 0.24), colorB: rgb(0.04, 0.05, 0.14),
                          colorC: rgb(0.02, 0.03, 0.08), scale: 3, roughness: 0.9, seed: 151, bump: 0.6)
        case .tournamentClub:
            SurfaceRecipe(kind: .felt, colorA: rgb(0.09, 0.26, 0.15), colorB: rgb(0.05, 0.17, 0.09),
                          colorC: rgb(0.03, 0.10, 0.05), scale: 3, roughness: 0.9, seed: 157, bump: 0.6)
        }
    }

    var lightPieces: SurfaceRecipe {
        switch self {
        case .classicStudy, .tournamentClub: .boxwood
        case .neroMarble: .carrara
        }
    }

    var darkPieces: SurfaceRecipe {
        switch self {
        case .classicStudy: .rosewood.seeded(29)
        case .neroMarble: .neroMarquina
        case .tournamentClub: .ebony
        }
    }

    var pieceFinish: PieceFinish {
        switch self {
        case .neroMarble: .crystal(light: SIMD3(0.92, 0.94, 0.97), dark: SIMD3(0.20, 0.15, 0.11))
        default: .varnishedWood
        }
    }

    /// Wood and marble get a varnish / polish clear-coat lobe over the satin base.
    var boardClearCoat: Float {
        switch self {
        case .classicStudy: 0.55
        case .neroMarble: 0.9
        case .tournamentClub: 0.45
        }
    }

    var tableIsCloth: Bool { self == .classicStudy }
    var tableRepeat: Float { self == .classicStudy ? 7 : 5 }

    /// Global material knobs exposed to the lighting engine.
    var roughnessScale: Float {
        switch self {
        case .classicStudy: 1.0
        case .neroMarble: 0.85
        case .tournamentClub: 1.1
        }
    }

    var patinaAmount: Float {
        switch self {
        case .classicStudy: 0.30
        case .neroMarble: 0.12
        case .tournamentClub: 0.45
        }
    }

    var lampIntensity: CGFloat {
        switch self {
        case .classicStudy: 2300
        case .neroMarble: 2000
        case .tournamentClub: 2400
        }
    }

    var backdrop: UIColor {
        switch self {
        case .classicStudy: UIColor(red: 0.03, green: 0.08, blue: 0.05, alpha: 1)
        case .neroMarble: UIColor(red: 0.05, green: 0.055, blue: 0.06, alpha: 1)
        case .tournamentClub: UIColor(red: 0.08, green: 0.035, blue: 0.02, alpha: 1)
        }
    }
}

/// Swatches for the Material Lab and for SwiftUI-side instruments.
enum MaterialSwatch: String, CaseIterable, Identifiable, Sendable {
    case rosewood, walnut, maple, mahogany, neroMarble, carrara, slate, baize, velvet, leather, paper
    case brassPlate, brassDial, smokedGlass, crystal, chalk, goldLeaf, ink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rosewood: "Rosewood"
        case .walnut: "Walnut"
        case .maple: "Maple"
        case .mahogany: "Mahogany"
        case .neroMarble: "Nero Marquina"
        case .carrara: "Carrara"
        case .slate: "Honed Slate"
        case .baize: "Green Baize"
        case .velvet: "Velvet"
        case .leather: "Full-Grain Leather"
        case .paper: "Cotton Paper"
        case .brassPlate: "Brushed Brass"
        case .brassDial: "Knurled Brass"
        case .smokedGlass: "Smoked Glass"
        case .crystal: "Clear Crystal"
        case .chalk: "Dry Chalk"
        case .goldLeaf: "Gold Leaf"
        case .ink: "Fountain Ink"
        }
    }

    /// Recipe for swatches baked into images; nil for fully live shaders.
    var recipe: SurfaceRecipe? {
        switch self {
        case .rosewood: .rosewood.scaled(3)
        case .walnut: .walnut.scaled(3)
        case .maple: .maple.scaled(3)
        case .mahogany: .mahogany.scaled(3)
        case .neroMarble: .neroMarquina
        case .carrara: .carrara
        case .slate: .slate
        case .baize: .baize.scaled(2)
        case .velvet: .velvet.scaled(2)
        case .leather: .leather.scaled(10)
        case .paper, .ink: .paper
        case .chalk, .goldLeaf, .smokedGlass, .crystal: .walnut.scaled(2)
        case .brassPlate, .brassDial: nil
        }
    }

    /// Live lighting response for baked swatches.
    var finish: SurfaceFinish {
        switch self {
        case .rosewood, .walnut, .maple, .mahogany: SurfaceFinish(roughness: 0.42, clearCoat: 0.8, bump: 0.3)
        case .neroMarble, .carrara: SurfaceFinish(roughness: 0.12, clearCoat: 1, bump: 0.5)
        case .slate: SurfaceFinish(roughness: 0.75, bump: 2)
        case .baize: SurfaceFinish(roughness: 0.6, sheen: 0.9, bump: 3)
        case .velvet: SurfaceFinish(roughness: 0.45, sheen: 1.4, bump: 2)
        case .leather: SurfaceFinish(roughness: 0.5, clearCoat: 0.25, bump: 4)
        case .paper, .ink: SurfaceFinish(roughness: 0.9, bump: 2.5)
        default: SurfaceFinish(roughness: 0.5, bump: 2)
        }
    }
}

/// Parameters for the `surfaceLight` live shader.
struct SurfaceFinish: Sendable, Hashable {
    var roughness: Float
    var metallic: Float = 0
    var sheen: Float = 0
    var clearCoat: Float = 0
    var f0: SIMD3<Float> = SIMD3(0.04, 0.04, 0.04)
    var bump: Float = 2
}
