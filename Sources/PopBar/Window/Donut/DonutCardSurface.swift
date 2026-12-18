import AppKit
import MetalKit
import SwiftUI

/// The clipboard card's surface over the 3D ring: a flat slab with a rounded
/// rim, lit by the ring's own shading (`donutCardFragment` in
/// DonutShaders.metal: the same light, reflections, base colour and alpha as
/// `donutFragment`), with the same soft shadow on the page around it.
///
/// It sits on the same system glass the ring sits on, and the card's text sits
/// on top of it — the ring's three layers, in the same order.
///
/// The card does not move, so it is drawn once per size, not per frame.
struct DonutCardSurface: NSViewRepresentable {
    let cornerRadius: CGFloat
    /// Room left around the slab for its shadow.
    let margin: CGFloat
    /// What the shadow falls on: darker on a dark page, as for the ring.
    let pageDark: Bool

    func makeCoordinator() -> Renderer { Renderer() }

    func makeNSView(context: Context) -> MTKView {
        let r = context.coordinator
        let v = MTKView(frame: .zero, device: r.device)
        v.colorPixelFormat = .bgra8Unorm
        v.framebufferOnly = true
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        v.isPaused = true
        v.enableSetNeedsDisplay = true   // drawn when the size or the settings change
        v.autoResizeDrawable = true
        v.wantsLayer = true
        v.layer?.isOpaque = false
        if let ml = v.layer as? CAMetalLayer {
            ml.isOpaque = false
            ml.colorspace = CGColorSpace(name: CGColorSpace.sRGB)   // as the ring: the shader writes sRGB
        }
        v.delegate = r
        return v
    }

    func updateNSView(_ v: MTKView, context: Context) {
        let r = context.coordinator
        r.cornerRadius = cornerRadius
        r.margin = margin
        r.pageDark = pageDark
        v.needsDisplay = true
    }

    final class Renderer: NSObject, MTKViewDelegate {
        static let built: (device: MTLDevice, pipeline: MTLRenderPipelineState)? = {
            guard let device = DonutRenderer.shared?.device ?? MTLCreateSystemDefaultDevice(),
                  let lib = device.makeDefaultLibrary(),
                  let vf = lib.makeFunction(name: "donutVertex"),
                  let ff = lib.makeFunction(name: "donutCardFragment") else { return nil }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = vf
            d.fragmentFunction = ff
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            guard let p = try? device.makeRenderPipelineState(descriptor: d) else { return nil }
            return (device, p)
        }()

        let device = Renderer.built?.device
        private let queue = Renderer.built?.device.makeCommandQueue()
        var cornerRadius: CGFloat = 12
        var margin: CGFloat = 16
        var pageDark = false
        /// The rim's width: how far in from the edge the slab starts to curve away.
        private let bevel: Float = 10

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.needsDisplay = true }

        func draw(in view: MTKView) {
            guard let pipeline = Self.built?.pipeline, let queue,
                  view.drawableSize.width > 0, view.bounds.width > 0,
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass)
            else { return }
            typealias U = DonutUniform
            var u = [Float](repeating: 0, count: U.count)
            let size = view.drawableSize
            u[U.cx] = Float(size.width / 2)
            u[U.cy] = Float(size.height / 2)
            u[U.scale] = Float(size.width / view.bounds.width)
            u[3] = Float(view.bounds.width / 2 - margin)    // C_HW
            u[4] = Float(view.bounds.height / 2 - margin)   // C_HH
            u[5] = Float(cornerRadius)                      // C_RAD
            u[27] = bevel                                   // C_BEVEL
            u[U.P] = Float(DonutMotion.perspective)
            // The ring's own surface is never dark (WheelActionsView.donutVisuals).
            let pal = DonutPalette(dark: false, pageDark: pageDark)
            let lin: (Float) -> Float = { powf($0, 2.2) }
            u[U.dark] = 0
            u[U.base] = lin(pal.base.0); u[U.base + 1] = lin(pal.base.1); u[U.base + 2] = lin(pal.base.2)
            u[U.baseA] = pal.baseAlpha
            u[U.accent] = lin(pal.accent.0); u[U.accent + 1] = lin(pal.accent.1); u[U.accent + 2] = lin(pal.accent.2)
            u[U.tint] = pal.tint
            u[U.shadow] = pal.shadow
            u[U.reach] = Float(max(4, margin - 2))
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<Float>.stride * u.count, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            cmd.present(drawable)
            cmd.commit()
        }
    }
}
