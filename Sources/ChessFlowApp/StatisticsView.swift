import SwiftUI
import ChessDomain

struct StatisticsView: View {
    @Environment(AppModel.self) private var model
    @State private var period: Period = .today

    private enum Period: Hashable {
        case today
        case allTime
        case day(LocalDay)
    }

    private static let dayParser = Date.ISO8601FormatStyle(timeZone: .gmt)
        .year().month().day().dateSeparator(.dash)

    var body: some View {
        if let snapshot = model.snapshot, let today = try? snapshot.localDay(at: .now) {
            let selectedDay: LocalDay? = switch period {
            case .today: today
            case .allTime: nil
            case .day(let day): day
            }
            let stats = TrainingStatistics(snapshot: snapshot, day: selectedDay)
            List {
                Picker("Период", selection: $period) {
                    Text("Вся статистика").tag(Period.allTime)
                    dateLabel(today).tag(Period.today)
                    ForEach(stats.availableDays.filter { $0 != today }, id: \.self) { day in
                        dateLabel(day).tag(Period.day(day))
                    }
                }
                .pickerStyle(.menu)
                .menuOrder(.fixed)
                if !stats.archive.isEmpty { gamesSection(stats) }
                if !stats.puzzles.isEmpty || !stats.modes.isEmpty { puzzlesSection(stats) }
                if stats.reviews > 0 {
                    Section("Анализ партий") {
                        LabeledContent("Выполнено занятий", value: stats.reviews.formatted())
                    }
                }
                if !stats.theory.isEmpty {
                    Section("Теория") {
                        ForEach(snapshot.subtopics(for: .lesson, includingRetired: true).filter { stats.theory[$0] != nil }, id: \.self) { topic in
                            LabeledContent(TrainingSubtopics.title(topic, for: .lesson), value: (stats.theory[topic] ?? 0).formatted())
                        }
                    }
                }
                if stats.archive.isEmpty && stats.puzzles.isEmpty && stats.modes.isEmpty && stats.reviews == 0 && stats.theory.isEmpty {
                    Text("За выбранный период записей нет.").foregroundStyle(.secondary)
                }
            }
            .onChange(of: stats.availableDays) { _, days in
                if case .day(let day) = period, !days.contains(day) { period = .today }
            }
            .onChange(of: today) { _, day in
                if period == .day(day) { period = .today }
            }
            .navigationTitle("Статистика")
        }
    }

    private func gamesSection(_ stats: TrainingStatistics) -> some View {
        Section("Партии") {
            ForEach(Provider.allCases, id: \.self) { provider in
                if let games = stats.archive[provider] {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent(provider.gameServiceName, value: "\(games.total.formatted()) игр")
                            .font(.headline)
                        LabeledContent("Победы / ничьи / поражения",
                                       value: "\(games.wins.formatted()) / \(games.draws.formatted()) / \(games.losses.formatted())")
                        if let winRate = games.winRate {
                            LabeledContent("Доля побед") { StatisticsPercentage(rate: winRate) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func puzzlesSection(_ stats: TrainingStatistics) -> some View {
        let standardTopics = model.snapshot?.subtopics(for: .tactics, includingRetired: true) ?? TrainingTopic.puzzleSubtopics.map(\.rawValue)
        let recordedStandardTopics = standardTopics.filter { stats.puzzles[$0] != nil }
        let additionalTopics = stats.puzzles.keys.filter { !standardTopics.contains($0) }.sorted {
            TrainingTopic.displayTitle(for: $0).localizedStandardCompare(TrainingTopic.displayTitle(for: $1)) == .orderedAscending
        }
        return Section("Задачи") {
            ForEach(recordedStandardTopics + additionalTopics, id: \.self) { topic in
                if let totals = stats.puzzles[topic] {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(TrainingTopic.displayTitle(for: topic)).font(.headline)
                        if let accuracy = totals.accuracy {
                            LabeledContent("Верно / попыток") {
                                HStack(spacing: 5) {
                                    Text("\(totals.solved.formatted()) / \(totals.attempted.formatted())")
                                    StatisticsPercentage(rate: accuracy, inParentheses: true)
                                }
                            }
                        }
                        if TrainingSubtopics.isStudies(topic), totals.accuracy == nil {
                            if totals.recordedCount != nil || totals.recordedCompletions > 0 {
                                let solved = (totals.recordedCount ?? .zero) + Decimal(totals.recordedCompletions)
                                LabeledContent("Решено", value: solved.formatted())
                            }
                        } else if let count = totals.recordedCount {
                            LabeledContent("Сумма результатов без числа попыток", value: count.formatted())
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            ForEach(Activity.scoreModes, id: \.self) { mode in
                if let scores = stats.modes[mode] {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(mode.title).font(.headline)
                        if let best = scores.best, let average = scores.average {
                            LabeledContent("Лучший счёт", value: best.formatted())
                            LabeledContent("Средний счёт", value: average.formatted(.number.precision(.fractionLength(0...1))))
                        } else {
                            Text("Счёт пока не записан.").foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func dateLabel(_ day: LocalDay) -> Text {
        guard let date = try? Self.dayParser.parse(day.value) else { return Text(day.value) }
        return Text(date, format: Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
    }
}
