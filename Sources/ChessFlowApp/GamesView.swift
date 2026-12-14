import SwiftUI
import ChessDomain

struct GamesView: View {
    let library: GameLibrary
    let timeZone: TimeZone
    let activeProvider: Provider?
    let synchronize: (Provider) -> Void
    let cancel: () -> Void
    let openAnalysis: (LibraryGame) -> Void
    var analysisStatus: ((String) -> String)? = nil
    var delete: ((LibraryGame) -> Void)? = nil
    @State private var selectedDay: Date?

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    var body: some View {
        let ratings = library.providerRatings
        let days = library.gameDays(calendar: calendar)
        let day = selectedDay.flatMap { days.contains($0) ? $0 : nil } ?? days.first
        let games = day.map { library.games(on: $0, calendar: calendar) } ?? []
        List {
            Section("Подключения") {
                ForEach(Provider.allCases, id: \.self) { provider in
                    if let connection = library.connections[provider] {
                        connectionRow(connection)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(provider.gameServiceName).font(.headline)
                            Text("Укажите публичный ник в настройках.").foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Площадки публикуют партии с задержкой. Сохранённые партии, план и журнал доступны без сети.")
                    .foregroundStyle(.secondary)
            }
            if !library.connections.isEmpty {
                Section("Рейтинг рапида") {
                    ForEach(Provider.allCases.filter { library.connections[$0] != nil }, id: \.self) { provider in
                        HStack {
                            if let rating = ratings.first(where: { $0.provider == provider }) {
                                Text("\(provider.gameServiceName) · \(rating.value)")
                                Spacer()
                                Text(rating.recordedAt, format: .dateTime.day().month().year()).foregroundStyle(.secondary)
                            } else {
                                Text("\(provider.gameServiceName) · рейтинг пока не получен").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Section("Завершённые партии (\(games.count))") {
                if library.games.isEmpty {
                    Text("Загруженных партий пока нет.").foregroundStyle(.secondary)
                } else if let day {
                    Picker("Дата партий", selection: Binding(get: { day }, set: { selectedDay = $0 })) {
                        ForEach(days, id: \.self) { date in
                            Text(date, format: Date.FormatStyle(date: .long, time: .omitted, timeZone: timeZone))
                                .tag(date)
                        }
                    }
                    .pickerStyle(.menu)
                    ForEach(games) { game in
                        gameRow(game)
                    }
                }
            }
        }
        .onChange(of: timeZone) { selectedDay = nil }
        .navigationTitle("Партии")
    }

    private func connectionRow(_ connection: GameConnection) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("\(connection.provider.gameServiceName) · \(connection.username)").font(.headline)
                Spacer()
                if activeProvider == connection.provider {
                    ProgressView().controlSize(.small).accessibilityLabel("Загрузка партий")
                    Button("Отменить", action: cancel).buttonStyle(.borderless)
                } else {
                    Button(connection.pendingFullArchive != nil ? "Продолжить загрузку" :
                           connection.fullArchiveCursor == nil ? "Загрузить всю историю" : "Обновить архив") {
                        synchronize(connection.provider)
                    }
                        .buttonStyle(.borderless)
                        .disabled(activeProvider != nil)
                }
            }
            Text(activeProvider == connection.provider ? GameSyncStatus.loading.title : connection.status.title)
            if let lastUpdated = connection.lastSuccessfulSync {
                Text("Последнее успешное обновление \(lastUpdated.formatted(.dateTime.day().month().year().hour().minute()))")
                    .foregroundStyle(.secondary)
            }
            if let retryAfter = connection.retryAfter, retryAfter > .now {
                Text("Следующий запрос после \(retryAfter.formatted(.dateTime.hour().minute().second()))")
                    .foregroundStyle(.secondary)
            }
            ForEach(GameSkipReason.allCases, id: \.self) { reason in
                if let count = connection.skipped[reason], count > 0 {
                    Text("\(reason.title) · \(count)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func gameRow(_ game: LibraryGame) -> some View {
        let outcome = game.playerOutcome
        let title: String = switch outcome {
        case .win: "Победа"
        case .loss: "Поражение"
        case .draw: "Ничья"
        }
        let color: Color = switch outcome {
        case .win: .green
        case .loss: .red
        case .draw: .secondary
        }
        return Button { openAnalysis(game) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(game.provider.gameServiceName) · \(game.username) · \(game.side == .white ? "Белые" : "Чёрные")")
                    .font(.headline)
                HStack(spacing: 4) {
                    Text(game.endedAt, format: Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: timeZone))
                    Text("·")
                    Text("\(title) (\(game.result.rawValue))")
                        .fontWeight(.semibold)
                        .foregroundStyle(color)
                    Text("·")
                    Text(clockLabel(game)).fontWeight(game.isTenPlusZero ? .semibold : .regular)
                    Text("· " + categoryLabel(game))
                }
                .foregroundStyle(.secondary)
                if game.isAnalysisEligible, let status = analysisStatus?(game.key), !status.isEmpty {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if outcome != .draw {
                    RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.12))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Открыть окно разбора")
        .contextMenu {
            if let delete {
                Button("Удалить партию…", role: .destructive) { delete(game) }
                    .disabled(activeProvider == game.provider)
            }
        }
    }

    private func clockLabel(_ game: LibraryGame) -> String {
        if game.baseSeconds == 0 {
            let fields = game.timeControl.split(separator: "/")
            if fields.count == 2, fields[0] == "1", let seconds = Int(fields[1]),
               seconds > 0, seconds.isMultiple(of: 86_400) {
                return "\(seconds / 86_400) дн. на ход"
            }
            return game.timeControl.isEmpty ? "без часов" : game.timeControl
        }
        if game.baseSeconds.isMultiple(of: 60) {
            return "\(game.baseSeconds / 60)+\(game.incrementSeconds)"
        }
        return "\(game.baseSeconds) с + \(game.incrementSeconds) с"
    }

    private func categoryLabel(_ game: LibraryGame) -> String {
        let speed = game.speed ?? "rapid"
        let speeds = ["rapid": "Рапид", "blitz": "Блиц", "bullet": "Пуля", "ultraBullet": "Ультрапуля",
                      "classical": "Классика", "daily": "Заочные", "correspondence": "Заочные"]
        let variants = ["chess960": "Шахматы Фишера", "kingofthehill": "Царь горы", "threecheck": "Три шаха",
                        "antichess": "Антишахматы", "atomic": "Атомные шахматы", "horde": "Орда",
                        "racingkings": "Гонки королей", "crazyhouse": "Крейзихаус", "bughouse": "Багхаус"]
        let clock = speeds[speed] ?? speed
        guard game.variant != "standard" else { return clock }
        return clock + " · " + (variants[game.variant.lowercased()] ?? game.variant)
    }
}
