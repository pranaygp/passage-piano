import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @ObservedObject var library: SongLibrary
    let choose: (UUID) -> Void
    let add: (PracticeScore) -> Void
    let makePhrase: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picker: LibraryPicker?
    @State private var importError: String?
    @State private var reading = false

    var body: some View {
        NavigationStack {
            List {
                Section("Included songs") {
                    ForEach(SongLibrary.bundled) { item in songRow(item) }
                }

                if !library.entries.isEmpty {
                    Section("Imports and phrases") {
                        ForEach(library.entries) { item in songRow(item) }
                    }
                }

                folderSection

                Section("Add music") {
                    Button { picker = .midi } label: {
                        actionLabel("Import MIDI", icon: "square.and.arrow.down")
                    }
                    .accessibilityIdentifier("importMIDI")
                    Button(action: makePhrase) {
                        actionLabel("Enter a phrase", icon: "pianokeys")
                    }
                    .accessibilityIdentifier("enterPhrase")
                }
            }
            .listStyle(.insetGrouped)
            .tint(Color(uiColor: .label))
            .disabled(reading)
            .overlay {
                if reading {
                    ProgressView("Opening MIDI…").padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                        .tint(Color(uiColor: .label))
                }
            }
        }
        .sheet(item: $picker) { purpose in
            LibraryDocumentPicker(purpose: purpose) { url in
                picker = nil
                guard let url else { return }
                switch purpose {
                case .folder: Task { await library.connectFolder(url) }
                case .midi: importMIDI(url)
                }
            }
        }
        .alert("Couldn’t open MIDI", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
    }

    private var folderSection: some View {
        Section {
            if let name = library.folderName {
                HStack {
                    actionLabel(name, icon: "folder")
                    Spacer()
                    if library.isFolderSyncing { ProgressView().accessibilityLabel("Refreshing folder") }
                    Menu {
                        Button { Task { await library.refreshFolder() } } label: {
                            Label("Refresh folder", systemImage: "arrow.clockwise")
                        }
                        .disabled(library.isFolderSyncing)
                        .accessibilityIdentifier("refreshMIDIFolder")
                        Button { picker = .folder } label: {
                            Label("Change folder", systemImage: "folder")
                        }
                        .accessibilityIdentifier("changeMIDIFolder")
                        Button(role: .destructive) { library.disconnectFolder() } label: {
                            Label("Disconnect folder", systemImage: "link.badge.minus")
                        }
                        .accessibilityIdentifier("disconnectMIDIFolder")
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Folder options")
                    .accessibilityIdentifier("folderOptions")
                }
                ForEach(library.folderSongs) { item in songRow(item) }
            } else {
                Button { picker = .folder } label: {
                    HStack {
                        actionLabel("Connect folder", icon: "folder.badge.plus")
                        if library.isFolderSyncing { Spacer(); ProgressView() }
                    }
                }
                .disabled(library.isFolderSyncing)
                .accessibilityIdentifier("connectMIDIFolder")
            }
        } header: {
            Text(library.folderName == nil ? "MIDI folder" : "Connected folder")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let status = library.folderStatus {
                    Text(status)
                        .accessibilityIdentifier("midiFolderStatus")
                }
                if library.folderName == nil {
                    Text("In Files, choose the Passage folder in iCloud Drive. MIDI files you add there appear here automatically.")
                } else if library.folderSongs.isEmpty && !library.isFolderSyncing {
                    Text("Add .mid or .midi files to this folder in Files.")
                }
            }
        }
    }

    private func songRow(_ item: LibraryEntry) -> some View {
        Button { choose(item.id) } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.score.title)
                        .font(.headline)
                        .foregroundStyle(Color(uiColor: .label))
                    Text(item.credit)
                        .font(.subheadline)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                }
                Spacer(minLength: 4)
                if item.id == library.selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color(uiColor: .label))
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 50)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("song-\(item.id.uuidString)")
        .accessibilityAddTraits(item.id == library.selected ? .isSelected : [])
    }

    private func importMIDI(_ url: URL) {
        reading = true
        Task {
            defer { reading = false }
            do {
                let score = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let values = try url.resourceValues(forKeys: [.fileSizeKey])
                    if (values.fileSize ?? 0) > 16 * 1024 * 1024 { throw MIDIFile.ImportError.tooLarge }
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    return try MIDIFile.read(data: data, title: url.deletingPathExtension().lastPathComponent)
                }.value
                add(score)
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func actionLabel(_ title: String, icon: String) -> some View {
        Label {
            Text(title).foregroundStyle(Color(uiColor: .label))
        } icon: {
            Image(systemName: icon)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color(uiColor: .secondaryLabel))
        }
        .frame(minHeight: 36)
        .contentShape(Rectangle())
    }
}

private enum LibraryPicker: String, Identifiable {
    case midi, folder

    var id: Self { self }
    var contentTypes: [UTType] {
        switch self {
        case .folder: [.folder]
        case .midi: [.midi, UTType(filenameExtension: "mid") ?? .midi, UTType(filenameExtension: "midi") ?? .midi]
        }
    }
}

private struct LibraryDocumentPicker: UIViewControllerRepresentable {
    let purpose: LibraryPicker
    let picked: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: purpose.contentTypes, asCopy: false)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(picked: picked) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let picked: (URL?) -> Void
        init(picked: @escaping (URL?) -> Void) { self.picked = picked }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            picked(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { picked(nil) }
    }
}

struct ConnectionView: View {
    @ObservedObject var input: PianoInput
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if input.sourceNames.isEmpty {
                        Label("Touch keyboard active", systemImage: "hand.tap")
                    } else {
                        ForEach(input.sourceNames.indices, id: \.self) { index in
                            Label(input.sourceNames[index], systemImage: "cable.connector")
                        }
                    }
                } header: {
                    Text("Current input")
                } footer: {
                    Text("Passage listens automatically when you connect a MIDI piano.")
                }

                PracticeOutputSection(output: input.midiOutput)

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("USB-C iPhone").font(.headline)
                        Text("Connect a USB-B to USB-C data cable from the square port on the back of the piano to your iPhone.")
                    }
                    Link(destination: URL(string: "https://www.donnermusic.com/products/ddp80")!) {
                        Label("DDP-80 specifications", systemImage: "safari")
                    }
                } header: {
                    Text("Donner DDP-80")
                } footer: {
                    Text("Power on the piano and start a phrase. Each key you play lights up on the practice keyboard.")
                }

                if let problem = input.inputError ?? input.audioError {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle")
                    }
                }
            }
            .navigationTitle("MIDI connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct PracticeOutputSection: View {
    @ObservedObject var output: PracticeMIDIOutput

    var body: some View {
        Section {
            Picker("Play through", selection: Binding(get: { output.preferredID }, set: output.select)) {
                Text("This device").tag(nil as Int32?)
                ForEach(output.destinations) { destination in
                    Text(destination.name).tag(Optional(destination.id))
                }
                if let id = output.preferredID, !output.destinations.contains(where: { $0.id == id }) {
                    Text("Disconnected piano").tag(Optional(id))
                }
            }
            .accessibilityIdentifier("playbackMIDIDestination")
        } header: {
            Text("Playback output")
        } footer: {
            if let problem = output.outputError {
                Text(problem)
            } else if let id = output.preferredID, !output.destinations.contains(where: { $0.id == id }) {
                Text("Playback uses this device until your piano reconnects.")
            } else {
                Text("Choose where to hear automatic playback. External pianos receive it on MIDI channel 16.")
            }
        }
    }
}
