import Foundation

enum GagarkaLeoMediaCommand: String {
    case photo, video, audio, closeCamera, wake, stop

    static let recognitionPhrases = [
        "Ле видео", "Лео видео", "Ле снимай", "Лео снимай",
        "Ле фото", "Лео фото", "Ле фоткай", "Лео фоткай",
        "Для фото", "Для видео",
        "Стоп", "Ле стоп", "Останови", "Лео диктофон",
        "Лео выключи камеру", "Лео переведи", "Лео позвони"
    ]

    private static let names: Set<Substring> = ["ле", "лео", "лево"]
    private static let wakePattern = try! NSRegularExpression(
        pattern: #"(?i)\b(?:лео|ле|лево)\b[\s,.:!?—-]*"#
    )
    private static let stopPattern = try! NSRegularExpression(pattern: #"(?i)\b(?:стоп|останови)\b[^\p{L}\p{N}]*$"#)

    static func wordCount(in transcript: String) -> Int {
        transcript.split { !$0.isLetter && !$0.isNumber }.count
    }

    static func freshStopWordCount(in transcript: String, after count: Int, pendingRequestStart: Int?,
                                   acceptingRevisionOfStart: Bool = false) -> Int? {
        let whole = NSRange(transcript.startIndex..., in: transcript)
        let words = wordCount(in: transcript)
        guard let stop = stopPattern.firstMatch(in: transcript, range: whole) else { return nil }
        // Apple Speech can replace a one-word wake result with the standalone stop word.
        // Dispatching stop closes this recognition task, so its revisions cannot stop another clip.
        guard words > count || (words == 1 && pendingRequestStart == nil)
                || (words == count && acceptingRevisionOfStart) else { return nil }
        if let pendingRequestStart, stop.range.location > pendingRequestStart {
            let prefixLength = stop.range.location - pendingRequestStart
            guard let prefix = Range(NSRange(location: pendingRequestStart, length: prefixLength), in: transcript),
                  let last = transcript[prefix].last(where: { !$0.isWhitespace }),
                  ".!?".contains(last) else { return nil }
        }
        return words
    }

    enum Request: Equatable {
        case translate(String)
        case call(String)
    }

    static func request(in transcript: String) -> (position: Int, action: Request)? {
        let range = NSRange(transcript.startIndex..., in: transcript)
        guard let wake = wakePattern.matches(in: transcript, range: range).last,
              let prefix = Range(wake.range, in: transcript) else { return nil }
        let parts = transcript[prefix.upperBound...].split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.count == 2 else { return nil }
        let argument = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !argument.isEmpty else { return nil }
        switch parts[0].lowercased() {
        case "переведи": return (wake.range.location, .translate(argument))
        case "позвони": return (wake.range.location, .call(argument))
        default: return nil
        }
    }

    static func telephoneNumber(_ spoken: String) -> String? {
        let leading = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let digitNames: [String: String] = [
            "ноль": "0", "нуль": "0", "один": "1", "два": "2", "три": "3", "четыре": "4",
            "пять": "5", "шесть": "6", "семь": "7", "восемь": "8", "девять": "9",
        ]
        var tokens = leading.lowercased().split { !$0.isLetter && !$0.isNumber }
        if tokens.first == "на" { tokens.removeFirst() }
        if tokens.first == "номер" { tokens.removeFirst() }
        let international = tokens.first == "плюс" || leading.hasPrefix("+")
        if tokens.first == "плюс" { tokens.removeFirst() }
        var digits = ""
        for token in tokens {
            if let digit = digitNames[String(token)] { digits += digit }
            else if token.allSatisfy({ $0.isASCII && $0.isNumber }) { digits += token }
            else { return nil }
        }
        guard (6...15).contains(digits.count) else { return nil }
        return international ? "+" + digits : digits
    }

    static func latest(in transcript: String, canStop: Bool, armed: Bool = false) -> Self? {
        let words = transcript.lowercased().split { !$0.isLetter }
        guard let last = words.last else { return nil }
        if canStop, last == "стоп" || last == "останови" { return .stop }
        if names.contains(last) { return .wake }
        if words.count == 2, words.first == "для" {
            if last == "фото" { return .photo }
            if last == "видео" { return .video }
        }
        var prefix = words.dropLast()
        if last == "камеру", prefix.last == "выключи" {
            prefix = prefix.dropLast()
            return prefix.last.map(names.contains) == true || (armed && prefix.isEmpty) ? .closeCamera : nil
        }
        if let verb = prefix.last, ["сделай", "запиши", "сними"].contains(verb) { prefix = prefix.dropLast() }
        guard prefix.last.map(names.contains) == true || (armed && prefix.isEmpty) else { return nil }
        switch last {
        case "фото", "фоткай", "ото": return .photo
        case "видео", "снимай", "фиксируй": return .video
        case "аудио", "диктофон", "звук", "пиши": return .audio
        default: return nil
        }
    }
}
