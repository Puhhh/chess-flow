import Foundation

public struct TrainingStatistics {
    public struct GameTotals {
        public fileprivate(set) var wins = 0
        public fileprivate(set) var draws = 0
        public fileprivate(set) var losses = 0
        public var total: Int { wins + draws + losses }
        public var winRate: Decimal? { total > 0 ? Decimal(wins) / Decimal(total) : nil }

        fileprivate mutating func record(_ game: LibraryGame) {
            switch game.playerOutcome {
            case .draw: draws += 1
            case .win: wins += 1
            case .loss: losses += 1
            }
        }
    }

    public struct PuzzleTotals {
        public fileprivate(set) var sessions = 0
        public fileprivate(set) var solved = Decimal.zero
        public fileprivate(set) var attempted = Decimal.zero
        public fileprivate(set) var recordedCount: Decimal?
        public fileprivate(set) var recordedCompletions = 0
        public var accuracy: Decimal? { attempted > 0 ? solved / attempted : nil }

        fileprivate mutating func record(_ result: TrainingResult) {
            sessions += 1
            switch result {
            case .correct(let solved, let attempted):
                self.solved += Decimal(solved)
                self.attempted += Decimal(attempted)
            case .count(let count):
                recordedCount = (recordedCount ?? .zero) + Decimal(count)
            case .completion:
                recordedCompletions += 1
            default: break
            }
        }
    }

    public struct ModeScores {
        public fileprivate(set) var sessions = 0
        public fileprivate(set) var recordedScores = 0
        public fileprivate(set) var best: Int?
        private var sum = Decimal.zero
        public var average: Decimal? { recordedScores > 0 ? sum / Decimal(recordedScores) : nil }

        fileprivate mutating func record(_ result: TrainingResult) {
            sessions += 1
            guard case .count(let score) = result else { return }
            recordedScores += 1
            best = max(best ?? score, score)
            sum += Decimal(score)
        }
    }

    public private(set) var puzzles: [String: PuzzleTotals] = [:]
    public private(set) var modes: [Activity: ModeScores] = [:]
    public private(set) var journalWins = Decimal.zero
    public private(set) var journalGames = Decimal.zero
    public private(set) var archive: [Provider: GameTotals] = [:]
    public private(set) var availableDays: [LocalDay] = []
    public private(set) var reviews = 0
    public private(set) var theory: [String: Int] = [:]

    public init(snapshot: TrainingSnapshot, day: LocalDay? = nil) {
        var days = Set<LocalDay>()
        let puzzleNames = Dictionary(uniqueKeysWithValues: snapshot.subtopics(for: .tactics, includingRetired: true).map { (TrainingSubtopics.key($0), $0) })
        let theoryNames = Dictionary(uniqueKeysWithValues: snapshot.subtopics(for: .lesson, includingRetired: true).map { (TrainingSubtopics.key($0), $0) })
        for session in snapshot.sessions where session.status == .completed {
            let matchesDay = day == nil || day == session.day
            if session.activity == .game, case .wins(let wins, let total) = session.result {
                if matchesDay {
                    journalWins += Decimal(wins)
                    journalGames += Decimal(total)
                }
            } else if Activity.scoreModes.contains(session.activity) {
                if matchesDay { modes[session.activity, default: ModeScores()].record(session.result) }
            } else if session.journalCategory == .tactics {
                let canonical = TrainingSubtopics.canonical(session.topic, for: .tactics)
                let topic = puzzleNames[TrainingSubtopics.key(canonical)] ?? canonical
                if matchesDay { puzzles[topic, default: PuzzleTotals()].record(session.result) }
            } else if session.journalCategory == .review {
                if matchesDay { reviews += 1 }
            } else if session.journalCategory == .lesson {
                let canonical = TrainingSubtopics.canonical(session.topic, for: .lesson)
                let topic = theoryNames[TrainingSubtopics.key(canonical)] ?? canonical
                if matchesDay { theory[topic, default: 0] += 1 }
            } else {
                continue
            }
            days.insert(session.day)
        }

        let timeZoneID = snapshot.profile?.timeZoneID ?? TimeZone.current.identifier
        var calendar = Calendar(identifier: .gregorian)
        if let timeZone = TimeZone(identifier: timeZoneID) { calendar.timeZone = timeZone }
        var gameDays: [Date: LocalDay] = [:]
        for game in snapshot.gameLibrary.games.values {
            let startOfDay = calendar.startOfDay(for: game.endedAt)
            let gameDay = gameDays[startOfDay] ?? (try? LocalDay(date: game.endedAt, timeZoneID: timeZoneID))
            if let gameDay {
                gameDays[startOfDay] = gameDay
                days.insert(gameDay)
            }
            if day == nil || day == gameDay {
                archive[game.provider, default: GameTotals()].record(game)
            }
        }
        availableDays = days.sorted(by: >)
    }
}
