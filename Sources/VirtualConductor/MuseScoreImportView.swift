import SwiftUI

@MainActor struct MuseScoreImportView: View {
    @ObservedObject var model: PerformanceModel
    let source: URL
    @State private var draft: MuseScoreImport?
    @State private var selected: ImportedSolo?
    @State private var piece = ScorePiece()
    @State private var name = "Original"
    @State private var error = ""
    @State private var rendering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add piece").font(.title2.bold())
            Text(source.lastPathComponent).foregroundStyle(.secondary)
            if let draft {
                Picker("I play this part", selection: $selected) {
                    Text("Choose a part").tag(Optional<ImportedSolo>.none)
                    ForEach(draft.parts) { part in
                        Text("Part \(part.number) · \(part.name)").tag(Optional(part))
                    }
                }
                PieceFields(piece: $piece)
                LabeledContent("Revision name") { TextField("Revision name", text: $name).labelsHidden() }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            if rendering || (draft == nil && error.isEmpty) {
                ProgressView(rendering ? "Preparing accompaniment…" : "Reading score parts…")
            }
            HStack {
                Button("Cancel") { model.importOpen = false }
                    .keyboardShortcut(.cancelAction).disabled(model.state == .loading)
                Spacer()
                Button("Prepare rehearsal") { rendering = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil || !piece.isNamed || revisionName.isEmpty || rendering)
            }
        }
        .padding(24).frame(width: 510)
        .interactiveDismissDisabled(model.state == .loading)
        .task {
            do {
                let opened = try await MuseScoreImport.open(source)
                piece = opened.piece
                draft = opened
            } catch { self.error = error.localizedDescription }
        }
        .task(id: rendering) {
            guard rendering, let draft, let selected else { return }
            error = ""
            do { try await model.importScore(draft, solo: selected, piece: piece, name: revisionName) }
            catch { self.error = error.localizedDescription }
            rendering = false
        }
    }

    private var revisionName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
}
