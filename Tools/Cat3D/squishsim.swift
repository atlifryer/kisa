// squishsim <Cat.usdz> <CatSquish.bin> [edgeSoft volSoft creep back iterations]
// Build: swiftc -O squishsim.swift -o squishsim (takes about 20 s to run).
// Soft-body simulation of a hand crushing the cat, baked into keyframes of a deformation lattice.
// The cat is voxelised into a lattice of cubes (5 tetrahedra each), simulated with XPBD (edge and volume
// constraints, after Müller's Ten Minute Physics), and squeezed by a hand made of capsule fingers. Memory
// foam: rest lengths creep towards the squeezed shape under load and slowly creep back afterwards.
//
// Output (little endian): "CSQ1", int32 nx, ny, nz, nActive, nFrames; float32 lo.xyz, cell;
// int32 nodeIndex[nActive]; float32 time[nFrames]; then per frame float16 displacement xyz per active node.
// Coordinates are normalised: origin at the bottom centre of the bounding box, 1 = the cat's height.
import Foundation
import ModelIO
import simd

setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
let asset = MDLAsset(url: URL(fileURLWithPath: args[1]))
var meshes: [MDLMesh] = []
func collect(_ o: MDLObject) { if let m = o as? MDLMesh { meshes.append(m) }; for c in o.children.objects { collect(c) } }
for k in 0..<asset.count { collect(asset.object(at: k)) }
let mesh = meshes[0]
let pd = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition)!
var P: [SIMD3<Float>] = (0..<mesh.vertexCount).map { i in
    let p = pd.dataStart + i * pd.stride
    return SIMD3(p.load(as: Float.self), p.load(fromByteOffset: 4, as: Float.self), p.load(fromByteOffset: 8, as: Float.self))
}
var tris: [SIMD3<Int>] = []
for case let sub as MDLSubmesh in mesh.submeshes! {
    let ib = sub.indexBuffer.map()
    for t in 0..<sub.indexCount / 3 {
        func idx(_ k: Int) -> Int {
            switch sub.indexType {
            case .uInt16: Int(ib.bytes.load(fromByteOffset: (t * 3 + k) * 2, as: UInt16.self))
            default: Int(ib.bytes.load(fromByteOffset: (t * 3 + k) * 4, as: UInt32.self))
            }
        }
        tris.append(SIMD3(idx(0), idx(1), idx(2)))
    }
}
let bb = asset.boundingBox
let H = bb.maxBounds.y - bb.minBounds.y
let base = SIMD3<Float>((bb.minBounds.x + bb.maxBounds.x) / 2, bb.minBounds.y, (bb.minBounds.z + bb.maxBounds.z) / 2)
P = P.map { ($0 - base) / H }
let lo0 = P.reduce(SIMD3<Float>(repeating: 1e9)) { simd_min($0, $1) }
let hi0 = P.reduce(SIMD3<Float>(repeating: -1e9)) { simd_max($0, $1) }
print("verts \(P.count) tris \(tris.count) box \(lo0) \(hi0)")

// MARK: lattice
let cell: Float = 0.052
let lo = lo0 - SIMD3(repeating: cell * 0.5)
let nx = Int(((hi0.x - lo.x) / cell).rounded(.up)) + 2
let ny = Int(((hi0.y - lo.y) / cell).rounded(.up)) + 2
let nz = Int(((hi0.z - lo.z) / cell).rounded(.up)) + 2
func node(_ i: Int, _ j: Int, _ k: Int) -> Int { (k * ny + j) * nx + i }
func nodePos(_ i: Int, _ j: Int, _ k: Int) -> SIMD3<Float> { lo + SIMD3(Float(i), Float(j), Float(k)) * cell }
let cx = nx - 1, cy = ny - 1, cz = nz - 1
var cellOn = [Bool](repeating: false, count: cx * cy * cz)
func cellIndex(_ i: Int, _ j: Int, _ k: Int) -> Int { (k * cy + j) * cx + i }
// Inside test per column along x: crossings of the line (y, z) with the triangles.
for k in 0..<cz { for j in 0..<cy {
    let y = lo.y + (Float(j) + 0.5) * cell, z = lo.z + (Float(k) + 0.5) * cell
    var xs: [Float] = []
    for t in tris {
        let a = P[t.x], b = P[t.y], c = P[t.z]
        // Barycentric in the yz plane.
        let d = (b.y - a.y) * (c.z - a.z) - (c.y - a.y) * (b.z - a.z)
        if abs(d) < 1e-12 { continue }
        let u = ((y - a.y) * (c.z - a.z) - (c.y - a.y) * (z - a.z)) / d
        let v = ((b.y - a.y) * (z - a.z) - (y - a.y) * (b.z - a.z)) / d
        if u < 0 || v < 0 || u + v > 1 { continue }
        xs.append(a.x + u * (b.x - a.x) + v * (c.x - a.x))
    }
    xs.sort()
    for i in 0..<cx {
        let x = lo.x + (Float(i) + 0.5) * cell
        if xs.filter({ $0 < x }).count % 2 == 1 { cellOn[cellIndex(i, j, k)] = true }
    }
} }
// Every cell holding a surface vertex too, so every vertex is embedded.
for p in P {
    let g = (p - lo) / cell
    cellOn[cellIndex(min(cx - 1, Int(g.x)), min(cy - 1, Int(g.y)), min(cz - 1, Int(g.z)))] = true
}
var active = [Int](repeating: -1, count: nx * ny * nz)
var X: [SIMD3<Float>] = []
var gridOf: [Int] = []
var tets: [SIMD4<Int>] = []
func particle(_ i: Int, _ j: Int, _ k: Int) -> Int {
    let n = node(i, j, k)
    if active[n] < 0 { active[n] = X.count; X.append(nodePos(i, j, k)); gridOf.append(n) }
    return active[n]
}
for k in 0..<cz { for j in 0..<cy { for i in 0..<cx where cellOn[cellIndex(i, j, k)] {
    let c = (0..<8).map { b in particle(i + (b & 1), j + (b >> 1 & 1), k + (b >> 2 & 1)) }
    // Five tetrahedra per cube, mirrored on alternate cubes so neighbours share faces.
    let even = (i + j + k) % 2 == 0
    let five: [[Int]] = even
        ? [[0, 1, 2, 4], [1, 3, 2, 7], [1, 4, 5, 7], [2, 4, 7, 6], [1, 2, 4, 7]]
        : [[0, 1, 3, 5], [0, 2, 3, 6], [0, 4, 5, 6], [3, 5, 6, 7], [0, 3, 5, 6]]
    for f in five { tets.append(SIMD4(c[f[0]], c[f[1]], c[f[2]], c[f[3]])) }
} } }
let n = X.count
print("lattice \(nx)x\(ny)x\(nz), cells \(cellOn.filter { $0 }.count), particles \(n), tets \(tets.count)")
let rest = X
func volume(_ t: SIMD4<Int>, _ x: [SIMD3<Float>]) -> Float {
    simd_dot(simd_cross(x[t.y] - x[t.x], x[t.z] - x[t.x]), x[t.w] - x[t.x]) / 6
}
// Fix tet orientation so rest volumes are positive.
tets = tets.map { volume($0, X) < 0 ? SIMD4($0.x, $0.z, $0.y, $0.w) : $0 }
var edgeSet = Set<SIMD2<Int>>()
for t in tets { let v = [t.x, t.y, t.z, t.w]; for a in 0..<4 { for b in a + 1..<4 { edgeSet.insert(SIMD2(min(v[a], v[b]), max(v[a], v[b]))) } } }
let edges = Array(edgeSet)
let L0 = edges.map { simd_distance(X[$0.x], X[$0.y]) }
var L = L0
let V0 = tets.map { volume($0, X) }
var V = V0

// Body radius at a height, from the surface.
func radius(at y: Float) -> Float {
    P.filter { abs($0.y - y) < 0.04 }.map { simd_length(SIMD2($0.x, $0.z)) }.sorted().last ?? 0.5
}

// MARK: the hand (normalised units). Angles in the xz plane: x = cos, z = sin; +z faces the viewer,
// +x is the viewer's right. The palm is behind, four fingers wrap round the viewer's left side to the
// front, the thumb round the right.
struct Finger { var y0: Float; var y1: Float; var from: Float; var to: Float; var r: Float; var squeeze: Float; var curl: Float }
let deg = Float.pi / 180
let fingers: [Finger] = [
    Finger(y0: 0.22, y1: 0.2, from: 260 * deg, to: 160 * deg, r: 0.095, squeeze: 0.13, curl: 0.09),   // little
    Finger(y0: 0.42, y1: 0.4, from: 265 * deg, to: 132 * deg, r: 0.11, squeeze: 0.17, curl: 0.12),    // ring
    Finger(y0: 0.6, y1: 0.58, from: 268 * deg, to: 124 * deg, r: 0.115, squeeze: 0.18, curl: 0.13),   // middle
    Finger(y0: 0.78, y1: 0.76, from: 265 * deg, to: 136 * deg, r: 0.11, squeeze: 0.14, curl: 0.1),    // index
    Finger(y0: 0.34, y1: 0.46, from: -95 * deg, to: 42 * deg, r: 0.13, squeeze: 0.16, curl: 0.1),     // thumb
]
// Timeline, seconds from the flash.
let closeEnd: Float = 0.14, openStart: Float = 0.42, openEnd: Float = 0.52, simEnd: Float = 3.6
func closing(_ t: Float) -> Float {
    func ease(_ p: Float) -> Float { let q = min(1, max(0, p)); return 1 - pow(1 - q, 3) }
    if t < closeEnd { return ease(t / closeEnd) * 0.92 }
    if t < openStart { return 0.92 + 0.08 * (t - closeEnd) / (openStart - closeEnd) }
    return max(0, 1 - ease((t - openStart) / (openEnd - openStart)))
}
let keyTimes: [Float] = [0, 0.035, 0.07, 0.105, 0.14, 0.24, 0.34, 0.42, 0.46, 0.5, 0.56, 0.66, 0.8, 1.0, 1.25, 1.55, 1.9, 2.3, 2.75, 3.2, 3.6]

let edgeSoft: Float = Float(args.count > 3 ? args[3] : "0.3")!
let volSoft: Float = Float(args.count > 4 ? args[4] : "1.0")!
// Softness relative to each constraint's own scale, so it doesn't depend on the lattice size.
let volScale: Float = tets.map { t -> Float in
    let x0 = X[t.x], x1 = X[t.y], x2 = X[t.z], x3 = X[t.w]
    return simd_length_squared(simd_cross(x3 - x1, x2 - x1)) + simd_length_squared(simd_cross(x2 - x0, x3 - x0))
        + simd_length_squared(simd_cross(x3 - x0, x1 - x0)) + simd_length_squared(simd_cross(x1 - x0, x2 - x0))
}.reduce(0, +) / Float(tets.count)
let creep: Float = Float(args.count > 5 ? args[5] : "6")!
let back: Float = Float(args.count > 6 ? args[6] : "0.75")!
let damping: Float = 12
let dt: Float = 1.0 / 900
let iterations = Int(args.count > 7 ? args[7] : "4")!
var v = [SIMD3<Float>](repeating: .zero, count: n)
let pinned = X.map { $0.y < cell * 0.6 }
var frames: [[SIMD3<Float>]] = []
var nextKey = 0
var time: Float = 0
// The body radius under each point of each finger, measured once.
let fingerBase = fingers.map { f in (0...14).map { s -> Float in
    let u = Float(s) / 14; return radius(at: f.y0 + (f.y1 - f.y0) * u) } }
func chainFast(_ fi: Int, close: Float) -> [SIMD3<Float>] {
    let f = fingers[fi]
    return (0...14).map { s in
        let u = Float(s) / 14
        let a = f.from + (f.to - f.from) * u
        let y = f.y0 + (f.y1 - f.y0) * u
        let tip = pow(max(0, (u - 0.6) / 0.4), 2)
        let rr = fingerBase[fi][s] + f.r + 0.03 - close * (f.squeeze + f.curl * tip)
        return SIMD3(cos(a) * rr, y, sin(a) * rr)
    }
}
let palmZ0 = -(P.map { -$0.z }.max()!) - 0.02
while nextKey < keyTimes.count {
    if time >= keyTimes[nextKey] - 1e-5 {
        frames.append(X)
        let inv = tets.indices.filter { volume(tets[$0], X) <= 0 }.count
        print(String(format: "key %.3f inverted %d", time, inv))
        nextKey += 1
        continue
    }
    let close = closing(time)
    let chains = close > 0.001 ? (0..<fingers.count).map { chainFast($0, close: close) } : []
    let palmZ = palmZ0 + close * 0.14
    var prev = X
    for i in 0..<n where !pinned[i] { X[i] += v[i] * dt }
    for _ in 0..<iterations {
        let ae = edgeSoft * 2
        for e in 0..<edges.count {
            let a = edges[e].x, b = edges[e].y
            let wa: Float = pinned[a] ? 0 : 1, wb: Float = pinned[b] ? 0 : 1
            if wa + wb == 0 { continue }
            let d = X[a] - X[b]; let len = simd_length(d)
            if len < 1e-9 { continue }
            let c = len - L[e]
            let s = -c / (wa + wb + ae)
            let g = d / len
            X[a] += g * (s * wa); X[b] -= g * (s * wb)
        }
        let av = volSoft * volScale
        for t in 0..<tets.count {
            let id = [tets[t].x, tets[t].y, tets[t].z, tets[t].w]
            let x0 = X[id[0]], x1 = X[id[1]], x2 = X[id[2]], x3 = X[id[3]]
            let g = [simd_cross(x3 - x1, x2 - x1), simd_cross(x2 - x0, x3 - x0), simd_cross(x3 - x0, x1 - x0), simd_cross(x1 - x0, x2 - x0)]
            var wsum: Float = 0
            for k in 0..<4 where !pinned[id[k]] { wsum += simd_length_squared(g[k]) }
            if wsum == 0 { continue }
            let vol = simd_dot(simd_cross(x1 - x0, x2 - x0), x3 - x0) / 6
            let c = (vol - V[t]) * 6
            let s = -c / (wsum + av)
            for k in 0..<4 where !pinned[id[k]] { X[id[k]] += g[k] * s }
        }
        // The hand pushes the body out of the fingers and the palm.
        if close > 0.001 {
            for i in 0..<n where !pinned[i] {
                var p = X[i]
                if p.z < palmZ { p.z = palmZ }
                for (fi, ch) in chains.enumerated() {
                    let r = fingers[fi].r
                    if abs(p.y - ch[0].y) > r + 0.3 && abs(p.y - ch[14].y) > r + 0.3 { continue }
                    for s in 0..<14 {
                        let a = ch[s], b = ch[s + 1], ab = b - a
                        let u = min(1, max(0, simd_dot(p - a, ab) / simd_length_squared(ab)))
                        let q = a + ab * u, d = p - q, dl = simd_length(d)
                        if dl < r && dl > 1e-6 { p = q + d / dl * r }
                    }
                }
                X[i] = p
            }
        }
    }
    for i in 0..<n where !pinned[i] { v[i] = (X[i] - prev[i]) / dt * exp(-damping * dt) }
    prev = []
    // Memory foam: rest shape creeps towards the current one, and back to the original.
    // (It only sets while the hand is pressing; afterwards it only creeps back.)
    let set: Float = time < openEnd ? creep : 0
    for e in 0..<edges.count {
        let cur = simd_distance(X[edges[e].x], X[edges[e].y])
        L[e] += ((cur - L[e]) * set + (L0[e] - L[e]) * back) * dt
        L[e] = min(max(L[e], 0.5 * L0[e]), 1.6 * L0[e])
    }
    for t in 0..<tets.count {
        let cur = volume(tets[t], X)
        V[t] += ((cur - V[t]) * set + (V0[t] - V[t]) * back) * dt
        V[t] = min(max(V[t], 0.4 * V0[t]), 1.8 * V0[t])
    }
    time += dt
}

// MARK: write
var out = Data("CSQ1".utf8)
func i32(_ x: Int) { var y = Int32(x).littleEndian; withUnsafeBytes(of: &y) { out.append(contentsOf: $0) } }
func f32(_ x: Float) { var y = x.bitPattern.littleEndian; withUnsafeBytes(of: &y) { out.append(contentsOf: $0) } }
func f16(_ x: Float) { var y = Float16(x).bitPattern.littleEndian; withUnsafeBytes(of: &y) { out.append(contentsOf: $0) } }
for x in [nx, ny, nz, n, frames.count] { i32(x) }
f32(lo.x); f32(lo.y); f32(lo.z); f32(cell)
for g in gridOf { i32(g) }
for t in keyTimes { f32(t) }
for f in frames { for i in 0..<n { let d = f[i] - rest[i]; f16(d.x); f16(d.y); f16(d.z) } }
try! out.write(to: URL(fileURLWithPath: args[2]))
let maxD = frames.map { f in (0..<n).map { simd_length(f[$0] - rest[$0]) }.max()! }
print("max displacement per key:", maxD.map { String(format: "%.3f", $0) }.joined(separator: " "))
print("wrote \(out.count) bytes")
