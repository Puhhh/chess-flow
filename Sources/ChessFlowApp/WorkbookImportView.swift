import ChessDomain
import ChessWorkbook
import SwiftUI
import UniformTypeIdentifiers

struct WorkbookImportView: View {
    let load: (URL) async throws -> WorkbookPreview
    let apply: (WorkbookPreview, WorkbookConfirmation) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var busy = false
    @State private var preview: WorkbookPreview?
    @State private var confirmation = WorkbookConfirmation()
    @State private var errorMessage: String?
    @State private var selectedSheet: String?
    @State private var showReviewOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Импорт журнала XLSX").font(.title2.bold())
                Spacer()
                Button("Выбрать XLSX…") { picking = true }.disabled(busy)
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).textSelection(.enabled)
            }
            if let preview {
                importSummary(preview)
                TabView {
                    rowsView(preview)
                        .tabItem { Text("Занятия") }
                    mappingView(preview)
                        .tabItem { Text("Столбцы и значения") }
                    List(preview.exclusions) { exclusion in
                        VStack(alignment: .leading) {
                            Text(exclusion.location).font(.headline)
                            Text(exclusion.reason).foregroundStyle(.secondary)
                        }
                    }
                    .tabItem { Text("Исключения (\(preview.exclusions.count))") }
                }
            } else {
                ContentUnavailableView("Выберите книгу XLSX", systemImage: "tablecells")
            }
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Отмена", role: .cancel) { dismiss() }.disabled(busy)
                if let preview {
                    Button("Подтвердить импорт") {
                        guard !busy else { return }
                        busy = true
                        let choices = confirmation
                        Task {
                            defer { busy = false }
                            do {
                                try await apply(preview, choices)
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                }
            }
        }
        .padding()
        .frame(minWidth: 720, minHeight: 540)
        .interactiveDismissDisabled(busy)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.init(filenameExtension: "xlsx") ?? .spreadsheet]) { result in
            guard !busy else { return }
            busy = true
            preview = nil
            errorMessage = nil
            Task {
                defer { busy = false }
                do {
                    let url = try result.get()
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    preview = try await load(url)
                    confirmation = WorkbookConfirmation()
                    selectedSheet = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func importSummary(_ preview: WorkbookPreview) -> some View {
        let newRows = preview.rows.filter { !$0.alreadyImported && $0.conflicts.isEmpty }
        let suggestions = newRows.filter { $0.proposed != nil && confirmation.meanings[$0.id] == nil }.count
        let originals = newRows.filter { $0.resultNeedsReview && $0.proposed == nil }.count
        let conflicts = preview.rows.filter { !$0.alreadyImported && !$0.conflicts.isEmpty }.count
        return VStack(alignment: .leading, spacing: 8) {
            Text("Записей: \(preview.rows.count) · Предложений к подтверждению: \(suggestions) · Без интерпретации: \(originals) · Конфликтов: \(conflicts)")
            ForEach(WorkbookBulkChoice.allCases, id: \.self) { choice in
                let count = confirmation.bulkCount(choice, in: preview)
                if count > 0 {
                    Button("\(choice.title) (\(count))") {
                        confirmation.accept(choice, in: preview)
                    }.disabled(busy)
                }
            }
            Text("Остальные значения можно оставить как в Excel. Журнал изменится после нажатия «Подтвердить импорт».")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func rowsView(_ preview: WorkbookPreview) -> some View {
        VStack {
            HStack {
                Picker("Лист", selection: $selectedSheet) {
                    Text("Все листы").tag(nil as String?)
                    ForEach(preview.sheets, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Toggle("Только предложения и конфликты", isOn: $showReviewOnly)
            }
            List(preview.rows.filter { row in
                (selectedSheet == nil || selectedSheet == row.mapping.sheet) &&
                    (!showReviewOnly || (!row.alreadyImported &&
                        ((row.proposed != nil && confirmation.meanings[row.id] == nil) || !row.conflicts.isEmpty)))
            }) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(row.day.value) · \(row.mapping.header)").font(.headline)
                    Text(mappingTitle(row.mapping).map { "\(row.id) · \($0)" } ?? row.id)
                        .foregroundStyle(.secondary)
                    Text(row.original).lineLimit(4).textSelection(.enabled)
                    if let typed = row.recognizedResult { Text(typed.display) }
                    if let proposed = row.proposedTypedResult {
                        Text("Предложено: \(proposed.display)").foregroundStyle(.secondary)
                    } else if row.proposed == .markSkipped {
                        Text("Предложено: Пропущено").foregroundStyle(.secondary)
                    }
                    if let cached = row.cachedValue { Text("Кэш Excel: \(cached)").foregroundStyle(.secondary) }
                    if row.alreadyImported {
                        Text("Ячейка уже импортирована").foregroundStyle(.secondary)
                    } else {
                        interpretationPicker(row)
                        conflictPicker(row)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func interpretationPicker(_ row: WorkbookPreviewRow) -> some View {
        if let proposed = row.proposed {
            Picker("Как записать в журнал", selection: Binding(
                get: { confirmation.meanings[row.id] ?? .raw },
                set: { confirmation.meanings[row.id] = $0 }
            )) {
                Text(WorkbookMeaning.raw.title).tag(WorkbookMeaning.raw)
                Text(proposed.title).tag(proposed)
            }
        } else if row.resultNeedsReview {
            Text("Исходное значение сохранится для ручной проверки.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func conflictPicker(_ row: WorkbookPreviewRow) -> some View {
        if !row.conflicts.isEmpty {
            ForEach(row.conflicts) { previous in
                Text("В журнале: \(previous.result.display)").foregroundStyle(.secondary)
            }
            Picker("Конфликт", selection: Binding(
                get: { confirmation.replacements[row.id] },
                set: { confirmation.replacements[row.id] = $0 }
            )) {
                Text("Сохранить запись журнала").tag(nil as UUID?)
                ForEach(row.conflicts) { previous in
                    Text("Заменить: \(previous.result.display)").tag(Optional(previous.id))
                }
            }
        }
    }

    private func mappingView(_ preview: WorkbookPreview) -> some View {
        let rowsByColumn = Dictionary(grouping: preview.rows, by: { $0.mapping.id })
        return List(preview.mappings) { mapping in
            let rows = rowsByColumn[mapping.id] ?? []
            let grouped = rows.reduce(into: [WorkbookMeaning: [WorkbookPreviewRow]]()) { groups, row in
                if let proposed = row.proposed, !row.alreadyImported { groups[proposed, default: []].append(row) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(mapping.sheet)!\(mapping.column) · \(mapping.header)").font(.headline)
                if let title = mappingTitle(mapping) {
                    Text(title).foregroundStyle(.secondary)
                }
                ForEach(grouped.keys.sorted { $0.rawValue < $1.rawValue }) { meaning in
                    let cells = grouped[meaning] ?? []
                    Toggle("\(meaning.title) во всех подходящих ячейках столбца (\(cells.count))", isOn: Binding(
                        get: { cells.allSatisfy { confirmation.meanings[$0.id] == meaning } },
                        set: { enabled in
                            for cell in cells { confirmation.meanings[cell.id] = enabled ? meaning : nil }
                        }
                    ))
                }
            }
        }
    }

    private func mappingTitle(_ mapping: WorkbookColumnMapping) -> String? {
        let category = mapping.activity.journalCategory(forTopic: mapping.topic)
        guard Activity.journalCategories.contains(category) else { return nil }
        guard category.showsJournalSubtopic else { return category.title }
        let subtopic: String
        if Activity.scoreModes.contains(mapping.activity) {
            subtopic = mapping.activity.title
        } else if category == .lesson, let theory = TheorySubtopic.matching(mapping.topic) {
            subtopic = theory.title
        } else {
            subtopic = TrainingTopic.displayTitle(for: mapping.topic)
        }
        return subtopic.isEmpty ? category.title : "\(category.title) · \(subtopic)"
    }
}
