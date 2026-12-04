import SwiftUI
import TempestKit
import VisionKit

/// VisionKit's live scanner, for QR codes only. It reports the first code
/// that is a Tempest pairing code and ignores every other.
struct QRScanner: UIViewControllerRepresentable {
    let found: (PairingCode) -> Void

    static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.found = found
    }

    static func dismantleUIViewController(
        _ scanner: DataScannerViewController, coordinator: Coordinator
    ) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (PairingCode) -> Void
        private var done = false

        init(found: @escaping (PairingCode) -> Void) {
            self.found = found
        }

        func dataScanner(
            _ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            guard !done else { return }
            for item in items {
                guard case .barcode(let barcode) = item,
                    let text = barcode.payloadStringValue,
                    let code = PairingCode(scanned: text)
                else { continue }
                done = true
                scanner.stopScanning()
                found(code)
                return
            }
        }
    }
}
