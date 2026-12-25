import AppKit
import GenACGTKit
import SwiftUI

/// The command-line tools inside the app, in the same grouped form as the other Settings tabs: each program with its
/// version, size, what GenACGT uses it for, and the release it was built from.
struct ToolsSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SamtoolsRS.key) private var samtoolsRS = true
    @AppStorage(SamtoolsRS.minibwaKey) private var minibwaRS = true

    var body: some View {
        let catalog = model.tools
        if catalog.programs.isEmpty {
            Section {
                ContentUnavailableView {
                    NothingHereTitle("No Bundled Tools", systemImage: "shippingbox")
                } description: {
                    Text("Put the command-line tools in the BundledResources folder of the project, then build the app again.").ownLabel()
                } actions: {
                    Button("Check Again") { catalog.rescan() }
                }
            }
        } else {
            Section(own: "Programs") {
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
                Heading("Built In")
            } note: {
                Text("Libraries inside the programs and GenACGT itself, not files of their own.")
            }
            // Shown while this copy carries the port, or a switch is still on in a copy without it.
            if catalog.port != nil || samtoolsRS {
                Section {
                    Toggle("Run samtools and bcftools as samtools-rs", isOn: $samtoolsRS)
                        .disabled(catalog.port == nil && !samtoolsRS)
                    if catalog.port?.minibwa != nil || minibwaRS {
                        Toggle("Align with samtools-rs’ minibwa", isOn: $minibwaRS)
                            .disabled(catalog.port?.minibwa == nil && !minibwaRS)
                            .help("minibwa map from samtools-rs, a port of minibwa r429 that writes the same SAM. Turned on or off, it builds the index of your own FASTA.")
                    }
                    if let tool = catalog.portLine {
                        ToolRow(tool: tool, version: catalog.versions[tool.id], upstream: catalog.upstreams[SamtoolsRS.folderName],
                                title: SamtoolsRS.folderName)
                    }
                } header: {
                    Heading("samtools-rs")
                } note: {
                    MoreText("The same output as samtools, bcftools, and minibwa, and a whole build about a quarter faster.",
                     more: "samtools-rs is a port of samtools and bcftools 1.25 and of minibwa r429: every command GenACGT runs gives the same output (39 of 39 checked, minibwa's SAM byte for byte on eight labs' reads), and a whole build takes about a quarter less time (an M5 Pro: 37.8 against 49.7 minutes; an M1 Pro: 103 against 136). Each piece of the whole-genome gVCF is made in one process. Turned off, the stock samtools, bcftools and minibwa run everything."
                         + (catalog.port == nil ? " This copy of GenACGT does not carry it: the stock tools run everything." : ""))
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
            } note: {
                Text("Each program is built from the release page named beside it. GenACGT runs them itself; nothing installs them.")
            }
            .task { await catalog.probeVersions() }
        }
    }

    /// "bcftools 1.23": a tool that reports "Version: 1.23" alone still has its program named in its row.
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
    /// Shown in place of the file's name: one row stands for samtools-rs' three programs.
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
                        .font(.own(.caption))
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
                Text("\(said(library.purpose)) Inside \(library.inside).")
                    .font(.own(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
