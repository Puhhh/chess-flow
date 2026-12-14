public struct TodaySections: Codable, Equatable, Sendable {
    public var tactics = true
    public var game = true
    public var review = true
    public var lesson = true

    public init() {}

    public func includes(_ activity: Activity) -> Bool {
        switch activity {
        case .tactics: tactics
        case .game: game
        case .review: review
        case .lesson: lesson
        default: false
        }
    }

    public var isEmpty: Bool { !tactics && !game && !review && !lesson }
}
