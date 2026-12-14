import Foundation

public enum TrainingTopic: String, Codable, CaseIterable, Sendable {
    public static func displayTitle(for storedValue: String) -> String {
        Self(rawValue: storedValue)?.title ?? Activity(rawValue: storedValue)?.title ?? storedValue
    }

    case calculation, pawnEndgame, openingWhite, openingBlack, gamePlans, fork, hangingPiece, ratedPuzzles
    public static let baseRotation: [Self] = [.openingWhite, .openingBlack]
    public static let puzzleSubtopics: [Self] = [.ratedPuzzles, .pawnEndgame, .fork, .hangingPiece]

    public static func knownPuzzleTopic(for storedValue: String) -> Self? {
        let value = normalized(storedValue)
        if value == "расчет вариантов" { return .calculation }
        return ([.calculation] + puzzleSubtopics).first {
            normalized($0.rawValue) == value || normalized($0.title) == value
        }
    }

    fileprivate static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    public static func puzzleSubtopic(for storedValue: String) -> String? {
        let value = storedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let topic = knownPuzzleTopic(for: value) { return topic == .calculation ? nil : topic.rawValue }
        switch normalized(value) {
        case "", "tactics", "тактика", "задачи", "расчет вариантов", "lichess", "задачи lichess",
             "без подтемы", "без подтемы программы":
            return nil
        default: return value
        }
    }
    public var title: String {
        switch self {
        case .calculation: "Задачи"
        case .pawnEndgame: "Пешечный эндшпиль"
        case .openingWhite: "Дебют за белых"
        case .openingBlack: "Дебют за чёрных"
        case .gamePlans: "Планы в завершённых партиях"
        case .fork: "Вилка"
        case .hangingPiece: "Незащищённая фигура"
        case .ratedPuzzles: "На рейтинг"
        }
    }
}

public enum TheorySubtopic: String, CaseIterable, Sendable {
    case lecture, opening, classicGames

    static func openingSide(for storedValue: String) -> TrainingTopic? {
        switch TrainingTopic.normalized(storedValue) {
        case "openingwhite", "дебют за белых", "тренировка дебюта за белых": .openingWhite
        case "openingblack", "дебют за черных", "тренировка дебюта за черных": .openingBlack
        default: nil
        }
    }

    public static func matching(_ storedValue: String) -> Self? {
        if openingSide(for: storedValue) != nil { return .opening }
        switch TrainingTopic.normalized(storedValue) {
        case "", "lecture", "лекция", "лекции": return .lecture
        case "opening", "дебют": return .opening
        case "classicgames", "партии классиков": return .classicGames
        default: return nil
        }
    }

    public var title: String {
        switch self {
        case .lecture: "Лекция"
        case .opening: "Дебют"
        case .classicGames: "Партии классиков"
        }
    }
}
public enum ResourceGoal: String, Codable, Sendable {
    case tactics, game, review, repetition, calculation, pawnEndgame, openingWhite, openingBlack, gamePlans, fork, hangingPiece
}
public enum ResourceAccess: String, Codable, Sendable { case free, freeAccount, premium }
public struct TrainingResource: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var goal: ResourceGoal
    public var url: URL
    public var access: ResourceAccess
    public var instruction: String
    public var criterion: String
    public var checkedOn: String
    public var enabled: Bool = true
}
public struct ResourceAvailability: Codable, Equatable, Sendable {
    public var disabledIDs: Set<String> = []
    public var confirmedPremiumIDs: Set<String> = []
    public var replacementReasons: [String: String] = [:]
    public init() {}
}
public enum URLPolicy {
    public static func browser(_ url: URL) -> Bool {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return c.scheme?.lowercased() == "https" && c.user == nil && c.password == nil &&
            (c.port == nil || c.port == 443) && ["lichess.org", "chess.com", "www.chess.com"].contains(c.host?.lowercased() ?? "")
    }
}
public enum ResourceCatalog {
    public static let version = 1
    // Page purpose and navigation inspected against the live public pages on this date.
    public static let resources: [TrainingResource] = {
        func resource(_ id: String, _ goal: ResourceGoal, _ url: String, _ instruction: String,
                      _ criterion: String, _ access: ResourceAccess = .free) -> TrainingResource {
            TrainingResource(id: id, goal: goal, url: URL(string: url)!, access: access,
                instruction: instruction, criterion: criterion, checkedOn: "2026-11-24")
        }
        let mixed = "Решайте задачи без таймера. До хода рассчитайте ответ соперника; запишите верные решения и число попыток."
        let count = "Закончился временной блок; записаны результаты и одна позиция для повторения."
        let opening = "Прочитайте бесплатный текст статьи об основных принципах. На примере своей завершённой партии проверьте центр, развитие и безопасность короля; видео и платные задания не обязательны."
        return [
            resource("tactics-mix", .tactics, "https://lichess.org/training", mixed, count),
            resource("tactics-themes", .tactics, "https://lichess.org/training/themes", "Выберите Healthy mix («Смешанные задачи»). " + mixed, count),
            resource("game-chesscom", .game, "https://www.chess.com/play/online", "Откройте Chess.com и выберите обычные шахматы с контролем 10+0. Не начинайте новую партию, если до конца блока мало времени.", "Записаны результаты завершённых партий и фактическое время.", .freeAccount),
            resource("game-lichess", .game, "https://lichess.org/", "На Lichess нажмите «Создать игру» и выберите обычные шахматы с контролем 10+0. Для рейтинговой игры войдите в аккаунт.", "Записаны результаты завершённых партий и фактическое время.", .freeAccount),
            resource("review-board", .review, "https://lichess.org/analysis", "Откройте только завершённую партию из игрового блока или её PGN. Сначала самостоятельно найдите критический момент и альтернативу, затем проверьте вариант. Если партий ещё нет, завершите игровой блок перед разбором.", "Записан один момент, свой вариант и вывод для следующей игры."),
            resource("repeat-practice", .repetition, "https://lichess.org/practice", "В разделе Practice выберите уже пройденное упражнение и повторите без подсказок. Если истории пока нет: Pawn Endgames → Key Squares, затем повтор той же позиции после короткой паузы.", "Повторена хотя бы одна позиция с объяснением решения."),
            resource("calculation-mix", .calculation, "https://lichess.org/training", mixed, count),
            resource("pawn-keys", .pawnEndgame, "https://lichess.org/practice/pawn-endgames/practicestnamkeysquares/xebrDvFe", "Изучите Key Squares («Ключевые поля»). До хода назовите целевое поле короля, затем проверьте решение.", "Пройдены позиции блока, записано правило ключевых полей."),
            resource("pawn-practice", .pawnEndgame, "https://lichess.org/practice", "Откройте Pawn Endgames → Key Squares либо Opposition. Разберите решение до выполнения хода.", "Пройдены позиции блока, записано правило ключевых полей или оппозиции."),
            resource("opening-white", .openingWhite, "https://www.chess.com/article/view/learn-chess-opening-principles", "Разберите первые ходы за белых. " + opening, "Записан один проверяемый принцип и пример за белых."),
            resource("opening-black", .openingBlack, "https://www.chess.com/article/view/learn-chess-opening-principles", "Разберите первые ходы за чёрных. " + opening, "Записан один проверяемый принцип и пример за чёрных."),
            resource("plans-board", .gamePlans, "https://lichess.org/analysis", "Выберите завершённую партию после игрового блока. В одном критическом моменте назовите угрозу соперника и составьте план на два хода; затем проверьте его на доске анализа.", "Записаны угроза, свой план и проверенный вариант."),
            resource("fork-puzzles", .fork, "https://lichess.org/training/fork", "Решайте задачи «Вилка»: перед ходом назовите две цели и проверьте ответ соперника.", count),
            resource("hanging-puzzles", .hangingPiece, "https://lichess.org/training/hangingPiece", "Решайте задачи на незащищённую фигуру; проверьте, нельзя ли её защитить или получить компенсацию.", count),
            resource("review-chesscom", .review, "https://www.chess.com/analysis", "Откройте доску анализа и вручную разберите только завершённую партию: найдите критический момент и проверьте альтернативу. Платный Game Review не обязателен.", "Записан критический момент и свой вариант."),
            resource("repeat-analysis", .repetition, "https://lichess.org/analysis", "Повторите на доске анализа одну позицию из завершённой партии сегодняшнего игрового блока. Сначала восстановите свой вариант без подсказки, затем сравните с заметкой разбора.", "Повторена позиция и объяснено решение."),
            resource("calculation-themes", .calculation, "https://lichess.org/training/themes", "Выберите Healthy mix. " + mixed, count),
            resource("opening-white-alt", .openingWhite, "https://www.chess.com/article/view/the-principles-of-the-opening", "Прочитайте бесплатный текст о принципах дебюта; найдите пример развития и безопасности короля за белых в завершённой партии.", "Записан принцип и пример за белых."),
            resource("opening-black-alt", .openingBlack, "https://www.chess.com/article/view/the-principles-of-the-opening", "Прочитайте бесплатный текст о принципах дебюта; найдите пример развития и безопасности короля за чёрных в завершённой партии.", "Записан принцип и пример за чёрных."),
            resource("plans-chesscom", .gamePlans, "https://www.chess.com/analysis", "На обычной доске анализа разберите только завершённую партию: назовите угрозу соперника и план на два хода. Платный Game Review не требуется.", "Записаны угроза и проверенный вариант."),
            resource("fork-practice", .fork, "https://lichess.org/practice", "Выберите Fundamental tactics → The Fork. Назовите обе цели до хода и проверьте ответ соперника.", count),
            resource("hanging-themes", .hangingPiece, "https://lichess.org/training/themes", "Выберите Motifs → Hanging piece. Для каждой позиции проверьте защиту фигуры и возможную компенсацию.", count)
        ]
    }()
    public static func select(goal: ResourceGoal, availability: ResourceAvailability) throws -> TrainingResource {
        guard let resource = resources.first(where: {
            $0.goal == goal && $0.enabled && !availability.disabledIDs.contains($0.id) && URLPolicy.browser($0.url) &&
            ($0.access != .premium || availability.confirmedPremiumIDs.contains($0.id))
        }) else { throw DomainError.invalid("Для этой цели нет доступной ссылки. На экране «Сегодня» можно восстановить доступность ресурсов.") }
        return resource
    }
    public static func browserURL(id: String) throws -> URL {
        guard let resource = resources.first(where: { $0.id == id && $0.enabled }), URLPolicy.browser(resource.url) else {
            throw DomainError.invalid("Ссылка отсутствует в проверенном каталоге.")
        }
        return resource.url
    }
}
