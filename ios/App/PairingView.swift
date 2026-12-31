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
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.ground)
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
            EmptyState {
                Label {
                    Text("Paired with \(macName)")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.green)
                }
            } message: {
                Text("This phone can now see the agents running on \(macName).")
            } actions: {
                prominent("Done") { dismiss() }
            }
        case .failed(let message):
            EmptyState {
                Label {
                    Text("Not paired")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.yellow)
                }
            } message: {
                Text(message)
            } actions: {
                prominent("Scan again") { model.scanAgain() }
            }
        }
    }

    private func prominent(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title).foregroundStyle(Palette.onBlue).frame(minHeight: 30)
        }
        .buttonStyle(.borderedProminent)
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
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            if QRScanner.isAvailable {
                QRScanner(found: found)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                EmptyState(
                    "Camera not available", systemImage: "camera.metering.unknown",
                    message:
                        "Scanning needs the camera. If you turned it off for Tempest, turn it on in Settings → Tempest."
                )
            }
        }
        .safeAreaInset(edge: .top) {
            // At the largest sizes the words would leave no camera to point.
            ViewThatFits(in: .vertical) {
                words
                ScrollView { words }
            }
            .frame(maxHeight: typeSize.isAccessibilitySize ? 260 : nil)
            .fixedSize(horizontal: false, vertical: !typeSize.isAccessibilitySize)
            .modifier(BarBackground(edge: .bottom))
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

    private var words: some View {
        Text(
            "On your Mac, open Tempest's Settings → Phone and show the pairing QR code. Then point the camera at it."
        )
        .font(.callout)
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity)
    }
}

private struct WaitingStep: View {
    let macName: String
    let digits: String
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 56

    var body: some View {
        GeometryReader { room in
            ScrollView {
                words.frame(maxWidth: .infinity, minHeight: room.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var words: some View {
        VStack(spacing: 24) {
            Text("Check that \(macName) shows these digits, then press Allow there.")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(digits.prefix(3) + " " + digits.suffix(3))
                .font(.system(size: size, weight: .semibold, design: .monospaced))
                // The six digits stay on one line, to be compared at a glance.
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .accessibilityLabel(digits.map(String.init).joined(separator: " "))
            ProgressView("Waiting for the Mac…")
                .multilineTextAlignment(.center)
            Text("If the digits on the Mac are different, press Deny there.")
                .font(.footnote)
                .foregroundStyle(Palette.subtext)
                .multilineTextAlignment(.center)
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
