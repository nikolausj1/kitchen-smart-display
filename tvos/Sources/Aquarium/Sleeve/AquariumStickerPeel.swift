import Foundation
import SceneKit
import simd

/// The hype sticker coming off over a long song (round 4, Justin: "Stickers peel off over a long song and a fish
/// carries one away"). After a seeded 2.5 to 4 minutes under water (not every song) the glue lets go: one corner
/// lifts and curls, the peel creeps across, the sticker hangs by its last edge and flaps in the flow, then comes
/// free and drifts as a thin flexible sheet (flutter, slow tumble, carried by the flow field) until it settles on the
/// gravel. A fish may take it (`AquariumScene.looseSticker`, `claimedBy`, `carriedTo`): it then trails from the
/// mouth like a flag, and is gone when its carrier takes it out through the back of the tank. The next landing's
/// silt covers one lying on the bed (it is removed then).
///
/// The sheet is a small verlet grid (7 x 5) over the sticker's own rectangle; the die-cut outline and its print
/// (the sleeve's `MTLTexture`, shared) are drawn through the grid. Attached points ride the sleeve's face.
final class AquariumStickerPeel {
    enum Stage { case lifting, hanging, loose, resting, carried }
    static let nx = 7, ny = 5

    let node = SCNNode()
    weak var sleeve: AquariumSleeveDrop.Sleeve?
    private(set) var stage: Stage = .lifting
    private(set) var startTime: Float = 0
    private let id: Int
    private let sticker: AquariumSleeveSticker
    private let material: SCNMaterial
    private let halfThick: Float
    private let boardHalf: Float
    private let hangUntil: Float
    private let tank: AquariumTankSpec
    private var rng: AquariumRandom
    private var P: [SIMD3<Float>] = [], Q: [SIMD3<Float>] = []
    private var local: [SIMD2<Float>] = []        // grid points, sticker-local (cm, centred)
    private var pinned: [Bool] = []
    private var peelDepth: [Float] = []
    private var corner = SIMD2<Float>(1, 1)       // the corner that lifts first (unit signs)
    private var cons: [(Int, Int, Float, Float)] = []
    private var outline: [SIMD2<Float>] = []
    private var tris: [UInt32] = []
    private var restTime: Float = 0
    private(set) var gone = false
    private var gripIndex = 0
    var log = false

    init(sleeve s: AquariumSleeveDrop.Sleeve, sticker: AquariumSleeveSticker, half: Float, halfThick: Float, tank: AquariumTankSpec, time: Float, seed: UInt64) {
        sleeve = s
        self.sticker = sticker
        self.halfThick = halfThick
        boardHalf = half
        self.tank = tank
        id = s.id
        startTime = time
        rng = AquariumRandom(seed: seed).fork("sticker.peel")
        hangUntil = 22 + rng.range(6, 14)
        let m = sticker.material.copy() as! SCNMaterial
        m.isDoubleSided = true
        material = m
        node.name = "sleeve.sticker.loose"
        node.castsShadow = true
        // the corner farthest from the sleeve's centre lifts first (the edge of the board flexes most)
        let c = sticker.center
        corner = SIMD2(c.x >= 0 ? 1 : -1, c.y >= 0 ? 1 : -1)
        if rng.unit() < 0.35 { corner.y = -corner.y }
        let hx = sticker.size.x / 2, hy = sticker.size.y / 2
        for j in 0..<AquariumStickerPeel.ny {
            for i in 0..<AquariumStickerPeel.nx {
                local.append(SIMD2(-hx + 2 * hx * Float(i) / Float(AquariumStickerPeel.nx - 1), -hy + 2 * hy * Float(j) / Float(AquariumStickerPeel.ny - 1)))
            }
        }
        pinned = [Bool](repeating: true, count: local.count)
        peelDepth = [Float](repeating: 0, count: local.count)
        P = local.map { attached($0) }; Q = P
        func idx(_ i: Int, _ j: Int) -> Int { j * AquariumStickerPeel.nx + i }
        for j in 0..<AquariumStickerPeel.ny { for i in 0..<AquariumStickerPeel.nx {
            if i + 1 < AquariumStickerPeel.nx { cons.append((idx(i, j), idx(i + 1, j), simd_length(local[idx(i, j)] - local[idx(i + 1, j)]), 1)) }
            if j + 1 < AquariumStickerPeel.ny { cons.append((idx(i, j), idx(i, j + 1), simd_length(local[idx(i, j)] - local[idx(i, j + 1)]), 1)) }
            if i + 1 < AquariumStickerPeel.nx && j + 1 < AquariumStickerPeel.ny {
                cons.append((idx(i, j), idx(i + 1, j + 1), simd_length(local[idx(i, j)] - local[idx(i + 1, j + 1)]), 0.6))
                cons.append((idx(i + 1, j), idx(i, j + 1), simd_length(local[idx(i + 1, j)] - local[idx(i, j + 1)]), 0.6))
            }
            // a vinyl sticker is stiffer than cloth: bending springs (skip one)
            if i + 2 < AquariumStickerPeel.nx { cons.append((idx(i, j), idx(i + 2, j), simd_length(local[idx(i, j)] - local[idx(i + 2, j)]), 0.25)) }
            if j + 2 < AquariumStickerPeel.ny { cons.append((idx(i, j), idx(i, j + 2), simd_length(local[idx(i, j)] - local[idx(i, j + 2)]), 0.25)) }
        } }
        // the die-cut outline in rings, drawn through the grid
        outline = sticker.outline()
        let rings = 6, n = outline.count
        for i in 0..<n { tris += [0, UInt32(1 + i), UInt32(1 + (i + 1) % n)] }
        for k in 1..<rings {
            let a = UInt32(1 + (k - 1) * n), b = UInt32(1 + k * n)
            for i in 0..<n {
                let i1 = UInt32((i + 1) % n), i0 = UInt32(i)
                tris += [a + i0, b + i0, b + i1, a + i0, b + i1, a + i1]
            }
        }
        // grip: the grid point at the edge opposite the first corner (the last to let go, the one a fish bites)
        gripIndex = idx(corner.x > 0 ? 0 : AquariumStickerPeel.nx - 1, corner.y > 0 ? 0 : AquariumStickerPeel.ny - 1)
        sticker.node.isHidden = true
    }

    /// Where a sticker-local point sits on the sleeve's face (glued).
    private func attached(_ l: SIMD2<Float>) -> SIMD3<Float> {
        guard let b = sleeve?.body else { return P.isEmpty ? .zero : P[0] }
        let ca = cos(sticker.angle), sa = sin(sticker.angle)
        let f = sticker.center + SIMD2(ca * l.x - sa * l.y, sa * l.x + ca * l.y)
        return b.world(SIMD3(f.x, f.y, halfThick + 0.06))
    }

    /// Let go now (the net took the album mid-peel, or the hanging edge gave).
    func release() {
        if stage == .lifting || stage == .hanging { stage = .loose; for i in pinned.indices { pinned[i] = false } }
    }

    /// One step (fixed 1/60 s). `flow` the water, `sand` the bed; `held` the carrier's mouth when a fish holds it.
    func step(dt: Float, time: Float, flow: (SIMD3<Float>) -> SIMD3<Float>, sand: (Float, Float) -> Float, held: SIMD3<Float>?) {
        guard !gone else { return }
        let age = time - startTime
        let L = simd_length(sticker.size)
        // the peel front: a line moving in from the first corner
        if stage == .lifting || stage == .hanging {
            let front: Float
            if age < 8 { front = L * 0.22 * aqSmoothstep(0, 8, age) }
            else if age < 22 { front = L * (0.22 + 0.58 * aqSmoothstep(8, 22, age)) }
            else { front = L * 0.8; stage = .hanging }
            let c = SIMD2(corner.x * sticker.size.x / 2, corner.y * sticker.size.y / 2)
            let d = simd_normalize(-c)
            for i in local.indices {
                let depth = front - simd_dot(local[i] - c, d)
                pinned[i] = depth < 0
                peelDepth[i] = max(0, depth) / L
            }
            if stage == .hanging && age > hangUntil { release() }
            if log && stage == .hanging && age < 22.02 { print(String(format: "  sticker: hanging by an edge t=%.2f", time)) }
        }
        if let h = held {
            if stage != .carried { stage = .carried; for i in pinned.indices { pinned[i] = false } }
            P[gripIndex] = h; Q[gripIndex] = h
        } else if stage == .carried {
            stage = .loose
        }
        if stage == .resting { return }
        // the free points: nearly neutral in water (vinyl a little heavier), dragged by the water, curling away from
        // the board while it peels (the glue side shrinks), fluttering in the flow
        let n = sleeve?.body.normal ?? SIMD3(0, 0, 1)
        var moving: Float = 0
        for i in P.indices {
            if pinned[i] { let a = attached(local[i]); Q[i] = a; P[i] = a; continue }
            if stage == .carried && i == gripIndex { continue }
            let p = P[i]
            var v = (p - Q[i]) / dt
            let w = flow(p) + SIMD3(sin(time * 3.1 + Float(i)) , sin(time * 2.3 + Float(i) * 1.7), cos(time * 2.7 + Float(i))) * (stage == .loose ? 2.2 : 1.2)
            v += (w - v) * min(1, dt * 2.5)
            v.y -= 9 * dt
            // the peeled part curls away from the board, more the farther it is behind the peel front (the glue
            // side shrinks as it soaks): a curl, not a flat flap
            if stage == .lifting || stage == .hanging { v += n * (8 + 70 * peelDepth[i]) * dt }
            Q[i] = p
            P[i] = p + v * dt
            moving = max(moving, simd_length(v))
        }
        for _ in 0..<3 {
            for (a, b, rest, k) in cons {
                let d = P[b] - P[a]; let len = simd_length(d)
                guard len > 1e-5 else { continue }
                let wa: Float = (pinned[a] || (stage == .carried && a == gripIndex)) ? 0 : 1
                let wb: Float = (pinned[b] || (stage == .carried && b == gripIndex)) ? 0 : 1
                guard wa + wb > 0 else { continue }
                let corr = d * ((len - rest) / len) * k
                P[a] += corr * (wa / (wa + wb)); P[b] -= corr * (wb / (wa + wb))
            }
            // the bed and the glass; the board (it cannot go through the sleeve it came off)
            for i in P.indices where !pinned[i] {
                let s = sand(P[i].x, P[i].z) + 0.08
                if P[i].y < s { P[i].y = s; Q[i].y = P[i].y; Q[i].x += (P[i].x - Q[i].x) * 0.5; Q[i].z += (P[i].z - Q[i].z) * 0.5 }
                P[i].z = min(P[i].z, -0.5); P[i].z = max(P[i].z, -tank.depth + 0.5)
                P[i].x = max(-tank.width / 2 + 0.5, min(tank.width / 2 - 0.5, P[i].x))
                if let b = sleeve?.body, sleeve?.state == .resting {
                    let l = b.q.inverse.act(P[i] - b.x)
                    if abs(l.x) < boardHalf && abs(l.y) < boardHalf && l.z < halfThick + 0.05 && l.z > -halfThick - 1 { P[i] = b.world(SIMD3(l.x, l.y, halfThick + 0.05)) }
                }
            }
        }
        // settled on the bed: it stops (and costs nothing) until a fish takes it
        if stage == .loose {
            let low = P.allSatisfy { $0.y < sand($0.x, $0.z) + 1.2 }
            if low && moving < 1.2 { restTime += dt } else { restTime = 0 }
            if restTime > 1.5 { stage = .resting; if log { print(String(format: "  sticker: settled on the bed t=%.2f at (%.1f, %.1f)", time, centre.x, centre.z)) } }
        }
    }

    var loose: Bool { stage == .loose || stage == .resting || stage == .carried }
    var centre: SIMD3<Float> { P.reduce(.zero, +) / Float(P.count) }

    /// The published state (keeping what the fish wrote).
    func publish(_ prev: AquariumLooseSticker?) -> AquariumLooseSticker {
        let nx = AquariumStickerPeel.nx, ny = AquariumStickerPeel.ny
        let ex = P[(ny / 2) * nx + nx - 1] - P[(ny / 2) * nx]
        let ey = P[(ny - 1) * nx + nx / 2] - P[nx / 2]
        let x = simd_length(ex) > 1e-4 ? simd_normalize(ex) : SIMD3<Float>(1, 0, 0)
        var z = simd_cross(x, ey); z = simd_length(z) > 1e-4 ? simd_normalize(z) : SIMD3(0, 1, 0)
        let y = simd_cross(z, x)
        return AquariumLooseSticker(id: id, position: centre, orientation: simd_quatf(simd_float3x3(columns: (x, y, z))), size: sticker.size,
                                    resting: stage == .resting, grip: P[gripIndex], claimedBy: prev?.claimedBy, carriedTo: prev?.carriedTo)
    }

    func remove() {
        gone = true
        node.removeFromParentNode()
        node.geometry = nil
        material.diffuse.contents = nil
    }

    /// The sheet drawn through the grid: the outline's rings, smooth normals.
    func updateGeometry() {
        guard !gone else { return }
        let nx = AquariumStickerPeel.nx, ny = AquariumStickerPeel.ny
        let hx = sticker.size.x / 2, hy = sticker.size.y / 2
        func at(_ l: SIMD2<Float>) -> SIMD3<Float> {
            let fx = max(0, min(Float(nx - 1) - 1e-3, (l.x + hx) / (2 * hx) * Float(nx - 1)))
            let fy = max(0, min(Float(ny - 1) - 1e-3, (l.y + hy) / (2 * hy) * Float(ny - 1)))
            let i = Int(fx), j = Int(fy), u = fx - Float(i), v = fy - Float(j)
            let a = P[j * nx + i], b = P[j * nx + i + 1], c = P[(j + 1) * nx + i], d = P[(j + 1) * nx + i + 1]
            return (a * (1 - u) + b * u) * (1 - v) + (c * (1 - u) + d * u) * v
        }
        var pos: [SIMD3<Float>] = [at(.zero)], uv: [SIMD2<Float>] = [SIMD2(0.5, 0.5)]
        let rings = 6
        for k in 1...rings {
            let t = Float(k) / Float(rings)
            for q in outline { let lq = q * t; pos.append(at(lq)); uv.append(SIMD2(lq.x / sticker.size.x + 0.5, 0.5 - lq.y / sticker.size.y)) }
        }
        var acc = [SIMD3<Float>](repeating: .zero, count: pos.count)
        var t = 0
        while t < tris.count {
            let a = Int(tris[t]), b = Int(tris[t + 1]), c = Int(tris[t + 2])
            let f = simd_cross(pos[b] - pos[a], pos[c] - pos[a]); acc[a] += f; acc[b] += f; acc[c] += f; t += 3
        }
        let nrm = acc.map { simd_length($0) > 1e-6 ? simd_normalize($0) : SIMD3<Float>(0, 0, 1) }
        let g = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv)], elements: [AQGeometry.element(tris)])
        g.materials = [material]
        node.geometry = g
    }
}
