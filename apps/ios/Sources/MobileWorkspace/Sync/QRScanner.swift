// The live camera view that reads the desktop's pairing QR code
// (`SyncSetupView`).

import SwiftUI
import VisionKit

/// Offers each code to `found` until it accepts one.
struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Bool
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                               isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.owner = self
        guard !scanner.isScanning, !context.coordinator.finished else { return }
        do { try scanner.startScanning() }
        catch {
            context.coordinator.finished = true
            Task { @MainActor in unavailable() }
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.finished = true
        scanner.delegate = nil
        scanner.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var owner: QRScanner
        var finished = false
        init(_ owner: QRScanner) { self.owner = owner }
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !finished else { return }
            for case let .barcode(code) in items {
                if let value = code.payloadStringValue, owner.found(value) {
                    finished = true
                    scanner.stopScanning()
                    break
                }
            }
        }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            guard !finished else { return }
            finished = true
            owner.unavailable()
        }
    }
}
