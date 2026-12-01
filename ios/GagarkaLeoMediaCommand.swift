import Foundation

enum GagarkaLeoMediaCommand: String {
    case photo, video, stop

    static func latest(in transcript: String, canStop: Bool) -> Self? {
        let words = transcript.lowercased().split { !$0.isLetter }
        guard let last = words.last else { return nil }
        if canStop, last == "стоп" || last == "останови" { return .stop }
        var prefix = words.dropLast()
        if let verb = prefix.last, ["сделай", "запиши", "сними"].contains(verb) { prefix = prefix.dropLast() }
        guard let wake = prefix.last, ["ле", "лео", "лево"].contains(wake) else { return nil }
        switch last {
        case "фото", "фоткай", "ото": return .photo
        case "видео", "снимай", "фиксируй": return .video
        default: return nil
        }
    }
}
