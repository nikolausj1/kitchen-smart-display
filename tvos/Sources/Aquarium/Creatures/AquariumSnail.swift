import Foundation
import SceneKit
import simd

// The snail that is the progress bar: a zebra nerite on the inside of the front glass, seen from the room the way
// a snail on aquarium glass is: the pale muscular foot pressed flat to the glass with waves of contraction
// running along it from tail to head, the head in front with its mouth rasping open and shut, two tentacles
// waving, the underside and rim of the striped shell around and behind the foot.
//
// It crawls along the bottom strip of the front glass, a little above the sand line, from one end of the tank
// to the other over the song: its position is the playback progress. The lowest strip of the glass carries a
// very faint algae film and the snail grazes a clean track through it, so the clean track from where it set off
// to the snail is the elapsed part. On a new song the old track grows back (about 25 s) and the snail sets off
// again from where it is, the other way (it never jumps). Paused: it stops and half withdraws. Unknown progress
// (radio): it wanders and grazes. A seek: it hurries, within a snail's top speed, and catches up. A sleeve
// landing: it clamps down and pulls in for a few seconds.
//
// Feeding it: `setPlayback(progress:playing:rate:at:)` whenever the app knows more (the director forwards the
// model's values on the render thread); between calls it extrapolates progress at `rate` per second while
// playing. A new song is a progress drop of more than 0.3, or `newSong()`.

public final class AquariumSnail: AquariumAnimals {
    public let node = SCNNode()
    let body = SCNNode()
    let head = SCNNode()
    let mouth = SCNNode()
    let tentacles: [SCNNode]
    let shell: SCNNode
    let footMat: SCNMaterial
    let film = SCNNode()
    let filmMat: SCNMaterial
    weak var scene: AquariumScene?
    let k: Float
    let seed: UInt64
    /// Look development: what the render tool feeds (progress, playing, rate per second, song index) per time.
    public var playbackSource: ((Double) -> (progress: Float?, playing: Bool, rate: Float, song: Int))?

    // the path on the glass
    let xMin: Float, xMax: Float
    var pathY: [Float] = []           // per cm column from x = -72
    var sandLine: [Float] = []
    // state
    public private(set) var position = SIMD3<Float>(0, 6, -0.1)
    var x: Float = 0
    var dir: Float = 1
    var travelStart: Float = 0
    var song = 0
    var clean: (a: Float, b: Float) = (0, 0)
    var old: (a: Float, b: Float, since: Double)? = nil
    var progress: Float?
    var playing = true
    var rate: Float = 0
    var stamp: Double = 0
    var withdraw: Float = 0
    var clampUntil: Double = -1
    var lastDisturb: Double = -1
    var wavePhase: Float = 0
    var speed: Float = 0
    var simTime: Double = 0
    var lastFilmBuild: (Double, Float, Float, Float) = (-10, 0, 0, 0)
    public var log = ProcessInfo.processInfo.environment["AQ_SNAIL_LOG"] != nil
    /// Cruising and top speeds (true cm/s): a nerite at 1.8x crawls about 0.3 cm/s and can hurry to about 1.5.
    public var cruise: Float = 0.35
    public var topSpeed: Float = 1.6
    let regrow: Double = 25
    var filmGain: Float = Float(ProcessInfo.processInfo.environment["AQ_SNAIL_FILM"] ?? "1") ?? 1

    public init(scene: AquariumScene, scale: Float, seed: UInt64) {
        self.scene = scene
        self.k = scale / 1.8
        self.seed = seed
        let tank = scene.tank
        xMin = -tank.width / 2 + 7; xMax = tank.width / 2 - 7
        // path: a smoothed sand line at the glass, 2.4 cm above it, with a lazy meander
        let n = Int(tank.width) + 1
        var raw = [Float]()
        for i in 0..<n { raw.append(scene.sandHeight(x: Float(i) - tank.width / 2, z: -0.3)) }
        for i in 0..<n {
            var s: Float = 0, w: Float = 0
            for j in max(0, i - 8)...min(n - 1, i + 8) { s += raw[j]; w += 1 }
            sandLine.append(raw[i])
            let xx = Float(i) - tank.width / 2
            pathY.append(max(s / w, raw[i]) + 2.4 * k + 0.4 * sin(xx * 0.09 + 1.3) + 0.25 * sin(xx * 0.23 + 0.4))   // integration: lower (was 3.6 cm, meander 0.7), so less of a resting cover is behind it
        }
        // geometry
        let built = AquariumSnail.buildBody(scene: scene, k: k)
        footMat = built.foot
        shell = built.shell
        tentacles = built.tentacles
        body.addChildNode(built.footNode)
        body.addChildNode(shell)
        body.addChildNode(head)
        head.addChildNode(built.headNode)
        head.addChildNode(mouth)
        mouth.addChildNode(built.mouthNode)
        for t in tentacles { head.addChildNode(t) }
        head.simdPosition = SIMD3(1.85 * k, 0, 0)
        mouth.simdPosition = SIMD3(0.35 * k, 0, 0.02)
        node.addChildNode(body)
        node.name = "snail"
        filmMat = AquariumSnail.filmMaterial()
        film.name = "snail.film"
        film.castsShadow = false
        film.renderingOrder = 4
        scene.waterRoot.addChildNode(film)   // not under `node`: kept out of the mirrors
        var r = scene.random.fork("snail.\(seed)")
        x = r.range(xMin, xMin + 4)
        travelStart = x; dir = 1
        clean = (x, x)
        rebuildFilm(force: true)
    }

    func pathAt(_ x: Float) -> Float {
        let f = min(Float(pathY.count - 1) - 0.001, max(0, x + 72))
        let i = Int(f), t = f - Float(i)
        return pathY[i] + (pathY[i + 1] - pathY[i]) * t
    }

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

    /// A new song: the old track starts to grow back and the snail sets off the other way from where it is.
    public func newSong() {
        old = (clean.a, clean.b, simTime)
        dir = x > (xMin + xMax) / 2 ? -1 : 1
        travelStart = x
        clean = (x, x)
        song += 1
        if log { print(String(format: "snail t=%.1f new song: from x=%.1f heading %@", simTime, x, dir > 0 ? "right" : "left")) }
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
        rebuildFilm(force: false)
    }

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
        }
        let clamped = time < clampUntil
        // where it should be
        let endX = dir > 0 ? xMax : xMin
        var targetX: Float
        if let p = progress {
            let pe = playing ? min(1, p + rate * Float(time - stamp)) : p
            targetX = travelStart + (endX - travelStart) * pe
        } else {
            // radio: wander and graze, turning at the ends
            targetX = x + dir * 5
            if (dir > 0 && x > xMax - 1) || (dir < 0 && x < xMin + 1) { dir = -dir; targetX = x + dir * 5 }
        }
        let gap = targetX - x
        var want: Float = 0
        if !clamped && (playing || progress == nil) {
            if progress == nil { want = cruise * 0.6 }
            else { want = min(topSpeed, abs(gap) * 0.6) }   // eases in on the target; hurries if far behind
            if abs(gap) < 0.02 { want = 0 }
        }
        let acc: Float = 0.6
        speed += max(-acc * dt, min(acc * dt, want - speed))
        speed = max(0, speed)
        let step = min(abs(gap) + (progress == nil ? 1 : 0), speed * dt)
        let moveDir: Float = progress == nil ? dir : (gap >= 0 ? 1 : -1)
        x += moveDir * step
        x = min(xMax, max(xMin, x))
        // the grazed track: from where it set off to where it is (only ever grows within a song)
        clean.a = min(clean.a, x); clean.b = max(clean.b, x)
        // withdrawal: half when paused, fully when clamped
        let wT: Float = clamped ? 1 : ((!playing && progress != nil) ? 0.5 : 0)
        withdraw += (wT - withdraw) * min(1, dt * (wT > withdraw ? 3 : 0.6))
        lastMoveDir = moveDir
        wavePhase += dt * (0.3 + speed * 2.6) * (1 - withdraw)
    }

    var lastMoveDir: Float = 1
    var lastSerial: Int?

    func pose() {
        let moveDir = lastMoveDir
        // pose on the glass
        let y = pathAt(x)
        let slope = (pathAt(x + 1) - pathAt(x - 1)) / 2
        let heading = atan2(slope * moveDir, moveDir)
        position = SIMD3(x, y, -0.035)
        node.simdPosition = position
        node.simdEulerAngles = SIMD3(0, 0, heading)
        // the foot's waves run with the crawl; the head and tentacles live
        let wv = NSValue(scnVector4: SCNVector4(wavePhase, speed, withdraw, Float(simTime)))
        footMat.setValue(wv, forKey: "sn_wave"); footMat.setValue(wv, forKey: "sn_shape")
        let t = Float(simTime)
        let w = withdraw
        body.simdScale = SIMD3(1 - 0.18 * w, 1 - 0.1 * w, 1)
        head.simdPosition = SIMD3((1.85 - 1.3 * w) * k + 0.06 * k * sin(t * 1.7), 0.05 * k * sin(t * 0.9), 0)
        head.simdScale = SIMD3(repeating: 1 - 0.6 * w)
        // the mouth rasps: the radula sweeps open about twice a second while it grazes
        let grazing = (1 - w) * (speed > 0.02 || progress == nil ? 1 : 0.6)
        let rasp = max(0, sin(t * 2 * .pi * 1.7)) * grazing
        mouth.simdScale = SIMD3(1, 0.25 + 0.75 * rasp, 1)
        for (i, tn) in tentacles.enumerated() {
            let sg: Float = i == 0 ? 1 : -1
            let wave = 0.25 * sin(t * (1.1 + Float(i) * 0.3) + Float(i) * 2) + 0.12 * sin(t * 2.7 + Float(i))
            tn.simdEulerAngles = SIMD3(0, 0, sg * (0.55 + wave))
            tn.simdScale = SIMD3(repeating: max(0.15, 1 - 1.1 * w))
            // the tip bends on its own rhythm
            tn.childNodes.first?.childNodes.last?.simdEulerAngles = SIMD3(0, 0, sg * 0.5 * sin(t * 1.9 + Float(i) * 1.7))
        }
    }

    func newSongIfNeeded(_ s: Int) { while song < s { newSong() } }

    // MARK: - The algae film

    // The film (round 3c): a NARROW band of glass algae along the snail's path only, its crawling height plus or
    // minus about 3.5 cm, patchy (denser spots and streaks, clear gaps, soft top and bottom edges). It is drawn
    // with a MULTIPLY blend: it can only tint and darken what is behind it a little, so over dark rock or plants it
    // all but vanishes and over the bright, lit sand it shows as a faint green-brown film. The glass outside the band
    // is clean. The grazed track is clean glass, crisp right behind the snail and softening with distance along the
    // track (the film creeping back); the last song's track regrows over 25 s. Coverage is baked on the CPU into a
    // small texture (0.5 cm along the glass by 0.25 cm across) whenever the snail has moved 0.25 cm.
    static let filmOffMin: Float = -3.6, filmOffMax: Float = 3.6
    static let filmW = 288, filmH = 30
    var filmBlotch: [Float] = []

    func buildFilmGeometry() {
        let tankW = scene?.tank.width ?? 144
        var v = [SCNVector3](), tc = [CGPoint](), idx = [UInt32]()
        let cols = Int(tankW), rows = 6
        for ci in 0...cols {
            let xx = -tankW / 2 + Float(ci)
            let py = pathAt(xx)
            for r in 0...rows {
                let f = Float(r) / Float(rows)
                let o = AquariumSnail.filmOffMin + (AquariumSnail.filmOffMax - AquariumSnail.filmOffMin) * f
                v.append(SCNVector3(xx, py + o, -0.09))
                tc.append(CGPoint(x: CGFloat(Float(ci) / Float(cols)), y: CGFloat(1 - f)))
            }
        }
        let rs = UInt32(rows + 1)
        for ci in 0..<UInt32(cols) { for r in 0..<UInt32(rows) {
            let a = ci * rs + r, b = a + 1, c = a + rs, d = c + 1
            idx += [a, c, b, b, c, d]
        } }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v), SCNGeometrySource(normals: [SCNVector3](repeating: SCNVector3(0, 0, 1), count: v.count)),
                                      SCNGeometrySource(textureCoordinates: tc)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.materials = [filmMat]
        film.geometry = g
        // patches fixed to the glass: blotches with clear gaps, a few diagonal streaks, fine speckle
        let W = AquariumSnail.filmW, H = AquariumSnail.filmH
        filmBlotch = [Float](repeating: 0, count: W * H)
        let cmX = tankW / Float(W), cmY = (AquariumSnail.filmOffMax - AquariumSnail.filmOffMin) / Float(H)
        for y in 0..<H { for x in 0..<W {
            let gx = Float(x) * cmX, gy = Float(y) * cmY
            let b = AQNoise.fbm(gx / 2.2, gy / 1.6, octaves: 4, seed: 77)
            let streak = AQNoise.value((gx + gy * 0.7) / 0.9, gy * 0.15, seed: 79)
            let sp = AQNoise.value(gx * 2.2, gy * 2.2, seed: 78)
            var c = smooth(0.42, 0.68, b)                 // patches and clear gaps
            c = max(c, smooth(0.72, 0.9, streak) * 0.7)   // streaks
            c += sp > 0.86 ? 0.3 : 0
            filmBlotch[y * W + x] = min(1, c)
        } }
    }

    func rebuildFilm(force: Bool) {
        if film.geometry == nil { buildFilmGeometry() }
        film.isHidden = filmGain <= 0
        let regrowing = old.map { simTime - $0.since < regrow } ?? false
        let (lt, la, lb, lx) = lastFilmBuild
        if !force && abs(clean.a - la) < 0.25 && abs(clean.b - lb) < 0.25 && abs(x - lx) < 0.25 && (!regrowing || simTime - lt < 0.4) { return }
        lastFilmBuild = (simTime, clean.a, clean.b, x)
        let tankW = scene?.tank.width ?? 144
        let band: Float = 1.9 * k
        let W = AquariumSnail.filmW, H = AquariumSnail.filmH
        let oldA = old?.a ?? 0, oldB = old?.b ?? 0
        let oldLevel: Float = old.map { Float(min(1, (simTime - $0.since) / regrow)) } ?? 1
        var px = [UInt8](repeating: 255, count: W * H * 4)
        // what full cover multiplies the scene by: a little darker, a little green-brown
        let tint = SIMD3<Float>(0.62, 0.72, 0.46)
        let strength = min(1, 0.75 * filmGain)
        for xi in 0..<W {
            let xx = -tankW / 2 + (Float(xi) + 0.5) / Float(W) * tankW
            let edge: Float = 0.5
            let inside = smooth(clean.a - edge, clean.a, xx) * (1 - smooth(clean.b, clean.b + edge, xx))
            // crisp right behind the snail, softer far back along the track
            let fresh = 1 - 0.45 * min(1, abs(xx - x) / 70)
            let insideOld = smooth(oldA - edge, oldA, xx) * (1 - smooth(oldB, oldB + edge, xx)) * (1 - oldLevel)
            let grazed = max(inside * fresh, insideOld)
            let scallop = 0.18 * abs(sin(xx * 4.1))
            for y in 0..<H {
                let o = AquariumSnail.filmOffMax - (Float(y) + 0.5) / Float(H) * (AquariumSnail.filmOffMax - AquariumSnail.filmOffMin)
                // soft top and bottom edges of the band
                let fade = smooth(AquariumSnail.filmOffMin, AquariumSnail.filmOffMin + 1.4, o) * (1 - smooth(AquariumSnail.filmOffMax - 1.6, AquariumSnail.filmOffMax, o))
                var c = filmBlotch[y * W + xi] * fade
                let inBand = 1 - smooth(band - 0.1 + scallop, band + 0.3 + scallop, abs(o))
                c *= 1 - 0.97 * grazed * inBand
                c *= strength
                let m = SIMD3<Float>(1, 1, 1) - (SIMD3<Float>(1, 1, 1) - tint) * c
                let i = (y * W + xi) * 4
                px[i] = UInt8(m.x * 255); px[i + 1] = UInt8(m.y * 255); px[i + 2] = UInt8(m.z * 255)
            }
        }
        filmMat.diffuse.contents = AQBitmap.image(width: W, height: H, rgba: px)
    }

    static func AQWater_white() -> CGImage? { AQBitmap.image(width: 1, height: 1, rgba: [255, 255, 255, 255]) }

    @inline(__always) func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / max(1e-4, b - a))); return t * t * (3 - 2 * t)
    }

    /// The film: a multiply blend (it can only darken and tint what is behind it), unlit.
    static func filmMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp
        m.diffuse.magnificationFilter = .linear
        m.blendMode = .multiply
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        return m
    }

    // MARK: - The body

    static func buildBody(scene: AquariumScene, k: Float) -> (footNode: SCNNode, foot: SCNMaterial, shell: SCNNode, headNode: SCNNode,
                                                              mouthNode: SCNNode, tentacles: [SCNNode]) {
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
        smat.roughness.contents = NSNumber(value: 0.35)
        smat.clearCoat.contents = NSNumber(value: 0.5)
        smat.isDoubleSided = true
        scene.applyWater(to: smat)
        sh.materials = [smat]
        let shell = SCNNode(geometry: sh)
        shell.simdPosition = shellPos
        shell.simdOrientation = shellRot
        shell.name = "snail.shell"
        // the head: a rounded lobe, the snout pressed on the glass
        let hd = disc(rx: 0.8 * k, ry: 0.95 * k, segs: 24, rings: 5, dome: 0.3 * k, z0: -0.3 * k)
        let hm = SCNMaterial()
        hm.lightingModel = .physicallyBased
        hm.diffuse.contents = AQColor(red: 0.62, green: 0.58, blue: 0.52, alpha: 1)
        hm.roughness.contents = NSNumber(value: 0.4)
        hd.materials = [hm]
        let headNode = SCNNode(geometry: hd)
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
            t.simdPosition = SIMD3(0.1 * k, sg * 0.45 * k, -0.15 * k)
            let tm = SCNMaterial()
            tm.lightingModel = .physicallyBased
            tm.diffuse.contents = AQColor(red: 0.66, green: 0.62, blue: 0.56, alpha: 1)
            tm.transparency = 0.85
            tm.roughness.contents = NSNumber(value: 0.5)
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
            let a = seg(0.1, 0.06, 1.0), b = seg(0.06, 0.012, 1.15)
            b.simdPosition = SIMD3(0.98 * k, 0, 0)
            a.addChildNode(b)
            t.addChildNode(a)
            tents.append(t)
        }
        return (footNode, fm, shell, headNode, mouthNode, tents)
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
