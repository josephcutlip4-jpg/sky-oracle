import SwiftUI
import AVFoundation

final class CameraPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

final class ARCameraController {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.michaelhihn.skyguide.camera")
    private var configured = false

    func setRunning(_ shouldRun: Bool) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if shouldRun {
                let status = AVCaptureDevice.authorizationStatus(for: .video)
                if status == .notDetermined {
                    AVCaptureDevice.requestAccess(for: .video) { granted in
                        if granted { self.setRunning(true) }
                    }
                    return
                }
                guard status == .authorized else { return }
                if !self.configured {
                    self.configureSession()
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            } else {
                if self.session.isRunning {
                    self.session.stopRunning()
                }
            }
        }
    }

    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .high
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }
        session.commitConfiguration()
        configured = true
    }
}

struct ARCameraView: UIViewRepresentable {
    var isActive: Bool

    func makeCoordinator() -> ARCameraController { ARCameraController() }

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = context.coordinator.session
        view.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.setRunning(isActive)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {
        context.coordinator.setRunning(isActive)
    }

    static func dismantleUIView(_ uiView: CameraPreviewUIView, coordinator: ARCameraController) {
        coordinator.setRunning(false)
    }
}
