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

    // Ebony Salon
    static let oxbloodLeather = SurfaceRecipe(kind: .leather, colorA: rgb(0.36, 0.07, 0.07), colorB: rgb(0.24, 0.04, 0.04),
                                              colorC: rgb(0.12, 0.02, 0.02), scale: 16, figure: 0.7, roughness: 0.5,
                                              seed: 211, bump: 1.3)
    // Verde Imperial
    static let calacatta = SurfaceRecipe(kind: .marble, colorA: rgb(0.96, 0.95, 0.92), colorB: rgb(0.90, 0.88, 0.84),
                                         colorC: rgb(0.70, 0.58, 0.36), scale: 2, figure: 0.85, roughness: 0.07, seed: 223, bump: 0.55)
    static let verdeGuatemala = SurfaceRecipe(kind: .marble, colorA: rgb(0.04, 0.20, 0.13), colorB: rgb(0.02, 0.11, 0.07),
                                              colorC: rgb(0.74, 0.85, 0.77), scale: 2, figure: 0.95, roughness: 0.07,
                                              seed: 227, bump: 0.6)
    // Nordic Loft
    static let birch = SurfaceRecipe(kind: .wood, colorA: rgb(0.92, 0.86, 0.74), colorB: rgb(0.84, 0.76, 0.62),
                                     colorC: rgb(0.70, 0.60, 0.46), scale: 1, figure: 0.25, roughness: 0.44, seed: 229,
                                     pores: 0.2, variation: 0.08)
    static let smokedOak = SurfaceRecipe(kind: .wood, colorA: rgb(0.36, 0.27, 0.19), colorB: rgb(0.24, 0.17, 0.11),
                                         colorC: rgb(0.12, 0.08, 0.05), scale: 1, figure: 0.75, roughness: 0.48, seed: 233,
                                         pores: 0.9, variation: 0.14)
    // Cinnabar Lacquer
    static let cinnabar = SurfaceRecipe(kind: .wood, colorA: rgb(0.70, 0.14, 0.08), colorB: rgb(0.55, 0.09, 0.05),
                                        colorC: rgb(0.32, 0.04, 0.03), scale: 1, figure: 0.1, roughness: 0.14, seed: 239,
                                        pores: 0.05, bump: 0.4, variation: 0.04)
    static let blackLacquer = SurfaceRecipe(kind: .wood, colorA: rgb(0.065, 0.055, 0.05), colorB: rgb(0.035, 0.03, 0.028),
                                            colorC: rgb(0.012, 0.01, 0.01), scale: 1, figure: 0.1, roughness: 0.12, seed: 241,
                                            pores: 0.05, bump: 0.4, variation: 0.03)
    // Tuscan Villa
    static let travertine = SurfaceRecipe(kind: .marble, colorA: rgb(0.88, 0.80, 0.66), colorB: rgb(0.80, 0.71, 0.56),
                                          colorC: rgb(0.62, 0.52, 0.38), scale: 2, figure: 0.5, roughness: 0.22, seed: 251, bump: 0.7)
    static let rossoLevanto = SurfaceRecipe(kind: .marble, colorA: rgb(0.42, 0.13, 0.10), colorB: rgb(0.30, 0.08, 0.07),
                                            colorC: rgb(0.80, 0.74, 0.66), scale: 2, figure: 0.9, roughness: 0.10, seed: 257, bump: 0.6)
    static let olivewood = SurfaceRecipe(kind: .wood, colorA: rgb(0.80, 0.68, 0.45), colorB: rgb(0.58, 0.44, 0.26),
                                         colorC: rgb(0.30, 0.21, 0.12), scale: 1, figure: 0.95, roughness: 0.36, seed: 263,
                                         pores: 0.3, variation: 0.2)

    // Glacier
    static let azulMacaubas = SurfaceRecipe(kind: .marble, colorA: rgb(0.22, 0.42, 0.62), colorB: rgb(0.12, 0.27, 0.45),
                                            colorC: rgb(0.88, 0.92, 0.95), scale: 2, figure: 0.9, roughness: 0.08,
                                            seed: 401, bump: 0.6)
    // Art Deco
    static let sycamore = SurfaceRecipe(kind: .wood, colorA: rgb(0.93, 0.89, 0.80), colorB: rgb(0.86, 0.80, 0.69),
                                        colorC: rgb(0.72, 0.64, 0.52), scale: 1, figure: 0.35, roughness: 0.30, seed: 421,
                                        pores: 0.15, variation: 0.06)
    static let macassar = SurfaceRecipe(kind: .wood, colorA: rgb(0.40, 0.24, 0.13), colorB: rgb(0.16, 0.09, 0.05),
                                        colorC: rgb(0.05, 0.03, 0.02), scale: 1, figure: 1.0, roughness: 0.30, seed: 433,
                                        pores: 0.4, variation: 0.2)
    // Kyoto Washi
    static let kaya = SurfaceRecipe(kind: .wood, colorA: rgb(0.90, 0.74, 0.45), colorB: rgb(0.82, 0.64, 0.36),
                                    colorC: rgb(0.62, 0.46, 0.24), scale: 1, figure: 0.2, roughness: 0.40, seed: 439,
                                    pores: 0.15, variation: 0.07)
    static let wenge = SurfaceRecipe(kind: .wood, colorA: rgb(0.25, 0.18, 0.13), colorB: rgb(0.13, 0.09, 0.06),
                                     colorC: rgb(0.05, 0.035, 0.025), scale: 1, figure: 0.9, roughness: 0.45, seed: 443,
                                     pores: 0.8, variation: 0.12)
    static let washi = SurfaceRecipe(kind: .paper, colorA: rgb(0.80, 0.78, 0.62), colorB: rgb(0.72, 0.70, 0.52),
                                     colorC: rgb(0.58, 0.55, 0.38), scale: 3, roughness: 0.9, seed: 449, bump: 0.7)
    // Concrete Atelier
    static let concrete = SurfaceRecipe(kind: .slate, colorA: rgb(0.66, 0.65, 0.62), colorB: rgb(0.56, 0.55, 0.52),
                                        colorC: rgb(0.74, 0.73, 0.70), scale: 3, roughness: 0.70, seed: 457, bump: 0.5)
    static let charcoalSlate = SurfaceRecipe(kind: .slate, colorA: rgb(0.17, 0.17, 0.18), colorB: rgb(0.11, 0.11, 0.12),
                                             colorC: rgb(0.24, 0.24, 0.25), scale: 3, roughness: 0.62, seed: 461, bump: 0.45)
    // Coastal Driftwood
    static let driftwood = SurfaceRecipe(kind: .wood, colorA: rgb(0.74, 0.71, 0.65), colorB: rgb(0.62, 0.59, 0.53),
                                         colorC: rgb(0.44, 0.41, 0.36), scale: 1, figure: 0.6, roughness: 0.60, seed: 463,
                                         pores: 0.7, variation: 0.18)
    static let teak = SurfaceRecipe(kind: .wood, colorA: rgb(0.62, 0.42, 0.22), colorB: rgb(0.48, 0.30, 0.14),
                                    colorC: rgb(0.28, 0.17, 0.08), scale: 1, figure: 0.5, roughness: 0.42, seed: 467,
                                    pores: 0.5, variation: 0.14)

    // Cherry Orchard
    static let cherry = SurfaceRecipe(kind: .wood, colorA: rgb(0.66, 0.32, 0.18), colorB: rgb(0.50, 0.22, 0.12),
                                      colorC: rgb(0.28, 0.11, 0.06), scale: 1, figure: 0.55, roughness: 0.36, seed: 607,
                                      pores: 0.3, variation: 0.1)
    static let pearwood = SurfaceRecipe(kind: .wood, colorA: rgb(0.88, 0.72, 0.58), colorB: rgb(0.80, 0.62, 0.48),
                                        colorC: rgb(0.62, 0.45, 0.33), scale: 1, figure: 0.2, roughness: 0.32, seed: 613,
                                        pores: 0.12, variation: 0.06)
    static let forestLeather = SurfaceRecipe(kind: .leather, colorA: rgb(0.14, 0.24, 0.15), colorB: rgb(0.08, 0.16, 0.09),
                                             colorC: rgb(0.04, 0.08, 0.05), scale: 16, figure: 0.7, roughness: 0.5,
                                             seed: 617, bump: 1.3)
    // Rose Quartz
    static let rosaPortogallo = SurfaceRecipe(kind: .marble, colorA: rgb(0.74, 0.48, 0.47), colorB: rgb(0.60, 0.36, 0.36),
                                              colorC: rgb(0.94, 0.88, 0.86), scale: 2, figure: 0.75, roughness: 0.08,
                                              seed: 619, bump: 0.55)
    // Volcanic
    static let pumice = SurfaceRecipe(kind: .slate, colorA: rgb(0.58, 0.56, 0.54), colorB: rgb(0.48, 0.46, 0.44),
                                      colorC: rgb(0.68, 0.66, 0.63), scale: 4, roughness: 0.85, seed: 641, bump: 0.8)
    static let basalt = SurfaceRecipe(kind: .slate, colorA: rgb(0.10, 0.10, 0.11), colorB: rgb(0.06, 0.06, 0.065),
                                      colorC: rgb(0.16, 0.15, 0.15), scale: 3, roughness: 0.55, seed: 643, bump: 0.6)
    /// Shou sugi ban: charred, brushed cedar with deep open grain.
    static let charredCedar = SurfaceRecipe(kind: .wood, colorA: rgb(0.15, 0.12, 0.10), colorB: rgb(0.06, 0.05, 0.045),
                                            colorC: rgb(0.02, 0.018, 0.016), scale: 1, figure: 1.0, roughness: 0.7,
                                            seed: 647, pores: 1.0, bump: 1.6, variation: 0.15)
    // Purpleheart Royale
    static let purpleheart = SurfaceRecipe(kind: .wood, colorA: rgb(0.48, 0.18, 0.30), colorB: rgb(0.34, 0.11, 0.21),
                                           colorC: rgb(0.18, 0.05, 0.11), scale: 1, figure: 0.6, roughness: 0.34, seed: 659,
                                           pores: 0.4, variation: 0.12)
    static let holly = SurfaceRecipe(kind: .wood, colorA: rgb(0.95, 0.93, 0.88), colorB: rgb(0.89, 0.86, 0.80),
                                     colorC: rgb(0.76, 0.72, 0.64), scale: 1, figure: 0.15, roughness: 0.30, seed: 661,
                                     pores: 0.1, variation: 0.05)
    // Desert Sandstone
    static let sandstone = SurfaceRecipe(kind: .slate, colorA: rgb(0.80, 0.58, 0.38), colorB: rgb(0.70, 0.48, 0.30),
                                         colorC: rgb(0.86, 0.68, 0.48), scale: 3, roughness: 0.80, seed: 673, bump: 0.7)
    static let mesquite = SurfaceRecipe(kind: .wood, colorA: rgb(0.50, 0.28, 0.15), colorB: rgb(0.36, 0.19, 0.09),
                                        colorC: rgb(0.18, 0.09, 0.04), scale: 1, figure: 0.85, roughness: 0.40, seed: 677,
                                        pores: 0.6, variation: 0.18)
    static let saddleLeather = SurfaceRecipe(kind: .leather, colorA: rgb(0.62, 0.38, 0.18), colorB: rgb(0.48, 0.27, 0.12),
                                             colorC: rgb(0.28, 0.15, 0.06), scale: 16, figure: 0.7, roughness: 0.5,
                                             seed: 683, bump: 1.2)

    // Lapis & Gold
    static let lapis = SurfaceRecipe(kind: .marble, colorA: rgb(0.10, 0.18, 0.48), colorB: rgb(0.05, 0.10, 0.32),
                                     colorC: rgb(0.85, 0.70, 0.35), scale: 2, figure: 0.85, roughness: 0.09, seed: 829, bump: 0.55)
    // Autumn Harvest
    static let curlyMaple = SurfaceRecipe(kind: .wood, colorA: rgb(0.90, 0.74, 0.50), colorB: rgb(0.80, 0.62, 0.38),
                                          colorC: rgb(0.62, 0.45, 0.25), scale: 1, figure: 0.9, roughness: 0.34, seed: 853,
                                          pores: 0.2, variation: 0.08)
    static let bubinga = SurfaceRecipe(kind: .wood, colorA: rgb(0.58, 0.24, 0.14), colorB: rgb(0.42, 0.15, 0.09),
                                       colorC: rgb(0.22, 0.07, 0.04), scale: 1, figure: 0.85, roughness: 0.36, seed: 857,
                                       pores: 0.35, variation: 0.12)
    // Safari Lodge
    static let zebrawood = SurfaceRecipe(kind: .wood, colorA: rgb(0.86, 0.76, 0.56), colorB: rgb(0.62, 0.50, 0.32),
                                         colorC: rgb(0.30, 0.22, 0.12), scale: 1, figure: 1.0, roughness: 0.40, seed: 859,
                                         pores: 0.5, variation: 0.1)
    // Gallery Noir
    static let porcelain = SurfaceRecipe(kind: .marble, colorA: rgb(0.95, 0.95, 0.94), colorB: rgb(0.92, 0.92, 0.91),
                                         colorC: rgb(0.86, 0.86, 0.86), scale: 2, figure: 0.1, roughness: 0.06, seed: 863, bump: 0.2)
    static let blackOnyx = SurfaceRecipe(kind: .marble, colorA: rgb(0.03, 0.03, 0.035), colorB: rgb(0.05, 0.05, 0.055),
                                         colorC: rgb(0.14, 0.14, 0.15), scale: 2, figure: 0.3, roughness: 0.05, seed: 877, bump: 0.2)
    // Honey Onyx
    static let honeyOnyx = SurfaceRecipe(kind: .marble, colorA: rgb(0.92, 0.70, 0.36), colorB: rgb(0.80, 0.55, 0.22),
                                         colorC: rgb(0.98, 0.90, 0.70), scale: 2, figure: 0.7, roughness: 0.08, seed: 881, bump: 0.5)
    static let emperador = SurfaceRecipe(kind: .marble, colorA: rgb(0.30, 0.20, 0.14), colorB: rgb(0.20, 0.13, 0.09),
                                         colorC: rgb(0.75, 0.62, 0.48), scale: 2, figure: 0.9, roughness: 0.09, seed: 883, bump: 0.55)

    /// Cloth for tables and tray linings.
    static func cloth(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, scale: Float, seed: Float) -> SurfaceRecipe {
        SurfaceRecipe(kind: .felt, colorA: a, colorB: b, colorC: c, scale: scale, roughness: 0.92, seed: seed, bump: 0.7)
    }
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
    case ebonySalon, verdeImperial, nordicLoft, cinnabarLacquer, tuscanVilla
    case glacier, artDeco, kyotoWashi, concreteAtelier, coastalDriftwood
    case cherryOrchard, roseQuartz, volcanic, purpleheartRoyale, desertSandstone
    case lapisGold, autumnHarvest, safariLodge, galleryNoir, honeyOnyx

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classicStudy: "Classic Study"
        case .neroMarble: "Nero Marble & Crystal"
        case .tournamentClub: "Tournament Club"
        case .ebonySalon: "Ebony Salon"
        case .verdeImperial: "Verde Imperial"
        case .nordicLoft: "Nordic Loft"
        case .cinnabarLacquer: "Cinnabar Lacquer"
        case .tuscanVilla: "Tuscan Villa"
        case .glacier: "Glacier"
        case .artDeco: "Art Deco"
        case .kyotoWashi: "Kyoto Washi"
        case .concreteAtelier: "Concrete Atelier"
        case .coastalDriftwood: "Coastal Driftwood"
        case .cherryOrchard: "Cherry Orchard"
        case .roseQuartz: "Rose Quartz"
        case .volcanic: "Volcanic"
        case .purpleheartRoyale: "Purpleheart Royale"
        case .desertSandstone: "Desert Sandstone"
        case .lapisGold: "Lapis & Gold"
        case .autumnHarvest: "Autumn Harvest"
        case .safariLodge: "Safari Lodge"
        case .galleryNoir: "Gallery Noir"
        case .honeyOnyx: "Honey Onyx"
        }
    }

    var shortTitle: String {
        switch self {
        case .classicStudy: "Study"
        case .neroMarble: "Marble"
        case .tournamentClub: "Club"
        case .ebonySalon: "Salon"
        case .verdeImperial: "Verde"
        case .nordicLoft: "Nordic"
        case .cinnabarLacquer: "Lacquer"
        case .tuscanVilla: "Tuscan"
        case .glacier: "Glacier"
        case .artDeco: "Deco"
        case .kyotoWashi: "Kyoto"
        case .concreteAtelier: "Atelier"
        case .coastalDriftwood: "Coastal"
        case .cherryOrchard: "Cherry"
        case .roseQuartz: "Rose"
        case .volcanic: "Volcanic"
        case .purpleheartRoyale: "Royale"
        case .desertSandstone: "Desert"
        case .lapisGold: "Lapis"
        case .autumnHarvest: "Autumn"
        case .safariLodge: "Safari"
        case .galleryNoir: "Noir"
        case .honeyOnyx: "Onyx"
        }
    }

    var subtitle: String {
        switch self {
        case .classicStudy: "Rosewood, Brass & Baize"
        case .neroMarble: "Marble, Crystal & Slate"
        case .tournamentClub: "Walnut, Brass & Mahogany"
        case .ebonySalon: "Ebony, Boxwood & Oxblood Leather"
        case .verdeImperial: "Verde Marble, Calacatta & Emerald Crystal"
        case .nordicLoft: "Birch, Smoked Oak & Wool"
        case .cinnabarLacquer: "Cinnabar, Black Lacquer & Indigo Silk"
        case .tuscanVilla: "Travertine, Rosso Marble & Olivewood"
        case .glacier: "Azul Marble, Frost Crystal & Glacier Wool"
        case .artDeco: "Macassar, Sycamore & Teal Velvet"
        case .kyotoWashi: "Kaya, Wenge & Washi Paper"
        case .concreteAtelier: "Concrete, Walnut & Amber Crystal"
        case .coastalDriftwood: "Driftwood, Teak & Sailcloth"
        case .cherryOrchard: "Cherry, Pearwood & Forest Leather"
        case .roseQuartz: "Rosa Marble, Rose Crystal & Dove Velvet"
        case .volcanic: "Basalt, Pumice & Ember Crystal"
        case .purpleheartRoyale: "Purpleheart, Holly & Royal Velvet"
        case .desertSandstone: "Sandstone, Mesquite & Saddle Leather"
        case .lapisGold: "Lapis, Bianco & Citrine Crystal"
        case .autumnHarvest: "Curly Maple, Bubinga & Russet Wool"
        case .safariLodge: "Zebrawood, Wenge & Khaki Canvas"
        case .galleryNoir: "Porcelain, Black Onyx & Jet Crystal"
        case .honeyOnyx: "Honey Onyx, Emperador & Cocoa Velvet"
        }
    }

    var lightSquares: SurfaceRecipe {
        switch self {
        case .classicStudy: .maple
        case .neroMarble: .carrara
        case .tournamentClub: .maple.seeded(131)
        case .ebonySalon: .boxwood.seeded(163)
        case .verdeImperial: .calacatta
        case .nordicLoft: .birch
        case .cinnabarLacquer: .cinnabar
        case .tuscanVilla: .travertine
        case .glacier: .carrara.seeded(409)
        case .artDeco: .sycamore
        case .kyotoWashi: .kaya
        case .concreteAtelier: .concrete
        case .coastalDriftwood: .driftwood
        case .cherryOrchard: .pearwood
        case .roseQuartz: .carrara.seeded(691)
        case .volcanic: .pumice
        case .purpleheartRoyale: .holly
        case .desertSandstone: .sandstone
        case .lapisGold: .carrara.seeded(839)
        case .autumnHarvest: .curlyMaple
        case .safariLodge: .zebrawood
        case .galleryNoir: .porcelain
        case .honeyOnyx: .honeyOnyx
        }
    }

    var darkSquares: SurfaceRecipe {
        switch self {
        case .classicStudy: .rosewood
        case .neroMarble: .neroMarquina
        case .tournamentClub: .walnut
        case .ebonySalon: .ebony.seeded(167)
        case .verdeImperial: .verdeGuatemala
        case .nordicLoft: .smokedOak
        case .cinnabarLacquer: .blackLacquer
        case .tuscanVilla: .rossoLevanto
        case .glacier: .azulMacaubas
        case .artDeco: .macassar
        case .kyotoWashi: .wenge
        case .concreteAtelier: .charcoalSlate
        case .coastalDriftwood: .teak
        case .cherryOrchard: .cherry
        case .roseQuartz: .rosaPortogallo
        case .volcanic: .basalt
        case .purpleheartRoyale: .purpleheart
        case .desertSandstone: .mesquite
        case .lapisGold: .lapis
        case .autumnHarvest: .bubinga
        case .safariLodge: .wenge.seeded(953)
        case .galleryNoir: .blackOnyx
        case .honeyOnyx: .emperador
        }
    }

    var frame: SurfaceRecipe {
        switch self {
        case .classicStudy: .rosewood.seeded(17)
        case .neroMarble: .slate.scaled(2)
        case .tournamentClub: .mahogany.seeded(19)
        case .ebonySalon: .ebony.seeded(173)
        case .verdeImperial: .neroMarquina.seeded(271)
        case .nordicLoft: .birch.seeded(277)
        case .cinnabarLacquer: .blackLacquer.seeded(281)
        case .tuscanVilla: .olivewood.seeded(283)
        case .glacier: .slate.scaled(2).seeded(419)
        case .artDeco: .blackLacquer.seeded(431)
        case .kyotoWashi: .wenge.seeded(487)
        case .concreteAtelier: .walnut.seeded(491)
        case .coastalDriftwood: .teak.seeded(499)
        case .cherryOrchard: .cherry.seeded(701)
        case .roseQuartz: .rosaPortogallo.seeded(709)
        case .volcanic: .charredCedar
        case .purpleheartRoyale: .purpleheart.seeded(719)
        case .desertSandstone: .mesquite.seeded(727)
        case .lapisGold: .neroMarquina.seeded(887)
        case .autumnHarvest: .bubinga.seeded(919)
        case .safariLodge: .wenge.seeded(967)
        case .galleryNoir: .blackOnyx.seeded(997)
        case .honeyOnyx: .emperador.seeded(1019)
        }
    }

    /// Tabletop surface; tiles `tableRepeat` times across the table plane.
    var table: SurfaceRecipe {
        switch self {
        case .classicStudy: .baize
        case .neroMarble: .slate.scaled(4).seeded(5)
        case .tournamentClub: .mahogany.scaled(6).seeded(7)
        case .ebonySalon: .oxbloodLeather
        case .verdeImperial: .cloth(rgb(0.05, 0.065, 0.06), rgb(0.03, 0.04, 0.035), rgb(0.015, 0.02, 0.018), scale: 6, seed: 293)
        case .nordicLoft: .cloth(rgb(0.24, 0.24, 0.25), rgb(0.17, 0.17, 0.18), rgb(0.10, 0.10, 0.11), scale: 5, seed: 307)
        case .cinnabarLacquer: .cloth(rgb(0.11, 0.12, 0.30), rgb(0.07, 0.07, 0.20), rgb(0.03, 0.03, 0.11), scale: 7, seed: 311)
        case .tuscanVilla: .cloth(rgb(0.64, 0.57, 0.46), rgb(0.55, 0.48, 0.38), rgb(0.42, 0.36, 0.28), scale: 5, seed: 313)
        case .glacier: .cloth(rgb(0.55, 0.62, 0.68), rgb(0.45, 0.52, 0.58), rgb(0.32, 0.38, 0.44), scale: 5, seed: 503)
        case .artDeco: .cloth(rgb(0.04, 0.22, 0.24), rgb(0.02, 0.14, 0.16), rgb(0.01, 0.08, 0.09), scale: 7, seed: 509)
        case .kyotoWashi: .washi
        case .concreteAtelier: .walnut.scaled(6).seeded(521)
        case .coastalDriftwood: .cloth(rgb(0.86, 0.83, 0.75), rgb(0.78, 0.75, 0.66), rgb(0.64, 0.60, 0.51), scale: 5, seed: 523)
        case .cherryOrchard: .forestLeather
        case .roseQuartz: .cloth(rgb(0.42, 0.40, 0.42), rgb(0.33, 0.31, 0.33), rgb(0.21, 0.20, 0.22), scale: 7, seed: 733)
        case .volcanic: .basalt.scaled(5).seeded(739)
        case .purpleheartRoyale: .cloth(rgb(0.22, 0.08, 0.30), rgb(0.14, 0.05, 0.20), rgb(0.07, 0.02, 0.11), scale: 7, seed: 743)
        case .desertSandstone: .saddleLeather
        case .lapisGold: .cloth(rgb(0.06, 0.08, 0.22), rgb(0.04, 0.05, 0.15), rgb(0.02, 0.03, 0.08), scale: 7, seed: 907)
        case .autumnHarvest: .cloth(rgb(0.45, 0.20, 0.09), rgb(0.34, 0.14, 0.06), rgb(0.20, 0.08, 0.03), scale: 5, seed: 929)
        case .safariLodge: .cloth(rgb(0.55, 0.50, 0.36), rgb(0.46, 0.41, 0.28), rgb(0.32, 0.28, 0.18), scale: 5, seed: 971)
        case .galleryNoir: .cloth(rgb(0.035, 0.035, 0.04), rgb(0.02, 0.02, 0.025), rgb(0.01, 0.01, 0.012), scale: 7, seed: 1009)
        case .honeyOnyx: .cloth(rgb(0.20, 0.11, 0.07), rgb(0.14, 0.07, 0.04), rgb(0.07, 0.035, 0.02), scale: 7, seed: 1021)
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
        case .ebonySalon: .cloth(rgb(0.07, 0.06, 0.06), rgb(0.04, 0.035, 0.035), rgb(0.02, 0.015, 0.015), scale: 3, seed: 317)
        case .verdeImperial: .cloth(rgb(0.04, 0.30, 0.18), rgb(0.02, 0.19, 0.11), rgb(0.01, 0.10, 0.06), scale: 3, seed: 331)
        case .nordicLoft: .cloth(rgb(0.62, 0.45, 0.12), rgb(0.48, 0.33, 0.08), rgb(0.30, 0.20, 0.05), scale: 3, seed: 337)
        case .cinnabarLacquer: .cloth(rgb(0.60, 0.42, 0.14), rgb(0.45, 0.30, 0.09), rgb(0.26, 0.16, 0.05), scale: 3, seed: 347)
        case .tuscanVilla: .cloth(rgb(0.52, 0.21, 0.11), rgb(0.38, 0.14, 0.07), rgb(0.22, 0.08, 0.04), scale: 3, seed: 349)
        case .glacier: .cloth(rgb(0.40, 0.44, 0.50), rgb(0.30, 0.34, 0.40), rgb(0.18, 0.21, 0.26), scale: 3, seed: 541)
        case .artDeco: .cloth(rgb(0.70, 0.60, 0.44), rgb(0.56, 0.47, 0.33), rgb(0.36, 0.29, 0.19), scale: 3, seed: 547)
        case .kyotoWashi: .cloth(rgb(0.45, 0.06, 0.05), rgb(0.32, 0.04, 0.03), rgb(0.18, 0.02, 0.02), scale: 3, seed: 557)
        case .concreteAtelier: .cloth(rgb(0.60, 0.24, 0.08), rgb(0.45, 0.16, 0.05), rgb(0.26, 0.09, 0.03), scale: 3, seed: 563)
        case .coastalDriftwood: .cloth(rgb(0.07, 0.12, 0.26), rgb(0.04, 0.08, 0.18), rgb(0.02, 0.04, 0.10), scale: 3, seed: 569)
        case .cherryOrchard: .cloth(rgb(0.80, 0.74, 0.60), rgb(0.70, 0.64, 0.50), rgb(0.52, 0.46, 0.34), scale: 3, seed: 751)
        case .roseQuartz: .cloth(rgb(0.62, 0.36, 0.38), rgb(0.48, 0.26, 0.28), rgb(0.30, 0.15, 0.17), scale: 3, seed: 757)
        case .volcanic: .cloth(rgb(0.55, 0.12, 0.04), rgb(0.40, 0.08, 0.03), rgb(0.22, 0.04, 0.02), scale: 3, seed: 761)
        case .purpleheartRoyale: .cloth(rgb(0.62, 0.46, 0.16), rgb(0.48, 0.34, 0.10), rgb(0.28, 0.19, 0.05), scale: 3, seed: 769)
        case .desertSandstone: .cloth(rgb(0.10, 0.45, 0.45), rgb(0.06, 0.33, 0.33), rgb(0.03, 0.19, 0.19), scale: 3, seed: 773)
        case .lapisGold: .cloth(rgb(0.66, 0.50, 0.18), rgb(0.50, 0.37, 0.12), rgb(0.30, 0.21, 0.06), scale: 3, seed: 911)
        case .autumnHarvest: .cloth(rgb(0.32, 0.34, 0.14), rgb(0.23, 0.25, 0.09), rgb(0.13, 0.14, 0.05), scale: 3, seed: 937)
        case .safariLodge: .cloth(rgb(0.58, 0.28, 0.10), rgb(0.44, 0.20, 0.07), rgb(0.26, 0.11, 0.04), scale: 3, seed: 977)
        case .galleryNoir: .cloth(rgb(0.55, 0.04, 0.06), rgb(0.40, 0.02, 0.04), rgb(0.22, 0.01, 0.02), scale: 3, seed: 1013)
        case .honeyOnyx: .cloth(rgb(0.82, 0.74, 0.58), rgb(0.72, 0.64, 0.48), rgb(0.54, 0.47, 0.34), scale: 3, seed: 1031)
        }
    }

    var lightPieces: SurfaceRecipe {
        switch self {
        case .classicStudy, .tournamentClub: .boxwood
        case .neroMarble, .verdeImperial, .glacier, .concreteAtelier: .carrara
        case .ebonySalon, .cinnabarLacquer: .boxwood.seeded(353)
        case .artDeco: .sycamore.seeded(571)
        case .kyotoWashi: .kaya.seeded(577)
        case .coastalDriftwood: .driftwood.seeded(587)
        case .roseQuartz, .volcanic: .carrara
        case .cherryOrchard: .pearwood.seeded(787)
        case .purpleheartRoyale, .desertSandstone: .holly.seeded(797)
        case .nordicLoft: .birch.seeded(359)
        case .tuscanVilla: .olivewood.seeded(367)
        case .lapisGold: .carrara
        case .autumnHarvest: .curlyMaple.seeded(941)
        case .safariLodge: .zebrawood.seeded(983)
        case .galleryNoir: .porcelain
        case .honeyOnyx: .honeyOnyx
        }
    }

    var darkPieces: SurfaceRecipe {
        switch self {
        case .classicStudy: .rosewood.seeded(29)
        case .neroMarble: .neroMarquina
        case .tournamentClub: .ebony
        case .verdeImperial: .verdeGuatemala
        case .ebonySalon: .ebony.seeded(373)
        case .nordicLoft: .smokedOak.seeded(379)
        case .cinnabarLacquer: .blackLacquer.seeded(383)
        case .tuscanVilla: .smokedOak.seeded(389)
        case .glacier: .azulMacaubas
        case .artDeco: .macassar.seeded(593)
        case .kyotoWashi: .wenge.seeded(599)
        case .concreteAtelier: .charcoalSlate
        case .coastalDriftwood: .teak.seeded(601)
        case .cherryOrchard: .cherry.seeded(809)
        case .roseQuartz: .rosaPortogallo
        case .volcanic: .basalt
        case .purpleheartRoyale: .ebony.seeded(811)
        case .desertSandstone: .mesquite.seeded(821)
        case .lapisGold: .lapis
        case .autumnHarvest: .bubinga.seeded(947)
        case .safariLodge: .wenge.seeded(991)
        case .galleryNoir: .blackOnyx
        case .honeyOnyx: .emperador
        }
    }

    var pieceFinish: PieceFinish {
        switch self {
        case .neroMarble: .crystal(light: SIMD3(0.92, 0.94, 0.97), dark: SIMD3(0.20, 0.15, 0.11))
        case .verdeImperial: .crystal(light: SIMD3(0.97, 0.95, 0.90), dark: SIMD3(0.05, 0.32, 0.18))
        case .glacier: .crystal(light: SIMD3(0.95, 0.97, 1.0), dark: SIMD3(0.12, 0.22, 0.38))
        case .concreteAtelier: .crystal(light: SIMD3(0.98, 0.80, 0.45), dark: SIMD3(0.10, 0.10, 0.11))
        case .roseQuartz: .crystal(light: SIMD3(0.98, 0.95, 0.95), dark: SIMD3(0.70, 0.30, 0.38))
        case .volcanic: .crystal(light: SIMD3(0.98, 0.62, 0.30), dark: SIMD3(0.06, 0.06, 0.07))
        case .lapisGold: .crystal(light: SIMD3(0.99, 0.90, 0.62), dark: SIMD3(0.08, 0.14, 0.45))
        case .galleryNoir: .crystal(light: SIMD3(0.97, 0.97, 0.98), dark: SIMD3(0.04, 0.04, 0.045))
        case .honeyOnyx: .crystal(light: SIMD3(0.99, 0.86, 0.56), dark: SIMD3(0.30, 0.17, 0.10))
        default: .varnishedWood
        }
    }

    /// Wood and marble get a varnish / polish clear-coat lobe over the satin base.
    var boardClearCoat: Float {
        switch self {
        case .classicStudy: 0.55
        case .neroMarble: 0.9
        case .tournamentClub: 0.45
        case .ebonySalon: 0.7
        case .verdeImperial: 0.9
        case .nordicLoft: 0.2   // oiled, not varnished
        case .cinnabarLacquer: 1.0
        case .tuscanVilla: 0.8
        case .glacier: 0.9
        case .artDeco: 0.95
        case .kyotoWashi: 0.3
        case .concreteAtelier: 0.15   // honed, not polished
        case .coastalDriftwood: 0.3
        case .cherryOrchard: 0.65
        case .roseQuartz: 0.9
        case .volcanic: 0.1   // rough stone
        case .purpleheartRoyale: 0.75
        case .desertSandstone: 0.2
        case .lapisGold: 0.9
        case .autumnHarvest: 0.7
        case .safariLodge: 0.35
        case .galleryNoir: 1.0
        case .honeyOnyx: 0.9
        }
    }

    /// Clear-coat on the board's frame.
    var frameClearCoat: Float {
        switch self {
        case .neroMarble: 0
        case .verdeImperial: 0.8
        case .nordicLoft: 0.15
        case .cinnabarLacquer, .artDeco: 0.95
        case .glacier, .concreteAtelier, .volcanic: 0
        case .roseQuartz: 0.8
        case .kyotoWashi, .coastalDriftwood: 0.25
        case .lapisGold: 0.8
        case .galleryNoir: 0.9
        case .honeyOnyx: 0.8
        case .safariLodge: 0.3
        default: 0.5
        }
    }

    /// Clear-coat on the table: polished wood and leather glint, cloth and slate don't.
    var tableClearCoat: Float {
        switch self {
        case .tournamentClub: 0.35
        case .ebonySalon: 0.25
        case .concreteAtelier: 0.3
        case .cherryOrchard, .desertSandstone: 0.25
        default: 0
        }
    }

    /// Strength of the studio reflections; polished stone and lacquer want more.
    var environmentIntensity: CGFloat {
        switch self {
        case .neroMarble, .verdeImperial, .glacier, .roseQuartz: 1.1
        case .cinnabarLacquer, .artDeco, .concreteAtelier, .volcanic: 1.0
        case .desertSandstone: 0.9
        case .tuscanVilla, .nordicLoft: 0.9
        case .lapisGold: 1.1
        case .galleryNoir: 1.15
        case .honeyOnyx: 1.1
        default: 0.8
        }
    }

    var tableIsCloth: Bool { table.kind == .felt }
    var tableRepeat: Float { tableIsCloth ? 7 : 5 }

    /// Global material knobs exposed to the lighting engine.
    var roughnessScale: Float {
        switch self {
        case .classicStudy: 1.0
        case .neroMarble: 0.85
        case .tournamentClub: 1.1
        case .ebonySalon: 0.95
        case .verdeImperial: 0.85
        case .nordicLoft: 1.15
        case .cinnabarLacquer: 0.8
        case .tuscanVilla: 0.95
        case .glacier: 0.85
        case .artDeco: 0.85
        case .kyotoWashi: 1.05
        case .concreteAtelier: 1.1
        case .coastalDriftwood: 1.15
        case .cherryOrchard: 1.0
        case .roseQuartz: 0.85
        case .volcanic: 1.1
        case .purpleheartRoyale: 0.95
        case .desertSandstone: 1.1
        case .lapisGold: 0.85
        case .autumnHarvest: 1.0
        case .safariLodge: 1.1
        case .galleryNoir: 0.8
        case .honeyOnyx: 0.85
        }
    }

    var patinaAmount: Float {
        switch self {
        case .classicStudy: 0.30
        case .neroMarble: 0.12
        case .tournamentClub: 0.45
        case .ebonySalon: 0.2
        case .verdeImperial: 0.15
        case .nordicLoft: 0.1
        case .cinnabarLacquer: 0.35
        case .tuscanVilla: 0.4
        case .glacier: 0.1
        case .artDeco: 0.25
        case .kyotoWashi: 0.15
        case .concreteAtelier: 0.3
        case .coastalDriftwood: 0.5   // sea-weathered brass
        case .cherryOrchard: 0.3
        case .roseQuartz: 0.1
        case .volcanic: 0.2
        case .purpleheartRoyale: 0.35
        case .desertSandstone: 0.45
        case .lapisGold: 0.2
        case .autumnHarvest: 0.4
        case .safariLodge: 0.5
        case .galleryNoir: 0.05
        case .honeyOnyx: 0.3
        }
    }

    var lampIntensity: CGFloat {
        switch self {
        case .classicStudy: 2300
        case .neroMarble: 2000
        case .tournamentClub: 2400
        case .ebonySalon: 2300
        case .verdeImperial: 2000
        case .nordicLoft: 2250
        case .cinnabarLacquer: 2100
        case .tuscanVilla: 2150
        case .glacier: 1950
        case .artDeco: 2150
        case .kyotoWashi: 2200
        case .concreteAtelier: 2350
        case .coastalDriftwood: 2300
        case .cherryOrchard: 2300
        case .roseQuartz: 2000
        case .volcanic: 2300
        case .purpleheartRoyale: 2200
        case .desertSandstone: 2400
        case .lapisGold: 2000
        case .autumnHarvest: 2350
        case .safariLodge: 2400
        case .galleryNoir: 2050
        case .honeyOnyx: 2100
        }
    }

    var backdrop: UIColor {
        switch self {
        case .classicStudy: UIColor(red: 0.03, green: 0.08, blue: 0.05, alpha: 1)
        case .neroMarble: UIColor(red: 0.05, green: 0.055, blue: 0.06, alpha: 1)
        case .tournamentClub: UIColor(red: 0.08, green: 0.035, blue: 0.02, alpha: 1)
        case .ebonySalon: UIColor(red: 0.06, green: 0.02, blue: 0.02, alpha: 1)
        case .verdeImperial: UIColor(red: 0.02, green: 0.05, blue: 0.04, alpha: 1)
        case .nordicLoft: UIColor(red: 0.07, green: 0.07, blue: 0.075, alpha: 1)
        case .cinnabarLacquer: UIColor(red: 0.03, green: 0.025, blue: 0.06, alpha: 1)
        case .tuscanVilla: UIColor(red: 0.08, green: 0.055, blue: 0.035, alpha: 1)
        case .glacier: UIColor(red: 0.03, green: 0.05, blue: 0.07, alpha: 1)
        case .artDeco: UIColor(red: 0.02, green: 0.04, blue: 0.05, alpha: 1)
        case .kyotoWashi: UIColor(red: 0.06, green: 0.06, blue: 0.04, alpha: 1)
        case .concreteAtelier: UIColor(red: 0.06, green: 0.06, blue: 0.06, alpha: 1)
        case .coastalDriftwood: UIColor(red: 0.05, green: 0.07, blue: 0.09, alpha: 1)
        case .cherryOrchard: UIColor(red: 0.03, green: 0.05, blue: 0.03, alpha: 1)
        case .roseQuartz: UIColor(red: 0.06, green: 0.04, blue: 0.045, alpha: 1)
        case .volcanic: UIColor(red: 0.05, green: 0.03, blue: 0.025, alpha: 1)
        case .purpleheartRoyale: UIColor(red: 0.04, green: 0.02, blue: 0.06, alpha: 1)
        case .desertSandstone: UIColor(red: 0.08, green: 0.045, blue: 0.025, alpha: 1)
        case .lapisGold: UIColor(red: 0.02, green: 0.03, blue: 0.07, alpha: 1)
        case .autumnHarvest: UIColor(red: 0.07, green: 0.04, blue: 0.02, alpha: 1)
        case .safariLodge: UIColor(red: 0.06, green: 0.05, blue: 0.03, alpha: 1)
        case .galleryNoir: UIColor(red: 0.025, green: 0.025, blue: 0.03, alpha: 1)
        case .honeyOnyx: UIColor(red: 0.06, green: 0.035, blue: 0.02, alpha: 1)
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
