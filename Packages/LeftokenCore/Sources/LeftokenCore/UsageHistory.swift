import CryptoKit
import Foundation

/// Keep provider identifiers out of snapshots and use a different salt for each stored series.
struct HistoryAccount: Equatable, Sendable {
    private let digest: Data

    init?(_ identifier: String?) {
        guard let id = identifier?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        digest = Data(SHA256.hash(data: Data(id.utf8)))
    }

    func fingerprint(salt: UUID) -> Data {
        Data(SHA256.hash(data: Data(salt.uuidString.utf8) + digest))
    }
}

/// Percentage points per hour (short) or per day (weekly).
public struct UsageRate: Equatable, Sendable {
    public let value: Double
    public let interval: TimeInterval

    public init(value: Double, interval: TimeInterval) {
        self.value = value
        self.interval = interval
    }

    public enum Status: Sendable { case idle, withinBudget, warning, critical }

    public func status(budget: Double) -> Status {
        if value == 0 { return .idle }
        if value <= budget { return .withinBudget }
        return value <= budget * 1.25 ? .warning : .critical
    }

    public func projection(for window: UsageWindow, fetchedAt: Date) -> UsageWindow.Projection? {
        guard interval >= window.kind.minimum, value > 0, window.remainingPercent > 0,
              let reset = window.resetsAt, reset > fetchedAt else {
            return nil
        }
        let end = fetchedAt + window.remainingPercent / value * window.kind.rateUnit
        return end >= reset ? .lastsUntilReset : .runsOut(at: end)
    }
}

extension WindowKind {
    var rateUnit: TimeInterval { self == .weekly ? 86400 : 3600 }
    fileprivate var lookback: TimeInterval { self == .weekly ? 86400 : 300 }
    fileprivate var minimum: TimeInterval { self == .weekly ? 10800 : 180 }
}

extension UsageWindow {
    /// Use the sample time so a redraw cannot change the measured average.
    public func averageRate(fetchedAt: Date) -> UsageRate? {
        guard let resetsAt, resetsAt > fetchedAt, remainingPercent > 0 else { return nil }
        let elapsed = fetchedAt.timeIntervalSince(resetsAt - kind.duration)
        guard elapsed > 0 else { return nil }
        return UsageRate(value: (100 - remainingPercent) * kind.rateUnit / elapsed, interval: elapsed)
    }

    public func budget(now: Date) -> Double? {
        guard let resetsAt, resetsAt > now else { return nil }
        return remainingPercent * kind.rateUnit / resetsAt.timeIntervalSince(now)
    }
}

/// Coordinates in the unit square, with time increasing to the right.
public struct UsageTrend: Sendable {
    public struct Point: Sendable {
        public let x: Double
        public let y: Double
    }
    public let points: [Point]
    public let start: Date
    public let initialRemaining: Double
}

/// Only successful measurements enter this cache. Keep one series per limit so
/// a five-hour reset never discards the weekly baseline.
struct UsageHistory: Codable {
    private struct Sample: Codable {
        let date: Date
        let remaining: Double
    }

    private struct Series: Codable {
        private static let shortGap: TimeInterval = 600
        var reset: Date?
        var samples: [Sample] = []

        mutating func prune(_ kind: WindowKind, at date: Date) {
            let start = reset.map { $0 - kind.duration } ?? .distantPast
            // Keep candidates just outside five minutes for sparse or delayed polls.
            let cutoff = max(start, date - (kind.isShort ? Self.shortGap : kind.lookback))
            samples.removeAll { $0.date < cutoff || $0.date > date }
        }

        mutating func record(_ window: UsageWindow, at date: Date) -> UsageRate? {
            let kind = window.kind
            if let last = samples.last {
                let gap = date.timeIntervalSince(last.date)
                // Allow minor jitter in provider reset timestamps.
                let earlyReset = ResetReminder.isEarlyReset(
                    previousRemaining: last.remaining, previousReset: reset,
                    currentRemaining: window.remainingPercent, fetchedAt: date
                )
                if earlyReset || gap < 0 || (kind.isShort && gap >= Self.shortGap)
                    || reset.map({ $0 <= date || abs($0.timeIntervalSince(window.resetsAt ?? date)) > 60 }) == true {
                    samples.removeAll()
                }
            }
            reset = window.resetsAt
            // Untouched buckets can have no reset time. Once known, exclude idle time before the window.
            prune(kind, at: date)
            // Repeated clicks may update the result, but cannot crowd out the baseline.
            if let last = samples.last, date.timeIntervalSince(last.date) < 60, samples.count > 1,
               date.timeIntervalSince(samples[samples.count - 2].date) < 120 {
                samples.removeLast()
            }
            samples.append(Sample(date: date, remaining: window.remainingPercent))
            let first: Sample?
            if kind.isShort {
                let target = date - kind.lookback
                // Prefer the shorter interval on ties. Never bridge a ten-minute gap.
                first = samples.reversed().filter {
                    let age = date.timeIntervalSince($0.date)
                    return age >= kind.minimum && age < Self.shortGap
                }.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }
            } else {
                first = samples.first
            }
            guard let first else { return nil }
            let elapsed = date.timeIntervalSince(first.date)
            guard elapsed >= kind.minimum else { return nil }
            // Keep the corrected measurement, but never report negative spending.
            let spent = max(0, first.remaining - window.remainingPercent)
            return UsageRate(value: spent * kind.rateUnit / elapsed,
                             interval: elapsed)
        }
    }

    private var salt = UUID()
    private var owner: Data?
    var isEmpty: Bool { series.isEmpty }
    var canPersist: Bool { owner != nil && !isEmpty }

    @discardableResult
    mutating func prune(at date: Date) -> Bool {
        var changed = false
        for kind in Array(series.keys) {
            let count = series[kind]?.samples.count
            series[kind]?.prune(kind, at: date)
            if let entry = series[kind], entry.samples.isEmpty || (entry.reset ?? .distantFuture) <= date {
                series[kind] = nil
            }
            if count != series[kind]?.samples.count { changed = true }
        }
        return changed
    }

    private var plan: String?
    private var pool: AntigravityPool?
    private var series: [WindowKind: Series] = [:]

    init() {}

    func trend(for kind: WindowKind, snapshot: UsageSnapshot) -> UsageTrend? {
        // A fetch without account information may have left a verified cache untouched.
        guard owner == snapshot.historyAccount?.fingerprint(salt: salt),
              let samples = series[kind]?.samples, let first = samples.first, let last = samples.last,
              last.date == snapshot.fetchedAt, last.remaining == snapshot.window(kind)?.remainingPercent,
              last.date > first.date else { return nil }
        let duration = last.date.timeIntervalSince(first.date)
        let values = samples.map(\.remaining)
        let low = values.min() ?? first.remaining
        let high = values.max() ?? first.remaining
        // Keep flat lines centered and avoid magnifying tiny rounding corrections.
        let span = max(1, high - low)
        let middle = (high + low) / 2
        let points = samples.map {
            UsageTrend.Point(x: $0.date.timeIntervalSince(first.date) / duration,
                             y: 0.5 + (middle - $0.remaining) / span)
        }
        return UsageTrend(points: points, start: first.date, initialRemaining: first.remaining)
    }

    mutating func record(_ snapshot: UsageSnapshot, pool: AntigravityPool?) -> [WindowKind: UsageRate] {
        // A quota response can outlive the optional account lookup. Leave verified
        // samples untouched until a subsequent response establishes ownership.
        if owner != nil, snapshot.historyAccount == nil {
            prune(at: snapshot.fetchedAt)
            if canPersist { return [:] }
        }
        let fingerprint = snapshot.historyAccount?.fingerprint(salt: salt)
        if owner != fingerprint || self.pool != pool
            || (plan != nil && snapshot.planName != nil && plan != snapshot.planName) {
            self = UsageHistory()
            owner = snapshot.historyAccount?.fingerprint(salt: salt)
        }
        self.pool = pool
        plan = snapshot.planName ?? plan
        var rates: [WindowKind: UsageRate] = [:]
        // A partial response must not erase a temporarily missing window.
        if series.keys.contains(where: { snapshot.window($0) == nil }) {
            prune(at: snapshot.fetchedAt)
        }
        for window in snapshot.windows {
            if window.hasReset(now: snapshot.fetchedAt) {
                series[window.kind] = nil
                continue
            }
            rates[window.kind] = series[window.kind, default: Series()].record(window, at: snapshot.fetchedAt)
        }
        return rates
    }
}
