import Foundation

/// When GenACGT asks GitHub whether YFull has a newer tree (13 December 2026, the person's word: YFull publishes the
/// YTree once a month, the MTree on the first day of each month). One rule for both: once this calendar month's new
/// tree has come, nothing is asked until the next month begins; until it comes, GitHub is asked once a day at most
/// (the day YTree comes is not fixed, and the MTree of the 1st may be a few hours late in this Mac's time zone).
public enum TreeSchedule {
    /// Between two askings while this month's tree has not come yet.
    public static let retryInterval: TimeInterval = 24 * 3600

    /// - Parameters:
    ///   - lastCheck: when GitHub was last asked.
    ///   - lastNew: when a new version last arrived (downloaded and ready).
    public static func isDue(lastCheck: Date?, lastNew: Date?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let lastCheck, lastCheck <= now else { return true }
        let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? now
        // This month's tree is here: the next one comes next month. A check from last month always counts as old.
        if let lastNew, lastNew >= monthStart, lastNew <= now { return false }
        if lastCheck < monthStart { return true }
        return now.timeIntervalSince(lastCheck) >= retryInterval
    }
}
