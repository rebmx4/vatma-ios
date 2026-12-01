import Foundation

@main
struct LeoUploadScheduleTest {
    static func main() {
        let formatter = ISO8601DateFormatter()
        func date(_ value: String) -> Date { formatter.date(from: value)! }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        let schedule = GagarkaLeoUploadSchedule(minuteOfDay: 21 * 60 + 30)
        let morning = date("2026-12-01T09:00:00Z")
        let slot = date("2026-12-01T18:30:00Z")
        let late = date("2026-12-01T19:00:00Z")
        let tomorrow = date("2026-12-02T18:30:00Z")
        precondition(schedule.nextAttempt(after: morning, since: morning, lastAttempt: nil, calendar: calendar) == slot)
        precondition(schedule.nextAttempt(after: late, since: morning, lastAttempt: nil, calendar: calendar) == slot)
        precondition(schedule.nextAttempt(after: late, since: morning, lastAttempt: late, calendar: calendar) == tomorrow)
        precondition(schedule.nextAttempt(after: late, since: late, lastAttempt: nil, calendar: calendar) == tomorrow)
        let nextMorning = date("2026-12-02T08:00:00Z")
        precondition(schedule.nextAttempt(after: nextMorning, since: morning, lastAttempt: nil, calendar: calendar) == slot)
        precondition(schedule.nextAttempt(after: nextMorning, since: morning, lastAttempt: nextMorning,
                                          calendar: calendar) == date("2026-12-03T18:30:00Z"))
        print("Leo daily upload schedule checks passed")
    }
}
