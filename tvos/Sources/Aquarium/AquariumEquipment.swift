import Foundation
import SceneKit
import CoreText
import simd
import Metal

/// The kit a real planted tank has, as real objects: the canister filter's glass lily-pipe outflow at the
/// top of one end (its jet drives `AquariumFilterFlow` and churns the surface) and the glass intake below
/// it, a glass heater, an airstone with its airline and bubble column, and a stick-on LCD thermometer on
/// the outside of the front glass.
///
/// Bubbles are simulated on the CPU in fixed steps from t = 0 (deterministic; a backwards seek
/// re-simulates): they leave the airstone, rise at a speed set by their size, wobble in a spiral, grow a
/// little as the pressure drops, drift with the flow, sit at the surface as a flattened dome for a moment
/// and pop. `airPumpOn` (the play state) stops new bubbles; the column then rises away and dies out
/// naturally. Micro-bubbles from the outflow are carried by the jet and rise slowly.
public final class AquariumEquipment: AquariumComponent {
    public let node = SCNNode()
    /// Play state: the air pump runs while music plays. Switching it off lets the column die away.
    public var airPumpOn = true
    /// Air pump switch times for look development (scene time, on/off), applied in order; overrides
    /// `airPumpOn` once the time passes each entry.
    public var airPumpSchedule: [(time: Double, on: Bool)] = []

    let comp: AquariumComposition
    let tank: AquariumTankSpec
    let flow: AquariumFilterFlow
    private let sandHeight: (Float, Float) -> Float
    private let bubbleNode = SCNNode()
    public private(set) var triangleCount = 0

    init(composition: AquariumComposition, tank: AquariumTankSpec, flow: AquariumFilterFlow, random: AquariumRandom,
         sandHeight: @escaping (Float, Float) -> Float) {
        comp = composition
        self.tank = tank
        self.flow = flow
        self.sandHeight = sandHeight
        seedRng = random.fork("equipment")
        rng = seedRng
        node.name = "equipment"
    }

    // MARK: - Build

    func build(medium: AquariumMedium, device: MTLDevice?) -> SCNNode {
        let glass = AquariumEquipment.glassMaterial()
        var gm = AQMesh()
        let Hw = tank.waterline, top = Hw + 0.25   // overnight (shell): under the water up to here; above it, `buildAir`
        // lily-pipe outflow: down from the surface at the back, a bend, then the flattened lily mouth along the jet
        let o = comp.outflow, d = simd_normalize(SIMD3(comp.outflowDir.x, 0, comp.outflowDir.z))
        let back = SIMD3<Float>(o.x - d.x * 7, 0, -tank.depth + 1.6)
        let bendTop = Swift.min(o.y + 3.5, Hw - 0.4)
        let pipePts = [SIMD3<Float>(back.x, top, back.z), SIMD3(back.x, bendTop, back.z),
                       SIMD3(back.x, o.y + 0.6, back.z + 0.4) + d * 1.2, o - d * 2.2]
        gm.append(AquariumEquipment.tube(AQCurve.sample(pipePts, step: 0.6), radius: { _ in 0.8 }, sides: 20))
        gm.append(AquariumEquipment.lilyMouth(at: o - d * 2.4, dir: d, length: 3.6))
        // intake: straight down from the surface to the strainer
        let ii = comp.intake
        gm.append(AquariumEquipment.tube([SIMD3(ii.x, top, ii.z), SIMD3(ii.x, ii.y - 7, ii.z)], radius: { _ in 0.8 }, sides: 20))
        // heater: a glass tube in the back corner, slightly tilted (its top and cap stand out of the water: `buildAir`)
        let h = comp.heater
        let hTop = SIMD3<Float>(h.x, tank.waterline + 3, h.z), hBot = SIMD3<Float>(h.x + 1.5, h.y - 16, h.z + 0.6)
        let hAxis = simd_normalize(hBot - hTop)
        let hWater = hTop + hAxis * ((hTop.y - top) / Swift.max(0.05, -hAxis.y))
        gm.append(AquariumEquipment.tube([hWater, hBot], radius: { _ in 1.25 }, sides: 22, capEnd: true))
        let gg = gm.geometry()
        gg.materials = [glass]
        let gn = SCNNode(geometry: gg)
        gn.name = "equipment.glass"
        gn.renderingOrder = 5
        gn.castsShadow = false
        node.addChildNode(gn)
        triangleCount += gm.triangleCount

        // opaque parts: strainer slots, suction cups, heater element and cap, airstone, airline
        var om = AQMesh()
        // strainer: a ring of thin dark vertical slats
        for k in 0..<10 {
            let a = Float(k) / 10 * 2 * Float.pi
            let c = SIMD3<Float>(ii.x + cos(a) * 0.95, 0, ii.z + sin(a) * 0.95)
            om.append(AquariumEquipment.box(centre: SIMD3(c.x, ii.y - 1, c.z), size: SIMD3(0.18, 12, 0.18), color: SIMD3(0.10, 0.14, 0.13)))
        }
        om.append(AquariumEquipment.box(centre: SIMD3(ii.x, ii.y - 7.3, ii.z), size: SIMD3(2.0, 0.6, 2.0), color: SIMD3(0.10, 0.12, 0.12)))
        // heater: the element (a dark coil core), the black cap at the top, the cable
        let axis = simd_normalize(hBot - hTop)
        om.append(AquariumEquipment.tube([hTop + axis * 6, hBot - axis * 3], radius: { _ in 0.55 }, sides: 10, color: SIMD3(0.30, 0.22, 0.14)))
        for k in 0..<36 {
            let f = Float(k) / 36
            let c = hTop + axis * (7 + f * (simd_distance(hTop, hBot) - 11))
            om.append(AquariumEquipment.box(centre: c, size: SIMD3(1.4, 0.12, 1.4), color: SIMD3(0.55, 0.38, 0.20)))
        }
        // the cap's foot, under the water (the rest of the cap is above it: `buildAir`)
        om.append(AquariumEquipment.tube([SIMD3(hTop.x, top, hTop.z), hTop + axis * 3.5], radius: { _ in 1.5 }, sides: 20, color: SIMD3(0.04, 0.04, 0.045), capEnd: true))
        // suction cups on the back glass (heater, intake, outflow)
        for c in [hTop + axis * 10, hTop + axis * 24, SIMD3(ii.x, ii.y + 10, ii.z), SIMD3(ii.x, ii.y + 30, ii.z), SIMD3(back.x, o.y + 6, back.z)] {
            om.append(AquariumEquipment.disc(centre: SIMD3(c.x, c.y, -tank.depth + 0.15), radius: 1.3, color: SIMD3(0.55, 0.62, 0.60)))
        }
        // the bubbler: airstone and airline (round 4)
        buildBubbler(into: &om)
        om.recomputeNormals()
        let og = om.geometry()
        let opm = SCNMaterial()
        opm.lightingModel = .physicallyBased
        opm.diffuse.contents = AQColor.white
        opm.roughness.contents = NSNumber(value: 0.5)
        opm.metalness.contents = NSNumber(value: 0)
        medium.apply(to: opm)
        og.materials = [opm]
        let on = SCNNode(geometry: og)
        on.name = "equipment.parts"
        node.addChildNode(on)
        triangleCount += om.triangleCount

        // bubbles
        let bm = SCNMaterial()
        bm.lightingModel = .constant
        bm.diffuse.contents = AquariumWater.white1x1()
        bm.blendMode = .alpha   // premultiplied: highlights add, the dark rim darkens what is behind
        bm.writesToDepthBuffer = false
        bm.isDoubleSided = true
        medium.apply(to: bm, fragment: AquariumEquipment.bubblerFragment)
        if let d = device ?? MTLCreateSystemDefaultDevice() { makeSlots(device: d, material: bm) }
        bubbleNode.name = "equipment.bubbles"
        bubbleNode.renderingOrder = 12
        bubbleNode.castsShadow = false
        node.addChildNode(bubbleNode)

        // the thermometer is outside the front glass, and the hardware above the water is seen through air: returned
        // for the air root (true cm, unscaled)
        let air = SCNNode()
        air.name = "equipment.air"
        air.addChildNode(thermometerNode(at: comp.thermometer))
        buildAir(into: air, back: back, hTop: hTop, hAxis: hAxis)
        return air
    }

    // MARK: - Above the water (overnight, shell)

    /// Materials of the parts above the water (constant-lit, `AquariumTank.airLitFragment` and friends): the scene
    /// registers them with the tank so they follow the fixture's light.
    public private(set) var airLitMaterials: [SCNMaterial] = []

    private func airMaterial(base: SIMD3<Float>, metal: Float, rough: Float, direct: Float) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .lambert   // not .constant: a constant material gets no interpolated normal for the modifier (it came out flat)
        m.diffuse.contents = AQColor.aq(Double(base.x), Double(base.y), Double(base.z))
        m.shaderModifiers = [.fragment: AquariumTank.airLitFragment]
        m.setValue(NSValue(scnVector4: SCNVector4(metal, rough, direct, 0)), forKey: "aq_airMat")
        m.setValue(NSValue(scnVector4: SCNVector4(1, 0.98, 0.95, 0)), forKey: "aq_fixLight")
        airLitMaterials.append(m)
        return m
    }

    /// What of the kit stands out of the water, at its true depth (seen through air, above the surface): the filter's
    /// glass pipes rising out of the water and hooking over the back pane (the hoses join them behind the tank, out of
    /// sight), the heater's top and its black cap with the setting dial and its cable over the rim, the airline over
    /// the back corner. Glass in air is nearly invisible face on and bright at its edges, with the fixture's highlight
    /// running down the top of each bend.
    private func buildAir(into air: SCNNode, back: SIMD3<Float>, hTop: SIMD3<Float>, hAxis: SIMD3<Float>) {
        let H = tank.height, D = tank.depth, g = tank.glass, Hw = tank.waterline
        let zo = -D - g / 2                 // the middle of the back pane's thickness
        let start = Hw - 0.35               // a hair under the surface: hidden behind its underside
        func over(x: Float, z: Float, drop: Float) -> [SIMD3<Float>] {
            // up out of the water, a U over the back pane's top edge (centred on the pane), down outside it
            let rad = Swift.max(1.0, z - zo)
            let y0 = H + 0.9
            var pts = [SIMD3<Float>(x, start, z), SIMD3(x, H - 1, z), SIMD3(x, y0, z)]
            for k in 1...7 {
                let a = Float(k) / 8 * Float.pi
                pts.append(SIMD3(x, y0 + rad * sin(a), zo + rad * cos(a)))
            }
            pts += [SIMD3(x, y0, zo - rad), SIMD3(x, H - drop, zo - rad)]
            return pts
        }
        let glassM = AquariumEquipment.airGlassMaterial()
        airLitMaterials.append(glassM)
        var gm = AQMesh()
        let outX = back.x, inX = comp.intake.x
        gm.append(AquariumEquipment.tube(AQCurve.sample(over(x: outX, z: back.z, drop: 4), step: 0.4), radius: { _ in 0.8 }, sides: 22))
        gm.append(AquariumEquipment.tube(AQCurve.sample(over(x: inX, z: comp.intake.z, drop: 4), step: 0.4), radius: { _ in 0.8 }, sides: 22))
        // the heater's glass above the water, up into the cap
        let hw = hTop + hAxis * ((hTop.y - start) / Swift.max(0.05, -hAxis.y))
        gm.append(AquariumEquipment.tube([hw, hTop + SIMD3(0, 1.0, 0)], radius: { _ in 1.25 }, sides: 22))
        let gg = gm.geometry(); gg.materials = [glassM]
        let gn = SCNNode(geometry: gg); gn.name = "equipment.air.glass"; gn.renderingOrder = 26
        air.addChildNode(gn)

        // the hoses on the pipes' ends behind the back pane (only their tops clear the rim)
        var hm = AQMesh()
        for (x, z) in [(outX, back.z), (inX, comp.intake.z)] {
            let zb = zo - Swift.max(1.0, z - zo)
            hm.append(AquariumEquipment.tube([SIMD3(x, H - 1.2, zb), SIMD3(x, H - 12, zb - 0.6)], radius: { _ in 1.1 }, sides: 18))
        }
        let hose = airMaterial(base: SIMD3(0.10, 0.11, 0.11), metal: 0, rough: 0.45, direct: 0.7)
        let hg = hm.geometry(); hg.materials = [hose]
        air.addChildNode(SCNNode(geometry: hg))

        // the heater's cap: black gloss plastic, a ribbed dial on top, the cable out of the top and over the rim
        var cm = AQMesh()
        let capBot = SIMD3<Float>(hTop.x, start, hTop.z), capTop = hTop + SIMD3(0, 6, 0)
        cm.append(AquariumEquipment.tube([capBot, capTop - SIMD3(0, 0.6, 0)], radius: { t in 1.5 + 0.08 * t }, sides: 28, color: SIMD3(1, 1, 1)))
        cm.append(AquariumEquipment.tube([capTop - SIMD3(0, 0.6, 0), capTop], radius: { t in 1.58 - 0.4 * t * t }, sides: 28, color: SIMD3(1, 1, 1), capEnd: true))
        let capM = airMaterial(base: SIMD3(0.030, 0.030, 0.032), metal: 0, rough: 0.22, direct: 0.9)
        let cg = cm.geometry(); cg.materials = [capM]
        air.addChildNode(SCNNode(geometry: cg))
        var dm = AQMesh()
        for k in 0..<18 {
            let a = Float(k) / 18 * 2 * Float.pi
            dm.append(AquariumEquipment.box(centre: capTop + SIMD3(cos(a) * 0.62, 0.30, sin(a) * 0.62), size: SIMD3(0.16, 0.5, 0.16), color: SIMD3(1, 1, 1)))
        }
        dm.append(AquariumEquipment.tube([capTop, capTop + SIMD3(0, 0.55, 0)], radius: { _ in 0.6 }, sides: 20, color: SIMD3(1, 1, 1), capEnd: true))
        let dialM = airMaterial(base: SIMD3(0.07, 0.07, 0.075), metal: 0, rough: 0.35, direct: 0.9)
        let dg = dm.geometry(); dg.materials = [dialM]
        air.addChildNode(SCNNode(geometry: dg))
        let cable = [capTop + SIMD3(1.1, -0.6, -0.4), capTop + SIMD3(1.9, -0.2, -1.6), SIMD3(hTop.x + 2.4, H + 1.6, zo + 0.6),
                     SIMD3(hTop.x + 2.6, H + 1.2, zo - 1.4), SIMD3(hTop.x + 2.8, H - 6, zo - 2.2)]
        var km = AQMesh()
        km.append(AquariumEquipment.tube(AQCurve.sample(cable, step: 0.4), radius: { _ in 0.28 }, sides: 12))
        // the airline over the back corner
        let a = comp.airstone
        let corner: Float = {
            let l = -tank.width / 2 + 2.2, r = tank.width / 2 - 2.2
            let busyL = abs(comp.heater.x - l) < 12 || abs(comp.intake.x - l) < 12
            let busyR = abs(comp.heater.x - r) < 12 || abs(comp.intake.x - r) < 12
            if busyL != busyR { return busyL ? r : l }
            return abs(a.x - l) < abs(a.x - r) ? l : r
        }()
        let zb = -D + 0.7
        let line = [SIMD3<Float>(corner, start, zb), SIMD3(corner, H - 0.5, zb), SIMD3(corner, H + 0.9, zb - 0.3),
                    SIMD3(corner, H + 1.2, zo), SIMD3(corner, H + 0.6, zo - 1.3), SIMD3(corner, H - 6, zo - 1.6)]
        let cableM = airMaterial(base: SIMD3(0.018, 0.018, 0.019), metal: 0, rough: 0.5, direct: 0.7)
        let kg = km.geometry(); kg.materials = [cableM]
        air.addChildNode(SCNNode(geometry: kg))
        var lm = AQMesh()
        lm.append(AquariumEquipment.tube(AQCurve.sample(line, step: 0.4), radius: { _ in 0.32 }, sides: 12))
        let lineM = airMaterial(base: SIMD3(0.42, 0.47, 0.44), metal: 0, rough: 0.4, direct: 0.8)
        let lg = lm.geometry(); lg.materials = [lineM]
        air.addChildNode(SCNNode(geometry: lg))
    }

    /// Glass in air (overnight, shell): a thin tube nearly invisible face on, its edges bright with the reflection of
    /// the room and the lit water (Fresnel at grazing angles), a pale green where the light runs through the wall, and
    /// the fixture's highlight along the top of the bends. Premultiplied, alpha blended.
    static func airGlassMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .lambert   // not .constant: a constant material gets no interpolated normal for the modifier (it came out flat)
        m.diffuse.contents = AquariumWater.white1x1()
        m.blendMode = .add        // glass in air brightens its edges and hardly darkens what is behind (alpha came out opaque)
        m.writesToDepthBuffer = false
        m.isDoubleSided = false   // the far wall is the same thin glass: one surface of each is enough
        m.shaderModifiers = [.fragment: airGlassFragment]
        m.setValue(NSValue(scnVector4: SCNVector4(1, 0.98, 0.95, 0)), forKey: "aq_fixLight")
        return m
    }

    static let airGlassFragment = ProcessInfo.processInfo.environment["AQ_AIRDEBUG"] != nil ? "#pragma body\n_output.color = float4(0.5, 0.5, 0.0, 0.5);\n" : airGlassFragmentReal
    static let airGlassFragmentReal = """
    #pragma arguments
    float4 aq_fixLight;

    #pragma transparent
    #pragma body
    float3 gN = normalize(_surface.normal);
    float3 gV = normalize(-_surface.position);
    float gNV = abs(dot(gN, gV));
    float gO = 1.0 - gNV;
    float gF = 0.04 + 0.96 * gO * gO * gO * gO * gO;
    float3 gw = normalize((scn_frame.inverseViewTransform * float4(gN, 0.0)).xyz);
    float3 gL = aq_fixLight.rgb;
    float gLv = max(max(gL.r, gL.g), gL.b);
    float3 gTint = float3(0.62, 0.86, 0.80);
    // the walls seen edge on: the light running through the glass, pale green
    float gEdge = smoothstep(0.55, 0.95, gO);
    float3 gc = gTint * gEdge * 0.16 * (0.3 + 0.7 * gLv);
    // reflections: the lit water below on the downward faces, the room level, the fixture overhead as a highlight
    gc += (float3(0.18, 0.30, 0.30) + gL * 0.2) * gLv * max(0.0, -gw.y) * gF * 1.6;
    gc += gL * pow(max(0.0, gw.y), 14.0) * 0.9 * (0.4 + gF);
    gc += float3(0.02) * gF;
    // mostly additive: glass in air brightens its edges, it hardly darkens what is behind
    _output.color = float4(gc, 0.0);
    """


    // MARK: - The bubbler (round 4, extras)
    //
    // A real airstone's stream: many small bubbles of mixed sizes that leave the stone tiny, grow as the pressure
    // drops and speed up toward their terminal speed, the larger ones zigzag and spiral and flatten (the largest
    // into wobbling caps), now and then two merge, and at the surface they sit a moment, burst and leave a small ring
    // in an agitated patch. The water the stream drags up (the plume) is published in the flow field
    // (`AquariumFilterFlow.plume`), so the motes, the micro-bubbles, the fish's flow and the plants (baked into the
    // GPU flow) lean into it, and as `bubbleColumn` for other code (fish playing in it). A share of the smallest
    // bubbles are carried off by the filter's current, swept through the plants and round the stones, and some are
    // caught under the wood, stone overhangs and leaves, where they gather and let go.
    //
    // Play state: the pump runs while music plays (`airPumpOn`); paused, it drops to a thin trickle (`pausedLevel`).
    // Cost: CPU fixed steps at 60 Hz over at most `bubbleBudget` bubbles; drawn as camera-facing quads written into
    // one of three rotating Metal buffers (no geometry rebuilt per frame) with a draw range, one draw call.

    private enum Kind: UInt8 { case stream, fine, micro, ring, patch, mist }
    private enum State: UInt8 { case rising, trapped, surface, popping }
    private struct Bubble {
        var p: SIMD3<Float>
        var v: SIMD3<Float>
        var r0: Float            // radius at the stone (cm)
        var r: Float             // radius now
        var phase: Float
        var wobF: Float          // zigzag frequency (Hz)
        var kind: Kind
        var state: State = .rising
        var age: Float = 0
        var timer: Float = 0     // trapped / surface / popping clock
        var hold: Float = 0      // how long it stays trapped or on the surface
        var drift = SIMD2<Float>(0, 0)   // its own sideways slip (cm/s): the column widens into a cone
        var y0: Float
    }

    /// Bubbles the stream may hold at once (the scene sets it from `Quality.bubbleBudget`: fewer on the TV).
    public var bubbleBudget = 700
    /// Pump level while paused (0 stops the stream; a thin trickle by default).
    public var pausedLevel: Float = 0.07
    /// Look development: `AQ_BUBBLE_RATE` scales the stream's emission (0 ... 2).
    public var streamScale: Float = Float(ProcessInfo.processInfo.environment["AQ_BUBBLE_RATE"] ?? "") ?? 1
    /// The column as a flow feature (base on the stone, top at the surface, radius and upwelling speed now), for
    /// fish that play in it and anything else that wants to read it.
    public private(set) var bubbleColumn = AquariumFlowFeature(kind: .bubbleColumn, base: .zero, top: 0, radius: 0, speed: 0)
    weak var scene: AquariumScene?

    private var bubbles: [Bubble] = []
    private var simTime: Double = -1
    private var rng: AquariumRandom
    private let seedRng: AquariumRandom
    private var emitAcc: Float = 0, microAcc: Float = 0, mistAcc: Float = 0
    private var pumpLevel: Float = 1
    private var plumeLevel: Float = 1
    private var nextRipple: Double = 0
    private var stoneTop = SIMD3<Float>(0, 0, 0)
    private var stoneRadius: Float = 1.6

    // three rotating vertex buffers (the GPU may still read the last one) and their geometries
    private struct Slot { let buffer: MTLBuffer; let geometry: SCNGeometry; let element: SCNGeometryElement }
    private var slots: [Slot] = []
    private var slotIndex = 0
    private static let vertexStride = MemoryLayout<Float>.stride * 9   // position 3, uv 2, colour 4

    private func makeSlots(device: MTLDevice, material: SCNMaterial) {
        let cap = bubbleBudget + 64
        var idx = [UInt32](); idx.reserveCapacity(cap * 6)
        for i in 0..<cap { let b = UInt32(i * 4); idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2] }
        let idxData = idx.withUnsafeBufferPointer { Data(buffer: $0) }
        for _ in 0..<3 {
            guard let buf = device.makeBuffer(length: cap * 4 * AquariumEquipment.vertexStride, options: .storageModeShared) else { return }
            memset(buf.contents(), 0, buf.length)
            let s = AquariumEquipment.vertexStride
            let pos = SCNGeometrySource(buffer: buf, vertexFormat: .float3, semantic: .vertex, vertexCount: cap * 4, dataOffset: 0, dataStride: s)
            let uv = SCNGeometrySource(buffer: buf, vertexFormat: .float2, semantic: .texcoord, vertexCount: cap * 4, dataOffset: 12, dataStride: s)
            let col = SCNGeometrySource(buffer: buf, vertexFormat: .float4, semantic: .color, vertexCount: cap * 4, dataOffset: 20, dataStride: s)
            let el = SCNGeometryElement(data: idxData, primitiveType: .triangles, primitiveCount: cap * 2, bytesPerIndex: 4)
            el.primitiveRange = NSRange(location: 0, length: 0)
            let g = SCNGeometry(sources: [pos, uv, col], elements: [el])
            g.materials = [material]
            slots.append(Slot(buffer: buf, geometry: g, element: el))
        }
    }

    /// The airstone (a blue-grey porous stone half sunk in the gravel toward the back) and its airline: along the
    /// back at gravel level to the nearer free back corner, up the corner on suction cups, over the rim and out.
    private func buildBubbler(into om: inout AQMesh) {
        let a = comp.airstone
        let sy = sandHeight(a.x, a.y)
        stoneRadius = 1.7
        stoneTop = SIMD3(a.x, sy + 1.0, a.y)
        if ProcessInfo.processInfo.environment["AQ_BUBBLE_LOG"] != nil { print("bubbler: airstone at x \(a.x) z \(a.y), top y \(sy + 1)") }
        // a squat porous cylinder, slightly irregular, its top domed
        let blue = SIMD3<Float>(0.30, 0.37, 0.44)
        om.append(AquariumEquipment.tube([SIMD3(a.x, sy - 1.2, a.y), SIMD3(a.x, sy + 0.9, a.y)], radius: { _ in 1.7 }, sides: 28,
                                         color: blue, capEnd: true, porous: true))
        // the airline: soft silicone tube, pale grey-green, about 6 mm
        let corner: Float = {
            let l = -tank.width / 2 + 2.2, r = tank.width / 2 - 2.2
            // away from the heater and the intake
            let busyL = abs(comp.heater.x - l) < 12 || abs(comp.intake.x - l) < 12
            let busyR = abs(comp.heater.x - r) < 12 || abs(comp.intake.x - r) < 12
            if busyL != busyR { return busyL ? r : l }
            return abs(a.x - l) < abs(a.x - r) ? l : r
        }()
        let zb = -tank.depth + 0.7
        let leave = SIMD3<Float>(a.x + (corner > a.x ? 1.6 : -1.6), sy + 0.4, a.y)
        var line = [leave, SIMD3(leave.x + (corner > a.x ? 2 : -2), sy + 0.2, (a.y + zb) / 2), SIMD3(leave.x + (corner > a.x ? 5 : -5), sy - 0.1, zb)]
        // along the back, just under the gravel surface (a few humps where it shows)
        let n = 6
        for k in 1...n {
            let x = line[2].x + (corner - line[2].x) * Float(k) / Float(n)
            line.append(SIMD3(x, sandHeight(x, zb) - 0.15 + (k % 2 == 0 ? 0.35 : 0), zb))
        }
        // up the corner to the surface (overnight, shell: the rest, over the rim, is in the air root, `buildAir`)
        line += [SIMD3(corner, sandHeight(corner, zb) + 3, zb), SIMD3(corner, tank.waterline - 4, zb), SIMD3(corner, tank.waterline + 0.25, zb)]
        om.append(AquariumEquipment.tube(AQCurve.sample(line, step: 0.7), radius: { _ in 0.32 }, sides: 10, color: SIMD3(0.50, 0.56, 0.52)))
        // suction cups on the back glass up the corner
        var y = sandHeight(corner, zb) + 9
        while y < tank.waterline - 4 {
            om.append(AquariumEquipment.disc(centre: SIMD3(corner, y, -tank.depth + 0.15), radius: 0.9, color: SIMD3(0.58, 0.64, 0.62)))
            y += 16
        }
    }

    public func update(context: AquariumContext) {
        let t = context.time
        if t < simTime || simTime < 0 {
            bubbles = []; simTime = 0; rng = seedRng; emitAcc = 0; microAcc = 0; pumpLevel = 1; plumeLevel = 1; nextRipple = 0
        }
        let dt = 1.0 / 60
        while simTime + dt <= t + 1e-9 {
            simTime += dt
            step(Float(dt), time: simTime)
        }
        publishColumn()
        writeBubbleGeometry()
    }

    private func pumpOn(at time: Double) -> Bool {
        var on = airPumpOn
        for e in airPumpSchedule where time >= e.time { on = e.on }
        return on
    }

    /// Upwelling speed of the plume at full stream (cm/s, on the axis near the stone).
    static let plumeSpeed: Float = 9
    static let plumeRadius: Float = 1.6

    private func publishColumn() {
        let speed = AquariumEquipment.plumeSpeed * plumeLevel
        bubbleColumn = AquariumFlowFeature(kind: .bubbleColumn, base: stoneTop, top: tank.waterline, radius: AquariumEquipment.plumeRadius, speed: speed)
        flow.plume = SIMD4(stoneTop.x, stoneTop.z, stoneTop.y, speed)
    }

    private func spawn(kind: Kind, at p: SIMD3<Float>, r0: Float) {
        guard bubbles.count < bubbleBudget else { return }
        var b = Bubble(p: p, v: SIMD3(0, kind == .micro ? 1 : 2, 0), r0: r0, r: r0, phase: rng.range(0, 6.28),
                       wobF: rng.range(3.5, 7.5), kind: kind, y0: p.y)
        if kind != .micro { b.drift = SIMD2(rng.gauss(), rng.gauss()) * (kind == .fine ? 1.6 : 1.1) }
        bubbles.append(b)
    }

    /// Terminal rise speed in still water (cm/s) for a bubble of radius r (cm): small ones slow (nearly Stokes),
    /// about 2 mm and up near 23 to 28 cm/s.
    @inline(__always) private static func terminal(_ r: Float) -> Float {
        r < 0.04 ? 1.2 + 4200 * r * r : min(27, 7.9 + 180 * (r - 0.04))
    }

    private func step(_ dt: Float, time: Double) {
        let target: Float = pumpOn(at: time) ? 1 : pausedLevel
        pumpLevel += (target - pumpLevel) * min(1, dt * 2.2)
        plumeLevel += (pumpLevel - plumeLevel) * min(1, dt * 0.6)   // the water keeps moving a few seconds
        let budgetK = min(1, Float(bubbleBudget) / 700)
        // the stone: about 45 bubbles a second at full stream on the Mac (fewer on the TV budget), in pulses
        let burst = 0.7 + 0.45 * sin(Float(time) * 6.1) * sin(Float(time) * 2.3) + 0.15 * sin(Float(time) * 17)
        emitAcc += dt * 80 * budgetK * pumpLevel * burst * streamScale
        while emitAcc >= 1 {
            emitAcc -= 1
            let ang = rng.range(0, 6.28), off = sqrt(rng.unit()) * stoneRadius * 0.85
            let p = stoneTop + SIMD3(cos(ang) * off, 0.05, sin(ang) * off)
            if rng.unit() < 0.25 {
                spawn(kind: .fine, at: p, r0: rng.range(0.014, 0.028))
            } else {
                let u = rng.unit()
                // a real airstone at this scale throws 2 to 6 mm bubbles
                let r0 = u < 0.3 ? rng.range(0.17, 0.27) : rng.range(0.09, 0.17)
                spawn(kind: .stream, at: p, r0: r0)
            }
        }
        // the unresolved fine bubbles of a real stream read from the couch as a bright misty streak: a few large soft
        // additive puffs riding the column
        mistAcc += dt * 34 * pumpLevel * streamScale
        while mistAcc >= 1 {
            mistAcc -= 1
            let ang = rng.range(0, 6.28), off = rng.unit() * stoneRadius * 0.5
            spawn(kind: .mist, at: stoneTop + SIMD3(cos(ang) * off, 0.3, sin(ang) * off), r0: rng.range(0.35, 0.6))
        }
        // micro-bubbles entrained by the outflow
        microAcc += dt * 22 * budgetK * flow.strength
        while microAcc >= 1 {
            microAcc -= 1
            let d = simd_normalize(comp.outflowDir)
            let p = comp.outflow + d * 0.5 + SIMD3(rng.gauss() * 0.6, rng.gauss() * 0.4, rng.gauss() * 0.6)
            spawn(kind: .micro, at: p, r0: 0.015 + pow(rng.unit(), 2) * 0.03)
        }
        let top = tank.waterline
        let hs = scene?.scape
        let stems = (time.truncatingRemainder(dividingBy: 0.25) < Double(dt)) ? (scene?.stemObstacles ?? []) : cachedStems
        cachedStems = stems
        var i = 0
        var rings: [SIMD3<Float>] = []
        while i < bubbles.count {
            var b = bubbles[i]
            b.age += dt
            var remove = false
            switch b.state {
            case .popping:
                b.timer += dt
                let life: Float = b.kind == .ring ? 0.55 : (b.kind == .patch ? 1.2 : 0.07)
                if b.kind == .ring || b.kind == .patch {
                    let f = flow.flow(at: SIMD3(b.p.x, top - 0.5, b.p.z), time: time)
                    b.p.x += f.x * dt * 0.5; b.p.z += f.z * dt * 0.5
                }
                if b.timer > life { remove = true }
            case .surface:
                b.timer += dt
                let f = flow.flow(at: SIMD3(b.p.x, top - 0.5, b.p.z), time: time)
                b.p.x += f.x * dt * 0.6; b.p.z += f.z * dt * 0.6
                if b.timer > b.hold {
                    b.state = .popping; b.timer = 0
                    if b.r > 0.05 && b.kind != .micro { rings.append(SIMD3(b.p.x, top - 0.1, b.p.z)) }
                }
            case .trapped:
                b.timer += dt
                // gathering: it swells a little as smaller ones join it, then lets go
                b.r = min(0.3, b.r + dt * 0.004)
                if b.timer > b.hold { b.state = .rising; b.v = SIMD3(0, 1.5, 0) }
            case .rising:
                let grow = 1 + 0.30 * max(0, (b.p.y - b.y0) / top)
                if b.kind != .ring { b.r = max(b.r, b.r0 * grow) }
                let f = flow.flow(at: b.p, time: time)       // includes the plume
                let vt = b.kind == .mist ? 17 : AquariumEquipment.terminal(b.r)
                // velocity relaxes to the water's plus the slip; small bubbles follow the water closely
                let tau = 0.04 + 1.2 * b.r
                var goal = SIMD3<Float>(f.x + b.drift.x, f.y + vt, f.z + b.drift.y)
                if b.r > 0.06 && b.kind == .stream {
                    // zigzag in a slowly turning plane, a spiral for the bigger ones, caps rock
                    let w = b.phase + b.age * b.wobF * 6.283
                    let amp = vt * (b.r > 0.15 ? 0.16 : 0.24)
                    let plane = b.phase * 3 + b.age * 0.7
                    goal.x += cos(plane) * sin(w) * amp + (b.r > 0.1 ? cos(w) * amp * 0.4 * sin(plane) : 0)
                    goal.z += sin(plane) * sin(w) * amp
                }
                b.v += (goal - b.v) * min(1, dt / tau)
                b.p += b.v * dt
                b.p.x = max(-tank.width / 2 + 0.3, min(tank.width / 2 - 0.3, b.p.x))
                b.p.z = max(-tank.depth + 0.3, min(-0.3, b.p.z))
                // the small ones get caught under wood and stone overhangs, and on leaves, gather and let go
                if (b.kind == .fine || b.kind == .micro) && b.age > 0.4 {
                    if let hs, hs.distance(to: b.p) < b.r + 0.35 {
                        let n = hs.normal(at: b.p)
                        if n.y < -0.25 { b.state = .trapped; b.timer = 0; b.hold = rng.range(4, 22); b.v = .zero }
                        else { b.p += n * 0.2 }
                    } else if !stems.isEmpty, rng.unit() < dt * 0.9 {
                        for s in stems where b.p.y > s.base.y + s.height * 0.35 && b.p.y < s.base.y + s.height {
                            let dx = b.p.x - s.base.x, dz = b.p.z - s.base.z
                            if dx * dx + dz * dz < s.radius * s.radius {
                                b.state = .trapped; b.timer = 0; b.hold = rng.range(1.5, 9); b.v = .zero
                                break
                            }
                        }
                    }
                }
                if b.kind == .mist && b.p.y >= top - 1.5 { remove = true }
                else if b.p.y >= top - b.r * 0.6 {
                    b.p.y = top - b.r * 0.6; b.state = .surface; b.timer = 0
                    b.hold = b.kind == .micro ? rng.range(0.02, 0.1) : rng.range(0.03, 0.25) + b.r * 2.2
                }
                if b.kind == .micro && b.p.y < 1 { remove = true }
                if b.age > 60 { remove = true }
            }
            if remove { bubbles.swapAt(i, bubbles.count - 1); bubbles.removeLast(); continue }
            bubbles[i] = b
            i += 1
        }
        // bursts: a small ring each, and the agitated patch over the column
        for p in rings where bubbles.count < bubbleBudget {
            var rb = Bubble(p: p, v: .zero, r0: 0, r: 0, phase: rng.range(0, 6.28), wobF: 0, kind: .ring, y0: p.y)
            rb.state = .popping
            bubbles.append(rb)
        }
        if pumpLevel > 0.3, rng.unit() < dt * 5 * pumpLevel, bubbles.count < bubbleBudget {
            let c = SIMD3<Float>(stoneTop.x, top - 0.05, stoneTop.z)
            let f = flow.flow(at: SIMD3(c.x, top - 3, c.z), time: time)
            let lean = SIMD3<Float>(f.x, 0, f.z) * (top - stoneTop.y) / 20
            var pb = Bubble(p: c + lean + SIMD3(rng.gauss() * 1.6, 0, rng.gauss() * 1.0), v: .zero, r0: 0, r: rng.range(1.2, 2.4),
                            phase: rng.range(0, 6.28), wobF: 0, kind: .patch, y0: top)
            pb.state = .popping
            bubbles.append(pb)
        }
        mergeStream()
        // a faint ripple in the caustics now and then (shares the kernel's ring slots with splashes: at most a few)
        if let c = scene?.caustics, pumpLevel > 0.3, time >= nextRipple {
            nextRipple = time + Double(rng.range(0.6, 1.1))
            let ctr = SIMD2<Float>(stoneTop.x + rng.gauss() * 1.2, stoneTop.z + rng.gauss() * 0.8)
            c.ripples.removeAll { $0.amp == AquariumEquipment.rippleAmp && Float(time) - $0.t0 > 2.2 }
            c.ripples.append(AquariumCaustics.Ripple(center: ctr, t0: Float(time), amp: AquariumEquipment.rippleAmp, k: 3.4, speed: 16, decay: 2.0, width: 0.8))
        }
    }
    static let rippleAmp: Float = 0.0021
    private var cachedStems: [AquariumStemObstacle] = []

    /// Now and then two rising stream bubbles touch and merge (volume kept).
    private func mergeStream() {
        var idx: [Int] = []
        for (k, b) in bubbles.enumerated() where b.state == .rising && b.kind == .stream && b.r > 0.05 { idx.append(k) }
        guard idx.count > 1 else { return }
        var dead = Set<Int>()
        for ai in 0..<idx.count {
            let a = idx[ai]
            if dead.contains(a) { continue }
            for bi in (ai + 1)..<idx.count {
                let c = idx[bi]
                if dead.contains(c) { continue }
                let d = simd_length(bubbles[a].p - bubbles[c].p)
                if d < (bubbles[a].r + bubbles[c].r) * 0.85 {
                    let ra = bubbles[a].r, rc = bubbles[c].r
                    let r = pow(ra * ra * ra + rc * rc * rc, 1.0 / 3.0)
                    bubbles[a].r = r; bubbles[a].r0 = max(bubbles[a].r0, r / 1.3)
                    bubbles[a].v = (bubbles[a].v * ra * ra * ra + bubbles[c].v * rc * rc * rc) / (r * r * r)
                    dead.insert(c)
                    break
                }
            }
        }
        for k in dead.sorted(by: >) { bubbles.swapAt(k, bubbles.count - 1); bubbles.removeLast() }
    }

    /// Camera-facing quads (the camera never turns, so quads in the x-y plane face it), written straight into the
    /// next of three Metal buffers. uv: corner (0...1). colour: (fade, kind 0 bubble / 1 ring / 2 patch, flatten, 1).
    private func writeBubbleGeometry() {
        guard !slots.isEmpty else { return }
        slotIndex = (slotIndex + 1) % slots.count
        let slot = slots[slotIndex]
        let cap = bubbleBudget + 64
        let n = min(bubbles.count, cap)
        let f = slot.buffer.contents().bindMemory(to: Float.self, capacity: cap * 4 * 9)
        var o = 0
        let simT = Float(simTime)
        for k in 0..<n {
            let b = bubbles[k]
            var rx = max(b.r * 1.35, 0.16), ry = rx
            var fade: Float = 1, kind: Float = 0, flat: Float = 0
            switch b.state {
            case .popping:
                if b.kind == .ring {
                    let q = b.timer / 0.55
                    rx = 0.25 + 1.6 * q; ry = rx * 0.16; fade = (1 - q) * 0.55; kind = 1
                } else if b.kind == .patch {
                    let q = b.timer / 1.2
                    rx = b.r * (0.8 + 0.4 * q); ry = rx * 0.14; fade = sin(q * Float.pi) * 0.35; kind = 2
                } else {
                    let q = b.timer / 0.07
                    rx *= 1 + 0.6 * q; ry = rx * 0.5; fade = (1 - q) * 0.8
                }
            case .surface:
                rx *= 1.25; ry = rx * 0.55; fade = 0.85
            case .trapped:
                ry = rx * 0.85; fade = 0.9
            case .rising:
                if b.kind == .fine || b.kind == .micro { fade = 0.85; rx = max(rx, 0.12); ry = rx }
                if b.kind == .mist {
                    let grow = 1 + 0.06 * max(0, b.p.y - b.y0)
                    rx = b.r * grow; ry = rx * 2.2; kind = 3
                    fade = 0.16 * (0.6 + 0.4 * sin(b.phase * 3 + b.age * 2.1)) * min(1, b.age * 3) * (1 - aqSmoothstep(tank.waterline - 8, tank.waterline - 1.5, b.p.y))
                }
                if b.r > 0.08 && b.kind != .mist {
                    // flattening with size, wobbling; caps over about 1.5 mm
                    let wob = sin(b.phase + simT * b.wobF * 12.57) * 0.07
                    let a = max(0.62, 1 - (b.r - 0.1) * 2.2) + wob
                    ry = rx * a; rx *= 1 + (1 - a) * 0.25
                    flat = b.r > 0.15 ? 1 : 0
                }
            }
            let p = b.p
            for (cx, cy) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)] {
                f[o] = p.x + (cx * 2 - 1) * rx; f[o + 1] = p.y + (cy * 2 - 1) * ry; f[o + 2] = p.z
                f[o + 3] = cx; f[o + 4] = 1 - cy
                f[o + 5] = fade; f[o + 6] = kind; f[o + 7] = flat; f[o + 8] = 1
                o += 9
            }
        }
        slot.element.primitiveRange = NSRange(location: 0, length: n * 2)
        bubbleNode.geometry = n > 0 ? slot.geometry : nil
    }

    /// Release a burst of bubbles at `p` (true cm) into the stream's system (the treasure chest, round 4): `count`
    /// bubbles with radii in `sizes` (cm), spread over a disc of `spread` cm, with a little upward kick. They rise,
    /// zigzag, merge, drift with the flow and burst at the surface like the stream's. Within the bubble budget.
    public func releaseBurst(at p: SIMD3<Float>, count: Int, sizes: ClosedRange<Float>, spread: Float) {
        for _ in 0..<count where bubbles.count < bubbleBudget {
            let u = pow(rng.unit(), 1.8)
            let r0 = sizes.lowerBound + (sizes.upperBound - sizes.lowerBound) * u
            let q = p + SIMD3(rng.gauss() * spread * 0.5, rng.range(0, 0.6), rng.gauss() * spread * 0.35)
            bubbles.append(Bubble(p: q, v: SIMD3(rng.gauss() * 3, rng.range(6, 16), rng.gauss() * 2), r0: r0, r: r0, phase: rng.range(0, 6.28),
                                  wobF: rng.range(3, 6.5), kind: .stream, y0: q.y))
        }
    }

    /// Whether (x, z) is within `within` cm of the heater, the intake or the outflow pipe (for props that keep clear).
    public func nearPipes(x: Float, z: Float, within: Float) -> Bool {
        for p in [comp.heater, comp.intake, comp.outflow] where simd_length(SIMD2(p.x - x, p.z - z)) < within { return true }
        return false
    }

    /// Bubbles alive now (for tests and the report).
    public var bubbleCount: Int { bubbles.count }


    // MARK: - Geometry helpers

    static func tube(_ pts: [SIMD3<Float>], radius: (Float) -> Float, sides: Int, color: SIMD3<Float> = SIMD3(1, 1, 1),
                     capEnd: Bool = false, porous: Bool = false) -> AQMesh {
        var m = AQMesh()
        let fr = AQCurve.frames(pts)
        var rings = [UInt32]()
        for (i, c) in pts.enumerated() {
            let t = Float(i) / Float(max(1, pts.count - 1))
            rings.append(UInt32(m.vertexCount))
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * Float.pi
                let n = fr[i].n * cos(a) + fr[i].b * sin(a)
                var col = color
                if porous { col *= 0.8 + 0.35 * AQNoise3.value(c * 3 + n * 5, seed: 5) }
                m.add(c + n * radius(t), n, SIMD2(Float(k) / Float(sides), t), SIMD4(col, 1))
            }
        }
        for i in 0..<(pts.count - 1) {
            for k in 0..<sides { let a = rings[i] + UInt32(k), b = rings[i + 1] + UInt32(k); m.quad(a, a + 1, b, b + 1) }
        }
        if capEnd, let last = pts.last {
            let c = m.add(last + fr[pts.count - 1].t * radius(1) * 0.6, fr[pts.count - 1].t, SIMD2(0.5, 1), SIMD4(color, 1))
            let rl = rings[pts.count - 1]
            for k in 0..<sides { m.tri(rl + UInt32(k), rl + UInt32(k + 1), c) }
        }
        return m
    }

    /// The flattened, flared mouth of a lily pipe.
    static func lilyMouth(at p: SIMD3<Float>, dir: SIMD3<Float>, length: Float) -> AQMesh {
        var m = AQMesh()
        let side = simd_normalize(simd_cross(SIMD3(0, 1, 0), dir))
        let up = SIMD3<Float>(0, 1, 0)
        let sides = 24, rows = 8
        for j in 0...rows {
            let s = Float(j) / Float(rows)
            let w = 0.8 + 2.1 * pow(s, 1.6), hh = 0.8 + 0.5 * pow(s, 2)
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * Float.pi
                let n = side * cos(a) + up * sin(a)
                m.add(p + dir * (s * length) + side * (cos(a) * w) + up * (sin(a) * hh), n, SIMD2(Float(k) / Float(sides), s))
            }
        }
        for j in 0..<rows { for k in 0..<sides {
            let a = UInt32(j * (sides + 1) + k), b = a + UInt32(sides + 1)
            m.quad(a, a + 1, b, b + 1)
        } }
        return m
    }

    static func box(centre c: SIMD3<Float>, size s: SIMD3<Float>, color: SIMD3<Float>) -> AQMesh {
        var m = AQMesh()
        let h = s / 2
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)), (SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, -1)),
            (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)), (SIMD3(0, -1, 0), SIMD3(0, 0, -1), SIMD3(1, 0, 0)),
            (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)), (SIMD3(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 1, 0))]
        for (n, u, v) in faces {
            let b = UInt32(m.vertexCount)
            for (a, bb) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
                m.add(c + (n + u * a + v * bb) * h, n, SIMD2((a + 1) / 2, (bb + 1) / 2), SIMD4(color, 1))
            }
            m.quad(b, b + 1, b + 2, b + 3)
        }
        return m
    }

    static func disc(centre c: SIMD3<Float>, radius: Float, color: SIMD3<Float>) -> AQMesh {
        var m = AQMesh()
        let ctr = m.add(c + SIMD3(0, 0, 0.35), SIMD3(0, 0, 1), SIMD2(0.5, 0.5), SIMD4(color, 1))
        for k in 0...20 {
            let a = Float(k) / 20 * 2 * Float.pi
            m.add(c + SIMD3(cos(a) * radius, sin(a) * radius, 0), simd_normalize(SIMD3(cos(a), sin(a), 1.5)), SIMD2(0.5, 0.5), SIMD4(color * 0.85, 1))
        }
        for k in 0..<20 { m.tri(ctr, ctr + UInt32(k + 1), ctr + UInt32(k + 2)) }
        return m
    }

    /// Thin glass in water: nearly invisible face-on, bright and greenish at the grazing edges.
    static func glassMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AQColor.black
        m.blendMode = .alpha
        m.transparency = 0.999
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        m.shaderModifiers = [.fragment: AQShaders.glassFragment]
        return m
    }

    // MARK: - Thermometer

    /// The stick-on liquid-crystal strip on the outside of the front glass (overnight, shell), as the real ones are: a
    /// glossy black film 2 cm by 12.6 cm with rounded corners, white print (the unit, the Celsius column, ticks, a green
    /// bracket for the tropical range), and liquid-crystal numerals that are nearly invisible until their temperature
    /// comes: the cell for the water's temperature lit green, the one above it tan and the one below it blue, their
    /// neighbours fading toward dark red-brown and deep blue. Drawn once at 100 px per cm (about four texels per screen
    /// pixel at 4K) with mipmaps, so the print is crisp; a constant-lit shader adds the film's gloss. On the glass's outer
    /// face in the air root, so its parallax against the tank is right.
    func thermometerNode(at p: SIMD2<Float>) -> SCNNode {
        let wCM: Float = 2.0, hCM: Float = 12.6
        let plane = SCNPlane(width: CGFloat(wCM), height: CGFloat(hCM))
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = AquariumEquipment.thermometerImage(widthCM: wCM, heightCM: hCM, reading: 78)
        m.diffuse.mipFilter = .linear
        m.diffuse.minificationFilter = .linear
        m.diffuse.magnificationFilter = .linear
        m.diffuse.maxAnisotropy = 8
        m.shaderModifiers = [.fragment: AquariumEquipment.thermometerFragment]
        m.setValue(NSValue(scnVector4: SCNVector4(1, 0.98, 0.95, 0)), forKey: "aq_fixLight")
        airLitMaterials.append(m)
        plane.materials = [m]
        let n = SCNNode(geometry: plane)
        n.name = "equipment.thermometer"
        n.simdPosition = SIMD3(p.x, p.y, tank.glass + 0.015)
        n.renderingOrder = 30
        return n
    }

    static let thermometerFragment = """
    #pragma arguments
    float4 aq_fixLight;

    #pragma body
    float2 tUV = _surface.diffuseTexcoord;
    float4 tC = _surface.diffuse;
    if (tC.a < 0.5) discard_fragment();
    float3 tL = aq_fixLight.rgb;
    float tLv = max(max(tL.r, tL.g), tL.b);
    float3 col = tC.rgb / max(tC.a, 1e-3) * (0.50 + 0.50 * tLv);
    // the film's gloss: a soft, slanting reflection of the lit room, faint everywhere, and the cut edge catching light
    float tq = (tUV.y + tUV.x * 0.45 - 0.34) / 0.12;
    float tBand = exp(-tq * tq);
    col += float3(0.016, 0.017, 0.018) * tBand + float3(0.004, 0.0042, 0.0045);
    _output.color = float4(col, 1.0);
    """

    static func thermometerImage(widthCM: Float, heightCM: Float, reading: Int) -> CGImage? {
        let ppc: CGFloat = 100
        let W = Int(CGFloat(widthCM) * ppc), H = Int(CGFloat(heightCM) * ppc)
        var px = [UInt8](repeating: 0, count: W * H * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldSmoothFonts(true)
            func cm(_ v: CGFloat) -> CGFloat { v * ppc }
            let Hc = CGFloat(heightCM), Wc = CGFloat(widthCM)
            // y measured in cm from the top of the strip
            func rectTop(_ x: CGFloat, _ yTop: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: cm(x), y: cm(Hc - yTop - h), width: cm(w), height: cm(h))
            }
            // the film: a hair-thin lighter cut edge round a glossy black body
            let outer = CGPath(roundedRect: CGRect(x: 0, y: 0, width: W, height: H), cornerWidth: cm(0.18), cornerHeight: cm(0.18), transform: nil)
            ctx.addPath(outer)
            ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.21, blue: 0.21, alpha: 1))
            ctx.fillPath()
            let inset = cm(0.03)
            let inner = CGPath(roundedRect: CGRect(x: inset, y: inset, width: CGFloat(W) - 2 * inset, height: CGFloat(H) - 2 * inset),
                               cornerWidth: cm(0.15), cornerHeight: cm(0.15), transform: nil)
            ctx.addPath(inner)
            ctx.setFillColor(CGColor(srgbRed: 0.040, green: 0.040, blue: 0.044, alpha: 1))
            ctx.fillPath()

            func font(_ name: String, _ sizeCM: CGFloat) -> CTFont { CTFontCreateWithName(name as CFString, cm(sizeCM), nil) }
            func draw(_ s: String, _ f: CTFont, _ c: CGColor, centerX: CGFloat, baselineFromTop: CGFloat, kern: CGFloat = 0) {
                let attr = [kCTFontAttributeName: f, kCTForegroundColorAttributeName: c, kCTKernAttributeName: cm(kern) as NSNumber] as CFDictionary
                let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attr)!)
                let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                ctx.textPosition = CGPoint(x: cm(centerX) - w / 2, y: cm(Hc - baselineFromTop))
                CTLineDraw(line, ctx)
            }
            let print = CGColor(srgbRed: 0.90, green: 0.90, blue: 0.88, alpha: 1)
            let printDim = CGColor(srgbRed: 0.62, green: 0.62, blue: 0.60, alpha: 1)
            let lcFont = font("AvenirNext-Bold", 0.62)
            let printFont = font("AvenirNext-DemiBold", 0.26)
            let tinyFont = font("AvenirNext-DemiBold", 0.17)
            // header: the units
            draw("\u{00B0}F", font("AvenirNext-Bold", 0.40), print, centerX: 0.78, baselineFromTop: 0.82)
            draw("\u{00B0}C", printFont, printDim, centerX: 1.60, baselineFromTop: 0.78)
            ctx.setFillColor(CGColor(srgbRed: 0.75, green: 0.75, blue: 0.73, alpha: 1))
            ctx.fill(rectTop(0.14, 1.02, Wc - 0.28, 0.018))
            // the cells: 86 at the top to 68
            let temps = stride(from: 86, through: 68, by: -2).map { $0 }
            let top0: CGFloat = 1.10, cell: CGFloat = 1.035
            for (i, tf) in temps.enumerated() {
                let yTop = top0 + CGFloat(i) * cell
                let dlt = tf - reading
                let lc: CGColor
                switch dlt {
                case 0: lc = CGColor(srgbRed: 0.32, green: 0.96, blue: 0.52, alpha: 1)
                case 2: lc = CGColor(srgbRed: 0.66, green: 0.45, blue: 0.20, alpha: 1)
                case 4: lc = CGColor(srgbRed: 0.26, green: 0.13, blue: 0.07, alpha: 1)
                case -2: lc = CGColor(srgbRed: 0.20, green: 0.50, blue: 1.00, alpha: 1)
                case -4: lc = CGColor(srgbRed: 0.07, green: 0.16, blue: 0.42, alpha: 1)
                default: lc = CGColor(srgbRed: 0.085, green: 0.080, blue: 0.076, alpha: 1)
                }
                draw("\(tf)", lcFont, lc, centerX: 0.74, baselineFromTop: yTop + 0.74)
                let c = Int((Double(tf) - 32) * 5 / 9 + 0.5)
                draw("\(c)", printFont, printDim, centerX: 1.62, baselineFromTop: yTop + 0.66)
                // a printed tick under each cell on the right
                ctx.setFillColor(CGColor(srgbRed: 0.55, green: 0.55, blue: 0.53, alpha: 1))
                ctx.fill(rectTop(1.36, yTop + cell - 0.01, 0.50, 0.014))
            }
            // the tropical range, 74 to 82 F: a printed green bracket down the left edge
            let iTop = CGFloat(temps.firstIndex(of: 82) ?? 2), iBot = CGFloat(temps.firstIndex(of: 74) ?? 6)
            ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.62, blue: 0.34, alpha: 1))
            ctx.fill(rectTop(0.10, top0 + iTop * cell + 0.12, 0.05, (iBot - iTop + 1) * cell - 0.24))
            // the foot: a small printed word
            draw("TROPICAL", tinyFont, printDim, centerX: Wc / 2, baselineFromTop: Hc - 0.32, kern: 0.02)
        }
        return AQBitmap.image(width: W, height: H, rgba: px)
    }
}

extension AQShaders {
    static let glassFragment = """
    #pragma body
    float3 gN = normalize(_surface.normal);
    float3 gV = normalize(-_surface.position);
    float gf = pow(1.0 - abs(dot(gN, gV)), 2.5);
    float3 gc = float3(0.55, 0.74, 0.70) * (0.04 + 0.9 * gf);
    // a highlight from the light bar along the top of curved glass
    float3 gw = normalize((scn_frame.inverseViewTransform * float4(gN, 0.0)).xyz);
    gc += float3(1.0, 0.98, 0.94) * pow(max(0.0, gw.y), 12.0) * 0.45;
    _output.color = float4(gc, clamp(0.02 + 0.55 * gf, 0.0, 0.7));
    """

    /// A bubble seen in water: a dark-edged ring that is silvery where the light reflects totally, a bright
    /// highlight and a smaller one opposite, a nearly clear centre. Additive.
    static let bubbleFragment = mediumFunctions + "\n" + """

    #pragma arguments
    """ + "\n" + mediumArguments + "\n" + """

    #pragma transparent
    #pragma body
    """ + "\n" + worldPos + "\n" + """
    float2 c = _surface.diffuseTexcoord * 2.0 - 1.0;
    float d = length(c);
    float ring = smoothstep(0.62, 0.92, d) * (1.0 - smoothstep(0.92, 1.0, d));
    float hl = exp(-dot(c - float2(-0.35, 0.42), c - float2(-0.35, 0.42)) / 0.03);
    float hl2 = exp(-dot(c - float2(0.3, -0.4), c - float2(0.3, -0.4)) / 0.05) * 0.35;
    float3 col = float3(0.85, 0.95, 1.0) * (ring * 1.8 + 0.08 * (1.0 - d)) + float3(1.0) * (hl * 2.4 + hl2 * 1.5);
    col *= (1.0 - smoothstep(0.98, 1.0, d)) * _surface.diffuse.r;
    col = aq_medium(col, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 1.0);
    _output.color = float4(col, 0.0);
    """
}

/// A feature of the water's motion other code can read (round 4, extras): today the bubbler's column. `base` is the
/// stone's top (true cm), `top` the surface, `radius` the plume's core radius at the base (it widens about 1 cm per
/// 10 cm of rise) and `speed` the upwelling on the axis now (cm/s; it falls to a trickle when the music pauses).
/// Fish that play in it: swim into the column, let it lift them a little, peel off at the top.
public struct AquariumFlowFeature {
    public enum Kind { case bubbleColumn }
    public var kind: Kind
    public var base: SIMD3<Float>
    public var top: Float
    public var radius: Float
    public var speed: Float
    /// The column's core radius at height y (cm).
    public func radius(atHeight y: Float) -> Float { radius + 0.10 * max(0, y - base.y) }
}

extension AquariumEquipment {
    /// Round 4 (extras): the bubbler's sprites. colour.r: fade, .g: kind (0 bubble, 1 burst ring, 2 agitated
    /// patch), .b: 1 for a cap (bright rim on top). A bubble in water: a dark-edged ring silvery where the light
    /// reflects totally, a bright highlight and a smaller one opposite, a nearly clear centre. Additive.
    static let bubblerFragment: String = [AQShaders.mediumFunctions, "#pragma arguments", AQShaders.mediumArguments, bubblerBody].joined(separator: "\n")
    static let bubblerBody: String = [bubblerHead, AQShaders.worldPos, bubblerMain].joined(separator: "\n")
    static let bubblerHead = """
    #pragma transparent
    #pragma body
    """
    static let bubblerMain = """
    float2 c = _surface.diffuseTexcoord * 2.0 - 1.0;
    float d = length(c);
    float bFade = _surface.diffuse.r, bKind = _surface.diffuse.g, bCap = _surface.diffuse.b;
    float3 col;
    float bDark = 0.0;
    if (bKind < 0.5) {
        // a ring with a bright crescent on the lit side, a dark rim (total reflection of the dark tank), a clear centre
        float inside = 1.0 - smoothstep(0.96, 1.0, d);
        float rim = smoothstep(0.70, 0.93, d) * inside;
        float cres = smoothstep(0.55, 0.88, d) * inside * smoothstep(-0.2, 0.75, dot(normalize(c + 1e-4), normalize(float2(-0.45, 0.9))));
        float hl = exp(-dot(c - float2(-0.32, 0.40), c - float2(-0.32, 0.40)) / 0.025);
        float hl2 = exp(-dot(c - float2(0.3, -0.42), c - float2(0.3, -0.42)) / 0.04) * 0.4;
        col = float3(0.85, 0.95, 1.0) * (cres * 2.6 + rim * 0.5) + float3(1.0) * (hl * 3.2 + hl2 * 1.5);
        col += float3(0.9, 0.97, 1.0) * rim * smoothstep(0.1, 0.8, c.y) * bCap * 1.2;
        col *= inside * 1.6;
        bDark = rim * (1.0 - cres) * 0.55;
    } else if (bKind < 1.5) {
        col = float3(0.8, 0.92, 1.0) * exp(-((d - 0.86) / 0.06) * ((d - 0.86) / 0.06)) * 1.4;
    } else if (bKind > 2.5) {
        // the misty streak of unresolved fine bubbles: soft, grainy, faint
        col = float3(0.75, 0.85, 0.9) * exp(-d * d * 2.6) * 0.11;
    } else {
        float2 cell = floor(c * float2(11.0, 3.0));
        float sp = fract(sin(dot(cell, float2(12.9898, 78.233)) + floor(scn_frame.time * 9.0)) * 43758.5453);
        col = float3(0.70, 0.86, 0.92) * (1.0 - smoothstep(0.25, 1.0, d)) * (0.3 + 0.9 * sp * sp);
    }
    col *= bFade;
    col = aq_medium(col, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 1.0);
    _output.color = float4(col, bDark * bFade);
    """
}

extension AquariumEquipment {
    /// Round 4 (extras): where the bubbler goes. The layouts put the airstone at the back of the middle, right behind
    /// the album, which hid the stream. Pick, deterministically, a back spot whose column is not behind any landing
    /// spot's sleeve on screen (fewest overlaps), clear of the hardscape, the heater and the filter pipes, preferring
    /// a third of the way in from an end. `AQ_AIRSTONE=x,z` forces one.
    static func chooseAirstone(comp: AquariumComposition, scape: AquariumScape?, tank: AquariumTankSpec,
                               sandHeight: (Float, Float) -> Float) -> SIMD2<Float> {
        if let s = ProcessInfo.processInfo.environment["AQ_AIRSTONE"]?.split(separator: ",").compactMap({ Float($0) }), s.count == 2 {
            return SIMD2(s[0], s[1])
        }
        guard let hs = scape else { return comp.airstone }
        let half = hs.sleeveSide / 2 + 4
        var best = comp.airstone, bestScore = Float.greatestFiniteMagnitude
        let xs: [Float] = [-60, -54, -48, -42, -36, -28, -20, 20, 28, 36, 42, 48, 54, 60, comp.airstone.x]
        for z in [Float(-47), -42, -36] {
            for x in xs {
                var score: Float = 0
                for spot in hs.landingSpots where abs(spot.base.x - x) < half { score += 25 }
                for px in [comp.heater.x, comp.intake.x, comp.outflow.x] where abs(px - x) < 9 { score += 6 }
                let y = sandHeight(x, z)
                let d = hs.distance(to: SIMD3(x, y + 2.5, z))
                if d < 3.5 { score += 8 }
                for h in stride(from: Float(12), through: tank.waterline - 6, by: 12) where hs.distance(to: SIMD3(x, h, z)) < 2 { score += 3 }
                // the column must be seen: rays from the camera to points up the column, blocked by stone or wood
                let cam = SIMD3<Float>(0, tank.height / 2, 350 / tank.apparentDepthScale)
                var hidden: Float = 0, probes: Float = 0
                for h in [y + 1.5, y + 8, y + 18, y + 30, y + 44, tank.waterline - 6] {
                    probes += 1
                    let q = SIMD3<Float>(x, h, z)
                    let dv = cam - q
                    var t: Float = 0.01
                    while true {
                        let pt = q + dv * t
                        if pt.z > -0.5 { break }
                        if hs.exactDistance(to: pt) < 0.3 { hidden += 1; break }
                        t += 1.5 / simd_length(dv)
                    }
                }
                score += hidden / probes * 40
                score += abs(abs(x) - 44) * 0.05
                // tall plants at the stone or between it and the couch hide the stream
                for pz in comp.plants where [AQPlantKind.vallisneria, .rotala, .ludwigia, .sword].contains(pz.kind) {
                    let r = pz.rect
                    if x > r.x - 2 && x < r.y + 2 { score += (z > r.z - 2 && z < r.w + 2) ? 7 : (r.z > z ? 3 : 0) }
                }
                if score < bestScore { bestScore = score; best = SIMD2(x, z) }
            }
        }
        return best
    }
}
