import GenACGTKit
import SwiftUI

/// Edit Session (Command-I): the name, the lab and kit, every fact of the kit card, and notes.
/// A field left empty shows what the files say, in grey, and keeps using it.
struct SessionEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: WGSSession

    /// Facts people correct by hand. Lab and Kit ID come first; they name the files.
    static let keys: [KitCard.Key] = KitCard.Key.allCases.filter { ![.person, .lab, .kitID, .yChip, .mtChip].contains($0) }

    @State private var name = ""
    @State private var lab = ""
    @State private var kitID = ""
    @State private var notes = ""
    @State private var values: [KitCard.Key: String] = [:]
    /// Files the corrections are written into on Save. The lab's originals start unchecked.
    @State private var writeInto: Set<String> = []
    @State private var targets: [KitCardTarget] = []

    var body: some View {
        let found = model.foundCard(for: session)
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text(session.name))
                    TextField("Person", text: binding(.person), prompt: Text(found[.person] ?? "Whose kit: a nickname or initials"))
                        .help("Stays in GenACGT on this Mac: it is not written into the files.")
                    TextField("Lab", text: $lab, prompt: Text(found[.lab] ?? "Nebula, Dante, YSEQ, …"))
                    TextField("Kit ID", text: $kitID, prompt: Text(found[.kitID] ?? "The kit's barcode or order number"))
                } header: {
                    Heading("Session")
                } note: {
                    Text(verbatim: "Lab and Kit ID name every file of the session: [Lab]_[KitID]_[Assembly]_[Coverage]. Changing them renames the files.")
                }
                Section {
                    ForEach(Self.keys, id: \.self) { key in
                        TextField(key.title, text: binding(key), prompt: Text(found[key] ?? "—"))
                            .help(found.facts.first { $0.key == key }.map { "From the files: \(said($0.value)) (\(said($0.source)))" } ?? "Not in the files")
                    }
                } header: {
                    Heading("Kit Facts")
                } note: {
                    MoreText("Grey is what the files say. Type to correct it, clear to go back.",
                     more: "Grey: what the files say; hover for the source. Type to correct a fact, clear it to go back to the files. GenACGT writes this card into every BAM and CRAM it makes.")
                }
                if !targets.isEmpty {
                    Section {
                        ForEach(targets) { target in
                            Toggle(isOn: Binding(get: { writeInto.contains(target.id) },
                                                 set: { if $0 { writeInto.insert(target.id) } else { writeInto.remove(target.id) } })) {
                                Text(displayName(target))
                                Text(originText(target))
                            }
                            .toggleStyle(.checkbox)
                        }
                    } header: {
                        Heading("Write into the files")
                    } note: {
                        MoreText("On Save, the kit card goes into each checked file. A BAM needs its own size free for a moment.",
                     more: "On Save, the kit card goes into each checked file: the header of a BAM or CRAM, the database beside a FASTQ GenACGT made. A CRAM changes in place; a BAM is rewritten beside itself and indexed again, so it needs that much free space for a moment.")
                    }
                }
                Section(own: "Notes") {
                    TextField("Notes", text: $notes, prompt: Text("Anything worth remembering about this kit"), axis: .vertical)
                        .lineLimit(2...5)
                        .labelsHidden()
                }
            }
            .formStyle(.grouped)
            .fitsContent(max: 640)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Write into Files") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(OwnButton(prominent: true))
            }
            .padding(Space.lg)
        }
        .frame(width: 480)
        .noInitialFocus()
        .onAppear(perform: load)
    }

    private func binding(_ key: KitCard.Key) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func load() {
        name = session.name
        lab = session.lab ?? ""
        kitID = session.kitID ?? ""
        notes = session.notes
        for key in [.person] + Self.keys { values[key] = session.overrides[key.rawValue] ?? "" }
        if let workspace = model.workspace, workspace.sessionID == session.id {
            targets = model.kitCardTargets(workspace, session: session)
            writeInto = Set(targets.filter { $0.origin != .lab }.map(\.id))
        }
    }

    /// A FASTQ GenACGT made is recorded by its R1, but its card is the pair's (kept in the database): named as the pair,
    /// "….R1/R2.fastq.gz", so it does not read as R1 alone.
    private func displayName(_ target: KitCardTarget) -> String {
        let name = target.url.lastPathComponent
        guard isFASTQCard(target), name.contains(".R1."),
              FileManager.default.fileExists(atPath: target.url.deletingLastPathComponent().appending(path: name.replacingOccurrences(of: ".R1.", with: ".R2.")).path)
        else { return name }
        return name.replacingOccurrences(of: ".R1.", with: ".R1/R2.")
    }

    private func isFASTQCard(_ target: KitCardTarget) -> Bool { target.id.hasSuffix("-card") }

    private func originText(_ target: KitCardTarget) -> String {
        let size = target.size > 0 ? " · \(target.size.formatted(.byteCount(style: .file)))" : ""
        if isFASTQCard(target) { return "Made by GenACGT · the pair’s card is kept in the database; the files stay as they are" }
        switch target.origin {
        case .made: return "Made by GenACGT" + size
        case .personal: return "Your own earlier build" + size
        case .lab: return "The lab’s original file: checking it changes the lab’s file" + size
        }
    }

    private func save() {
        let id = session.id
        let clean = SessionNaming.clean(name)
        if !clean.isEmpty, clean != session.name { model.rename(id, to: clean, byHand: true) }
        let newLab = lab.trimmingCharacters(in: .whitespaces), newKit = kitID.trimmingCharacters(in: .whitespaces)
        if (newLab.isEmpty ? nil : newLab) != session.lab || (newKit.isEmpty ? nil : newKit) != session.kitID {
            model.setKit(lab: newLab, kitID: newKit, for: id)
        }
        for key in [.person] + Self.keys {
            let value = (values[key] ?? "").trimmingCharacters(in: .whitespaces)
            if (value.isEmpty ? nil : value) != session.overrides[key.rawValue] { model.setFact(key, value, for: id) }
        }
        if notes != session.notes { model.setNotes(id, to: notes) }
        // Lab and Kit ID may have renamed the files: look them up again by what they are.
        if !writeInto.isEmpty, let workspace = model.workspace, let fresh = model.sessions.first(where: { $0.id == id }) {
            workspace.reloadRecords(vault: model.vault)
            model.writeKitCard(into: model.kitCardTargets(workspace, session: fresh).filter { writeInto.contains($0.id) })
        }
        dismiss()
    }
}
