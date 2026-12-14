import Foundation

struct TrainingTimer {
    static let allowedMinutes = 1...180

    private var remaining: Duration
    private var started: ContinuousClock.Instant?

    var deadline: ContinuousClock.Instant? { started.map { $0 + remaining } }

    init?(minutes: Int) {
        guard Self.allowedMinutes.contains(minutes) else { return nil }
        remaining = .seconds(minutes * 60)
    }

    private func timeLeft(at now: ContinuousClock.Instant) -> Duration {
        guard let started else { return remaining }
        return max(.zero, remaining - max(.zero, started.duration(to: now)))
    }

    func seconds(at now: ContinuousClock.Instant) -> Int {
        let time = timeLeft(at: now).components
        return Int(time.seconds) + (time.attoseconds > 0 ? 1 : 0)
    }

    func isRunning(at now: ContinuousClock.Instant) -> Bool {
        started != nil && timeLeft(at: now) > .zero
    }

    mutating func resume(at now: ContinuousClock.Instant) {
        guard started == nil, remaining > .zero else { return }
        started = now
    }

    mutating func pause(at now: ContinuousClock.Instant) {
        remaining = timeLeft(at: now)
        started = nil
    }
}
