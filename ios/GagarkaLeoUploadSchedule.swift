import Foundation

struct GagarkaLeoUploadSchedule {
    let minuteOfDay: Int

    func nextAttempt(after now: Date, since enabledAt: Date, lastAttempt: Date?,
                     calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let hour = minuteOfDay / 60
        let minute = minuteOfDay % 60
        let slots = [yesterday, today, tomorrow].compactMap {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: $0,
                          matchingPolicy: .nextTime, repeatedTimePolicy: .first)
        }.filter { slot in
            guard slot >= enabledAt else { return false }
            guard let lastAttempt else { return true }
            return slot > lastAttempt && !calendar.isDate(slot, inSameDayAs: lastAttempt)
        }
        return slots.last(where: { $0 <= now }) ?? slots.first ?? tomorrow
    }
}
