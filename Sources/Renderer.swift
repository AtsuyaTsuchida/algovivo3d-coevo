import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers

// MARK: - camera and matrices

/// Orbit camera that can smoothly follow a moving target (src/render/OrbitCamera.js).
struct OrbitCamera {
    var distance = 4.2
    var yaw = -0.9
    var pitch = 0.32
    var target = SIMD3<Double>(0, 0.45, 0)
    var fov = 45 * Double.pi / 180
    var follow = true

    var eye: SIMD3<Double> {
        let cp = cos(pitch)
        return target + distance * SIMD3(cp * sin(yaw), sin(pitch), cp * cos(yaw))
    }

    mutating func orbit(dx: Double, dy: Double) {
        yaw -= dx * 0.008
        pitch = min(max(pitch + dy * 0.006, -0.35), 1.4)
    }

    mutating func zoom(_ delta: Double) {
        distance = min(max(distance * (1 + delta * 0.001), 1.2), 20)
    }

    /// `rate` is per 60 Hz frame, as in the original; scaled for other frame times.
    mutating func lookAtSmooth(_ p: SIMD3<Double>, rate: Double = 0.08, frames: Double = 1) {
        guard follow else { return }
        let k = 1 - pow(1 - rate, frames)
        target += (p - target) * k
    }
}

func perspective(fovy: Float, aspect: Float, near: Float, far: Float) -> float4x4 {
    let f = 1 / tan(fovy / 2)
    return float4x4(columns: (
        SIMD4(f / aspect, 0, 0, 0),
        SIMD4(0, f, 0, 0),
        SIMD4(0, 0, far / (near - far), -1),
        SIMD4(0, 0, near * far / (near - far), 0)))
}

func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> float4x4 {
    let z = normalize(eye - target)
    let x = normalize(cross(up, z))
    let y = cross(z, x)
    return float4x4(columns: (
        SIMD4(x.x, y.x, z.x, 0),
        SIMD4(x.y, y.y, z.y, 0),
        SIMD4(x.z, y.z, z.z, 0),
        SIMD4(-dot(x, eye), -dot(y, eye), -dot(z, eye), 1)))
}

// MARK: - renderer

/// Metal port of src/render/Renderer.js: ground grid, projected shadow, muscle ribbons,
/// translucent two-pass body and the surface wireframe.
final class Renderer {
    static let colorFormat = MTLPixelFormat.bgra8Unorm
    static let depthFormat = MTLPixelFormat.depth32Float_stencil8
    static let sampleCount = 4

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let bodyPipeline, musclePipeline, floorPipeline, shadowPipeline, flatPipeline: MTLRenderPipelineState
    private let depthWrite, depthReadOnly, shadowDepth: MTLDepthStencilState

    var background = SIMD3<Float>(0.055, 0.06, 0.075)
    var lightDir = normalize(SIMD3<Float>(0.45, 0.85, 0.3))
    var bodyColor = SIMD4<Float>(0.52, 0.7, 0.95, 0.48)
    var muscleWidth: Float = 0.011
    var showMuscles = true
    var showWireframe = true
    var xray = true

    private var faces: MTLBuffer?
    private var faceCount = 0
    private var edges: MTLBuffer?
    private var edgeCount = 0
    private var muscleIndex: MTLBuffer?
    private var muscles: [(Int32, Int32)] = []
    private var faceList: [UInt16] = []

    // per-frame scratch
    private var positions: [Float] = []
    private var normals: [Float] = []
    private var musclePos: [Float] = []
    private var muscleAct: [Float] = []

    private(set) var viewProj = matrix_identity_float4x4

    init(device: MTLDevice) throws {
        self.device = device
        queue = device.makeCommandQueue()!
        let library: MTLLibrary
        if let url = Bundle.main.url(forResource: "default", withExtension: "metallib") {
            library = try device.makeLibrary(URL: url)
        } else {
            library = try device.makeDefaultLibrary(bundle: .main)
        }

        func pipeline(_ vs: String, _ fs: String, blend: Bool = true, writeColor: Bool = true) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vs)
            d.fragmentFunction = library.makeFunction(name: fs)
            d.rasterSampleCount = Renderer.sampleCount
            d.depthAttachmentPixelFormat = Renderer.depthFormat
            d.stencilAttachmentPixelFormat = Renderer.depthFormat
            let c = d.colorAttachments[0]!
            c.pixelFormat = Renderer.colorFormat
            if blend {
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .sourceAlpha
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .sourceAlpha
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        bodyPipeline = try pipeline("body_vs", "body_fs")
        musclePipeline = try pipeline("muscle_vs", "muscle_fs")
        floorPipeline = try pipeline("floor_vs", "floor_fs")
        shadowPipeline = try pipeline("shadow_vs", "shadow_fs")
        flatPipeline = try pipeline("flat_vs", "flat_fs")

        let dw = MTLDepthStencilDescriptor()
        dw.depthCompareFunction = .less
        dw.isDepthWriteEnabled = true
        depthWrite = device.makeDepthStencilState(descriptor: dw)!
        let dr = MTLDepthStencilDescriptor()
        dr.depthCompareFunction = .less
        dr.isDepthWriteEnabled = false
        depthReadOnly = device.makeDepthStencilState(descriptor: dr)!
        // The shadow is the body's triangles flattened onto the ground; the stencil lets each
        // pixel darken once, so overlapping triangles do not stack (the WebGL version lets
        // them stack, which shows as darker patches).
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .less
        ds.isDepthWriteEnabled = false
        let st = MTLStencilDescriptor()
        st.stencilCompareFunction = .equal
        st.depthStencilPassOperation = .incrementClamp
        ds.frontFaceStencil = st
        ds.backFaceStencil = st
        shadowDepth = device.makeDepthStencilState(descriptor: ds)!
    }

    func setCreature(_ c: Creature) {
        faceList = c.faces
        faceCount = c.faces.count
        faces = device.makeBuffer(bytes: c.faces, length: c.faces.count * 2)
        var seen = Set<UInt32>()
        var e: [UInt16] = []
        for i in stride(from: 0, to: c.faces.count, by: 3) {
            for (x, y) in [(0, 1), (1, 2), (2, 0)] {
                let a = c.faces[i + x], b = c.faces[i + y]
                let key = UInt32(min(a, b)) << 16 | UInt32(max(a, b))
                if seen.insert(key).inserted { e += [min(a, b), max(a, b)] }
            }
        }
        edgeCount = e.count
        edges = device.makeBuffer(bytes: e, length: e.count * 2)
        muscles = c.muscles
        var idx: [UInt16] = []
        for m in 0..<c.muscles.count {
            let o = UInt16(m * 4)
            idx += [o, o + 1, o + 2, o, o + 2, o + 3]
        }
        muscleIndex = idx.isEmpty ? nil : device.makeBuffer(bytes: idx, length: idx.count * 2)
        positions = [Float](repeating: 0, count: c.pos.count)
        normals = positions
        musclePos = [Float](repeating: 0, count: c.muscles.count * 12)
        muscleAct = [Float](repeating: 0, count: c.muscles.count * 4)
    }

    private func computeNormals() {
        for i in 0..<normals.count { normals[i] = 0 }
        let p = positions
        for i in stride(from: 0, to: faceList.count, by: 3) {
            let a = Int(faceList[i]) * 3, b = Int(faceList[i + 1]) * 3, c = Int(faceList[i + 2]) * 3
            let u = SIMD3(p[b] - p[a], p[b + 1] - p[a + 1], p[b + 2] - p[a + 2])
            let v = SIMD3(p[c] - p[a], p[c + 1] - p[a + 1], p[c + 2] - p[a + 2])
            let n = cross(u, v)
            for o in [a, b, c] { normals[o] += n.x; normals[o + 1] += n.y; normals[o + 2] += n.z }
        }
        for i in stride(from: 0, to: normals.count, by: 3) {
            var l = (normals[i] * normals[i] + normals[i + 1] * normals[i + 1] + normals[i + 2] * normals[i + 2]).squareRoot()
            if l == 0 { l = 1 }
            normals[i] /= l; normals[i + 1] /= l; normals[i + 2] /= l
        }
    }

    /// Camera-facing ribbons, coloured by how contracted each muscle is.
    private func buildMuscles(a: [Float], eye: SIMD3<Float>, aMin: Float) {
        let span = max(1e-3, 1 - aMin)
        let w = muscleWidth
        for (m, (i1, i2)) in muscles.enumerated() {
            let p1 = SIMD3(positions[Int(i1) * 3], positions[Int(i1) * 3 + 1], positions[Int(i1) * 3 + 2])
            let p2 = SIMD3(positions[Int(i2) * 3], positions[Int(i2) * 3 + 1], positions[Int(i2) * 3 + 2])
            let dir = normalize(p2 - p1)
            let view = normalize(eye - p1)
            var side = cross(dir, view)
            let len = length(side)
            side = len < 1e-6 ? SIMD3(1, 0, 0) : side / len
            let corners = [p1 - side * w, p1 + side * w, p2 + side * w, p2 - side * w]
            for (k, c) in corners.enumerated() {
                musclePos[m * 12 + k * 3] = c.x
                musclePos[m * 12 + k * 3 + 1] = c.y
                musclePos[m * 12 + k * 3 + 2] = c.z
            }
            let t = (1 - a[m]) / span
            for k in 0..<4 { muscleAct[m * 4 + k] = t }
        }
    }

    /// Encodes one frame. `size` is the drawable size in pixels.
    func encode(_ enc: MTLRenderCommandEncoder, system: System<Float>, camera: OrbitCamera, aMin: Double, size: CGSize) {
        for i in 0..<positions.count { positions[i] = system.pos[i] }
        let aspect = Float(size.width / max(size.height, 1))
        let eyeD = camera.eye
        let eye = SIMD3<Float>(eyeD)
        viewProj = perspective(fovy: Float(camera.fov), aspect: aspect, near: 0.05, far: 100)
            * lookAt(eye: eye, target: SIMD3<Float>(camera.target), up: SIMD3(0, 1, 0))

        var u = Uniforms(viewProj: viewProj, color: bodyColor, eye: eye, lightDir: lightDir,
                         background: background, extent: 40, alpha: 0.28)
        enc.setFrontFacing(.counterClockwise)

        // ground
        enc.setRenderPipelineState(floorPipeline)
        enc.setDepthStencilState(depthWrite)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)

        guard let faces, faceCount > 0 else { return }
        computeNormals()
        let posBytes = positions.count * 4
        enc.setVertexBytes(positions, length: posBytes, index: 0)
        enc.setVertexBytes(normals, length: posBytes, index: 1)

        // shadow
        enc.setRenderPipelineState(shadowPipeline)
        enc.setDepthStencilState(shadowDepth)
        enc.setStencilReferenceValue(0)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 2)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: faceCount, indexType: .uint16, indexBuffer: faces, indexBufferOffset: 0)

        // muscles
        if showMuscles, let muscleIndex, !muscles.isEmpty {
            buildMuscles(a: system.a, eye: eye, aMin: Float(aMin))
            enc.setRenderPipelineState(musclePipeline)
            enc.setDepthStencilState(depthWrite)
            enc.setVertexBytes(musclePos, length: musclePos.count * 4, index: 0)
            enc.setVertexBytes(muscleAct, length: muscleAct.count * 4, index: 1)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 2)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: muscles.count * 6, indexType: .uint16,
                                      indexBuffer: muscleIndex, indexBufferOffset: 0)
            enc.setVertexBytes(positions, length: posBytes, index: 0)
            enc.setVertexBytes(normals, length: posBytes, index: 1)
        }

        // body, back faces first so the translucent surface reads correctly
        if !xray { u.color.w = 1 }
        enc.setRenderPipelineState(bodyPipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 2)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        if xray {
            enc.setDepthStencilState(depthReadOnly)
            enc.setCullMode(.front)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: faceCount, indexType: .uint16, indexBuffer: faces, indexBufferOffset: 0)
            enc.setCullMode(.back)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: faceCount, indexType: .uint16, indexBuffer: faces, indexBufferOffset: 0)
            enc.setCullMode(.none)
        } else {
            enc.setDepthStencilState(depthWrite)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: faceCount, indexType: .uint16, indexBuffer: faces, indexBufferOffset: 0)
        }

        // surface mesh, so the deformation of the elements is legible
        if showWireframe, let edges {
            u.color = SIMD4(0.75, 0.85, 1.0, 0.22)
            enc.setRenderPipelineState(flatPipeline)
            enc.setDepthStencilState(depthReadOnly)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 2)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.drawIndexedPrimitives(type: .line, indexCount: edgeCount, indexType: .uint16, indexBuffer: edges, indexBufferOffset: 0)
        }
    }

    var clearColor: MTLClearColor {
        MTLClearColor(red: Double(background.x), green: Double(background.y), blue: Double(background.z), alpha: 1)
    }

    // MARK: picking

    /// Vertex closest to a point given in view points (origin top-left), or nil when
    /// nothing is near enough. Same rule as Renderer.pickVertex in the original.
    func pickVertex(system: System<Float>, x: Double, y: Double, width: Double, height: Double, radius: Double = 26) -> Int? {
        let m = viewProj
        var best: Int? = nil
        var bestD2 = radius * radius, bestDepth = Double.infinity
        for i in 0..<system.numVertices {
            let p = SIMD4<Float>(system.pos[i * 3], system.pos[i * 3 + 1], system.pos[i * 3 + 2], 1)
            let c = m * p
            let cw = Double(c.w)
            if cw <= 0 { continue }
            let dx = (Double(c.x) / cw * 0.5 + 0.5) * width - x
            let dy = (0.5 - Double(c.y) / cw * 0.5) * height - y
            let d2 = dx * dx + dy * dy
            if d2 < bestD2 || (d2 < bestD2 * 4 && cw < bestDepth - 0.2) {
                if d2 > radius * radius { continue }
                best = i; bestD2 = min(bestD2, d2); bestDepth = cw
            }
        }
        return best
    }

    // MARK: offscreen

    /// Renders one frame into a CGImage without any window.
    func renderImage(system: System<Float>, camera: OrbitCamera, aMin: Double, width: Int, height: Int) -> CGImage? {
        func tex(_ fmt: MTLPixelFormat, samples: Int, usage: MTLTextureUsage, storage: MTLStorageMode) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: width, height: height, mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = usage
            d.storageMode = storage
            return device.makeTexture(descriptor: d)!
        }
        let msaa = tex(Renderer.colorFormat, samples: Renderer.sampleCount, usage: .renderTarget, storage: .private)
        let depth = tex(Renderer.depthFormat, samples: Renderer.sampleCount, usage: .renderTarget, storage: .private)
        let resolve = tex(Renderer.colorFormat, samples: 1, usage: [.renderTarget, .shaderRead], storage: .shared)
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = msaa
        rp.colorAttachments[0].resolveTexture = resolve
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .multisampleResolve
        rp.colorAttachments[0].clearColor = clearColor
        rp.depthAttachment.texture = depth
        rp.depthAttachment.clearDepth = 1
        rp.depthAttachment.storeAction = .dontCare
        rp.stencilAttachment.texture = depth
        rp.stencilAttachment.clearStencil = 0
        rp.stencilAttachment.storeAction = .dontCare
        let cb = queue.makeCommandBuffer()!
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        encode(enc, system: system, camera: camera, aMin: aMin, size: CGSize(width: width, height: height))
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        resolve.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        // BGRA -> RGBA
        for i in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(i, i + 2) }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

func writePNG(_ image: CGImage, to path: String) throws {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "algovivo3d", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot write \(path)"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "algovivo3d", code: 2, userInfo: [NSLocalizedDescriptionKey: "cannot write \(path)"])
    }
}
