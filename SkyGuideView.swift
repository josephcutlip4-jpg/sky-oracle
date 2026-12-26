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
    @State private var arCameraOpacity: Double = 0.72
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
    @State private var seeThroughGround: Bool = true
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

    private func toggleARMode() {
        withAnimation(.easeInOut(duration: 0.3)) {
            arMode.toggle()
        }
        if arMode {
            fovDeg = 63.0
            baseFov = 63.0
            if !tracker.compassTracking {
                tracker.toggleCompassTracking()
            }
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
                    Color(red: 0.36, green: 0.62, blue: 0.86)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else if daylight >= 0.18 {
            // Surreal golden-hour / dusk / dawn twilight
            return LinearGradient(
                colors: [
                    Color(red: 0.04, green: 0.06, blue: 0.18),
                    Color(red: 0.14, green: 0.14, blue: 0.34),
                    Color(red: 0.42, green: 0.24, blue: 0.28),
                    Color(red: 0.72, green: 0.42, blue: 0.24)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            // Deep midnight cosmos
            return LinearGradient(
                colors: [
                    Color(red: 0.008, green: 0.012, blue: 0.036),
                    Color(red: 0.014, green: 0.022, blue: 0.058),
                    Color(red: 0.020, green: 0.036, blue: 0.082)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func hillElevationDeg(azDeg: Double) -> Double {
        let r = azDeg * Self.degToRad
        return 1.6 + 2.2 * sin(r * 2.0 + 0.4) + 1.5 * cos(r * 3.0 - 0.7) + 0.9 * sin(r * 5.0 + 1.2)
    }

    private func drawOutdoorLandscape(ctx: GraphicsContext, size: CGSize, t: TimeInterval) {
        guard showOutdoorLandscape && !arMode else { return }
        let degToRad = Self.degToRad
        let groundAlpha: Double = seeThroughGround ? 0.58 : 0.96

        // 1. Project 360° rolling hill horizon crest & fill meadow ground below it
        var ridgePts: [CGPoint] = []
        for deg in stride(from: 0.0, through: 360.0, by: 4.0) {
            let azR = Float(deg * degToRad)
            let elR = Float(hillElevationDeg(azDeg: deg) * degToRad)
            let enu = SIMD3<Float>(cos(elR) * sin(azR), cos(elR) * cos(azR), sin(elR))
            if let p = project(enu: enu, size: size) {
                ridgePts.append(p)
            }
        }

        // Fill subtle nocturnal meadow ground polygon using screen-space horizon strips
        if ridgePts.count >= 2 {
            var segs: [[CGPoint]] = []
            var cur: [CGPoint] = []
            for p in ridgePts {
                if let last = cur.last, hypot(p.x - last.x, p.y - last.y) > size.width * 0.45 {
                    if cur.count >= 2 { segs.append(cur) }
                    cur = [p]
                } else {
                    cur.append(p)
                }
            }
            if cur.count >= 2 { segs.append(cur) }

            let daylight = effectiveDaylightFactor()
            let meadowGrad: Gradient
            let mistGrad: Gradient
            if daylight >= 0.72 {
                // Sunlit daytime meadow & hills
                meadowGrad = Gradient(colors: [
                    Color(red: 0.16, green: 0.36, blue: 0.18).opacity(groundAlpha),
                    Color(red: 0.10, green: 0.26, blue: 0.12).opacity(groundAlpha),
                    Color(red: 0.05, green: 0.14, blue: 0.07).opacity(groundAlpha)
                ])
                mistGrad = Gradient(colors: [
                    Color(red: 0.72, green: 0.86, blue: 0.96).opacity(0.35 * groundAlpha),
                    .clear
                ])
            } else if daylight >= 0.18 {
                // Warm twilight dusk/dawn meadow
                meadowGrad = Gradient(colors: [
                    Color(red: 0.10, green: 0.14, blue: 0.11).opacity(groundAlpha),
                    Color(red: 0.05, green: 0.07, blue: 0.07).opacity(groundAlpha),
                    Color(red: 0.02, green: 0.03, blue: 0.04).opacity(groundAlpha)
                ])
                mistGrad = Gradient(colors: [
                    Color(red: 0.68, green: 0.44, blue: 0.34).opacity(0.28 * groundAlpha),
                    .clear
                ])
            } else {
                // Nocturnal moonlit meadow
                meadowGrad = Gradient(colors: [
                    Color(red: 0.03, green: 0.07, blue: 0.08).opacity(groundAlpha),
                    Color(red: 0.012, green: 0.032, blue: 0.034).opacity(groundAlpha),
                    Color(red: 0.005, green: 0.012, blue: 0.016).opacity(groundAlpha)
                ])
                mistGrad = Gradient(colors: [
                    Color(red: 0.14, green: 0.28, blue: 0.36).opacity(0.24 * groundAlpha),
                    .clear
                ])
            }

            for seg in segs {
                var fillPath = Path()
                fillPath.move(to: CGPoint(x: seg.first!.x, y: size.height + 60))
                for p in seg { fillPath.addLine(to: p) }
                fillPath.addLine(to: CGPoint(x: seg.last!.x, y: size.height + 60))
                fillPath.closeSubpath()
                ctx.fill(
                    fillPath,
                    with: .linearGradient(meadowGrad, startPoint: CGPoint(x: 0, y: size.height * 0.45), endPoint: CGPoint(x: 0, y: size.height))
                )

                var crestPath = Path()
                for (i, p) in seg.enumerated() {
                    if i == 0 { crestPath.move(to: p) } else { crestPath.addLine(to: p) }
                }
                ctx.drawLayer { layer in
                    layer.addFilter(.blur(radius: 10))
                    layer.stroke(crestPath, with: .linearGradient(mistGrad, startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)), lineWidth: 16)
                }
            }
        }

        // 2. 360° Layered moonlit pine/evergreen silhouettes & swaying grass tufts along the ridge
        let dl = effectiveDaylightFactor()
        let treeColor = dl >= 0.72
            ? Color(red: 0.07, green: 0.22, blue: 0.11).opacity(min(1.0, groundAlpha + 0.12))
            : (dl >= 0.18
                ? Color(red: 0.04, green: 0.09, blue: 0.07).opacity(min(1.0, groundAlpha + 0.12))
                : Color(red: 0.010, green: 0.026, blue: 0.028).opacity(min(1.0, groundAlpha + 0.12)))
        let rimColor = dl >= 0.72
            ? Color(red: 0.45, green: 0.72, blue: 0.36).opacity(0.32 * groundAlpha)
            : (dl >= 0.18
                ? Color(red: 0.75, green: 0.48, blue: 0.32).opacity(0.28 * groundAlpha)
                : Color(red: 0.16, green: 0.34, blue: 0.38).opacity(0.22 * groundAlpha))

        for idx in 0..<46 {
            let az = (Double(idx) * 7.826 + sin(Double(idx) * 2.3) * 2.6).truncatingRemainder(dividingBy: 360.0)
            // Leave natural open clearings in the treeline
            if (idx % 9 == 0) || (idx % 13 == 0) { continue }
            let baseEl = hillElevationDeg(azDeg: az) - 0.6
            let heightDeg = 3.2 + (sin(Double(idx) * 4.7) * 0.5 + 0.5) * 5.8
            let sway = sin(t * 0.7 + Double(idx) * 0.9) * 0.14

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
                if h < 6 || h > size.height * 0.65 { continue }
                let ux = dx / h, uy = dy / h
                let px = -uy, py = ux

                // 3-tier organic conifer silhouette
                var treePath = Path()
                let tiers: [(CGFloat, CGFloat, CGFloat)] = [
                    (0.08, 0.44, 0.30),
                    (0.32, 0.70, 0.24),
                    (0.56, 1.00, 0.16)
                ]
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
                ctx.stroke(treePath, with: .color(rimColor), lineWidth: 0.6)
            }
        }

        // 3. Subtle drifting fireflies hovering over the meadow at dusk & night
        if dl < 0.55 {
        for fIdx in 0..<14 {
            let baseAz = Double(fIdx) * 25.7 + sin(t * 0.22 + Double(fIdx) * 1.7) * 4.5
            let azWrap = (baseAz + 360.0).truncatingRemainder(dividingBy: 360.0)
            let el = hillElevationDeg(azDeg: azWrap) + 0.8 + (sin(t * 0.55 + Double(fIdx) * 2.1) * 0.5 + 0.5) * 3.2
            let pulse = max(0.0, sin(t * 1.3 + Double(fIdx) * 1.9))
            if pulse < 0.15 { continue }
            let azR = Float(azWrap * degToRad)
            let elR = Float(el * degToRad)
            let enu = SIMD3<Float>(cos(elR) * sin(azR), cos(elR) * cos(azR), sin(elR))
            if let p = project(enu: enu, size: size) {
                let r: CGFloat = 4.2
                let grad = Gradient(colors: [
                    Color(red: 0.92, green: 1.0, blue: 0.55).opacity(0.72 * pulse),
                    Color(red: 0.55, green: 0.95, blue: 0.45).opacity(0.18 * pulse),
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
            if showLabels {
                let enuL = eqToEnu * c.labelVec
                if seeThroughGround || enuL.z >= -0.02, let lp = project(enu: enuL, size: size) {
                    let isDay = effectiveDaylightFactor() >= 0.5 || arMode
                    let lblColor = isFocus
                        ? Color.white.opacity(0.98)
                        : (isDay
                            ? Color.white.opacity(0.76)
                            : Color(red: 0.55, green: 0.68, blue: 0.88).opacity(0.45))
                    ctx.draw(
                        Text(c.name.uppercased())
                            .font(.system(size: isFocus ? 11.5 : 9.5, weight: isFocus ? .semibold : .medium))
                            .tracking(1.2)
                            .foregroundColor(lblColor),
                        at: lp
                    )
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
            for st in SkyLoreCatalog.brightStars where (fovDeg < 52 || st.mag < 1.9) {
                let enu = eqToEnu * st.eqVec
                if !seeThroughGround && enu.z < -0.02 { continue }
                if let p = project(enu: enu, size: size) {
                    ctx.draw(Text(st.name).font(.system(size: 10.5, weight: .regular)).foregroundColor(.white.opacity(0.80)), at: CGPoint(x: p.x + 11, y: p.y - 6))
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

                Section(header: Text("AR & Surreal Experience")) {
                    Toggle(isOn: $arMode) {
                        VStack(alignment: .leading) {
                            Text("Live Camera AR")
                            Text("Overlay stars & 3D cosmos on the real sky").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    if arMode {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Camera Blend (\(Int(arCameraOpacity * 100))%)").font(.caption).foregroundColor(.secondary)
                            Slider(value: $arCameraOpacity, in: 0.25...1.0)
                        }
                    }
                    Toggle(isOn: $showOutdoorLandscape) {
                        VStack(alignment: .leading) {
                            Text("Outdoor Horizon Landscape")
                            Text("360° meadow & pine treeline synced to day/night").font(.caption).foregroundColor(.secondary)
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

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 0. Live Rear Camera AR OR Real-Time Day/Twilight/Night Sky Dome
                if arMode {
                    Color.black.ignoresSafeArea()
                    ARCameraView(isActive: arMode)
                        .opacity(arCameraOpacity)
                        .ignoresSafeArea()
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
                    .onTapGesture { pt in handleTap(at: pt, in: geo.size) }
                    .gesture(
                        MagnificationGesture()
                            .onChanged { val in fovDeg = max(8.0, min(105.0, baseFov / Float(val))) }
                            .onEnded { _ in baseFov = fovDeg }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12)
                            .onChanged { val in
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
                                Text(arMode ? "AR · \(formatClock(Date()))" : formatClock(Date()))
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
                                Image(systemName: "camera.viewfinder")
                                Text("AR").font(.system(size: 12.5, weight: .bold))
                            }
                            .foregroundColor(arMode ? .cyan : .white.opacity(0.82))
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
