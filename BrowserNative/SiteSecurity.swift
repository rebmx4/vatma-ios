import Foundation
import Security
import CryptoKit
import WebKit

enum SiteTrust {
    private static let serviceDomains: Set<String> = ["vk.com", "vk.ru", "dzen.ru", "ya.ru", "yandex.ru", "rutube.ru", "ok.ru"]
    private static let bankDomains: Set<String> = ["vtb.ru", "tbank.ru", "sber.ru", "sberbank.ru", "sberbank.com"]
    private static let approvedDomains = serviceDomains.union(bankDomains)

    static func allowsBundledRoots(for host: String) -> Bool {
        let host = host.lowercased()
        guard !host.isEmpty, host == host.trimmingCharacters(in: CharacterSet(charactersIn: ".")) else { return false }
        return approvedDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func evaluate(_ trust: SecTrust, for host: String) -> Bool {
        guard allowsBundledRoots(for: host),
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess else { return false }
        if SecTrustEvaluateWithError(trust, nil) { return true }
        let anchors = pinnedRoots()
        guard !anchors.isEmpty,
              SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, false) == errSecSuccess else { return false }
        // Keep hostname and expiry validation; only the bundled root is added.
        return SecTrustEvaluateWithError(trust, nil)
    }

    private static func pinnedRoots() -> [SecCertificate] {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("certificates", isDirectory: true),
              let manifest = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let document = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              let rows = document["certificates"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard row["type"] as? String == "root", let file = row["file"] as? String,
                  file == (file as NSString).lastPathComponent, !file.contains("\\"),
                  let expected = row["sha256"] as? String,
                  let fingerprint = row["fingerprint256"] as? String,
                  let pem = try? Data(contentsOf: folder.appendingPathComponent(file)),
                  digest(pem) == expected.lowercased(), let text = String(data: pem, encoding: .utf8) else { return nil }
            let body = text.replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "")
                .replacingOccurrences(of: "-----END CERTIFICATE-----", with: "")
                .filter { !$0.isWhitespace }
            guard let der = Data(base64Encoded: body), digest(der) == fingerprint.replacingOccurrences(of: ":", with: "").lowercased(),
                  let cert = SecCertificateCreateWithData(nil, der as CFData),
                  let key = SecCertificateCopyKey(cert),
                  let attributes = SecKeyCopyAttributes(key) as? [String: Any],
                  attributes[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeRSA as String else { return nil }
            return cert
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
final class SiteBlocker {
    private var ruleList: WKContentRuleList?
    private var comparisonRequests: [(WKContentRuleList?) -> Void] = []
    private var views: [ObjectIdentifier: WeakView] = [:]
    private var installed: Set<ObjectIdentifier> = []
    private var pendingLoads: [ObjectIdentifier: URLRequest] = [:]
    private(set) var error: String?
    var didChange: (() -> Void)?

    init() {
        guard let url = Bundle.main.url(forResource: "content-blocker", withExtension: "json", subdirectory: "BrowserUI"),
              let rules = try? String(contentsOf: url, encoding: .utf8) else {
            error = "Bundled content rules are missing."
            return
        }
        let digest = SHA256.hash(data: Data(rules.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
        let identifier = "atma.website-filter.v3." + digest
        let store = WKContentRuleListStore.default()!
        store.lookUpContentRuleList(forIdentifier: identifier) { [weak self] cached, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if let cached { self.finishLoading(cached, error: nil) }
                else {
                    store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules) { [weak self] list, error in
                        DispatchQueue.main.async { self?.finishLoading(list, error: error) }
                    }
                }
            }
        }
    }

    private func finishLoading(_ list: WKContentRuleList?, error: Error?) {
        ruleList = list
        self.error = error?.localizedDescription ?? (list == nil ? "Content rules did not compile." : nil)
        for entry in Array(views.values) { if let view = entry.view { apply(to: view) } }
        let pending = pendingLoads
        pendingLoads.removeAll()
        for (id, request) in pending {
            if let view = views[id]?.view { view.load(request) }
        }
        let comparisons = comparisonRequests
        comparisonRequests.removeAll()
        for reply in comparisons { reply(ruleList) }
        didChange?()
    }

    // Reuse the compiled list without registering a comparison view as a
    // browser renderer or applying the user's ordinary page scripts to it.
    func rulesForComparison(_ reply: @escaping (WKContentRuleList?) -> Void) {
        if ruleList != nil || error != nil { reply(ruleList) }
        else { comparisonRequests.append(reply) }
    }

    var available: Bool { ruleList != nil }

    func apply(to view: WKWebView) {
        views = views.filter { $0.value.view != nil }
        installed.formIntersection(Set(views.keys))
        let id = ObjectIdentifier(view)
        views[id] = WeakView(view)
        if let ruleList, !installed.contains(id) {
            view.configuration.userContentController.add(ruleList)
            installed.insert(id)
        }
        BrowserPageScripts.configure(view, blocking: true)
    }

    func load(_ request: URLRequest, in view: WKWebView) {
        apply(to: view)
        if ruleList != nil || error != nil { view.load(request) }
        else { pendingLoads[ObjectIdentifier(view)] = request }
    }

    func hasPendingLoad(in view: WKWebView) -> Bool {
        pendingLoads[ObjectIdentifier(view)] != nil
    }

    func cancelPendingLoad(in view: WKWebView) {
        pendingLoads.removeValue(forKey: ObjectIdentifier(view))
    }

    func forget(_ view: WKWebView) {
        let id = ObjectIdentifier(view)
        cancelPendingLoad(in: view)
        views.removeValue(forKey: id)
        installed.remove(id)
    }

    private final class WeakView {
        weak var view: WKWebView?
        init(_ view: WKWebView) { self.view = view }
    }
}
