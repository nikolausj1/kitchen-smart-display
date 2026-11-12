import Foundation
import simd

// Round 3: a coarse free-water grid and a breadth-first path for a big fish whose straight way to its goal is shut by
// wood, rock or a sleeve. The local steering (FishObstacleField.steer) slides along a surface but cannot see round a
// concave piece of scape: at 1.8x the puffer perched for a minute at a time on top of a stone with its goal below and
// in front of it, or under layout D's arch. Cells (5 cm) are free where the hardscape is at least `clearance` away
// (baked once from the scape's field); sleeves are tested when a path is planned. Deterministic (no randomness).

final class FishPathGrid {
    let origin: SIMD3<Float>
    let cell: Float
    let nx: Int, ny: Int, nz: Int
    private var free: [Bool]
    private let hardscape: ((SIMD3<Float>) -> Float)?

    init(scene: AquariumScene, clearance: Float, cell: Float = 5) {
        let t = scene.tank
        self.cell = cell
        origin = SIMD3(-t.width / 2, 0, -t.depth)
        nx = Int((t.width / cell).rounded(.up)); ny = Int((t.waterline / cell).rounded(.up)); nz = Int((t.depth / cell).rounded(.up))
        let hs = scene.hardscape
        hardscape = hs.map { h in { h.distance(to: $0) } }
        free = [Bool](repeating: false, count: nx * ny * nz)
        for k in 0..<nz { for j in 0..<ny { for i in 0..<nx {
            let c = origin + (SIMD3(Float(i), Float(j), Float(k)) + 0.5) * cell
            var ok = c.y > scene.sandHeight(x: c.x, z: c.z) + clearance * 0.8 && c.y < t.waterline - clearance * 0.5
            ok = ok && abs(c.x) < t.width / 2 - clearance * 0.8 && c.z < -clearance * 0.6 && c.z > -t.depth + clearance * 0.8
            if ok, let h = hs { ok = h.distance(to: c) >= clearance }
            free[(k * ny + j) * nx + i] = ok
        } } }
    }

    private func cellOf(_ p: SIMD3<Float>) -> SIMD3<Int32> {
        let q = (p - origin) / cell
        return SIMD3(Int32(max(0, min(Float(nx - 1), q.x.rounded(.down)))), Int32(max(0, min(Float(ny - 1), q.y.rounded(.down)))),
                     Int32(max(0, min(Float(nz - 1), q.z.rounded(.down)))))
    }

    private func center(_ c: SIMD3<Int32>) -> SIMD3<Float> { origin + (SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z)) + 0.5) * cell }
    private func idx(_ c: SIMD3<Int32>) -> Int { (Int(c.z) * ny + Int(c.y)) * nx + Int(c.x) }

    /// The nearest free cell to p (a ring search), or nil.
    private func nearestFree(_ p: SIMD3<Float>, blocked: [Bool]) -> SIMD3<Int32>? {
        let c0 = cellOf(p)
        if free[idx(c0)] && !blocked[idx(c0)] { return c0 }
        for r: Int32 in 1...4 {
            var best: SIMD3<Int32>?, bd = Float.infinity
            for dz in -r...r { for dy in -r...r { for dx in -r...r where max(abs(dx), abs(dy), abs(dz)) == r {
                let c = c0 &+ SIMD3(dx, dy, dz)
                guard c.x >= 0, c.y >= 0, c.z >= 0, Int(c.x) < nx, Int(c.y) < ny, Int(c.z) < nz else { continue }
                guard free[idx(c)] && !blocked[idx(c)] else { continue }
                let d = simd_length(center(c) - p)
                if d < bd { bd = d; best = c }
            } } }
            if let b = best { return b }
        }
        return nil
    }

    /// Cell centres from a to b through free water, sleeves (`obstacles`, kept `clearance` away) included, or nil.
    func path(from a: SIMD3<Float>, to b: SIMD3<Float>, obstacles: [AquariumMovingObstacle], clearance: Float) -> [SIMD3<Float>]? {
        var blocked = [Bool](repeating: false, count: free.count)
        for o in obstacles {
            let r = max(o.half.x, o.half.y, o.half.z) + clearance
            let lo = cellOf(o.center - SIMD3(repeating: r)), hi = cellOf(o.center + SIMD3(repeating: r))
            for k in lo.z...hi.z { for j in lo.y...hi.y { for i in lo.x...hi.x {
                let c = SIMD3<Int32>(i, j, k)
                if o.distance(to: center(c)) < clearance { blocked[idx(c)] = true }
            } } }
        }
        guard let s = nearestFree(a, blocked: blocked), let g = nearestFree(b, blocked: blocked) else { return nil }
        if s == g { return [b] }
        var prev = [Int32](repeating: -1, count: free.count)
        var queue = [s]; queue.reserveCapacity(1024)
        prev[idx(s)] = Int32(idx(s))
        var head = 0
        var found = false
        while head < queue.count {
            let c = queue[head]; head += 1
            if c == g { found = true; break }
            for dz: Int32 in -1...1 { for dy: Int32 in -1...1 { for dx: Int32 in -1...1 where dx != 0 || dy != 0 || dz != 0 {
                let n = c &+ SIMD3(dx, dy, dz)
                guard n.x >= 0, n.y >= 0, n.z >= 0, Int(n.x) < nx, Int(n.y) < ny, Int(n.z) < nz else { continue }
                let ni = idx(n)
                guard prev[ni] < 0, free[ni], !blocked[ni] else { continue }
                prev[ni] = Int32(idx(c))
                queue.append(n)
            } } }
        }
        guard found else { return nil }
        var out: [SIMD3<Float>] = [b]
        var ci = idx(g)
        while ci != idx(s) {
            let k = ci / (nx * ny), j = (ci / nx) % ny, i = ci % nx
            out.append(center(SIMD3(Int32(i), Int32(j), Int32(k))))
            ci = Int(prev[ci])
        }
        return out.reversed()
    }

    /// Whether the straight way from a to b keeps `clearance` from wood, rock and the sleeves.
    func clear(_ a: SIMD3<Float>, _ b: SIMD3<Float>, obstacles: [AquariumMovingObstacle], clearance: Float) -> Bool {
        let d = simd_length(b - a)
        let n = max(1, Int(d / 3))
        for k in 1...n {
            let p = a + (b - a) * (Float(k) / Float(n))
            if let h = hardscape, h(p) < clearance { return false }
            for o in obstacles where o.distance(to: p) < clearance { return false }
        }
        return true
    }
}
