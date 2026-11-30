import SwiftUI
import VisionKit

struct GagarkaQRCodeScanner: UIViewControllerRepresentable {
    let importCode: (String) -> String?
    let onCode: (String) -> Void
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(importCode: importCode, onCode: onCode, unavailable: unavailable)
    }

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
        let importCode: (String) -> String?
        let onCode: (String) -> Void
        let unavailable: () -> Void
        private var completed = false

        init(importCode: @escaping (String) -> String?, onCode: @escaping (String) -> Void,
             unavailable: @escaping () -> Void) {
            self.importCode = importCode
            self.onCode = onCode
            self.unavailable = unavailable
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !completed else { return }
            for item in items {
                guard case .barcode(let code) = item, let payload = code.payloadStringValue,
                      let value = importCode(payload) else { continue }
                completed = true
                scanner.stopScanning()
                onCode(value)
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
