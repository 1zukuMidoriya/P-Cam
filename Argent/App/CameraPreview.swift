import SwiftUI
import UIKit
import AVFoundation

/// The live picture. Normally the Metal preview (with looks and monitoring tools); in ProRes RAW mode the
/// system's own preview layer, because those frames are raw sensor data the app does not process.
struct CameraPreview: View {
    let model: CameraModel

    var body: some View {
        if model.usesSystemPreview {
            SystemPreviewView(engine: model.engine, lensID: model.lensID)
        } else if let renderer = model.renderer {
            let engine = model.engine
            PreviewView(renderer: renderer, onLayerReady: { layer in
                engine.attachPreviewLayer(layer)
            })
        } else {
            Color.black
        }
    }
}

/// Hosts an `AVCaptureVideoPreviewLayer` and keeps it level with the horizon.
struct SystemPreviewView: UIViewRepresentable {
    let engine: CaptureEngine
    /// The lens in use; the rotation tracking is rebuilt when it changes.
    let lensID: String?

    final class Coordinator {
        var followedLensID: String?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PreviewLayerView {
        let view = PreviewLayerView()
        view.backgroundColor = .black
        view.previewLayer.videoGravity = .resizeAspect
        view.previewLayer.session = engine.session
        context.coordinator.followedLensID = lensID
        follow(in: view)
        return view
    }

    func updateUIView(_ uiView: PreviewLayerView, context: Context) {
        guard context.coordinator.followedLensID != lensID else { return }
        context.coordinator.followedLensID = lensID
        follow(in: uiView)
    }

    private func follow(in view: PreviewLayerView) {
        engine.currentDevice { [weak view] device in
            guard let view, let device else { return }
            view.follow(device)
        }
    }

    static func dismantleUIView(_ uiView: PreviewLayerView, coordinator: Coordinator) {
        uiView.stopFollowing()
        uiView.previewLayer.session = nil
    }

    final class PreviewLayerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer {
            // The layer class is fixed above, so this cast cannot fail.
            layer as! AVCaptureVideoPreviewLayer
        }

        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?

        func follow(_ device: AVCaptureDevice) {
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            self.coordinator = coordinator
            observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview,
                                              options: [.initial, .new]) { [weak self] object, _ in
                let angle = object.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async {
                    guard let connection = self?.previewLayer.connection,
                          connection.isVideoRotationAngleSupported(angle) else { return }
                    connection.videoRotationAngle = angle
                }
            }
        }

        func stopFollowing() {
            observation = nil
            coordinator = nil
        }
    }
}
