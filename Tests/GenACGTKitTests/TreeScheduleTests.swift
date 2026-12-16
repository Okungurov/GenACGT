import Foundation
import Testing
@testable import GenACGTKit

@Suite struct TreeScheduleTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }
    private func date(_ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }
    private func due(_ check: Date?, _ new: Date?, _ now: Date) -> Bool {
        TreeSchedule.isDue(lastCheck: check, lastNew: new, now: now, calendar: calendar)
    }

    @Test("Never asked: asked now")
    func firstTime() { #expect(due(nil, nil, date(12, 13))) }

    @Test("This month's tree is here: nothing asked until the 1st")
    func waitsForNextMonth() {
        #expect(!due(date(12, 1, 9), date(12, 1, 9), date(12, 20)))
        #expect(!due(date(12, 1, 9), date(12, 1, 9), date(12, 31, 23)))
    }

    @Test("A new month: asked at once, even an hour after the last asking")
    func newMonthAsksAtOnce() {
        let jan1 = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0, minute: 30))!
        #expect(due(date(12, 31, 23), date(12, 1, 9), jan1))
    }

    @Test("This month's tree not come yet: asked once a day")
    func dailyUntilItComes() {
        #expect(!due(date(12, 2, 9), date(11, 1, 9), date(12, 2, 20)))
        #expect(due(date(12, 2, 9), date(11, 1, 9), date(12, 3, 10)))
        #expect(due(date(12, 2, 9), nil, date(12, 3, 10)))
    }

    @Test("A clock set back is no reason to wait")
    func clockBack() { #expect(due(date(12, 20), nil, date(12, 10))) }
}
