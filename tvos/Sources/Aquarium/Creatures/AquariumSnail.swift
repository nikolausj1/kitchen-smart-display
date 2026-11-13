import Foundation
import SceneKit
import simd

// The snail that is the progress bar (round 4): a zebra nerite on the inside of one END pane of the tank. The
// camera sees that pane edge-on from the front, so the snail is seen in side profile: the striped shell standing
// off the glass, the muscular foot flat on it (its side, a pale skirt that pulses as it glides), the head and
// snout in front and two long tentacles feeling ahead and out from the glass.
//
// It climbs from just above the gravel to just under the waterline over the song: its height is the playback
// progress. The next song it comes back down the same way (it turns round on the glass first, never jumps), so
// up-songs and down-songs alternate. Paused: it stops and half withdraws. Unknown progress (radio): it wanders
// up and down slowly. A seek: it hurries, within a snail's top speed, and catches up. A sleeve landing: it
// clamps down and pulls in for a few seconds; a fish passing close: the tentacles flick back.
//
// Feeding it: `setPlayback(progress:playing:rate:at:)` whenever the app knows more (the director forwards the
// model's values on the render thread); between calls it extrapolates progress at `rate` per second while
// playing. A new song is a progress drop of more than 0.3, or `newSong()`, or a new `song` serial.
//
// `AQ_SNAIL_SIDE=left|right` picks the pane (default: left).

public final class AquariumSnail: AquariumAnimals {
    public let node = SCNNode()
    let body = SCNNode()
    let head = SCNNode()
    let mouth = SCNNode()
    let tentacles: [SCNNode]
    let shell: SCNNode
    let shellBase: (pos: SIMD3<Float>, rot: simd_quatf)
    let footMat: SCNMaterial
    let skirt: SCNNode
    weak var scene: AquariumScene?
    /// The fish, so the tentacles flick back when one passes close (set by the bottom crew).
    public weak var society: FishSociety?
    let k: Float
    let seed: UInt64
    /// Look development: what the render tool feeds (progress, playing, rate per second, song index) per time.
    public var playbackSource: ((Double) -> (progress: Float?, playing: Bool, rate: Float, song: Int))?

    // the path on the end pane
    /// -1: the left pane (x = -width / 2), +1: the right.
    public let side: Float
    let paneX: Float
    let zPath: Float
    let yMin: Float, yMax: Float
    // state
    public private(set) var position = SIMD3<Float>(0, 6, -0.1)
    var y: Float = 0
    var dir: Float = 1
    var travelStart: Float = 0
    var song = 0
    var progress: Float?
    var playing = true
    var rate: Float = 0
    var stamp: Double = 0
    var withdraw: Float = 0
    var alarm: Float = 0
    var clampUntil: Double = -1
    var lastDisturb: Double = -1
    var wavePhase: Float = 0
    var pulsePhase: Float = 0
    var speed: Float = 0
    var heading: Float = 0            // in the glass plane: 0 up, pi down, positive toward the front glass
    var simTime: Double = 0
    public var log = ProcessInfo.processInfo.environment["AQ_SNAIL_LOG"] != nil
    /// Cruising and top speeds (true cm/s): a nerite crawls about 0.2 to 0.3 cm/s and can hurry to about 1.5.
    public var cruise: Float = 0.25
    public var topSpeed: Float = 1.4
    /// Turning rate on the glass (rad/s).
    let turnRate: Float = 0.45

    public init(scene: AquariumScene, scale: Float, seed: UInt64) {
        self.scene = scene
        self.k = scale / 1.8
        self.seed = seed
        let tank = scene.tank
        let env = ProcessInfo.processInfo.environment["AQ_SNAIL_SIDE"]?.lowercased()
        side = env == "right" ? 1 : -1
        paneX = side * tank.width / 2
        // near the front corner, where the camera sees the pane's inside face edge-on and nothing stands between
        zPath = -8.5
        let foot = scene.sandHeight(x: paneX - side * 1.5, z: zPath)
        yMin = foot + 2.4 * k
        yMax = tank.waterline - 3.2 * k
        // geometry
        let built = AquariumSnail.buildBody(scene: scene, k: k)
        footMat = built.foot
        shell = built.shell
        shellBase = (built.shell.simdPosition, built.shell.simdOrientation)
        tentacles = built.tentacles
        skirt = built.skirt
        body.addChildNode(built.footNode)
        body.addChildNode(skirt)
        // the generated shell is nearly a ball; a nerite on glass stands about three quarters as high off it as it is long
        let shellHolder = SCNNode()
        shellHolder.simdScale = SIMD3(1, 1, 0.76)
        shellHolder.addChildNode(shell)
        body.addChildNode(shellHolder)
        body.addChildNode(head)
        head.addChildNode(built.headNode)
        head.addChildNode(mouth)
        mouth.addChildNode(built.mouthNode)
        for t in tentacles { head.addChildNode(t) }
        head.simdPosition = SIMD3(1.85 * k, 0, 0)
        mouth.simdPosition = SIMD3(0.35 * k, 0, 0.02)
        node.addChildNode(body)
        node.name = "snail"
        var r = scene.random.fork("snail.\(seed)")
        y = yMin + r.range(0, 1.5)
        travelStart = y; dir = 1
        heading = 0
    }

    /// The meander of the track on the glass (z as a function of height).
    func zAt(_ y: Float) -> Float { zPath + 0.9 * sin(y * 0.11 + 1.0) + 0.4 * sin(y * 0.29 + 0.3) }

    // MARK: - Feeding

    /// The song's playback: progress 0...1 (nil: unknown or radio), playing, and the rate (progress per second)
    /// to extrapolate with while playing. Call whenever the values change (or once a second); render thread.
    public func setPlayback(progress p: Float?, playing pl: Bool, rate r: Float, song serial: Int? = nil, at time: Double? = nil) {
        if let serial {
            if let last = lastSerial, serial != last { newSong() }
            lastSerial = serial
        } else {
            if let p, let old = progress, p < old - 0.3 { newSong() }
        }
        progress = p; playing = pl; rate = r; stamp = time ?? simTime
    }

    /// A new song: the snail sets off the other way from where it is (it turns round on the glass first).
    public func newSong() {
        dir = y > (yMin + yMax) / 2 ? -1 : 1
        travelStart = y
        song += 1
        if log { print(String(format: "snail t=%.1f new song: from y=%.1f heading %@", simTime, y, dir > 0 ? "up" : "down")) }
    }

    // MARK: - Update

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { simTime = context.time }
        // fixed steps (a still at t steps there from the last update; the snail is slow and cheap)
        var n = 0
        while simTime + 1.0 / 30 <= context.time + 1e-9 && n < 30 * 900 {
            step(context, at: simTime + 1.0 / 30, dt: 1.0 / 30); n += 1
        }
        if n == 0 { step(context, at: context.time, dt: 0) }
        pose()
    }

    @inline(__always) func wrapAngle(_ a: Float) -> Float { atan2(sin(a), cos(a)) }

    func step(_ context: AquariumContext, at time: Double, dt: Float) {
        simTime = time
        if let src = playbackSource {
            let v = src(time)
            if v.song != song && v.song > song { newSongIfNeeded(v.song) }
            progress = v.progress; playing = v.playing; rate = v.rate; stamp = time
        }
        // a sleeve landing (or any strong startle): clamp down for a few seconds
        for d in context.disturbances where d.time > lastDisturb && d.time <= time {
            lastDisturb = d.time
            if d.strength > 0.3 { clampUntil = max(clampUntil, d.time + 0.4 + Double(d.strength) * 4.5) }
            else if d.strength > 0.05 { alarm = 1 }
        }
        // a fish passing close to the head: the tentacles flick back (a few checks a second is plenty)
        if dt > 0, let so = society, Int(time * 30) % 6 == 0 {
            let hp = position + SIMD3(-side * 1.5 * k, 0, 0) + headingVector() * 2.4 * k
            for b in so.tetras + so.angelfish + so.puffers + so.gouramis {
                if simd_length(b.position - hp) - b.radius < 3.5 * k + 2 { alarm = 1; break }
            }
        }
        alarm = max(0, alarm - dt * 0.35)
        let clamped = time < clampUntil
        // where it should be
        let endY = dir > 0 ? yMax : yMin
        var targetY: Float
        if let p = progress {
            let pe = playing ? min(1, p + rate * Float(time - stamp)) : p
            targetY = travelStart + (endY - travelStart) * pe
        } else {
            // radio: wander, turning at the ends
            targetY = y + dir * 5
            if (dir > 0 && y > yMax - 1) || (dir < 0 && y < yMin + 1) { dir = -dir; targetY = y + dir * 5 }
        }
        let gap = targetY - y
        // the way it faces: along its track, turning round at a snail's pace (through facing the front glass)
        let moveSign: Float = progress == nil ? dir : (abs(gap) > 0.05 ? (gap >= 0 ? 1 : -1) : (heading.magnitude < .pi / 2 ? 1 : -1))
        let dzdy = (zAt(y + 0.5) - zAt(y - 0.5))
        let want = atan2(dzdy * moveSign, moveSign)
        var dh = wrapAngle(want - heading)
        if abs(abs(dh) - .pi) < 0.05 { dh = abs(dh) }   // a full about-turn: go round through the front
        if !clamped { heading = wrapAngle(heading + max(-turnRate * dt, min(turnRate * dt, dh))) }
        let aligned = max(0, cos(min(.pi / 2, abs(wrapAngle(want - heading)) * 1.6)))
        var wantSpeed: Float = 0
        if !clamped && (playing || progress == nil) {
            if progress == nil { wantSpeed = cruise * 0.6 }
            else { wantSpeed = min(topSpeed, abs(gap) * 0.5) }   // eases in on the target; hurries if far behind
            if abs(gap) < 0.02 { wantSpeed = 0 }
        }
        wantSpeed *= aligned
        let acc: Float = 0.5
        speed += max(-acc * dt, min(acc * dt, wantSpeed - speed))
        speed = max(0, speed)
        // the glide pulses with the waves of the foot (about 0.7 Hz at a cruise), the mean speed unchanged
        pulsePhase += dt * (0.25 + speed * 1.8) * 2 * .pi * (1 - withdraw)
        let pulse = 1 + 0.5 * sin(pulsePhase)
        let stepLen = min(abs(gap) + (progress == nil ? 1 : 0), speed * dt * pulse)
        y += moveSign * stepLen
        y = min(yMax, max(yMin, y))
        // withdrawal: half when paused, fully when clamped
        let wT: Float = clamped ? 1 : ((!playing && progress != nil) ? 0.5 : 0)
        withdraw += (wT - withdraw) * min(1, dt * (wT > withdraw ? 3 : 0.6))
        wavePhase += dt * (0.3 + speed * 2.6) * (1 - withdraw)
    }

    var lastSerial: Int?

    /// The unit vector the head points along (world, in the pane's plane).
    func headingVector() -> SIMD3<Float> { SIMD3(0, cos(heading), sin(heading)) }

    func pose() {
        let z = zAt(y)
        position = SIMD3(paneX - side * 0.035, y, z)
        node.simdPosition = position
        // the body's frame: +x the heading, +z out through the glass (the sole faces the glass), y completes it
        let hx = headingVector()
        let out = SIMD3<Float>(side, 0, 0)
        let yy = simd_cross(out, hx)
        node.simdOrientation = simd_quatf(simd_float3x3(columns: (hx, yy, out)))
        // the foot's waves run with the crawl; the head and tentacles live
        let wv = NSValue(scnVector4: SCNVector4(wavePhase, speed, withdraw, Float(simTime)))
        footMat.setValue(wv, forKey: "sn_wave"); footMat.setValue(wv, forKey: "sn_shape")
        let t = Float(simTime)
        let w = withdraw
        let pulse = sin(pulsePhase)
        // the foot stretches as each wave runs forward and the body is drawn after it
        body.simdScale = SIMD3((1 - 0.18 * w) * (1 + 0.035 * pulse), 1 - 0.1 * w, 1)
        skirt.simdScale = SIMD3(1, 1, 1 - 0.35 * w)
        head.simdPosition = SIMD3((1.85 - 1.3 * w) * k + 0.08 * k * sin(pulsePhase + 0.6) + 0.04 * k * sin(t * 1.7), 0.05 * k * sin(t * 0.9), 0)
        head.simdScale = SIMD3(repeating: 1 - 0.6 * w)
        // the shell rocks: it lurches a little with each pulse and sways slowly side to side
        let rockPitch = 0.05 * sin(pulsePhase - 0.9) * (1 - w)
        let rockRoll = 0.035 * sin(t * 0.47 + 1.3) + 0.02 * sin(t * 1.13)
        let rq = simd_quatf(angle: rockPitch, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: rockRoll, axis: SIMD3(1, 0, 0))
        shell.simdOrientation = rq * shellBase.rot
        shell.simdPosition = rq.act(shellBase.pos) + SIMD3(-0.25 * k * w, 0, -0.1 * k * w)
        // the mouth rasps while it grazes the glass
        let grazing = (1 - w) * (speed > 0.02 || progress == nil ? 1 : 0.6)
        let rasp = max(0, sin(t * 2 * .pi * 1.7)) * grazing
        mouth.simdScale = SIMD3(1, 0.25 + 0.75 * rasp, 1)
        let retract = max(w, alarm * 0.85)
        for (i, tn) in tentacles.enumerated() {
            let sg: Float = i == 0 ? 1 : -1
            // feeling ahead: slow sweeps, the tips curling on their own rhythm; out from the glass
            let wave = 0.22 * sin(t * (0.9 + Float(i) * 0.3) + Float(i) * 2) + 0.1 * sin(t * 2.3 + Float(i))
            let lift = 0.5 + 0.22 * sin(t * 0.7 + Float(i) * 1.4) + Float(i) * 0.25 + 0.5 * alarm
            tn.simdEulerAngles = SIMD3(0, lift, sg * (0.35 + wave))
            tn.simdScale = SIMD3(repeating: max(0.12, 1 - 1.05 * retract))
            // the outer half droops back toward the glass and curls on its own rhythm (a real feeler is never straight)
            tn.childNodes.first?.childNodes.last?.simdEulerAngles = SIMD3(0, -0.35 + 0.25 * sin(t * 1.3 + Float(i)), sg * 0.45 * sin(t * 1.9 + Float(i) * 1.7))
        }
    }

    func newSongIfNeeded(_ s: Int) { while song < s { newSong() } }

    @inline(__always) func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / max(1e-4, b - a))); return t * t * (3 - 2 * t)
    }

    // MARK: - The body

    static func buildBody(scene: AquariumScene, k: Float) -> (footNode: SCNNode, foot: SCNMaterial, shell: SCNNode, headNode: SCNNode,
                                                              mouthNode: SCNNode, tentacles: [SCNNode], skirt: SCNNode) {
        // the foot: a flat sole on the glass, 3.6 x 2.1 cm (at 1.8x), a little domed toward the shell
        let fl: Float = 3.9 * k, fw: Float = 2.5 * k
        let foot = disc(rx: fl / 2, ry: fw / 2, segs: 48, rings: 8, dome: 0, z0: 0)
        let fm = SCNMaterial()
        fm.lightingModel = .physicallyBased
        fm.diffuse.contents = footTexture()
        fm.roughness.contents = NSNumber(value: 0.45)
        fm.emission.contents = AQColor(red: 0.07, green: 0.065, blue: 0.055, alpha: 1)   // light through the glass from the room
        fm.clearCoat.contents = NSNumber(value: 0.4)
        fm.clearCoatRoughness.contents = NSNumber(value: 0.3)
        // pedal waves: bands of contraction running forward (+u) over the sole, lighter where stretched, darker
        // where bunched, the normal tilting with them; the rim stays darker (the mantle edge)
        // the outline is soft and never still: the rim swells and draws in with slow lobes that travel round it,
        // stretched along the crawl when it moves, squashed wider against the glass when it clamps (sn_wave.z)
        fm.shaderModifiers = [.geometry: """
        #pragma arguments
        float4 sn_shape;
        #pragma body
        float4 sw = sn_shape;
        float2 pg = _geometry.position.xy;
        float rg = length(pg);
        float ag = atan2(pg.y, pg.x);
        float lobes = 0.06 * sin(ag * 3.0 + sw.w * 0.9) + 0.04 * sin(ag * 5.0 - sw.w * 1.3) + 0.03 * sin(ag * 7.0 + sw.x * 2.0);
        float edge = smoothstep(0.3, 1.0, rg / 1.6);
        pg *= 1.0 + lobes * edge;
        pg.x *= 1.0 + 0.12 * clamp(sw.y * 2.0, 0.0, 1.0) * (1.0 - sw.z);
        pg *= 1.0 + 0.08 * sw.z;
        _geometry.position.xy = pg;
        """, .surface: """
        #pragma arguments
        float4 sn_wave;
        #pragma body
        float2 uvS = _surface.diffuseTexcoord;
        float bands = sin((uvS.x * 7.0 - sn_wave.x) * 6.2831);
        float act = clamp(0.35 + sn_wave.y * 1.4, 0.0, 1.0) * (1.0 - sn_wave.z);
        float rim = smoothstep(0.32, 0.5, length(uvS - float2(0.5, 0.5)));
        // a paler, thinner rim the light comes through; the middle of the sole denser and a touch darker
        _surface.diffuse.rgb *= (1.0 + 0.14 * bands * act * (1.0 - rim)) * (0.62 + 0.22 * rim) * float3(1.0, 0.95, 0.86);
        _surface.diffuse.a = 1.0 - 0.55 * rim;
        """, .fragment: """
        _output.color.rgb *= _surface.diffuse.a;
        _output.color.a = _surface.diffuse.a;
        """]
        fm.blendMode = .alpha
        fm.transparencyMode = .aOne
        fm.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "sn_wave")
        foot.materials = [fm]
        let footNode = SCNNode(geometry: foot)
        footNode.name = "snail.foot"
        // the shell behind: a low dome, aperture to the glass, zebra striped, a little larger than the foot
        let asset = ProcessInfo.processInfo.environment["AQ_SNAIL_PROCEDURAL"] != nil ? nil : CreatureAsset.load("snail")
        var sh = disc(rx: 2.55 * k, ry: 2.2 * k, segs: 40, rings: 10, dome: -2.5 * k, z0: -0.35 * k)
        var shellRot = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
        var shellPos = SIMD3<Float>(-0.55 * k, 0.05 * k, 0)
        if let a = asset {
            // the generated zebra nerite shell, its aperture turned to the glass, the lip wrapping the foot
            let vs = SCNGeometrySource(vertices: a.pos.map { SCNVector3($0 * k) })
            let ns = SCNGeometrySource(normals: a.nrm.map { SCNVector3($0) })
            let ts = SCNGeometrySource(textureCoordinates: a.uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
            sh = SCNGeometry(sources: [vs, ns, ts], elements: [SCNGeometryElement(indices: a.idx, primitiveType: .triangles)])
            let ad = simd_normalize(a.vec(a.rig["apertureDir"]) ?? SIMD3(0, 0, 1))
            let toGlass = simd_quatf(from: ad, to: SIMD3(0, 0, 1))
            let spin = Float(Double(ProcessInfo.processInfo.environment["AQ_SNAIL_SPIN"] ?? "") ?? 2.4)
            shellRot = simd_quatf(angle: spin, axis: SIMD3(0, 0, 1)) * toGlass
            let ac = (a.vec(a.rig["apertureCentre"]) ?? .zero) * k
            let acR = shellRot.act(ac)
            // the aperture's centre a little behind the sole, and behind the middle of the foot
            shellPos = SIMD3(-0.45 * k, 0.0, -0.45 * k) - acR
        }
        let smat = SCNMaterial()
        smat.lightingModel = .physicallyBased
        smat.diffuse.contents = asset?.albedo ?? shellTexture()
        smat.roughness.contents = NSNumber(value: 0.5)
        smat.clearCoat.contents = NSNumber(value: 0.22)
        smat.clearCoatRoughness.contents = NSNumber(value: 0.3)
        smat.isDoubleSided = true
        scene.applyWater(to: smat)
        sh.materials = [smat]
        let shell = SCNNode(geometry: sh)
        shell.simdPosition = shellPos
        shell.simdOrientation = shellRot
        shell.name = "snail.shell"
        // the head: a rounded lobe, the snout pressed on the glass
        // round 4 (seen in profile): a rounded snout standing off the glass, the skin grey with dark mottling
        let hd = SCNSphere(radius: CGFloat(k))
        hd.segmentCount = 20
        let hm = skinMaterial(scene: scene)
        hd.materials = [hm]
        let headNode = SCNNode(geometry: hd)
        headNode.simdScale = SIMD3(1.0, 0.66, 0.46)
        headNode.simdPosition = SIMD3(-0.12 * k, 0, -0.38 * k)
        // the mouth: a dark slit that opens and shuts
        let md = disc(rx: 0.16 * k, ry: 0.3 * k, segs: 14, rings: 2, dome: 0, z0: 0.005)
        let mm = SCNMaterial()
        mm.lightingModel = .constant
        mm.diffuse.contents = AQColor(red: 0.05, green: 0.035, blue: 0.03, alpha: 1)
        md.materials = [mm]
        let mouthNode = SCNNode(geometry: md)
        // tentacles: thin tapered feelers from either side of the head, slightly away from the glass
        var tents = [SCNNode]()
        for sg: Float in [1, -1] {
            let t = SCNNode()
            t.simdPosition = SIMD3(0.25 * k, sg * 0.4 * k, -0.62 * k)
            let tm = SCNMaterial()
            tm.lightingModel = .physicallyBased
            tm.diffuse.contents = AQColor(red: 0.52, green: 0.49, blue: 0.44, alpha: 1)
            tm.roughness.contents = NSNumber(value: 0.45)
            scene.applyWater(to: tm)
            func seg(_ r0: Float, _ r1: Float, _ len: Float) -> SCNNode {
                let cone = SCNCone(topRadius: CGFloat(r1 * k), bottomRadius: CGFloat(r0 * k), height: CGFloat(len * k))
                cone.radialSegmentCount = 8
                cone.materials = [tm]
                let cn = SCNNode(geometry: cone)
                cn.simdEulerAngles = SIMD3(0, 0, -.pi / 2)    // the cone points along +y; lay it along +x
                cn.simdPosition = SIMD3(len * k / 2, 0, 0)
                let holder = SCNNode(); holder.addChildNode(cn)
                return holder
            }
            let a = seg(0.11, 0.065, 1.0), b = seg(0.065, 0.014, 1.25)
            b.simdPosition = SIMD3(0.98 * k, 0, 0)
            a.addChildNode(b)
            t.addChildNode(a)
            // the eye: a black dot on a little bulge at the tentacle's base, on the outer side
            let eye = SCNSphere(radius: CGFloat(0.085 * k))
            eye.segmentCount = 8
            let em = SCNMaterial(); em.lightingModel = .physicallyBased
            em.diffuse.contents = AQColor(red: 0.02, green: 0.02, blue: 0.02, alpha: 1); em.roughness.contents = NSNumber(value: 0.2)
            eye.materials = [em]
            let en = SCNNode(geometry: eye)
            en.simdPosition = SIMD3(0.12 * k, sg * 0.1 * k, -0.06 * k)
            t.addChildNode(en)
            tents.append(t)
        }
        // the side of the foot (what the camera sees in profile): a skirt round the sole from the glass back to
        // the body, a little drawn in toward the shell, pale and translucent-looking at the rim
        let skirt = SCNNode(geometry: skirtGeometry(rx: fl / 2, ry: fw / 2, depth: 0.62 * k, segs: 48))
        let skm = skinMaterial(scene: scene, pale: true)
        skm.isDoubleSided = true
        skirt.geometry?.materials = [skm]
        skirt.name = "snail.skirt"
        return (footNode, fm, shell, headNode, mouthNode, tents, skirt)
    }

    /// Snail skin: grey-cream with fine dark mottling, a soft sheen (wet), lit like everything in the water.
    static func skinMaterial(scene: AquariumScene, pale: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = skinTexture(pale: pale)
        m.roughness.contents = NSNumber(value: 0.42)
        m.clearCoat.contents = NSNumber(value: 0.3)
        m.clearCoatRoughness.contents = NSNumber(value: 0.35)
        scene.applyWater(to: m)
        return m
    }

    static func skinTexture(pale: Bool) -> CGImage? {
        let n = 128
        var px = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let u = Float(x) / Float(n), v = Float(y) / Float(n)
            let g = AQNoise.fbm(u * 8, v * 8, octaves: 4, seed: pale ? 97 : 96, period: 8)
            let fine = AQNoise.value(u * 40, v * 40, seed: 98, period: 40)
            var c = pale ? SIMD3<Float>(0.70, 0.66, 0.58) : SIMD3<Float>(0.50, 0.47, 0.42)
            c *= 0.8 + 0.3 * g
            if fine > 0.78 { c *= pale ? 0.75 : 0.45 }
            // pale skirt: lighter toward the glass edge (v small) where the light comes through the rim
            if pale { c *= 0.78 + 0.32 * (1 - v) }
            let o = (y * n + x) * 4
            px[o] = AQBitmap.byte(c.x); px[o + 1] = AQBitmap.byte(c.y); px[o + 2] = AQBitmap.byte(c.z)
        } }
        return AQBitmap.image(width: n, height: n, rgba: px)
    }

    /// A band round an ellipse from z = 0 (on the glass) back to z = -depth, drawn in 18 % at the back, normals out.
    static func skirtGeometry(rx: Float, ry: Float, depth: Float, segs: Int) -> SCNGeometry {
        var v = [SCNVector3](), n = [SCNVector3](), t = [CGPoint](), idx = [UInt32]()
        let rows = 4
        for r in 0...rows {
            let f = Float(r) / Float(rows)
            let shrink = 1 - 0.18 * f * f
            let bulge: Float = 1 + 0.06 * sin(f * .pi)
            for s in 0...segs {
                let a = Float(s) / Float(segs) * 2 * .pi
                let x = cos(a) * rx * shrink * bulge, y = sin(a) * ry * shrink * bulge
                v.append(SCNVector3(x, y, -depth * f))
                let nn = simd_normalize(SIMD3<Float>(cos(a) / rx, sin(a) / ry, -0.25 - 0.6 * f))
                n.append(SCNVector3(nn))
                t.append(CGPoint(x: CGFloat(Float(s) / Float(segs) * 4), y: CGFloat(f)))
            }
        }
        let rs = UInt32(segs + 1)
        for r in 0..<UInt32(rows) { for s in 0..<UInt32(segs) {
            let a = r * rs + s, b = a + 1, c = a + rs, d = c + 1
            idx += [a, c, b, b, c, d]
        } }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: v), SCNGeometrySource(normals: n), SCNGeometrySource(textureCoordinates: t)],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    /// An elliptical disc in the xy plane facing +z, domed by `dome` (cm along z at the centre), uv over the box.
    static func disc(rx: Float, ry: Float, segs: Int, rings: Int, dome: Float, z0: Float) -> SCNGeometry {
        var v = [SCNVector3](), n = [SCNVector3](), t = [CGPoint](), idx = [UInt32]()
        for r in 0...rings {
            let f = Float(r) / Float(rings)
            for s in 0...segs {
                let a = Float(s) / Float(segs) * 2 * .pi
                let x = cos(a) * rx * f, y = sin(a) * ry * f
                let z = z0 + dome * sqrt(max(0, 1 - f * f))
                v.append(SCNVector3(x, y, z))
                // normal of the dome
                let dz = dome == 0 ? 0 : -dome * f / max(0.05, sqrt(max(0, 1 - f * f)))
                var nn = SIMD3<Float>(-cos(a) * dz / max(rx, 1e-3) * 0.6, -sin(a) * dz / max(ry, 1e-3) * 0.6, dome < 0 ? -1 : 1)
                if dome < 0 { nn = SIMD3(cos(a) * f, sin(a) * f, 0.3) }
                nn = simd_normalize(nn)
                n.append(SCNVector3(nn))
                t.append(CGPoint(x: CGFloat(0.5 + cos(a) * f * 0.5), y: CGFloat(0.5 + sin(a) * f * 0.5)))
            }
        }
        let rs = UInt32(segs + 1)
        for r in 0..<UInt32(rings) {
            for s in 0..<UInt32(segs) {
                let a = r * rs + s, b = a + 1, c = a + rs, d = c + 1
                if dome < 0 { idx += [a, b, c, b, d, c] } else { idx += [a, c, b, b, c, d] }
            }
        }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: v), SCNGeometrySource(normals: n), SCNGeometrySource(textureCoordinates: t)],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    /// The sole: cream, faintly translucent-looking, with a fine grey granular mottle and darker edge.
    static func footTexture() -> CGImage? {
        let n = 256
        var px = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let u = Float(x) / Float(n), v = Float(y) / Float(n)
            let r = simd_length(SIMD2(u - 0.5, v - 0.5)) * 2
            let g = AQNoise.fbm(u * 10, v * 10, octaves: 4, seed: 91, period: 10)
            let fine = AQNoise.value(u * 48, v * 48, seed: 92, period: 48)
            let dots: Float = fine > 0.84 ? 0.86 : 1
            let edge = 1 - 0.22 * max(0, (r - 0.75) / 0.25)
            let b = (0.86 + 0.12 * g) * dots * edge
            let o = (y * n + x) * 4
            px[o] = UInt8(min(255, b * 235)); px[o + 1] = UInt8(min(255, b * 222)); px[o + 2] = UInt8(min(255, b * 200))
        } }
        return AQBitmap.image(width: n, height: n, rgba: px)
    }

    /// Zebra nerite: olive-gold with dark zigzag bands radiating from the apex.
    static func shellTexture() -> CGImage? {
        // seen from the glass: the cream lip and columellar shelf round the foot, then the outer whorl's zebra
        // bands curving away from the viewer (darker toward the rim, where it turns away from the light)
        let n = 256
        var px = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let u = Float(x) / Float(n) - 0.5, v = Float(y) / Float(n) - 0.5
            let r = simd_length(SIMD2(u, v)) * 2
            let a = atan2(v, u)
            let g = AQNoise.fbm(Float(x) / 20, Float(y) / 20, octaves: 3, seed: 95)
            var c: SIMD3<Float>
            let lipR: Float = 0.58 + 0.06 * sin(a * 2 + 0.7)
            if r < lipR {
                c = SIMD3<Float>(0.80, 0.74, 0.58) * (0.85 + 0.25 * g)
            } else {
                let w = (r - lipR) / (1 - lipR)
                let zig = sin(a * 8 + w * 9 + sin(w * 22 + a * 3) * 0.7)
                let band: Float = zig > 0.25 ? 0.16 : 1
                c = SIMD3<Float>(0.66, 0.56, 0.22) * (0.8 + 0.3 * g) * band + SIMD3<Float>(0.04, 0.035, 0.02)
                c *= max(0.3, 1 - 0.55 * w * w)
                if r - lipR < 0.04 { c = c * 0.5 + SIMD3<Float>(0.3, 0.27, 0.2) }   // the aperture's edge
            }
            let o = (y * n + x) * 4
            px[o] = UInt8(max(0, min(255, c.x * 255))); px[o + 1] = UInt8(max(0, min(255, c.y * 255))); px[o + 2] = UInt8(max(0, min(255, c.z * 255)))
        } }
        return AQBitmap.image(width: n, height: n, rgba: px)
    }

}
