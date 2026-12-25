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
        guard interval >= window.kind.forecastMinimum, value > 0, window.remainingPercent > 0,
              let reset = window.resetsAt, reset > fetchedAt else {
            return nil
        }
        let end = fetchedAt + window.remainingPercent / value * window.kind.rateUnit
        return end >= reset ? .lastsUntilReset : .runsOut(at: end)
    }
}

extension WindowKind {
    var rateUnit: TimeInterval { self == .weekly ? 86400 : 3600 }
    fileprivate var recentMinimum: TimeInterval { self == .weekly ? 3600 : 3 * 60 }
    fileprivate var recentTarget: TimeInterval { self == .weekly ? 2 * 3600 : 5 * 60 }
    fileprivate var forecastMinimum: TimeInterval { self == .weekly ? 3 * 3600 : 15 * 60 }
    fileprivate var forecastTarget: TimeInterval { self == .weekly ? 24 * 3600 : 30 * 60 }
    fileprivate var retention: TimeInterval { self == .weekly ? forecastTarget : 35 * 60 }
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

struct UsageRates: Sendable {
    var recent: [WindowKind: UsageRate] = [:]
    var forecast: [WindowKind: UsageRate] = [:]
    var isEmpty: Bool { recent.isEmpty && forecast.isEmpty }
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
            let cutoff = max(start, date - kind.retention)
            samples.removeAll { $0.date < cutoff || $0.date > date }
        }

        mutating func record(_ window: UsageWindow, at date: Date, rates: inout UsageRates) {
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
            // Both readings end at this fetch. A long absence may still inform the
            // weekly forecast, but it must not masquerade as recent activity.
            rates.recent[kind] = rate(kind, minimum: kind.recentMinimum, target: kind.recentTarget,
                                      limit: kind.isShort ? Self.shortGap : kind.recentTarget + 5 * 60)
            rates.forecast[kind] = rate(kind, minimum: kind.forecastMinimum, target: kind.forecastTarget)
        }

        private func rate(_ kind: WindowKind, minimum: TimeInterval, target: TimeInterval,
                          limit: TimeInterval = .infinity) -> UsageRate? {
            guard let last = samples.last else { return nil }
            var closest: Sample?
            var distance = TimeInterval.infinity
            // Newest first so an equal distance favors the shorter interval.
            for sample in samples.reversed() {
                let age = last.date.timeIntervalSince(sample.date)
                if age >= limit { break }
                guard age >= minimum else { continue }
                let delta = abs(age - target)
                if delta >= distance { break }
                closest = sample
                distance = delta
            }
            guard let closest else { return nil }
            let elapsed = last.date.timeIntervalSince(closest.date)
            let spent = max(0, closest.remaining - last.remaining)
            return UsageRate(value: spent * kind.rateUnit / elapsed, interval: elapsed)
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

    mutating func record(_ snapshot: UsageSnapshot, pool: AntigravityPool?) -> UsageRates {
        // A quota response can outlive the optional account lookup. Leave verified
        // samples untouched until a subsequent response establishes ownership.
        if owner != nil, snapshot.historyAccount == nil {
            prune(at: snapshot.fetchedAt)
            if canPersist { return UsageRates() }
        }
        let fingerprint = snapshot.historyAccount?.fingerprint(salt: salt)
        if owner != fingerprint || self.pool != pool
            || (plan != nil && snapshot.planName != nil && plan != snapshot.planName) {
            self = UsageHistory()
            owner = snapshot.historyAccount?.fingerprint(salt: salt)
        }
        self.pool = pool
        plan = snapshot.planName ?? plan
        var rates = UsageRates()
        // A partial response must not erase a temporarily missing window.
        if series.keys.contains(where: { snapshot.window($0) == nil }) {
            prune(at: snapshot.fetchedAt)
        }
        for window in snapshot.windows {
            if window.hasReset(now: snapshot.fetchedAt) {
                series[window.kind] = nil
                continue
            }
            series[window.kind, default: Series()].record(window, at: snapshot.fetchedAt, rates: &rates)
        }
        return rates
    }
}
