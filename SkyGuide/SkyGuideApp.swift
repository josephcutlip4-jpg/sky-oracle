import SwiftUI

@main
struct SkyGuideApp: App {
    var body: some Scene {
        WindowGroup {
            SkyGuideView()
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
        }
    }
}
