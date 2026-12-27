import SwiftUI
import AVFoundation

final class CameraPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

final class ARCameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.michaelhihn.skyguide.camera")
    private let videoOutputQueue = DispatchQueue(label: "com.michaelhihn.skyguide.optical", qos: .utility)
    private var configured = false
    private var videoDevice: AVCaptureDevice?
    private var reportedFov = false
    private var lastSampleTime: CFTimeInterval = 0

    weak var previewLayer: AVCaptureVideoPreviewLayer?
    var onOpticalFovDetected: ((Float) -> Void)?
    var onAnchorDetected: ((CGPoint?, Double) -> Void)?

    // Gated optical tracking parameters (updated from SwiftUI on main thread)
    private let lock = NSLock()
    private var _trackingEnabled: Bool = false
    private var _expectedDevicePt: CGPoint? = nil
    private var _gateRadiusDevice: CGFloat = 0.20
    private var _isSunTarget: Bool = false

    func updateOpticalGate(enabled: Bool, expectedScreenPt: CGPoint?, gateRadiusPts: CGFloat, viewSize: CGSize, isSun: Bool) {
        var devPt: CGPoint? = nil
        var devRad: CGFloat = 0.22
        if enabled, let sp = expectedScreenPt, let layer = previewLayer, viewSize.width > 10, viewSize.height > 10 {
            devPt = layer.captureDevicePointConverted(fromLayerPoint: sp)
            devRad = max(0.08, min(0.45, gateRadiusPts / max(viewSize.width, viewSize.height) * 1.45))
        }
        lock.lock()
        _trackingEnabled = enabled
        _expectedDevicePt = devPt
        _gateRadiusDevice = devRad
        _isSunTarget = isSun
        lock.unlock()
    }

    func setRunning(_ shouldRun: Bool, viewSize: CGSize) {
        sessionQueue.async { [weak self] in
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
        sessionQueue.async { [weak self] in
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
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: videoOutputQueue)
        if session.canAddOutput(output) {
            session.addOutput(output)
        }
        session.commitConfiguration()
        configured = true
        reportOpticalFovIfNeeded(viewSize: viewSize)
    }

    private func reportOpticalFovIfNeeded(viewSize: CGSize) {
        guard !reportedFov, let device = videoDevice, viewSize.width > 10, viewSize.height > 10 else { return }
        let longAxisFovDeg = Double(device.activeFormat.videoFieldOfView)
        guard longAxisFovDeg > 20.0 && longAxisFovDeg < 130.0 else { return }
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

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        if now - lastSampleTime < 0.14 { return } // ~7 Hz lightweight sampling
        lastSampleTime = now

        lock.lock()
        let enabled = _trackingEnabled
        let expectedDev = _expectedDevicePt
        let gateR = _gateRadiusDevice
        let isSun = _isSunTarget
        lock.unlock()

        guard enabled, let centerDev = expectedDev else { return }
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        guard let basePtr = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0)
        let h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let bytes = basePtr.assumingMemoryBound(to: UInt8.self)

        let cx = max(0, min(w - 1, Int(centerDev.x * CGFloat(w))))
        let cy = max(0, min(h - 1, Int(centerDev.y * CGFloat(h))))
        let rx = max(24, Int(gateR * CGFloat(w)))
        let ry = max(24, Int(gateR * CGFloat(h)))

        let x0 = max(4, cx - rx)
        let x1 = min(w - 5, cx + rx)
        let y0 = max(4, cy - ry)
        let y1 = min(h - 5, cy + ry)
        guard x1 > x0 + 8, y1 > y0 + 8 else { return }

        let step = 4
        var sumLuma: Int = 0
        var sampleCount: Int = 0
        var maxLuma: Int = 0
        var peakX: Int = cx
        var peakY: Int = cy

        // Pass 1: find local background brightness and peak inside the validation gate
        var y = y0
        while y <= y1 {
            let rowPtr = bytes.advanced(by: y * stride)
            var x = x0
            while x <= x1 {
                let v = Int(rowPtr[x])
                sumLuma += v
                sampleCount += 1
                if v > maxLuma {
                    maxLuma = v
                    peakX = x
                    peakY = y
                }
                x += step
            }
            y += step
        }

        guard sampleCount > 0 else { return }
        let meanLuma = Double(sumLuma) / Double(sampleCount)
        let minPeak = isSun ? 235 : 195
        let minContrast = isSun ? 25.0 : 52.0
        guard maxLuma >= minPeak, Double(maxLuma) - meanLuma >= minContrast else {
            DispatchQueue.main.async { [weak self] in
                self?.onAnchorDetected?(nil, 0.0)
            }
            return
        }

        // Pass 2: compute intensity-weighted centroid of the bright disc around the peak
        let thresh = max(minPeak - 25, Int(meanLuma + (Double(maxLuma) - meanLuma) * 0.65))
        let bx0 = max(x0, peakX - 96)
        let bx1 = min(x1, peakX + 96)
        let by0 = max(y0, peakY - 96)
        let by1 = min(y1, peakY + 96)

        var wSum: Double = 0
        var wxSum: Double = 0
        var wySum: Double = 0
        var hotCount: Int = 0
        var totalBoxCount: Int = 0

        y = by0
        while y <= by1 {
            let rowPtr = bytes.advanced(by: y * stride)
            var x = bx0
            while x <= bx1 {
                totalBoxCount += 1
                let v = Int(rowPtr[x])
                if v >= thresh {
                    let wt = Double(v - thresh + 1)
                    wSum += wt
                    wxSum += wt * Double(x)
                    wySum += wt * Double(y)
                    hotCount += 1
                }
                x += 2
            }
            y += 2
        }

        // Reject flat blown-out clouds (>75% of local box saturated) or tiny 1-pixel hot noise
        let fillRatio = totalBoxCount > 0 ? Double(hotCount) / Double(totalBoxCount) : 1.0
        guard hotCount >= 6, fillRatio < (isSun ? 0.82 : 0.65), wSum > 0 else {
            DispatchQueue.main.async { [weak self] in
                self?.onAnchorDetected?(nil, 0.0)
            }
            return
        }

        let devCentroid = CGPoint(x: (wxSum / wSum) / Double(w), y: (wySum / wSum) / Double(h))
        let conf = min(1.0, (Double(maxLuma) - meanLuma) / 140.0)

        DispatchQueue.main.async { [weak self] in
            guard let self = self, let layer = self.previewLayer else { return }
            let screenPt = layer.layerPointConverted(fromCaptureDevicePoint: devCentroid)
            self.onAnchorDetected?(screenPt, conf)
        }
    }
}

struct ARCameraView: UIViewRepresentable {
    var isActive: Bool
    var zoomFactor: CGFloat = 1.0
    var opticalTrackingEnabled: Bool = false
    var expectedAnchorScreenPt: CGPoint? = nil
    var gateRadiusPts: CGFloat = 90.0
    var isSunTarget: Bool = false
    var onOpticalFovDetected: ((Float) -> Void)? = nil
    var onAnchorDetected: ((CGPoint?, Double) -> Void)? = nil

    func makeCoordinator() -> ARCameraController { ARCameraController() }

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = context.coordinator.session
        view.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.previewLayer = view.previewLayer
        context.coordinator.onOpticalFovDetected = onOpticalFovDetected
        context.coordinator.onAnchorDetected = onAnchorDetected
        let screenSize = UIScreen.main.bounds.size
        context.coordinator.setRunning(isActive, viewSize: screenSize)
        context.coordinator.setZoomFactor(zoomFactor)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {
        context.coordinator.previewLayer = uiView.previewLayer
        context.coordinator.onOpticalFovDetected = onOpticalFovDetected
        context.coordinator.onAnchorDetected = onAnchorDetected
        let size = uiView.bounds.size.width > 10 ? uiView.bounds.size : UIScreen.main.bounds.size
        context.coordinator.setRunning(isActive, viewSize: size)
        context.coordinator.setZoomFactor(zoomFactor)
        context.coordinator.updateOpticalGate(
            enabled: isActive && opticalTrackingEnabled,
            expectedScreenPt: expectedAnchorScreenPt,
            gateRadiusPts: gateRadiusPts,
            viewSize: size,
            isSun: isSunTarget
        )
    }

    static func dismantleUIView(_ uiView: CameraPreviewUIView, coordinator: ARCameraController) {
        coordinator.setRunning(false, viewSize: .zero)
    }
}
