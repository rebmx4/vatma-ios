import Foundation
import Security

enum XiaomiLinkFailure: String, Equatable {
    case keyRequired = "key_required"
    case keyFormat = "key_format"
    case randomUnavailable = "random_unavailable"
    case channelTimeout = "channel_timeout"
    case verifyTimeout = "verify_timeout"
    case confirmTimeout = "confirm_timeout"
    case verifyRejected = "verify_rejected"
    case verifyIncomplete = "verify_incomplete"
    case bindingRequired = "binding_required"
    case signatureMismatch = "signature_mismatch"
    case confirmRejected = "confirm_rejected"
    case batteryEncryption = "battery_encryption_failed"

    var title: String {
        switch self {
        case .keyRequired: return "Импортируй ключ очков"
        case .keyFormat: return "Нужен ключ из 32 шестнадцатеричных символов"
        case .randomUnavailable: return "iPhone не смог создать случайный запрос"
        case .channelTimeout: return "Очки не ответили на открытие канала FE95"
        case .verifyTimeout: return "Очки не прислали ответ для проверки ключа"
        case .confirmTimeout: return "Очки не подтвердили сессию"
        case .verifyRejected: return "Очки отклонили запрос на проверку ключа"
        case .verifyIncomplete: return "Очки прислали неполный ответ проверки ключа"
        case .bindingRequired: return "Очки сообщают, что привязка Xiaomi не завершена"
        case .signatureMismatch: return "Ключ не совпал с подписью очков"
        case .confirmRejected: return "Очки отклонили подтверждение сессии"
        case .batteryEncryption: return "Не удалось зашифровать запрос состояния"
        }
    }
}

enum XiaomiLinkState: Equatable {
    case idle
    case negotiating
    case verifying
    case confirming
    case ready
    case failed(XiaomiLinkFailure)

    var diagnosticResult: String? {
        switch self {
        case .idle: return nil
        case .negotiating: return "negotiating"
        case .verifying: return "verifying"
        case .confirming: return "confirming"
        case .ready: return "authenticated"
        case .failed(let reason): return reason.rawValue
        }
    }

    var busy: Bool {
        self == .negotiating || self == .verifying || self == .confirming
    }

    var title: String {
        switch self {
        case .idle: return "Сессия управления не открыта"
        case .negotiating: return "Жду ответа на открытие канала…"
        case .verifying: return "Проверяю ключ очков…"
        case .confirming: return "Жду подтверждения от очков…"
        case .ready: return "Очки подтвердили сессию управления"
        case .failed(let reason): return reason.title
        }
    }
}

struct XiaomiGlassesSession {
    private(set) var state = XiaomiLinkState.idle
    private(set) var battery: Int?
    private(set) var failureCode: UInt16?
    private var token: Data?
    private var nonce = Data()
    private var keys: MiAuth.SessionKeys?
    private var buffer = [UInt8]()
    private var sequence: UInt8 = 0
    private var pending: [UInt8: Data] = [:]

    static func importedKey(_ text: String) -> String? {
        let prefix = "gaga-key:v1:"
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmed.hasPrefix(prefix) ? String(trimmed.dropFirst(prefix.count)) : trimmed
        let chars = key.utf8
        guard chars.count == 32,
              chars.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        return key
    }

    static func parseKey(_ text: String) -> Data? {
        guard let input = importedKey(text) else { return nil }
        let chars = Array(input.utf8)
        var key = Data()
        for index in stride(from: 0, to: chars.count, by: 2) {
            guard let byte = UInt8(String(decoding: chars[index..<(index + 2)], as: UTF8.self), radix: 16)
            else { return nil }
            key.append(byte)
        }
        return key
    }

    mutating func start(key: Data) -> Data? {
        self = Self()
        guard key.count == 16 else {
            fail(.keyFormat)
            return nil
        }
        var random = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            fail(.randomUnavailable)
            return nil
        }
        nonce = Data(random)
        token = key
        state = .negotiating
        return MiFrame.encode(kind: MiFrame.kindSessionConfig, seq: 0, payload: MiFrame.startSessionPayload)
    }

    mutating func timeout() {
        switch state {
        case .negotiating: fail(.channelTimeout)
        case .verifying: fail(.verifyTimeout)
        case .confirming: fail(.confirmTimeout)
        default: break
        }
    }

    private mutating func fail(_ reason: XiaomiLinkFailure, code: UInt64? = nil) {
        self = Self()
        if let code { failureCode = UInt16(exactly: code) }
        state = .failed(reason)
    }

    mutating func receive(_ data: Data) -> [Data] {
        guard state.busy || state == .ready else { return [] }
        buffer.append(contentsOf: data)
        let frames = MiFrame.drain(&buffer)
        var output: [Data] = []
        for frame in frames {
            switch frame.kind {
            case MiFrame.kindSessionConfig:
                guard state == .negotiating, frame.payload.first == 2 else { continue }
                state = .verifying
                output.append(sendCommand(MiAuth.nonceCommand(phoneNonce: nonce), encrypted: false))
            case MiFrame.kindData:
                output.append(MiFrame.encode(kind: MiFrame.kindAck, seq: frame.seq, payload: Data()))
                if let next = handle(frame.payload) { output.append(next) }
            case MiFrame.kindAck:
                pending.removeValue(forKey: frame.seq)
            case MiFrame.kindNack:
                let resend = MiFrame.resendSeqs(next: sequence, nack: frame.seq)
                output.append(contentsOf: resend.compactMap { pending[$0] })
            default: break
            }
        }
        return output
    }

    private mutating func handle(_ payload: Data) -> Data? {
        guard payload.count >= 2, payload[0] & 0x0F == 1 else { return nil }
        let encrypted = payload[1] == 2
        guard encrypted || payload[1] == 1 else { return nil }
        var body = Data(payload.dropFirst(2))
        if encrypted {
            guard let keys, let decrypted = try? MIWBTAESCTR.encrypt(
                body, key: keys.decryptionKey, initialCounter: keys.decryptionKey
            ) else { return nil }
            body = decrypted
        }
        guard let command = PBMessage(body) else { return nil }
        let type = command.varints[1]
        let subtype = command.varints[2]
        let error = command.varints[100] ?? 0

        switch state {
        case .verifying where type == 1 && subtype == 26:
            guard error == 0 else {
                fail(.verifyRejected, code: error)
                return nil
            }
            guard let account = command.message(3) else {
                fail(.verifyIncomplete)
                return nil
            }
            if let code = account.varints[3], code != 0 {
                fail(code == 4 ? .bindingRequired : .verifyRejected, code: code)
                return nil
            }
            guard let verify = account.message(31), let deviceNonce = verify.blobs[1],
                  let signature = verify.blobs[2], deviceNonce.count == 16, signature.count == 32,
                  let token
            else {
                fail(.verifyIncomplete)
                return nil
            }
            guard let verified = MiAuth.confirmCommand(
                authKey: token, phoneNonce: nonce, watchNonce: deviceNonce, watchHmac: signature, deviceName: "Gaga"
            ) else {
                fail(.signatureMismatch)
                return nil
            }
            keys = verified.keys
            self.token = nil
            nonce.removeAll()
            state = .confirming
            return sendCommand(verified.command, encrypted: false)
        case .confirming where type == 1 && subtype == 27:
            let account = command.message(3)
            let code = error == 0 ? account?.varints[3] ?? 0 : error
            guard code == 0 else {
                fail(.confirmRejected, code: code)
                return nil
            }
            guard account?.message(33)?.varints[1] == 1 else {
                fail(.confirmRejected)
                return nil
            }
            guard let keys, let status = try? MIWBTAESCTR.encrypt(
                MiAuth.batteryCommand(), key: keys.encryptionKey, initialCounter: keys.encryptionKey
            ) else {
                fail(.batteryEncryption)
                return nil
            }
            state = .ready
            return sendCommand(status, encrypted: true)
        case .ready where encrypted && type == 2 && subtype == 1 && error == 0:
            if let level = MiAuth.batteryLevel(command), level <= 100 {
                battery = Int(level)
            }
        default: break
        }
        return nil
    }

    private mutating func sendCommand(_ body: Data, encrypted: Bool) -> Data {
        let frame = MiFrame.encode(
            kind: MiFrame.kindData, seq: sequence, payload: Data([1, encrypted ? 2 : 1]) + body
        )
        pending[sequence] = frame
        sequence &+= 1
        return frame
    }
}

enum XiaomiKeychain {
    private static func query(_ device: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ru.atma.gaga.xiaomi-glasses",
            kSecAttrAccount as String: device.uuidString
        ]
    }

    static func load(for device: UUID) -> Data? {
        var lookup = query(device)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func save(_ key: Data, for device: UUID) -> Bool {
        let lookup = query(device)
        let update = [kSecValueData as String: key]
        let result = SecItemUpdate(lookup as CFDictionary, update as CFDictionary)
        if result == errSecSuccess { return true }
        guard result == errSecItemNotFound else { return false }
        var attributes = lookup
        attributes[kSecValueData as String] = key
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }
}
