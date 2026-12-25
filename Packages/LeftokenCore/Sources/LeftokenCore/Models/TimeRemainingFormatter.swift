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

    /// Shortest form, for the menu bar: "3d", "2h14", "45m", "<1m".
    public static func compact(until date: Date, now: Date = .now) -> String {
        let seconds = Int(date.timeIntervalSince(now))
        guard seconds >= 60 else { return "<1m" }
        let minutes = seconds / 60
        if minutes >= 24 * 60 { return "\(minutes / (24 * 60))d" }
        if minutes >= 60 {
            let mins = minutes % 60
            return "\(minutes / 60)h" + (mins < 10 ? "0" : "") + "\(mins)"
        }
        return "\(minutes)m"
    }
}

/// Clock time of a reset: "14:00" today, "Sat 09:00" on another day (12/24-hour per the locale).
public enum ResetTimeFormatter {
    public static func string(
        _ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour().minute()
        if !calendar.isDate(date, inSameDayAs: now) {
            style = style.weekday(.abbreviated)
        }
        return date.formatted(style)
    }
}

/// Elapsed measurement periods, rounded to a minute in labels and a second in help.
public enum MeasurementPeriodFormatter {
    public static func string(_ interval: TimeInterval, precise: Bool = false) -> String {
        let seconds = precise ? Int(interval.rounded()) : Int((interval / 60).rounded()) * 60
        let parts = [(seconds / 3600, "h"), (seconds / 60 % 60, "m"), (seconds % 60, "s")]
        return parts.filter { $0.0 > 0 }.map { String($0.0) + $0.1 }.joined(separator: " ")
    }
}
