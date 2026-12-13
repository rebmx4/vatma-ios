import Foundation
import WebKit
import UIKit
import XCTest
@testable import ATMA

@MainActor
func renderingJSONString(_ value: String) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: [value]), encoding: .utf8)!.dropFirst().dropLast().description
}

@MainActor
func renderingAverageRGB(_ source: String) throws -> [UInt8] {
    let encoded = try XCTUnwrap(source.split(separator: ",", maxSplits: 1).last)
    let bytes = try XCTUnwrap(Data(base64Encoded: String(encoded)))
    let image = try XCTUnwrap(UIImage(data: bytes)?.cgImage)
    var pixel: [UInt8] = [0, 0, 0, 0]
    try pixel.withUnsafeMutableBytes { buffer in
        let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return pixel
}

extension BrowserRenderingTests {
    func verifyAppMenu(over page: WKWebView) async throws {
        controller.model.tabs[controller.model.activeIndex].webApp = true
        controller.changed()
        controller.view.layoutIfNeeded()
        try await waitFor("document.body.dataset.webApp==='true'", in: controller.ui)
        for compact in [false, true] {
            if compact {
                controller.trackToolbar(from: 0, to: 45, top: 0, bottom: 500)
                controller.view.layoutIfNeeded()
                try await waitFor("document.body.dataset.controlsCollapsed==='true'", in: controller.ui)
            }
            // Measure actual fixed content in WebKit after its asynchronous viewport resize.
            let bottom = controller.browserViewport.bounds.height - controller.currentFooterHeight
            try await waitFor("document.querySelector('nav').getBoundingClientRect().bottom*visualViewport.scale <= \(bottom + 2)", in: page)
            XCTAssertEqual(controller.controlsCollapsed, compact)
        }
    }

    func verifyCompactIsland(over page: WKWebView) async throws {
        let chrome = try XCTUnwrap(controller.ui)
        let start = page.frame
        controller.trackToolbar(from: 0, to: 40, top: 0, bottom: 500)
        controller.view.layoutIfNeeded()
        try await waitFor("document.body.dataset.controlsCollapsed==='true' && document.getElementById('shortcut-domain').offsetWidth>0", in: chrome)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled, !UIAccessibility.isDarkerSystemColorsEnabled {
            try await waitFor("document.body.dataset.nativeIsland==='true'", in: chrome)
        }
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(page.frame, start)
        let y = chrome.bounds.maxY - controller.currentFooterHeight + 19
        XCTAssertFalse(chrome.point(inside: CGPoint(x: 15, y: y), with: nil))
        XCTAssertTrue(chrome.point(inside: CGPoint(x: chrome.bounds.midX, y: y), with: nil))
        _ = try await script("document.getElementById('shortcut-domain').click();return true;", in: chrome)
        try await waitFor("document.body.dataset.controlsCollapsed==='false' && !document.getElementById('address-form').inert", in: chrome)
        XCTAssertFalse(controller.controlsCollapsed)
        XCTAssertTrue(controller.currentRenderer === page)
    }

    func script(_ source: String, in page: WKWebView, arguments: [String: Any] = [:]) async throws -> Any? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            page.callAsyncJavaScript(source, arguments: arguments, in: nil, in: .page) { result in
                switch result {
                case .success(let value): continuation.resume(returning: value)
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }
}
