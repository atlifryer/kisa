// process <in.usdz> <bottomPhoto.png> <diffuse.png> <normal.png> <out.usdz> <cutY> <drop> <innerFrac>
// Cuts the scan at y = cutY (removing the floor), keeps the largest connected piece, closes the bottom with
// a rounded base (drop below the cut, shrinking to innerFrac of the cut radius) textured with a photo of
// the underside, and writes a tidy USDZ with its base at y = 0.
import AppKit
import SceneKit
import ModelIO

setvbuf(stdout, nil, _IONBF, 0)
let a = CommandLine.arguments
let inURL = URL(fileURLWithPath: a[1])
let bottomPhoto = a[2], diffusePath = a[3], normalPath = a[4]
let outURL = URL(fileURLWithPath: a[5])
let cutY = Float(a[6])!, drop = Float(a[7])!, innerFrac = Float(a[8])!

// MARK: load (ModelIO flattens USD's face-varying UVs into plain per-vertex attributes)
let asset = MDLAsset(url: inURL)
asset.loadTextures()
var meshes: [MDLMesh] = []
func collect(_ o: MDLObject) { if let m = o as? MDLMesh { meshes.append(m) }; for c in o.children.objects { collect(c) } }
for k in 0..<asset.count { collect(asset.object(at: k)) }
let mesh = meshes[0]
func attr<T>(_ name: String, _ make: (UnsafeRawPointer) -> T) -> [T] {
    let d = mesh.vertexAttributeData(forAttributeNamed: name)!
    return (0..<mesh.vertexCount).map { make(d.dataStart + $0 * d.stride) }
}
var P = attr(MDLVertexAttributePosition) { SIMD3<Float>($0.load(as: Float.self), $0.load(fromByteOffset: 4, as: Float.self), $0.load(fromByteOffset: 8, as: Float.self)) }
var N = attr(MDLVertexAttributeNormal) { SIMD3<Float>($0.load(as: Float.self), $0.load(fromByteOffset: 4, as: Float.self), $0.load(fromByteOffset: 8, as: Float.self)) }
var T = attr(MDLVertexAttributeTextureCoordinate) { SIMD2<Float>($0.load(as: Float.self), $0.load(fromByteOffset: 4, as: Float.self)) }
let sub = mesh.submeshes![0] as! MDLSubmesh
let ib = sub.indexBuffer.map()
var tris: [[Int]] = (0..<sub.indexCount / 3).map { t in (0..<3).map { k in
    switch sub.indexType {
    case .uInt16: Int(ib.bytes.load(fromByteOffset: (t * 3 + k) * 2, as: UInt16.self))
    case .uInt8: Int(ib.bytes.load(fromByteOffset: t * 3 + k, as: UInt8.self))
    default: Int(ib.bytes.load(fromByteOffset: (t * 3 + k) * 4, as: UInt32.self))
    }
} }
// ModelIO's UVs have v flipped relative to SceneKit's convention.
T = T.map { SIMD2($0.x, 1 - $0.y) }
print("transform", mesh.transform?.matrix ?? matrix_identity_float4x4)
print("in: verts \(P.count) tris \(tris.count)")

// MARK: clip at y = cutY, keeping y >= cutY. New vertices are shared per original edge so the cut is watertight.
var edgeVertex: [Int64: Int] = [:]
func cutVertex(_ i: Int, _ j: Int) -> Int {
    let key = Int64(min(i, j)) << 32 | Int64(max(i, j))
    if let v = edgeVertex[key] { return v }
    let t = (cutY - P[i].y) / (P[j].y - P[i].y)
    P.append(P[i] + (P[j] - P[i]) * t); P[P.count - 1].y = cutY
    N.append(simd_normalize(N[i] + (N[j] - N[i]) * t))
    T.append(T[i] + (T[j] - T[i]) * t)
    edgeVertex[key] = P.count - 1
    return P.count - 1
}
var clipped: [[Int]] = []
for t in tris {
    let above = t.map { P[$0].y >= cutY }
    switch above.filter({ $0 }).count {
    case 3: clipped.append(t)
    case 0: break
    case 1:
        let k = above.firstIndex(of: true)!
        let a0 = t[k], b = t[(k + 1) % 3], c = t[(k + 2) % 3]
        clipped.append([a0, cutVertex(a0, b), cutVertex(a0, c)])
    default:
        let k = above.firstIndex(of: false)!
        let lo = t[k], b = t[(k + 1) % 3], c = t[(k + 2) % 3]
        let lb = cutVertex(lo, b), lc = cutVertex(lo, c)
        clipped.append([lb, b, c]); clipped.append([lb, c, lc])
    }
}

// The scan duplicates vertices along texture seams, so topology works on vertices welded by position.
var weldOf: [SIMD3<Int32>: Int] = [:]
var W: [Int] = []          // vertex -> weld id
var members: [[Int]] = []  // weld id -> vertices
for p in P {
    let key = SIMD3<Int32>(Int32((p.x * 1e6).rounded()), Int32((p.y * 1e6).rounded()), Int32((p.z * 1e6).rounded()))
    if let w = weldOf[key] { W.append(w); members[w].append(W.count - 1) }
    else { weldOf[key] = members.count; W.append(members.count); members.append([W.count - 1]) }
}

// MARK: keep the largest connected piece (drops stray floor bits that survived above the cut)
var parent = Array(0..<members.count)
func find(_ x: Int) -> Int { var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
for t in clipped { parent[find(W[t[1]])] = find(W[t[0]]); parent[find(W[t[2]])] = find(W[t[0]]) }
var size: [Int: Int] = [:]
for t in clipped { size[find(W[t[0]]), default: 0] += 1 }
let main = size.max { $0.value < $1.value }!.key
clipped = clipped.filter { find(W[$0[0]]) == main }
print("after cut: tris \(clipped.count) (pieces \(size.count), sizes \(size.values.sorted().suffix(4)))")

// MARK: boundary loops on the cut plane (in weld ids)
var edgeCount: [Int64: Int] = [:]
var directed: [Int: Int] = [:]   // boundary edge a -> b as it appears in a triangle
for t in clipped { for e in 0..<3 { let i = W[t[e]], j = W[t[(e + 1) % 3]]; edgeCount[Int64(min(i, j)) << 32 | Int64(max(i, j)), default: 0] += 1 } }
for t in clipped {
    for e in 0..<3 {
        let i = W[t[e]], j = W[t[(e + 1) % 3]]
        if edgeCount[Int64(min(i, j)) << 32 | Int64(max(i, j))] == 1, abs(P[t[e]].y - cutY) < 1e-6, abs(P[t[(e + 1) % 3]].y - cutY) < 1e-6 { directed[i] = j }
    }
}
var loops: [[Int]] = []
var seen = Set<Int>()
for start in directed.keys where !seen.contains(start) {
    var loop = [start]; seen.insert(start)
    var cur = directed[start]!
    while cur != start, !seen.contains(cur), let next = directed[cur] { loop.append(cur); seen.insert(cur); cur = next }
    if cur == start { loops.append(loop) }
}
loops.sort { $0.count > $1.count }
print("cut loops:", loops.map(\.count), "open boundary edges:", directed.count)
// Loops hold weld ids; use a representative vertex for positions.
loops = loops.map { $0.map { members[$0][0] } }
let ring = loops[0]
// Triangles walk the boundary in the direction that keeps the wall's winding; the cap must go the other way.

// MARK: rounded base under the main loop
var center = SIMD3<Float>(0, cutY, 0)
for i in ring { center += SIMD3(P[i].x, 0, P[i].z) }
center.x /= Float(ring.count); center.z /= Float(ring.count)
let steps = 6
var capP: [SIMD3<Float>] = [], capIndex: [[Int]] = []
var maxR: Float = 0
for i in ring { maxR = max(maxR, simd_length(SIMD2(P[i].x - center.x, P[i].z - center.z))) }
for k in 0...steps {
    let th = Float(k) / Float(steps) * .pi / 2
    let shrink = 1 - (1 - innerFrac) * (1 - cos(th))
    var row: [Int] = []
    for i in ring {
        let p = P[i]
        capP.append(SIMD3(center.x + (p.x - center.x) * shrink, cutY - drop * sin(th), center.z + (p.z - center.z) * shrink))
        row.append(capP.count - 1)
    }
    capIndex.append(row)
}
capP.append(SIMD3(center.x, cutY - drop, center.z))
let hub = capP.count - 1
var capTris: [[Int]] = []
let n = ring.count
for k in 0..<steps {
    for i in 0..<n {
        let a0 = capIndex[k][i], b = capIndex[k][(i + 1) % n], c = capIndex[k + 1][i], d = capIndex[k + 1][(i + 1) % n]
        capTris.append([a0, c, b]); capTris.append([b, c, d])
    }
}
for i in 0..<n { capTris.append([capIndex[steps][i], hub, capIndex[steps][(i + 1) % n]]) }
// Fix winding so cap normals point outwards (down/out).
func faceNormal(_ t: [Int], _ pts: [SIMD3<Float>]) -> SIMD3<Float> { simd_cross(pts[t[1]] - pts[t[0]], pts[t[2]] - pts[t[0]]) }
if faceNormal(capTris.last!, capP).y > 0 { capTris = capTris.map { [$0[0], $0[2], $0[1]] } }
// Smooth normals for the cap.
var capN = Array(repeating: SIMD3<Float>(0, 0, 0), count: capP.count)
for t in capTris { let f = faceNormal(t, capP); for v in t { capN[v] += f } }
capN = capN.map { simd_normalize($0) }
// The top ring of the cap sits exactly on the wall's cut edge: blend its normals with the wall's for a soft seam.
for (j, i) in ring.enumerated() {
    capN[capIndex[0][j]] = simd_normalize(N[i] + capN[capIndex[0][j]])
    for m in members[W[i]] { N[m] = capN[capIndex[0][j]] }
}
// Planar projection of the underside photo: front (+z) towards the bottom of the photo.
let capT = capP.map { p in SIMD2<Float>(0.5 + (p.x - center.x) / (2 * maxR), 0.5 + (p.z - center.z) / (2 * maxR)) }
// Small extra holes (if any): plain fans.
for loop in loops.dropFirst() {
    var c = SIMD3<Float>(0, 0, 0); for i in loop { c += P[i] }; c /= Float(loop.count)
    P.append(c); N.append(SIMD3(0, -1, 0)); T.append(T[loop[0]])
    for k in 0..<loop.count { clipped.append([loop[(k + 1) % loop.count], loop[k], P.count - 1]) }
}

// MARK: compact the wall, rebase to y = 0, build geometry
var remap: [Int: Int] = [:]
var wP: [SIMD3<Float>] = [], wN: [SIMD3<Float>] = [], wT: [SIMD2<Float>] = []
var wallIdx: [UInt32] = []
for t in clipped { for v in t {
    if remap[v] == nil { remap[v] = wP.count; wP.append(P[v]); wN.append(N[v]); wT.append(T[v]) }
    wallIdx.append(UInt32(remap[v]!))
} }
let base = cutY - drop
let off = SIMD3<Float>(center.x, base, center.z)
let allP = (wP + capP).map { $0 - off }
let allN = wN + capN
// The cap uses its own texture, so its UVs live in a separate material; the same UV channel is fine.
let allT = (wT + capT).map { SIMD2($0.x, $0.y) }
let capIdx = capTris.flatMap { $0 }.map { UInt32($0 + wP.count) }

// The base texture: the underside photo in the middle, fading into the wall's own colours towards the rim
// (continuing each wall column straight down), so there is no seam where the scan ends.
func pixels(_ img: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let c = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return buf // row 0 = top
}
func cgImage(_ path: String) -> CGImage { NSImage(contentsOfFile: path)!.cgImage(forProposedRect: nil, context: nil, hints: nil)! }
let ringAngles: [(Float, Float, SIMD2<Float>)] = ring.map { i in
    let dx = P[i].x - center.x, dz = P[i].z - center.z
    // Sample the wall a little above the cut, where the scan's texture is cleaner than the very last row.
    return (atan2(dz, dx), (dx * dx + dz * dz).squareRoot(), T[i])
}.sorted { $0.0 < $1.0 }
func bellyImage() -> CGImage {
    let n = 512
    let fur = pixels(cgImage(diffusePath), 1024, 1024), photo = pixels(cgImage(bottomPhoto), n, n)
    var out = [UInt8](repeating: 255, count: n * n * 4)
    for j in 0..<n { for i in 0..<n {
        let u0 = (Float(i) + 0.5) / Float(n), v0 = (Float(j) + 0.5) / Float(n)
        let dx = (u0 - 0.5) * 2 * maxR, dz = (v0 - 0.5) * 2 * maxR
        let a = atan2(dz, dx)
        // Nearest ring vertex by angle (binary search on the sorted angles).
        var lo = 0, hi = ringAngles.count - 1
        while lo < hi { let mid = (lo + hi) / 2; if ringAngles[mid].0 < a { lo = mid + 1 } else { hi = mid } }
        let r = ringAngles[lo]
        let f = (dx * dx + dz * dz).squareRoot() / r.1
        let x = min(max((f - 0.6) / 0.3, 0), 1), w = x * x * (3 - 2 * x)
        let fu = Int(min(max(r.2.x, 0), 0.999) * 1024), fv = Int(min(max(r.2.y, 0), 0.999) * 1024)
        for ch in 0..<3 {
            let wall = Float(fur[(fv * 1024 + fu) * 4 + ch]), ph = Float(photo[(j * n + i) * 4 + ch])
            out[(j * n + i) * 4 + ch] = UInt8(ph * (1 - w) + wall * w)
        }
    } }
    let c = CGContext(data: &out, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return c.makeImage()!
}

// One texture atlas (the exporter only keeps one material): fur on the left 1024², belly photo top-right 512².
func atlas(_ left: String, _ right: CGImage?, flat: Bool) -> NSImage {
    let W = 1536, H = 1024
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    func cg(_ path: String) -> CGImage { NSImage(contentsOfFile: path)!.cgImage(forProposedRect: nil, context: nil, hints: nil)! }
    // CoreGraphics' origin is bottom-left.
    if flat { ctx.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H)) }
    else { ctx.setFillColor(CGColor(red: 0.85, green: 0.82, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H)) }
    ctx.draw(cg(left), in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    if let right { ctx.draw(right, in: CGRect(x: 1024, y: 512, width: 512, height: 512)) }
    return NSImage(cgImage: ctx.makeImage()!, size: NSSize(width: W, height: H))
}
let wallCount = wP.count
let atlasT = allT.enumerated().map { (k, t) -> SIMD2<Float> in
    if k < wallCount { return SIMD2(t.x * 1024 / 1536, t.y) }
    let u = 0.02 + 0.96 * min(max(t.x, 0), 1), v = 0.02 + 0.96 * min(max(t.y, 0), 1)
    return SIMD2((1024 + u * 512) / 1536, v * 0.5)
}
let vs = SCNGeometrySource(vertices: allP.map { SCNVector3($0.x, $0.y, $0.z) })
let ns = SCNGeometrySource(normals: allN.map { SCNVector3($0.x, $0.y, $0.z) })
let ts = SCNGeometrySource(textureCoordinates: atlasT.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
let g = SCNGeometry(sources: [vs, ns, ts], elements: [SCNGeometryElement(indices: wallIdx + capIdx, primitiveType: .triangles)])
let m = SCNMaterial()
m.name = "Cat"
m.lightingModel = .physicallyBased
m.diffuse.contents = atlas(diffusePath, bellyImage(), flat: false)
m.normal.contents = atlas(normalPath, nil, flat: true)
m.roughness.contents = 0.75
m.metalness.contents = 0.0
g.materials = [m]
let node = SCNNode(geometry: g); node.name = "Cat"
let out = SCNScene(); out.rootNode.addChildNode(node)
print("out: verts \(allP.count) tris \((wallIdx.count + capIdx.count) / 3) height \(allP.map(\.y).max()!)")
print("write:", out.write(to: outURL, options: nil, delegate: nil, progressHandler: nil))
