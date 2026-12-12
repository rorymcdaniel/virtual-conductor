import SwiftUI
import AppKit

struct PieceFields: View {
    @Binding var piece: ScorePiece
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow { Text("Work title"); TextField("Horn Concerto No. 2", text: $piece.title).accessibilityLabel("Work title") }
            GridRow { Text("Composer"); TextField("Richard Strauss", text: $piece.composer).accessibilityLabel("Composer") }
            GridRow { Text("Movement"); TextField("I. Allegro", text: $piece.movement).accessibilityLabel("Movement") }
        }
        .textFieldStyle(.roundedBorder)
    }
}

struct ScoreCover: View {
    let piece: ScorePiece
    private var background: Color {
        switch piece.cover {
        case 1: Color(red: 0.62, green: 0.30, blue: 0.21)
        case 2: Color(red: 0.22, green: 0.30, blue: 0.38)
        default: Color(red: 0.21, green: 0.28, blue: 0.22)
        }
    }
    private let foil = Color(red: 0.98, green: 0.91, blue: 0.76)
    var body: some View {
        ZStack(alignment: .leading) {
            background
            Canvas { context, size in
                context.scaleBy(x: size.width / 360, y: size.height / 190)
                for n in 0..<56 {
                    let u = Double(n) / 55
                    var path = Path()
                    switch piece.cover {
                    case 1:
                        path.move(to: CGPoint(x: 98 + 118*u, y: 200))
                        path.addCurve(to: CGPoint(x: 330 + 125*u, y: -20),
                                      control1: CGPoint(x: 385 - 70*u, y: 96 + 65*u),
                                      control2: CGPoint(x: 170 + 80*u, y: 80 - 80*u))
                    case 2:
                        path.move(to: CGPoint(x: 140 + 80*u, y: 195))
                        path.addLine(to: CGPoint(x: 248 + 92*u, y: 77 - 87*u))
                        path.addLine(to: CGPoint(x: 370, y: 165 - 95*u))
                    default:
                        let ellipse = Path(ellipseIn: CGRect(x: -48 - 38*u, y: -113 + 30*u, width: 96 + 76*u, height: 226 - 60*u))
                        path = ellipse.applying(CGAffineTransform(translationX: 255 + 55*u, y: 150).rotated(by: -0.9 + 1.25*u))
                    }
                    context.stroke(path, with: .color(foil.opacity(0.55)), lineWidth: 0.65)
                }
            }
            Rectangle().fill(.black.opacity(0.14)).frame(width: 7)
            VStack(alignment: .leading, spacing: 6) {
                Text(piece.composer.isEmpty ? piece.title : piece.composer)
                    .font(.custom("Baskerville", size: 34, relativeTo: .title))
                    .minimumScaleFactor(0.65).lineLimit(2)
                    .shadow(color: .black.opacity(0.3), radius: 2)
                if !piece.movement.isEmpty {
                    Text(piece.movement).font(.caption.monospaced()).lineLimit(2)
                }
            }
            .padding(20).foregroundStyle(foil)
        }
        .aspectRatio(1.87, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
    }
}

@MainActor struct ScoreLibraryView: View {
    @ObservedObject var model: PerformanceModel
    let addPiece: (Bool) -> Void
    @State private var query = ""
    @State private var filing: RehearsalVersion?
    @State private var editing: ScorePiece?
    @State private var suggestedCover: ScorePiece?
    private let paper = Color(red: 0.97, green: 0.96, blue: 0.93)
    private let ink = Color(red: 0.16, green: 0.17, blue: 0.14)
    private var lastVersion: RehearsalVersion? { model.lastOpenedVersion ?? model.unfiledVersions.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Virtual Conductor", systemImage: "music.quarternote.3").font(.headline)
                Spacer()
                Picker("Library section", selection: $model.showingSetlists) {
                    Text("Pieces").tag(false)
                    Text("Setlists").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 230)
                Spacer()
                Button(model.prepared == nil ? "Open conductor" : "Return to conductor") {
                    model.libraryOpen = false
                }
            }
            .padding(.horizontal, 32).padding(.vertical, 14)
            Divider()
            if model.showingSetlists {
                SetlistsView(model: model)
            } else { pieces }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(paper).foregroundStyle(ink).tint(ink).colorScheme(.light)
        .disabled(model.state == .loading)
        .sheet(item: $model.missingVersion) { version in repair(version) }
    }

    private var pieces: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Score library").font(.custom("Baskerville", size: 44, relativeTo: .largeTitle))
                        Text("\(model.library.pieces.count) saved \(model.library.pieces.count == 1 ? "piece" : "pieces") on this Mac")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    TextField("Find a piece…", text: $query)
                        .textFieldStyle(.roundedBorder).frame(width: 205).accessibilityLabel("Find a piece")
                    Button { addPiece(false) } label: { Label("Add piece…", systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                }
                if model.state == .loading { ProgressView("Preparing rehearsal…").controlSize(.small) }
                if let error = model.libraryError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                if model.prepared != nil && model.activeVersion == nil {
                    HStack {
                        Text(model.midiURL?.lastPathComponent ?? "Current rehearsal").lineLimit(1)
                        Spacer()
                        Button("Save current rehearsal…") { addPiece(true) }
                    }
                }
                shelf
                let unfiled = model.unfiledVersions.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
                if !unfiled.isEmpty {
                    Divider()
                    Text("Unfiled versions").font(.title3.bold())
                    VStack(spacing: 0) {
                        ForEach(unfiled) { version in
                            HStack {
                                Image(systemName: "music.note.list").foregroundStyle(.secondary)
                                Button(version.name) { open(version) }.buttonStyle(.plain)
                                Spacer()
                                Button("File under a piece…") { filing = version }
                            }.padding(.vertical, 8)
                            Divider()
                        }
                    }
                }
            }
            .padding(32)
        }
        .task(id: lastVersion?.id) {
            if let version = lastVersion, model.library.pieces.isEmpty {
                suggestedCover = ScorePiece.suggested(for: version.musicXML, fallback: version.midi)
            }
        }
        .sheet(item: $filing) { version in FileVersionsView(model: model, version: version) }
        .sheet(item: $editing) { piece in EditPieceView(model: model, piece: piece) }
    }

    private func repair(_ version: RehearsalVersion) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Restore missing exports").font(.title2.bold())
            Text("Choose the folder containing the original files for \(version.name).")
            ForEach(version.missingExports, id: \.self) { Text($0.lastPathComponent).font(.body.monospaced()) }
            HStack {
                Button("Cancel") { model.missingVersion = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false
                    if panel.runModal() == .OK, let folder = panel.url {
                        model.missingVersion = nil
                        model.openFromLibrary(version, repairFrom: folder, entryID: model.repairEntryID)
                    }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(minWidth: 450)
    }

    @ViewBuilder private var shelf: some View {
        let pieces = model.library.pieces.filter { $0.matches(query) }
        if !pieces.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 410), spacing: 24)], alignment: .leading, spacing: 24) {
                ForEach(pieces) { piece in
                    if let version = model.library.preferredVersion(in: piece) {
                        Button { open(version) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                ScoreCover(piece: piece)
                                HStack {
                                    Text(piece.title).font(.custom("Baskerville", size: 24, relativeTo: .title2))
                                    Spacer()
                                    Image(systemName: "arrow.up.right.circle").foregroundStyle(.secondary)
                                }.padding(.top, 5)
                                if !piece.movement.isEmpty { Text(piece.movement).foregroundStyle(.secondary) }
                                HStack(spacing: 6) {
                                    Text(version.name + (model.savedStart(for: version).map { " · m. \($0)" } ?? ""))
                                    if model.lastOpenedVersion?.id == version.id {
                                        Text("· Last opened").foregroundStyle(.secondary)
                                    }
                                }.font(.caption)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Open \(piece.displayName), \(version.name)")
                        .contextMenu {
                            ForEach(model.library.versions(in: piece)) { version in
                                Button("Open " + version.name) { open(version) }
                            }
                            Divider()
                            Button("Edit piece details…") { editing = piece }
                        }
                    }
                }
            }
        } else if !query.isEmpty {
            Text("No saved pieces match “\(query)”.").foregroundStyle(.secondary)
        } else if let lastVersion, let suggestedCover {
            HStack(spacing: 24) {
                ScoreCover(piece: suggestedCover).frame(width: 230)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Already on this Mac").font(.headline)
                    Text(lastVersion.name).font(.title3)
                    Text("File existing versions together to give this movement a place on your shelf.")
                    HStack {
                        Button("File versions…") { filing = lastVersion }.buttonStyle(.borderedProminent)
                        Button("Open version") { open(lastVersion) }
                    }
                }
            }
        } else if model.unfiledVersions.isEmpty {
            ContentUnavailableView("Add your first piece", systemImage: "books.vertical",
                                   description: Text("Choose a saved MuseScore file, then select the part you play."))
        }
    }

    private func open(_ version: RehearsalVersion) {
        if version.missingExports.isEmpty { model.openFromLibrary(version) } else { model.repairEntryID = nil; model.missingVersion = version }
    }
}

@MainActor private struct EditPieceView: View {
    @ObservedObject var model: PerformanceModel
    @State var piece: ScorePiece
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Edit piece details").font(.title2.bold())
            PieceFields(piece: $piece)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { if model.editPiece(piece) { dismiss() } }
                    .disabled(!piece.isNamed).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 440)
    }
}

@MainActor private struct FileVersionsView: View {
    @ObservedObject var model: PerformanceModel
    let version: RehearsalVersion
    @State private var draft = ScorePiece()
    @State private var selected: Set<UUID> = []
    @State private var destination: UUID?
    @Environment(\.dismiss) private var dismiss
    private var piece: ScorePiece { model.library.pieces.first { $0.id == destination } ?? draft }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("File saved versions").font(.title2.bold())
            Picker("Piece", selection: $destination) {
                Text("New piece").tag(Optional<UUID>.none)
                ForEach(model.library.pieces) { Text($0.displayName).tag(Optional($0.id)) }
            }
            if destination == nil { PieceFields(piece: $draft) }
            Text("Choose the versions of this movement. Their exports and rehearsal settings stay together.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.unfiledVersions) { item in
                        Toggle(item.name, isOn: Binding(get: { selected.contains(item.id) }, set: { on in
                            if on { selected.insert(item.id) } else { selected.remove(item.id) }
                        })).toggleStyle(.checkbox)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 190)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("File selected versions") {
                    if model.fileVersions(selected, under: piece) { dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(selected.isEmpty || !piece.isNamed)
            }
        }.padding(24).frame(width: 510)
        .onAppear {
            draft = ScorePiece.suggested(for: version.musicXML, fallback: version.midi)
            selected = [version.id]
        }
    }
}
