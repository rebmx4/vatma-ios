import Foundation

enum GlassesLinkState: Equatable {
    case idle, connecting, connected, disconnected, reset, timedOut, failed

    var title: String {
        switch self {
        case .idle: "Не подключено"
        case .connecting: "Подключение…"
        case .connected: "Подключено"
        case .disconnected: "Отключено"
        case .reset: "Сброшено"
        case .timedOut: "Таймаут подключения"
        case .failed: "Ошибка подключения"
        }
    }

    var shouldRetry: Bool {
        self == .timedOut || self == .failed
    }
}

enum GagarkaGlasses {
    static func matchesName(_ name: String) -> Bool {
        name.localizedCaseInsensitiveContains("Xiaomi AI Glasses")
            || name.localizedCaseInsensitiveContains("BFA7")
            || name.localizedCaseInsensitiveContains("小米AI眼镜")
    }

    static func matchesAdvertisement(name: String?, miBeacon: Data?) -> Bool {
        if let name, matchesName(name) { return true }
        // In Xiaomi's FE95 MiBeacon frame the little-endian product ID follows
        // two frame-control bytes. These glasses reported product 0x5A81.
        guard let miBeacon, miBeacon.count >= 5 else { return false }
        return miBeacon.dropFirst(2).prefix(2).elementsEqual([0x81, 0x5A])
    }
}

enum GlassesMicrophoneState: Equatable {
    case unchecked, active, phone, other, unavailable, error

    var title: String {
        switch self {
        case .unchecked: "Ожидает проверки"
        case .active: "Микрофон очков выбран"
        case .phone: "Выбран микрофон iPhone"
        case .other: "Выбран другой микрофон"
        case .unavailable: "Микрофон недоступен"
        case .error: "Не удалось проверить микрофон"
        }
    }
}
