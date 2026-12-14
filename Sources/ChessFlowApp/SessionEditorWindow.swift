import AppKit
import ChessDomain
import SwiftUI

enum SessionEditorRequest {
    case new, existing(UUID), planResult(UUID)
}

struct SessionEditorContext {
    let session: TrainingSession?
    private let originalSession: TrainingSession?
    private let originalTask: PlanTask?

    init?(request: SessionEditorRequest, snapshot: TrainingSnapshot) {
        switch request {
        case .new:
            session = nil
            originalSession = nil
        case .existing(let id):
            guard let saved = snapshot.sessions.first(where: { $0.id == id }) else { return nil }
            session = saved
            originalSession = saved
        case .planResult(let id):
            guard let plan = snapshot.plans.first(where: { $0.tasks.contains { $0.id == id } }),
                  let task = plan.tasks.first(where: { $0.id == id && $0.status == .pending }) else { return nil }
            let saved = snapshot.sessions.first { $0.planTaskID == id }
            originalSession = saved
            session = saved ?? TrainingSession(day: plan.day, activity: task.activity, topic: task.topic, planTaskID: id)
        }
        originalTask = session?.planTaskID.flatMap { id in
            snapshot.plans.lazy.flatMap(\.tasks).first { $0.id == id }
        }
    }

    func matches(_ snapshot: TrainingSnapshot) -> Bool {
        guard let session else { return true }
        guard snapshot.sessions.first(where: { $0.id == session.id }) == originalSession else { return false }
        guard let taskID = session.planTaskID else { return true }
        guard let originalTask, snapshot.plans.lazy.flatMap(\.tasks).first(where: { $0.id == taskID }) == originalTask else {
            return false
        }
        return originalSession != nil || !snapshot.sessions.contains { $0.planTaskID == taskID }
    }

    func existingResult(for activity: Activity, topic: String? = nil) -> TrainingResult? {
        guard let originalSession,
              activity == originalSession.activity || (originalSession.activity == .lesson && originalSession.journalCategory == .tactics && activity == .tactics)
        else { return nil }
        if let topic {
            let category = activity.journalCategory
            guard TrainingSubtopics.key(TrainingSubtopics.canonical(originalSession.topic, for: category))
                    == TrainingSubtopics.key(TrainingSubtopics.canonical(topic, for: category)) else { return nil }
        }
        return originalSession.result
    }

    func topics(for category: Activity, snapshot: TrainingSnapshot) -> [String] {
        var choices = snapshot.subtopics(for: category)
        if let originalSession, originalSession.status != .pending, originalSession.journalCategory == category,
           !Activity.scoreModes.contains(originalSession.activity) {
            let saved = TrainingSubtopics.canonical(originalSession.topic, for: category)
            if !choices.contains(where: { TrainingSubtopics.key($0) == TrainingSubtopics.key(saved) }) { choices.append(saved) }
        }
        return choices
    }
}

@MainActor
final class SessionEditorWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var saving = false

    func show(_ request: SessionEditorRequest, model: AppModel) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let snapshot = model.snapshot else { return }
        guard let context = SessionEditorContext(request: request, snapshot: snapshot) else {
            model.error = "Запись или задание больше недоступны."
            return
        }
        let session = context.session
        let size = NSSize(width: 480, height: 420)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = session == nil ? "Новое занятие" : "Изменить занятие"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let content = SessionEditor(context: context, close: { [weak window] in window?.performClose(nil) },
                                    saveSession: { [weak self, weak window] edited in
            guard let self, let window, self.window === window else { return }
            guard let current = model.snapshot, context.matches(current) else {
                throw DomainError.invalid("Запись или задание изменились. Откройте редактор заново.")
            }
            self.saving = true
            defer { self.saving = false }
            try await model.persistSession(edited)
        }).environment(model)
        let host = NSHostingController(rootView: content)
        host.sizingOptions = []
        window.contentViewController = host
        window.contentMinSize = NSSize(width: 400, height: 300)
        window.setContentSize(size)
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !saving }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
    }
}
