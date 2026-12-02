@main
struct LeoMediaCommandTest {
    static func main() {
        let cases: [(String, Bool, GagarkaLeoMediaCommand?)] = [
            ("Ле, фото!", false, .photo),
            ("Лео фото", false, .photo),
            ("Для фото!", false, .photo),
            ("Для видео", false, .video),
            ("Это фон для фото", false, nil),
            ("Это штатив для видео", false, nil),
            ("Ле фоткай", false, .photo),
            ("Лео фоткай", false, .photo),
            ("Лео, сделай фото", false, .photo),
            ("Лево, ото", false, .photo),
            ("Ле, снимай", false, .video),
            ("Лео снимай", false, .video),
            ("Ле видео", false, .video),
            ("Лео видео", false, .video),
            ("Ле, запиши видео", false, .video),
            ("Ле, видео. Стоп!", true, .stop),
            ("Стоп", true, .stop),
            ("Я сказал стоп", false, nil),
            ("сделай фото", false, nil),
            ("Ле, где видео", false, nil),
            ("Лео, диктофон", false, .audio),
            ("Лео, выключи камеру", false, .closeCamera),
            ("Лео", false, .wake),
            ("Выключи камеру", false, nil),
        ]
        for (text, canStop, expected) in cases {
            precondition(GagarkaLeoMediaCommand.latest(in: text, canStop: canStop) == expected, "Failed: \(text)")
        }
        precondition(GagarkaLeoMediaCommand.latest(in: "фото", canStop: false, armed: true) == .photo)
        precondition(GagarkaLeoMediaCommand.request(in: "Лео, переведи доброе утро")?.action == .translate("доброе утро"))
        precondition(GagarkaLeoMediaCommand.request(in: "Лео переведи текст. Лео, позвони Ивану")?.action == .call("Ивану"))
        precondition(GagarkaLeoMediaCommand.request(in: "позвони Ивану") == nil)
        precondition(GagarkaLeoMediaCommand.telephoneNumber("номер плюс семь 900 123 45 67") == "+79001234567")
        precondition(GagarkaLeoMediaCommand.telephoneNumber("Иван 123456789") == nil)
        precondition(GagarkaLeoMediaCommand.request(in: "Лео, переведи текст. Лео, фото") == nil)
        let first = "Ле видео"
        let stop = first + " стоп"
        let stopPosition = GagarkaLeoMediaCommand.freshStopWordCount(in: stop, after: 2, pendingRequestStart: nil)
        precondition(stopPosition == 3)
        precondition(GagarkaLeoMediaCommand.freshStopWordCount(in: "Лео, видео. Стоп!", after: 3,
                                                             pendingRequestStart: nil) == nil)
        precondition(GagarkaLeoMediaCommand.freshStopWordCount(in: "Ле переведи слово стоп", after: 0,
                                                             pendingRequestStart: 0) == nil)
        precondition(GagarkaLeoMediaCommand.freshStopWordCount(in: "Ле переведи слово. Стоп!", after: 0,
                                                             pendingRequestStart: 0) != nil)
        precondition(GagarkaLeoMediaCommand.freshStopWordCount(in: "Стоп", after: 0,
                                                             pendingRequestStart: nil) == 1)
        precondition(GagarkaLeoMediaCommand.freshStopWordCount(in: "СТОП!", after: 1,
                                                             pendingRequestStart: nil) == 1)
        precondition(GagarkaLeoMediaCommand.freshStopWordCount(in: "Ле стоп", after: 2,
                                                             pendingRequestStart: nil,
                                                             acceptingRevisionOfStart: true) == 2)
        precondition(GagarkaLeoMediaCommand.freshStopWordCount(in: "Стопка", after: 0,
                                                             pendingRequestStart: nil) == nil)
        precondition(GagarkaLeoMediaCommand.freshStopWordCount(in: "Стоп", after: 1,
                                                             pendingRequestStart: 0) == nil)
        let nextClip = stop + " ле видео"
        precondition(GagarkaLeoMediaCommand.freshStopWordCount(in: nextClip + " стоп", after: 5,
                                                             pendingRequestStart: nil) != nil)
        print("Passed \(cases.count) voice command cases.")
    }
}
