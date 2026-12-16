import AppKit
import GenACGTKit
import SwiftUI

/// The command-line tools inside the app, in the same grouped form as the other Settings tabs: each program with its
/// version, size, what GenACGT uses it for, and the release it was built from.
struct ToolsSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SamtoolsRS.key) private var samtoolsRS = false

    var body: some View {
        let catalog = model.tools
        if catalog.programs.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("No Bundled Tools", systemImage: "shippingbox")
                } description: {
                    Text("Put the command-line tools in the BundledResources folder of the project, then build the app again.")
                } actions: {
                    Button("Check Again") { catalog.rescan() }
                }
            }
        } else {
            Section("Programs") {
                ForEach(catalog.programs) { tool in
                    ToolRow(tool: tool,
                            version: catalog.versions[tool.id].map { versionText(tool, $0) },
                            upstream: catalog.upstreams[tool.name])
                }
            }
            Section {
                ForEach(catalog.builtIn) { library in
                    BuiltInRow(library: library)
                }
            } header: {
                Text("Built In")
            } footer: {
                Text("Libraries inside the programs and GenACGT itself, not files of their own.")
            }
            // samtools-rs (`SamtoolsRS`): off unless turned on here, shown where this copy carries it (or it is still on).
            if catalog.samtoolsRS != nil || samtoolsRS {
                Section {
                    Toggle("Make the whole-genome gVCF with samtools-rs", isOn: $samtoolsRS)
                        .disabled(catalog.samtoolsRS == nil && !samtoolsRS)
                    if let tool = catalog.samtoolsRS {
                        ToolRow(tool: tool, version: catalog.versions[tool.id], upstream: catalog.upstreams[SamtoolsRS.folderName],
                                title: SamtoolsRS.folderName)
                    }
                } header: {
                    Text("Experimental")
                } footer: {
                    Text("samtools-rs makes each piece of the whole-genome gVCF in one process, the same file bcftools writes (checked byte for byte with GenACGT’s arguments). What is read from that gVCF comes from it too: the whole-genome VCF when it is ticked with the gVCF, and the 23andMe, GEDmatch and panel files. It reads a BAM or a CRAM; everything else stays with samtools and bcftools."
                         + (catalog.samtoolsRS == nil ? " This copy of GenACGT does not carry it: bcftools makes the gVCF." : ""))
                }
            }
            Section {
                HStack(spacing: Space.sm) {
                    // The tools sit inside GenACGT.app, where Finder will not select an item: it opens the folder instead,
                    // the programs' own (bin) when it is there.
                    FinderButton(url: catalog.folder.map { folder in
                        let bin = folder.appending(path: "bin", directoryHint: .isDirectory)
                        return FileManager.default.fileExists(atPath: bin.path) ? bin : folder
                    }, opens: true)
                    Text(subtitle(catalog))
                    Spacer(minLength: 0)
                }
            } footer: {
                Text("Each program is built from the release page named beside it. GenACGT runs them itself; nothing installs them.")
            }
            .task { await catalog.probeVersions() }
        }
    }

    /// "bwa 0.7.19-r1273": bwa reports "Version: 0.7.19-r1273", and every row names its program.
    private func versionText(_ tool: BundledTool, _ reported: String) -> String {
        let prefix = "Version: "
        let number = reported.hasPrefix(prefix) ? String(reported.dropFirst(prefix.count)) : reported
        return number.hasPrefix(tool.name) ? number : "\(tool.name) \(number)"
    }

    private func subtitle(_ catalog: ToolCatalogModel) -> String {
        let libs = catalog.libraries.count + catalog.builtIn.count
        let count = catalog.programs.count
        return "\(count) \(count == 1 ? "tool" : "tools")" + (libs > 0 ? ", \(libs) \(libs == 1 ? "library" : "libraries")" : "")
    }
}

/// One program: its name and whether it can run, what it is for underneath, and on the right its version, size, and
/// the link to its release.
private struct ToolRow: View {
    let tool: BundledTool
    let version: String?
    let upstream: URL?
    /// The name shown, when not the file's: samtools-rs' bcftools is "samtools-rs".
    var title: String?

    var body: some View {
        LabeledContent {
            HStack(spacing: Space.sm) {
                Text(version ?? "…")
                    .foregroundStyle(version == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .help(version ?? "")
                Text(tool.size.formatted(.byteCount(style: .file)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if let upstream {
                    Link("GitHub", destination: upstream)
                        .help("The release page this copy was built from: \(upstream.absoluteString)")
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    Text(title ?? tool.name)
                    Image(systemName: tool.isExecutable ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(tool.isExecutable ? .green : .red)
                        .help(tool.isExecutable ? "Can run" : "Not marked as executable")
                }
                if let purpose = ToolPurpose.text(for: title ?? tool.name) {
                    Text(purpose)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// One library built into other files: its name, what it does and what carries it, and on the right its version and the
/// link to its release (the files it is inside sat on the right too, and wrapped libdeflate's row).
private struct BuiltInRow: View {
    let library: BuiltInLibrary

    var body: some View {
        LabeledContent {
            HStack(spacing: Space.sm) {
                Text("\(library.name) \(library.version)")
                    .lineLimit(1)
                Link("GitHub", destination: library.upstream)
                    .help("The release this copy was built from: \(library.upstream.absoluteString)")
            }
        } label: {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(library.name)
                Text("\(library.purpose) Inside \(library.inside).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
