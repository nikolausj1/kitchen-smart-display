import Foundation
import SceneKit
import Metal
import simd

/// A planar reflection (the underside of the water surface, or a side pane), rendered by a second SCNRenderer from
/// the camera mirrored in the surface plane, into a texture the surface shader samples with the wave
/// slopes as distortion (SCNFloor's built-in mirror cannot be rippled, and any fragment modifier on an
/// SCNFloor switches its reflection off).
///
/// Only a thin band of the frame shows the underside (between the back and the front waterline, about
/// 12% of the height), so the mirror camera uses an off-axis projection cropped to that band: the extra
/// pass costs a fraction of a full-screen one. It renders only nodes in `AquariumScene.reflectedCategory`
/// (the bed, the stones, the back film, later the plants and fish); not the shafts, the glass or the air.
///
/// Like KSK's mirror (a Three.js Reflector at 40% resolution), the texture can be refreshed every other
/// frame on the A15 (`refreshInterval`).
public final class AquariumSurfaceMirror {
    enum Axis { case x, y }
    let axis: Axis
    /// World coordinate of the mirror plane along `axis`.
    let plane: Float
    let renderer: SCNRenderer
    let cameraNode = SCNNode()
    /// The texture the shaders sample (bound through `materialProperty`; offline it is the one rendered into).
    var colorTexture: MTLTexture { textures[front] }
    /// Round 4: live, the mirrors render on their OWN queue (SceneKit's compiled pipelines turned out to be per
    /// command queue: on the view's queue the warm-up never counted and the first sleeve in the reflections
    /// compiled inside an update, 200 to 400 ms). Without the queue's ordering the main pass could sample a
    /// texture still being written, so live they rotate through three: the shaders see the last finished one.
    private var textures: [MTLTexture]
    private var front = 0
    private var writing: (index: Int, cb: MTLCommandBuffer)?
    /// The shaders' `aq_mirror` property: its contents move to each finished texture.
    let materialProperty: SCNMaterialProperty
    private let depthTexture: MTLTexture
    private let queue: MTLCommandQueue
    private let pass = MTLRenderPassDescriptor()
    /// Clip-space crop of the band (centre and half height, in the main camera's NDC y).
    let bandCenter: Float
    let bandHalf: Float
    /// View-projection of the mirror camera, for the surface shader's lookup.
    private(set) var viewProjection = matrix_identity_float4x4
    var refreshInterval = 1
    /// Which frame of the interval this mirror refreshes on: the scene staggers them, so the side panes and
    /// the surface never all re-render in the same update (a 3x spike every other frame otherwise).
    var refreshPhase = 1
    private var frame = 0

    /// `width` is the resolution of the full frame the band is cut from (16:9).
    /// `samples` (round 4): MSAA in the mirror pass (1, 2 or 4), resolved into `colorTexture`. The reflected
    /// blades and fins were the most jagged thing on screen: a half-resolution band, no anti-aliasing, magnified
    /// 2x by the band crop. The multisample targets are memoryless where the GPU allows (Apple GPUs: no memory,
    /// no bandwidth beyond the resolve).
    /// `shared` (round 4, memory): one SCNRenderer and one queue for all the mirrors of a scene. Every SCNRenderer
    /// keeps its own GPU copy of the scene's geometry and textures (three mirror renderers measured +220 MB of
    /// footprint against none), and compiled pipelines are per queue.
    init?(device: MTLDevice, scene: SCNScene, axis: Axis, plane: Float, width: Int, bandCenter: Float, bandHalf: Float, categoryMask: Int, samples: Int = 1,
          shared: (renderer: SCNRenderer, queue: MTLCommandQueue)? = nil) {
        guard let q = shared?.queue ?? device.makeCommandQueue() else { return nil }
        queue = q
        self.axis = axis
        self.plane = plane
        self.bandCenter = bandCenter
        self.bandHalf = bandHalf
        let fullH = Float(width) * 9 / 16
        let w = axis == .x ? max(16, Int(Float(width) * bandHalf)) : width
        let h = axis == .y ? max(16, Int(fullH * bandHalf)) : Int(fullH)
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        cd.usage = [.renderTarget, .shaderRead]
        cd.storageMode = .private
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
        dd.usage = [.renderTarget]
        dd.storageMode = .private
        let n = samples >= 4 ? 4 : (samples >= 2 ? 2 : 1)
        let memoryless = device.supportsFamily(.apple2)
        if n > 1 {
            dd.textureType = .type2DMultisample; dd.sampleCount = n
            if memoryless { dd.storageMode = .memoryless }
        }
        guard let ct = device.makeTexture(descriptor: cd), let c2 = device.makeTexture(descriptor: cd), let c3 = device.makeTexture(descriptor: cd),
              let dt = device.makeTexture(descriptor: dd) else { return nil }
        textures = [ct, c2, c3]; depthTexture = dt
        materialProperty = SCNMaterialProperty(contents: ct)
        if n > 1 {
            let md = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            md.textureType = .type2DMultisample; md.sampleCount = n; md.usage = [.renderTarget]
            md.storageMode = memoryless ? .memoryless : .private
            guard let mt = device.makeTexture(descriptor: md) else { return nil }
            pass.colorAttachments[0].texture = mt
            pass.colorAttachments[0].resolveTexture = ct
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = ct
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.02, green: 0.05, blue: 0.05, alpha: 1)
        pass.depthAttachment.texture = dt
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1

        if let r = shared?.renderer { renderer = r } else {
            renderer = SCNRenderer(device: device, options: nil)
            renderer.scene = scene
        }
        let cam = SCNCamera()
        cam.categoryBitMask = categoryMask
        cam.wantsHDR = false
        cam.zNear = 100
        cam.zFar = 900
        cameraNode.camera = cam
        cameraNode.name = "mirror.camera"
        renderer.pointOfView = cameraNode
    }

    /// Place the mirror camera for the main camera, then render.
    /// `liveQueue`: see `AquariumCaustics.update(time:on:)` (live: queued ahead of the frame, no wait).
    /// `allowRefresh` false: the scene's frame is already heavy; a refresh due now is deferred to the next frame.
    /// Returns whether it rendered.
    @discardableResult
    func update(time: TimeInterval, main: SCNNode, liveQueue: MTLCommandQueue? = nil, allowRefresh: Bool = true) -> Bool {
        guard let mc = main.camera, let cam = cameraNode.camera else { return false }
        let p = main.simdWorldPosition
        // The main camera looks straight down -z with +y up; its reflection in the plane keeps the
        // forward axis and flips one image axis. A proper (unreflected) camera there sees the mirror
        // image flipped on that axis, which the band crop (and the shader lookup through the same
        // matrix) accounts for.
        cameraNode.simdPosition = axis == .y ? SIMD3(p.x, 2 * plane - p.y, p.z) : SIMD3(2 * plane - p.x, p.y, p.z)
        cameraNode.simdOrientation = main.simdWorldOrientation
        cam.fieldOfView = mc.fieldOfView
        cam.projectionDirection = mc.projectionDirection
        cam.zNear = mc.zNear; cam.zFar = mc.zFar
        // base symmetric projection at 16:9, then crop y to the band (flipped: the band sits at -center)
        let aspect: Float = 16.0 / 9.0
        let f = 1 / tan(Float(mc.fieldOfView) * Float.pi / 360)
        let n = Float(mc.zNear), fa = Float(mc.zFar)
        var proj = simd_float4x4(columns: (SIMD4(f / aspect, 0, 0, 0), SIMD4(0, f, 0, 0),
                                           SIMD4(0, 0, (fa + n) / (n - fa), -1), SIMD4(0, 0, 2 * fa * n / (n - fa), 0)))
        var crop = matrix_identity_float4x4
        let c = -bandCenter, hh = bandHalf
        if axis == .y {
            crop.columns.1.y = 1 / hh
            crop.columns.3.y = -c / hh
        } else {
            crop.columns.0.x = 1 / hh
            crop.columns.3.x = -c / hh
        }
        proj = crop * proj
        cam.projectionTransform = SCNMatrix4(proj)
        let view = simd_inverse(cameraNode.simdWorldTransform)
        let vp = proj * view
        if vp != viewProjection { viewProjection = vp; viewProjectionChanged = true }

        frame += 1
        // round 4: a refresh the scene deferred (its frame was already heavy) is owed and goes on the next frame,
        // whatever the phase; never deferred twice in a row
        let due = owed > 0 || refreshInterval <= 1 || frame % refreshInterval == refreshPhase % refreshInterval || frame <= 1
        guard due else { return false }
        if !allowRefresh && owed == 0 { owed += 1; return false }
        owed = 0
        let live = liveQueue != nil
        let useQ = liveQueue.map { AquariumSurfaceMirror.viewQueue ? $0 : queue } ?? queue
        var target = front
        if live && !AquariumSurfaceMirror.viewQueue {
            // show what finished; a refresh still on the GPU stays owed (skip, try next frame)
            if let w = writing {
                guard w.cb.status == .completed || w.cb.status == .error else { owed = 1; return false }
                front = w.index; materialProperty.contents = textures[front]; writing = nil
            }
            target = (front + 1) % textures.count   // never the shown one nor (two refreshes back) one still read
        }
        setTarget(textures[target])
        guard let cb = useQ.makeCommandBuffer() else { return false }
        renderer.pointOfView = cameraNode   // the renderer is shared by the scene's mirrors
        renderer.render(atTime: time, viewport: CGRect(x: 0, y: 0, width: colorTexture.width, height: colorTexture.height),
                        commandBuffer: cb, passDescriptor: pass)
        if live && !AquariumSurfaceMirror.viewQueue { writing = (target, cb) }
        if AquariumSurfaceMirror.timing {
            cb.addCompletedHandler { c in
                let ms = (c.gpuEndTime - c.gpuStartTime) * 1000
                AquariumSurfaceMirror.lock.lock(); AquariumSurfaceMirror.gpu.append(ms); AquariumSurfaceMirror.lock.unlock()
            }
        }
        cb.commit()
        if liveQueue == nil { cb.waitUntilCompleted() }
        return true
    }
    /// AQ_MIRROR_GPU=1: GPU ms of every mirror pass (the bench prints the median and p95).
    /// AQ_MIRROR_VIEWQ=1: the round 3 way (live passes on the view's queue, one texture), for comparison.
    static let viewQueue = ProcessInfo.processInfo.environment["AQ_MIRROR_VIEWQ"] != nil
    private func setTarget(_ t: MTLTexture) {
        if pass.colorAttachments[0].resolveTexture != nil { pass.colorAttachments[0].resolveTexture = t }
        else { pass.colorAttachments[0].texture = t }
    }
    static let timing = ProcessInfo.processInfo.environment["AQ_MIRROR_GPU"] != nil
    static let lock = NSLock()
    static var gpu: [Double] = []
    public static func gpuReport() -> String {
        lock.lock(); defer { lock.unlock() }
        let s = gpu.sorted()
        guard !s.isEmpty else { return "mirror passes: none timed" }
        return String(format: "mirror passes GPU: %d passes, p50 %.2f ms, p95 %.2f ms", s.count, s[s.count / 2],
                      s[min(s.count - 1, Int(Double(s.count) * 0.95))])
    }
    /// Round 4: draw once with the MAIN camera's whole view (no band crop) into this mirror's own targets, waiting.
    /// `SCNRenderer.prepare` alone did not compile for this pass's format (rgba16Float, its sample count), and the
    /// band crop culls everything outside the band (the sleeve primer under the sand, the warm-up clones), so the
    /// first sleeve to enter the reflections compiled inside an update: a 389 ms freeze measured at the first song.
    /// Call off the render thread at build (`AquariumScene.prepare(rootNode)` does).
    func warm(main: SCNNode, time: TimeInterval) {
        guard let mc = main.camera, let cam = cameraNode.camera else { return }
        cameraNode.simdPosition = main.simdWorldPosition
        cameraNode.simdOrientation = main.simdWorldOrientation
        let aspect: Float = 16.0 / 9.0
        let f = 1 / tan(Float(mc.fieldOfView) * Float.pi / 360)
        let n = Float(mc.zNear), fa = Float(mc.zFar)
        cam.projectionTransform = SCNMatrix4(simd_float4x4(columns: (SIMD4(f / aspect, 0, 0, 0), SIMD4(0, f, 0, 0),
                                             SIMD4(0, 0, (fa + n) / (n - fa), -1), SIMD4(0, 0, 2 * fa * n / (n - fa), 0))))
        guard let cb = queue.makeCommandBuffer() else { return }
        renderer.pointOfView = cameraNode
        // (integration, QA D6: into the last spare target, never the one the shaders show: the whole-tank warm picture
        // showed as a green cast in the side panes for the first frames of a new tank)
        setTarget(textures[textures.count - 1])
        defer { setTarget(textures[front]) }
        renderer.render(atTime: time, viewport: CGRect(x: 0, y: 0, width: colorTexture.width, height: colorTexture.height),
                        commandBuffer: cb, passDescriptor: pass)
        // and the shown targets start as the plain water colour, not uninitialised memory
        for t in textures.dropLast() {
            let pd = MTLRenderPassDescriptor()
            pd.colorAttachments[0].texture = t
            pd.colorAttachments[0].loadAction = .clear
            pd.colorAttachments[0].storeAction = .store
            pd.colorAttachments[0].clearColor = pass.colorAttachments[0].clearColor
            cb.makeRenderCommandEncoder(descriptor: pd)?.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
        frame = 0   // the next update re-places the camera and refreshes
    }
    /// Refreshes owed from a deferred frame.
    private var owed = 0
    /// True when the view-projection changed since the materials last got it (the camera never moves in the
    /// product, so the per-frame NSValue boxing for the shader is skipped).
    private(set) var viewProjectionChanged = true
    func markViewProjectionUsed() { viewProjectionChanged = false }
}
