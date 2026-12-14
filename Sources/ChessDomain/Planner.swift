import Foundation
import CryptoKit

public enum Planner {
    public static let ruleVersion = 4
    private static func stableID(_ value: String) -> UUID {
        let b = Array(SHA256.hash(data: Data(value.utf8)).prefix(16))
        return UUID(uuid: (b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
    }
    public static func makePlan(day: LocalDay, profile: PlayerProfile, sessions: [TrainingSession],
                                availability: ResourceAvailability, diagnosis: Diagnosis? = nil) throws -> DailyPlan {
        let diagnosis = diagnosis ?? Diagnostics.makeSnapshot(day: day, at: .distantPast, games: [:], analyses: [:], sessions: sessions)
        var plan = try baseline(day: day, profile: profile, sessions: sessions, availability: availability, diagnosis: diagnosis)
        adapt(&plan.tasks, budget: plan.budgetMinutes, diagnosis: diagnosis, availability: availability)
        try plan.validate()
        return plan
    }

    private static func baseline(day: LocalDay, profile: PlayerProfile, sessions: [TrainingSession],
                                 availability: ResourceAvailability, diagnosis: Diagnosis) throws -> DailyPlan {
        try profile.validate(); try day.validate()
        let lesson = try lessonResource(day: day, sessions: sessions, availability: availability)
        return try build(day: day, profile: profile, lesson: lesson, availability: availability, diagnosis: diagnosis)
    }

    fileprivate static func lessonResource(day: LocalDay, sessions: [TrainingSession],
                                           availability: ResourceAvailability) throws -> (TrainingTopic, TrainingResource) {
        let practiced = Diagnostics.latestPractice(day: day, sessions: sessions).reduce(into: [String: LocalDay]()) { result, entry in
            let key = TheorySubtopic.openingSide(for: entry.key)?.rawValue ?? entry.key
            result[key] = max(result[key] ?? entry.value, entry.value)
        }
        let topics = TrainingTopic.baseRotation.sorted { lhs, rhs in
            let left = practiced[lhs.rawValue]
            let right = practiced[rhs.rawValue]
            if left == right { return lhs.rawValue < rhs.rawValue }
            guard let left else { return true }
            guard let right else { return false }
            return left < right
        }
        for topic in topics {
            if let goal = ResourceGoal(rawValue: topic.rawValue),
               let resource = try? ResourceCatalog.select(goal: goal, availability: availability) {
                return (topic, resource)
            }
        }
        throw DomainError.invalid("Нет доступного ресурса для теории. Восстановите доступность ресурсов на экране «Сегодня».")
    }
    private static func build(day: LocalDay, profile: PlayerProfile, lesson: (TrainingTopic, TrainingResource),
                              availability: ResourceAvailability, diagnosis: Diagnosis) throws -> DailyPlan {
        let budget = profile.budgetMinutes
        let activity: [Activity] = [.tactics, .game, .review, .lesson]
        let goals: [ResourceGoal] = [.tactics, .game, .review, lesson.1.goal]
        var minutes = [25, 40, 30, 25]
        let distribution = [1,2,3,0,1,1,2,3,0,1,3,3]
        var extra = max(0, budget - 120)
        for index in distribution where extra >= 5 { minutes[index] += 5; extra -= 5 }
        minutes[1] += extra
        let explanation = "Базовая программа. Тема теории выбрана по давности практики. Рейтинги площадок хранятся отдельно."
        var tasks: [PlanTask] = []
        for index in activity.indices {
            let resource = activity[index] == .lesson ? lesson.1 : try ResourceCatalog.select(goal: goals[index], availability: availability)
            let taskTopic = activity[index] == .lesson ? lesson.0.rawValue : (activity[index] == .tactics ? TrainingTopic.calculation.rawValue : activity[index].rawValue)
            let evidence = activity[index] == .review ? diagnosis.reviewEvidence : []
            let reason: String
            if !evidence.isEmpty {
                reason = "Начните с этих решений в завершённых партиях. Основание: \(diagnosis.sampleDescription)."
            } else if diagnosis.priorities.isEmpty {
                reason = explanation + " Подтверждённых повторений для повышения приоритета пока недостаточно. Основание: \(diagnosis.sampleDescription)."
            } else {
                reason = explanation
            }
            tasks.append(PlanTask(id: stableID("\(day.value):\(ruleVersion):\(index):"), activity: activity[index],
                topic: taskTopic, minutes: minutes[index], resourceID: resource.id,
                instruction: instruction(for: resource, timeControl: profile.timeControl), criterion: resource.criterion,
                explanation: reason + replacementExplanation(for: goals[index], availability: availability), evidence: evidence))
        }
        var plan = DailyPlan(day: day, budgetMinutes: budget, tasks: tasks)
        plan.id = stableID("day:\(day.value)")
        plan.ruleVersion = ruleVersion
        return plan
    }

    fileprivate static func instruction(for resource: TrainingResource, timeControl: RapidTimeControl) -> String {
        guard resource.goal == .game else { return resource.instruction }
        return resource.instruction.replacingOccurrences(of: RapidTimeControl.tenZero.rawValue, with: timeControl.rawValue)
    }

    private static func adapt(_ tasks: inout [PlanTask], budget: Int, diagnosis: Diagnosis,
                              availability: ResourceAvailability) {
        for priority in diagnosis.priorities {
            let isPuzzle = TrainingTopic.knownPuzzleTopic(for: priority.topic.rawValue) != nil
            let receiver: Activity = isPuzzle ? .tactics : .lesson
            let donor: Activity = isPuzzle ? .lesson : .tactics
            guard isPuzzle || TrainingTopic.baseRotation.contains(priority.topic),
                  let goal = priority.topic == .calculation ? ResourceGoal.tactics : ResourceGoal(rawValue: priority.topic.rawValue),
                  let target = tasks.firstIndex(where: { $0.activity == receiver }),
                  let source = tasks.firstIndex(where: { $0.activity == donor }),
                  let resource = try? ResourceCatalog.select(goal: goal, availability: availability) else { continue }
            let transfer = min(5, budget / 5, tasks[source].minutes - 5)
            guard transfer >= 5 else { continue }
            tasks[source].minutes -= transfer
            tasks[source].explanation += " \(transfer) минут передано на тему «\(priority.topic.title)»."
            tasks[target].minutes += transfer
            tasks[target].topic = priority.topic.rawValue
            tasks[target].resourceID = resource.id
            tasks[target].instruction = resource.instruction
            tasks[target].criterion = resource.criterion
            tasks[target].explanation = priority.explanation + " Добавлено \(transfer) минут."
                + replacementExplanation(for: goal, availability: availability)
            tasks[target].evidence = priority.evidence
            return
        }
    }

    private static func replacementExplanation(for goal: ResourceGoal, availability: ResourceAvailability) -> String {
        let replaced = ResourceCatalog.resources.filter { $0.goal == goal && availability.disabledIDs.contains($0.id) }
        return replaced.isEmpty ? "" : " Выбрана замена той же учебной цели: \(replaced.map(\.id).joined(separator: ", ")) отмечен недоступным пользователем."
    }

    public static func replan(_ plan: DailyPlan, profile: PlayerProfile, sessions: [TrainingSession],
                              availability: ResourceAvailability, diagnosis: Diagnosis? = nil) throws -> DailyPlan {
        let locked = plan.tasks.filter { $0.status != .pending }
        let spent = locked.reduce(0.0) { $0 + Double($1.actualMinutes ?? $1.minutes) }
        var remaining = max(0, profile.budgetMinutes - Int(min(Double(Int.max / 2), spent)))
        remaining = remaining / 5 * 5
        let suffix = locked.map { $0.id.uuidString }.joined() + ":\(remaining)"
        let diagnosis = diagnosis ?? Diagnostics.makeSnapshot(day: plan.day, at: .distantPast, games: [:], analyses: [:], sessions: sessions)
        let base = try baseline(day: plan.day, profile: profile, sessions: sessions, availability: availability, diagnosis: diagnosis)
        var pending: [PlanTask] = []
        for var task in base.tasks where remaining > 0 && !locked.contains(where: { $0.activity == task.activity }) {
            task.id = stableID("\(task.id):\(suffix)")
            task.minutes = min(task.minutes, remaining)
            pending.append(task); remaining -= task.minutes
        }
        adapt(&pending, budget: profile.budgetMinutes, diagnosis: diagnosis, availability: availability)
        var updated = plan
        updated.tasks = locked + pending; updated.budgetMinutes = profile.budgetMinutes
        updated.ruleVersion = ruleVersion
        try updated.validate()
        return updated
    }
}

extension TrainingSnapshot {
    public mutating func replanDay(at date: Date) throws {
        let day = try localDay(at: date)
        guard let index = plans.firstIndex(where: { $0.day == day }) else {
            _ = try ensurePlan(at: date)
            return
        }
        guard let profile else { throw DomainError.invalid("Сначала настройте профиль.") }
        let diagnosis = Diagnostics.makeSnapshot(day: day, at: date, games: gameLibrary.games,
                                                  analyses: analyses, sessions: sessions, timeZoneID: profile.timeZoneID)
        let revised = try Planner.replan(plans[index], profile: profile, sessions: sessions,
                                         availability: resourceAvailability, diagnosis: diagnosis)
        try replacePlan(at: index, with: revised)
    }

    private mutating func replacePlan(at index: Int, with revised: DailyPlan, repurposedTheoryTaskID: UUID? = nil,
                                      repurposedPuzzle: (id: UUID, topic: String)? = nil) throws {
        let removed = Set(plans[index].tasks.map(\.id)).subtracting(revised.tasks.map(\.id))
        var candidate = self
        candidate.plans[index] = revised
        for index in candidate.sessions.indices {
            let session = candidate.sessions[index]
            guard let taskID = session.planTaskID else { continue }
            let mismatchedPuzzleDraft = repurposedPuzzle.map { puzzle in
                taskID == puzzle.id && session.status == .pending &&
                    TrainingTopic.puzzleSubtopic(for: session.topic) != TrainingTopic.puzzleSubtopic(for: puzzle.topic)
            } ?? false
            if removed.contains(taskID) || (taskID == repurposedTheoryTaskID && (session.journalCategory == .tactics
                || (session.status == .pending && TrainingSubtopics.isGamePlans(session.topic))))
                || mismatchedPuzzleDraft {
                candidate.sessions[index].planTaskID = nil
            }
        }
        try candidate.validate()
        self = candidate
    }

    @discardableResult public mutating func ensurePlan(at date: Date) throws -> DailyPlan {
        let day = try localDay(at: date)
        guard let profile else { throw DomainError.invalid("Сначала настройте профиль.") }
        if let planIndex = plans.firstIndex(where: { $0.day == day }) {
            var plan = plans[planIndex]
            var repurposedTheoryTaskID: UUID?
            var repurposedPuzzle: (id: UUID, topic: String)?
            let retired = plan.tasks.filter { $0.activity == .repetition && $0.status == .pending }
            if !retired.isEmpty {
                plan.tasks.removeAll { $0.activity == .repetition && $0.status == .pending }
                if let lesson = plan.tasks.firstIndex(where: { $0.activity == .lesson && $0.status == .pending }) {
                    plan.tasks[lesson].minutes += retired.reduce(0) { $0 + $1.minutes }
                }
                plan.ruleVersion = Planner.ruleVersion
            }
            if let index = plan.tasks.firstIndex(where: {
                   $0.activity == .lesson && $0.status == .pending && (TrainingTopic.knownPuzzleTopic(for: $0.topic) != nil
                       || TrainingSubtopics.isGamePlans($0.topic))
               }),
               let (topic, resource) = try? Planner.lessonResource(day: day, sessions: sessions, availability: resourceAvailability) {
                let formerLesson = plan.tasks[index]
                repurposedTheoryTaskID = formerLesson.id
                if TrainingTopic.knownPuzzleTopic(for: formerLesson.topic) != nil, !formerLesson.evidence.isEmpty,
                   let puzzles = plan.tasks.firstIndex(where: {
                       $0.activity == .tactics && $0.status == .pending && $0.topic == TrainingTopic.calculation.rawValue
                   }) {
                    repurposedPuzzle = (plan.tasks[puzzles].id, formerLesson.topic)
                    plan.tasks[puzzles].topic = formerLesson.topic
                    plan.tasks[puzzles].resourceID = formerLesson.resourceID
                    plan.tasks[puzzles].instruction = formerLesson.instruction
                    plan.tasks[puzzles].criterion = formerLesson.criterion
                    plan.tasks[puzzles].explanation = formerLesson.explanation
                    plan.tasks[puzzles].evidence = formerLesson.evidence
                }
                plan.tasks[index].topic = topic.rawValue
                plan.tasks[index].resourceID = resource.id
                plan.tasks[index].instruction = resource.instruction
                plan.tasks[index].criterion = resource.criterion
                plan.tasks[index].explanation = "Тема теории выбрана по давности практики."
                plan.tasks[index].evidence = []
                plan.ruleVersion = Planner.ruleVersion
            }
            if let gameIndex = plan.tasks.firstIndex(where: { $0.activity == .game && $0.status == .pending }),
               let resource = try? ResourceCatalog.select(goal: .game, availability: resourceAvailability) {
                plan.tasks[gameIndex].resourceID = resource.id
                plan.tasks[gameIndex].instruction = Planner.instruction(for: resource, timeControl: profile.timeControl)
                plan.tasks[gameIndex].criterion = resource.criterion
            }
            if plan != plans[planIndex] {
                try replacePlan(at: planIndex, with: plan, repurposedTheoryTaskID: repurposedTheoryTaskID,
                                repurposedPuzzle: repurposedPuzzle)
            }
            return plan
        }
        let diagnosis = Diagnostics.makeSnapshot(day: day, at: date, games: gameLibrary.games, analyses: analyses,
                                                 sessions: sessions, timeZoneID: profile.timeZoneID)
        let plan = try Planner.makePlan(day: day, profile: profile, sessions: sessions,
                                        availability: resourceAvailability, diagnosis: diagnosis)
        plans.append(plan)
        return plan
    }
}
