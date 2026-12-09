import Foundation

/// Compact "time until reset" strings: "3d 4h", "2h 14m", "45m", "<1m".
public enum TimeRemainingFormatter {
    public static func string(until date: Date, now: Date = .now) -> String {
        let seconds = Int(date.timeIntervalSince(now))
        guard seconds >= 60 else { return "<1m" }
        let minutes = seconds / 60
        let days = minutes / (24 * 60)
        let hours = (minutes / 60) % 24
        let mins = minutes % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }
}
