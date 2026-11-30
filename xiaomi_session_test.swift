import Foundation

@main
struct XiaomiGlassesSessionTests {
    static func main() {
        precondition(XiaomiGlassesSession.parseKey("0000000000000000000000000000000f")?.last == 15)
        precondition(XiaomiGlassesSession.parseKey("0000000000000000000000000000000x") == nil)
        let transferKey = "0123456789AbCdEf0123456789AbCdEf"
        precondition(XiaomiGlassesSession.importedKey(" gaga-key:v1:\(transferKey)\n") == transferKey)
        precondition(XiaomiGlassesSession.parseKey("gaga-key:v1:\(transferKey)") == XiaomiGlassesSession.parseKey(transferKey))
        precondition(XiaomiGlassesSession.importedKey("https://example.com/\(transferKey)") == nil)
        let key = Data(repeating: 0x34, count: 16)
        var session = XiaomiGlassesSession()
        precondition(session.start(key: key) != nil)
        let config = MiFrame.encode(kind: MiFrame.kindSessionConfig, seq: 0, payload: Data([2]))
        precondition(session.receive(Data(config.prefix(5))).isEmpty)
        let requests = session.receive(Data(config.dropFirst(5)))
        precondition(session.state == .verifying)
        var request = Array(requests[0])
        let challenge = PBMessage(Data(MiFrame.drain(&request)[0].payload.dropFirst(2)))
        let phoneNonce = challenge!.message(3)!.message(30)!.blobs[1]!
        let deviceNonce = Data(repeating: 0x78, count: 16)
        let material = MiCrypto.sessionKeyMaterial(authKey: key, phoneNonce: phoneNonce, watchNonce: deviceNonce)
        let deviceKey = Data(material.prefix(16))
        var verify = PBWriter()
        verify.bytes(1, deviceNonce)
        verify.bytes(2, MiCrypto.hmacSHA256(key: deviceKey, deviceNonce + phoneNonce))
        var account = PBWriter()
        account.message(31, verify)
        let verifyReply = authReply(subtype: 26, account: account)

        var unbound = session
        var unboundAccount = PBWriter()
        unboundAccount.varint(3, 4)
        _ = unbound.receive(authReply(subtype: 26, account: unboundAccount))
        precondition(unbound.state == .failed(.bindingRequired))
        precondition(unbound.failureCode == 4)

        var badSession = session
        var badVerify = PBWriter()
        badVerify.bytes(1, deviceNonce)
        badVerify.bytes(2, Data(repeating: 0, count: 32))
        var badAccount = PBWriter()
        badAccount.message(31, badVerify)
        precondition(badSession.receive(authReply(subtype: 26, account: badAccount)).count == 1)
        precondition(badSession.state == .failed(.signatureMismatch))
        precondition(badSession.state.diagnosticResult == "signature_mismatch")

        precondition(session.receive(verifyReply).count == 2)
        precondition(session.state == .confirming)
        var confirm = PBWriter()
        confirm.varint(1, 1)
        account = PBWriter()
        account.message(33, confirm)
        let statusRequest = session.receive(authReply(subtype: 27, account: account))
        precondition(statusRequest.count == 2)
        precondition(session.state == .ready)
        precondition(session.state.diagnosticResult == "authenticated")

        var battery = PBWriter()
        battery.varint(1, 73)
        var power = PBWriter()
        power.message(1, battery)
        var system = PBWriter()
        system.message(2, power)
        var status = PBWriter()
        status.varint(1, 2)
        status.varint(2, 1)
        status.message(4, system)
        _ = session.receive(dataFrame(Data([1, 1]) + status.data))
        precondition(session.battery == nil)
        let encrypted = try! MIWBTAESCTR.encrypt(status.data, key: deviceKey, initialCounter: deviceKey)
        _ = session.receive(dataFrame(Data([1, 2]) + encrypted))
        precondition(session.battery == 73)
        print("Xiaomi session tests passed")
    }

    static func authReply(subtype: UInt64, account: PBWriter) -> Data {
        var packet = PBWriter()
        packet.varint(1, 1)
        packet.varint(2, subtype)
        packet.message(3, account)
        return dataFrame(Data([1, 1]) + packet.data)
    }

    static func dataFrame(_ payload: Data) -> Data {
        MiFrame.encode(kind: MiFrame.kindData, seq: 0, payload: payload)
    }
}
