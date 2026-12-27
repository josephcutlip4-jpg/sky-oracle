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
    private var videoDevice: AVCaptureDevice?
    private var reportedFov = false
    var onOpticalFovDetected: ((Float) -> Void)?

    func setRunning(_ shouldRun: Bool, viewSize: CGSize) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if shouldRun {
                let status = AVCaptureDevice.authorizationStatus(for: .video)
                if status == .notDetermined {
                    AVCaptureDevice.requestAccess(for: .video) { granted in
                        if granted { self.setRunning(true, viewSize: viewSize) }
                    }
                    return
                }
                guard status == .authorized else { return }
                if !self.configured {
                    self.configureSession(viewSize: viewSize)
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                self.reportOpticalFovIfNeeded(viewSize: viewSize)
            } else {
                if self.session.isRunning {
                    self.session.stopRunning()
                }
            }
        }
    }

    func setZoomFactor(_ factor: CGFloat) {
        queue.async { [weak self] in
            guard let device = self?.videoDevice else { return }
            let clamped = max(1.0, min(factor, min(5.0, device.activeFormat.videoMaxZoomFactor)))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clamped
                device.unlockForConfiguration()
            } catch {
                // Ignore transient zoom lock errors
            }
        }
    }

    private func configureSession(viewSize: CGSize) {
        session.beginConfiguration()
        session.sessionPreset = .high
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
            self.videoDevice = device
        }
        session.commitConfiguration()
        configured = true
        reportOpticalFovIfNeeded(viewSize: viewSize)
    }

    private func reportOpticalFovIfNeeded(viewSize: CGSize) {
        guard !reportedFov, let device = videoDevice, viewSize.width > 10, viewSize.height > 10 else { return }
        let longAxisFovDeg = Double(device.activeFormat.videoFieldOfView)
        guard longAxisFovDeg > 20.0 && longAxisFovDeg < 130.0 else { return }
        // In portrait with resizeAspectFill, the sensor long axis fills screen height and crops width
        let shortSide = Double(min(viewSize.width, viewSize.height))
        let longSide = Double(max(viewSize.width, viewSize.height))
        let halfLongRad = (longAxisFovDeg * 0.5) * Double.pi / 180.0
        let croppedHorizRad = 2.0 * atan(tan(halfLongRad) * (shortSide / longSide))
        let croppedHorizDeg = Float(max(26.0, min(68.0, croppedHorizRad * 180.0 / Double.pi)))
        reportedFov = true
        DispatchQueue.main.async { [weak self] in
            self?.onOpticalFovDetected?(croppedHorizDeg)
        }
    }
}

struct ARCameraView: UIViewRepresentable {
    var isActive: Bool
    var zoomFactor: CGFloat = 1.0
    var onOpticalFovDetected: ((Float) -> Void)? = nil

    func makeCoordinator() -> ARCameraController { ARCameraController() }

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = context.coordinator.session
        view.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.onOpticalFovDetected = onOpticalFovDetected
        let screenSize = UIScreen.main.bounds.size
        context.coordinator.setRunning(isActive, viewSize: screenSize)
        context.coordinator.setZoomFactor(zoomFactor)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {
        context.coordinator.onOpticalFovDetected = onOpticalFovDetected
        let size = uiView.bounds.size.width > 10 ? uiView.bounds.size : UIScreen.main.bounds.size
        context.coordinator.setRunning(isActive, viewSize: size)
        context.coordinator.setZoomFactor(zoomFactor)
    }

    static func dismantleUIView(_ uiView: CameraPreviewUIView, coordinator: ARCameraController) {
        coordinator.setRunning(false, viewSize: .zero)
    }
}
