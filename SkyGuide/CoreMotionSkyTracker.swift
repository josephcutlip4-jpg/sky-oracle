import Foundation
import CoreMotion
import CoreLocation
import QuartzCore
import simd

final class CoreMotionSkyTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let motion = CMMotionManager()
    private let location = CLLocationManager()
    private var lastHudPublish: TimeInterval = 0
    private var hasMotionSeed: Bool = false

    @Published var latitude: Double = 41.4756
    @Published var longitude: Double = -81.8393
    @Published var azimuthDeg: Double = 180.0
    @Published var elevationDeg: Double = 32.0
    @Published var compassTracking: Bool = true
    @Published var referenceFrameLabel: String = "True North (CoreMotion)"
    @Published var locationStatusLabel: String = "Locating GPS..."
    @Published var usingLiveGPS: Bool = true
    @Published var manualAzOffsetDeg: Double = 0.0

    var camFwd: SIMD3<Float> = SIMD3<Float>(0, 1, 0)
    var camRight: SIMD3<Float> = SIMD3<Float>(1, 0, 0)
    var camUp: SIMD3<Float> = SIMD3<Float>(0, 0, 1)

    override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyHundredMeters
        location.distanceFilter = 50
        handleAuthorization(location.authorizationStatus)
        startMotion()
    }

    func requestLiveGPS() {
        usingLiveGPS = true
        locationStatusLabel = "Locating GPS..."
        handleAuthorization(location.authorizationStatus)
    }

    func setManualLocation(lat: Double, lon: Double, label: String) {
        usingLiveGPS = false
        latitude = lat
        longitude = lon
        locationStatusLabel = "\(label) (\(String(format: "%.2f, %.2f", lat, lon)))"
    }

    func toggleCompassTracking() {
        compassTracking.toggle()
        if compassTracking {
            manualAzOffsetDeg = 0.0
            hasMotionSeed = false
            if !motion.isDeviceMotionActive {
                startMotion()
            }
        }
    }

    private func handleAuthorization(_ status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined:
            locationStatusLabel = "Awaiting GPS Permission"
            location.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            location.startUpdatingLocation()
            if CLLocationManager.headingAvailable() {
                location.startUpdatingHeading()
            }
            restartMotionForTrueNorth()
        case .denied, .restricted:
            locationStatusLabel = "GPS Denied (Settings → Privacy)"
        @unknown default:
            break
        }
    }

    private func restartMotionForTrueNorth() {
        if motion.isDeviceMotionActive {
            motion.stopDeviceMotionUpdates()
        }
        hasMotionSeed = false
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
            referenceFrameLabel = "True North"
        } else if avail.contains(.xMagneticNorthZVertical) {
            frame = .xMagneticNorthZVertical
            referenceFrameLabel = "Magnetic North"
        } else {
            frame = .xArbitraryCorrectedZVertical
            referenceFrameLabel = "Gyro Only"
        }

        motion.deviceMotionUpdateInterval = 1.0 / 60.0
        motion.showsDeviceMovementDisplay = true
        motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] data, _ in
            guard let self = self, self.compassTracking, let dm = data else { return }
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

            if abs(self.manualAzOffsetDeg) > 0.01 {
                let rad = Float(self.manualAzOffsetDeg * .pi / 180.0)
                let c = cos(rad), s = sin(rad)
                func rotZ(_ v: SIMD3<Float>) -> SIMD3<Float> {
                    SIMD3<Float>(v.x * c + v.y * s, -v.x * s + v.y * c, v.z)
                }
                f = rotZ(f); r = rotZ(r); u = rotZ(u)
            }

            if self.hasMotionSeed {
                let a: Float = 0.24
                let sf = simd_normalize(self.camFwd * (1 - a) + f * a)
                let su = simd_normalize(self.camUp * (1 - a) + u * a)
                let sr = simd_normalize(simd_cross(sf, su))
                let orthoU = simd_normalize(simd_cross(sr, sf))
                self.camFwd = sf; self.camRight = sr; self.camUp = orthoU
            } else {
                self.camFwd = f; self.camRight = r; self.camUp = u
                self.hasMotionSeed = true
            }

            let now = CACurrentMediaTime()
            if now - self.lastHudPublish >= 0.10 {
                self.lastHudPublish = now
                let curF = self.camFwd
                self.azimuthDeg = (atan2(Double(curF.x), Double(curF.y)) * 180.0 / .pi + 360.0)
                    .truncatingRemainder(dividingBy: 360.0)
                self.elevationDeg = asin(max(-1.0, min(1.0, Double(curF.z)))) * 180.0 / .pi
            }
        }
    }

    func updateManualCamera(azDeg: Double, elDeg: Double) {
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

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        handleAuthorization(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard usingLiveGPS, let loc = locations.last else { return }
        DispatchQueue.main.async {
            self.latitude = loc.coordinate.latitude
            self.longitude = loc.coordinate.longitude
            let latDir = self.latitude >= 0 ? "N" : "S"
            let lonDir = self.longitude >= 0 ? "E" : "W"
            self.locationStatusLabel = String(
                format: "Live GPS · %.2f°%@, %.2f°%@",
                abs(self.latitude), latDir, abs(self.longitude), lonDir
            )
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DispatchQueue.main.async {
            if self.usingLiveGPS && self.locationStatusLabel == "Locating GPS..." {
                self.locationStatusLabel = "GPS Signal Weak (Retry in Prefs)"
            }
        }
    }
}
