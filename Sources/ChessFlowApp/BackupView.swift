import SwiftUI
import UniformTypeIdentifiers
import ChessDomain

private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        _ = try BackupArchive.decode(data)
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct BackupView: View {
    @Environment(AppModel.self) private var model
    @State private var exporting = false
    @State private var importing = false
    @State private var document = BackupDocument(data: Data())
    @State private var exported = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            Text("Резервная копия").font(.headline)
            Text("Копия содержит личную историю, профиль, планы и происхождение записей. Храните её в безопасном месте.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Экспорт JSON…") {
                    Task {
                        if let data = await model.exportArchive() {
                            document = BackupDocument(data: data); exported = false; exporting = true
                        }
                    }
                }
                Button("Восстановить из JSON…") { importing = true }
            }.disabled(model.busy)
            if exported { Text("Резервная копия сохранена.").foregroundStyle(.secondary) }
            if let preview = model.restorePreview {
                Text("Копия проверена: занятий \(preview.sessionCount), планов \(preview.planCount). Текущие данные будут заменены; перед заменой сохранится локальная копия.")
                HStack {
                    Button("Отменить восстановление") { model.restorePreview = nil }
                    Button("Подтвердить замену данных", role: .destructive) { Task { await model.confirmRestore() } }
                }.disabled(model.busy)
            }
            if model.busy { ProgressView() }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "ChessFlow-backup") { result in
            switch result {
            case .success: exported = true
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { model.error = error.localizedDescription }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): Task { await model.previewRestore(from: url) }
            case .failure(let error): model.error = error.localizedDescription
            }
        }
    }
}
