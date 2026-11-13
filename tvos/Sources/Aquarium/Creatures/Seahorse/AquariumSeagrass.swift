import Foundation
import SceneKit
import simd

// Round 4 (critters): small clumps of turtle grass (Thalassia) on the sand of the marine tanks, the seahorses'
// holdfasts. The reef layout has nothing thin for a prehensile tail, so the seahorses bring their own. Each blade
// is a flat ribbon on a chain of bones (one skinned mesh, one draw call for all the clumps), bending with the flow,
// a slow personal wobble and the pull of a seahorse holding on (`load`). `point(blade:at:)` is where a tail wraps.

final class AquariumSeagrass {
    let node = SCNNode()
    struct Blade {
        var base: SIMD3<Float>
        var length: Float
        var yaw: Float
        var phase: Float
        var lean: SIMD2<Float>
        var bones: [Int] = []
        var joints: [SIMD3<Float>] = []
        var load = SIMD3<Float>.zero
        var push = SIMD3<Float>.zero
    }
    var blades: [Blade] = []
    let segs = 7
    var boneNodes: [SCNNode] = []
    var bind: [simd_float3x3] = []
    var pivots: [SIMD3<Float>] = []
    private(set) var triangleCount = 0
    let width: Float
    weak var world: CritterWorld?

    /// Clumps at the given spots (true cm, on the sand), `count` blades each.
    init(world: CritterWorld, spots: [SIMD3<Float>], count: Int, random: AquariumRandom, scale k: Float, medium: AquariumMedium? = nil) {
        var rng = random
        self.world = world
        width = 1.25 * k   // (plants worker, round 4c: turtle grass blades are about 1 to 1.5 cm wide)
        node.name = "seagrass"
        var m = CreatureMesh()
        for c in spots {
            for _ in 0..<count {
                let r = sqrt(rng.unit()) * 4.5 * k, a = rng.range(0, 2 * .pi)
                var b = SIMD3<Float>(c.x + cos(a) * r, 0, c.z + sin(a) * r)
                b.y = world.sand(b.x, b.z) - 0.6
                let len = rng.range(20, 36) * k
                var bl = Blade(base: b, length: len, yaw: rng.range(0, .pi), phase: rng.range(0, 6.3),
                               lean: SIMD2(rng.range(-0.12, 0.12), rng.range(-0.12, 0.12)))
                // a ribbon: rings of 2 points (flat), bound to one bone per segment, blended at the joints
                let side = SIMD3<Float>(cos(bl.yaw), 0, -sin(bl.yaw))
                let flat = simd_cross(side, SIMD3<Float>(0, 1, 0))
                var bones = [Int]()
                for s in 0..<segs {
                    let p = b + SIMD3(0, len * Float(s) / Float(segs), 0)
                    bones.append(m.bone("blade\(blades.count).\(s)", p))
                    bind.append(creatureFrame(SIMD3(0, 1, 0), flat)); pivots.append(p)
                }
                bl.bones = bones
                let rings = segs * 3
                let v0 = UInt32(m.pos.count)
                let tone = rng.range(0.85, 1.15)
                let twist = rng.range(-1.2, 1.2)   // (plants worker: a slow twist along the blade, as the tapes)
                for i in 0...rings {
                    let f = Float(i) / Float(rings)
                    let y = len * f
                    let w = width * (f < 0.92 ? 1 : max(0.15, (1 - f) / 0.08)) * (0.85 + 0.15 * sin(f * 9 + bl.phase))
                    let segf = f * Float(segs)
                    let s0 = min(segs - 1, Int(segf)), s1 = min(segs - 1, s0 + 1)
                    let fr = segf - Float(s0)
                    let w1: Float = fr > 0.7 && s0 != s1 ? (fr - 0.7) / 0.6 : 0
                    // green, paler and browner toward the tip (old leaf), a little epiphyte fuzz
                    let brown = max(0, f - 0.75) * 2.5
                    // (plants worker, round 4c: the Vallisneria tape palette, olive, darker at the sand, browning tip)
                    var g = SIMD4<Float>(0.13 * tone, 0.21 * tone, 0.07, 1) * (0.5 + 0.5 * min(1, f * 3.5))
                    g *= 1 + 0.09 * sin(f * 11 + bl.phase * 3)
                    g += SIMD4(0.12, 0.05, -0.01, 0) * brown
                    g.w = 1
                    let ta = twist * f
                    let sd = side * cos(ta) + flat * sin(ta), fl = flat * cos(ta) - side * sin(ta)
                    for e: Float in [-1, 1] {
                        m.pos.append(b + SIMD3(0, y, 0) + sd * (w * 0.5 * e))
                        m.nrm.append(fl)
                        m.uv.append(SIMD2(e * 0.5 + 0.5, f * len / 6))
                        m.col.append(g)
                        m.bi.append(SIMD2(UInt16(bones[s0]), UInt16(bones[s1]))); m.bw.append(SIMD2(1 - w1, w1))
                    }
                }
                for i in 0..<UInt32(rings) {
                    let a0 = v0 + i * 2, a1 = a0 + 1, c0 = a0 + 2, c1 = a0 + 3
                    m.idx += [a0, c0, a1, a1, c0, c1]
                }
                blades.append(bl)
            }
        }
        triangleCount = m.triangleCount
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = AquariumSeagrass.veins()
        mat.diffuse.wrapS = .repeat; mat.diffuse.wrapT = .repeat
        mat.roughness.contents = NSNumber(value: 0.45)
        mat.metalness.contents = NSNumber(value: 0)
        mat.isDoubleSided = true
        if let md = medium {
            // (plants worker, round 4c) the plant bed's fragment: thin-leaf transmission when backlit, the plant
            // grade (darker, bluer shaded side) and the water medium, which the blades lacked (they read black)
            md.apply(to: mat, fragment: AQPlantShaders.fragment)
            mat.setValue(NSValue(scnVector3: SCNVector3(0.45, 0.32, 0.08)), forKey: "aq_trans")
            mat.setValue(NSValue(scnVector3: SCNVector3(0.88, 0.55, 1.0)), forKey: "aq_grade")
            mat.roughness.contents = NSNumber(value: 0.7)
        }
        let built = m.build(material: mat, name: "seagrass")
        node.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        boneNodes = built.bones
        for i in blades.indices { blades[i].joints = (0...segs).map { blades[i].base + SIMD3(0, blades[i].length * Float($0) / Float(segs), 0) } }
    }

    /// Fine parallel veins along the blade, a lighter midrib, a few epiphyte specks (multiplies the vertex colour).
    static func veins() -> CGImage? {
        let w = 32, h = 128
        var px = [UInt8](repeating: 255, count: w * h * 4)
        var seed: UInt32 = 7
        func rnd() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(seed >> 8) / Float(1 << 24) }
        for y in 0..<h { for x in 0..<w {
            let u = Float(x) / Float(w - 1)
            var v: Float = 0.9 + 0.1 * cos(u * 2 * .pi * 7)
            v += 0.35 * max(0, 1 - abs(u - 0.5) * 18)          // midrib
            v *= 0.75 + 0.25 * min(1, min(u, 1 - u) * 8)       // darker edges
            if rnd() < 0.006 { v *= 1.8 }
            let o = (y * w + x) * 4
            let c = UInt8(max(0, min(255, v * 200)))
            px[o] = c; px[o + 1] = c; px[o + 2] = c; px[o + 3] = 255
        } }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }

    /// Where along blade `i` (0 base ... 1 tip) and the blade's direction there, as posed this frame.
    func point(blade i: Int, at f: Float) -> (p: SIMD3<Float>, t: SIMD3<Float>) {
        let j = blades[i].joints
        let x = min(Float(segs) - 1e-3, max(0, f * Float(segs)))
        let s = Int(x), fr = x - Float(s)
        let a = j[s], b = j[s + 1]
        return (a + (b - a) * fr, simd_normalize(b - a))
    }

    func update(time: Double, h: Float, flow: AquariumFlowField?) {
        let t = Float(time)
        for i in blades.indices {
            var b = blades[i]
            let mid = b.base + SIMD3(0, b.length * 0.6, 0)
            let fl = flow?.flow(at: mid, time: time) ?? .zero
            // tip offset: flow drag, the personal wobble (slow, two rhythms), the held load, decaying pushes
            let wob = SIMD3<Float>(sin(t * 0.55 + b.phase) + 0.4 * sin(t * 1.3 + b.phase * 2), 0,
                                   0.6 * cos(t * 0.47 + b.phase * 1.7)) * (0.08 * b.length)
            var tip = SIMD3<Float>(fl.x, 0, fl.z) * (0.9 * b.length / 25) + wob + SIMD3(b.lean.x, 0, b.lean.y) * b.length + b.load + b.push
            let lim = b.length * 0.7
            if simd_length(tip) > lim { tip *= lim / simd_length(tip) }
            b.push *= exp(-h / 0.6)
            // joints: a cantilever bend (offset grows with the square of the height), length kept per segment
            var p = b.base
            var joints = [p]
            let segL = b.length / Float(segs)
            for s in 1...segs {
                let f = Float(s) / Float(segs)
                let want = b.base + SIMD3(0, b.length * f, 0) + tip * (f * f)
                let d = simd_normalize(want - p)
                p += d * segL
                // never into the glass or the rock (the blade bends round it)
                if let w = world { p = w.resolve(p, radius: 0.4, solids: [], floorOnly: false) }
                joints.append(p)
            }
            b.joints = joints
            for s in 0..<segs {
                let d = simd_normalize(joints[s + 1] - joints[s])
                let flat = simd_cross(SIMD3<Float>(cos(b.yaw), 0, -sin(b.yaw)), d)
                boneNodes[b.bones[s]].simdTransform = creatureBoneTransform(pivot: joints[s], bind: bind[b.bones[s]], now: creatureFrame(d, flat))
            }
            b.load *= exp(-h / 0.3)
            blades[i] = b
        }
    }
}
