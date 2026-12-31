import SwiftUI
import TempestKit

/// The app's own settings. Those of a Mac are set on the Mac.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let lock: AppLock
    private let asks = LockAsking.name

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: Binding(get: { lock.isOn }, set: { turn($0) })) {
                        // Large text has no room for a symbol beside it.
                        if typeSize.isAccessibilitySize {
                            Text("Require \(asks)")
                        } else {
                            Label("Require \(asks)", systemImage: LockAsking.symbol)
                        }
                    }
                    .disabled(lock.isChanging)
                    if let note = lock.settingNote {
                        Label(note, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                    }
                } header: {
                    Text("App lock").foregroundStyle(Palette.subtext)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(when)
                        Text(
                            "What it protects: Tempest's screens on this device, from somebody who has it unlocked in their hand. The app switcher shows a lock in place of what was open."
                        )
                        Text(
                            "What it doesn't: the keys that let this device reach your Macs work whenever the device is unlocked, with or without this. Nor does it lock anything on the Mac. If you lose this device, remove it on the Mac, in Settings → Phone."
                        )
                    }
                    .foregroundStyle(Palette.subtext)
                }
                .listRowBackground(Palette.card)
            }
            .onGround()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var when: String {
        let how = asks == "Passcode" ? "your passcode" : "\(asks), or your passcode"
        return
            "Tempest asks for \(how) when it opens, and when you come back after a minute or more away. A quick look at another app doesn't ask again."
    }

    private func turn(_ on: Bool) { Task { await lock.turn(on: on) } }
}
