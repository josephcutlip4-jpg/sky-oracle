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

struct SkyGuideView: View {
    @StateObject private var tracker = CoreMotionSkyTracker()
    @StateObject private var audio = CosmicAudioEngine()

    @State private var fovDeg: Float = 72.0
    @State private var baseFov: Float = 72.0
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

    private static let galacticPlaneEq: [SIMD3<Float>] = {
        let degToRad: Double = Double.pi / 180.0
        let raP: Double = 192.8595 * degToRad
        let decP: Double = 27.1284 * degToRad
        let lNCP: Double = 122.932 * degToRad
        var pts: [SIMD3<Float>] = []
        for lDeg in stride(from: 0.0, through: 360.0, by: 6.0) {
            let l: Double = lDeg * degToRad
            let sinDec: Double = cos(decP) * cos(lNCP - l)
            let dec: Double = asin(max(-1.0, min(1.0, sinDec)))
            let y: Double = sin(lNCP - l)
            let x: Double = -sin(decP) * cos(lNCP - l)
            let ra: Double = raP + atan2(y, x)
            pts.append(SIMD3<Float>(
                Float(cos(dec) * cos(ra)),
                Float(cos(dec) * sin(ra)),
                Float(sin(dec))
            ))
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
        if sx < -80 || sx > w + 80 || sy < -80 || sy > h + 80 { return nil }
        return CGPoint(x: CGFloat(sx), y: CGFloat(sy))
    }

    private func allInspectableObjects() -> [SkyObjectInfo] {
        SkyLoreCatalog.liveSolarSystem() + SkyLoreCatalog.brightStars + SkyLoreCatalog.deepSkyObjects
    }

    private func handleTap(at pt: CGPoint, in size: CGSize) {
        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)
        var best: SkyObjectInfo? = nil
        var bestDist: CGFloat = 38.0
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

    private func drawSkyOverlay(ctx: GraphicsContext, size: CGSize, t: TimeInterval) {
        let degToRad: Double = Double.pi / 180.0
        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)
        let solarSystem = SkyLoreCatalog.liveSolarSystem()

        if showAtmosphere {
            var sunAlt: Double = -20.0
            if let sun = solarSystem.first(where: { $0.name == "Sun" }) {
                let enu = eqToEnu * sun.eqVec
                sunAlt = asin(max(-1.0, min(1.0, Double(enu.z)))) * 180.0 / Double.pi
            }
            let glowAlpha: Double = sunAlt > -6 ? 0.28 : (sunAlt > -18 ? 0.16 : 0.08)
            let glowColor = sunAlt > -6
                ? Color(red: 0.22, green: 0.45, blue: 0.85)
                : Color(red: 0.08, green: 0.18, blue: 0.42)
            let grad = Gradient(colors: [.clear, glowColor.opacity(glowAlpha), .clear])
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(grad, startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height))
            )
        }

        if showMilkyWay {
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
            ctx.stroke(mwPath, with: .color(Color(red: 0.42, green: 0.58, blue: 0.95).opacity(0.09)), lineWidth: 54)
            ctx.stroke(mwPath, with: .color(Color(red: 0.65, green: 0.78, blue: 1.0).opacity(0.07)), lineWidth: 22)
        }

        if showAurora {
            for band in 0..<2 {
                var aPath = Path()
                var prev: CGPoint? = nil
                let bandOffset: Double = Double(band) * 6.0
                let bandPhase: Double = Double(band) * 1.4
                for deg in stride(from: -55.0, through: 55.0, by: 5.0) {
                    let wrappedDeg: Double = (deg + 360.0).truncatingRemainder(dividingBy: 360.0)
                    let azRad: Float = Float(wrappedDeg * degToRad)
                    let wave: Double = sin(deg * 0.09 + t * 0.6 + bandPhase) * 4.5
                    let altDeg: Double = 14.0 + bandOffset + wave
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
                    ? Color(red: 0.15, green: 0.95, blue: 0.62).opacity(0.11)
                    : Color(red: 0.55, green: 0.35, blue: 0.95).opacity(0.08)
                ctx.stroke(aPath, with: .color(col), lineWidth: 26)
            }
        }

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
            ctx.stroke(gridPath, with: .color(.cyan.opacity(0.16)), lineWidth: 0.7)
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
        ctx.stroke(hPath, with: .color(.cyan.opacity(0.32)), lineWidth: 1.0)
        let cardinals: [(String, Double)] = [("N",0),("NE",45),("E",90),("SE",135),("S",180),("SW",225),("W",270),("NW",315)]
        for (lbl, az) in cardinals {
            let rad: Float = Float(az * degToRad)
            if let p = project(enu: SIMD3<Float>(sin(rad), cos(rad), 0.03), size: size) {
                ctx.draw(Text(lbl).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(.cyan), at: p)
            }
        }

        if showConstellations {
            var cPath = Path()
            for c in SkyLoreCatalog.constellations {
                var sumX: CGFloat = 0, sumY: CGFloat = 0, cnt: CGFloat = 0
                for (r1, d1, r2, d2) in c.segments {
                    let r1R = r1 * degToRad, d1R = d1 * degToRad
                    let r2R = r2 * degToRad, d2R = d2 * degToRad
                    let v1 = SIMD3<Float>(Float(cos(d1R)*cos(r1R)), Float(cos(d1R)*sin(r1R)), Float(sin(d1R)))
                    let v2 = SIMD3<Float>(Float(cos(d2R)*cos(r2R)), Float(cos(d2R)*sin(r2R)), Float(sin(d2R)))
                    let e1 = eqToEnu * v1, e2 = eqToEnu * v2
                    if !seeThroughGround && (e1.z < -0.02 || e2.z < -0.02) { continue }
                    if let p1 = project(enu: e1, size: size), let p2 = project(enu: e2, size: size), hypot(p1.x - p2.x, p1.y - p2.y) < size.width * 0.7 {
                        cPath.move(to: p1); cPath.addLine(to: p2)
                        sumX += (p1.x + p2.x) * 0.5; sumY += (p1.y + p2.y) * 0.5; cnt += 1
                    }
                }
                if cnt > 0 && showLabels {
                    ctx.draw(Text(c.name.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundColor(.blue.opacity(0.70)), at: CGPoint(x: sumX / cnt, y: sumY / cnt))
                }
            }
            ctx.stroke(cPath, with: .color(.blue.opacity(0.36)), lineWidth: 1.0)
        }

        if showDeepSky && fovDeg < 88 {
            for dso in SkyLoreCatalog.deepSkyObjects {
                let enu = eqToEnu * dso.eqVec
                if !seeThroughGround && enu.z < -0.02 { continue }
                if let p = project(enu: enu, size: size) {
                    let rect = CGRect(x: p.x - 6, y: p.y - 4, width: 12, height: 8)
                    ctx.stroke(Path(ellipseIn: rect), with: .color(.purple.opacity(0.75)), lineWidth: 1.1)
                    ctx.draw(Text(dso.name).font(.system(size: 9.5, weight: .medium)).foregroundColor(.purple.opacity(0.9)), at: CGPoint(x: p.x, y: p.y + 11))
                }
            }
        }

        if showLabels {
            for st in SkyLoreCatalog.brightStars where (fovDeg < 50 || st.mag < 1.9) {
                let enu = eqToEnu * st.eqVec
                if !seeThroughGround && enu.z < -0.02 { continue }
                if let p = project(enu: enu, size: size) {
                    ctx.draw(Text(st.name).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.84)), at: CGPoint(x: p.x, y: p.y - 10))
                }
            }
        }

        for body in solarSystem {
            let enu = eqToEnu * body.eqVec
            if !seeThroughGround && enu.z < -0.02 { continue }
            if let p = project(enu: enu, size: size) {
                let r: CGFloat = body.name == "Sun" ? 9 : (body.name == "Moon" ? 8 : 5)
                let col: Color = body.name == "Sun" ? .yellow : (body.name == "Mars" ? .orange : (body.name == "Moon" ? .white : .yellow.opacity(0.85)))
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(col))
                ctx.draw(Text(body.name).font(.system(size: 11, weight: .bold)).foregroundColor(.white), at: CGPoint(x: p.x, y: p.y - r - 8))
            }
        }

        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let rRect = CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)
        ctx.stroke(Path(ellipseIn: rRect), with: .color(.white.opacity(0.18)), lineWidth: 0.9)

        var nearest: (SkyObjectInfo, Bool, CGFloat)? = nil
        var checkPool: [(SkyObjectInfo, Bool)] = solarSystem.map { ($0, false) }
        checkPool += SkyLoreCatalog.brightStars.map { ($0, false) }
        if showDeepSky {
            checkPool += SkyLoreCatalog.deepSkyObjects.map { ($0, true) }
        }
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
                            Text("Luminous lines & labels").font(.caption).foregroundColor(.secondary)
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
                        drawSkyOverlay(ctx: ctx, size: size, t: t)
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
                    HStack(spacing: 7) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("SKY GUIDE")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                            Text("\(starCount.formatted()) stars · \(tracker.locationStatusLabel)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundColor(.white.opacity(0.78))
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(action: { showSearch = true }) {
                            Image(systemName: "magnifyingglass").foregroundColor(.white).padding(9).background(.ultraThinMaterial, in: Circle())
                        }
                        Button(action: { audio.toggle() }) {
                            Image(systemName: audio.isPlaying ? "speaker.wave.2.fill" : "speaker.slash.fill").foregroundColor(audio.isPlaying ? .yellow : .white.opacity(0.65)).padding(9).background(.ultraThinMaterial, in: Circle())
                        }
                        Button(action: { nightVision.toggle() }) {
                            Image(systemName: "moon.fill").foregroundColor(nightVision ? .red : .white).padding(9).background(.ultraThinMaterial, in: Circle())
                        }
                        Button(action: { tracker.toggleCompassTracking() }) {
                            Image(systemName: tracker.compassTracking ? "location.north.fill" : "hand.draw.fill")
                                .foregroundColor(tracker.compassTracking ? .cyan : .white)
                                .padding(9).background(.ultraThinMaterial, in: Circle())
                        }
                        Button(action: { showPreferences = true }) {
                            Image(systemName: "slider.horizontal.3").foregroundColor(.white).padding(9).background(.ultraThinMaterial, in: Circle())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)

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

                    Text(String(format: "%@ · AZ %.1f° · ALT %+.1f° · FOV %.0f°",
                                tracker.compassTracking ? "LIVE" : "DRAG",
                                tracker.azimuthDeg, tracker.elevationDeg, fovDeg))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.white.opacity(0.88))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 18)
                }
            }
            .colorMultiply(nightVision ? Color(red: 1.0, green: 0.25, blue: 0.2) : .white)
            .sheet(isPresented: $showSearch) { searchSheet }
            .sheet(isPresented: $showPreferences) { preferencesSheet }
        }
    }
}
