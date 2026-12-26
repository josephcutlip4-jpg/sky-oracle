import Foundation
import MetalKit
import simd

struct PackedStar { var x, y, z, mag, bv: Float }
struct SkyUniforms {
    var eqToEnu: simd_float3x3
    var camFwd, camRight, camUp: SIMD3<Float>
    var scale, width, height, dpr, fovDeg, minZ: Float
}

final class MetalStarfieldRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var pipeline: MTLRenderPipelineState?
    private var starBuffer: MTLBuffer?
    private(set) var starCount: Int = 0

    let tracker: CoreMotionSkyTracker
    var fovDeg: Float = 68.0
    var seeThroughGround: Bool = true
    var arMode: Bool = false

    init?(mtkView: MTKView, tracker: CoreMotionSkyTracker) {
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue() else { return nil }
        self.device = dev; self.queue = q; self.tracker = tracker
        super.init()
        mtkView.device = dev
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.isOpaque = false
        mtkView.backgroundColor = .clear
        mtkView.clearColor = MTLClearColor(red: 0.012, green: 0.018, blue: 0.048, alpha: 1.0)
        mtkView.preferredFramesPerSecond = 60
        mtkView.delegate = self
        buildPipeline(mtkView: mtkView)
        loadBinaryStarCatalog()
    }

    private func buildPipeline(mtkView: MTKView) {
        guard let lib = device.makeDefaultLibrary(),
              let vFn = lib.makeFunction(name: "starVertex"),
              let fFn = lib.makeFunction(name: "starFragment") else { return }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vFn; desc.fragmentFunction = fFn
        desc.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        desc.colorAttachments[0].destinationRGBBlendFactor = .one
        desc.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
        desc.colorAttachments[0].destinationAlphaBlendFactor = .one
        pipeline = try? device.makeRenderPipelineState(descriptor: desc)
    }

    private func loadBinaryStarCatalog() {
        if let url = Bundle.main.url(forResource: "tycho2_stars", withExtension: "bin"),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           data.count >= MemoryLayout<PackedStar>.stride {
            let count = data.count / MemoryLayout<PackedStar>.stride
            starBuffer = data.withUnsafeBytes { raw in
                device.makeBuffer(bytes: raw.baseAddress!, length: count * MemoryLayout<PackedStar>.stride, options: .storageModeShared)
            }
            starCount = count
            return
        }
        let fallback: [(Double, Double, Float, Float)] = [
            (101.287, -16.716, -1.46, 0.00), (213.915, 19.182, -0.05, 1.23),
            (279.235, 38.784, 0.03, 0.00), (79.172, 45.998, 0.08, 0.80),
            (78.634, -8.202, 0.13, -0.03), (88.793, 7.407, 0.42, 1.85),
            (37.954, 89.264, 1.98, 0.60)
        ]
        var packed = fallback.map { (ra, dec, mag, bv) -> PackedStar in
            let r = ra * .pi / 180, d = dec * .pi / 180
            return PackedStar(x: Float(cos(d)*cos(r)), y: Float(cos(d)*sin(r)), z: Float(sin(d)), mag: mag, bv: bv)
        }
        starCount = packed.count
        starBuffer = device.makeBuffer(bytes: &packed, length: packed.count * MemoryLayout<PackedStar>.stride, options: .storageModeShared)
    }

    private func buildEqToEnuMatrix(latDeg: Double, lonDeg: Double, date: Date) -> simd_float3x3 {
        let jd = date.timeIntervalSince1970 / 86400.0 + 2440587.5
        let d = jd - 2451545.0
        let gmst = (280.46061837 + 360.98564736629 * d).truncatingRemainder(dividingBy: 360.0)
        let lstRad = ((gmst + lonDeg).truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0) * .pi / 180.0
        let latRad = latDeg * .pi / 180.0
        let sL = Float(sin(lstRad)), cL = Float(cos(lstRad)), sP = Float(sin(latRad)), cP = Float(cos(latRad))
        return simd_float3x3(SIMD3<Float>(-sL, -sP*cL, cP*cL), SIMD3<Float>(cL, -sP*sL, cP*sL), SIMD3<Float>(0, cP, sP))
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        view.clearColor = arMode
            ? MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)
            : MTLClearColor(red: 0.012, green: 0.018, blue: 0.048, alpha: 1.0)

        guard let pipe = pipeline, let sBuf = starBuffer, starCount > 0,
              let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else { return }
        let w = Float(view.bounds.width), h = Float(view.bounds.height), dpr = Float(view.contentScaleFactor)
        let scale = min(w, h) * 0.5 / (2.0 * tan((fovDeg * 0.5) * Float.pi / 180.0 * 0.5))
        var uniforms = SkyUniforms(
            eqToEnu: buildEqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude, date: Date()),
            camFwd: tracker.camFwd, camRight: tracker.camRight, camUp: tracker.camUp,
            scale: scale, width: max(1, w), height: max(1, h), dpr: dpr, fovDeg: fovDeg,
            minZ: seeThroughGround ? -1.1 : -0.02
        )
        enc.setRenderPipelineState(pipe)
        enc.setVertexBuffer(sBuf, offset: 0, index: 0)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<SkyUniforms>.stride, index: 1)
        enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: starCount)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}
