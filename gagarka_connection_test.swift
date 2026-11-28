import Foundation

@main
struct GagarkaConnectionTest {
    static func main() {
        let unnamedGlasses = Data([0x13, 0x59, 0x81, 0x5A, 0x06, 0, 0, 0, 0, 0, 0])
        let unrelatedXiaomi = Data([0x13, 0x59, 0x34, 0x12, 0x06, 0, 0, 0, 0, 0, 0])
        precondition(GagarkaGlasses.matchesAdvertisement(name: nil, miBeacon: unnamedGlasses))
        precondition(GagarkaGlasses.matchesAdvertisement(name: "Xiaomi AI Glasses 1234", miBeacon: nil))
        precondition(GagarkaGlasses.matchesAdvertisement(name: "小米AI眼镜", miBeacon: nil))
        precondition(!GagarkaGlasses.matchesAdvertisement(name: "Xiaomi sensor", miBeacon: unrelatedXiaomi))
        precondition(!GagarkaGlasses.matchesAdvertisement(name: nil, miBeacon: Data([0x13, 0x59, 0x81, 0x5A])))
        precondition(!GagarkaGlasses.matchesAdvertisement(name: nil, miBeacon: nil))
        precondition(GlassesLinkState.timedOut.shouldRetry && GlassesLinkState.failed.shouldRetry)
        precondition(!GlassesLinkState.connected.shouldRetry)
        print("Glasses discovery and connection state checks passed.")
    }
}
