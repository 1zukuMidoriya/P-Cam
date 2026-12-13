import SwiftUI
import UIKit

/// Shown when the user has refused camera access.
struct PermissionView: View {
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "camera.aperture")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Theme.amber)
            Text("Camera access is off")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
            Text("Argent needs the camera to take photos and record video. Allow Camera, and Microphone for sound, in Settings.")
                .font(.callout)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Settings", action: openSettings)
                .buttonStyle(.glassProminent)
                .tint(Theme.amber)
                .controlSize(.large)
                .padding(.top, 6)
        }
        .padding(.horizontal, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
