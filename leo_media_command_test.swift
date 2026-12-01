@main
struct LeoMediaCommandTest {
    static func main() {
        let cases: [(String, Bool, GagarkaLeoMediaCommand?)] = [
            ("Ле, фото!", false, .photo),
            ("Лео, сделай фото", false, .photo),
            ("Лево, ото", false, .photo),
            ("Ле, снимай", false, .video),
            ("Ле, запиши видео", false, .video),
            ("Ле, видео. Стоп!", true, .stop),
            ("Стоп", true, .stop),
            ("Я сказал стоп", false, nil),
            ("сделай фото", false, nil),
            ("Ле, где видео", false, nil),
        ]
        for (text, canStop, expected) in cases {
            precondition(GagarkaLeoMediaCommand.latest(in: text, canStop: canStop) == expected, "Failed: \(text)")
        }
        print("Passed \(cases.count) voice command cases.")
    }
}
