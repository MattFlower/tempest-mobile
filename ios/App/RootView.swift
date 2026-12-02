import SwiftUI
import TempestKit

/// The first screen. Until pairing exists (session 5) there is nothing to list.
struct RootView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("No Macs paired", systemImage: "desktopcomputer")
            } description: {
                Text("Turn on Settings → Phone in Tempest on your Mac, then pair this phone.")
            }
            .navigationTitle("Tempest")
            .safeAreaInset(edge: .bottom) {
                Text("Companion API \(CompanionAPI.version)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
    }
}

#Preview {
    RootView()
}
