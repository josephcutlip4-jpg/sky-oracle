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
    @Published var usingLiveGPS: Bool = false
    @Published var locationStatusLabel: String = "Default (OH)"
    @Published var referenceFrameLabel: String = "CoreMotion True North"

    // 2-axis optical-inertial calibration offsets (locked to Moon at night / Sun by day)
    @Published var manualAzOffsetDeg: Double = 0.0
    @Published var manualElOffsetDeg: Double = 0.0
    @Published var angularSpeedDegPerSec: Double = 0.0

    var camFwd: SIMD3<Float> = SIMD3<Float>(0, 1, 0)
    var camRight: SIMD3<Float> = SIMD3<Float>(1, 0, 0)
    var camUp: SIMD3<Float> = SIMD3<Float>(0, 0, 1)

    private var hasMotionSeed: Bool = false

    override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyHundredMeters
        requestLiveGPS()
        startMotion()
    }

    func requestLiveGPS() {
        let status = location.authorizationStatus
        switch status {
        case .notDetermined:
            locationStatusLabel = "Requesting GPS..."
            location.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            locationStatusLabel = "Locating..."
            location.startUpdatingLocation()
            location.requestLocation()
        case .denied, .restricted:
            usingLiveGPS = false
            locationStatusLabel = "GPS Off (Manual)"
        @unknown default:
            location.requestWhenInUseAuthorization()
        }
    }

    func setManualLocation(lat: Double, lon: Double, label: String) {
        latitude = lat
        longitude = lon
        usingLiveGPS = false
        locationStatusLabel = label
    }

    func toggleCompassTracking() {
        compassTracking.toggle()
        if compassTracking {
            hasMotionSeed = false
            if !motion.isDeviceMotionActive {
                startMotion()
            }
        }
    }

    func resetOpticalOffsets() {
        manualAzOffsetDeg = 0.0
        manualElOffsetDeg = 0.0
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

            let rr = dm.rotationRate
            let radPerSec = sqrt(rr.x * rr.x + rr.y * rr.y + rr.z * rr.z)
            self.angularSpeedDegPerSec = radPerSec * 180.0 / Double.pi

            // CMRotationMatrix transforms Reference -> Device, so device axes in Reference
            // frame are the ROWS (transpose R^T), NOT the columns!
            let m = dm.attitude.rotationMatrix
            let rightRef = SIMD3<Float>(Float(m.m11), Float(m.m12), Float(m.m13))
            let upRef    = SIMD3<Float>(Float(m.m21), Float(m.m22), Float(m.m23))
            let fwdRef   = SIMD3<Float>(Float(-m.m31), Float(-m.m32), Float(-m.m33))

            func nwuToEnu(_ v: SIMD3<Float>) -> SIMD3<Float> {
                simd_normalize(SIMD3<Float>(-v.y, v.x, v.z))
            }

            var f = nwuToEnu(fwdRef)
            var r = nwuToEnu(rightRef)
            var u = nwuToEnu(upRef)

            // 1. Apply azimuth (heading) calibration around world zenith Z
            if abs(self.manualAzOffsetDeg) > 0.01 {
                let rad = Float(self.manualAzOffsetDeg * Double.pi / 180.0)
                let c = cos(rad), s = sin(rad)
                func rotZ(_ v: SIMD3<Float>) -> SIMD3<Float> {
                    SIMD3<Float>(v.x * c + v.y * s, -v.x * s + v.y * c, v.z)
                }
                f = rotZ(f); r = rotZ(r); u = rotZ(u)
            }

            // 2. Apply elevation (pitch) calibration around local camera right axis
            if abs(self.manualElOffsetDeg) > 0.01 {
                let rad = Float(self.manualElOffsetDeg * Double.pi / 180.0)
                let c = cos(rad), s = sin(rad)
                let newF = simd_normalize(f * c + u * s)
                let newU = simd_normalize(-f * s + u * c)
                f = newF
                u = newU
            }

            self.camFwd = f
            self.camRight = r
            self.camUp = u
            self.hasMotionSeed = true
            self.azimuthDeg = (atan2(Double(f.x), Double(f.y)) * 180.0 / Double.pi + 360.0).truncatingRemainder(dividingBy: 360.0)
            self.elevationDeg = asin(max(-1.0, min(1.0, Double(f.z)))) * 180.0 / Double.pi
        }
    }

    func updateManualCamera(azDeg: Double, elDeg: Double) {
        self.azimuthDeg = (azDeg.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
        self.elevationDeg = max(-85.0, min(89.0, elDeg))
        let a = Float(self.azimuthDeg * Double.pi / 180.0)
        let e = Float(self.elevationDeg * Double.pi / 180.0)
        let ce = cos(e)
        let fwd = SIMD3<Float>(ce * sin(a), ce * cos(a), sin(e))
        let right = simd_normalize(SIMD3<Float>(cos(a), -sin(a), 0))
        let up = simd_cross(right, fwd)
        self.camFwd = fwd
        self.camRight = right
        self.camUp = up
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            locationStatusLabel = "Locating..."
            manager.startUpdatingLocation()
            manager.requestLocation()
        } else if status == .denied || status == .restricted {
            usingLiveGPS = false
            locationStatusLabel = "GPS Off (Manual)"
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        latitude = loc.coordinate.latitude
        longitude = loc.coordinate.longitude
        usingLiveGPS = true
        locationStatusLabel = String(format: "%.2f°, %.2f°", latitude, longitude)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if !usingLiveGPS {
            locationStatusLabel = "Default (OH)"
        }
    }
}
