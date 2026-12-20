import SwiftUI
import Metal
import MetalKit
import simd

/// Normalized GPU instance payload matching `SegmentBlockInstance` in `MemoryMapShaders.metal`.
private struct SegmentBlockInstance {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>
    var color: SIMD4<Float>
    var flags: Float
    var _pad0: Float = 0
    var _pad1: Float = 0
    var _pad2: Float = 0
}

private struct MapUniforms {
    var viewportSize: SIMD2<Float>
    var time: Float
    var _pad: Float = 0
}

/// Pure value model passed to the Metal renderer (Sendable for Swift 5.10 strict concurrency).
public struct MemoryMapBlock: Sendable, Hashable {
    public let name: String
    public let sizeBytes: UInt64
    public let prot: UInt32
    public let isJIT: Bool

    public init(name: String, sizeBytes: UInt64, prot: UInt32, isJIT: Bool) {
        self.name = name
        self.sizeBytes = sizeBytes
        self.prot = prot
        self.isJIT = isJIT
    }

    public init(region: MemoryRegionSnapshot) {
        self.name = region.name
        self.sizeBytes = region.size
        self.prot = region.protectionMask
        self.isJIT = region.isJITExecutable
    }

    public init(segment: MachOSegmentSummary) {
        self.name = segment.name
        self.sizeBytes = segment.vmsize
        self.prot = segment.initprot
        self.isJIT = false
    }
}

/// 120Hz ProMotion Metal-accelerated Mach-O segment & StikJIT memory map strip.
public struct MetalMemoryMapView: View {
    @Environment(\.scenePhase) private var scenePhase
    public let blocks: [MemoryMapBlock]

    public init(blocks: [MemoryMapBlock]) {
        self.blocks = blocks
    }

    public init(regions: [MemoryRegionSnapshot]) {
        self.blocks = regions.map(MemoryMapBlock.init(region:))
    }

    public init(segments: [MachOSegmentSummary]) {
        self.blocks = segments.map(MemoryMapBlock.init(segment:))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if MTLCreateSystemDefaultDevice() != nil {
                MetalMemoryMapCanvas(
                    blocks: blocks,
                    isSceneActive: scenePhase == .active
                )
                .frame(height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
            } else {
                fallbackBar
            }

            HStack(spacing: 12) {
                legendDot(color: .cyan, label: "R-X __TEXT")
                legendDot(color: .green, label: "RW- __DATA")
                legendDot(color: .orange, label: "StikJIT RX")
                legendDot(color: .secondary, label: "R-- Meta")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mach-O virtual memory map with \(blocks.count) mapped regions")
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
        }
    }

    private var fallbackBar: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, blk in
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Self.swiftUIColor(for: blk))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: geo.size.width, height: 44)
        }
        .frame(height: 44)
    }

    private static func swiftUIColor(for blk: MemoryMapBlock) -> Color {
        if blk.isJIT { return .orange }
        if (blk.prot & 4) != 0 { return .cyan }
        if (blk.prot & 2) != 0 { return .green }
        return .secondary
    }
}

#if canImport(UIKit)
private struct MetalMemoryMapCanvas: UIViewRepresentable {
    let blocks: [MemoryMapBlock]
    let isSceneActive: Bool

    func makeCoordinator() -> MetalMemoryMapRenderer {
        MetalMemoryMapRenderer()
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.backgroundColor = UIColor.secondarySystemGroupedBackground
        view.isOpaque = false
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .invalid
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 120

        if let device = MTLCreateSystemDefaultDevice() {
            view.device = device
            context.coordinator.configure(device: device, pixelFormat: view.colorPixelFormat)
            view.delegate = context.coordinator
        }
        context.coordinator.updateBlocks(blocks)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        let hasJIT = blocks.contains(where: \.isJIT)
        // Pause when backgrounded to prevent iOS Metal background fault, and only animate continuously when JIT shimmer is active.
        uiView.isPaused = !isSceneActive || !hasJIT
        uiView.enableSetNeedsDisplay = !hasJIT
        context.coordinator.updateBlocks(blocks)
        if isSceneActive && !hasJIT {
            uiView.setNeedsDisplay()
        }
    }
}

private final class MetalMemoryMapRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var instances: [SegmentBlockInstance] = []
    private var startTime: CFTimeInterval = CFAbsoluteTimeGetCurrent()

    func configure(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        guard let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vert = library.makeFunction(name: "memoryMapVertex"),
              let frag = library.makeFunction(name: "memoryMapFragment")
        else { return }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vert
        desc.fragmentFunction = frag
        desc.colorAttachments[0].pixelFormat = pixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha

        guard let pso = try? device.makeRenderPipelineState(descriptor: desc) else { return }

        lock.lock()
        self.device = device
        self.commandQueue = queue
        self.pipelineState = pso
        lock.unlock()
    }

    func updateBlocks(_ blocks: [MemoryMapBlock]) {
        // Use log2-weighted widths so both 16KB headers and multi-MB __TEXT segments remain legible.
        let weights: [Double] = blocks.map { blk in
            max(log2(Double(max(blk.sizeBytes, 4096))), 12.0)
        }
        let totalWeight = max(weights.reduce(0, +), 1.0)
        let gap: Float = 0.008
        let usableWidth = max(1.0 - gap * Float(max(blocks.count - 1, 0)), 0.1)

        var built: [SegmentBlockInstance] = []
        built.reserveCapacity(blocks.count)
        var cursorX: Float = 0.0

        for (index, blk) in blocks.enumerated() {
            let w = Float(weights[index] / totalWeight) * usableWidth
            let color: SIMD4<Float>
            var flags: Float = 0

            if blk.isJIT {
                color = SIMD4<Float>(0.96, 0.56, 0.14, 0.95)
                flags = 1.0
            } else if (blk.prot & 4) != 0 {
                color = SIMD4<Float>(0.16, 0.72, 0.96, 0.92)
                flags = 2.0
            } else if (blk.prot & 2) != 0 {
                color = SIMD4<Float>(0.22, 0.78, 0.46, 0.90)
            } else {
                color = SIMD4<Float>(0.48, 0.54, 0.64, 0.85)
            }

            built.append(SegmentBlockInstance(
                origin: SIMD2<Float>(cursorX, 0.08),
                size: SIMD2<Float>(max(w, 0.012), 0.84),
                color: color,
                flags: flags
            ))
            cursorX += w + gap
        }

        lock.lock()
        self.instances = built
        lock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let size = view.drawableSize
        guard size.width > 0 && size.height > 0 else { return }

        lock.lock()
        let dev = self.device
        let queue = self.commandQueue
        let pso = self.pipelineState
        let currentInstances = self.instances
        lock.unlock()

        guard let queue,
              let pso,
              let commandBuffer = queue.makeCommandBuffer(),
              let drawable = view.currentDrawable,
              let passDesc = view.currentRenderPassDescriptor
        else { return }

        passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 1.0)
        passDesc.colorAttachments[0].loadAction = .clear

        if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: passDesc) {
            if !currentInstances.isEmpty {
                var uniforms = MapUniforms(
                    viewportSize: SIMD2<Float>(Float(size.width), Float(size.height)),
                    time: Float(CFAbsoluteTimeGetCurrent() - startTime)
                )
                enc.setRenderPipelineState(pso)
                var didBindInstances = false
                var overflowBuffer: MTLBuffer?
                currentInstances.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.baseAddress else { return }
                    if rawBuf.count <= 4096 {
                        enc.setVertexBytes(base, length: rawBuf.count, index: 0)
                        didBindInstances = true
                    } else if let dev,
                              let buf = dev.makeBuffer(bytes: base, length: rawBuf.count, options: .storageModeShared) {
                        overflowBuffer = buf
                        enc.setVertexBuffer(buf, offset: 0, index: 0)
                        didBindInstances = true
                    }
                }
                if didBindInstances {
                    enc.setVertexBytes(&uniforms, length: MemoryLayout<MapUniforms>.stride, index: 1)
                    enc.drawPrimitives(
                        type: .triangle,
                        vertexStart: 0,
                        vertexCount: 6,
                        instanceCount: currentInstances.count
                    )
                }
                _ = overflowBuffer
            }
            enc.endEncoding()
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
#endif
