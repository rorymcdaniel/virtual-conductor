import SwiftUI

@MainActor struct MuseScoreImportView: View {
    @ObservedObject var model: PerformanceModel
    let source: URL
    let previous: RehearsalVersion?
    @State private var suggested: ImportedSolo?
    @State private var confirmSamePart = false
    @State private var draft: MuseScoreImport?
    @State private var selected: ImportedSolo?
    @State private var piece = ScorePiece()
    @State private var name = "Original"
    @State private var error = ""
    @State private var rendering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(previous == nil ? "Add piece" : "Add revision").font(.title2.bold())
            Text(source.lastPathComponent).foregroundStyle(.secondary)
            if let draft {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("I play this part", selection: $selected) {
                        Text("Choose a part").tag(Optional<ImportedSolo>.none)
                        ForEach(draft.parts) { part in
                            Text("Part \(part.number) · \(part.name)").tag(Optional(part))
                        }
                    }
                    if previous == nil {
                        PieceFields(piece: $piece)
                    } else if suggested == nil, selected != nil, model.scorePreparation.selectedStaffID != nil {
                        Toggle("This is the same solo part. Carry forward its rehearsal settings.", isOn: $confirmSamePart)
                            .toggleStyle(.checkbox)
                    }
                    LabeledContent("Revision name") { TextField("Revision name", text: $name).labelsHidden() }
                }.disabled(rendering)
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
                    .disabled(selected == nil || (previous == nil && !piece.isNamed) || revisionName.isEmpty || rendering)
            }
        }
        .padding(24).frame(width: 510)
        .interactiveDismissDisabled(model.state == .loading)
        .task {
            do {
                let opened = try await MuseScoreImport.open(source)
                piece = opened.piece
                if let previous {
                    suggested = model.previousSolo(in: opened)
                    selected = suggested
                    name = previous.name + " revision"
                }
                draft = opened
            } catch { self.error = error.localizedDescription }
        }
        .onChange(of: selected) { _, _ in confirmSamePart = false }
        .task(id: rendering) {
            guard rendering, let draft, let selected else { return }
            error = ""
            let destination = previous.map {
                ScoreImportDestination.revision(of: $0, samePart: selected == suggested || (suggested == nil && confirmSamePart))
            } ?? .piece(piece)
            do { try await model.importScore(draft, solo: selected, destination: destination, name: revisionName) }
            catch { self.error = error.localizedDescription }
            rendering = false
        }
    }

    private var revisionName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
}
