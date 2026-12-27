import SwiftUI
import MetalKit
import CoreLocation
import simd

struct MetalSkyView: UIViewRepresentable {
    @ObservedObject var tracker: CoreMotionSkyTracker
    @Binding var fovDeg: Float
    @Binding var seeThroughGround: Bool
    @Binding var arMode: Bool
    @Binding var loadedStarCount: Int

    func makeCoordinator() -> Coordinator { Coordinator() }
    class Coordinator { var renderer: MetalStarfieldRenderer? }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.isOpaque = false
        view.backgroundColor = .clear
        if let r = MetalStarfieldRenderer(mtkView: view, tracker: tracker) {
            r.seeThroughGround = seeThroughGround
            r.arMode = arMode
            context.coordinator.renderer = r
            DispatchQueue.main.async { self.loadedStarCount = r.starCount }
        }
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.renderer?.fovDeg = fovDeg
        context.coordinator.renderer?.seeThroughGround = seeThroughGround
        context.coordinator.renderer?.arMode = arMode
    }
}

private struct RawConstellationJSON: Decodable {
    let id: String
    let name: String
    let ra: Double
    let dec: Double
    let lines: [[[Double]]]
}

private struct LoadedConstellation {
    let id: String
    let name: String
    let labelVec: SIMD3<Float>
    let polylines: [[SIMD3<Float>]]
}

private enum SkyLightingMode: String, CaseIterable, Identifiable {
    case auto = "Auto (Live Sun)"
    case night = "Night"
    case day = "Day"
    var id: String { rawValue }
}

struct SkyGuideView: View {
    @StateObject private var tracker = CoreMotionSkyTracker()
    @StateObject private var audio = CosmicAudioEngine()

    @State private var fovDeg: Float = 68.0
    @State private var baseFov: Float = 68.0
    @State private var starCount: Int = 0
    @State private var nightVision: Bool = false

    // Live Camera AR + Surreal 3D Visuals
    @State private var arMode: Bool = false
    @State private var arCameraOpacity: Double = 0.76
    @State private var arBaseFov: Float = 38.0
    @State private var arZoomFactor: CGFloat = 1.0
    @State private var baseArZoom: CGFloat = 1.0
    @State private var dragStartAzOffset: Double? = nil
    @State private var dragStartElOffset: Double? = nil
    @State private var autoOpticalLock: Bool = true
    @State private var opticalLockActive: Bool = false
    @State private var hasEverLocked: Bool = false
    @State private var lockedAnchorName: String = "Moon"
    @State private var tapSnapMode: Bool = false
    @State private var lastDetectedScreenPt: CGPoint? = nil
    @State private var showSurreal3D: Bool = true
    @State private var showMeteors: Bool = true
    @State private var showOutdoorLandscape: Bool = true
    @State private var lightingMode: SkyLightingMode = .auto

    // Sky Preferences toggles
    @State private var showConstellations: Bool = true
    @State private var showAurora: Bool = true
    @State private var showMilkyWay: Bool = true
    @State private var showDeepSky: Bool = true
    @State private var showAtmosphere: Bool = true
    @State private var seeThroughGround: Bool = false
    @State private var showAltAzGrid: Bool = false
    @State private var showLabels: Bool = true

    @State private var selectedObject: SkyObjectInfo? = nil
    @State private var showSearch: Bool = false
    @State private var showPreferences: Bool = false
    @State private var searchQuery: String = ""
    @State private var locationInput: String = ""
    @State private var locationFeedback: String = ""

    @State private var dragStartAz: Double? = nil
    @State private var dragStartEl: Double? = nil

    private static let degToRad: Double = Double.pi / 180.0

    private static func eqVec(raDeg: Double, decDeg: Double) -> SIMD3<Float> {
        let r = raDeg * degToRad
        let d = decDeg * degToRad
        return SIMD3<Float>(Float(cos(d) * cos(r)), Float(cos(d) * sin(r)), Float(sin(d)))
    }

    private static let allConstellations: [LoadedConstellation] = {
        if let url = Bundle.main.url(forResource: "constellations_88", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let raw = try? JSONDecoder().decode([RawConstellationJSON].self, from: data),
           !raw.isEmpty {
            return raw.map { item in
                let polys: [[SIMD3<Float>]] = item.lines.map { seg in
                    seg.compactMap { pt in
                        guard pt.count >= 2 else { return nil }
                        return eqVec(raDeg: pt[0], decDeg: pt[1])
                    }
                }
                return LoadedConstellation(
                    id: item.id,
                    name: item.name,
                    labelVec: eqVec(raDeg: item.ra, decDeg: item.dec),
                    polylines: polys
                )
            }
        }
        return SkyLoreCatalog.constellations.map { c in
            let polys: [[SIMD3<Float>]] = c.segments.map { s in
                [eqVec(raDeg: s.0, decDeg: s.1), eqVec(raDeg: s.2, decDeg: s.3)]
            }
            var sum = SIMD3<Float>(0, 0, 0)
            var cnt: Float = 0
            for poly in polys { for v in poly { sum += v; cnt += 1 } }
            let avg = cnt > 0 ? simd_normalize(sum / cnt) : SIMD3<Float>(0, 0, 1)
            return LoadedConstellation(id: c.name, name: c.name, labelVec: avg, polylines: polys)
        }
    }()

    private static let galacticPlaneEq: [SIMD3<Float>] = {
        let raP: Double = 192.8595 * degToRad
        let decP: Double = 27.1284 * degToRad
        let lNCP: Double = 122.932 * degToRad
        var pts: [SIMD3<Float>] = []
        for lDeg in stride(from: 0.0, through: 360.0, by: 5.0) {
            let l: Double = lDeg * degToRad
            let sinDec: Double = cos(decP) * cos(lNCP - l)
            let dec: Double = asin(max(-1.0, min(1.0, sinDec)))
            let y: Double = sin(lNCP - l)
            let x: Double = -sin(decP) * cos(lNCP - l)
            let ra: Double = raP + atan2(y, x)
            pts.append(SIMD3<Float>(Float(cos(dec) * cos(ra)), Float(cos(dec) * sin(ra)), Float(sin(dec))))
        }
        return pts
    }()

    private func project(enu: SIMD3<Float>, size: CGSize) -> CGPoint? {
        let cz: Float = simd_dot(enu, tracker.camFwd)
        if cz < -0.35 { return nil }
        let cx: Float = simd_dot(enu, tracker.camRight)
        let cy: Float = simd_dot(enu, tracker.camUp)
        let w: Float = Float(size.width)
        let h: Float = Float(size.height)
        let halfFovRad: Float = fovDeg * 0.25 * Float.pi / 180.0
        let scale: Float = min(w, h) * 0.5 / (2.0 * tan(halfFovRad))
        let k: Float = 2.0 / (1.0 + cz)
        let sx: Float = w * 0.5 + cx * k * scale
        let sy: Float = h * 0.5 - cy * k * scale
        if sx < -140 || sx > w + 140 || sy < -140 || sy > h + 140 { return nil }
        return CGPoint(x: CGFloat(sx), y: CGFloat(sy))
    }

    private func projectLandscape(enu: SIMD3<Float>, size: CGSize) -> CGPoint? {
        let cz: Float = simd_dot(enu, tracker.camFwd)
        if cz < -0.25 { return nil }
        let cx: Float = simd_dot(enu, tracker.camRight)
        let cy: Float = simd_dot(enu, tracker.camUp)
        let w: Float = Float(size.width)
        let h: Float = Float(size.height)
        let halfFovRad: Float = fovDeg * 0.25 * Float.pi / 180.0
        let scale: Float = min(w, h) * 0.5 / (2.0 * tan(halfFovRad))
        let k: Float = 2.0 / (1.0 + cz)
        let sx: Float = w * 0.5 + cx * k * scale
        let sy: Float = h * 0.5 - cy * k * scale
        if sx < -w * 1.2 || sx > w * 2.2 || sy < -h * 1.2 || sy > h * 2.2 { return nil }
        return CGPoint(x: CGFloat(sx), y: CGFloat(sy))
    }

    private func screenNadirVector() -> CGVector {
        let zenith = SIMD3<Float>(0, 0, 1)
        let upX = CGFloat(simd_dot(zenith, tracker.camRight))
        let upY = CGFloat(-simd_dot(zenith, tracker.camUp))
        let len = hypot(upX, upY)
        if len < 0.08 { return CGVector(dx: 0, dy: 1) }
        return CGVector(dx: -upX / len, dy: -upY / len)
    }

    private func allInspectableObjects() -> [SkyObjectInfo] {
        SkyLoreCatalog.liveSolarSystem() + SkyLoreCatalog.brightStars + SkyLoreCatalog.deepSkyObjects
    }

    private func handleTap(at pt: CGPoint, in size: CGSize) {
        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)
        var best: SkyObjectInfo? = nil
        var bestDist: CGFloat = 44.0
        for obj in allInspectableObjects() {
            let enu = eqToEnu * obj.eqVec
            if let p = project(enu: enu, size: size) {
                let d = hypot(p.x - pt.x, p.y - pt.y)
                if d < bestDist { bestDist = d; best = obj }
            }
        }
        if let found = best {
            withAnimation(.spring(response: 0.28)) { selectedObject = found }
        }
    }

    private func centerOn(_ obj: SkyObjectInfo) {
        tracker.compassTracking = false
        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)
        let enu = eqToEnu * obj.eqVec
        let az = (atan2(Double(enu.x), Double(enu.y)) * 180.0 / Double.pi + 360.0).truncatingRemainder(dividingBy: 360.0)
        let el = asin(max(-1.0, min(1.0, Double(enu.z)))) * 180.0 / Double.pi
        tracker.updateManualCamera(azDeg: az, elDeg: el)
        fovDeg = 42.0; baseFov = 42.0
        selectedObject = obj
        showSearch = false
    }

    /// Picks the Sun during daytime (alt > 5°), otherwise the Moon at night/twilight (alt > 4°)
    private func activeOpticalAnchor() -> (name: String, isSun: Bool, enu: SIMD3<Float>, altDeg: Double)? {
        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)
        let solarSystem = SkyLoreCatalog.liveSolarSystem()
        if let sun = solarSystem.first(where: { $0.name == "Sun" }) {
            let enu = eqToEnu * sun.eqVec
            let alt = asin(max(-1.0, min(1.0, Double(enu.z)))) * 180.0 / Double.pi
            if alt > 5.0 {
                return ("Sun", true, enu, alt)
            }
        }
        if let moon = solarSystem.first(where: { $0.name == "Moon" }) {
            let enu = eqToEnu * moon.eqVec
            let alt = asin(max(-1.0, min(1.0, Double(enu.z)))) * 180.0 / Double.pi
            if alt > 4.0 {
                return ("Moon", false, enu, alt)
            }
        }
        return nil
    }

    private func handleOpticalDetection(detectedPt: CGPoint?, confidence: Double, viewSize: CGSize) {
        guard arMode, tracker.compassTracking, autoOpticalLock else {
            opticalLockActive = false
            return
        }
        // Pause optical updates while phone is rotating fast so motion blur never throws off the lock
        guard tracker.angularSpeedDegPerSec < 36.0 else { return }

        guard let pt = detectedPt, confidence >= 0.25,
              let anchor = activeOpticalAnchor(),
              let expectedPt = project(enu: anchor.enu, size: viewSize) else {
            opticalLockActive = false
            lastDetectedScreenPt = nil
            return
        }

        let degPerPt = Double(fovDeg) / Double(max(320.0, min(viewSize.width, viewSize.height)))
        let errAzDeg = Double(pt.x - expectedPt.x) * degPerPt
        let errElDeg = Double(expectedPt.y - pt.y) * degPerPt

        // Sanity gate: reject wild outliers (> 24°) so porch lights/clouds never hijack the sky
        if hypot(errAzDeg, errElDeg) > 24.0 {
            opticalLockActive = false
            return
        }

        lockedAnchorName = anchor.name
        opticalLockActive = true
        hasEverLocked = true
        lastDetectedScreenPt = pt

        // Deadband (< 0.18°) prevents micro-jitter once locked; smooth 22% Kalman blend converges fast
        if abs(errAzDeg) > 0.18 {
            let nextAz = tracker.manualAzOffsetDeg - errAzDeg * 0.22
            tracker.manualAzOffsetDeg = max(-35.0, min(35.0, nextAz))
        }
        if abs(errElDeg) > 0.18 {
            let nextEl = tracker.manualElOffsetDeg - errElDeg * 0.22
            tracker.manualElOffsetDeg = max(-18.0, min(18.0, nextEl))
        }
    }

    private func snapAnchorToTap(at tapPt: CGPoint, in viewSize: CGSize) {
        guard let anchor = activeOpticalAnchor(),
              let expectedPt = project(enu: anchor.enu, size: viewSize) else {
            tapSnapMode = false
            return
        }
        let degPerPt = Double(fovDeg) / Double(max(320.0, min(viewSize.width, viewSize.height)))
        let errAzDeg = Double(tapPt.x - expectedPt.x) * degPerPt
        let errElDeg = Double(expectedPt.y - tapPt.y) * degPerPt
        tracker.manualAzOffsetDeg = max(-45.0, min(45.0, tracker.manualAzOffsetDeg - errAzDeg))
        tracker.manualElOffsetDeg = max(-22.0, min(22.0, tracker.manualElOffsetDeg - errElDeg))
        lockedAnchorName = anchor.name
        hasEverLocked = true
        tapSnapMode = false
    }

    private func toggleARMode() {
        withAnimation(.easeInOut(duration: 0.3)) {
            if arMode {
                arMode = false
                showOutdoorLandscape = true
            } else {
                arMode = true
            }
        }
        if arMode {
            arZoomFactor = 1.0
            baseArZoom = 1.0
            fovDeg = arBaseFov
            baseFov = arBaseFov
            if !tracker.compassTracking {
                tracker.toggleCompassTracking()
            }
        } else {
            fovDeg = 64.0
            baseFov = 64.0
        }
    }

    private func applyManualLocation() {
        let trimmed = locationInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parts = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]),
           abs(lat) <= 90, abs(lon) <= 180 {
            tracker.setManualLocation(lat: lat, lon: lon, label: "Custom")
            locationFeedback = "Updated to \(String(format: "%.2f, %.2f", lat, lon))"
            return
        }
        locationFeedback = "Searching..."
        CLGeocoder().geocodeAddressString(trimmed) { placemarks, _ in
            DispatchQueue.main.async {
                if let loc = placemarks?.first?.location {
                    let name = placemarks?.first?.locality ?? placemarks?.first?.name ?? trimmed
                    tracker.setManualLocation(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, label: name)
                    locationFeedback = "Set to \(name)"
                } else {
                    locationFeedback = "Could not find location. Try 'lat, lon'."
                }
            }
        }
    }

    private func drawSoftBands(ctx: GraphicsContext, size: CGSize, eqToEnu: simd_float3x3, solarSystem: [SkyObjectInfo], t: TimeInterval) {
        if showAtmosphere && !arMode {
            var sunAlt: Double = -20.0
            if let sun = solarSystem.first(where: { $0.name == "Sun" }) {
                let enu = eqToEnu * sun.eqVec
                sunAlt = asin(max(-1.0, min(1.0, Double(enu.z)))) * 180.0 / Double.pi
            }
            let glowAlpha: Double = sunAlt > -6 ? 0.25 : (sunAlt > -18 ? 0.14 : 0.06)
            let glowColor = sunAlt > -6
                ? Color(red: 0.20, green: 0.44, blue: 0.85)
                : Color(red: 0.07, green: 0.16, blue: 0.38)
            let grad = Gradient(colors: [.clear, glowColor.opacity(glowAlpha), .clear])
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(grad, startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height))
            )
        }

        if showMilkyWay {
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 28))
                var mwPath = Path()
                var prev: CGPoint? = nil
                for v in Self.galacticPlaneEq {
                    let enu = eqToEnu * v
                    if !seeThroughGround && enu.z < -0.02 { prev = nil; continue }
                    if let p = project(enu: enu, size: size) {
                        if let pr = prev, hypot(p.x - pr.x, p.y - pr.y) < size.width * 0.45 {
                            mwPath.move(to: pr); mwPath.addLine(to: p)
                        }
                        prev = p
                    } else { prev = nil }
                }
                let styleOuter = StrokeStyle(lineWidth: 68, lineCap: .round, lineJoin: .round)
                let styleInner = StrokeStyle(lineWidth: 26, lineCap: .round, lineJoin: .round)
                let alphaMul: Double = arMode ? 0.72 : 1.0
                layer.stroke(mwPath, with: .color(Color(red: 0.35, green: 0.50, blue: 0.88).opacity(0.11 * alphaMul)), style: styleOuter)
                layer.stroke(mwPath, with: .color(Color(red: 0.65, green: 0.78, blue: 1.0).opacity(0.08 * alphaMul)), style: styleInner)
            }
        }

        if showAurora {
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 24))
                let degToRad = Self.degToRad
                let ribbonStyle = StrokeStyle(lineWidth: 32, lineCap: .round, lineJoin: .round)
                for band in 0..<2 {
                    var aPath = Path()
                    var prev: CGPoint? = nil
                    let bandOffset: Double = Double(band) * 7.0
                    let bandPhase: Double = Double(band) * 1.4
                    for deg in stride(from: -55.0, through: 55.0, by: 4.0) {
                        let wrappedDeg: Double = (deg + 360.0).truncatingRemainder(dividingBy: 360.0)
                        let azRad: Float = Float(wrappedDeg * degToRad)
                        let wave: Double = sin(deg * 0.08 + t * 0.45 + bandPhase) * 4.0
                        let altDeg: Double = 13.0 + bandOffset + wave
                        let altRad: Float = Float(altDeg * degToRad)
                        let enu = SIMD3<Float>(cos(altRad) * sin(azRad), cos(altRad) * cos(azRad), sin(altRad))
                        if let p = project(enu: enu, size: size) {
                            if let pr = prev, hypot(p.x - pr.x, p.y - pr.y) < size.width * 0.45 {
                                aPath.move(to: pr); aPath.addLine(to: p)
                            }
                            prev = p
                        } else { prev = nil }
                    }
                    let col = band == 0
                        ? Color(red: 0.12, green: 0.92, blue: 0.62).opacity(0.15)
                        : Color(red: 0.48, green: 0.32, blue: 0.92).opacity(0.10)
                    layer.stroke(aPath, with: .color(col), style: ribbonStyle)
                }
            }
        }

        // Occasional subtle shooting star / meteor across high sky
        if showMeteors {
            let cycle: Double = 9.5
            let localT: Double = t.truncatingRemainder(dividingBy: cycle)
            if localT < 0.85 {
                let prog: Double = localT / 0.85
                let seed: Double = floor(t / cycle)
                let startX: CGFloat = CGFloat(0.15 + (sin(seed * 12.9898) * 0.5 + 0.5) * 0.65) * size.width
                let startY: CGFloat = CGFloat(0.08 + (cos(seed * 78.233) * 0.5 + 0.5) * 0.32) * size.height
                let dx: CGFloat = size.width * 0.24 * (sin(seed * 3.1) >= 0 ? 1 : -1)
                let dy: CGFloat = size.height * 0.16
                let head = CGPoint(x: startX + dx * CGFloat(prog), y: startY + dy * CGFloat(prog))
                let tailProg = max(0.0, prog - 0.28)
                let tail = CGPoint(x: startX + dx * CGFloat(tailProg), y: startY + dy * CGFloat(tailProg))
                let fade = sin(prog * Double.pi)
                var mPath = Path()
                mPath.move(to: tail); mPath.addLine(to: head)
                let grad = Gradient(colors: [.clear, Color(red: 0.72, green: 0.92, blue: 1.0).opacity(0.75 * fade), Color.white.opacity(0.95 * fade)])
                ctx.stroke(mPath, with: .linearGradient(grad, startPoint: tail, endPoint: head), lineWidth: 1.8)
            }
        }
    }

    private func currentSunAltitudeDeg() -> Double {
        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)
        if let sun = SkyLoreCatalog.liveSolarSystem().first(where: { $0.name == "Sun" }) {
            let enu = eqToEnu * sun.eqVec
            return asin(max(-1.0, min(1.0, Double(enu.z)))) * 180.0 / Double.pi
        }
        return -20.0
    }

    /// 0.0 = deep night, 0.5 = golden twilight, 1.0 = full daylight
    private func effectiveDaylightFactor() -> Double {
        switch lightingMode {
        case .night: return 0.0
        case .day:   return 1.0
        case .auto:
            let alt = currentSunAltitudeDeg()
            if alt <= -12.0 { return 0.0 }
            if alt >= 8.0   { return 1.0 }
            return (alt + 12.0) / 20.0
        }
    }

    private func skyDomeGradient(daylight: Double) -> LinearGradient {
        if daylight >= 0.72 {
            // Crisp real daytime azure sky
            return LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.22, blue: 0.52),
                    Color(red: 0.16, green: 0.42, blue: 0.74),
                    Color(red: 0.40, green: 0.66, blue: 0.90)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else if daylight >= 0.18 {
            // Surreal golden-hour / dusk / dawn twilight
            return LinearGradient(
                colors: [
                    Color(red: 0.04, green: 0.07, blue: 0.20),
                    Color(red: 0.15, green: 0.16, blue: 0.36),
                    Color(red: 0.46, green: 0.26, blue: 0.30),
                    Color(red: 0.78, green: 0.46, blue: 0.26)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            // Luminous moonlit midnight sky with subtle horizon depth
            return LinearGradient(
                colors: [
                    Color(red: 0.012, green: 0.020, blue: 0.055),
                    Color(red: 0.024, green: 0.045, blue: 0.105),
                    Color(red: 0.045, green: 0.095, blue: 0.185)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func farMountainElevationDeg(azDeg: Double) -> Double {
        let r = azDeg * Self.degToRad
        // Dramatic 360° alpine peaks reaching up to ~15°, dipping slightly at the north lake vista
        let lakeDip = max(0.0, cos((azDeg - 10.0) * Self.degToRad))
        let basePeak = 5.5
            + 4.4 * abs(sin(r * 2.0 + 0.35))
            + 3.1 * abs(cos(r * 3.0 - 0.8))
            + 1.8 * sin(r * 7.0 + 1.1)
            + 1.1 * cos(r * 11.0 - 0.4)
        return max(3.2, basePeak - lakeDip * 3.2)
    }

    private func hillElevationDeg(azDeg: Double) -> Double {
        let r = azDeg * Self.degToRad
        let lakeDip = max(0.0, cos((azDeg - 10.0) * Self.degToRad))
        let ridge = 2.6 + 2.4 * sin(r * 2.0 + 0.6) + 1.6 * cos(r * 3.0 - 0.5) + 0.9 * sin(r * 6.0 + 1.4)
        return max(0.6, ridge - lakeDip * 2.0)
    }

    private func collectLandscapeSegments(stepDeg: Double, size: CGSize, elevationFn: (Double) -> Double) -> [[CGPoint]] {
        let degToRad = Self.degToRad
        var segs: [[CGPoint]] = []
        var cur: [CGPoint] = []
        let maxJump = max(size.width, size.height) * 0.55
        for deg in stride(from: 0.0, through: 360.0, by: stepDeg) {
            let azR = Float(deg * degToRad)
            let elR = Float(elevationFn(deg) * degToRad)
            let enu = SIMD3<Float>(cos(elR) * sin(azR), cos(elR) * cos(azR), sin(elR))
            if let p = projectLandscape(enu: enu, size: size) {
                if let last = cur.last, hypot(p.x - last.x, p.y - last.y) > maxJump {
                    if cur.count >= 2 { segs.append(cur) }
                    cur = [p]
                } else {
                    cur.append(p)
                }
            } else {
                if cur.count >= 2 { segs.append(cur) }
                cur = []
            }
        }
        if cur.count >= 2 { segs.append(cur) }
        return segs
    }

    private func drawOutdoorLandscape(ctx: GraphicsContext, size: CGSize, t: TimeInterval) {
        guard showOutdoorLandscape && !arMode else { return }
        let dl = effectiveDaylightFactor()
        let groundAlpha: Double = seeThroughGround ? 0.48 : 1.0
        let nadir = screenNadirVector()

        drawGroundHemisphere(ctx: ctx, size: size, daylight: dl, groundAlpha: groundAlpha, nadir: nadir)
        drawMountainRidgeLayer(
            ctx: ctx,
            size: size,
            daylight: dl,
            groundAlpha: groundAlpha,
            nadir: nadir,
            isFarRange: true
        )
        drawMountainRidgeLayer(
            ctx: ctx,
            size: size,
            daylight: dl,
            groundAlpha: groundAlpha,
            nadir: nadir,
            isFarRange: false
        )
        drawPineTreeline(ctx: ctx, size: size, daylight: dl, groundAlpha: groundAlpha, t: t)
        drawLakeAndFireflies(ctx: ctx, size: size, daylight: dl, groundAlpha: groundAlpha, t: t)
        drawCampfireScene(ctx: ctx, size: size, daylight: dl, groundAlpha: groundAlpha, t: t)
        drawDaytimeValleyLife(ctx: ctx, size: size, daylight: dl, groundAlpha: groundAlpha, t: t)
    }

    private func drawHorizonAirglow(ctx: GraphicsContext, size: CGSize, daylight: Double, groundAlpha: Double) {
        let segs = collectLandscapeSegments(stepDeg: 4.0, size: size) { _ in 4.0 }
        guard !segs.isEmpty else { return }
        let glowColor: Color
        let glowOpacity: Double
        if daylight >= 0.72 {
            glowColor = Color(red: 0.72, green: 0.88, blue: 0.99)
            glowOpacity = 0.50 * groundAlpha
        } else if daylight >= 0.18 {
            glowColor = Color(red: 0.92, green: 0.50, blue: 0.30)
            glowOpacity = 0.58 * groundAlpha
        } else {
            // Crisp moonlit arctic-cyan horizon airglow so silhouettes pop unmistakably at night
            glowColor = Color(red: 0.13, green: 0.28, blue: 0.46)
            glowOpacity = 0.62 * groundAlpha
        }
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: 34))
            for seg in segs {
                var p = Path()
                for (i, pt) in seg.enumerated() {
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                layer.stroke(p, with: .color(glowColor.opacity(glowOpacity)), style: StrokeStyle(lineWidth: 115, lineCap: .round, lineJoin: .round))
            }
        }
    }

    private func drawGroundHemisphere(ctx: GraphicsContext, size: CGSize, daylight: Double, groundAlpha: Double, nadir: CGVector) {
        let meadowTop: Color
        let meadowMid: Color
        let meadowDeep: Color
        if daylight >= 0.72 {
            meadowTop  = Color(red: 0.19, green: 0.42, blue: 0.21).opacity(groundAlpha)
            meadowMid  = Color(red: 0.12, green: 0.30, blue: 0.15).opacity(groundAlpha)
            meadowDeep = Color(red: 0.06, green: 0.17, blue: 0.09).opacity(groundAlpha)
        } else if daylight >= 0.18 {
            meadowTop  = Color(red: 0.15, green: 0.18, blue: 0.16).opacity(groundAlpha)
            meadowMid  = Color(red: 0.08, green: 0.11, blue: 0.12).opacity(groundAlpha)
            meadowDeep = Color(red: 0.04, green: 0.05, blue: 0.07).opacity(groundAlpha)
        } else {
            // Rich moonlit alpine valley floor (clearly visible slate-emerald, never pitch black)
            meadowTop  = Color(red: 0.055, green: 0.115, blue: 0.140).opacity(groundAlpha)
            meadowMid  = Color(red: 0.032, green: 0.072, blue: 0.092).opacity(groundAlpha)
            meadowDeep = Color(red: 0.016, green: 0.038, blue: 0.055).opacity(groundAlpha)
        }
        let grad = Gradient(colors: [meadowTop, meadowMid, meadowDeep])

        let segs = collectLandscapeSegments(stepDeg: 3.0, size: size) { _ in 0.5 }
        let halfVertFov = Double(fovDeg) * 0.58
        if tracker.elevationDeg < -(halfVertFov + 4.0) || (segs.isEmpty && tracker.elevationDeg < -2.0) {
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(grad, startPoint: CGPoint(x: size.width * 0.5, y: 0), endPoint: CGPoint(x: size.width * 0.5, y: size.height))
            )
            return
        }
        let dropDist = max(size.width, size.height) * 1.85
        for seg in segs {
            guard let first = seg.first, let last = seg.last else { continue }
            var poly = Path()
            poly.move(to: CGPoint(x: first.x + nadir.dx * dropDist, y: first.y + nadir.dy * dropDist))
            for pt in seg { poly.addLine(to: pt) }
            poly.addLine(to: CGPoint(x: last.x + nadir.dx * dropDist, y: last.y + nadir.dy * dropDist))
            poly.closeSubpath()
            ctx.fill(
                poly,
                with: .linearGradient(grad, startPoint: CGPoint(x: size.width * 0.5, y: size.height * 0.42), endPoint: CGPoint(x: size.width * 0.5 + nadir.dx * size.height * 0.65, y: size.height * 0.42 + nadir.dy * size.height * 0.65))
            )
        }
    }

    private func drawMountainRidgeLayer(
        ctx: GraphicsContext,
        size: CGSize,
        daylight: Double,
        groundAlpha: Double,
        nadir: CGVector,
        isFarRange: Bool
    ) {
        let segs = collectLandscapeSegments(stepDeg: 3.0, size: size) { deg in
            isFarRange ? farMountainElevationDeg(azDeg: deg) : hillElevationDeg(azDeg: deg)
        }
        guard !segs.isEmpty else { return }

        let topColor: Color
        let botColor: Color
        let rimColor: Color
        let mistColor: Color

        if isFarRange {
            if daylight >= 0.72 {
                topColor  = Color(red: 0.25, green: 0.39, blue: 0.56).opacity(groundAlpha)
                botColor  = Color(red: 0.16, green: 0.28, blue: 0.42).opacity(groundAlpha)
                rimColor  = Color(red: 0.80, green: 0.92, blue: 1.00).opacity(0.55 * groundAlpha)
                mistColor = Color(red: 0.72, green: 0.86, blue: 0.96).opacity(0.32 * groundAlpha)
            } else if daylight >= 0.18 {
                topColor  = Color(red: 0.20, green: 0.16, blue: 0.28).opacity(groundAlpha)
                botColor  = Color(red: 0.10, green: 0.10, blue: 0.18).opacity(groundAlpha)
                rimColor  = Color(red: 0.96, green: 0.64, blue: 0.44).opacity(0.52 * groundAlpha)
                mistColor = Color(red: 0.78, green: 0.48, blue: 0.36).opacity(0.28 * groundAlpha)
            } else {
                // Distinct moonlit slate-indigo alpine peaks with silver rim highlight
                topColor  = Color(red: 0.075, green: 0.135, blue: 0.220).opacity(groundAlpha)
                botColor  = Color(red: 0.038, green: 0.078, blue: 0.135).opacity(groundAlpha)
                rimColor  = Color(red: 0.48, green: 0.72, blue: 0.94).opacity(0.42 * groundAlpha)
                mistColor = Color(red: 0.18, green: 0.36, blue: 0.52).opacity(0.28 * groundAlpha)
            }
        } else {
            if daylight >= 0.72 {
                topColor  = Color(red: 0.14, green: 0.34, blue: 0.18).opacity(groundAlpha)
                botColor  = Color(red: 0.08, green: 0.22, blue: 0.11).opacity(groundAlpha)
                rimColor  = Color(red: 0.55, green: 0.82, blue: 0.48).opacity(0.38 * groundAlpha)
                mistColor = Color(red: 0.68, green: 0.86, blue: 0.92).opacity(0.25 * groundAlpha)
            } else if daylight >= 0.18 {
                topColor  = Color(red: 0.11, green: 0.14, blue: 0.14).opacity(groundAlpha)
                botColor  = Color(red: 0.05, green: 0.08, blue: 0.09).opacity(groundAlpha)
                rimColor  = Color(red: 0.82, green: 0.54, blue: 0.38).opacity(0.38 * groundAlpha)
                mistColor = Color(red: 0.64, green: 0.42, blue: 0.34).opacity(0.24 * groundAlpha)
            } else {
                // Closer moonlit evergreen ridge
                topColor  = Color(red: 0.042, green: 0.095, blue: 0.115).opacity(groundAlpha)
                botColor  = Color(red: 0.020, green: 0.052, blue: 0.068).opacity(groundAlpha)
                rimColor  = Color(red: 0.32, green: 0.58, blue: 0.68).opacity(0.36 * groundAlpha)
                mistColor = Color(red: 0.14, green: 0.32, blue: 0.42).opacity(0.26 * groundAlpha)
            }
        }

        let fillGrad = Gradient(colors: [topColor, botColor])
        let dropDist = max(size.width, size.height) * 1.4

        for seg in segs {
            guard let first = seg.first, let last = seg.last else { continue }
            var poly = Path()
            poly.move(to: CGPoint(x: first.x + nadir.dx * dropDist, y: first.y + nadir.dy * dropDist))
            for pt in seg { poly.addLine(to: pt) }
            poly.addLine(to: CGPoint(x: last.x + nadir.dx * dropDist, y: last.y + nadir.dy * dropDist))
            poly.closeSubpath()
            ctx.fill(
                poly,
                with: .linearGradient(fillGrad, startPoint: CGPoint(x: size.width * 0.5, y: size.height * 0.35), endPoint: CGPoint(x: size.width * 0.5 + nadir.dx * size.height * 0.55, y: size.height * 0.35 + nadir.dy * size.height * 0.55))
            )

            var crest = Path()
            for (i, pt) in seg.enumerated() {
                if i == 0 { crest.move(to: pt) } else { crest.addLine(to: pt) }
            }
            ctx.stroke(crest, with: .color(rimColor), lineWidth: isFarRange ? 1.4 : 1.1)

            // Valley mist glowing gently along the ridge contour
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 12))
                layer.stroke(crest, with: .color(mistColor), lineWidth: isFarRange ? 18 : 14)
            }
        }
    }

    private func drawPineTreeline(ctx: GraphicsContext, size: CGSize, daylight: Double, groundAlpha: Double, t: TimeInterval) {
        let degToRad = Self.degToRad
        let treeColor: Color
        let rimColor: Color
        if daylight >= 0.72 {
            treeColor = Color(red: 0.08, green: 0.25, blue: 0.13).opacity(min(1.0, groundAlpha + 0.08))
            rimColor  = Color(red: 0.48, green: 0.78, blue: 0.42).opacity(0.40 * groundAlpha)
        } else if daylight >= 0.18 {
            treeColor = Color(red: 0.05, green: 0.10, blue: 0.09).opacity(min(1.0, groundAlpha + 0.08))
            rimColor  = Color(red: 0.82, green: 0.52, blue: 0.35).opacity(0.36 * groundAlpha)
        } else {
            treeColor = Color(red: 0.022, green: 0.058, blue: 0.072).opacity(min(1.0, groundAlpha + 0.08))
            rimColor  = Color(red: 0.34, green: 0.62, blue: 0.74).opacity(0.38 * groundAlpha)
        }

        let tiers: [(CGFloat, CGFloat, CGFloat)] = [
            (0.06, 0.36, 0.32),
            (0.26, 0.58, 0.26),
            (0.46, 0.80, 0.20),
            (0.68, 1.00, 0.13)
        ]

        for idx in 0..<64 {
            let az = (Double(idx) * 5.625 + sin(Double(idx) * 2.7) * 2.1).truncatingRemainder(dividingBy: 360.0)
            // Keep an open lakeside vista between 338° and 38° so the moonlit lake shines clearly
            if az > 338.0 || az < 38.0 { continue }
            if idx % 11 == 0 { continue }

            let baseEl = hillElevationDeg(azDeg: az) - 0.8
            let heightDeg = 4.2 + (sin(Double(idx) * 4.3) * 0.5 + 0.5) * 7.4
            let sway = sin(t * 0.75 + Double(idx) * 0.9) * 0.16

            let azR = Float(az * degToRad)
            let azTipR = Float((az + sway) * degToRad)
            let bElR = Float(baseEl * degToRad)
            let tElR = Float((baseEl + heightDeg) * degToRad)

            let baseEnu = SIMD3<Float>(cos(bElR) * sin(azR), cos(bElR) * cos(azR), sin(bElR))
            let tipEnu  = SIMD3<Float>(cos(tElR) * sin(azTipR), cos(tElR) * cos(azTipR), sin(tElR))

            if let pb = project(enu: baseEnu, size: size), let pt = project(enu: tipEnu, size: size) {
                let dx = pt.x - pb.x
                let dy = pt.y - pb.y
                let h = hypot(dx, dy)
                if h < 8 || h > size.height * 0.72 { continue }
                let ux = dx / h, uy = dy / h
                let px = -uy, py = ux

                var treePath = Path()
                for (bFrac, tFrac, wFrac) in tiers {
                    let bPt = CGPoint(x: pb.x + ux * h * bFrac, y: pb.y + uy * h * bFrac)
                    let tPt = CGPoint(x: pb.x + ux * h * tFrac, y: pb.y + uy * h * tFrac)
                    let hw = h * wFrac
                    treePath.move(to: tPt)
                    treePath.addLine(to: CGPoint(x: bPt.x + px * hw, y: bPt.y + py * hw))
                    treePath.addLine(to: CGPoint(x: bPt.x - px * hw, y: bPt.y - py * hw))
                    treePath.closeSubpath()
                }
                ctx.fill(treePath, with: .color(treeColor))
                ctx.stroke(treePath, with: .color(rimColor), lineWidth: 0.75)
            }
        }
    }

    private func drawLakeAndFireflies(ctx: GraphicsContext, size: CGSize, daylight: Double, groundAlpha: Double, t: TimeInterval) {
        let degToRad = Self.degToRad

        // 1. Shimmering alpine lake reflections in the northern valley clearing (336°..42°, el -1.5°..-13°)
        let rippleColor = daylight >= 0.72
            ? Color(red: 0.65, green: 0.88, blue: 1.0)
            : (daylight >= 0.18
                ? Color(red: 0.96, green: 0.68, blue: 0.48)
                : Color(red: 0.45, green: 0.78, blue: 0.98))

        for row in 0..<9 {
            let el = -1.8 - Double(row) * 1.25
            let elR = Float(el * degToRad)
            let shimmer = 0.45 + 0.55 * sin(t * 1.4 + Double(row) * 1.3)
            let spanHalf = 22.0 - Double(row) * 1.2
            let centerAz = 8.0 + sin(t * 0.4 + Double(row)) * 2.5
            let a1 = Float((centerAz - spanHalf) * degToRad)
            let a2 = Float((centerAz + spanHalf) * degToRad)
            let p1 = project(enu: SIMD3<Float>(cos(elR) * sin(a1), cos(elR) * cos(a1), sin(elR)), size: size)
            let p2 = project(enu: SIMD3<Float>(cos(elR) * sin(a2), cos(elR) * cos(a2), sin(elR)), size: size)
            if let a = p1, let b = p2, hypot(b.x - a.x, b.y - a.y) < size.width * 0.85 {
                var rPath = Path()
                rPath.move(to: a)
                rPath.addLine(to: b)
                let alpha = (0.28 - Double(row) * 0.022) * shimmer * groundAlpha
                ctx.stroke(rPath, with: .color(rippleColor.opacity(max(0.04, alpha))), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
            }
        }

        // 2. Drifting warm fireflies hovering over the meadow at dusk & night
        if daylight < 0.55 {
            for fIdx in 0..<22 {
                let baseAz = Double(fIdx) * 16.36 + sin(t * 0.24 + Double(fIdx) * 1.7) * 5.0
                let azWrap = (baseAz + 360.0).truncatingRemainder(dividingBy: 360.0)
                let el = hillElevationDeg(azDeg: azWrap) + 0.6 + (sin(t * 0.6 + Double(fIdx) * 2.1) * 0.5 + 0.5) * 4.5
                let pulse = max(0.0, sin(t * 1.35 + Double(fIdx) * 1.9))
                if pulse < 0.14 { continue }
                let azR = Float(azWrap * degToRad)
                let elR = Float(el * degToRad)
                let enu = SIMD3<Float>(cos(elR) * sin(azR), cos(elR) * cos(azR), sin(elR))
                if let p = project(enu: enu, size: size) {
                    let r: CGFloat = 5.2
                    let grad = Gradient(colors: [
                        Color(red: 0.95, green: 1.0, blue: 0.58).opacity(0.85 * pulse),
                        Color(red: 0.55, green: 0.95, blue: 0.45).opacity(0.24 * pulse),
                        .clear
                    ])
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                        with: .radialGradient(grad, center: p, startRadius: 0.4, endRadius: r)
                    )
                }
            }
        }
    }

    private func drawCampfireScene(ctx: GraphicsContext, size: CGSize, daylight: Double, groundAlpha: Double, t: TimeInterval) {
        let degToRad = Self.degToRad
        let scaleMul = max(0.65, min(1.6, CGFloat(60.0 / max(18.0, fovDeg))))

        // 1. Scenic A-frame stargazer tent nestled near the lakeside pines (az 41°, el -2.0°)
        let tentAz = Float(41.0 * degToRad)
        let tentEl = Float(-2.0 * degToRad)
        let tentEnu = SIMD3<Float>(cos(tentEl) * sin(tentAz), cos(tentEl) * cos(tentAz), sin(tentEl))
        if let tp = project(enu: tentEnu, size: size) {
            let tw: CGFloat = 30.0 * scaleMul
            let th: CGFloat = 22.0 * scaleMul
            let isNight = daylight < 0.55

            if isNight {
                // Warm lantern glow radiating from inside the tent
                let tentGlowR = tw * 1.9
                let lanternPulse = 0.88 + 0.12 * sin(t * 2.1 + 0.7)
                let glowGrad = Gradient(colors: [
                    Color(red: 1.0, green: 0.72, blue: 0.30).opacity(0.32 * lanternPulse * groundAlpha),
                    Color(red: 1.0, green: 0.52, blue: 0.18).opacity(0.10 * lanternPulse * groundAlpha),
                    .clear
                ])
                ctx.fill(
                    Path(ellipseIn: CGRect(x: tp.x - tentGlowR, y: tp.y - tentGlowR * 0.8, width: tentGlowR * 2, height: tentGlowR * 1.6)),
                    with: .radialGradient(glowGrad, center: CGPoint(x: tp.x, y: tp.y - th * 0.25), startRadius: 2, endRadius: tentGlowR)
                )
            }

            // Tent outer silhouette
            var tentBody = Path()
            tentBody.move(to: CGPoint(x: tp.x, y: tp.y - th))
            tentBody.addLine(to: CGPoint(x: tp.x - tw * 0.62, y: tp.y))
            tentBody.addLine(to: CGPoint(x: tp.x + tw * 0.62, y: tp.y))
            tentBody.closeSubpath()

            let tentColor = isNight
                ? Color(red: 0.22, green: 0.14, blue: 0.10).opacity(0.94 * groundAlpha)
                : Color(red: 0.86, green: 0.78, blue: 0.64).opacity(0.95 * groundAlpha)
            let tentEdge = isNight
                ? Color(red: 1.0, green: 0.68, blue: 0.32).opacity(0.55 * groundAlpha)
                : Color(red: 0.36, green: 0.32, blue: 0.26).opacity(0.60 * groundAlpha)
            ctx.fill(tentBody, with: .color(tentColor))
            ctx.stroke(tentBody, with: .color(tentEdge), lineWidth: 1.0)

            // Illuminated A-frame tent doorway
            var door = Path()
            door.move(to: CGPoint(x: tp.x, y: tp.y - th * 0.72))
            door.addLine(to: CGPoint(x: tp.x - tw * 0.22, y: tp.y))
            door.addLine(to: CGPoint(x: tp.x + tw * 0.22, y: tp.y))
            door.closeSubpath()
            let doorColor = isNight
                ? Color(red: 1.0, green: 0.78, blue: 0.36).opacity(0.86 * groundAlpha)
                : Color(red: 0.24, green: 0.22, blue: 0.20).opacity(0.82 * groundAlpha)
            ctx.fill(door, with: .color(doorColor))
        }

        // 2. Lakeside campfire (az 27°, el -3.4°) — glowing flames & sparks at night, soft curling smoke by day
        let fireAz = Float(27.0 * degToRad)
        let fireEl = Float(-3.4 * degToRad)
        let fireEnu = SIMD3<Float>(cos(fireEl) * sin(fireAz), cos(fireEl) * cos(fireAz), sin(fireEl))
        guard let fp = project(enu: fireEnu, size: size) else { return }

        let fireScale = 1.0 * scaleMul

        // Stone ring & crossed charred logs
        let logW: CGFloat = 18.0 * fireScale
        var logs = Path()
        logs.move(to: CGPoint(x: fp.x - logW * 0.65, y: fp.y + 3.0 * fireScale))
        logs.addLine(to: CGPoint(x: fp.x + logW * 0.60, y: fp.y - 2.5 * fireScale))
        logs.move(to: CGPoint(x: fp.x + logW * 0.65, y: fp.y + 3.0 * fireScale))
        logs.addLine(to: CGPoint(x: fp.x - logW * 0.60, y: fp.y - 2.5 * fireScale))
        ctx.stroke(logs, with: .color(Color(red: 0.18, green: 0.11, blue: 0.08).opacity(0.92 * groundAlpha)), style: StrokeStyle(lineWidth: 3.2 * fireScale, lineCap: .round))

        if daylight < 0.55 {
            // Night & Twilight: warm flickering firelight pool, layered flames, and rising embers
            let flicker = 0.86 + 0.14 * sin(t * 7.5) + 0.08 * cos(t * 13.2)
            let poolR: CGFloat = 78.0 * fireScale * CGFloat(flicker)
            let poolGrad = Gradient(colors: [
                Color(red: 1.0, green: 0.52, blue: 0.14).opacity(0.46 * groundAlpha),
                Color(red: 0.96, green: 0.34, blue: 0.08).opacity(0.18 * groundAlpha),
                .clear
            ])
            ctx.fill(
                Path(ellipseIn: CGRect(x: fp.x - poolR, y: fp.y - poolR * 0.65, width: poolR * 2, height: poolR * 1.3)),
                with: .radialGradient(poolGrad, center: CGPoint(x: fp.x, y: fp.y - 4 * fireScale), startRadius: 2, endRadius: poolR)
            )

            // Glowing ember bed
            let bedGrad = Gradient(colors: [
                Color(red: 1.0, green: 0.48, blue: 0.10).opacity(0.95 * groundAlpha),
                Color(red: 0.85, green: 0.20, blue: 0.05).opacity(0.55 * groundAlpha),
                .clear
            ])
            let bedR: CGFloat = 14.0 * fireScale
            ctx.fill(
                Path(ellipseIn: CGRect(x: fp.x - bedR, y: fp.y - bedR * 0.35, width: bedR * 2, height: bedR * 0.7)),
                with: .radialGradient(bedGrad, center: fp, startRadius: 1, endRadius: bedR)
            )

            // 3 layered dancing flame tongues (outer crimson-orange, mid amber, hot white-gold core)
            let sway1 = CGFloat(sin(t * 6.4) * 3.2) * fireScale
            let sway2 = CGFloat(cos(t * 8.9 + 1.1) * 2.2) * fireScale
            let hOuter = (28.0 + CGFloat(sin(t * 9.5) * 4.0)) * fireScale
            let hMid   = (20.0 + CGFloat(cos(t * 11.3) * 3.0)) * fireScale
            let hCore  = (11.5 + CGFloat(sin(t * 14.0) * 1.8)) * fireScale

            let flameSpecs: [(CGFloat, CGFloat, CGFloat, Color)] = [
                (10.5 * fireScale, hOuter, sway1, Color(red: 0.98, green: 0.34, blue: 0.06).opacity(0.85 * groundAlpha)),
                (7.2 * fireScale,  hMid,   sway2, Color(red: 1.00, green: 0.66, blue: 0.14).opacity(0.92 * groundAlpha)),
                (4.0 * fireScale,  hCore,  sway1 * 0.4, Color(red: 1.00, green: 0.96, blue: 0.72).opacity(0.96 * groundAlpha))
            ]
            for (fw, fh, sw, col) in flameSpecs {
                var flame = Path()
                flame.move(to: CGPoint(x: fp.x - fw, y: fp.y))
                flame.addQuadCurve(
                    to: CGPoint(x: fp.x + sw, y: fp.y - fh),
                    control: CGPoint(x: fp.x - fw * 0.9, y: fp.y - fh * 0.55)
                )
                flame.addQuadCurve(
                    to: CGPoint(x: fp.x + fw, y: fp.y),
                    control: CGPoint(x: fp.x + fw * 0.9, y: fp.y - fh * 0.55)
                )
                flame.closeSubpath()
                ctx.fill(flame, with: .color(col))
            }

            // Rising drifting sparks & embers
            for sIdx in 0..<10 {
                let phase = (t * 0.42 + Double(sIdx) * 0.17).truncatingRemainder(dividingBy: 1.0)
                let riseY = CGFloat(phase * 64.0) * fireScale
                let driftX = CGFloat(sin(t * 2.2 + Double(sIdx) * 1.9) * (6.0 + phase * 14.0)) * fireScale
                let fade = sin(phase * Double.pi)
                let sp = CGPoint(x: fp.x + driftX, y: fp.y - 12.0 * fireScale - riseY)
                let sr: CGFloat = CGFloat(1.8 - phase * 0.9) * fireScale
                ctx.fill(
                    Path(ellipseIn: CGRect(x: sp.x - sr, y: sp.y - sr, width: sr * 2, height: sr * 2)),
                    with: .color(Color(red: 1.0, green: 0.76, blue: 0.30).opacity(0.90 * fade * groundAlpha))
                )
            }
        } else {
            // Daytime: gentle pale smoke wisp curling upward from the resting stone fire-ring
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 5.5))
                var smoke = Path()
                smoke.move(to: CGPoint(x: fp.x, y: fp.y - 2 * fireScale))
                for step in 1...7 {
                    let frac = CGFloat(step) / 7.0
                    let sx = fp.x + CGFloat(sin(t * 0.9 + Double(step) * 0.7) * 8.0) * frac * fireScale + frac * 10.0 * fireScale
                    let sy = fp.y - frac * 54.0 * fireScale
                    smoke.addLine(to: CGPoint(x: sx, y: sy))
                }
                layer.stroke(
                    smoke,
                    with: .color(Color.white.opacity(0.28 * groundAlpha)),
                    style: StrokeStyle(lineWidth: 5.5 * fireScale, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }

    private func drawDaytimeValleyLife(ctx: GraphicsContext, size: CGSize, daylight: Double, groundAlpha: Double, t: TimeInterval) {
        guard daylight >= 0.45 else { return }
        let dayFade = min(1.0, (daylight - 0.45) / 0.30) * groundAlpha
        let degToRad = Self.degToRad
        let scaleMul = max(0.65, min(1.6, CGFloat(60.0 / max(18.0, fovDeg))))

        // 1. Soft sunlit alpine cloud wisps drifting slowly above the mountains
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: 14))
            for cIdx in 0..<7 {
                let az = (Double(cIdx) * 51.4 + t * 0.35).truncatingRemainder(dividingBy: 360.0)
                let el = 16.0 + Double(cIdx % 3) * 5.2 + sin(Double(cIdx) * 1.7) * 2.5
                let azR = Float(az * degToRad)
                let elR = Float(el * degToRad)
                let enu = SIMD3<Float>(cos(elR) * sin(azR), cos(elR) * cos(azR), sin(elR))
                if let p = project(enu: enu, size: size) {
                    let cw: CGFloat = (92.0 + CGFloat(cIdx % 3) * 34.0) * scaleMul
                    let ch: CGFloat = (18.0 + CGFloat(cIdx % 2) * 8.0) * scaleMul
                    layer.fill(
                        Path(ellipseIn: CGRect(x: p.x - cw * 0.5, y: p.y - ch * 0.5, width: cw, height: ch)),
                        with: .color(Color.white.opacity(0.22 * dayFade))
                    )
                    layer.fill(
                        Path(ellipseIn: CGRect(x: p.x - cw * 0.25, y: p.y - ch * 0.85, width: cw * 0.55, height: ch * 0.85)),
                        with: .color(Color.white.opacity(0.18 * dayFade))
                    )
                }
            }
        }

        // 2. Graceful soaring mountain birds wheeling slowly over the valley
        for bIdx in 0..<6 {
            let az = (Double(bIdx) * 58.0 + t * (1.8 + Double(bIdx % 3) * 0.45)).truncatingRemainder(dividingBy: 360.0)
            let el = 13.5 + Double(bIdx % 3) * 4.5 + sin(t * 0.55 + Double(bIdx) * 1.4) * 2.2
            let azR = Float(az * degToRad)
            let elR = Float(el * degToRad)
            let enu = SIMD3<Float>(cos(elR) * sin(azR), cos(elR) * cos(azR), sin(elR))
            if let p = project(enu: enu, size: size) {
                let wingSpan: CGFloat = (7.5 + CGFloat(bIdx % 2) * 2.5) * scaleMul
                let flap = CGFloat(sin(t * 4.8 + Double(bIdx) * 2.1) * 3.2) * scaleMul
                var bird = Path()
                bird.move(to: CGPoint(x: p.x - wingSpan, y: p.y + flap))
                bird.addQuadCurve(
                    to: CGPoint(x: p.x, y: p.y),
                    control: CGPoint(x: p.x - wingSpan * 0.45, y: p.y - 3.0 * scaleMul + flap * 0.3)
                )
                bird.addQuadCurve(
                    to: CGPoint(x: p.x + wingSpan, y: p.y + flap),
                    control: CGPoint(x: p.x + wingSpan * 0.45, y: p.y - 3.0 * scaleMul + flap * 0.3)
                )
                ctx.stroke(bird, with: .color(Color(red: 0.08, green: 0.14, blue: 0.20).opacity(0.75 * dayFade)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
        }

        // 3. Peaceful silhouetted kayaker gliding across the sparkling northern alpine lake
        let kayakAz = 6.0 + sin(t * 0.07) * 14.0
        let kayakEl = -5.2
        let kAzR = Float(kayakAz * degToRad)
        let kElR = Float(kayakEl * degToRad)
        let kEnu = SIMD3<Float>(cos(kElR) * sin(kAzR), cos(kElR) * cos(kAzR), sin(kElR))
        if let kp = project(enu: kEnu, size: size) {
            let dir: CGFloat = cos(t * 0.07) >= 0 ? 1.0 : -1.0
            let bw: CGFloat = 15.0 * scaleMul
            // Delicate V-shaped wake trailing behind the kayak
            var wake = Path()
            wake.move(to: CGPoint(x: kp.x - dir * bw * 0.8, y: kp.y + 1.5 * scaleMul))
            wake.addLine(to: CGPoint(x: kp.x - dir * bw * 2.8, y: kp.y - 2.2 * scaleMul))
            wake.move(to: CGPoint(x: kp.x - dir * bw * 0.8, y: kp.y + 1.5 * scaleMul))
            wake.addLine(to: CGPoint(x: kp.x - dir * bw * 2.8, y: kp.y + 5.2 * scaleMul))
            ctx.stroke(wake, with: .color(Color.white.opacity(0.45 * dayFade)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))

            // Kayak hull silhouette
            var hull = Path()
            hull.move(to: CGPoint(x: kp.x - bw, y: kp.y))
            hull.addQuadCurve(to: CGPoint(x: kp.x + bw, y: kp.y), control: CGPoint(x: kp.x, y: kp.y + 4.5 * scaleMul))
            hull.closeSubpath()
            ctx.fill(hull, with: .color(Color(red: 0.14, green: 0.22, blue: 0.26).opacity(0.92 * dayFade)))

            // Paddler silhouette + gentle paddle motion
            let headR: CGFloat = 2.0 * scaleMul
            ctx.fill(
                Path(ellipseIn: CGRect(x: kp.x - headR, y: kp.y - 8.5 * scaleMul, width: headR * 2, height: headR * 2)),
                with: .color(Color(red: 0.12, green: 0.18, blue: 0.22).opacity(0.92 * dayFade))
            )
            var torso = Path()
            torso.move(to: CGPoint(x: kp.x, y: kp.y - 6.5 * scaleMul))
            torso.addLine(to: CGPoint(x: kp.x, y: kp.y - 0.5 * scaleMul))
            ctx.stroke(torso, with: .color(Color(red: 0.12, green: 0.18, blue: 0.22).opacity(0.92 * dayFade)), style: StrokeStyle(lineWidth: 2.6 * scaleMul, lineCap: .round))

            let pAngle = CGFloat(sin(t * 2.6) * 0.55)
            let pLen: CGFloat = 9.0 * scaleMul
            var paddle = Path()
            paddle.move(to: CGPoint(x: kp.x - cos(pAngle) * pLen, y: kp.y - 3.5 * scaleMul - sin(pAngle) * pLen))
            paddle.addLine(to: CGPoint(x: kp.x + cos(pAngle) * pLen, y: kp.y - 3.5 * scaleMul + sin(pAngle) * pLen))
            ctx.stroke(paddle, with: .color(Color(red: 0.22, green: 0.28, blue: 0.30).opacity(0.85 * dayFade)), style: StrokeStyle(lineWidth: 1.1 * scaleMul, lineCap: .round))
        }

        // 4. Two distant silhouetted hikers enjoying the scenic overlook ridge (az 215° & 217°)
        let hikerConfigs: [(Double, CGFloat)] = [(214.5, 1.0), (216.6, 0.90)]
        for (hAz, hScale) in hikerConfigs {
            let hEl = hillElevationDeg(azDeg: hAz) + 0.15
            let hAzR = Float(hAz * degToRad)
            let hElR = Float(hEl * degToRad)
            let hEnu = SIMD3<Float>(cos(hElR) * sin(hAzR), cos(hElR) * cos(hAzR), sin(hElR))
            if let hp = project(enu: hEnu, size: size) {
                let s = scaleMul * hScale
                let col = Color(red: 0.08, green: 0.18, blue: 0.12).opacity(0.90 * dayFade)
                // Head
                let hr: CGFloat = 2.0 * s
                ctx.fill(Path(ellipseIn: CGRect(x: hp.x - hr, y: hp.y - 13.5 * s, width: hr * 2, height: hr * 2)), with: .color(col))
                // Body & legs
                var fig = Path()
                fig.move(to: CGPoint(x: hp.x, y: hp.y - 11.2 * s))
                fig.addLine(to: CGPoint(x: hp.x, y: hp.y - 4.8 * s))
                fig.move(to: CGPoint(x: hp.x, y: hp.y - 5.2 * s))
                fig.addLine(to: CGPoint(x: hp.x - 2.2 * s, y: hp.y))
                fig.move(to: CGPoint(x: hp.x, y: hp.y - 5.2 * s))
                fig.addLine(to: CGPoint(x: hp.x + 2.2 * s, y: hp.y))
                ctx.stroke(fig, with: .color(col), style: StrokeStyle(lineWidth: 2.0 * s, lineCap: .round))
            }
        }
    }

    private func drawGridAndHorizon(ctx: GraphicsContext, size: CGSize) {
        let degToRad = Self.degToRad
        if showAltAzGrid {
            var gridPath = Path()
            for alt in stride(from: 15.0, through: 75.0, by: 15.0) {
                let aR: Float = Float(alt * degToRad)
                var prev: CGPoint? = nil
                for az in stride(from: 0.0, through: 360.0, by: 10.0) {
                    let zR: Float = Float(az * degToRad)
                    let vec = SIMD3<Float>(cos(aR) * sin(zR), cos(aR) * cos(zR), sin(aR))
                    if let p = project(enu: vec, size: size) {
                        if let pr = prev, hypot(p.x - pr.x, p.y - pr.y) < size.width * 0.45 {
                            gridPath.move(to: pr); gridPath.addLine(to: p)
                        }
                        prev = p
                    } else { prev = nil }
                }
            }
            for az in stride(from: 0.0, to: 360.0, by: 30.0) {
                let zR: Float = Float(az * degToRad)
                var prev: CGPoint? = nil
                for alt in stride(from: 0.0, through: 85.0, by: 10.0) {
                    let aR: Float = Float(alt * degToRad)
                    let vec = SIMD3<Float>(cos(aR) * sin(zR), cos(aR) * cos(zR), sin(aR))
                    if let p = project(enu: vec, size: size) {
                        if let pr = prev, hypot(p.x - pr.x, p.y - pr.y) < size.width * 0.45 {
                            gridPath.move(to: pr); gridPath.addLine(to: p)
                        }
                        prev = p
                    } else { prev = nil }
                }
            }
            ctx.stroke(gridPath, with: .color(.cyan.opacity(0.12)), lineWidth: 0.6)
        }

        var hPath = Path()
        var prevH: CGPoint? = nil
        for deg in stride(from: 0, through: 360, by: 5) {
            let rad: Float = Float(Double(deg) * degToRad)
            if let p = project(enu: SIMD3<Float>(sin(rad), cos(rad), 0), size: size) {
                if let pr = prevH, hypot(p.x - pr.x, p.y - pr.y) < size.width * 0.5 {
                    hPath.move(to: pr); hPath.addLine(to: p)
                }
                prevH = p
            } else { prevH = nil }
        }
        ctx.stroke(hPath, with: .color(Color(red: 0.45, green: 0.72, blue: 1.0).opacity(0.28)), lineWidth: 1.0)
        let cardinals: [(String, Double)] = [("N",0),("NE",45),("E",90),("SE",135),("S",180),("SW",225),("W",270),("NW",315)]
        for (lbl, az) in cardinals {
            let rad: Float = Float(az * degToRad)
            if let p = project(enu: SIMD3<Float>(sin(rad), cos(rad), 0.025), size: size) {
                ctx.draw(Text(lbl).font(.system(size: 11, weight: .bold)).foregroundColor(.white.opacity(0.75)), at: p)
            }
        }
    }

    private func drawConstellations(ctx: GraphicsContext, size: CGSize, eqToEnu: simd_float3x3, t: TimeInterval) {
        guard showConstellations else { return }
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

        var focusId: String? = nil
        var bestFocusDist: CGFloat = 175.0
        for c in Self.allConstellations {
            let enu = eqToEnu * c.labelVec
            if !seeThroughGround && enu.z < -0.05 { continue }
            if let lp = project(enu: enu, size: size) {
                let d = hypot(lp.x - center.x, lp.y - center.y)
                if d < bestFocusDist { bestFocusDist = d; focusId = c.id }
            }
        }

        var dimPath = Path()
        var focusPath = Path()
        var focusNodes: [CGPoint] = []
        var focusSegs: [(CGPoint, CGPoint)] = []
        var placedLabels: [CGPoint] = []

        for c in Self.allConstellations {
            let isFocus = (c.id == focusId)
            for poly in c.polylines {
                var prev: CGPoint? = nil
                for v in poly {
                    let enu = eqToEnu * v
                    if !seeThroughGround && enu.z < -0.02 { prev = nil; continue }
                    if let p = project(enu: enu, size: size) {
                        if let pr = prev, hypot(p.x - pr.x, p.y - pr.y) < size.width * 0.65 {
                            if isFocus {
                                focusPath.move(to: pr); focusPath.addLine(to: p)
                                focusSegs.append((pr, p))
                            } else {
                                dimPath.move(to: pr); dimPath.addLine(to: p)
                            }
                        }
                        if isFocus { focusNodes.append(p) }
                        prev = p
                    } else { prev = nil }
                }
            }
            if showLabels && (isFocus || fovDeg < 74.0) {
                let enuL = eqToEnu * c.labelVec
                if seeThroughGround || enuL.z >= 0.0, let lp = project(enu: enuL, size: size) {
                    let tooClose = !isFocus && placedLabels.contains { existing in
                        abs(existing.x - lp.x) < 64.0 && abs(existing.y - lp.y) < 18.0
                    }
                    if !tooClose {
                        placedLabels.append(lp)
                        let isDay = effectiveDaylightFactor() >= 0.5 || arMode
                        let lblColor = isFocus
                            ? Color.white.opacity(0.98)
                            : (isDay
                                ? Color.white.opacity(0.72)
                                : Color(red: 0.55, green: 0.68, blue: 0.88).opacity(0.46))
                        ctx.draw(
                            Text(c.name.uppercased())
                                .font(.system(size: isFocus ? 11.5 : 9.2, weight: isFocus ? .semibold : .medium))
                                .tracking(1.1)
                                .foregroundColor(lblColor),
                            at: lp
                        )
                    }
                }
            }
        }

        let isDaySky = effectiveDaylightFactor() >= 0.5 || arMode
        let dimLineColor = isDaySky
            ? Color.white.opacity(0.40)
            : Color(red: 0.52, green: 0.70, blue: 0.96).opacity(0.22)
        ctx.stroke(dimPath, with: .color(dimLineColor), lineWidth: isDaySky ? 1.0 : 0.85)

        if !focusPath.isEmpty {
            let pulse = 0.75 + 0.25 * sin(t * 1.4)
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 6))
                layer.stroke(focusPath, with: .color(Color(red: 0.50, green: 0.82, blue: 1.0).opacity(0.62 * pulse)), lineWidth: 3.8)
            }
            ctx.stroke(focusPath, with: .color(Color(red: 0.84, green: 0.95, blue: 1.0).opacity(0.88)), lineWidth: 1.35)

            // Travelling luminous starlight motes gliding along the focused constellation
            if showSurreal3D {
                for (idx, seg) in focusSegs.enumerated() {
                    let phase = (t * 0.28 + Double(idx) * 0.23).truncatingRemainder(dividingBy: 1.0)
                    let px = seg.0.x + (seg.1.x - seg.0.x) * CGFloat(phase)
                    let py = seg.0.y + (seg.1.y - seg.0.y) * CGFloat(phase)
                    let r: CGFloat = 5.5
                    let grad = Gradient(colors: [.white.opacity(0.9), Color.cyan.opacity(0.45), .clear])
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)),
                        with: .radialGradient(grad, center: CGPoint(x: px, y: py), startRadius: 0.5, endRadius: r)
                    )
                }
            }

            for node in focusNodes {
                ctx.fill(Path(ellipseIn: CGRect(x: node.x - 2.2, y: node.y - 2.2, width: 4.4, height: 4.4)), with: .color(.white.opacity(0.9)))
            }
        }
    }

    private func drawSurrealDeepSky(ctx: GraphicsContext, dso: SkyObjectInfo, p: CGPoint, t: TimeInterval) {
        let zoomBoost: CGFloat = CGFloat(max(0.85, min(2.4, 72.0 / fovDeg)))
        let isGalaxy = dso.category.lowercased().contains("galaxy")
        let breath = 0.88 + 0.12 * sin(t * 0.7 + Double(dso.mag))

        if isGalaxy && showSurreal3D {
            // Surreal slowly rotating tilted spiral galaxy portal
            let rot = t * 0.14
            let rOuter: CGFloat = 18.0 * zoomBoost
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 5.5))
                layer.translateBy(x: p.x, y: p.y)
                layer.rotate(by: .radians(-0.45))
                layer.scaleBy(x: 1.0, y: 0.44)
                for arm in 0..<2 {
                    var armPath = Path()
                    let baseAng = rot + Double(arm) * Double.pi
                    for step in 0...22 {
                        let u = Double(step) / 22.0
                        let ang = baseAng + u * 3.1
                        let rad = CGFloat(u) * rOuter
                        let pt = CGPoint(x: cos(ang) * rad, y: sin(ang) * rad)
                        if step == 0 { armPath.move(to: pt) } else { armPath.addLine(to: pt) }
                    }
                    layer.stroke(armPath, with: .color(Color(red: 0.62, green: 0.78, blue: 1.0).opacity(0.45 * breath)), lineWidth: 3.2)
                }
                let coreGrad = Gradient(colors: [Color(red: 1.0, green: 0.94, blue: 0.80).opacity(0.85), Color(red: 0.68, green: 0.72, blue: 1.0).opacity(0.28), .clear])
                layer.fill(
                    Path(ellipseIn: CGRect(x: -rOuter * 0.7, y: -rOuter * 0.7, width: rOuter * 1.4, height: rOuter * 1.4)),
                    with: .radialGradient(coreGrad, center: .zero, startRadius: 1, endRadius: rOuter * 0.7)
                )
            }
        } else {
            // Breathing volumetric surreal nebula cloud
            let rNeb: CGFloat = 16.0 * zoomBoost * CGFloat(breath)
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 7))
                let offset1 = CGPoint(x: p.x + CGFloat(cos(t * 0.35)) * 3.0, y: p.y + CGFloat(sin(t * 0.35)) * 2.5)
                let offset2 = CGPoint(x: p.x - CGFloat(cos(t * 0.28)) * 3.0, y: p.y - CGFloat(sin(t * 0.28)) * 2.5)
                let grad1 = Gradient(colors: [Color(red: 0.78, green: 0.32, blue: 0.85).opacity(0.42), Color(red: 0.32, green: 0.55, blue: 0.95).opacity(0.16), .clear])
                let grad2 = Gradient(colors: [Color(red: 0.22, green: 0.82, blue: 0.92).opacity(0.35), .clear])
                layer.fill(Path(ellipseIn: CGRect(x: offset1.x - rNeb, y: offset1.y - rNeb, width: rNeb * 2, height: rNeb * 2)),
                           with: .radialGradient(grad1, center: offset1, startRadius: 1, endRadius: rNeb))
                layer.fill(Path(ellipseIn: CGRect(x: offset2.x - rNeb * 0.85, y: offset2.y - rNeb * 0.85, width: rNeb * 1.7, height: rNeb * 1.7)),
                           with: .radialGradient(grad2, center: offset2, startRadius: 1, endRadius: rNeb * 0.85))
            }
        }
        ctx.draw(Text(dso.name).font(.system(size: 9.5, weight: .medium)).foregroundColor(Color(red: 0.82, green: 0.78, blue: 1.0).opacity(0.88)), at: CGPoint(x: p.x, y: p.y + 15 * zoomBoost * 0.7))
    }

    private func drawSurrealPlanet(ctx: GraphicsContext, body: SkyObjectInfo, p: CGPoint, t: TimeInterval) {
        let zoomBoost: CGFloat = CGFloat(max(0.95, min(2.3, 68.0 / fovDeg)))
        let isSun = body.name == "Sun"
        let isMoon = body.name == "Moon"
        let isSaturn = body.name == "Saturn"
        let isJupiter = body.name == "Jupiter"
        let isMars = body.name == "Mars"

        let r: CGFloat = (isSun ? 13 : (isMoon ? 11.5 : (isJupiter ? 8.5 : (isSaturn ? 7.5 : 6.0)))) * zoomBoost
        let haloR: CGFloat = r * 3.4

        let baseColor: Color = isSun
            ? Color(red: 1.0, green: 0.93, blue: 0.65)
            : (isMoon ? Color(red: 0.90, green: 0.92, blue: 0.96)
            : (isMars ? Color(red: 0.94, green: 0.48, blue: 0.30)
            : (isSaturn ? Color(red: 0.95, green: 0.84, blue: 0.62)
            : (isJupiter ? Color(red: 0.96, green: 0.86, blue: 0.70)
            : Color(red: 0.95, green: 0.90, blue: 0.76)))))

        // Ethereal outer atmospheric bloom halo
        let haloGrad = Gradient(colors: [baseColor.opacity(0.52), baseColor.opacity(0.14), .clear])
        ctx.fill(
            Path(ellipseIn: CGRect(x: p.x - haloR, y: p.y - haloR, width: haloR * 2, height: haloR * 2)),
            with: .radialGradient(haloGrad, center: p, startRadius: r * 0.45, endRadius: haloR)
        )

        // Saturn back rings (drawn behind sphere)
        if isSaturn && showSurreal3D {
            drawSaturnRings(ctx: ctx, p: p, r: r, t: t, frontHalf: false)
        }

        // 3D Lit Sphere with off-center specular highlight & shadow limb darkening
        let sphereRect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
        let lightCenter = CGPoint(x: p.x - r * 0.34, y: p.y - r * 0.32)
        let sphereGrad = Gradient(colors: [
            Color.white.opacity(isSun ? 1.0 : 0.92),
            baseColor,
            baseColor.opacity(0.55),
            Color.black.opacity(isSun ? 0.0 : 0.72)
        ])
        ctx.fill(
            Path(ellipseIn: sphereRect),
            with: .radialGradient(sphereGrad, center: lightCenter, startRadius: r * 0.05, endRadius: r * 1.45)
        )

        // Slowly rotating 3D cloud bands on Jupiter / lunar maria on Moon / dust sheen on Mars
        if showSurreal3D && (isJupiter || isMoon || isMars) {
            ctx.drawLayer { layer in
                layer.clip(to: Path(ellipseIn: sphereRect))
                if isJupiter {
                    let drift = CGFloat((t * 2.2).truncatingRemainder(dividingBy: Double(r * 2.0))) - r
                    for bandIdx in [-0.45, -0.15, 0.18, 0.48] {
                        let by = p.y + CGFloat(bandIdx) * r
                        let bRect = CGRect(x: p.x - r * 1.2, y: by - r * 0.10, width: r * 2.4, height: r * 0.18)
                        let bandCol = bandIdx > 0 ? Color(red: 0.72, green: 0.42, blue: 0.24).opacity(0.42) : Color(red: 0.85, green: 0.64, blue: 0.42).opacity(0.34)
                        layer.fill(Path(bRect), with: .color(bandCol))
                    }
                    // Slowly rotating Great Red Spot
                    let spotRect = CGRect(x: p.x + drift - r * 0.26, y: p.y + r * 0.16, width: r * 0.52, height: r * 0.28)
                    layer.fill(Path(ellipseIn: spotRect), with: .color(Color(red: 0.82, green: 0.34, blue: 0.22).opacity(0.55)))
                } else if isMoon {
                    let m1 = CGRect(x: p.x - r * 0.55, y: p.y - r * 0.42, width: r * 0.65, height: r * 0.55)
                    let m2 = CGRect(x: p.x + r * 0.05, y: p.y - r * 0.15, width: r * 0.52, height: r * 0.60)
                    layer.fill(Path(ellipseIn: m1), with: .color(Color.black.opacity(0.18)))
                    layer.fill(Path(ellipseIn: m2), with: .color(Color.black.opacity(0.14)))
                }
            }
        }

        // Saturn front rings (drawn in front of sphere)
        if isSaturn && showSurreal3D {
            drawSaturnRings(ctx: ctx, p: p, r: r, t: t, frontHalf: true)
        }

        // Soft rim glow
        ctx.stroke(Path(ellipseIn: sphereRect), with: .color(baseColor.opacity(0.45)), lineWidth: 0.8)

        ctx.draw(
            Text(body.name).font(.system(size: 11.5, weight: .medium)).foregroundColor(.white.opacity(0.94)),
            at: CGPoint(x: p.x + r + (isSaturn ? 22 : 16), y: p.y)
        )
    }

    private func drawSaturnRings(ctx: GraphicsContext, p: CGPoint, r: CGFloat, t: TimeInterval, frontHalf: Bool) {
        let tilt = -0.34 + 0.04 * sin(t * 0.25)
        ctx.drawLayer { layer in
            layer.translateBy(x: p.x, y: p.y)
            layer.rotate(by: .radians(tilt))
            let startAng: Angle = frontHalf ? .degrees(0) : .degrees(180)
            let endAng: Angle = frontHalf ? .degrees(180) : .degrees(360)
            layer.scaleBy(x: 1.0, y: 0.36)
            for (mul, lw, op) in [(1.55, 2.2, 0.52), (1.92, 2.8, 0.68), (2.25, 1.4, 0.36)] {
                var ring = Path()
                ring.addArc(center: .zero, radius: r * CGFloat(mul), startAngle: startAng, endAngle: endAng, clockwise: false)
                layer.stroke(ring, with: .color(Color(red: 0.96, green: 0.88, blue: 0.72).opacity(op)), lineWidth: CGFloat(lw))
            }
        }
    }

    private func drawObjectsAndAudio(ctx: GraphicsContext, size: CGSize, eqToEnu: simd_float3x3, solarSystem: [SkyObjectInfo], t: TimeInterval) {
        if showDeepSky && fovDeg < 88 {
            for dso in SkyLoreCatalog.deepSkyObjects {
                let enu = eqToEnu * dso.eqVec
                if !seeThroughGround && enu.z < -0.02 { continue }
                if let p = project(enu: enu, size: size) {
                    drawSurrealDeepSky(ctx: ctx, dso: dso, p: p, t: t)
                }
            }
        }

        if showLabels {
            var placedStarLabels: [CGPoint] = []
            for st in SkyLoreCatalog.brightStars where (fovDeg < 48 || st.mag < 1.55) {
                let enu = eqToEnu * st.eqVec
                if !seeThroughGround && enu.z < 0.0 { continue }
                if let p = project(enu: enu, size: size) {
                    let pt = CGPoint(x: p.x + 11, y: p.y - 6)
                    let overlap = placedStarLabels.contains { abs($0.x - pt.x) < 52.0 && abs($0.y - pt.y) < 16.0 }
                    if !overlap {
                        placedStarLabels.append(pt)
                        ctx.draw(Text(st.name).font(.system(size: 10.2, weight: .regular)).foregroundColor(.white.opacity(0.78)), at: pt)
                    }
                }
            }
        }

        for body in solarSystem {
            let enu = eqToEnu * body.eqVec
            if !seeThroughGround && enu.z < -0.02 { continue }
            if let p = project(enu: enu, size: size) {
                drawSurrealPlanet(ctx: ctx, body: body, p: p, t: t)
            }
        }

        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        var nearest: (SkyObjectInfo, Bool, CGFloat)? = nil
        var checkPool: [(SkyObjectInfo, Bool)] = solarSystem.map { ($0, false) }
        checkPool += SkyLoreCatalog.brightStars.map { ($0, false) }
        if showDeepSky { checkPool += SkyLoreCatalog.deepSkyObjects.map { ($0, true) } }
        for (obj, isDso) in checkPool {
            let enu = eqToEnu * obj.eqVec
            if !seeThroughGround && enu.z < -0.02 { continue }
            if let p = project(enu: enu, size: size) {
                let d = hypot(p.x - center.x, p.y - center.y)
                if d < 28, (nearest == nil || d < nearest!.2) {
                    nearest = (obj, isDso, d)
                }
            }
        }
        if let hit = nearest {
            DispatchQueue.main.async {
                audio.triggerStarPanChime(objectId: hit.0.id, mag: hit.0.mag, bv: hit.0.bv, isDeepSky: hit.1)
            }
        }
    }

    private func formatClock(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f.string(from: date)
    }

    private var searchSheet: some View {
        NavigationStack {
            List {
                let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let filtered = allInspectableObjects().filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.category.lowercased().contains(q) }
                ForEach(filtered) { obj in
                    Button(action: { centerOn(obj) }) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(obj.name).font(.headline).foregroundColor(.primary)
                            Text("\(obj.category) · \(obj.distance)").font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Find Star, Planet or Nebula")
            .searchable(text: $searchQuery, prompt: "Sirius, Orion, Saturn, Andromeda…")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { showSearch = false } } }
        }
    }

    private var preferencesSheet: some View {
        NavigationStack {
            Form {
                Section(header: Text("Observer Location")) {
                    HStack {
                        Image(systemName: tracker.usingLiveGPS ? "location.fill" : "mappin.and.ellipse")
                            .foregroundColor(.cyan)
                        Text(tracker.locationStatusLabel)
                            .font(.footnote.monospaced())
                        Spacer()
                        Button("Live GPS") {
                            tracker.requestLiveGPS()
                            locationFeedback = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    HStack {
                        TextField("City or coords (e.g. 41.48, -81.84)", text: $locationInput)
                            .textInputAutocapitalization(.words)
                        Button("Go") { applyManualLocation() }
                            .buttonStyle(.bordered)
                    }
                    if !locationFeedback.isEmpty {
                        Text(locationFeedback).font(.caption).foregroundColor(.secondary)
                    }
                }

                Section(header: Text("Environment & Real Sky AR")) {
                    Toggle(isOn: Binding(
                        get: { showOutdoorLandscape && !arMode },
                        set: { enabled in
                            showOutdoorLandscape = enabled
                            if enabled { arMode = false }
                        }
                    )) {
                        VStack(alignment: .leading) {
                            Text("Virtual Outdoor Environment")
                            Text("360° mountains, pines & lake hiding your room").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $arMode) {
                        VStack(alignment: .leading) {
                            Text("Live Camera AR (Outside Mode)")
                            Text("Disable virtual scenery & see the real outside sky").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    if arMode {
                        Toggle(isOn: $autoOpticalLock) {
                            VStack(alignment: .leading) {
                                Text("Auto-Lock to Moon / Sun")
                                Text("Locks onto Sun by day & Moon by night; gyro holds when hidden").font(.caption).foregroundColor(.secondary)
                            }
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Camera Blend (\(Int(arCameraOpacity * 100))%)").font(.caption).foregroundColor(.secondary)
                            Slider(value: $arCameraOpacity, in: 0.25...1.0)
                        }
                    }
                    Picker("Sky Time Theme", selection: $lightingMode) {
                        ForEach(SkyLightingMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    Toggle(isOn: $showSurreal3D) {
                        VStack(alignment: .leading) {
                            Text("Animated 3D Visuals")
                            Text("Rotating 3D planets, rings, galaxies & starlight").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $showMeteors) {
                        VStack(alignment: .leading) {
                            Text("Shooting Stars")
                            Text("Occasional high-altitude meteors").font(.caption).foregroundColor(.secondary)
                        }
                    }
                }

                Section(header: Text("Sky Layers")) {
                    Toggle(isOn: $showConstellations) {
                        VStack(alignment: .leading) {
                            Text("Constellations")
                            Text("All 88 IAU lines & center focus glow").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $showAurora) {
                        VStack(alignment: .leading) {
                            Text("Aurora Borealis")
                            Text("Ethereal animated northern lights").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $showMilkyWay) {
                        VStack(alignment: .leading) {
                            Text("Milky Way")
                            Text("Galactic dust band").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $showDeepSky) {
                        VStack(alignment: .leading) {
                            Text("Deep Sky Objects")
                            Text("Swirling galaxies & volumetric nebulae").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $showAtmosphere) {
                        VStack(alignment: .leading) {
                            Text("Atmosphere & Twilight")
                            Text("Realistic daylight & dusk glow").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $seeThroughGround) {
                        VStack(alignment: .leading) {
                            Text("See Through Ground")
                            Text("Show stars below the horizon").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $showAltAzGrid) {
                        VStack(alignment: .leading) {
                            Text("Altitude / Azimuth Grid")
                            Text("Celestial coordinate lines").font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Sky Preferences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showPreferences = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func arCameraLayer(size: CGSize) -> some View {
        let anchor = activeOpticalAnchor()
        let expectedPt: CGPoint? = anchor.flatMap { project(enu: $0.enu, size: size) }
        let gatePts: CGFloat = opticalLockActive ? (size.width * 0.14) : (size.width * 0.24)
        ZStack {
            Color.black.ignoresSafeArea()
            ARCameraView(
                isActive: arMode,
                zoomFactor: arZoomFactor,
                opticalTrackingEnabled: autoOpticalLock && tracker.compassTracking && (expectedPt != nil),
                expectedAnchorScreenPt: expectedPt,
                gateRadiusPts: gatePts,
                isSunTarget: anchor?.isSun ?? false,
                onOpticalFovDetected: { detectedFov in
                    arBaseFov = detectedFov
                    if arMode {
                        fovDeg = detectedFov / Float(arZoomFactor)
                        baseFov = fovDeg
                    }
                },
                onAnchorDetected: { pt, conf in
                    handleOpticalDetection(detectedPt: pt, confidence: conf, viewSize: size)
                }
            )
            .opacity(arCameraOpacity)
            .ignoresSafeArea()
        }
    }

    private var arOpticalStatusBar: some View {
        let anchor = activeOpticalAnchor()
        let targetName = anchor?.name ?? lockedAnchorName
        let statusText: String = {
            if tapSnapMode { return "Tap the real \(targetName) on screen" }
            if opticalLockActive { return "Locked to \(targetName)" }
            if hasEverLocked { return "\(targetName) Locked (Gyro Hold)" }
            if anchor != nil { return "Point at \(targetName) to Auto-Lock" }
            return "Gyro True North"
        }()
        let dotColor: Color = opticalLockActive ? .green : (hasEverLocked ? .cyan : .orange)
        let hasOffset = abs(tracker.manualAzOffsetDeg) > 0.25 || abs(tracker.manualElOffsetDeg) > 0.25

        return HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle().fill(dotColor).frame(width: 7, height: 7)
                Text(statusText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())

            if anchor != nil {
                Button(action: { tapSnapMode.toggle() }) {
                    Text(tapSnapMode ? "Cancel" : "Tap \(targetName)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(tapSnapMode ? .yellow : .cyan)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }

            if hasOffset {
                Button(action: {
                    tracker.resetOpticalOffsets()
                    hasEverLocked = false
                    opticalLockActive = false
                }) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(6)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }
        }
        .padding(.top, 6)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 0. Live Rear Camera AR OR Real-Time Day/Twilight/Night Sky Dome
                if arMode {
                    arCameraLayer(size: geo.size)
                } else {
                    skyDomeGradient(daylight: showAtmosphere ? effectiveDaylightFactor() : 0.0)
                        .ignoresSafeArea()
                }

                // 1. 60fps Metal 2.43M-Star GPU Sky (transparent over camera in AR Mode)
                MetalSkyView(
                    tracker: tracker,
                    fovDeg: $fovDeg,
                    seeThroughGround: $seeThroughGround,
                    arMode: $arMode,
                    loadedStarCount: $starCount
                )
                .ignoresSafeArea()

                // 2. Surreal 3D Animated Overlay
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, size in
                        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)
                        let solarSystem = SkyLoreCatalog.liveSolarSystem()
                        drawSoftBands(ctx: ctx, size: size, eqToEnu: eqToEnu, solarSystem: solarSystem, t: t)
                        if showOutdoorLandscape && !arMode {
                            drawHorizonAirglow(ctx: ctx, size: size, daylight: effectiveDaylightFactor(), groundAlpha: seeThroughGround ? 0.48 : 1.0)
                        }
                        drawGridAndHorizon(ctx: ctx, size: size)
                        drawConstellations(ctx: ctx, size: size, eqToEnu: eqToEnu, t: t)
                        drawObjectsAndAudio(ctx: ctx, size: size, eqToEnu: eqToEnu, solarSystem: solarSystem, t: t)
                        drawOutdoorLandscape(ctx: ctx, size: size, t: t)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

                // 3. Touch-Locked Gesture Layer
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { pt in
                        if tapSnapMode && arMode {
                            snapAnchorToTap(at: pt, in: geo.size)
                        } else {
                            handleTap(at: pt, in: geo.size)
                        }
                    }
                    .gesture(
                        MagnificationGesture()
                            .onChanged { val in
                                if arMode {
                                    let z = max(1.0, min(5.0, baseArZoom * val))
                                    arZoomFactor = z
                                    fovDeg = arBaseFov / Float(z)
                                } else {
                                    fovDeg = max(8.0, min(105.0, baseFov / Float(val)))
                                }
                            }
                            .onEnded { _ in
                                if arMode {
                                    baseArZoom = arZoomFactor
                                    baseFov = fovDeg
                                } else {
                                    baseFov = fovDeg
                                }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12)
                            .onChanged { val in
                                if arMode && tracker.compassTracking {
                                    if dragStartAzOffset == nil {
                                        dragStartAzOffset = tracker.manualAzOffsetDeg
                                        dragStartElOffset = tracker.manualElOffsetDeg
                                    }
                                    let degPerPt = Double(fovDeg) / max(320.0, Double(geo.size.width))
                                    let nextAz = (dragStartAzOffset ?? 0.0) - Double(val.translation.width) * degPerPt * 0.65
                                    let nextEl = (dragStartElOffset ?? 0.0) + Double(val.translation.height) * degPerPt * 0.65
                                    tracker.manualAzOffsetDeg = max(-40.0, min(40.0, nextAz))
                                    tracker.manualElOffsetDeg = max(-20.0, min(20.0, nextEl))
                                    return
                                }
                                guard !tracker.compassTracking else { return }
                                if dragStartAz == nil {
                                    dragStartAz = tracker.azimuthDeg
                                    dragStartEl = tracker.elevationDeg
                                }
                                let degPerPt = Double(fovDeg) / max(320.0, Double(geo.size.width))
                                tracker.updateManualCamera(
                                    azDeg: (dragStartAz ?? tracker.azimuthDeg) - Double(val.translation.width) * degPerPt,
                                    elDeg: (dragStartEl ?? tracker.elevationDeg) + Double(val.translation.height) * degPerPt
                                )
                            }
                            .onEnded { _ in
                                dragStartAz = nil
                                dragStartEl = nil
                                dragStartAzOffset = nil
                                dragStartElOffset = nil
                            }
                    )

                // 4. Clean Floating Glass HUD
                VStack {
                    HStack(spacing: 10) {
                        HStack(spacing: 9) {
                            Circle()
                                .fill(arMode ? Color.cyan : (tracker.usingLiveGPS ? Color.green : Color.cyan))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(arMode ? "Camera · \(formatClock(Date()))" : (showOutdoorLandscape ? "Outdoors · \(formatClock(Date()))" : formatClock(Date())))
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.white)
                                Text(String(format: "GPS (%.2f°, %.2f°) · %.2fM★", tracker.latitude, tracker.longitude, Double(starCount) / 1_000_000.0))
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.white.opacity(0.78))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 0.8))

                        Spacer()

                        Button(action: { showSearch = true }) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundColor(.white)
                                .frame(width: 40, height: 40)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 0.8))
                        }

                        Button(action: { showPreferences = true }) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundColor(.white)
                                .frame(width: 40, height: 40)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 0.8))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)

                    if arMode {
                        arOpticalStatusBar
                    }

                    Spacer()

                    if let obj = selectedObject {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(obj.name).font(.headline).foregroundColor(.white)
                                    Text("\(obj.category) · Mag \(String(format: "%.2f", obj.mag)) · \(obj.distance)")
                                        .font(.caption).foregroundColor(.cyan)
                                }
                                Spacer()
                                Button(action: { selectedObject = nil }) {
                                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundColor(.white.opacity(0.7))
                                }
                            }
                            Text(obj.spectralOrType).font(.caption2.monospaced()).foregroundColor(.yellow.opacity(0.9))
                            Text(obj.science).font(.caption).foregroundColor(.white.opacity(0.92))
                            Divider().background(.white.opacity(0.2))
                            Text("Mythology & Lore").font(.caption2.bold()).foregroundColor(.purple.opacity(0.95))
                            Text(obj.lore).font(.caption).foregroundColor(.white.opacity(0.85))
                        }
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                        .padding(.horizontal, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // Bottom Glass Pill Dock (Compass | AR Camera | Ambient Audio | Night | Eye)
                    HStack(spacing: 16) {
                        Button(action: { tracker.toggleCompassTracking() }) {
                            HStack(spacing: 5) {
                                Image(systemName: tracker.compassTracking ? "safari" : "hand.draw")
                                Text(tracker.compassTracking ? "Compass" : "Drag")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundColor(tracker.compassTracking ? .white : .white.opacity(0.75))
                        }

                        Divider().frame(height: 18).background(.white.opacity(0.25))

                        Button(action: { toggleARMode() }) {
                            HStack(spacing: 4) {
                                Image(systemName: arMode ? "camera.viewfinder" : "mountain.2.fill")
                                Text(arMode ? "Camera" : "Outdoors").font(.system(size: 12.5, weight: .bold))
                            }
                            .foregroundColor(.cyan)
                        }

                        Button(action: { audio.toggle() }) {
                            Image(systemName: audio.isPlaying ? "music.note" : "speaker.slash")
                                .font(.system(size: 15.5))
                                .foregroundColor(audio.isPlaying ? .cyan : .white.opacity(0.8))
                        }

                        Button(action: { nightVision.toggle() }) {
                            Image(systemName: "moon.fill")
                                .font(.system(size: 14.5))
                                .foregroundColor(nightVision ? .red : .white.opacity(0.8))
                        }

                        Button(action: { seeThroughGround.toggle() }) {
                            Image(systemName: seeThroughGround ? "eye" : "eye.slash")
                                .font(.system(size: 15.5))
                                .foregroundColor(seeThroughGround ? .white : .white.opacity(0.55))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 13)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.9))
                    .padding(.bottom, 22)
                }
            }
            .colorMultiply(nightVision ? Color(red: 1.0, green: 0.25, blue: 0.2) : .white)
            .sheet(isPresented: $showSearch) { searchSheet }
            .sheet(isPresented: $showPreferences) { preferencesSheet }
        }
    }
}