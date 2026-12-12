import SwiftUI

struct SetlistBar: View {
    @ObservedObject var model: PerformanceModel
    let list: Setlist
    let index: Int

    var body: some View {
        HStack(spacing: 14) {
            Button(action: model.showOverview) {
                Label("Setlist overview", systemImage: "list.number")
            }
            Text(list.name).fontWeight(.medium)
            Text("\(index + 1) of \(list.entries.count)").monospacedDigit().foregroundStyle(.mint).fixedSize()
            Spacer()
            if model.clean {
                Text(model.activePiece?.displayName ?? "").fontWeight(.medium)
            } else if index + 1 < list.entries.count {
                Text("Up next · " + neighbor(1)).foregroundStyle(.secondary).truncationMode(.middle)
            } else {
                Text("Last piece").foregroundStyle(.secondary)
            }
            Button { model.moveInSetlist(-1) } label: {
                Label("Previous", systemImage: "chevron.left")
            }.disabled(index == 0).help(neighbor(-1))
            Button { model.moveInSetlist(1) } label: {
                HStack { Text("Next"); Image(systemName: "chevron.right") }
            }.disabled(index + 1 == list.entries.count).help(neighbor(1))
        }
        .lineLimit(1).disabled(!model.canBrowseLibrary)
        .padding(.horizontal, 24).padding(.vertical, 8)
        .background(.white.opacity(0.06))
    }

    private func neighbor(_ step: Int) -> String {
        guard list.entries.indices.contains(index + step) else { return step < 0 ? "First piece" : "Last piece" }
        return model.library.piece(for: list.entries[index + step])?.displayName ?? "Unavailable"
    }
}

struct SetlistsView: View {
    @ObservedObject var model: PerformanceModel
    @State private var draft: Setlist?
    @State private var deleting = false
    private var selection: Setlist? {
        model.library.setlists.first { $0.id == model.selectedSetlistID } ?? model.library.setlists.first
    }

    private var create: some View {
        Button { draft = Setlist(name: "") } label: {
            Label("New setlist", systemImage: "plus")
        }.buttonStyle(.borderedProminent).disabled(model.library.pieces.isEmpty)
    }

    var body: some View {
        VStack {
            if model.state == .loading { ProgressView("Preparing rehearsal…").controlSize(.small) }
            if let error = model.libraryError { Text(error).foregroundStyle(.red) }
            if let list = selection {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("Setlists").font(.custom("Baskerville", size: 32))
                        ScrollView {
                            ForEach(model.library.setlists) { item in
                                Button { model.selectedSetlistID = item.id } label: {
                                    HStack {
                                        Image(systemName: "music.note.list")
                                        Text(item.name).lineLimit(2)
                                        Spacer()
                                        Text("\(item.entries.count)").monospacedDigit().foregroundStyle(.secondary)
                                    }
                                    .padding(12).contentShape(Rectangle())
                                    .background(.primary.opacity(list.id == item.id ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
                                }.buttonStyle(.plain)
                            }
                        }
                        create
                    }.padding(24).frame(width: 252).background(.black.opacity(0.025))
                    Divider()
                    overview(list).id(list.id)
                }
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "music.note.list").font(.system(size: 38)).foregroundStyle(.secondary)
                    Text("Your first setlist").font(.custom("Baskerville", size: 40))
                    if model.library.pieces.isEmpty {
                        Text("Save a piece in the score library to start a setlist.")
                        Button("Go to pieces") { model.showingSetlists = false }
                    } else {
                        Text("Arrange your pieces in practice order, then start anywhere.").foregroundStyle(.secondary)
                        create.controlSize(.large)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(item: $draft) { list in SetlistEditor(model: model, list: list) }
        .alert("Delete this setlist?", isPresented: $deleting) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { if let selection { model.deleteSetlist(selection) } }
        } message: { Text("All pieces and revisions will stay in your score library.") }
    }

    private func overview(_ list: Setlist) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(list.name).font(.custom("Baskerville", size: 40)).lineLimit(2).minimumScaleFactor(0.65)
                Spacer()
                Button("Edit setlist") { draft = list }
                Button("Delete setlist", systemImage: "trash") { deleting = true }.labelStyle(.iconOnly)
                if let first = list.entries.first {
                    Button("Start setlist") { model.openEntry(first) }.buttonStyle(.borderedProminent)
                }
            }
            Text("Choose any piece to open its last used revision.").foregroundStyle(.secondary)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(list.entries.enumerated()), id: \.element.id) { index, entry in
                            let current = entry.id == model.activeEntryID
                            Button {
                                if current { model.libraryOpen = false } else { model.openEntry(entry) }
                            } label: {
                                HStack(spacing: 16) {
                                    Text(String(format: "%02d", index + 1)).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                                    if let piece = model.library.piece(for: entry) {
                                        ScoreCover(piece: piece).frame(width: 360, height: 193)
                                            .scaleEffect(0.25).frame(width: 90, height: 49)
                                        PieceLabel(piece: piece, revision: model.library.preferredVersion(in: piece)?.name)
                                    } else { Text("Piece unavailable") }
                                    Spacer()
                                    if current { Text("Return").fontWeight(.semibold) }
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                                .padding(12).contentShape(Rectangle())
                                .background(.primary.opacity(current ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).id(entry.id)
                        }
                    }
                }.onAppear { if let id = model.activeEntryID { proxy.scrollTo(id, anchor: .center) } }
            }
        }.padding(32)
    }
}

private struct PieceLabel: View {
    let piece: ScorePiece
    var revision: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text([piece.title, piece.movement].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(revision == nil ? .headline : .custom("Baskerville", size: 21)).lineLimit(2)
            let detail = [piece.composer, revision ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            if !detail.isEmpty { Text(detail).foregroundStyle(.secondary).lineLimit(1) }
        }.help(piece.displayName)
    }
}

private struct SetlistEditor: View {
    @ObservedObject var model: PerformanceModel
    @State var list: Setlist
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TextField("Setlist name", text: $list.name)
                .font(.custom("Baskerville", size: 30)).textFieldStyle(.plain)
            Divider()
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Score library").font(.title3.bold())
                    TextField("Find a piece…", text: $query).textFieldStyle(.roundedBorder)
                    ScrollView {
                        let matches = model.library.pieces.filter { $0.matches(query) }
                        if matches.isEmpty { Text("No matching pieces").foregroundStyle(.secondary) }
                        ForEach(matches) { piece in
                            Button {
                                list.entries.append(.init(pieceID: piece.id))
                            } label: {
                                HStack {
                                    PieceLabel(piece: piece)
                                    Spacer()
                                    Image(systemName: "plus.circle").font(.title2)
                                }.padding(.vertical, 8).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("Add " + piece.displayName)
                            Divider()
                        }
                    }
                }.frame(width: 315)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Text("Practice order · \(list.entries.count)").font(.title3.bold())
                    Text("Drag to reorder. Add a piece again to repeat it.").foregroundStyle(.secondary)
                    List {
                        ForEach(Array(list.entries.enumerated()), id: \.element.id) { index, entry in
                            HStack(spacing: 12) {
                                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                                Text("\(index + 1)").monospacedDigit()
                                if let piece = model.library.piece(for: entry) { PieceLabel(piece: piece) }
                                Spacer()
                                Button("Remove", systemImage: "minus.circle") {
                                    list.entries.removeAll { $0.id == entry.id }
                                }.buttonStyle(.borderless).labelStyle(.iconOnly).help("Remove from setlist")
                            }.padding(.vertical, 6)
                        }.onMove { list.entries.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listStyle(.plain)
                    .overlay {
                        if list.entries.isEmpty { Text("Choose pieces on the left").foregroundStyle(.secondary) }
                    }
                }
            }
            HStack {
                if let error = model.libraryError { Text(error).foregroundStyle(.red) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save setlist") { if model.saveSetlist(list) { dismiss() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(list.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || list.entries.isEmpty)
            }
        }.padding(24).frame(width: 840, height: 540).colorScheme(.light)
    }
}
