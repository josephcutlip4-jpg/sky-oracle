import SwiftUI
import MetalKit
import CoreLocation
import simd

struct MetalSkyView: UIViewRepresentable {
    @ObservedObject var tracker: CoreMotionSkyTracker
    @Binding var fovDeg: Float
    @Binding var seeThroughGround: Bool
    @Binding var loadedStarCount: Int

    func makeCoordinator() -> Coordinator { Coordinator() }
    class Coordinator { var renderer: MetalStarfieldRenderer? }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        if let r = MetalStarfieldRenderer(mtkView: view, tracker: tracker) {
            r.seeThroughGround = seeThroughGround
            context.coordinator.renderer = r
            DispatchQueue.main.async { self.loadedStarCount = r.starCount }
        }
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.renderer?.fovDeg = fovDeg
        context.coordinator.renderer?.seeThroughGround = seeThroughGround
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

struct SkyGuideView: View {
    @StateObject private var tracker = CoreMotionSkyTracker()
    @StateObject private var audio = CosmicAudioEngine()

    @State private var fovDeg: Float = 68.0
    @State private var baseFov: Float = 68.0
    @State private var starCount: Int = 0
    @State private var nightVision: Bool = false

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
        if sx < -120 || sx > w + 120 || sy < -120 || sy > h + 120 { return nil }
        return CGPoint(x: CGFloat(sx), y: CGFloat(sy))
    }

    private func allInspectableObjects() -> [SkyObjectInfo] {
        SkyLoreCatalog.liveSolarSystem() + SkyLoreCatalog.brightStars + SkyLoreCatalog.deepSkyObjects
    }

    private func handleTap(at pt: CGPoint, in size: CGSize) {
        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)
        var best: SkyObjectInfo? = nil
        var bestDist: CGFloat = 40.0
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
        if showAtmosphere {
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
                layer.stroke(mwPath, with: .color(Color(red: 0.35, green: 0.50, blue: 0.88).opacity(0.11)), style: styleOuter)
                layer.stroke(mwPath, with: .color(Color(red: 0.65, green: 0.78, blue: 1.0).opacity(0.08)), style: styleInner)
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
                        ? Color(red: 0.12, green: 0.92, blue: 0.62).opacity(0.14)
                        : Color(red: 0.48, green: 0.32, blue: 0.92).opacity(0.09)
                    layer.stroke(aPath, with: .color(col), style: ribbonStyle)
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
                ctx.draw(Text(lbl).font(.system(size: 11, weight: .bold)).foregroundColor(.white.opacity(0.72)), at: p)
            }
        }
    }

    private func drawConstellations(ctx: GraphicsContext, size: CGSize, eqToEnu: simd_float3x3) {
        guard showConstellations else { return }
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

        // Find constellation closest to screen center for luminous center-focus glow
        var focusId: String? = nil
        var bestFocusDist: CGFloat = 170.0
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
                    let lblColor = isFocus
                        ? Color(red: 0.70, green: 0.88, blue: 1.0).opacity(0.92)
                        : Color(red: 0.55, green: 0.68, blue: 0.88).opacity(0.45)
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

        ctx.stroke(dimPath, with: .color(Color(red: 0.52, green: 0.70, blue: 0.96).opacity(0.22)), lineWidth: 0.85)

        if !focusPath.isEmpty {
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 5))
                layer.stroke(focusPath, with: .color(Color(red: 0.50, green: 0.80, blue: 1.0).opacity(0.65)), lineWidth: 3.5)
            }
            ctx.stroke(focusPath, with: .color(Color(red: 0.82, green: 0.94, blue: 1.0).opacity(0.88)), lineWidth: 1.3)
            for node in focusNodes {
                ctx.fill(Path(ellipseIn: CGRect(x: node.x - 2.2, y: node.y - 2.2, width: 4.4, height: 4.4)), with: .color(.white.opacity(0.85)))
            }
        }
    }

    private func drawObjectsAndAudio(ctx: GraphicsContext, size: CGSize, eqToEnu: simd_float3x3, solarSystem: [SkyObjectInfo]) {
        if showDeepSky && fovDeg < 88 {
            for dso in SkyLoreCatalog.deepSkyObjects {
                let enu = eqToEnu * dso.eqVec
                if !seeThroughGround && enu.z < -0.02 { continue }
                if let p = project(enu: enu, size: size) {
                    let glowR: CGFloat = 10
                    let grad = Gradient(colors: [Color.purple.opacity(0.35), Color.blue.opacity(0.12), .clear])
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: p.x - glowR, y: p.y - glowR, width: glowR * 2, height: glowR * 2)),
                        with: .radialGradient(grad, center: p, startRadius: 1, endRadius: glowR)
                    )
                    ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 3.5, width: 10, height: 7)), with: .color(Color(red: 0.72, green: 0.62, blue: 1.0).opacity(0.7)), lineWidth: 0.9)
                    ctx.draw(Text(dso.name).font(.system(size: 9.5, weight: .medium)).foregroundColor(Color(red: 0.78, green: 0.72, blue: 1.0).opacity(0.85)), at: CGPoint(x: p.x, y: p.y + 11))
                }
            }
        }

        if showLabels {
            for st in SkyLoreCatalog.brightStars where (fovDeg < 52 || st.mag < 1.9) {
                let enu = eqToEnu * st.eqVec
                if !seeThroughGround && enu.z < -0.02 { continue }
                if let p = project(enu: enu, size: size) {
                    ctx.draw(Text(st.name).font(.system(size: 10.5, weight: .regular)).foregroundColor(.white.opacity(0.78)), at: CGPoint(x: p.x + 10, y: p.y - 6))
                }
            }
        }

        for body in solarSystem {
            let enu = eqToEnu * body.eqVec
            if !seeThroughGround && enu.z < -0.02 { continue }
            if let p = project(enu: enu, size: size) {
                let r: CGFloat = body.name == "Sun" ? 10 : (body.name == "Moon" ? 9 : 4.5)
                let haloR: CGFloat = r * 3.4
                let col: Color = body.name == "Sun" ? .yellow : (body.name == "Mars" ? Color(red: 1.0, green: 0.52, blue: 0.35) : (body.name == "Moon" ? Color(white: 0.92) : Color(red: 1.0, green: 0.88, blue: 0.55)))
                let grad = Gradient(colors: [col.opacity(0.55), col.opacity(0.14), .clear])
                ctx.fill(
                    Path(ellipseIn: CGRect(x: p.x - haloR, y: p.y - haloR, width: haloR * 2, height: haloR * 2)),
                    with: .radialGradient(grad, center: p, startRadius: r * 0.4, endRadius: haloR)
                )
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(col))
                ctx.draw(Text(body.name).font(.system(size: 11.5, weight: .medium)).foregroundColor(.white.opacity(0.92)), at: CGPoint(x: p.x + r + 18, y: p.y))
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
                if d < 26, (nearest == nil || d < nearest!.2) {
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
            .searchable(text: $searchQuery, prompt: "Sirius, Orion, Mars, Andromeda…")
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
                            Text("Galaxies, nebulae & clusters").font(.caption).foregroundColor(.secondary)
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
                MetalSkyView(
                    tracker: tracker,
                    fovDeg: $fovDeg,
                    seeThroughGround: $seeThroughGround,
                    loadedStarCount: $starCount
                )
                .ignoresSafeArea()

                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, size in
                        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)
                        let solarSystem = SkyLoreCatalog.liveSolarSystem()
                        drawSoftBands(ctx: ctx, size: size, eqToEnu: eqToEnu, solarSystem: solarSystem, t: t)
                        drawGridAndHorizon(ctx: ctx, size: size)
                        drawConstellations(ctx: ctx, size: size, eqToEnu: eqToEnu)
                        drawObjectsAndAudio(ctx: ctx, size: size, eqToEnu: eqToEnu, solarSystem: solarSystem)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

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

                VStack {
                    // Top floating glass bar matching web aesthetic
                    HStack(spacing: 10) {
                        HStack(spacing: 9) {
                            Circle()
                                .fill(tracker.usingLiveGPS ? Color.green : Color.cyan)
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(formatClock(Date()))
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.white)
                                Text(String(format: "GPS (%.2f°, %.2f°) · %.2fM★", tracker.latitude, tracker.longitude, Double(starCount) / 1_000_000.0))
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.white.opacity(0.75))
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

                    // Sleek bottom glass pill dock
                    HStack(spacing: 18) {
                        Button(action: { tracker.toggleCompassTracking() }) {
                            HStack(spacing: 6) {
                                Image(systemName: tracker.compassTracking ? "safari" : "hand.draw")
                                Text(tracker.compassTracking ? "Compass" : "Drag")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            .foregroundColor(tracker.compassTracking ? .white : .white.opacity(0.75))
                        }

                        Divider().frame(height: 18).background(.white.opacity(0.25))

                        Button(action: { audio.toggle() }) {
                            Image(systemName: audio.isPlaying ? "music.note" : "speaker.slash")
                                .font(.system(size: 16))
                                .foregroundColor(audio.isPlaying ? .cyan : .white.opacity(0.8))
                        }

                        Button(action: { nightVision.toggle() }) {
                            Image(systemName: "moon.fill")
                                .font(.system(size: 15))
                                .foregroundColor(nightVision ? .red : .white.opacity(0.8))
                        }

                        Button(action: { seeThroughGround.toggle() }) {
                            Image(systemName: seeThroughGround ? "eye" : "eye.slash")
                                .font(.system(size: 16))
                                .foregroundColor(seeThroughGround ? .white : .white.opacity(0.55))
                        }
                    }
                    .padding(.horizontal, 22)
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
