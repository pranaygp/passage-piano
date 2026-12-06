import SwiftUI

struct SavedSectionsView: View {
    @ObservedObject var library: SongLibrary
    let songID: UUID
    let selection: PracticeSettings
    let score: PracticeScore
    let onChoose: (PracticeRangeBounds) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showingNameField = false
    @FocusState private var nameFocused: Bool
    @State private var sheetSize: PresentationDetent = .medium
    @State private var editing: SavedPracticeSection?
    @State private var name = ""
    @State private var deleting: SavedPracticeSection?
    @State private var showingDelete = false

    private var bounds: PracticeRangeBounds { PracticeRangeBounds(selection) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if showingNameField && editing == nil {
                        nameEditor
                    } else {
                        Button {
                            editName(of: nil)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Save current range").fontWeight(.semibold)
                                    Text(bounds.label(in: score)).font(.subheadline).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "bookmark.badge.plus")
                            }
                            .foregroundStyle(.primary)
                        }
                        .accessibilityIdentifier("addSavedSection")
                    }
                }
                Section(score.title) {
                    let sections = library.sections(for: songID)
                    if sections.isEmpty {
                        Text("Your saved sections will appear here.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    let end = score.writtenEndBeat
                    let barCount = score.measureCount
                    ForEach(sections) { section in
                        if showingNameField && editing?.id == section.id {
                            nameEditor
                        } else {
                            sectionRow(section, effectiveBounds: section.bounds.normalized(in: score, barCount: barCount, writtenEnd: end))
                        }
                    }
                }
            }
            .navigationTitle("Saved sections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("closeSavedSections")
                }
            }
            .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: $showingDelete,
                                titleVisibility: .visible, presenting: deleting) { section in
                Button("Delete", role: .destructive) { library.deleteSection(section.id, for: songID) }
                Button("Cancel", role: .cancel) { }
            }
        }
        .presentationDetents([.medium, .large], selection: $sheetSize)
        .presentationDragIndicator(.visible)
    }

    private func sectionRow(_ section: SavedPracticeSection, effectiveBounds: PracticeRangeBounds) -> some View {
        let selected = effectiveBounds == bounds
        return HStack(spacing: 8) {
            Button {
                onChoose(effectiveBounds)
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(section.name).font(.body.weight(.semibold))
                    Text(effectiveBounds.label(in: score)).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(section.name + ", " + effectiveBounds.label(in: score))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint("Use this range in the timeline.")
            .accessibilityIdentifier("recallSection-\(section.id)")
            if selected {
                Image(systemName: "checkmark").font(.body.bold())
                    .foregroundStyle(.primary).accessibilityHidden(true)
            }
            Menu {
                Button("Rename", systemImage: "pencil") { editName(of: section) }
                Button("Update to current range", systemImage: "timeline.selection") {
                    var updated = section
                    updated.bounds = bounds
                    library.storeSection(updated, for: songID)
                }
                .disabled(selected)
                Button("Delete", systemImage: "trash", role: .destructive) {
                    deleting = section
                    showingDelete = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Options for " + section.name)
        }
    }

    private var nameEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(editing == nil ? "New section" : "Rename section").font(.subheadline.weight(.medium))
            TextField("Section name", text: $name)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.sentences)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($nameFocused)
                .onSubmit(saveName)
            HStack {
                Button("Cancel") { showingNameField = false }.buttonStyle(.borderless)
                Spacer()
                Button("Save", action: saveName)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("saveSectionName")
            }
        }
        .padding(.vertical, 4)
        .onAppear { nameFocused = true }
    }

    private func saveName() {
        let section = SavedPracticeSection(id: editing?.id ?? UUID(), name: name, bounds: editing?.bounds ?? bounds)
        if library.storeSection(section, for: songID) {
            nameFocused = false
            showingNameField = false
        }
    }

    private func editName(of section: SavedPracticeSection?) {
        sheetSize = .large
        editing = section
        name = section?.name ?? ""
        showingNameField = true
    }
}
