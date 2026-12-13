import XCTest
import WebKit
@testable import ATMA

extension BrowserRenderingTests {
    func testPiPReturnsToInlineWithoutLeaveWhenWebKitKeepsTheOldOwner() async throws {
        let page = try await openVideo()
        // The media and ATMA scripts are real. Only the presentation signals
        // are simulated, including a missing leavepictureinpicture callback.
        let result = try await script("""
            const v=document.querySelector('video'), player=window.__atmaMediaPage;
            const send=name=>v.dispatchEvent(new Event(name));
            Object.defineProperty(v,'webkitSupportsPresentationMode',{configurable:true,value:()=>true});
            Object.defineProperty(v,'webkitPresentationMode',{configurable:true,writable:true,value:'fullscreen'});
            send('webkitbeginfullscreen');
            Object.defineProperty(document,'pictureInPictureElement',{configurable:true,writable:true,value:v});
            v.webkitPresentationMode='picture-in-picture';
            send('webkitpresentationmodechanged');
            send('enterpictureinpicture');
            const entered=player.state().pip && !player.pictureInPictureTarget();
            const start=v.currentTime;
            v.webkitPresentationMode='inline';
            send('webkitpresentationmodechanged');
            await new Promise(resolve=>setTimeout(resolve,1500));
            const ready=player.state().pip && player.state().pipRetry && player.pictureInPictureTarget()===v;
            const playing=!v.paused && v.currentTime>start;
            document.pictureInPictureElement=null;
            send('leavepictureinpicture');
            const left=!player.state().pip && !player.state().pipRetry && player.pictureInPictureTarget()===v;
            delete document.pictureInPictureElement;
            delete v.webkitPresentationMode;
            delete v.webkitSupportsPresentationMode;
            return {entered,ready,playing,left};
            """, in: page)
        let flags = try XCTUnwrap(result as? [String: Bool])
        for flag in ["entered", "ready", "playing", "left"] {
            XCTAssertEqual(flags[flag], true, flag)
        }
    }

    func testDelayedPiPDismissalDoesNotKeepThePlayingVideoReserved() async throws {
        let page = try await openVideo()
        // A real playing MP4 and native bridge, but the order of AVKit events is
        // controlled here. The simulator does not need to create a PiP window.
        let result = try await script("""
            const v=document.querySelector('video'), player=window.__atmaMediaPage;
            Object.defineProperty(v,'webkitPresentationMode',{configurable:true,value:'picture-in-picture',writable:true});
            Object.defineProperty(v,'webkitSupportsPresentationMode',{configurable:true,value:()=>true});
            Object.defineProperty(document,'pictureInPictureElement',{configurable:true,value:v});
            const send=name=>v.dispatchEvent(new Event(name));
            const start=v.currentTime;
            send('enterpictureinpicture');
            const entered=player.state().pip && !player.pictureInPictureTarget();
            send('leavepictureinpicture');
            await new Promise(resolve=>setTimeout(resolve,1100));
            v.webkitPresentationMode='inline';
            const ready=player.pictureInPictureTarget()===v;
            const playing=!v.paused && v.currentTime>start;
            send('enterpictureinpicture');
            const reopened=player.state().pip;
            delete document.pictureInPictureElement;
            delete v.webkitPresentationMode;
            delete v.webkitSupportsPresentationMode;
            send('leavepictureinpicture');
            return {entered,ready,playing,reopened};
            """, in: page)
        let flags = try XCTUnwrap(result as? [String: Bool])
        for flag in ["entered", "ready", "playing", "reopened"] {
            XCTAssertEqual(flags[flag], true, flag)
        }
    }

    func testPlaybackContinuesAcrossPeriodicNativeMediaStateReports() async throws {
        let page = try await openVideo()
        let startValue = try await script("return document.querySelector('video').currentTime;", in: page)
        let start = try XCTUnwrap(startValue as? Double)
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let statusValue = try await script("const v=document.querySelector('video'); return {paused:v.paused,time:v.currentTime};", in: page)
        let status = try XCTUnwrap(statusValue as? [String: Any])
        XCTAssertEqual(status["paused"] as? Bool, false, "State reporting must not stop the website's player")
        XCTAssertGreaterThan(try XCTUnwrap(status["time"] as? Double), start + 2)
    }

    func testPiPTraceDoesNotReplacePlaybackStateOrAcceptArbitraryPageData() async throws {
        let page = try await openVideo()
        let received = expectation(description: "PiP diagnostics reached the native bridge")
        let originalTrace = controller.media.didTrace
        defer { controller.media.didTrace = originalTrace }
        var recorded: [String] = []
        controller.media.didTrace = { view, _, events in
            guard view === page else { return }
            recorded = events
            if events.last?.hasSuffix("pip-leave-event") == true { received.fulfill() }
        }
        _ = try await script("""
            const bridge = window.webkit.messageHandlers.atmaMedia;
            bridge.postMessage({version:1,pipTrace:'https://example.invalid/sensitive'});
            bridge.postMessage({version:1,pipTrace:'pip-target-blocked',available:false});
            bridge.postMessage({version:1,pipTrace:'native-pause-command'});
            bridge.postMessage({version:1,pipTrace:'pip-entry-event'});
            for(const pipTrace of ['pip-pause-event','pip-transfer-wait','pip-native-play',
                'pip-owner-first','pip-fullscreen-rearm',
                'pip-transfer-settled','pip-standard-held','pip-explicit-retry','pip-fullscreen-stale','pip-fullscreen-capture']){
                bridge.postMessage({version:1,pipTrace});
            }
            bridge.postMessage({version:1,pipTrace:'pip-transition-pause'});
            bridge.postMessage({version:1,pipTrace:'pip-play-blocked'});
            bridge.postMessage({version:1,pipTrace:'pip-leave-event'});
            return true;
            """, in: page)
        await fulfillment(of: [received], timeout: 5)
        XCTAssertTrue(recorded.contains { $0.hasSuffix("pip-entry-event") })
        XCTAssertTrue(recorded.contains { $0.hasSuffix("pip-transition-pause") })
        XCTAssertTrue(recorded.contains { $0.hasSuffix("pip-play-blocked") })
        for event in ["pip-pause-event", "pip-transfer-wait", "pip-native-play",
                      "pip-owner-first", "pip-fullscreen-rearm",
                      "pip-transfer-settled", "pip-standard-held", "pip-explicit-retry", "pip-fullscreen-stale", "pip-fullscreen-capture"] {
            XCTAssertTrue(recorded.contains { $0.hasSuffix(event) }, event)
        }
        XCTAssertFalse(recorded.contains { $0.contains("sensitive") || $0.contains("pip-target-blocked") || $0.contains("native-pause-command") })
        XCTAssertEqual(controller.media.state["available"] as? Bool, true)
        XCTAssertEqual(controller.media.state["paused"] as? Bool, false)
        XCTAssertEqual(controller.media.state["pip"] as? Bool, false)
    }
}
