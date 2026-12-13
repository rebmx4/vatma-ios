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
    func verifyOrdinaryToolbar(over page: WKWebView) async throws {
        let start = page.frame
        controller.trackToolbar(from: 0, to: 45, top: 0, bottom: 500)
        controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.controlsCollapsed)
        XCTAssertEqual(controller.currentFooterHeight, BrowserController.footerHeight)
        XCTAssertEqual(page.frame, start)
        try await waitFor("document.body.dataset.webApp==='false' && document.body.dataset.controlsCollapsed==='false' && document.getElementById('shortcut-domain').offsetWidth===0 && document.getElementById('address').offsetWidth>0", in: controller.ui)
    }

    func verifyAppMenu(over page: WKWebView) async throws {
        controller.model.tabs[controller.model.activeIndex].webApp = true
        controller.changed()
        controller.view.layoutIfNeeded()
        try await waitFor("document.body.dataset.webApp==='true'", in: controller.ui)
        try await verifyFixedMenu(in: page)
        try await verifyCompactIsland(over: page)
        try await verifyFixedMenu(in: page)
    }

    private func verifyFixedMenu(in page: WKWebView) async throws {
        // Follow the actual edge of the fixed menu after WebKit resizes its viewport.
        let bottom = controller.browserViewport.bounds.height - controller.currentFooterHeight
        try await waitFor("Math.abs(document.querySelector('nav').getBoundingClientRect().bottom*visualViewport.scale - \(bottom)) <= 2", in: page)
    }

    func verifyCompactIsland(over page: WKWebView) async throws {
        let chrome = try XCTUnwrap(controller.ui)
        XCTAssertTrue(controller.webApp)
        let start = page.frame
        let half = ShortcutToolbarScroll.distance / 2
        controller.trackToolbar(from: 0, to: half, top: 0, bottom: 500)
        controller.toolbarMotion.stop() // Hold the finger still during the WebKit readback.
        try await waitFor("document.body.dataset.toolbarMoving==='true' && Number(getComputedStyle(document.getElementById('browser-bar')).getPropertyValue('--toolbar-progress'))===0.5", in: chrome)
        try await verifyFixedMenu(in: page)
        controller.trackToolbar(from: half, to: 2 * half, top: 0, bottom: 500)
        controller.view.layoutIfNeeded()
        try await waitFor("document.body.dataset.controlsCollapsed==='true' && !document.body.dataset.nativeIsland && document.getElementById('shortcut-domain').offsetHeight===32", in: chrome)
        try await Task.sleep(nanoseconds: 350_000_000)
        try await verifyFixedMenu(in: page)
        if #available(iOS 26.0, *) { XCTAssertEqual(page.frame, start) }
        let y = chrome.bounds.maxY - controller.currentFooterHeight + 18
        XCTAssertFalse(chrome.point(inside: CGPoint(x: 15, y: y), with: nil))
        XCTAssertTrue(chrome.point(inside: CGPoint(x: chrome.bounds.midX, y: y), with: nil))
        _ = try await script("document.getElementById('shortcut-domain').click();return true;", in: chrome)
        try await waitFor("document.body.dataset.controlsCollapsed==='false' && !document.getElementById('address-form').inert", in: chrome)
        XCTAssertEqual(controller.toolbarProgress, 0)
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
