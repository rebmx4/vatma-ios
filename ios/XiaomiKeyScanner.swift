import SwiftUI
import VisionKit

struct XiaomiKeyScanner: UIViewControllerRepresentable {
    let onKey: (String) -> Void
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onKey: onKey, unavailable: unavailable) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        do {
            try scanner.startScanning()
        } catch {
            Task { @MainActor in unavailable() }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onKey: (String) -> Void
        let unavailable: () -> Void
        private var completed = false

        init(onKey: @escaping (String) -> Void, unavailable: @escaping () -> Void) {
            self.onKey = onKey
            self.unavailable = unavailable
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !completed else { return }
            for item in items {
                guard case .barcode(let code) = item, let payload = code.payloadStringValue,
                      let key = XiaomiGlassesSession.importedKey(payload) else { continue }
                completed = true
                scanner.stopScanning()
                onKey(key)
                return
            }
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            guard !completed else { return }
            completed = true
            unavailable()
        }
    }
}
