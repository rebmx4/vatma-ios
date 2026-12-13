import XCTest
import UIKit
import WebKit
@testable import ATMA

final class BrowserPiPComparisonTests: XCTestCase {
    func testYouTubeNavigationScope() throws {
        for address in ["https://m.youtube.com/", "https://www.youtube.com:443/watch?v=abc", "https://youtube.com/results"] {
            XCTAssertTrue(BrowserPiPComparisonPolicy.allows(URL(string: address)), address)
        }
        XCTAssertFalse(BrowserPiPComparisonPolicy.allows(nil))
        for address in ["http://m.youtube.com/", "https://www.youtube.com.evil.invalid/", "https://example.org/",
                        "https://m.youtube.com:444/", "https://user:pass@www.youtube.com/",
                        "https://www.youtube.com@evil.invalid/", "https://127.0.0.1/", "file:///media.mp4",
                        "youtube://watch?v=demo", "data:text/html,example", "javascript:alert(1)"] {
            XCTAssertFalse(BrowserPiPComparisonPolicy.allows(URL(string: address)), address)
        }
    }

    func testWatchURLDropsUnrelatedData() {
        let watch = "https://m.youtube.com/watch?v=aB_09-Zxy12"
        for address in [watch, "https://www.youtube.com/watch?list=private&v=aB_09-Zxy12&t=9#comment",
                        "https://youtube.com/watch?v=aB_09-Zxy12&si=example"] {
            XCTAssertEqual(BrowserPiPComparisonPolicy.startURL(from: URL(string: address)).absoluteString, watch)
        }
        XCTAssertEqual(BrowserPiPComparisonPolicy.startURL(from: nil).absoluteString, "https://m.youtube.com/")
        for address in [watch + "&v=aB_09-Zxy12", watch + "a", "https://m.youtube.com/watch?v=short",
                        "https://m.youtube.com/watch?v=abcdefghi%2F1", "https://example.org/watch?v=aB_09-Zxy12",
                        "https://www.youtube.com/results?search_query=personal", "https://youtu.be/aB_09-Zxy12"] {
            XCTAssertEqual(BrowserPiPComparisonPolicy.startURL(from: URL(string: address)).absoluteString,
                           "https://m.youtube.com/", address)
        }
    }
}

extension BrowserRenderingTests {
    func testYouTubeFullscreenPiPGuardCanBeRolledBack() async throws {
        let defaults = UserDefaults.standard, key = BrowserPageScripts.fullscreenPiPGuardKey
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        defaults.removeObject(forKey: key)
        try await waitFor("!!document.getElementById('go-home') && !!document.body.dataset.mode", in: controller.ui)
        controller.panel = "support"
        let file = try XCTUnwrap(Bundle(for: BrowserRenderingTests.self).url(forResource: "playback", withExtension: "mp4"))
        let bytes = try Data(contentsOf: file).base64EncodedString()
        let html = """
            <!doctype html><meta name="viewport" content="width=device-width">
            <body><video controls playsinline width="320" height="180" preload="auto"
              src="data:video/mp4;base64,\(bytes)"></video></body>
            """
        let page = controller.renderer(for: controller.model.active)
        controller.view.addSubview(page)
        page.frame = controller.view.bounds
        page.isHidden = false
        page.navigationDelegate = nil
        page.loadHTMLString(html, baseURL: URL(string: "https://m.youtube.com/watch?v=abcdefghijk"))
        try await waitFor("document.querySelector('video')?.readyState>=1 && !!window.__atmaMediaPage", in: page)
        // Use one document across preference changes. Only AVKit events are simulated.
        for (index, enabled) in [true, false, true].enumerated() {
            if index > 0 {
                let reply = try await script("""
                    const result=await window.webkit.messageHandlers.atma.postMessage({action:'support/pip-guard',body:{enabled}});
                    return result.enabled;
                    """, in: controller.ui, arguments: ["enabled": enabled])
                XCTAssertEqual(reply as? Bool, enabled)
            }
            XCTAssertEqual(controller.state()["fullscreenPiPGuard"] as? Bool, enabled)
            let scripts = page.configuration.userContentController.userScripts
            XCTAssertTrue(scripts.contains { $0.source.contains("fullscreenPiPGuard:\(enabled)") })
            let result = try await script("""
                const v=document.querySelector('video'), player=window.__atmaMediaPage;
                const send=name=>v.dispatchEvent(new Event(name));
                Object.defineProperty(v,'webkitSupportsPresentationMode',{configurable:true,value:()=>true});
                Object.defineProperty(v,'webkitPresentationMode',{configurable:true,writable:true,value:'fullscreen'});
                Object.defineProperty(document,'pictureInPictureElement',{configurable:true,writable:true,value:null});
                const modes=[], listener=()=>modes.push(v.webkitPresentationMode);
                v.addEventListener('webkitpresentationmodechanged',listener);
                send('webkitbeginfullscreen');
                v.webkitPresentationMode='picture-in-picture';
                send('webkitpresentationmodechanged');
                send('webkitendfullscreen');
                document.pictureInPictureElement=v;
                send('enterpictureinpicture');
                const tracked=player.state().pip;
                // Direct AVKit restoration. There is no second begin event.
                document.pictureInPictureElement=null;
                v.webkitPresentationMode='fullscreen';
                send('leavepictureinpicture');
                const restored=player.state().fullscreen;
                v.webkitPresentationMode='picture-in-picture';
                send('webkitpresentationmodechanged');
                send('webkitendfullscreen');
                document.pictureInPictureElement=v;
                send('enterpictureinpicture');
                v.webkitPresentationMode='inline';
                send('webkitpresentationmodechanged');
                // No leavepictureinpicture. A native poll can see fullscreen
                // before begin, while the document still owns the old PiP.
                await new Promise(resolve=>setTimeout(resolve,1200));
                for (const keepOwner of [true,false]) {
                    if(!keepOwner)document.pictureInPictureElement=null;
                    v.webkitPresentationMode='fullscreen';
                    player.state();
                    send('webkitpresentationmodechanged');
                    if(keepOwner)send('webkitbeginfullscreen');
                    v.webkitPresentationMode='picture-in-picture';
                    send('webkitpresentationmodechanged');
                    send('webkitendfullscreen');
                    document.pictureInPictureElement=v;
                    send('enterpictureinpicture');
                    v.webkitPresentationMode='inline';
                    send('webkitpresentationmodechanged');
                }
                document.pictureInPictureElement=null;
                send('leavepictureinpicture');
                v.removeEventListener('webkitpresentationmodechanged',listener);
                const count=mode=>modes.filter(value=>value===mode).length;
                return {tracked,restored,entries:count('picture-in-picture')===expected,inline:count('inline')===3,
                        fullscreen:count('fullscreen')===2,left:!player.state().pip};
                """, in: page, arguments: ["expected": enabled ? 0 : 4])
            let flags = try XCTUnwrap(result as? [String: Bool])
            XCTAssertEqual(flags, ["tracked": true, "restored": true, "entries": true, "inline": true,
                                   "fullscreen": true, "left": true], "Step \(index)")
        }
    }

    func testPiPComparisonModesRunIsolatedPlayers() async throws {
        controller.panel = "support"
        let pending: WKContentRuleList? = await withCheckedContinuation { continuation in
            controller.blocker.rulesForComparison { continuation.resume(returning: $0) }
        }
        let rules = try XCTUnwrap(pending)
        let bundle = Bundle(for: BrowserRenderingTests.self)
        let file = try XCTUnwrap(bundle.url(forResource: "playback", withExtension: "mp4"))
        let bytes = try Data(contentsOf: file).base64EncodedString()
        let html = """
            <!doctype html><meta name="viewport" content="width=device-width">
            <body><video controls playsinline width="320" height="180" preload="auto"
              src="data:video/mp4;base64,\(bytes)"></video></body>
            """
        let store = controller.model.store(for: controller.model.active)
        let background = BrowserPageScripts.backgroundEnabled
        XCTAssertEqual(BrowserPiPComparisonMode.allCases.map(\.rawValue), ["webkit", "player", "blocker", "background"])
        XCTAssertNil(BrowserPiPComparison(browser: controller, mode: .blocker, ruleList: nil))
        XCTAssertNil(BrowserPiPComparison(browser: controller, mode: .webkit, ruleList: rules))
        for mode in BrowserPiPComparisonMode.allCases {
            let prepared: BrowserPiPComparison? = await withCheckedContinuation { continuation in
                controller.preparePiPComparison(["mode": mode.rawValue]) { continuation.resume(returning: $0) }
            }
            let test = try XCTUnwrap(prepared)
            let page = test.page
            test.view.frame = controller.view.bounds
            controller.view.addSubview(test.view)
            test.view.layoutIfNeeded()
            defer { test.stop(); test.view.removeFromSuperview() }
            let config = page.configuration
            XCTAssertTrue(config.websiteDataStore === store)
            XCTAssertTrue(config.allowsInlineMediaPlayback)
            XCTAssertTrue(config.allowsPictureInPictureMediaPlayback)
            XCTAssertEqual(config.mediaTypesRequiringUserActionForPlayback, mode == .webkit ? .all : [])
            let scripts = config.userContentController.userScripts.map(\.source)
            XCTAssertEqual(scripts.count, mode == .webkit ? 0 : mode == .player ? 2 : 4)
            XCTAssertEqual(scripts.contains { $0.contains("diagnosePiP:true,fullscreenPiPGuard:false") }, mode.hasPlayer)
            XCTAssertEqual(scripts.contains { $0.contains("function installAtmaYouTubeProtection") }, mode.hasBlocker)
            XCTAssertEqual(scripts.contains { $0.contains("function installAtmaSiteAdProtection") }, mode.hasBlocker)
            // Substitute an in-memory document and bundled MP4. No external
            // navigation, login, YouTube request or system PiP window is needed.
            page.navigationDelegate = nil
            page.loadHTMLString(html, baseURL: URL(string: "https://m.youtube.com/"))
            try await waitFor("!!document.querySelector('video') && document.readyState !== 'loading'", in: page)
            page.navigationDelegate = test
            if mode.hasPlayer {
                // A parsed <video> is not playable until WebKit knows the metadata.
                try await waitFor("document.querySelector('video')?.readyState>=1 && !!window.__atmaMediaPage", in: page)
            }
            let actual = try await script("""
                const handlers=window.webkit?.messageHandlers;
                return {player:!!window.__atmaMediaPage, controls:!!window.__atmaVideoControls,
                        background:window.__atmaMediaPage?.state().backgroundEnabled===true,
                        blocking:window.__atmaYouTubeProtection?.state().enabled===true,
                        trace:!!handlers?.atmaMedia, ui:!!handlers?.atma, paused:document.querySelector('video').paused};
                """, in: page)
            let flags = try XCTUnwrap(actual as? [String: Bool])
            XCTAssertEqual(flags, ["player": mode.hasPlayer, "controls": mode.hasPlayer,
                                   "background": mode == .background, "blocking": mode.hasBlocker,
                                   "trace": mode.hasPlayer, "ui": false, "paused": true], mode.rawValue)
            let started = try await script("""
                const v=document.querySelector('video');
                if(window.__atmaMediaPage)await window.__atmaMediaPage.command({type:'play'});
                else try { await v.play(); } catch(e) { if(e.name==='NotAllowedError')return false;throw e; }
                return true;
                """, in: page)
            if started as? Bool == true {
                try await waitFor("document.querySelector('video').currentTime>0.05", in: page)
                _ = try await script("document.querySelector('video').pause();return true;", in: page)
            } else {
                XCTAssertEqual(mode, .webkit, "Only unmodified WebKit can require a real tap in the test host")
            }
            XCTAssertTrue(controller.renderers.isEmpty)
            XCTAssertEqual(BrowserPageScripts.backgroundEnabled, background)
        }
    }

    func testPiPComparisonRejectsPrivateAndMalformedRequests() async throws {
        try await waitFor("!!document.getElementById('go-home') && !!document.body.dataset.mode", in: controller.ui)
        func assertRejected(_ body: [String: Any], action: String = "support/pip-test") async throws {
            let result = try await script("""
                try { await window.webkit.messageHandlers.atma.postMessage({action,body}); }
                catch { return true; }
                return false;
                """, in: controller.ui, arguments: ["action": action, "body": body])
            XCTAssertEqual(result as? Bool, true)
            XCTAssertNil(controller.presentedViewController)
        }
        try await assertRejected(["mode": "webkit"])
        try await assertRejected(["enabled": false], action: "support/pip-guard")
        controller.panel = "support"
        try await assertRejected(["enabled": 1], action: "support/pip-guard")
        try await assertRejected(["enabled": false, "url": "extra"], action: "support/pip-guard")
        for body: [String: Any] in [[:], ["mode": 1], ["mode": "other"], ["mode": "player", "url": "https://example.org"]] {
            try await assertRejected(body)
        }
        let index = controller.model.activeIndex
        controller.model.tabs[index].privateBrowsing = true
        try await assertRejected(["enabled": false], action: "support/pip-guard")
        try await assertRejected(["mode": "player"])
        XCTAssertNil(BrowserPiPComparison(browser: controller, mode: .player, ruleList: nil))
        controller.model.tabs[index].privateBrowsing = false
        controller.model.tabs[index].privateDesktopBrowsing = true
        try await assertRejected(["enabled": true], action: "support/pip-guard")
        try await assertRejected(["mode": "webkit"])
        XCTAssertNil(BrowserPiPComparison(browser: controller, mode: .webkit, ruleList: nil))
    }

    func testPiPComparisonClosesWithoutChangingTheActiveTab() async throws {
        controller.panel = "support"
        let tab = controller.model.active
        let original = controller.renderer(for: tab)
        let scripts = original.configuration.userContentController.userScripts.map(\.source)
        let history = controller.model.history.entries(isPrivateDesktop: false).map(\.id)
        let test = try XCTUnwrap(BrowserPiPComparison(browser: controller, mode: .player, ruleList: nil))
        let page = test.page
        XCTAssertFalse(page === original)
        XCTAssertFalse(page.configuration.userContentController === original.configuration.userContentController)
        XCTAssertTrue(page.configuration.websiteDataStore === original.configuration.websiteDataStore)
        let host = UINavigationController(rootViewController: test)
        host.modalPresentationStyle = .fullScreen
        test.loadViewIfNeeded()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            controller.present(host, animated: false) { continuation.resume() }
        }
        XCTAssertTrue(controller.presentedViewController === host)
        XCTAssertTrue(page.superview === test.view)
        XCTAssertNotNil(page.window)
        XCTAssertNotNil(test.navigationItem.rightBarButtonItem)
        XCTAssertTrue(page.navigationDelegate === test)
        test.close()
        for _ in 0..<100 where controller.presentedViewController != nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(controller.presentedViewController)
        XCTAssertNil(page.superview)
        XCTAssertNil(page.navigationDelegate)
        XCTAssertTrue(page.configuration.userContentController.userScripts.isEmpty)
        XCTAssertTrue(controller.currentRenderer === original)
        XCTAssertEqual(controller.panel, "support")
        XCTAssertEqual(controller.model.activeTabId, tab.id)
        XCTAssertEqual(controller.model.active.url, tab.url)
        XCTAssertEqual(controller.model.history.entries(isPrivateDesktop: false).map(\.id), history)
        XCTAssertEqual(original.configuration.userContentController.userScripts.map(\.source), scripts)
        XCTAssertTrue(controller.uiStartup.supportReport()?.contains("PiP player +") == true)

        let early = try XCTUnwrap(BrowserPiPComparison(browser: controller, mode: .player, ruleList: nil))
        early.stop()
        early.loadViewIfNeeded()
        XCTAssertNil(early.page.superview)
        XCTAssertNil(early.page.navigationDelegate)
        XCTAssertTrue(early.page.configuration.userContentController.userScripts.isEmpty)
    }
}
