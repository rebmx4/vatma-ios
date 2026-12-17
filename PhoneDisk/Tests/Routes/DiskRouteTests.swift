import XCTest
@testable import PhoneDisk

final class DiskRouteTests: XCTestCase {
    func testQueueFilterChecksLegacyAccessOncePerPass() {
        var checks = 0
        func hasLegacy() -> Bool { checks += 1; return true }
        let mine = DiskJob(id: "a", name: "a", computerID: "mine")
        let other = DiskJob(id: "b", name: "b", computerID: "other")
        let old = DiskJob(id: "c", name: "c")
        let paired = Transfers.computerFilter(computerID: "mine", hasLegacy: hasLegacy())
        XCTAssertTrue(paired(mine))
        XCTAssertFalse(paired(other))
        XCTAssertFalse(paired(old))
        XCTAssertEqual(checks, 0)
        let legacy = Transfers.computerFilter(computerID: nil, hasLegacy: hasLegacy())
        XCTAssertEqual(Array(repeating: old, count: 2_000).filter(legacy).count, 2_000)
        XCTAssertFalse(legacy(mine))
        XCTAssertEqual(checks, 1)
        let disconnected = Transfers.computerFilter(computerID: nil, hasLegacy: false)
        XCTAssertFalse(disconnected(old))
        XCTAssertFalse(disconnected(mine))
    }

    func testNamesPreserveExtensionsAndFitStaging() {
        let long = String(repeating: "Видео 🎬 ", count: 60) + "на телефон.project42"
        let safe = Transfers.safeFilename(long)
        XCTAssertLessThanOrEqual(safe.utf8.count, 235)
        XCTAssertTrue(safe.hasSuffix(".project42"))
        XCTAssertEqual(Transfers.safeFilename("CON.txt"), "_CON.txt")
        XCTAssertEqual(Transfers.safeFilename("Файл без расширения"), "Файл без расширения")
        XCTAssertEqual(Transfers.safeFilename(""), "Файл")
    }

    func testRangeCheckpointsAndCancellableWait() {
        let lan = ResumableTransfers.downloadBlockSize(tailnet:false)
        let remote = ResumableTransfers.downloadBlockSize(tailnet:true)
        XCTAssertGreaterThan(remote, 0)
        XCTAssertLessThan(remote, lan)
        XCTAssertLessThanOrEqual(lan, 64 * 1024 * 1024)
        var job = DiskJob(id: "test", name: "test.bin", downloadURL: URL(string:"https://example.test/test.bin"))
        for phase in ["Ожидание сети", "Обновление входа", "Ожидание службы передачи на ПК", "Уточнение версии файла"] {
            job.phase = phase
            XCTAssertTrue(job.canStopDownload)
            XCTAssertFalse(job.canRemoveDownload)
        }
    }

    func testVerifiedCapabilitiesNeverCrossComputersOrRoutes() throws {
        let id = String(repeating: "2", count: 32)
        let lan = try XCTUnwrap(DiskRoute.companion(id: id, host: "192.168.0.20", port: 18119))
        let other = try XCTUnwrap(DiskRoute.companion(id: id, host: "192.168.0.30", port: 18119))
        let remote = try XCTUnwrap(DiskRoute.companion(id: id, host: "100.70.1.8", port: 18119))
        let local = DiskCapabilities(version: 2, serverId: id, lan: true, autoFinishUploads: true)
        let tailnet = DiskCapabilities(version: 2, serverId: id, lan: false)
        XCTAssertTrue(local.reusable(on: lan, selected: lan, serverID: id, age: .seconds(9)))
        XCTAssertFalse(local.reusable(on: lan, selected: lan, serverID: id, age: .seconds(10)))
        XCTAssertFalse(local.reusable(on: lan, selected: other, serverID: id, age: .zero))
        XCTAssertFalse(local.reusable(on: lan, selected: nil, serverID: id, age: .zero))
        XCTAssertFalse(local.reusable(on: lan, selected: lan, serverID: "another", age: .zero))
        XCTAssertFalse(local.reusable(on: remote, selected: remote, serverID: id, age: .zero))
        XCTAssertTrue(tailnet.reusable(on: remote, selected: remote, serverID: id, age: .seconds(2)))
        XCTAssertFalse(tailnet.reusable(on: remote, selected: remote, serverID: id, age: .seconds(3)))
        XCTAssertFalse(tailnet.reusable(on: .internet, selected: .internet, serverID: id, age: .zero))
    }

    @MainActor func testHealthyLANDoesNotProbeTailscale() async throws {
        let lan = try XCTUnwrap(DiskRoute.local("10.250.21.246", port: 18113))
        let tailnet = try XCTUnwrap(DiskRoute.tailnetRoute("100.71.20.3", port: 18113))
        var attempts: [DiskRoute] = []
        let route = await DiskRoutes.firstReachable(local: [lan], fallbacks: [tailnet]) {
            attempts.append($0)
            return true
        }
        XCTAssertEqual(attempts, [lan])
        XCTAssertEqual(route, lan)
    }

    @MainActor func testUnavailableLANUsesTheExistingTailnetEndpoint() async throws {
        let lan = try XCTUnwrap(DiskRoute.local("192.168.1.40", port: 18113))
        let tailnet = try XCTUnwrap(DiskRoute.tailnetRoute("100.71.20.3", port: 18113))
        var attempts: [DiskRoute] = []
        let route = await DiskRoutes.firstReachable(local: [lan], fallbacks: [tailnet]) {
            attempts.append($0)
            return $0 == tailnet
        }
        XCTAssertEqual(attempts, [lan, tailnet])
        XCTAssertEqual(route, tailnet)
        XCTAssertEqual(DiskRoute.restore(tailnet.backgroundIdentifier), tailnet)
        XCTAssertFalse(tailnet.isLocal)
        XCTAssertNil(DiskRoute.local(try XCTUnwrap(tailnet.address), port: tailnet.port))
    }

    @MainActor func testNoRouteWhenBothChecksFail() async throws {
        let lan = try XCTUnwrap(DiskRoute.local("10.250.21.246", port: 18113))
        let tailnet = try XCTUnwrap(DiskRoute.tailnetRoute("100.71.20.3", port: 18113))
        let route = await DiskRoutes.firstReachable(local: [lan], fallbacks: [tailnet]) { _ in false }
        XCTAssertNil(route)
    }

    @MainActor func testRejectedLearnedTailnetFallsBackToTheOriginalAddress() async throws {
        let lan = try XCTUnwrap(DiskRoute.local("192.168.1.40", port: 18113))
        let learned = try XCTUnwrap(DiskRoute.tailnetRoute("100.71.20.3", port: 18113))
        let original = try XCTUnwrap(DiskRoute.tailnetRoute("100.71.20.4", port: 18113))
        var attempts: [DiskRoute] = []
        let route = await DiskRoutes.firstReachable(local: [lan], fallbacks: [learned, original]) {
            attempts.append($0)
            return $0 == original
        }
        XCTAssertEqual(attempts, [lan, learned, original])
        XCTAssertEqual(route, original)
    }

    func testAdvertisementKeepsTheBoundComputerAndPort() throws {
        let id = "0123456789abcdef0123456789abcdef"
        let otherID = String(repeating: "9", count: 32)
        let lan = try XCTUnwrap(DiskRoute.companion(id: id, host: "192.168.1.40", port: 18119))
        let advertisement = DiskRouteAdvertisement(serverId: id, tailnet: "100.71.20.3")
        let learned = try XCTUnwrap(advertisement.tailnetRoute(for: id, via: lan))
        XCTAssertEqual(learned.companionID, id)
        XCTAssertEqual(learned.port, lan.port)
        XCTAssertTrue(learned.isTailnet)
        XCTAssertNil(advertisement.tailnetRoute(for: otherID, via: lan))
        XCTAssertNil(DiskRouteAdvertisement(serverId: otherID, tailnet: "100.71.20.3")
            .tailnetRoute(for: otherID, via: lan))
    }

    func testLegacyAdvertisementAcceptsOnlyAnAddressWithinTailnet() throws {
        let id = "0123456789abcdef0123456789abcdef"
        let lan = try XCTUnwrap(DiskRoute.local("192.168.1.40", port: 18113))
        let advertisement = DiskRouteAdvertisement(serverId: id, tailnet: "100.71.20.3")
        XCTAssertEqual(advertisement.tailnetRoute(for: id, via: lan),
                       DiskRoute.tailnetRoute("100.71.20.3", port: 18113))
        for address in [nil, "192.168.1.41", "203.0.113.12", "100.128.20.3", "100.63.20.3"] {
            XCTAssertNil(DiskRouteAdvertisement(serverId: id, tailnet: address).tailnetRoute(for: id, via: lan))
        }
    }

    func testPairedBackgroundSessionRestoresTheComputerAndAddress() throws {
        let id = "0123456789abcdef0123456789abcdef"
        let route = try XCTUnwrap(DiskRoute.companion(id: id, host: "192.168.1.32", port: 18119))
        let tailnet = try XCTUnwrap(DiskRoute.companion(id: id, host: "100.71.20.3", port: 18119))
        XCTAssertEqual(DiskRoute.restore(route.backgroundIdentifier), route)
        XCTAssertEqual(DiskRoute.restore(tailnet.backgroundIdentifier), tailnet)
        XCTAssertEqual(route.webOrigin?.absoluteString, "https://192.168.1.32:18119/")
        XCTAssertTrue(route.isLocal)
        XCTAssertTrue(tailnet.isTailnet)
        XCTAssertFalse(route.acceptsBackgroundURL(tailnet.webOrigin))
    }

    func testPairingQRExpectsAPrivateAddressAndExactComputerIdentity() throws {
        let id = "0123456789abcdef0123456789abcdef"
        let fingerprint = String(repeating: "9", count: 64)
        let invitation = "phonedisk://pair?v=1&id=\(id)&host=192.168.1.32&port=18119&pin=\(fingerprint)&code=\(String(repeating: "q", count: 43))"
        XCTAssertEqual(PairInvitation(invitation)?.id, id)
        XCTAssertNil(PairInvitation(invitation + "&id=" + id))
        XCTAssertNil(PairInvitation(invitation.replacingOccurrences(of: "192.168.1.32", with: "203.0.113.40")))
        XCTAssertNil(PairInvitation(invitation.replacingOccurrences(of: "192.168.1.32", with: "100.71.20.3")))
    }

    func testCameraPairingLinkKeepsTheCodeInTheFragment() throws {
        let id = "0123456789abcdef0123456789abcdef"
        let pin = String(repeating: "9", count: 64)
        let code = String(repeating: "q", count: 43)
        let fields = "v=1&id=\(id)&host=192.168.1.32&port=18119&pin=\(pin)&code=\(code)&tailnet=100.71.20.3"
        let path = "https://rynpro.ru/disk/connect/"
        let invitation = try XCTUnwrap(PairInvitation(path + "#" + fields))
        XCTAssertEqual(invitation.id, id)
        XCTAssertEqual(invitation.host, "192.168.1.32")
        XCTAssertEqual(invitation.port, 18119)
        XCTAssertEqual(invitation.fingerprint, pin)
        XCTAssertEqual(invitation.code, code)
        XCTAssertEqual(invitation.tailnet, "100.71.20.3")
        XCTAssertNil(PairInvitation(path + "?" + fields))
        XCTAssertNil(PairInvitation(path + "?extra=1#" + fields))
        XCTAssertNil(PairInvitation(path + "#" + fields + "&code=" + code))
        XCTAssertNil(PairInvitation(path + "#" + fields + "#other-fragment"))
        XCTAssertNil(PairInvitation("http://rynpro.ru/disk/connect/#" + fields))
        XCTAssertNil(PairInvitation("https://www.rynpro.ru/disk/connect/#" + fields))
        XCTAssertNil(PairInvitation("https://rynpro.ru:443/disk/connect/#" + fields))
        XCTAssertNil(PairInvitation("https://rynpro.ru/disk/#" + fields))
    }
}
