import Foundation
import Security

enum XiaomiLinkState: Equatable {
    case idle
    case negotiating
    case verifying
    case confirming
    case ready
    case failed(String)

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
        case .failed(let message): return message
        }
    }
}

struct XiaomiGlassesSession {
    private(set) var state = XiaomiLinkState.idle
    private(set) var battery: Int?
    private var token: Data?
    private var nonce = Data()
    private var keys: MiAuth.SessionKeys?
    private var buffer = [UInt8]()
    private var sequence: UInt8 = 0
    private var pending: [UInt8: Data] = [:]

    static func parseKey(_ text: String) -> Data? {
        let chars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard chars.count == 32,
              chars.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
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
            fail("Нужен ключ из 32 шестнадцатеричных символов")
            return nil
        }
        var random = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            fail("iPhone не смог создать случайный запрос")
            return nil
        }
        nonce = Data(random)
        token = key
        state = .negotiating
        return MiFrame.encode(kind: MiFrame.kindSessionConfig, seq: 0, payload: MiFrame.startSessionPayload)
    }

    mutating func timeout() {
        switch state {
        case .negotiating: fail("Очки не ответили на открытие канала FE95")
        case .verifying: fail("Очки не прислали ответ для проверки ключа")
        case .confirming: fail("Очки не подтвердили сессию")
        default: break
        }
    }

    mutating func fail(_ message: String) {
        self = Self()
        state = .failed(message)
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
            guard error == 0, let account = command.message(3), account.varints[3, default: 0] == 0 else {
                fail("Очки отклонили проверку ключа")
                return nil
            }
            guard let verify = account.message(31), let deviceNonce = verify.blobs[1],
                  let signature = verify.blobs[2], deviceNonce.count == 16, signature.count == 32,
                  let token
            else {
                fail("Очки прислали неполный ответ проверки ключа")
                return nil
            }
            guard let verified = MiAuth.confirmCommand(
                authKey: token, phoneNonce: nonce, watchNonce: deviceNonce, watchHmac: signature, deviceName: "Gaga"
            ) else {
                fail("Ключ не совпал с подписью очков")
                return nil
            }
            keys = verified.keys
            self.token = nil
            nonce.removeAll()
            state = .confirming
            return sendCommand(verified.command, encrypted: false)
        case .confirming where type == 1 && subtype == 27:
            guard error == 0, let account = command.message(3), account.varints[3, default: 0] == 0,
                  account.message(33)?.varints[1] == 1 else {
                fail("Очки отклонили подтверждение сессии")
                return nil
            }
            guard let keys, let status = try? MIWBTAESCTR.encrypt(
                MiAuth.batteryCommand(), key: keys.encryptionKey, initialCounter: keys.encryptionKey
            ) else {
                fail("Не удалось зашифровать запрос состояния")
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
