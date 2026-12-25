import AppKit
import GenACGTKit
import SwiftUI

/// Storage › Export the Kits Table…: what GenACGT knows about every kit, as a spreadsheet (.xlsx: Excel, Numbers, and Google
/// Sheets by upload). Names are left out unless asked for. Nothing is sent anywhere: the file goes where the person chooses.
struct KitsTableSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Names left out every time the sheet opens: a kept "with names" would send them into a table without asking.
    @State private var includeNames = false
    @State private var failure: String?

    private var kits: Int { model.sessions.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: Space.md) {
                Image(systemName: "tablecells").font(.title2).foregroundStyle(.tint).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Palette.bases(in: "Export the Kits Table")).font(.strong(.body))
                    Text("Every kit, what is known of it and where that came from, the lab’s lanes, and what GenACGT made and ran, as one spreadsheet.")
                        .font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.lg).padding(.top, Space.lg).padding(.bottom, Space.md)
            Form {
                Section {
                    LabeledContent("Kits", value: "\(kits)")
                    LabeledContent("Sheets", value: includeNames ? "Kits, Facts, Lanes, Files, Runs, Haplogroups, Branches, Relatives, History, About" : "Kits, Facts, Lanes, Files, Runs, Haplogroups, Branches, Relatives, About")
                    Toggle(isOn: $includeNames) {
                        Text("Include names")
                        Text("Each kit’s name, the person it belongs to, its folders, and its history. Left out, a kit is labelled by its kit ID and no one is named.")
                    }
                } note: {
                    Text("Google Sheets: upload the file to Drive and open it there. GenACGT sends nothing itself: these are other people’s genomes, and they stay on this Mac unless you send them.")
                }
                if let failure { Section { Label(failure, systemImage: "exclamationmark.triangle").warning(.body) } }
            }
            .formStyle(.grouped)
            .fitsContent(max: 520)
            Divider()
            MakeSheetBar(summary: includeNames ? "With names" : "Without names", blocked: kits == 0 ? "No kits yet" : nil, button: "Export…",
                         help: "Choose where the spreadsheet goes") { export() }
        }
        .frame(width: 560)
        .noInitialFocus()
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "xlsx") ?? .data]
        panel.nameFieldStringValue = "GenACGT-kits-\(Date.now.formatted(.iso8601.year().month().day())).xlsx"
        panel.canCreateDirectories = true
        panel.message = said(includeNames ? "This file names people and files." : "This file names no one: kits are labelled by their kit IDs.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // Every kit's table, not one kit's: no line in a kit's history.
            try KitsTable.write(vault: model.vault, to: url, options: .init(includeNames: includeNames))
            NSWorkspace.shared.activateFileViewerSelecting([url])
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
