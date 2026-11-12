import Foundation
import simd

// The physics of a 12 inch LP sleeve falling through water: a thin rigid plate, simulated (no canned path).
//
// Model (quasi-steady falling-plate dynamics after Andersen, Pesavento and Wang, J. Fluid Mech. 2005,
// extended to a square plate in 3D, with Kirchhoff's equations for the added mass):
//
//   - Weight minus buoyancy. The jacket is flooded once the shrink wrap's slit lets water in, so what
//     sinks is the card plus the record inside: `excessMass` grams more than the water it displaces.
//   - Added mass. A plate moving broadside drags a lot of water with it: about 0.48 rho L^3 normal to the
//     plate (a disc of equal area), about 35 times the sleeve's own mass, nearly nothing edgewise; and an
//     added moment of inertia about its in-plane axes. Integrated as momentum in the body frame
//     (dP/dt = P x W + F, dH/dt = H x W + P x V + T), so the Munk moment (P x V), which turns a plate
//     broadside to its motion, comes out of the equations, and so does the slam when it enters the water
//     (momentum shared with the water it suddenly has to move).
//   - Drag, anisotropic: C_D = C_edge + (C_broad - C_edge) sin^2(alpha), alpha the angle of attack.
//   - Lift from the bound circulation, C_L = k sin(2 alpha), perpendicular to the motion.
//   - Centre of pressure ahead of the centre (a quarter of the side at small alpha, the centre at 90
//     degrees): the pitch-up that ends each glide and swings the plate back the other way.
//   - Rotational drag (quadratic, from the plate's own spin) and a little linear damping.
//   - The tank's flow field: forces use the velocity relative to the water.
//
// Contacts: sphere-swept sample points over the plate's mid-plane (radius = half the thickness) against
// the glass, the sand height field (soft: it yields, and the yield is reported so the bed can be dented),
// the hardscape's distance field and the other sleeves' rounded boxes. Penalty springs with damping
// (almost no bounce), regularised Coulomb friction, and sleep once the plate has come to rest (static
// friction holds it until something knocks it).
//
// Fixed sub-step, no randomness inside: the same start state gives the same fall, every time.

/// Tunables for one sleeve. Units: cm, g, s (CGS), angles in radians unless noted.
public struct AquariumSleevePhysics {
    /// A real 12 inch LP jacket: 31.4 cm square.
    public static let lpSide: Float = 31.4
    /// Size of the sleeve relative to a real LP jacket (one knob: the mesh, the sticker, the contacts and
    /// the mass all follow). 1.3 (about 41 cm) reads better in a 144 cm tank on a 65 inch screen.
    public var scale: Float = AquariumSleevePhysics.defaultScale
    public var side: Float { AquariumSleevePhysics.lpSide * scale }
    /// The default size (Justin 2026-11-11, after the round 2 review: the bigger one, 1.5; it was 1.3). `AquariumOptions.sleeveScale`
    /// starts here; the scene resolves its landing spots and plant clear zones for that size, and
    /// `AquariumSleeveDrop` builds its sleeves at it (one source of truth).
    public static let defaultScale: Float = 1.5
    /// A jacket with the record in it, about 5 to 6 mm at the 1.5 scale (round 3c: 4 mm read as a sheet of paper
    /// when it turned edge-on).
    public var thickness: Float = 0.55
    /// Grams heavier than the water the jacket displaces once flooded: a 180 g LP (density 1.38: 50 g
    /// excess), soaked board and inner sleeve.
    public var excessMass: Float = 105
    public var waterDensity: Float = 1.0
    public var gravity: Float = 981
    /// Drag coefficient edge-on and broadside. Edge-on skin friction alone would be about 0.03; at the
    /// angles a fluttering plate actually flies, leading-edge separation and the induced drag of a square
    /// (aspect ratio 1) plate dominate, and the fitted falling-plate value (Andersen et al.: 0.4) is closer.
    /// 0.2 gives swoops that end and reverse instead of a paper-plane glide.
    public var dragEdge: Float = 0.26
    public var dragBroad: Float = 1.6
    /// Lift: C_L = liftSlope * sin(2 alpha): about 1.8 per radian at small angles, the slope of an aspect
    /// ratio 1 plate (Andersen et al. use 1.2 for a 2D plate).
    public var liftSlope: Float = 0.9
    /// Rotational lift: circulation bound by the plate's own pitching, C_R / 2 of Andersen et al. (pi / 2),
    /// scaled. It lifts the plate at the end of each swoop and swings it back.
    public var rotLift: Float = 0.15
    /// Centre of pressure ahead of the centre at small angle of attack, as a fraction of the side.
    public var cpOffset: Float = 0.3
    /// Quadratic rotational drag coefficient, and a linear term (g cm^2 / s) for numerical calm.
    public var rotDrag: Float = 0.03
    public var rotLinear: Float = 3.0e3
    /// Scale on the theoretical added mass and added inertia.
    public var addedMassScale: Float = 1.0
    /// Fixed integration step (s).
    public var substep: Float = 1.0 / 600
    // contacts
    public var contactStiffness: Float = 3.0e5
    public var sandStiffness: Float = 1.6e5
    public var contactDamping: Float = 5.0e3
    /// Penetration (cm) the sand takes elastically before it yields and dents.
    public var sandYield: Float = 0.05
    public var frictionSand: Float = 0.7
    public var frictionRock: Float = 0.6
    public var frictionSleeve: Float = 0.5    // wet board on shrink wrap (0.35 let a stacked sleeve skid down to 45 degrees)
    public var frictionGlass: Float = 0.25
    public init() {}
    public init(scale: Float) { self.scale = scale }

    /// Override tunables from "name=value,name=value" (look development: AQ_SLEEVE_PHYS).
    public mutating func apply(overrides: String) {
        for kv in overrides.split(separator: ",") {
            let p = kv.split(separator: "=")
            guard p.count == 2, let v = Float(p[1]) else { continue }
            switch p[0] {
            case "excessMass": excessMass = v
            case "scale": scale = v
            case "dragEdge": dragEdge = v
            case "dragBroad": dragBroad = v
            case "liftSlope": liftSlope = v
            case "rotLift": rotLift = v
            case "cpOffset": cpOffset = v
            case "rotDrag": rotDrag = v
            case "rotLinear": rotLinear = v
            case "addedMassScale": addedMassScale = v
            case "substep": substep = v
            default: print("AQ_SLEEVE_PHYS: unknown \(p[0])")
            }
        }
    }

    var half: Float { side / 2 }
    var volume: Float { side * side * thickness }
    /// Excess mass scales with the area, so a larger sleeve falls like the real one (same load per cm^2).
    var mass: Float { waterDensity * volume + excessMass * scale * scale }
    /// Steering force gains were tuned on a real-size sleeve (scale 1); a larger one is heavier and drags
    /// more water, so the hand that guides it grows in proportion.
    var forceGain: Float {
        var ref = self; ref.scale = 1
        return (mass + 0.3 * addedNormal) / (ref.mass + 0.3 * ref.addedNormal)
    }
    /// Added mass normal to the plate (disc of equal area: 8/3 rho a^3).
    var addedNormal: Float { let a = side / Float.pi.squareRoot(); return addedMassScale * 8 / 3 * waterDensity * a * a * a }
    /// Added inertia about an in-plane axis (disc: 16/45 rho a^5).
    var addedInertia: Float { let a = side / Float.pi.squareRoot(); return addedMassScale * 16 / 45 * waterDensity * pow(a, 5) }
}

/// The plate's local frame: x along the cover's width (right), y up the cover (the art's top), z out of the
/// front cover. The centre of the plate is the origin.
final class AquariumSleeveBody {
    var x: SIMD3<Float>
    var v: SIMD3<Float>
    var q: simd_quatf
    var w: SIMD3<Float>
    var asleep = false
    /// Seconds spent slow and in contact (sleep once it passes a threshold).
    var restTime: Float = 0
    /// Previous step's immersed fraction (for the momentum hand-over on entry).
    var immersion: Float = 0
    /// Sum of contact normal force this step (dyn), and where the deepest one was.
    var contactForce: Float = 0
    var touching = false
    var touchedSand = false
    var touchedSupport = false
    /// Sand contacts this step moving into the bed: point and speed (cm/s). The owner clears it.
    var sandHits: [(SIMD3<Float>, Float)] = []
    /// Gentle bend of the plate (cm out of plane at local x, y): the same function the mesh uses.
    var warp: (Float, Float) -> Float = { _, _ in 0 } { didSet { sampleCache = nil } }
    /// The contact samples in the body frame with the warp applied (the warp is fixed per sleeve: computed
    /// once, not 161 closure calls per 600 Hz step).
    var sampleCache: [SIMD3<Float>]?

    init(x: SIMD3<Float>, v: SIMD3<Float>, q: simd_quatf, w: SIMD3<Float>) {
        self.x = x; self.v = v; self.q = q; self.w = w
    }

    var rotation: simd_float3x3 { simd_float3x3(q) }
    var normal: SIMD3<Float> { q.act(SIMD3(0, 0, 1)) }
    var up: SIMD3<Float> { q.act(SIMD3(0, 1, 0)) }
    var right: SIMD3<Float> { q.act(SIMD3(1, 0, 0)) }

    func world(_ local: SIMD3<Float>) -> SIMD3<Float> { x + q.act(local) }
    func local(_ world: SIMD3<Float>) -> SIMD3<Float> { q.inverse.act(world - x) }
    func velocity(at p: SIMD3<Float>) -> SIMD3<Float> { v + simd_cross(w, p - x) }

    /// Signed distance from a point to this plate's rounded slab (cm). Positive outside.
    func distance(to p: SIMD3<Float>, half: Float, halfThick: Float) -> Float {
        let l = local(p)
        let core = SIMD3<Float>(half - halfThick, half - halfThick, 0)
        let qd = SIMD3<Float>(abs(l.x), abs(l.y), abs(l.z - warp(l.x, l.y))) - core
        let outside = simd_length(simd_max(qd, .zero))
        let inside = min(max(qd.x, max(qd.y, qd.z)), 0)
        return outside + inside - halfThick
    }
}

/// What a body collides with, sampled per contact point.
struct AquariumSleeveWorld {
    var tank: AquariumTankSpec
    /// Bed height (true cm) at (x, z), including dents.
    var sand: (Float, Float) -> Float
    /// Hardscape signed distance.
    var hardscape: (SIMD3<Float>) -> Float
    /// Flow (cm/s) at a point.
    var flow: (SIMD3<Float>) -> SIMD3<Float>
    /// Sand yielded under a contact: (x, z, extra depth cm). The owner dents the bed.
    var dig: (Float, Float, Float) -> Void
    /// The glass panes collide (off for open-water predictions).
    var walls = true
}

/// Forces and torques (world frame) a controller adds to a body: steering toward a resting pose.
typealias AquariumSleeveSteer = (AquariumSleeveBody, Float) -> (force: SIMD3<Float>, torque: SIMD3<Float>)

/// Integrates any number of sleeves together (they collide with each other).
final class AquariumSleeveSolver {
    let p: AquariumSleevePhysics
    private(set) var samples: [SIMD2<Float>] = []
    private var perimeterStart = 0

    init(physics: AquariumSleevePhysics) {
        p = physics
        // mid-plane grid, 9 x 9, and the perimeter every ~1.5 cm (the edges are what hits first)
        let a = p.half - p.thickness / 2
        let n = 9
        for j in 0..<n { for i in 0..<n {
            samples.append(SIMD2(-a + 2 * a * Float(i) / Float(n - 1), -a + 2 * a * Float(j) / Float(n - 1)))
        } }
        perimeterStart = samples.count
        let m = 20
        for k in 0..<m {
            let t = -a + 2 * a * (Float(k) + 0.5) / Float(m)
            samples.append(SIMD2(t, -a)); samples.append(SIMD2(t, a))
            samples.append(SIMD2(-a, t)); samples.append(SIMD2(a, t))
        }
    }

    /// Advance all bodies by one fixed sub-step.
    private var stepCount = 0
    private var digTurn = true

    func step(_ bodies: [AquariumSleeveBody], world: AquariumSleeveWorld, time: Float, steer: [AquariumSleeveSteer?]) {
        let dt = p.substep
        stepCount += 1
        digTurn = stepCount % 4 == 0
        var extF = [SIMD3<Float>](repeating: .zero, count: bodies.count)
        var extT = [SIMD3<Float>](repeating: .zero, count: bodies.count)
        for b in bodies { b.contactForce = 0; b.touching = false; b.touchedSand = false; b.touchedSupport = false }

        // contacts (world frame)
        for (i, b) in bodies.enumerated() {
            let wakeCheck = !b.asleep
            if !wakeCheck { continue }
            let (f, t) = contacts(b, index: i, bodies: bodies, world: world, extF: &extF, extT: &extT)
            extF[i] += f; extT[i] += t
        }
        for (i, b) in bodies.enumerated() where !b.asleep {
            if i < steer.count, let s = steer[i] {
                let (f, t) = s(b, time)
                extF[i] += f; extT[i] += t
            }
            integrate(b, force: extF[i], torque: extT[i], world: world, dt: dt)
        }
    }

    /// Immersed fraction of the plate (sampled on a coarse grid).
    func immersion(_ b: AquariumSleeveBody, waterline: Float) -> Float {
        var wet: Float = 0
        let a = p.half
        for j in 0..<5 { for i in 0..<5 {
            let l = SIMD3<Float>(-a + a * Float(i) / 2, -a + a * Float(j) / 2, 0)
            let y = b.world(l).y
            wet += aqSmoothstep(0.6, -0.6, y - waterline)
        } }
        return wet / 25
    }

    private func integrate(_ b: AquariumSleeveBody, force Fw: SIMD3<Float>, torque Tw: SIMD3<Float>, world: AquariumSleeveWorld, dt: Float) {
        let rho = p.waterDensity
        let m = p.mass
        let f = immersion(b, waterline: world.tank.waterline)
        let R = b.rotation, Rt = R.transpose
        let u = f > 0 ? world.flow(b.x) : SIMD3<Float>.zero
        let Vb = Rt * (b.v - u)
        let Wb = Rt * b.w

        // mass and inertia, body frame (diagonal); the momentum carried over from the last step's mass
        let ma = p.addedNormal, Ja = p.addedInertia
        let I = m * p.side * p.side / 12
        // added mass grows with the square of the wetted part (Wagner-like water entry), not linearly
        let fo = b.immersion * b.immersion, f2 = f * f
        let Mold = SIMD3<Float>(m, m, m + fo * ma)
        let Jold = SIMD3<Float>(I + fo * Ja, I + fo * Ja, 2 * I)
        let M = SIMD3<Float>(m, m, m + f2 * ma)
        let J = SIMD3<Float>(I + f2 * Ja, I + f2 * Ja, 2 * I)
        var P = Mold * Vb
        var H = Jold * Wb

        // hydrodynamic loads
        var F = SIMD3<Float>.zero
        var T = SIMD3<Float>.zero
        let S = p.side * p.side
        let speed = simd_length(Vb)
        if f > 0, speed > 1e-4 {
            let vh = Vb / speed
            let sinA = vh.z
            let cosA = (1 - sinA * sinA).squareRoot()
            let cd = p.dragEdge + (p.dragBroad - p.dragEdge) * sinA * sinA
            let drag = -0.5 * rho * S * cd * speed * Vb
            var lift = SIMD3<Float>.zero
            let nperp = SIMD3<Float>(0, 0, 1) - sinA * vh
            let ln = simd_length(nperp)
            if ln > 1e-4 {
                lift = -0.5 * rho * S * p.liftSlope * 2 * sinA * cosA * speed * speed * (nperp / ln)
            }
            // rotational lift (Kutta-Joukowski with the circulation of the pitching motion, span = side)
            let Wip = SIMD3<Float>(Wb.x, Wb.y, 0)
            let rot = p.rotLift * Float.pi / 2 * rho * p.side * p.side * p.side * simd_cross(Wip, Vb)
            let aero = (drag + lift) * f
            // the rotational part acts at the centre (no centre-of-pressure moment): only its normal component
            F += aero + SIMD3(0, 0, rot.z) * f
            // centre of pressure, ahead of the centre toward the leading edge
            let vt = SIMD2<Float>(Vb.x, Vb.y)
            let lt = simd_length(vt)
            if lt > 1e-4 {
                let alpha = asin(min(1, abs(sinA)))
                let d = p.side * p.cpOffset * max(0, 1 - 2 * alpha / Float.pi)
                let r = SIMD3<Float>(vt.x / lt, vt.y / lt, 0) * d
                T += simd_cross(r, SIMD3(0, 0, aero.z))
            }
        }
        if f > 0 {
            // rotational drag: the plate's own spin about its in-plane axes (strip integral: L^5 / 32)
            let k = 0.5 * rho * p.dragBroad * p.rotDrag * pow(p.side, 5) / 32
            T += -f * SIMD3<Float>(k * abs(Wb.x) * Wb.x, k * abs(Wb.y) * Wb.y, 0.08 * k * abs(Wb.z) * Wb.z)
            T += -f * p.rotLinear * Wb
        }
        // weight minus buoyancy
        let net = (m - f * rho * p.volume) * p.gravity
        F += Rt * SIMD3(0, -net, 0)
        F += Rt * Fw
        T += Rt * Tw

        // Kirchhoff, body frame
        let Vrel = P / M
        P += (simd_cross(P, Wb) + F) * dt
        H += (simd_cross(H, Wb) + simd_cross(P, Vrel) + T) * dt
        let Vn = P / M
        let Wn = H / J
        b.immersion = f

        let wWorld = R * Wn
        // orientation: exact rotation by w dt
        let ang = simd_length(wWorld) * dt
        if ang > 1e-7 {
            b.q = simd_normalize(simd_quatf(angle: ang, axis: wWorld / simd_length(wWorld)) * b.q)
        }
        let Rn = b.rotation
        b.w = wWorld
        b.v = Rn * Vn + u
        b.x += b.v * dt

        // sleep: slow, in contact, for a while
        // braced on the bed and against a support, static friction holds a slow plate where it is
        let braced = b.touchedSand && b.touchedSupport
        let vLim: Float = braced ? 0.8 : 0.35, wLim: Float = braced ? 0.07 : 0.025
        if b.touching && simd_length(b.v) < vLim && simd_length(b.w) < wLim {
            b.restTime += dt
            if b.restTime > (braced ? 0.5 : 0.8) { b.asleep = true; b.v = .zero; b.w = .zero }
        } else {
            b.restTime = 0
        }
    }

    /// Contact forces on body `i` (and the reaction on any other dynamic sleeve it touches).
    private func contacts(_ b: AquariumSleeveBody, index i: Int, bodies: [AquariumSleeveBody], world: AquariumSleeveWorld,
                          extF: inout [SIMD3<Float>], extT: inout [SIMD3<Float>]) -> (SIMD3<Float>, SIMD3<Float>) {
        let hh = p.thickness / 2
        let tank = world.tank
        var Fsum = SIMD3<Float>.zero, Tsum = SIMD3<Float>.zero
        // broad phase: is anything within reach of the plate at all?
        let reach = p.half * 1.45 + 1
        let nearSand = b.x.y - reach < world.sand(b.x.x, b.x.z) + 1
        let nearWall = world.walls && (abs(b.x.x) + reach > tank.width / 2 || b.x.z + reach > 0 || b.x.z - reach < -tank.depth)
        let nearHard = world.hardscape(b.x) < reach
        var others: [Int] = []
        for (j, o) in bodies.enumerated() where j != i {
            if simd_length(o.x - b.x) < p.side * 1.5 { others.append(j) }
        }
        if !nearSand && !nearWall && !nearHard && others.isEmpty { return (.zero, .zero) }

        let k = p.contactStiffness, c = p.contactDamping
        let R = b.rotation
        if b.sampleCache == nil { b.sampleCache = samples.map { SIMD3<Float>($0.x, $0.y, b.warp($0.x, $0.y)) } }
        for l in b.sampleCache! {
            let r = R * l
            let pt = b.x + r
            let vp = b.v + simd_cross(b.w, r)

            func apply(depth: Float, normal n: SIMD3<Float>, stiffness: Float, mu: Float, otherV: SIMD3<Float> = .zero) -> SIMD3<Float> {
                let vrel = vp - otherV
                let vn = simd_dot(vrel, n)
                var fn = stiffness * depth - c * vn
                fn = max(0, fn)
                let vt = vrel - vn * n
                let vtl = simd_length(vt)
                let ft = vtl > 1e-6 ? -mu * fn * vt / max(vtl, 0.12) : .zero
                let f = fn * n + ft
                Fsum += f
                Tsum += simd_cross(r, f)
                b.contactForce += fn
                b.touching = true
                return f
            }

            if nearSand {
                let h = world.sand(pt.x, pt.z)
                let depth = hh - (pt.y - h)
                if depth > 0 {
                    let e: Float = 0.4
                    let gx = (world.sand(pt.x + e, pt.z) - world.sand(pt.x - e, pt.z)) / (2 * e)
                    let gz = (world.sand(pt.x, pt.z + e) - world.sand(pt.x, pt.z - e)) / (2 * e)
                    let n = simd_normalize(SIMD3<Float>(-gx, 1, -gz))
                    let vn = simd_dot(vp, n)
                    _ = apply(depth: depth, normal: n, stiffness: p.sandStiffness, mu: p.frictionSand)
                    b.touchedSand = true
                    if vn < -0.5 { b.sandHits.append((pt, -vn)) }
                    if depth > p.sandYield && digTurn {
                        // the sand yields: the dent takes the excess (slowly, as grains flow aside); every fourth
                        // sub-step, four steps' worth (cost)
                        world.dig(pt.x, pt.z, (depth - p.sandYield) * min(1, 4 * 30 * p.substep))
                    }
                }
            }
            if nearWall {
                let W = tank.width / 2
                if pt.x + hh > W { _ = apply(depth: pt.x + hh - W, normal: SIMD3(-1, 0, 0), stiffness: k, mu: p.frictionGlass) }
                if pt.x - hh < -W { _ = apply(depth: -W - (pt.x - hh), normal: SIMD3(1, 0, 0), stiffness: k, mu: p.frictionGlass) }
                if pt.z + hh > -0.05 { _ = apply(depth: pt.z + hh + 0.05, normal: SIMD3(0, 0, -1), stiffness: k, mu: p.frictionGlass) }
                if pt.z - hh < -tank.depth { _ = apply(depth: -tank.depth - (pt.z - hh), normal: SIMD3(0, 0, 1), stiffness: k, mu: p.frictionGlass) }
            }
            if nearHard {
                let d = world.hardscape(pt)
                if d < hh {
                    let e: Float = 0.15
                    let g = SIMD3<Float>(world.hardscape(pt + SIMD3(e, 0, 0)) - world.hardscape(pt - SIMD3(e, 0, 0)),
                                         world.hardscape(pt + SIMD3(0, e, 0)) - world.hardscape(pt - SIMD3(0, e, 0)),
                                         world.hardscape(pt + SIMD3(0, 0, e)) - world.hardscape(pt - SIMD3(0, 0, e)))
                    let gl = simd_length(g)
                    if gl > 1e-6 {
                        _ = apply(depth: hh - d, normal: g / gl, stiffness: k, mu: p.frictionRock)
                        b.touchedSupport = true
                    }
                }
            }
            for j in others {
                let o = bodies[j]
                let d = o.distance(to: pt, half: p.half, halfThick: hh)
                if d < hh {
                    let e: Float = 0.08
                    let g = SIMD3<Float>(o.distance(to: pt + SIMD3(e, 0, 0), half: p.half, halfThick: hh) - o.distance(to: pt - SIMD3(e, 0, 0), half: p.half, halfThick: hh),
                                         o.distance(to: pt + SIMD3(0, e, 0), half: p.half, halfThick: hh) - o.distance(to: pt - SIMD3(0, e, 0), half: p.half, halfThick: hh),
                                         o.distance(to: pt + SIMD3(0, 0, e), half: p.half, halfThick: hh) - o.distance(to: pt - SIMD3(0, 0, e), half: p.half, halfThick: hh))
                    let gl = simd_length(g)
                    if gl > 1e-6 {
                        let ov = o.asleep ? SIMD3<Float>.zero : o.velocity(at: pt)
                        let f = apply(depth: hh - d, normal: g / gl, stiffness: k, mu: p.frictionSleeve, otherV: ov)
                        b.touchedSupport = true
                        if !o.asleep {
                            extF[j] -= f
                            extT[j] -= simd_cross(pt - o.x, f)
                        } else if wakeOnImpact(f, b) {
                            o.asleep = false; o.restTime = 0
                        }
                    }
                }
            }
        }
        return (Fsum, Tsum)
    }

    /// Bodies that may be knocked: set by the controller. A sleeping sleeve wakes when the force on it
    /// passes `wakeForce` (a gentle lean against it does not).
    var knockable: Set<ObjectIdentifier> = []
    var wakeForce: Float = 6.0e3
    private func wakeOnImpact(_ f: SIMD3<Float>, _ hitter: AquariumSleeveBody) -> Bool {
        knockable.contains(ObjectIdentifier(hitter)) && simd_length(f) > wakeForce
    }
}

// MARK: - Resting poses

enum AquariumSleevePose {
    /// Orientation for a plate leaning back at `lean` (radians from the horizontal), cover facing `yaw`
    /// (radians about +y, 0 = the front glass), art upright.
    static func leaning(lean: Float, yaw: Float) -> simd_quatf {
        let tilt = simd_quatf(angle: -(Float.pi / 2 - lean), axis: SIMD3(1, 0, 0))
        let turn = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
        return turn * tilt
    }

    /// Flat on its back, cover up, art's top toward the back glass rotated by `yaw`.
    static func flat(yaw: Float) -> simd_quatf { leaning(lean: 0, yaw: yaw) }

    /// Solve the centre of a plate leaning at `lean` whose bottom edge stands on the bed near `base` and
    /// whose back face just touches `support`. Moves the base along the facing (within +-reach) until the
    /// gap closes. Returns nil if nothing within reach supports it.
    static func solveLean(base: SIMD3<Float>, lean: Float, yaw: Float, reach: Float, physics p: AquariumSleevePhysics,
                          sand: (Float, Float) -> Float, support: (SIMD3<Float>) -> Float,
                          exact: ((SIMD3<Float>) -> Float)? = nil) -> (center: SIMD3<Float>, q: simd_quatf, base: SIMD3<Float>)? {
        let q = leaning(lean: lean, yaw: yaw)
        let up = q.act(SIMD3(0, 1, 0))
        let facing = SIMD3<Float>(sin(yaw), 0, cos(yaw))
        let hh = p.thickness / 2
        func center(_ s: Float) -> (SIMD3<Float>, SIMD3<Float>) {
            var b = base + facing * s
            b.y = sand(b.x, b.z) + hh
            return (b + up * (p.half - hh), b)
        }
        func gap(_ s: Float, _ support: (SIMD3<Float>) -> Float) -> Float {
            let (c, _) = center(s)
            var g = Float.infinity
            // dense enough (about 2 cm) that a bump of rock cannot slip between the samples and through the board
            let nx = 16, ny = 20
            for j in 1...ny { for i in 0...nx {
                let lx = -p.half + 1 + (p.side - 2) * Float(i) / Float(nx)
                let ly = -p.half + (p.side - 1) * Float(j) / Float(ny)
                let pt = c + q.act(SIMD3(lx, ly, -hh))
                g = min(g, support(pt))
            } }
            return g
        }
        var lo = -reach, hi = reach
        if gap(hi, support) <= 0.02 { return nil }
        if gap(lo, support) > 0.02 { return nil }
        for _ in 0..<32 {
            let mid = (lo + hi) / 2
            if gap(mid, support) > 0.03 { hi = mid } else { lo = mid }
        }
        // the support field may be a smoothed (baked) one: check against the exact surface and step the foot
        // forward until the board clears it (a few mm at most)
        if let ex = exact {
            for _ in 0..<4 {
                let g = gap(hi, ex)
                if g >= 0.05 { break }
                hi += (0.08 - g) / max(0.3, sin(lean))
            }
            if hi > reach + 3 { return nil }
        }
        let (c, b) = center(hi)
        return (c, q, b)
    }
}
