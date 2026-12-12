import CoreGraphics
import Metal
import MetalKit
import SwiftUI
import simd

// MARK: - GPU layouts (must match Materials.metal)

struct GPUMaterialDesc {
    var colorA: SIMD4<Float>
    var colorB: SIMD4<Float>
    var colorC: SIMD4<Float>
    var params0: SIMD4<Float>
    var params1: SIMD4<Float>

    init(_ recipe: SurfaceRecipe) {
        colorA = SIMD4(recipe.colorA, 1)
        colorB = SIMD4(recipe.colorB, 1)
        colorC = SIMD4(recipe.colorC, 1)
        params0 = SIMD4(recipe.kind.rawValue, recipe.scale, recipe.figure, recipe.roughness)
        params1 = SIMD4(recipe.seed, recipe.pores, recipe.bump, recipe.variation)
    }
}

struct GPUBakeParams {
    var primary: GPUMaterialDesc
    var secondary: GPUMaterialDesc
    /// mode (0 single, 1 checkerboard), output (0 albedo, 1 normal, 2 roughness), seam width, squares per side
    var layout: SIMD4<Float>
}

// MARK: - Baked results

/// Albedo (sRGB view), tangent-space normal, and roughness for one surface.
final class BakedSurfaceSet: @unchecked Sendable {
    let albedo: MTLTexture
    let normal: MTLTexture
    let roughness: MTLTexture
    let bytes: Int

    init(albedo: MTLTexture, normal: MTLTexture, roughness: MTLTexture, bytes: Int) {
        self.albedo = albedo
        self.normal = normal
        self.roughness = roughness
        self.bytes = bytes
    }
}

/// Every static texture one theme needs. Built once per theme switch, off the main thread.
final class BakedTheme: @unchecked Sendable {
    let theme: AnalysisMaterialTheme
    let board: BakedSurfaceSet
    let frame: BakedSurfaceSet
    let table: BakedSurfaceSet
    let lightPieces: BakedSurfaceSet?
    let darkPieces: BakedSurfaceSet?
    let trayLining: BakedSurfaceSet?
    let bakeDuration: TimeInterval

    init(theme: AnalysisMaterialTheme, board: BakedSurfaceSet, frame: BakedSurfaceSet, table: BakedSurfaceSet,
         lightPieces: BakedSurfaceSet?, darkPieces: BakedSurfaceSet?, trayLining: BakedSurfaceSet?,
         bakeDuration: TimeInterval) {
        self.theme = theme
        self.board = board
        self.frame = frame
        self.table = table
        self.lightPieces = lightPieces
        self.darkPieces = darkPieces
        self.trayLining = trayLining
        self.bakeDuration = bakeDuration
    }

    var memoryBytes: Int {
        [board, frame, table, lightPieces, darkPieces, trayLining].compactMap { $0?.bytes }.reduce(0, +)
    }
}

/// Texture sizes, tunable per device class.
struct BakeResolution: Sendable {
    var boardAlbedo = 2048
    var boardDetail = 1024
    var tableAlbedo = 1024
    var tableDetail = 1024
    var frame = 1024
    var piece = 512
    var swatch = 256

    static let current: BakeResolution = {
        var resolution = BakeResolution()
        if ProcessInfo.processInfo.physicalMemory < 3 << 30 {
            resolution.boardAlbedo = 1024
            resolution.boardDetail = 512
        }
        return resolution
    }()
}

// MARK: - Baker

/// Runs the `bakeSurface` kernel. Thread-safe: each bake uses its own command buffer.
final class MaterialBaker: @unchecked Sendable {
    static let shared = MaterialBaker()

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let loader: MTKTextureLoader

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let function = library.makeFunction(name: "bakeSurface"),
              let pipeline = try? device.makeComputePipelineState(function: function)
        else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        loader = MTKTextureLoader(device: device)
    }

    func bakeTheme(_ theme: AnalysisMaterialTheme, resolution: BakeResolution = .current) -> BakedTheme? {
        let start = CFAbsoluteTimeGetCurrent()
        guard let commands = queue.makeCommandBuffer() else { return nil }
        let board = surfaceSet(slot: "board", theme: theme, primary: theme.lightSquares, secondary: theme.darkSquares,
                               checker: true, albedoSize: resolution.boardAlbedo, detailSize: resolution.boardDetail, in: commands)
        let frame = surfaceSet(slot: "frame", theme: theme, primary: theme.frame, checker: false,
                               albedoSize: resolution.frame, detailSize: resolution.frame / 2, in: commands)
        let table = surfaceSet(slot: "table", theme: theme, primary: theme.table, checker: false,
                               albedoSize: resolution.tableAlbedo, detailSize: resolution.tableDetail, in: commands)
        var light: BakedSurfaceSet?
        var dark: BakedSurfaceSet?
        if case .varnishedWood = theme.pieceFinish {
            light = surfaceSet(slot: "pieces_light", theme: theme, primary: theme.lightPieces, checker: false,
                               albedoSize: resolution.piece, detailSize: resolution.piece / 2, in: commands)
            dark = surfaceSet(slot: "pieces_dark", theme: theme, primary: theme.darkPieces, checker: false,
                              albedoSize: resolution.piece, detailSize: resolution.piece / 2, in: commands)
        }
        let lining = surfaceSet(slot: "tray", theme: theme, primary: theme.trayLining, checker: false,
                                albedoSize: resolution.piece, detailSize: resolution.piece / 2, in: commands)
        guard let board, let frame, let table else { return nil }
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }
        return BakedTheme(theme: theme, board: board, frame: frame, table: table, lightPieces: light, darkPieces: dark,
                          trayLining: lining,
                          bakeDuration: CFAbsoluteTimeGetCurrent() - start)
    }

    /// Bakes a small tiling albedo swatch for SwiftUI.
    func bakeImage(_ recipe: SurfaceRecipe, size: Int) -> CGImage? {
        guard let commands = queue.makeCommandBuffer(),
              let texture = encode(single(recipe, output: 0), size: size, mipmapped: false, in: commands)
        else { return nil }
        commands.commit()
        commands.waitUntilCompleted()
        return image(from: texture)
    }

    // MARK: Encoding

    private func single(_ recipe: SurfaceRecipe, output: Float) -> GPUBakeParams {
        GPUBakeParams(primary: GPUMaterialDesc(recipe), secondary: GPUMaterialDesc(recipe),
                      layout: SIMD4(0, output, 0, 1))
    }

    private func surfaceSet(slot: String, theme: AnalysisMaterialTheme, primary: SurfaceRecipe, secondary: SurfaceRecipe? = nil,
                            checker: Bool, albedoSize: Int, detailSize: Int,
                            in commands: MTLCommandBuffer) -> BakedSurfaceSet? {
        func params(_ output: Float) -> GPUBakeParams {
            GPUBakeParams(primary: GPUMaterialDesc(primary), secondary: GPUMaterialDesc(secondary ?? primary),
                          layout: SIMD4(checker ? 1 : 0, output, 0.012, 8))
        }
        let albedo = override(theme: theme, slot: slot, map: "albedo", srgb: true)
            ?? encode(params(0), size: albedoSize, mipmapped: true, in: commands)
        let normal = override(theme: theme, slot: slot, map: "normal", srgb: false)
            ?? encode(params(1), size: detailSize, mipmapped: true, in: commands)
        let roughness = override(theme: theme, slot: slot, map: "roughness", srgb: false)
            ?? encode(params(2), size: detailSize, mipmapped: true, in: commands)
        guard let albedo, let normal, let roughness else { return nil }
        // RGBA8 plus a full mip chain (≈ 4/3). `allocatedSize` reads 0 on the Simulator.
        let bytes = [albedo, normal, roughness].map { $0.width * $0.height * 4 * 4 / 3 }.reduce(0, +)
        let srgb = albedo.pixelFormat == .rgba8Unorm ? albedo.makeTextureView(pixelFormat: .rgba8Unorm_srgb) ?? albedo : albedo
        return BakedSurfaceSet(albedo: srgb, normal: normal, roughness: roughness, bytes: bytes)
    }

    private func encode(_ params: GPUBakeParams, size: Int, mipmapped: Bool, in commands: MTLCommandBuffer) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size,
                                                                  mipmapped: mipmapped)
        descriptor.usage = [.shaderRead, .shaderWrite, .pixelFormatView]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor),
              let encoder = commands.makeComputeCommandEncoder()
        else { return nil }
        var uniforms = params
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<GPUBakeParams>.stride, index: 0)
        let width = pipeline.threadExecutionWidth
        let height = max(pipeline.maxTotalThreadsPerThreadgroup / width, 1)
        encoder.dispatchThreads(MTLSize(width: size, height: size, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
        if mipmapped, let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        }
        return texture
    }

    /// Swap-in hook for studio textures: drop `MaterialOverrides/<theme>/<slot>_<map>.png`
    /// (for example `classicStudy/board_albedo.png`) into the app bundle and it replaces the bake.
    private func override(theme: AnalysisMaterialTheme, slot: String, map: String, srgb: Bool) -> MTLTexture? {
        guard let url = Bundle.main.url(forResource: "\(slot)_\(map)", withExtension: "png",
                                        subdirectory: "MaterialOverrides/\(theme.rawValue)")
        else { return nil }
        return try? loader.newTexture(URL: url, options: [.SRGB: srgb, .generateMipmaps: true,
                                                          .textureStorageMode: MTLStorageMode.private.rawValue])
    }

    private func image(from texture: MTLTexture) -> CGImage? {
        let width = texture.width, height = texture.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - Library

/// Main-actor façade: owns the active theme's baked textures and the SwiftUI swatches.
@MainActor
final class MaterialLibrary: ObservableObject {
    static let shared = MaterialLibrary()

    @Published private(set) var baked: BakedTheme?
    @Published private(set) var swatches: [MaterialSwatch: CGImage] = [:]
    private var requested: AnalysisMaterialTheme?
    private var swatchesRequested = false

    /// Bakes `theme` in the background. Only the active theme stays resident.
    func prepare(_ theme: AnalysisMaterialTheme) {
        guard requested != theme else { return }
        requested = theme
        Task.detached(priority: .userInitiated) {
            let result = MaterialBaker.shared?.bakeTheme(theme)
            await MainActor.run {
                let library = MaterialLibrary.shared
                if library.requested == theme { library.baked = result }
            }
        }
    }

    func prepareSwatches() {
        guard !swatchesRequested else { return }
        swatchesRequested = true
        Task.detached(priority: .utility) {
            var images: [MaterialSwatch: CGImage] = [:]
            let size = BakeResolution.current.swatch
            for swatch in MaterialSwatch.allCases {
                if let recipe = swatch.recipe, let image = MaterialBaker.shared?.bakeImage(recipe, size: size) {
                    images[swatch] = image
                }
            }
            let finished = images
            await MainActor.run { MaterialLibrary.shared.swatches = finished }
        }
    }
}
