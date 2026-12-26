import SwiftUI
import MetalKit
import simd

struct MetalSkyView: UIViewRepresentable {
    @ObservedObject var tracker: CoreMotionSkyTracker
    @Binding var fovDeg: Float
    @Binding var loadedStarCount: Int

    func makeCoordinator() -> Coordinator { Coordinator() }
    class Coordinator { var renderer: MetalStarfieldRenderer? }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        if let r = MetalStarfieldRenderer(mtkView: view, tracker: tracker) {
            context.coordinator.renderer = r
            DispatchQueue.main.async { self.loadedStarCount = r.starCount }
        }
        return view
    }
    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.renderer?.fovDeg = fovDeg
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
    @State private var showDeepSky: Bool = true
    @State private var hoveredName: String = ""
    @State private var showLabels: Bool = true
    @State private var selectedObject: SkyObjectInfo? = nil
    @State private var showSearch: Bool = false
    @State private var searchQuery: String = ""

    private func project(enu: SIMD3<Float>, size: CGSize) -> CGPoint? {
        let cz = simd_dot(enu, tracker.camFwd)
        if cz < -0.35 { return nil }
        let cx = simd_dot(enu, tracker.camRight)
        let cy = simd_dot(enu, tracker.camUp)
        let w = Float(size.width), h = Float(size.height)
        let scale = min(w, h) * 0.5 / (2.0 * tan((fovDeg * 0.5) * Float.pi / 180.0 * 0.5))
        let k = 2.0 / (1.0 + cz)
        let sx = w * 0.5 + cx * k * scale
        let sy = h * 0.5 - cy * k * scale
        if sx < -40 || sx > w + 40 || sy < -40 || sy > h + 40 { return nil }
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
        let az = (atan2(Double(enu.x), Double(enu.y)) * 180.0 / .pi + 360.0).truncatingRemainder(dividingBy: 360.0)
        let el = asin(max(-1.0, min(1.0, Double(enu.z)))) * 180.0 / .pi
        tracker.updateManualCamera(azDeg: az, elDeg: el)
        fovDeg = 42.0; baseFov = 42.0
        selectedObject = obj
        showSearch = false
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 1. 60fps Metal 2.54M-Star GPU Sky
                MetalSkyView(tracker: tracker, fovDeg: $fovDeg, loadedStarCount: $starCount)
                    .ignoresSafeArea()

                // 2. Crisp Vector Overlay: Constellations, Planets, Deep-Sky, Bright Star Labels & Horizon
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
                    Canvas { ctx, size in
                        let eqToEnu = SkyLoreCatalog.eqToEnuMatrix(latDeg: tracker.latitude, lonDeg: tracker.longitude)

                        // Horizon & Cardinal points
                        var hPath = Path()
                        var prevH: CGPoint? = nil
                        for deg in stride(from: 0, through: 360, by: 5) {
                            let rad = Float(Double(deg) * .pi / 180.0)
                            if let p = project(enu: SIMD3<Float>(sin(rad), cos(rad), 0), size: size) {
                                if let pr = prevH, hypot(p.x - pr.x, p.y - pr.y) < size.width * 0.5 {
                                    hPath.move(to: pr); hPath.addLine(to: p)
                                }
                                prevH = p
                            } else { prevH = nil }
                        }
                        ctx.stroke(hPath, with: .color(.cyan.opacity(0.28)), lineWidth: 1.0)
                        for (lbl, az) in [("N",0.0),("NE",45.0),("E",90.0),("SE",135.0),("S",180.0),("SW",225.0),("W",270.0),("NW",315.0)] {
                            let rad = Float(az * .pi / 180.0)
                            if let p = project(enu: SIMD3<Float>(sin(rad), cos(rad), 0.03), size: size) {
                                ctx.draw(Text(lbl).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(.cyan), at: p)
                            }
                        }

                        // Constellation lines & names
                        if showConstellations {
                            var cPath = Path()
                            for c in SkyLoreCatalog.constellations {
                                var sumX: CGFloat = 0, sumY: CGFloat = 0, cnt: CGFloat = 0
                                for (r1, d1, r2, d2) in c.segments {
                                    let v1 = SIMD3<Float>(Float(cos(d1 * .pi/180)*cos(r1 * .pi/180)), Float(cos(d1 * .pi/180)*sin(r1 * .pi/180)), Float(sin(d1 * .pi/180)))
                                    let v2 = SIMD3<Float>(Float(cos(d2 * .pi/180)*cos(r2 * .pi/180)), Float(cos(d2 * .pi/180)*sin(r2 * .pi/180)), Float(sin(d2 * .pi/180)))
                                    if let p1 = project(enu: eqToEnu * v1, size: size), let p2 = project(enu: eqToEnu * v2, size: size), hypot(p1.x - p2.x, p1.y - p2.y) < size.width * 0.7 {
                                        cPath.move(to: p1); cPath.addLine(to: p2)
                                        sumX += (p1.x + p2.x) * 0.5; sumY += (p1.y + p2.y) * 0.5; cnt += 1
                                    }
                                }
                                if cnt > 0 && showLabels {
                                    ctx.draw(Text(c.name.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundColor(.blue.opacity(0.65)), at: CGPoint(x: sumX / cnt, y: sumY / cnt))
                                }
                            }
                            ctx.stroke(cPath, with: .color(.blue.opacity(0.32)), lineWidth: 1.0)
                        }

                        // Deep-sky Messier markers
                        if showDeepSky && fovDeg < 88 {
                            for dso in SkyLoreCatalog.deepSkyObjects {
                                if let p = project(enu: eqToEnu * dso.eqVec, size: size) {
                                    let rect = CGRect(x: p.x - 6, y: p.y - 4, width: 12, height: 8)
                                    ctx.stroke(Path(ellipseIn: rect), with: .color(.purple.opacity(0.75)), lineWidth: 1.1)
                                    ctx.draw(Text(dso.name).font(.system(size: 9.5, weight: .medium)).foregroundColor(.purple.opacity(0.9)), at: CGPoint(x: p.x, y: p.y + 11))
                                }
                            }
                        }

                        // Bright Star Names
                        if showLabels {
                            for st in SkyLoreCatalog.brightStars where (fovDeg < 50 || st.mag < 1.9) {
                                if let p = project(enu: eqToEnu * st.eqVec, size: size) {
                                    ctx.draw(Text(st.name).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.82)), at: CGPoint(x: p.x, y: p.y - 10))
                                }
                            }
                        }

                        // Live Solar System Planets, Sun & Moon
                        for body in SkyLoreCatalog.liveSolarSystem() {
                            if let p = project(enu: eqToEnu * body.eqVec, size: size) {
                                let r: CGFloat = body.name == "Sun" ? 9 : (body.name == "Moon" ? 8 : 5)
                                let col: Color = body.name == "Sun" ? .yellow : (body.name == "Mars" ? .orange : (body.name == "Moon" ? .white : .yellow.opacity(0.85)))
                                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r*2, height: r*2)), with: .color(col))
                                ctx.draw(Text(body.name).font(.system(size: 11, weight: .bold)).foregroundColor(.white), at: CGPoint(x: p.x, y: p.y - r - 8))
                            }
                        }

                        // Subtle center sky reticle + ethereal star-pan chime detection
                        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                        let rRect = CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)
                        ctx.stroke(Path(ellipseIn: rRect), with: .color(.white.opacity(0.18)), lineWidth: 0.9)

                        var nearest: (SkyObjectInfo, Bool, CGFloat)? = nil
                        let checkPool: [(SkyObjectInfo, Bool)] =
                            SkyLoreCatalog.liveSolarSystem().map { ($0, false) } +
                            SkyLoreCatalog.brightStars.map { ($0, false) } +
                            (showDeepSky ? SkyLoreCatalog.deepSkyObjects.map { ($0, true) } : [])
                        for (obj, isDso) in checkPool {
                            if let p = project(enu: eqToEnu * obj.eqVec, size: size) {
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
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

                // 3. Gesture & Tap Layer
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { pt in handleTap(at: pt, in: geo.size) }
                    .gesture(
                        MagnificationGesture()
                            .onChanged { val in fovDeg = max(8.0, min(105.0, baseFov / Float(val))) }
                            .onEnded { _ in baseFov = fovDeg }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { val in
                                if tracker.compassTracking { tracker.compassTracking = false }
                                tracker.updateManualCamera(
                                    azDeg: tracker.azimuthDeg - Double(val.translation.width) * 0.035,
                                    elDeg: tracker.elevationDeg + Double(val.translation.height) * 0.035
                                )
                            }
                    )

                // 4. Top & Bottom HUD
                VStack {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("SKY GUIDE")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                            Text("\(starCount.formatted()) stars · \(tracker.referenceFrameLabel)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.white.opacity(0.75))
                        }
                        Spacer()
                        Button(action: { showSearch = true }) {
                            Image(systemName: "magnifyingglass").foregroundColor(.white).padding(10).background(.ultraThinMaterial, in: Circle())
                        }
                        Button(action: { showConstellations.toggle() }) {
                            Image(systemName: "sparkles").foregroundColor(showConstellations ? .cyan : .white.opacity(0.5)).padding(9).background(.ultraThinMaterial, in: Circle())
                        }
                        Button(action: { showDeepSky.toggle() }) {
                            Image(systemName: "hurricane").foregroundColor(showDeepSky ? .purple : .white.opacity(0.5)).padding(9).background(.ultraThinMaterial, in: Circle())
                        }
                        Button(action: { audio.toggle() }) {
                            Image(systemName: audio.isPlaying ? "speaker.wave.2.fill" : "speaker.slash.fill").foregroundColor(audio.isPlaying ? .yellow : .white.opacity(0.6)).padding(9).background(.ultraThinMaterial, in: Circle())
                        }
                        Button(action: { nightVision.toggle() }) {
                            Image(systemName: "moon.fill").foregroundColor(nightVision ? .red : .white).padding(10).background(.ultraThinMaterial, in: Circle())
                        }
                        Button(action: { tracker.compassTracking.toggle() }) {
                            Image(systemName: tracker.compassTracking ? "location.north.fill" : "hand.draw.fill")
                                .foregroundColor(tracker.compassTracking ? .cyan : .white)
                                .padding(10).background(.ultraThinMaterial, in: Circle())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)

                    Spacer()

                    // Tap-to-Inspect Science & Star Lore Card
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

                    Text(String(format: "AZ %.1f° · ALT %+.1f° · FOV %.0f° · Tap any star for lore", tracker.azimuthDeg, tracker.elevationDeg, fovDeg))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 18)
                }
            }
            .colorMultiply(nightVision ? Color(red: 1.0, green: 0.25, blue: 0.2) : .white)
            .sheet(isPresented: $showSearch) {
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
        }
    }
}
