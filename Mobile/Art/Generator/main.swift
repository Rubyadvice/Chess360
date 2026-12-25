// Generates every piece model and wood texture the iPhone/iPad app ships.
//
//   ./generate.sh        (from this folder; writes ../Meshes and ../Wood)
//
// The set is an original design in the spirit of the turned Viennese coffeehouse sets of the
// 19th century: a wide stepped foot, a bell skirt, a slender stem and stacked thin collars.
// Nothing here is derived from another model or image; all of it is the arithmetic below.
//
// Units: a board square is 10 across, y is up, white's knight looks toward -z (rank 8).
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

typealias V2 = SIMD2<Float>
typealias V3 = SIMD3<Float>

// MARK: Mesh

struct Mesh {
    var points: [V3] = []
    var normals: [V3] = []      // per vertex
    var uvs: [V2] = []          // per vertex
    var faces: [[Int]] = []     // quads or triangles, counter-clockwise from outside

    mutating func append(_ other: Mesh) {
        let base = points.count
        points += other.points
        normals += other.normals
        uvs += other.uvs
        faces += other.faces.map { $0.map { $0 + base } }
    }

    var triangles: Int { faces.reduce(0) { $0 + $1.count - 2 } }

    func usda(named name: String) -> String {
        func f(_ x: Float) -> String { String(format: "%.5g", abs(x) < 1e-6 ? 0 : x) }
        func v3(_ list: [V3]) -> String { list.map { "(\(f($0.x)), \(f($0.y)), \(f($0.z)))" }.joined(separator: ", ") }
        let low = points.reduce(V3(repeating: .infinity)) { simd_min($0, $1) }
        let high = points.reduce(V3(repeating: -.infinity)) { simd_max($0, $1) }
        return """
        #usda 1.0
        (
            defaultPrim = "\(name)"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Mesh "\(name)"
        {
            float3[] extent = [\(v3([low, high]))]
            int[] faceVertexCounts = [\(faces.map { String($0.count) }.joined(separator: ", "))]
            int[] faceVertexIndices = [\(faces.flatMap { $0 }.map(String.init).joined(separator: ", "))]
            normal3f[] normals = [\(v3(normals))] (
                interpolation = "vertex"
            )
            point3f[] points = [\(v3(points))]
            texCoord2f[] primvars:st = [\(uvs.map { "(\(f($0.x)), \(f($0.y)))" }.joined(separator: ", "))] (
                interpolation = "vertex"
            )
            uniform token subdivisionScheme = "none"
        }

        """
    }
}

/// Wood grain runs along a texture's x axis, and up the height of a piece.
let grainHeight: Float = 21.5

// MARK: Turning

/// A lathe profile, drawn from the foot's rim up to the axis.
struct Profile {
    private(set) var points: [V2]          // (radius, height)
    init(_ r: Float, _ y: Float) { points = [V2(r, y)] }

    mutating func line(_ r: Float, _ y: Float) { points.append(V2(r, y)) }

    /// A quadratic sweep through the control point.
    mutating func curve(_ cr: Float, _ cy: Float, _ r: Float, _ y: Float, _ steps: Int = 6) {
        let a = points.last!, c = V2(cr, cy), b = V2(r, y)
        for i in 1...steps {
            let t = Float(i) / Float(steps)
            points.append(a * (1 - t) * (1 - t) + c * 2 * t * (1 - t) + b * t * t)
        }
    }

    /// A round bead from here to (r, y), standing proud by `out`.
    mutating func bead(_ r: Float, _ y: Float, out: Float, _ steps: Int = 6) {
        let a = points.last!, b = V2(r, y)
        let along = b - a
        let normal = simd_normalize(V2(along.y, -along.x))
        for i in 1...steps {
            let t = Float(i) / Float(steps)
            points.append(a + along * (0.5 - 0.5 * cos(.pi * t)) + normal * out * sin(.pi * t))
        }
    }

    /// A thin collar: out to `wide`, round the edge, back in to `r`.
    mutating func disc(_ wide: Float, height: Float, to r: Float) {
        let y = points.last!.y
        line(wide, y + 0.02)
        bead(wide, y + height, out: height * 0.5, 4)
        line(r, y + height + 0.02)
    }
}

func turn(_ profile: Profile, segments: Int, shape: ((_ point: V2, _ angle: Float) -> V2)? = nil) -> Mesh {
    let p = profile.points
    let crease: Float = cos(38 * .pi / 180)
    // Split the profile where it turns sharply, so edges stay crisp and curves stay smooth.
    var rings: [(point: V2, normal: V2)] = []
    var bands: [(Int, Int)] = []
    func side(_ i: Int) -> V2 {
        let d = p[i + 1] - p[i]
        return simd_normalize(V2(d.y, -d.x))
    }
    var previous = 0
    for i in 0..<p.count {
        let before = i > 0 ? side(i - 1) : side(0)
        let after = i < p.count - 1 ? side(i) : before
        if i == 0 {
            rings.append((p[0], after)); previous = 0
        } else if i == p.count - 1 || simd_dot(before, after) > crease {
            rings.append((p[i], simd_normalize(before + after)))
            bands.append((previous, rings.count - 1)); previous = rings.count - 1
        } else {
            rings.append((p[i], before))
            bands.append((previous, rings.count - 1))
            rings.append((p[i], after)); previous = rings.count - 1
        }
    }
    var mesh = Mesh()
    for ring in rings {
        for s in 0...segments {
            let angle = Float(s) / Float(segments) * 2 * .pi
            let q = shape?(ring.point, angle) ?? ring.point
            let onAxis = ring.point.x < 1e-4
            let n = onAxis ? V3(0, ring.normal.y >= 0 ? 1 : -1, 0)
                : V3(cos(angle) * ring.normal.x, ring.normal.y, sin(angle) * ring.normal.x)
            mesh.points.append(V3(cos(angle) * q.x, q.y, sin(angle) * q.x))
            mesh.normals.append(n)
            mesh.uvs.append(V2(q.y / grainHeight, Float(s) / Float(segments)))
        }
    }
    let row = segments + 1
    for (a, b) in bands {
        for s in 0..<segments {
            let quad = [a * row + s, b * row + s, b * row + s + 1, a * row + s + 1]
            let low = rings[a].point.x < 1e-4, high = rings[b].point.x < 1e-4
            mesh.faces.append(low ? [quad[0], quad[1], quad[2]] : high ? [quad[0], quad[1], quad[3]] : quad)
        }
    }
    if shape != nil { mesh.recomputeNormals(row: row) }
    return mesh
}

extension Mesh {
    /// Area-weighted normals, joined across the seam of a turned surface.
    mutating func recomputeNormals(row: Int) {
        var sum = [V3](repeating: .zero, count: points.count)
        for face in faces {
            let n = simd_cross(points[face[1]] - points[face[0]], points[face[2]] - points[face[0]])
            for i in face { sum[i] += n }
        }
        for start in stride(from: 0, to: points.count, by: row) {
            let joined = sum[start] + sum[start + row - 1]
            sum[start] = joined
            sum[start + row - 1] = joined
        }
        for i in points.indices where simd_length(sum[i]) > 1e-9 { normals[i] = simd_normalize(sum[i]) }
    }
}

// MARK: Carving

func smin(_ a: Float, _ b: Float, _ k: Float) -> Float {
    let h = max(k - abs(a - b), 0) / k
    return min(a, b) - h * h * k * 0.25
}
func smax(_ a: Float, _ b: Float, _ k: Float) -> Float { -smin(-a, -b, k) }

func capsule(_ p: V3, _ a: V3, _ b: V3, _ r: Float) -> Float {
    let ab = b - a
    let t = simd_clamp(simd_dot(p - a, ab) / simd_dot(ab, ab), 0, 1)
    return simd_distance(p, a + ab * t) - r
}
func ellipsoid(_ p: V3, _ c: V3, _ r: V3) -> Float {
    let q = (p - c) / r
    return (simd_length(q) - 1) * r.min()
}
func box(_ p: V3, _ half: V3, _ round: Float) -> Float {
    let q = simd_abs(p) - half + round
    return simd_length(simd_max(q, .zero)) + min(q.max(), 0) - round
}

/// Turns a distance field into a quad mesh (surface nets), with vertices pulled onto the
/// surface and normals taken from the field.
func carve(low: V3, high: V3, cell: Float, _ field: (V3) -> Float) -> Mesh {
    let n = SIMD3<Int>(Int(((high.x - low.x) / cell).rounded(.up)) + 1,
                       Int(((high.y - low.y) / cell).rounded(.up)) + 1,
                       Int(((high.z - low.z) / cell).rounded(.up)) + 1)
    func at(_ x: Int, _ y: Int, _ z: Int) -> Int { x + n.x * (y + n.y * z) }
    func position(_ x: Int, _ y: Int, _ z: Int) -> V3 { low + V3(Float(x), Float(y), Float(z)) * cell }
    var value = [Float](repeating: 0, count: n.x * n.y * n.z)
    for z in 0..<n.z { for y in 0..<n.y { for x in 0..<n.x { value[at(x, y, z)] = field(position(x, y, z)) } } }
    func gradient(_ p: V3) -> V3 {
        let e: Float = cell * 0.35
        return V3(field(p + V3(e, 0, 0)) - field(p - V3(e, 0, 0)),
                  field(p + V3(0, e, 0)) - field(p - V3(0, e, 0)),
                  field(p + V3(0, 0, e)) - field(p - V3(0, 0, e))) / (2 * e)
    }
    var mesh = Mesh()
    var vertex = [Int](repeating: -1, count: value.count)
    for z in 0..<n.z - 1 { for y in 0..<n.y - 1 { for x in 0..<n.x - 1 {
        var sum = V3.zero, count: Float = 0
        func edge(_ a: SIMD3<Int>, _ b: SIMD3<Int>) {
            let va = value[at(a.x, a.y, a.z)], vb = value[at(b.x, b.y, b.z)]
            guard (va < 0) != (vb < 0) else { return }
            sum += simd_mix(position(a.x, a.y, a.z), position(b.x, b.y, b.z), V3(repeating: va / (va - vb)))
            count += 1
        }
        for i in 0...1 { for j in 0...1 {
            edge(SIMD3(x, y + i, z + j), SIMD3(x + 1, y + i, z + j))
            edge(SIMD3(x + i, y, z + j), SIMD3(x + i, y + 1, z + j))
            edge(SIMD3(x + i, y + j, z), SIMD3(x + i, y + j, z + 1))
        } }
        guard count > 0 else { continue }
        var p = sum / count
        let start = p
        for _ in 0..<3 {
            let g = gradient(p)
            let step = g * (field(p) / max(simd_length_squared(g), 0.05))
            p -= step * 0.8
            p = simd_clamp(p, start - cell * 0.6, start + cell * 0.6)
        }
        vertex[at(x, y, z)] = mesh.points.count
        mesh.points.append(p)
        mesh.normals.append(simd_normalize(gradient(p) + V3(0, 1e-6, 0)))
        // Mirrored around the piece, so the grain meets itself front and back with no seam.
        let around = abs(atan2(p.x, -p.z)) / .pi
        mesh.uvs.append(V2(p.y / grainHeight, 0.02 + 0.96 * around))
    } } }
    for z in 1..<n.z - 1 { for y in 1..<n.y - 1 { for x in 1..<n.x - 1 {
        let inside = value[at(x, y, z)] < 0
        func quad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            let list = inside ? [a, b, c, d] : [d, c, b, a]
            let corners = list.map { vertex[$0] }
            if corners.allSatisfy({ $0 >= 0 }) { mesh.faces.append(corners) }
        }
        if inside != (value[at(x + 1, y, z)] < 0) {
            quad(at(x, y - 1, z - 1), at(x, y, z - 1), at(x, y, z), at(x, y - 1, z))
        }
        if inside != (value[at(x, y + 1, z)] < 0) {
            quad(at(x - 1, y, z - 1), at(x - 1, y, z), at(x, y, z), at(x, y, z - 1))
        }
        if inside != (value[at(x, y, z + 1)] < 0) {
            quad(at(x - 1, y - 1, z), at(x, y - 1, z), at(x, y, z), at(x - 1, y, z))
        }
    } } }
    return mesh
}

// MARK: The set

/// The foot every piece shares: a low plinth, a step, a bead and the start of the bell.
func foot(_ r: Float, scale h: Float = 1) -> Profile {
    var p = Profile(0, 0)
    p.line(r * 0.97, 0)
    p.line(r, 0.10)
    p.line(r, 0.75 * h)
    p.bead(r * 0.95, 1.15 * h, out: 0.14, 4)
    p.line(r * 0.86, 1.2 * h)
    p.bead(r * 0.80, 1.85 * h, out: 0.30, 5)
    p.line(r * 0.72, 1.9 * h)
    return p
}

func pawn() -> Mesh {
    var p = foot(3.05, scale: 0.9)
    p.curve(1.05, 2.6, 0.80, 5.9, 8)
    p.disc(1.75, height: 0.34, to: 1.05)
    p.disc(1.35, height: 0.26, to: 0.85)
    p.line(0.80, 7.15)
    // A slightly flattened ball with a small button on top.
    for i in 1...9 {
        let a = -1.10 + Float(i) / 9 * (1.10 + 1.38)
        p.line(1.72 * cos(a), 8.75 + 1.62 * sin(a))
    }
    p.bead(0, 10.95, out: 0.22, 4)
    return turn(p, segments: 36)
}

func rook() -> Mesh {
    var p = foot(3.4)
    p.curve(1.85, 2.9, 1.72, 7.4, 7)
    p.disc(2.35, height: 0.36, to: 1.95)
    p.curve(1.95, 8.3, 2.45, 8.65, 4)
    p.disc(2.82, height: 0.34, to: 2.3)
    p.line(0, 9.05)
    var mesh = turn(p, segments: 44)
    // The parapet: a ring cut by six embrasures.
    mesh.append(carve(low: V3(-3.1, 8.7, -3.1), high: V3(3.1, 12.1, 3.1), cell: 0.23) { q in
        let r = simd_length(V2(q.x, q.z))
        let flare = 2.62 + max(q.y - 9, 0) * 0.10
        var d = max(r - flare, abs(q.y - 10.20) - 1.40)
        d = smax(d, -max(r - 1.75, 9.75 - q.y), 0.10)
        var a = atan2(q.x, q.z) / (.pi / 3)
        a = (a - a.rounded()) * (.pi / 3)
        let across = abs(sin(a)) * r - 0.40
        d = smax(d, -max(across, 10.55 - q.y), 0.12)
        return d
    })
    return mesh
}

func bishop() -> Mesh {
    var p = foot(3.45)
    p.curve(1.15, 3.0, 0.82, 8.1, 9)
    p.disc(2.05, height: 0.32, to: 1.25)
    p.disc(1.65, height: 0.28, to: 1.05)
    p.disc(1.30, height: 0.24, to: 0.80)
    p.line(0.75, 9.55)
    p.line(0, 9.55)
    var mesh = turn(p, segments: 44)
    // A slim flame-shaped mitre with a slanted cut and a bead for a tip.
    mesh.append(carve(low: V3(-2.1, 9.1, -2.1), high: V3(2.1, 16.6, 2.1), cell: 0.21) { q in
        let r = simd_length(V2(q.x, q.z))
        let t = simd_clamp((q.y - 9.25) / 5.75, 0, 1)
        let width = 1.78 * pow(sin(.pi * pow(t, 0.62)), 0.80) + 0.02
        var d = max((r - width) * 0.82, max(9.25 - q.y, q.y - 15.0))
        d = smin(d, simd_distance(q, V3(0, 15.35, 0)) - 0.52, 0.22)
        // The cut opens to the side, where both players can see it.
        let slanted = simd_dot(q - V3(0.55, 13.0, 0), simd_normalize(V3(-0.95, 1, 0)))
        let cut = max(abs(slanted) - 0.18, -0.10 - q.x)
        return smax(d, -cut, 0.08)
    })
    return mesh
}

func queen() -> Mesh {
    var p = foot(3.95, scale: 1.05)
    p.curve(1.30, 3.4, 0.92, 10.6, 10)
    p.disc(2.35, height: 0.34, to: 1.45)
    p.disc(1.85, height: 0.30, to: 1.20)
    p.disc(1.50, height: 0.26, to: 0.95)
    p.line(0.95, 12.2)
    p.curve(1.05, 14.6, 2.30, 16.1, 8)
    p.bead(2.05, 16.45, out: 0.16, 4)
    p.line(1.75, 16.25)
    p.curve(1.45, 17.25, 0.42, 17.55, 5)
    for i in 1...6 {
        let a = -1.0 + Float(i) / 6 * (1.0 + .pi / 2)
        p.line(max(0.72 * cos(a), 0), 18.15 + 0.72 * sin(a))
    }
    // Eight petals open toward the rim of the cup.
    return turn(p, segments: 64) { q, angle in
        let open = simd_smoothstep(13.4, 16.1, q.y) * (1 - simd_smoothstep(16.5, 17.0, q.y))
        guard open > 0, q.x > 1.0 else { return q }
        let petal = abs(cos(angle * 4))
        return V2(q.x * (1 - 0.10 * open * (1 - petal)), q.y - 0.55 * open * (1 - petal) * (1 - petal))
    }
}

func king() -> Mesh {
    var p = foot(4.1, scale: 1.1)
    p.curve(1.45, 3.6, 1.02, 11.4, 10)
    p.disc(2.55, height: 0.36, to: 1.60)
    p.disc(2.05, height: 0.32, to: 1.35)
    p.disc(1.65, height: 0.28, to: 1.05)
    p.line(1.05, 13.1)
    p.curve(1.20, 14.9, 2.05, 16.9, 7)
    p.disc(2.28, height: 0.36, to: 1.95)
    p.curve(1.75, 18.35, 0.50, 18.55, 6)
    p.bead(0.42, 19.05, out: 0.22, 4)
    p.line(0, 19.05)
    var mesh = turn(p, segments: 48)
    // A small cross with flared arms.
    mesh.append(carve(low: V3(-1.5, 18.8, -0.7), high: V3(1.5, 21.6, 0.7), cell: 0.14) { q in
        let c = q - V3(0, 20.15, 0)
        let upright = box(c, V3(0.26 + 0.17 * abs(c.y) / 1.2, 1.18, 0.36), 0.08)
        let arms = box(c - V3(0, 0.12, 0), V3(1.22, 0.24 + 0.17 * abs(c.x), 0.36), 0.08)
        return smin(upright, arms, 0.12)
    })
    return mesh
}

/// Closed Catmull-Rom outline through the given points.
func outline(_ points: [V2], steps: Int = 6) -> [V2] {
    points.indices.flatMap { i -> [V2] in
        let n = points.count
        let a = points[(i + n - 1) % n], b = points[i], c = points[(i + 1) % n], d = points[(i + 2) % n]
        return (0..<steps).map { step in
            let t = Float(step) / Float(steps)
            let linear = (c - a) * t
            let square = (2 * a - 5 * b + 4 * c - d) * (t * t)
            let cube = (3 * b - a - 3 * c + d) * (t * t * t)
            return (2 * b + linear + square + cube) * 0.5
        }
    }
}

/// Signed distance to a polygon, negative inside.
func polygon(_ p: V2, _ v: [V2]) -> Float {
    var d = simd_length_squared(p - v[0]), sign: Float = 1
    var j = v.count - 1
    for i in v.indices {
        let e = v[j] - v[i], w = p - v[i]
        let b = w - e * simd_clamp(simd_dot(w, e) / simd_dot(e, e), 0, 1)
        d = min(d, simd_length_squared(b))
        let c0 = p.y >= v[i].y, c1 = p.y < v[j].y, c2 = e.x * w.y > e.y * w.x
        if (c0 && c1 && c2) || (!c0 && !c1 && !c2) { sign = -sign }
        j = i
    }
    return sign * sqrt(d)
}

func knight() -> Mesh {
    var p = foot(3.8)
    p.curve(2.55, 2.3, 2.75, 3.3, 5)
    p.disc(3.05, height: 0.40, to: 2.7)
    p.line(0, 3.75)
    var mesh = turn(p, segments: 48)

    // The horse in profile: (forward, up). Chin tucked, neck arched, one clean crest.
    let shape = outline([
        V2(2.35, 3.5), V2(2.75, 4.9), V2(2.65, 6.3), V2(1.95, 7.6), V2(1.15, 8.7), V2(1.05, 9.6),
        V2(1.75, 9.75), V2(2.65, 9.15), V2(3.35, 8.65), V2(4.0, 8.75), V2(4.25, 9.35), V2(4.1, 10.2),
        V2(3.45, 11.4), V2(2.80, 12.6), V2(2.05, 13.5), V2(1.0, 14.15), V2(-0.35, 14.10),
        V2(-1.7, 13.2), V2(-2.75, 11.6), V2(-3.15, 9.6), V2(-3.0, 7.4), V2(-2.75, 5.4), V2(-2.35, 3.5)
    ])
    let crest = [V2(0.7, 14.2), V2(-0.35, 14.1), V2(-1.7, 13.2), V2(-2.75, 11.6), V2(-3.15, 9.6), V2(-3.0, 7.4), V2(-2.8, 5.8)]
    // Grooves between the locks of the mane, each sweeping down and forward from the crest.
    let locks: [(V2, V2)] = [
        (V2(-0.05, 14.5), V2(0.45, 12.7)), (V2(-1.10, 14.0), V2(-0.45, 12.0)), (V2(-2.10, 13.1), V2(-1.15, 11.1)),
        (V2(-2.90, 11.9), V2(-1.60, 10.0)), (V2(-3.35, 10.5), V2(-1.80, 8.8)), (V2(-3.40, 9.0), V2(-1.75, 7.5)),
        (V2(-3.25, 7.5), V2(-1.60, 6.3))
    ]
    func segment(_ p: V2, _ a: V2, _ b: V2) -> Float {
        let ab = b - a
        return simd_distance(p, a + ab * simd_clamp(simd_dot(p - a, ab) / simd_dot(ab, ab), 0, 1))
    }
    mesh.append(carve(low: V3(-3.0, 3.2, -4.8), high: V3(3.0, 16.4, 3.8), cell: 0.215) { q in
        let side = sqrt(q.x * q.x + 0.0004)
        let f = -q.z
        let flat = V2(f, q.y)
        let edge = polygon(flat, shape)
        // Half-thickness: broad at the shoulders, slim through the neck, slimmer at the muzzle.
        let shoulder = 1 - simd_smoothstep(3.6, 9.0, q.y)
        let muzzle = simd_smoothstep(1.6, 4.0, f) * simd_smoothstep(7.8, 9.0, q.y)
        var wide = 1.38 + 1.05 * shoulder - 0.40 * muzzle
        let fromCrest = zip(crest, crest.dropFirst()).map { segment(flat, $0, $1) }.min()!
        let mane = 1 - simd_smoothstep(1.45, 1.75, fromCrest)
        let groove = locks.map { segment(flat, $0.0, $0.1) }.min()!
        wide += mane * (0.20 - 0.36 * exp(-groove * groove / 0.030))
        // Mouth, and the hollow behind the jaw.
        let mouth = segment(flat, V2(4.6, 9.35), V2(2.9, 9.75))
        wide -= 0.24 * exp(-mouth * mouth / 0.016)
        let jaw = segment(flat, V2(0.55, 9.6), V2(0.65, 12.0))
        wide -= 0.22 * exp(-jaw * jaw / 0.12)
        let round: Float = 1.15 + 0.6 * shoulder
        let rim = max(round + edge, 0) / round
        var d = (simd_length(V2(rim, side / wide)) - 1) * min(round, wide)
        let s = V3(side, q.y, f)
        // Cheek and brow.
        d = smin(d, ellipsoid(s, V3(0.62, 10.85, 1.75), V3(0.98, 1.35, 1.20)), 0.40)
        d = smin(d, capsule(s, V3(0.88, 12.62, 1.55), V3(0.78, 12.10, 2.65), 0.30), 0.35)
        // Pricked ears: leaf-shaped, leaning forward, hollowed in front.
        let ear = simd_clamp((q.y - 13.2) / 2.0, 0, 1)
        let core = V3(0.62 + 0.16 * ear, q.y, 1.0 + 0.45 * ear)
        let blade = 0.66 * pow(max(1 - ear, 0), 0.60) + 0.03
        var earShape = max((simd_length((s - core) / V3(0.85, 1, 1.15)) - blade) * 0.8, max(13.2 - q.y, q.y - 15.2))
        earShape = smax(earShape, -(simd_distance(s, core + V3(0.12, 0, 0.72)) - 0.40), 0.10)
        d = smin(d, earShape, 0.22)
        // Eye and nostril.
        d = smax(d, -(simd_distance(s, V3(1.52, 11.80, 2.20)) - 0.42), 0.12)
        d = smin(d, simd_distance(s, V3(1.08, 11.80, 2.20)) - 0.32, 0.05)
        d = smax(d, -(simd_distance(s, V3(1.05, 9.98, 3.68)) - 0.27), 0.12)
        return max(d, 3.45 - q.y)
    })
    return mesh
}

// MARK: Wood

struct Noise {
    let seed: UInt32
    private func hash(_ x: Int, _ y: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: x) &* 374_761_393 &+ UInt32(truncatingIfNeeded: y) &* 668_265_263 &+ seed &* 2_246_822_519
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Float((h ^ (h >> 16)) & 0xFFFF) / 65535
    }
    /// Value noise that repeats every (px, py) cells, so the textures tile.
    func value(_ x: Float, _ y: Float, _ px: Int, _ py: Int) -> Float {
        let ix = Int(floor(x)), iy = Int(floor(y))
        var fx = x - floor(x), fy = y - floor(y)
        fx = fx * fx * fx * (fx * (fx * 6 - 15) + 10)
        fy = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
        func at(_ i: Int, _ j: Int) -> Float { hash(((i % px) + px) % px, ((j % py) + py) % py) }
        let a = at(ix, iy) + (at(ix + 1, iy) - at(ix, iy)) * fx
        let b = at(ix, iy + 1) + (at(ix + 1, iy + 1) - at(ix, iy + 1)) * fx
        return a + (b - a) * fy
    }
    func layered(_ u: Float, _ v: Float, _ px: Int, _ py: Int, _ octaves: Int) -> Float {
        var sum: Float = 0, weight: Float = 0.5, total: Float = 0, k = 1
        for _ in 0..<octaves {
            sum += weight * value(u * Float(px * k), v * Float(py * k), px * k, py * k)
            total += weight; weight *= 0.5; k *= 2
        }
        return sum / total
    }
}

struct Wood {
    let name: String
    let light: V3, dark: V3, pore: V3
    /// Growth rings across the board, how far they wander, and how open the grain is.
    let rings: Float, wander: Float, pores: Float
    let seed: UInt32
}

func hex(_ value: UInt32) -> V3 {
    V3(Float(value >> 16 & 255), Float(value >> 8 & 255), Float(value & 255)) / 255
}

let woods = [
    Wood(name: "WhiteBoard", light: hex(0xE2BF8A), dark: hex(0xC4965C), pore: hex(0x8F6636), rings: 5, wander: 0.9, pores: 0.25, seed: 11),
    Wood(name: "BlackBoard", light: hex(0x7E4A2B), dark: hex(0x53291A), pore: hex(0x2C140C), rings: 6, wander: 1.1, pores: 0.55, seed: 23),
    Wood(name: "Border", light: hex(0x8A5428), dark: hex(0x5F3415), pore: hex(0x33190A), rings: 7, wander: 0.9, pores: 0.6, seed: 37),
    Wood(name: "WhitePiece", light: hex(0xDDAA62), dark: hex(0xBF8440), pore: hex(0x8A5A28), rings: 6, wander: 1.2, pores: 0.2, seed: 53),
    Wood(name: "BlackPiece", light: hex(0x55301F), dark: hex(0x301810), pore: hex(0x170A06), rings: 7, wander: 1.4, pores: 0.4, seed: 71)
]

func write(_ wood: Wood, to url: URL, size: Int = 512) {
    let noise = Noise(seed: wood.seed)
    var pixels = [UInt8](repeating: 255, count: size * size * 4)
    for y in 0..<size {
        for x in 0..<size {
            let u = Float(x) / Float(size), v = Float(y) / Float(size)
            let drift = noise.layered(u, v, 2, 3, 4) - 0.5
            // Whole rings top to bottom keep the tile seamless.
            let phase = v * wood.rings + drift * wood.wander * 2
            let ring = pow(0.5 + 0.5 * sin(phase * 2 * .pi), 1.7)
            let fibre = noise.layered(u, v + drift * 0.02, 3, 90, 3)
            let mottle = noise.layered(u, v, 4, 4, 3)
            let fleck = simd_smoothstep(0.70, 0.90, noise.layered(u, v, 14, 160, 2)) * wood.pores
            var color = simd_mix(wood.light, wood.dark, V3(repeating: simd_clamp(ring * 0.62 + (fibre - 0.5) * 0.75 + 0.12, 0, 1)))
            color *= 0.93 + 0.14 * mottle
            color = simd_mix(color, wood.pore, V3(repeating: fleck))
            let at = (y * size + x) * 4
            for c in 0..<3 { pixels[at + c] = UInt8(simd_clamp(color[c], 0, 1) * 255) }
        }
    }
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("could not write \(url.path)") }
}

// MARK: Output

let output = URL(fileURLWithPath: CommandLine.arguments[1]), scratch = URL(fileURLWithPath: CommandLine.arguments[2])
for (name, make) in [("king", king), ("queen", queen), ("bishop", bishop), ("knight", knight), ("rook", rook), ("pawn", pawn)] {
    let mesh = make()
    try mesh.usda(named: name).write(to: scratch.appendingPathComponent("\(name).usda"), atomically: true, encoding: .utf8)
    let top = mesh.points.map(\.y).max()!, reach = mesh.points.map { max(abs($0.x), abs($0.z)) }.max()!
    print("\(name): \(mesh.triangles) triangles, \(top) tall, \(reach) radius")
}
for wood in woods { write(wood, to: output.appendingPathComponent("Wood/\(wood.name).png")) }
