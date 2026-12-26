import SwiftUI
import MetalKit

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
    @State private var fovDeg: Float = 72.0
    @State private var baseFov: Float = 72.0
    @State private var starCount: Int = 0
    @State private var nightVision: Bool = false

    var body: some View {
        ZStack {
            MetalSkyView(tracker: tracker, fovDeg: $fovDeg, loadedStarCount: $starCount)
                .ignoresSafeArea()
                .colorMultiply(nightVision ? Color(red: 1.0, green: 0.25, blue: 0.2) : .white)
                .gesture(
                    MagnificationGesture()
                        .onChanged { val in fovDeg = max(8.0, min(105.0, baseFov / Float(val))) }
                        .onEnded { _ in baseFov = fovDeg }
                )
                .gesture(
                    DragGesture()
                        .onChanged { val in
                            if tracker.compassTracking { tracker.compassTracking = false }
                            tracker.updateManualCamera(
                                azDeg: tracker.azimuthDeg - Double(val.translation.width) * 0.04,
                                elDeg: tracker.elevationDeg + Double(val.translation.height) * 0.04
                            )
                        }
                )

            VStack {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SKY GUIDE")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                        Text("\(starCount.formatted()) stars · \(tracker.referenceFrameLabel)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.white.opacity(0.75))
                    }
                    Spacer()
                    Button(action: { nightVision.toggle() }) {
                        Image(systemName: "moon.fill")
                            .foregroundColor(nightVision ? .red : .white)
                            .padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    Button(action: { tracker.compassTracking.toggle() }) {
                        Image(systemName: tracker.compassTracking ? "location.north.fill" : "hand.draw.fill")
                            .foregroundColor(tracker.compassTracking ? .cyan : .white)
                            .padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                Text(String(format: "AZ %.1f° · ALT %+.1f° · FOV %.0f°", tracker.azimuthDeg, tracker.elevationDeg, fovDeg))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 22)
            }
        }
    }
}
