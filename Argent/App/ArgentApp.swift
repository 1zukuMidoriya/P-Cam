import SwiftUI
import UIKit

@main
struct ArgentApp: App {
    @State private var model = CameraModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            CameraScreen(model: model)
                .preferredColorScheme(.dark)
                .tint(Theme.amber)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .onAppear {
                    // A camera stays awake while it is on screen.
                    UIApplication.shared.isIdleTimerDisabled = true
                    model.start()
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        UIApplication.shared.isIdleTimerDisabled = true
                        model.setActive(true)
                    case .background:
                        UIApplication.shared.isIdleTimerDisabled = false
                        model.setActive(false)
                    default:
                        break
                    }
                }
        }
    }
}
