import SwiftUI
import UIKit
import Metal
import MetalKit
import QuartzCore
import CoreGraphics

/// SwiftUI host for the preview. The MTKView runs its own display link and asks the renderer to draw
/// the latest frame on every refresh.
struct PreviewView: UIViewRepresentable {
    let renderer: FrameRenderer
    /// Called once with the Metal layer the preview is drawn in (the capture engine uses it to track rotation).
    var onLayerReady: (@MainActor (CALayer) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(renderer: renderer)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = FrameRenderer.previewPixelFormat
        view.framebufferOnly = true
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 60
        view.autoResizeDrawable = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isOpaque = true
        view.backgroundColor = .black
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        }
        view.delegate = context.coordinator
        onLayerReady?(view.layer)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        if context.coordinator.renderer !== renderer {
            context.coordinator.renderer = renderer
            uiView.device = renderer.device
        }
    }

    static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        uiView.isPaused = true
        uiView.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        var renderer: FrameRenderer

        init(renderer: FrameRenderer) {
            self.renderer = renderer
            super.init()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            // The renderer reads the drawable size on every draw.
        }

        func draw(in view: MTKView) {
            renderer.drawPreview(in: view)
        }
    }
}
