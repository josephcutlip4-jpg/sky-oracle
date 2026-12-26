import Foundation
import CoreMotion
import CoreLocation
import simd

final class CoreMotionSkyTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let motion = CMMotionManager()
    private let location = CLLocationManager()

    @Published var latitude: Double = 41.4756
    @Published var longitude: Double = -81.8393
    @Published var azimuthDeg: Double = 180.0
    @Published var elevationDeg: Double = 32.0
    @Published var compassTracking: Bool = true
    @Published var referenceFrameLabel: String = "True North (CoreMotion)"
    @Published var manualAzOffsetDeg: Double = 0.0

    var camFwd: SIMD3<Float> = SIMD3<Float>(0, 1, 0)
    var camRight: SIMD3<Float> = SIMD3<Float>(1, 0, 0)
    var camUp: SIMD3<Float> = SIMD3<Float>(0, 0, 1)

    private var hasSmoothInit = false
    private var lastHudPublish: TimeInterval = 0

    override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyHundredMeters
        location.requestWhenInUseAuthorization()
        location.startUpdatingLocation()
        startMotion()
    }

    func startMotion() {
        guard motion.isDeviceMotionAvailable else {
            referenceFrameLabel = "Drag Mode"
            compassTracking = false
            return
        }
        let avail = CMMotionManager.availableAttitudeReferenceFrames()
        let frame: CMAttitudeReferenceFrame
        if avail.contains(.xTrueNorthZVertical) {
            frame = .xTrueNorthZVertical
            referenceFrameLabel = "True North (CoreMotion)"
        } else if avail.contains(.xMagneticNorthZVertical) {
            frame = .xMagneticNorthZVertical
            referenceFrameLabel = "Magnetic North (CoreMotion)"
        } else {
            frame = .xArbitraryCorrectedZVertical
            referenceFrameLabel = "Gyro Only"
        }

        motion.deviceMotionUpdateInterval = 1.0 / 60.0
        motion.showsDeviceMovementDisplay = true
        motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] data, _ in
            guard let self = self, self.compassTracking, let dm = data else { return }
            let m = dm.attitude.rotationMatrix

            // Apple CMRotationMatrix transforms Ref -> Device, so device axes in Reference (NWU) frame are the ROWS:
            let rightNWU = SIMD3<Float>(Float(m.m11), Float(m.m12), Float(m.m13))
            let upNWU    = SIMD3<Float>(Float(m.m21), Float(m.m22), Float(m.m23))
            let fwdNWU   = SIMD3<Float>(Float(-m.m31), Float(-m.m32), Float(-m.m33))

            // Convert Apple NWU (X=North, Y=West, Z=Up) -> Astronomical ENU (X=East, Y=North, Z=Up)
            func nwuToEnu(_ v: SIMD3<Float>) -> SIMD3<Float> {
                simd_normalize(SIMD3<Float>(-v.y, v.x, v.z))
            }

            var f = nwuToEnu(fwdNWU)
            var r = nwuToEnu(rightNWU)
            var u = nwuToEnu(upNWU)

            if abs(self.manualAzOffsetDeg) > 0.01 {
                let rad = Float(self.manualAzOffsetDeg * .pi / 180.0)
                let c = cos(rad), s = sin(rad)
                func rotZ(_ v: SIMD3<Float>) -> SIMD3<Float> {
                    SIMD3<Float>(v.x * c + v.y * s, -v.x * s + v.y * c, v.z)
                }
                f = rotZ(f); r = rotZ(r); u = rotZ(u)
            }

            // Silky-smooth orthonormal low-pass filter to remove hand tremor at 60Hz
            if !self.hasSmoothInit {
                self.camFwd = f; self.camRight = r; self.camUp = u
                self.hasSmoothInit = true
            } else {
                let a: Float = 0.24
                let sf = simd_normalize(self.camFwd * (1 - a) + f * a)
                let suRaw = simd_normalize(self.camUp * (1 - a) + u * a)
                let sr = simd_normalize(simd_cross(sf, suRaw))
                let su = simd_normalize(simd_cross(sr, sf))
                self.camFwd = sf
                self.camRight = sr
                self.camUp = su
            }

            // Throttle HUD text updates to 10Hz so SwiftUI doesn't stutter at 60Hz
            let now = Date().timeIntervalSince1970
            if now - self.lastHudPublish > 0.10 {
                self.lastHudPublish = now
                self.azimuthDeg = (atan2(Double(self.camFwd.x), Double(self.camFwd.y)) * 180.0 / .pi + 360.0).truncatingRemainder(dividingBy: 360.0)
                self.elevationDeg = asin(max(-1.0, min(1.0, Double(self.camFwd.z)))) * 180.0 / .pi
            }
        }
    }

    func updateManualCamera(azDeg: Double, elDeg: Double) {
        self.hasSmoothInit = false
        self.azimuthDeg = (azDeg.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
        self.elevationDeg = max(-85.0, min(89.0, elDeg))
        let a = Float(self.azimuthDeg * .pi / 180.0)
        let e = Float(self.elevationDeg * .pi / 180.0)
        let ce = cos(e)
        let fwd = SIMD3<Float>(ce * sin(a), ce * cos(a), sin(e))
        let right = simd_normalize(SIMD3<Float>(cos(a), -sin(a), 0))
        let up = simd_cross(right, fwd)
        self.camFwd = fwd; self.camRight = right; self.camUp = up
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        latitude = loc.coordinate.latitude
        longitude = loc.coordinate.longitude
    }
}
