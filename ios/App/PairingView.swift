import SwiftUI
import TempestKit

/// Pairing with a Mac: scan its QR code, show the check digits while the
/// Mac's user presses Allow, then say how it went.
@MainActor
@Observable
final class PairingModel {
    enum Step {
        case scanning
        case waiting(macName: String, digits: String)
        case paired(macName: String)
        case failed(String)
    }

    private(set) var step: Step = .scanning
    private var pairing: Pairing?
    private var task: Task<Void, Never>?

    /// A scanned code, which `PairingCode(scanned:)` already accepted.
    func scanned(_ code: PairingCode, app: AppModel) {
        guard case .scanning = step else { return }
        let pairing: Pairing
        do {
            pairing = try Pairing(code: code, vault: app.vault)
        } catch {
            step = .failed("Couldn't make a key for this Mac: \(error.localizedDescription)")
            return
        }
        self.pairing = pairing
        step = .waiting(macName: code.name, digits: pairing.checkDigits)
        let name = app.phoneName
        task = Task {
            do {
                let mac = try await pairing.complete(phoneName: name)
                app.add(mac)
                step = .paired(macName: mac.name)
            } catch is CancellationError {
                return
            } catch {
                step = .failed(Self.message(for: CompanionError.from(error)))
            }
        }
    }

    /// Scanning or waiting for the Mac: there is something to cancel.
    var isUnderway: Bool {
        switch step {
        case .scanning, .waiting: true
        case .paired, .failed: false
        }
    }

    func cancel() {
        task?.cancel()
        pairing?.cancel()
    }

    func scanAgain() {
        pairing = nil
        step = .scanning
    }

    static func message(for error: CompanionError) -> String {
        let again = "Show a new QR code on your Mac (Settings → Phone) and scan it."
        switch error.kind {
        case .approvalDenied: return "Pairing was refused on the Mac. \(again)"
        case .approvalTimeout: return "Nobody pressed Allow on the Mac in time. \(again)"
        case .pairingClosed: return "That QR code can't be used any more. \(again)"
        default: break
        }
        if case .transport(.timedOut) = error {
            return "The Mac didn't answer in time. \(again)"
        }
        return error.localizedDescription
    }
}

struct PairingView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = PairingModel()

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Pair a Mac")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if model.isUnderway {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") {
                                model.cancel()
                                dismiss()
                            }
                        }
                    } else {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Close") { dismiss() }
                        }
                    }
                }
        }
        .onAppear(perform: pairFromLaunchArgument)
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .scanning:
            ScanStep { code in model.scanned(code, app: app) }
        case .waiting(let macName, let digits):
            WaitingStep(macName: macName, digits: digits)
        case .paired(let macName):
            ContentUnavailableView {
                Label("Paired with \(macName)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } description: {
                Text("This phone can now see the agents running on \(macName).")
            } actions: {
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Not paired", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } description: {
                Text(message)
            } actions: {
                Button("Scan again") { model.scanAgain() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    /// Debug builds only: `-TempestPairingCode '<json>'` pairs as if that
    /// QR code had been scanned, for the Simulator, which has no camera.
    private func pairFromLaunchArgument() {
        #if DEBUG
            if let text = launchArgument("TempestPairingCode"),
                let code = PairingCode(scanned: text)
            {
                model.scanned(code, app: app)
            }
        #endif
    }
}

private struct ScanStep: View {
    let found: (PairingCode) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if QRScanner.isAvailable {
                QRScanner(found: found)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                ContentUnavailableView {
                    Label("Camera not available", systemImage: "camera.metering.unknown")
                } description: {
                    Text(
                        "Scanning needs the camera. If you turned it off for Tempest, turn it on in Settings → Tempest."
                    )
                }
            }
        }
        .safeAreaInset(edge: .top) {
            Text(
                "On your Mac, open Tempest's Settings → Phone and show the pairing QR code. Then point the camera at it."
            )
            .font(.callout)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        #if DEBUG
            .safeAreaInset(edge: .bottom) {
                PasteButton(payloadType: String.self) { strings in
                    if let code = strings.lazy.compactMap(PairingCode.init(scanned:)).first {
                        found(code)
                    }
                }
                .padding()
            }
        #endif
    }
}

private struct WaitingStep: View {
    let macName: String
    let digits: String

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Text("Check that \(macName) shows these digits, then press Allow there.")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(digits.prefix(3) + " " + digits.suffix(3))
                .font(.system(size: 56, weight: .semibold, design: .monospaced))
                .accessibilityLabel(digits.map(String.init).joined(separator: " "))
            ProgressView("Waiting for the Mac…")
            Text("If the digits on the Mac are different, press Deny there.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(32)
    }
}

#if DEBUG
    /// The value after `-name` among the launch arguments, as given. Not
    /// UserDefaults, which reads a `{…}` value as a property list.
    func launchArgument(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-\(name)"), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }
#endif
