import Foundation

enum DiagnosticsTestError: Error {
    case invalidSetup
    case unexpectedQueueCount
    case deliveryFailed
}

@main
struct DiagnosticsDeliveryTest {
    static func main() async throws {
        try checkRemotePairing()
        guard CommandLine.arguments.count == 4 else { throw DiagnosticsTestError.invalidSetup }
        let page = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        guard let start = page.range(of: "gagadiag://pair/"),
              let end = page[start.lowerBound...].firstIndex(of: "<"),
              let setup = BFA7DiagnosticConfiguration.decode(code: String(page[start.lowerBound..<end])) else {
            throw DiagnosticsTestError.invalidSetup
        }

        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let mode = CommandLine.arguments[3]
        let config = mode == "wrong_pin"
            ? BFA7DiagnosticConfiguration(endpoint: setup.endpoint, fingerprint: String(repeating: "0", count: 64), token: setup.token)
            : setup
        let delivery = try BFA7DiagnosticDelivery(configuration: config, directory: directory) { status in
            print("Client queue: \(status.pending), delivered: \(status.delivered)")
        }
        let initialCount = try BFA7DiagnosticsOutbox(directory: directory).count
        guard initialCount == (mode == "resume" ? 1 : 0) else {
            throw DiagnosticsTestError.unexpectedQueueCount
        }

        let action = mode == "resume" ? "test.resumed" : "test." + mode
        await delivery.enqueue(BFA7DiagnosticEvent(action: action))
        if mode == "resume" {
            for _ in 0..<75 {
                if try BFA7DiagnosticsOutbox(directory: directory).count == 0 {
                    await delivery.stop()
                    return
                }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            await delivery.stop()
            throw DiagnosticsTestError.deliveryFailed
        }

        try await Task.sleep(nanoseconds: 1_500_000_000)
        await delivery.stop()
        guard try BFA7DiagnosticsOutbox(directory: directory).count == 1 else {
            throw DiagnosticsTestError.unexpectedQueueCount
        }
    }

    private static func checkRemotePairing() throws {
        let endpoint = "https://vatma.ru/bfa7-diagnostics/v1/events"
        let token = String(repeating: "a", count: 64)
        func decode(_ url: String, token input: String? = nil) throws -> BFA7DiagnosticConfiguration? {
            let payload = try JSONEncoder().encode(["endpoint": url, "token": input ?? token])
            return BFA7DiagnosticConfiguration.decode(code: payload.base64EncodedString())
        }
        guard let paired = try decode(endpoint), paired.fingerprint == nil,
              paired.endpoint.absoluteString == endpoint,
              try decode(endpoint + "?extra=1") == nil,
              try decode(endpoint.replacingOccurrences(of: "vatma.ru", with: "vatma.ru.example.com")) == nil,
              try decode(endpoint.replacingOccurrences(of: "vatma.ru", with: "vatma.ru:8443")) == nil,
              try decode("https://vatma.ru/v1/events") == nil,
              try decode(endpoint, token: "invalid") == nil else {
            throw DiagnosticsTestError.invalidSetup
        }
    }

}
